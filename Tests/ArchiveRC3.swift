import Foundation
import UsageCore
import CZstd

@main enum ArchiveRC3 {
    static func main() throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("spawn-"+UUID().uuidString)
        let dir=root.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let parent=UUID().uuidString,child=UUID().uuidString,turn=UUID().uuidString
        let store=root.appendingPathComponent("db")
        let time="2025-03-02T00:00:00Z"
        let epoch=Int(ISO8601DateFormatter().date(from:time)!.timeIntervalSince1970)
        func line(_ type:String,_ payload:String)->String {
            #"{"type":"\#(type)","timestamp":"\#(time)","payload":{\#(payload)}}"#
        }
        func event(_ kind:String,_ fields:String)->String {
            line("event_msg",#""type":"\#(kind)",\#(fields)"#)
        }
        func point(_ total:Int,_ amount:Int)->String {
            func counts(_ n:Int)->String {
                #""input_tokens":\#(n),"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(n==0 ? 19:n)"#
            }
            return event("token_count",#""info":{"total_token_usage":{\#(counts(total))},"last_token_usage":{\#(counts(amount))}}"#)
        }
        func item(_ name:String)->String {
            event("item_completed",#""thread_id":"\#(child)","turn_id":"wrapper","completed_at_ms":\#(epoch*1000),"item":{"type":"\#(name)","id":"local"}"#)
        }
        func save(_ name:String,_ lines:[String]) throws {
            let data=Data((lines.joined(separator:"\n")+"\n").utf8)
            var bytes=Data(count:ZSTD_compressBound(data.count))
            let n=data.withUnsafeBytes {src in bytes.withUnsafeMutableBytes {dst in
                ZSTD_compress(dst.baseAddress,dst.count,src.baseAddress,src.count,1)
            }}
            precondition(ZSTD_isError(n)==0)
            try bytes.prefix(n).write(to:dir.appendingPathComponent("rollout-"+name+".jsonl.zst"),options:.atomic)
        }
        let main=[line("session_meta",#""id":"\#(parent)","session_id":"\#(parent)","timestamp":"\#(time)""#),point(90,90)]
        let page=[
            line("session_meta",#""id":"\#(child)","session_id":"\#(child)","timestamp":"\#(time)","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\#(parent)"}}},"parent_thread_id":"\#(parent)","thread_source":"subagent","history_mode":"paginated","subagent_history_start_ordinal":12"#),
            line("compacted",""),line("turn_context",#""turn_id":"\#(turn)""#),point(300,0),
            event("task_started",#""turn_id":"wrapper","started_at":\#(epoch)"#),
            item("ContextCompaction"),point(327,27),item("AgentMessage"),
            line("response_item",#""type":"message","role":"assistant","phase":"final_answer""#),
            point(371,44),event("task_complete",#""turn_id":"\#(turn)","completed_at":\#(epoch+30),"duration_ms":30000"#),
            event("task_complete",#""turn_id":"wrapper","completed_at":\#(epoch)"#)
        ]
        func check(_ r:Reading) throws {
            precondition(r.rows.filter(\.archiveTime).map(\.total).sorted()==[27,44])
            let snap=Snapshot([r],now:Date())
            let out=ActivityExport(events:snap.events,name:{_ in "Test"})
            let json=try JSONSerialization.jsonObject(with:out.data(.json)) as! [[String:Any]]
            let csv=String(decoding:try out.data(.csv),as:UTF8.self)
            precondition(json.filter{$0["timestamp_source"] as? String == "archive_page"}.count==2)
            precondition(json.filter{$0["timestamp_source"] as? String == "logged"}.count==1)
            precondition(json.count==3 && json.allSatisfy{$0["cumulative"] as? Bool == true})
            let lines=csv.components(separatedBy:"\r\n")
            precondition(lines.count==5 && lines.last=="" && lines[0].hasSuffix(",timestamp_source,cumulative"))
            precondition(lines.filter{$0.hasSuffix(",archive_page,true")}.count==2)
            precondition(lines.filter{$0.hasSuffix(",logged,true")}.count==1)
            precondition(r.events==3 && r.total==161 && r.uncertain==0 && r.skipped==0 && r.issues.isEmpty)
        }
        try save("child",page)
        let missing=try Reader(.codex,home:root).read().reading
        precondition(missing.events==0 && missing.uncertain==1)
        precondition(missing.archiveDiagnostics.count==1 && missing.archiveDiagnostics[0].reason == .ancestry)
        try save("parent",main)
        let reader=Reader(.codex,home:root,storage:store)
        try check(reader.read().reading)
        try check(reader.read().reading)
        try check(reader.read(force:true).reading)
        try check(Reader(.codex,home:root,storage:store).read().reading)
        func reject(_ rows:[String]) throws {
            try save("child",rows)
            let r=try Reader(.codex,home:root).read().reading
            precondition(r.total==90 && r.events==1 && r.uncertain==1 && r.issues.contains("ancestry"))
            precondition(r.archiveDiagnostics.count==1 && r.archiveDiagnostics[0].valid)
        }
        for (i,bad) in [(1,line("response_item","")),(6,point(328,27)),(7,item("AgentMessage").replacingOccurrences(of:child,with:parent)),
                         (10,page[10].replacingOccurrences(of:turn,with:UUID().uuidString))] {
            var changed=page;changed[i]=bad
            try reject(changed)
        }
        var reset=page
        reset[6]=point(27,27);reset[9]=point(71,44)
        try reject(reset)
        try reject(Array(page.dropLast()))
        try save("parent",main+[line("turn_context",#""turn_id":"\#(turn)""#)])
        try reject(page)
        try save("parent",main)
        var repeated=page
        repeated[6]=point(390,90);repeated[9]=point(434,44)
        try reject(repeated)
        print("PASS compact child deltas, idle, restart, force, parent requirement, malformed page, foreign thread, duplicate turn and counter collision")
    }
}
