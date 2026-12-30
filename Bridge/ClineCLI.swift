import Foundation

// Cline CLI 3.x schema and inclusive cache accounting adapted from CodeBurn
// 0.9.29 src/providers/cline-cli.ts (© 2026 AgentSeal, MIT, see CodeBurn-Notices).
// Use the existing bounded, no-follow reader. Never open a recorded messages_path.
public final class ClineSessions {
    public init() {}
    private var stamps = [String:FolderFile.Stamp]()
    private var previous:FolderScan?

    private static func object(_ file:FolderFile, reader:FolderReader) throws -> ImportObject {
        guard (1...64*1024*1024).contains(file.stamp.size) else {throw LocalError.tooLarge}
        let bytes = try reader.withFile(file) {try reader.read($0,at:0,count:file.stamp.size)}
        guard let obj = (try? JSONSerialization.jsonObject(with:bytes)) as? ImportObject else {throw ImportIssue.invalid}
        try obj.checkMeasured()
        return obj
    }

    private static func date(_ raw:Any?...) throws -> Date {
        for item in raw {
            if let text = item as? String, let value = try? ImportBatch.timestamp(text) {return value}
            if let n = item as? NSNumber {
                let v = n.doubleValue
                let t = v >= 1e12 ? v/1000:v
                if t >= 1e9 && t <= Date().timeIntervalSince1970 + 300 {return Date(timeIntervalSince1970:t)}
            }
        }
        throw ImportIssue.invalid
    }

    // inputTokens already includes cache reads and writes. Save missing fields
    // as nil, so an incomplete split cannot become a definite price.
    private static func counts(_ value:Any?) throws -> ImportCounts? {
        guard let u=value as? ImportObject else {throw ImportIssue.invalid}
        try u.checkMeasured()
        let input=try u.countValue("inputTokens"), output=try u.countValue("outputTokens")
        let read=try u.countValue("cacheReadTokens"), write=try u.countValue("cacheWriteTokens")
        var total=try u.countValue("totalTokens")
        if let input, let output {
            guard total == nil || total == input + output else {throw ImportIssue.invalid}
            total=input+output
        } else if input != nil || output != nil {throw ImportIssue.invalid}
        guard let total else {throw ImportIssue.invalid}
        if total == 0 && (read ?? 0) + (write ?? 0) == 0 {return nil}
        return try ImportCounts(total,cached:read,written:write,output:output)
    }

    private static func measure(_ meta:ImportObject,_ messages:[Any],directory:String,
                                batch:inout ImportBatch,budget:inout Int) throws {
        let id=meta.field("session_id") ?? directory
        guard id.utf8.count<=512 else {throw ImportIssue.invalid}
        let session="cline-cli/"+id
        let project=meta.field("workspace_root") ?? meta.field("cwd")
        let start=meta["started_at"]
        // Cline forks start with a copy of the parent's entire message list.
        // The normal session+message ID key would count these a second time.
        var forkedAt:Date?
        if let raw=meta.object("metadata")?["fork"],!(raw is NSNull) {
            guard let fork=raw as? ImportObject,let parent=fork.field("forkedFromSessionId"),parent != id else {throw ImportIssue.invalid}
            forkedAt=try date(fork["forkedAt"])
        }
        var detailed=false, sawMetrics=false
        for (index,item) in messages.enumerated() {
            if index % 512 == 0 {try Task.checkCancellation()}
            guard budget>0 else {throw LocalError.tooLarge}
            budget-=1
            guard let m=item as? ImportObject,m.field("role")=="assistant",
                  let metrics=m["metrics"],!(metrics is NSNull) else {continue}
            do {
                try m.checkMeasured()
                guard let usage=try counts(metrics) else {continue}
                sawMetrics=true
                let at=try date(m["ts"],m["timestamp"],forkedAt == nil ? start:nil)
                if let forkedAt {
                    if m["ts"] != nil && m["timestamp"] != nil {
                        guard try date(m["ts"]) == date(m["timestamp"]) else {throw ImportIssue.invalid}
                    }
                    guard at != forkedAt else {throw ImportIssue.invalid}
                    if at < forkedAt {continue}
                }
                let key=m.field("id").map {["cli-message",session,$0]} ?? ["cli-index",session,String(index)]
                let rawModel=m.object("modelInfo")?.field("id")
                let model=rawModel?.split(separator:"/").last.map(String.init)
                batch.add(usage,date:at,key:key,session:session,project:project,model:model,billingModel:rawModel)
                detailed=true
            } catch {batch.skip(.invalid)}
        }
        // Never use aggregateUsage. It includes independently billed children.
        guard !detailed,let metadata=meta.object("metadata"),let usage=metadata["usage"],!(usage is NSNull) else {return}
        if forkedAt != nil {
            if !sawMetrics {batch.skip(.invalid)}
            return
        }
        try metadata.checkMeasured()
        guard let counts=try counts(usage) else {return}
        let alias=Self.sessionKey(batch.sessionAlias(session))
        batch.add(counts,date:try date(meta["ended_at"],start),key:[],responseID:Self.rollup(alias),
                  session:session,project:project,model:meta.field("model")?.split(separator:"/").last.map(String.init))
    }

    public func scan(_ url:URL,force:Bool) throws -> FolderScan {
        let reader=try FolderReader(url,provider:.cline,clineSessions:true)
        try reader.discover(.cline) {_ in false}
        var files=[String:FolderFile]()
        for file in reader.files {files[file.path]=file}
        let current=files.mapValues(\.stamp)
        if !force,reader.issues.isEmpty,current==stamps,let previous {return previous}
        var batch=ImportBatch(provider:.cline), budget=240_000
        let dirs=Set(files.keys.compactMap{$0.split(separator:"/").first.map(String.init)})
        for dir in dirs.sorted() {
            try Task.checkCancellation()
            let path=dir+"/"+dir
            do {
                guard let info=files[path+".json"] else {throw ImportIssue.invalid}
                let meta=try Self.object(info,reader:reader)
                var messages=[Any]()
                if let file=files[path+".messages.json"] {
                    let doc=try Self.object(file,reader:reader)
                    guard let array=doc["messages"] as? [Any] else {throw ImportIssue.invalid}
                    messages=array
                }
                try Self.measure(meta,messages,directory:dir,batch:&batch,budget:&budget)
            } catch is CancellationError {throw CancellationError()}
            catch {
                reader.note(error)
                if budget==0 {break}
            }
        }
        let report:ParseReport?
        do {report=try batch.finish()}
        catch ImportIssue.invalid {report=nil}
        var issues=reader.issues
        if let report {issues.formUnion(report.issues)}
        else if !files.isEmpty && issues.isEmpty {issues.insert(.invalid)}
        let skipped=report?.skipped ?? 0
        func result(_ report:ParseReport?,_ bytes:Int)->FolderScan {
            FolderScan(report:report,coverageSkips:skipped,bytesRead:bytes,matched:files.count,
                       partial:!issues.isEmpty,indexLimited:false,issues:issues)
        }
        stamps=current
        previous=issues.isDisjoint(with:[.inaccessible,.capacity]) ? result(nil,0):nil
        return result(report,reader.bytesRead)
    }

    // A rollup has a distinct stable ID that can be reconstructed solely from
    // the stored session alias. No extra identifier or raw text goes to disk.
    fileprivate static func sessionKey(_ raw:String)->String {
        Ledger.alias(Ledger.key(Provider.cline.rawValue,"—",raw),"S")
    }
    fileprivate static func rollup(_ alias:String)->String {Ledger.key("cline-cli-rollup",alias)}
    fileprivate static func storedRollup(_ alias:String)->String {Ledger.key(Provider.cline.rawValue,"—",rollup(alias))}
}

extension Entry {
    public var isClineSummary:Bool {provider == .cline && id == ClineSessions.storedRollup(session)}
}

extension Ledger {
    // Summary IDs and message IDs differ even when they describe the same
    // session. A restore can add missing records, never replace local usage.
    // For an older mixed backup with no local copy, prefer the messages,
    // just like a live scan. Only edit the incoming transaction copy.
    public mutating func filterClineHistory(preserving local:Ledger)->Int {
        let summaries=Set(local.facts.values.lazy.filter(\.isClineSummary).map(\.session))
        var detailed=Set(local.facts.values.lazy.filter{!$0.isClineSummary}.map(\.session))
        detailed.formUnion(facts.values.lazy.filter{!$0.isClineSummary && !summaries.contains($0.session)}.map(\.session))
        let conflicts=facts.values.compactMap { row in
            (row.isClineSummary ? detailed:summaries).contains(row.session) ? row.id:nil
        }
        for id in conflicts {facts.removeValue(forKey:id)}
        return conflicts.count
    }

    // Called on the reader's transaction copy before merging the new scan.
    // Previously seen details also win if only a summary survives a rotation.
    public mutating func reconcileCline(_ report:inout ParseReport)->Bool {
        var detailed=Set(facts.values.lazy.filter{$0.provider == .cline && !$0.isClineSummary}.map(\.session))
        var replace=Set<String>()
        for row in report.rows {
            let session=ClineSessions.sessionKey(row.session)
            if row.id != ClineSessions.rollup(session) {detailed.insert(session)}
            replace.insert(ClineSessions.storedRollup(session))
        }
        report.rows.removeAll { row in
            let session=ClineSessions.sessionKey(row.session)
            return detailed.contains(session) && row.id == ClineSessions.rollup(session)
        }
        var removed=false
        for id in replace where facts.removeValue(forKey:id) != nil {removed=true}
        return removed
    }
}
