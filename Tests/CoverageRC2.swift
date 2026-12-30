import Foundation
import UsageCore
import CZstd

@main @MainActor enum CoverageRC2 {
    static func main() throws {
        let fm = FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("bounds-"+UUID().uuidString)
        let dir=home.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let file=dir.appendingPathComponent("rollout-bounds.jsonl.zst")
        let store=home.appendingPathComponent("db")
        let iso=ISO8601DateFormatter()
        let t=iso.date(from:"2025-06-12T00:00:00Z")!
        func fixture(_ stamps:[String],at path:URL?=nil,id:String="example") throws -> Reading {
            var lines=[#"{"type":"session_meta","payload":{"id":"\#(id)"}}"#,
                       #"{"type":"token_usage_record","timestamp":"2025-06-01T00:00:00Z","payload":{"response_id":"ok-\#(id)","usage":{"input_tokens":80,"output_tokens":10}}}"#]
            for stamp in stamps {
                lines.append(#"{"type":"token_usage_record","timestamp":"\#(stamp)","payload":{"usage":{"input_tokens":42,"output_tokens":4}}}"#)
            }
            let data=Data((lines.joined(separator:"\n")+"\n").utf8)
            var packed=Data(count:ZSTD_compressBound(data.count))
            let n=data.withUnsafeBytes {src in packed.withUnsafeMutableBytes {dst in
                ZSTD_compress(dst.baseAddress,dst.count,src.baseAddress,src.count,1)
            }}
            precondition(ZSTD_isError(n)==0)
            try packed.prefix(n).write(to:path ?? file,options:.atomic)
            return try Reader(.codex,home:home,storage:store).read(force:true).reading
        }
        var r=try fixture(["2025-06-12T00:00:00Z","2025-06-10T00:00:00Z"])
        precondition(r.skipped==2 && r.total==90 && r.archiveWarnings == t.addingTimeInterval(-172800)...t)
        let restored=try Reader(.codex,home:home,storage:store).restore(now:Date())
        precondition(restored.archiveWarnings==r.archiveWarnings)
        precondition(restored.archiveDiagnostics == r.archiveDiagnostics && r.archiveDiagnostics.count == 1)
        let detail=r.archiveDiagnostics[0]
        precondition(detail.valid && detail.reason == .invalid && detail.span == r.archiveWarnings)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        func limited(_ start:TimeInterval,_ end:TimeInterval)->Bool {
            model.snapshot=Snapshot([r],now:Date())
            return model.sourceIncomplete(client:nil,bounds:t.addingTimeInterval(start)..<t.addingTimeInterval(end))
        }
        precondition(!limited(-190000,-172800) && limited(-172800,-172799) && limited(0,1) && !limited(1,2))
        r.issues.append("inaccessible")
        precondition(limited(1,2))
        r=restored
        r.conflicts=1
        precondition(limited(1,2))
        r=try fixture(["unknown","2025-06-10T00:00:00Z"])
        precondition(r.archiveWarnings==nil && limited(1,2))
        precondition(r.archiveDiagnostics.first?.span==nil && r.archiveDiagnostics.first?.id == detail.id)
        r=try fixture([])
        precondition(r.archiveWarnings==nil && r.archiveDiagnostics.isEmpty && !limited(1,2) && r.total==90)
        print("PASS compressed archive, out of order dates, saved range, both boundaries, unknown date, access, conflict and recovery")

        let other=dir.appendingPathComponent("rollout-PRIVATE-SESSION.jsonl.zst")
        _=try fixture(["2025-06-12T00:00:00Z"])
        r=try fixture(["2025-06-10T00:00:00Z"],at:other,id:"second")
        precondition(r.total==180 && r.events==2 && r.skipped==2)
        precondition(r.archiveDiagnostics.count==2 && Set(r.archiveDiagnostics.map(\.id)).count==2)
        precondition(!limited(-86400,-1) && limited(0,1))
        let middle=t.addingTimeInterval(-86400)..<t
        precondition(model.usageCoverageNotes(client:nil,bounds:middle).isEmpty)
        precondition(model.analysisGaps(in:middle).contains(0))
        let visible=model.usageCoverageNotes(client:nil,bounds:t..<t.addingTimeInterval(1))
        precondition(visible.count==1 && visible[0].tool==0 && visible[0].detail.contains("2025/6/12"))
        let persisted=try Data(contentsOf:store.appendingPathComponent("Codex/display.json"))
        precondition(!String(decoding:persisted,as:UTF8.self).contains("PRIVATE-SESSION"))

        // Failed discovery must not follow the link or reuse the older date.
        try fm.removeItem(at:other)
        try fm.createSymbolicLink(at:other,withDestinationURL:file)
        r=try Reader(.codex,home:home,storage:store).read(force:true).reading
        precondition(r.events==2 && r.total==180 && r.archiveWarnings==nil && limited(1,2))
        precondition(r.archiveDiagnostics.count==2 && r.archiveDiagnostics.contains {$0.reason == .inaccessible && $0.span==nil})
        try fm.removeItem(at:other)
        try Data("broken zstd frame".utf8).write(to:other)
        r=try Reader(.codex,home:home,storage:store).read(force:true).reading
        precondition(r.archiveDiagnostics.count==2 && r.archiveDiagnostics.contains {$0.reason == .invalid && $0.span==nil})
        precondition(r.events==2 && r.total==180 && limited(1,2))
        print("PASS separate archive dates, safe identifiers, failed open, malformed archive and no duplicated retained totals")

        try fm.removeItem(at:other)
        let live=dir.appendingPathComponent("rollout-review.jsonl")
        let header=#"{"type":"session_meta","payload":{"thread_source":"guardian_review","source":{"subagent":{"other":"guardian"}},"id":"review","session_id":"owner","parent_thread_id":"owner","subagent_history_start_ordinal":3}}"#
        let usage=#"{"type":"token_usage_record","timestamp":"2025-06-12T00:00:00Z","payload":{"response_id":"untrusted","usage":{"input_tokens":80,"output_tokens":10}}}"#
        func review(_ tail:String) throws -> Reading {
            try Data((header+"\n"+usage+"\n"+tail).utf8).write(to:live,options:.atomic)
            return try fixture([])
        }
        r=try review("")
        precondition(r.events==2 && r.total==180 && r.archiveDiagnostics.count==1)
        precondition(r.archiveDiagnostics[0].reason == .review && r.archiveDiagnostics[0].span == t...t)
        precondition(!limited(-1,0) && limited(0,1) && !limited(1,2))
        precondition(model.analysisGaps(in:middle).contains(0))
        r=try review("malformed\n")
        precondition(r.archiveWarnings==nil && limited(1,2) && r.total==180)
        r=try review(usage)
        precondition(r.archiveWarnings==nil && limited(1,2) && r.total==180)
        print("PASS Guardian history has bounded review dates without admitting usage. Malformed and unfinished files stay unbounded")

        var readings=clients.map{Reading(tool:$0,issues:["absent"])}
        readings[0]=try Sample.contextSnapshot().readings[0]
        let agy=SubscriptionTool.antigravity.id
        readings[agy]=Reading(tool:clients[agy],files:1,skipped:1,issues:["invalid"])
        model.snapshot=Snapshot(readings,now:Sample.clock)
        precondition(model.isUsagePlaceholder(agy) && !model.sourceIncomplete && model.usageCoverageNotes.isEmpty)
        precondition(model.affectedTools.isEmpty && model.analysisGaps(in:middle).contains(agy))
        precondition(model.sourceIncomplete(client:agy,bounds:middle))
        readings[agy].issues=["inaccessible"]
        model.snapshot=Snapshot(readings,now:Sample.clock)
        precondition(model.sourceIncomplete && model.usageCoverageNotes.first?.tool==agy)
        readings[agy].issues=["invalid"]
        readings[agy].rows=readings[0].rows
        model.snapshot=Snapshot(readings,now:Sample.clock)
        precondition(!model.isUsagePlaceholder(agy) && model.sourceIncomplete)
        print("PASS unsupported empty source stays in settings. Explicit, export, access and historical gaps stay visible")
    }
}
