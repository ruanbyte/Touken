import Foundation
import UsageCore

@main enum ClineCLI168 {
    static func main() throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("cline-cli-"+UUID().uuidString)
        try fm.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let sessions=home.appendingPathComponent(".cline/data/sessions")
        let history=home.appendingPathComponent("history")
        let index=Provider.quickConnections.firstIndex(of:.cline)!
        precondition(!Reader.discovered(at:home).contains(index))

        typealias Object=[String:Any]
        func save(_ value:Any,_ url:URL) throws {
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONSerialization.data(withJSONObject:value).write(to:url,options:.atomic)
        }
        let usage=["inputTokens":100,"outputTokens":20,"cacheReadTokens":60,"cacheWriteTokens":10]
        let inflated=["inputTokens":9000,"outputTokens":500,"cacheReadTokens":0,"cacheWriteTokens":0]
        func metadata(_ id:String) -> Object {
            ["session_id":id,"workspace_root":"/private/Example","cwd":"/tmp/Other","model":"gpt-5",
             "started_at":"2026-01-01T00:00:00Z","metadata":["usage":usage,"aggregateUsage":inflated]]
        }
        let user:Object=["role":"user","id":"question","ts":1767225600000,"metrics":inflated,
                         "content":"PRIVATE_USER_TEXT"]
        let first:Object=["role":"assistant","id":"turn-1","ts":1767225601000,"metrics":usage,
                          "content":[["type":"text","text":"PRIVATE_ANSWER_TEXT"]],
                          "modelInfo":["id":"anthropic/claude-sonnet-4"]]
        let second:Object=["role":"assistant","id":"turn-2","ts":1767225602000,
                           "metrics":["inputTokens":7,"outputTokens":2,"cacheReadTokens":0,"cacheWriteTokens":0]]
        let messages=sessions.appendingPathComponent("cli-42/cli-42.messages.json")
        try save(metadata("cli-42"),sessions.appendingPathComponent("cli-42/cli-42.json"))
        try save(["messages":[user]],messages)
        precondition(Reader.discovered(at:home).contains(index),"CLI alone must be discoverable")
        func check(_ reading:Reading,_ totals:[Int],summary:Bool=false) {
            precondition(reading.rows.map(\.total).sorted()==totals && reading.total==totals.reduce(0,+),
                         "Expected \(totals), got \(reading.rows.map(\.total)), issues \(reading.issues)")
            let row=reading.rows.first{$0.total==120}!
            precondition(row.origin.name=="Example","Prefer workspace_root over cwd")
            precondition(row.cumulative==summary)
            precondition(row.input==30 && row.read==60 && row.write==10 && row.output==20)
            precondition(row.model==(summary ? "gpt-5":"claude-sonnet-4") && row.modelIsSelection==summary,"Unexpected model \(row.model)")
            if !summary {precondition(row.date==Date(timeIntervalSince1970:1767225601))}
        }
        let reader=Reader(.cline,home:home,storage:history)
        check(try reader.read().reading,[120],summary:true)
        try save(["messages":[user,first]],messages)
        check(try reader.read().reading,[120])
        check(try reader.read().reading,[120])
        print("PASS Cline CLI discovery, assistant replaces summary, cache split and project")

        let old=home.appendingPathComponent(".cline/data/tasks/old-task/ui_messages.json")
        let request=#"{"tokensIn":4,"tokensOut":2,"cacheReads":6,"cacheWrites":1,"request":"PRIVATE_REQUEST_TEXT"}"#
        try save([["type":"say","say":"api_req_started","ts":1767225603000,"text":request] as Object],old)
        check(try reader.read().reading,[13,120])
        let resumed=Reader(.cline,home:home,storage:history)
        check(try resumed.restore(now:Date()),[13,120])
        try save(["messages":[user,first,second]],messages)
        check(try resumed.read().reading,[9,13,120])
        check(try resumed.read(force:true).reading,[9,13,120])
        check(try Reader(.cline,home:home,storage:history).restore(now:Date()),[9,13,120])
        print("PASS Cline tasks and CLI coexist, restart, message-only update and full rescan")

        // Only trust sibling files. A copied session may refer to an unrelated
        // absolute path, and aggregateUsage may already include child sessions.
        let outside=home.appendingPathComponent("outside")
        let target=outside.appendingPathComponent("redirect.messages.json")
        let external:Object=["role":"assistant","id":"outside-turn","ts":1767225604000,"metrics":inflated]
        try save(["messages":[external]],target)
        var redirect=metadata("redirect")
        redirect["metadata"]=["aggregateUsage":inflated]
        redirect["messages_path"]=target.path
        try save(redirect,sessions.appendingPathComponent("redirect/redirect.json"))
        var linked=metadata("linked")
        linked["metadata"]=["aggregateUsage":inflated]
        try save(linked,sessions.appendingPathComponent("linked/linked.json"))
        try fm.createSymbolicLink(at:sessions.appendingPathComponent("linked/linked.messages.json"),withDestinationURL:target)
        try save(metadata("foreign"),outside.appendingPathComponent("foreign/foreign.json"))
        try save(["messages":[external]],outside.appendingPathComponent("foreign/foreign.messages.json"))
        try fm.createSymbolicLink(at:sessions.appendingPathComponent("foreign"),withDestinationURL:outside.appendingPathComponent("foreign"))
        var parent=metadata("parent")
        parent["metadata"]=["aggregateUsage":inflated]
        try save(parent,sessions.appendingPathComponent("parent/parent.json"))
        try save(["messages":[user]],sessions.appendingPathComponent("parent/parent.messages.json"))
        check(try Reader(.cline,home:home).read().reading,[9,13,120])
        let forks=home.appendingPathComponent("fork-home")
        let branch=forks.appendingPathComponent(".cline/data/sessions")
        func addSession(_ name:String,_ rows:[Object],fork:Bool) throws {
            var info=metadata(name)
            if fork {
                info["metadata"]=["fork":["forkedFromSessionId":"source","forkedAt":"2026-01-01T00:00:01.500Z"],"usage":inflated] as Object
            }
            try save(info,branch.appendingPathComponent(name+"/"+name+".json"))
            try save(["messages":rows],branch.appendingPathComponent(name+"/"+name+".messages.json"))
        }
        try addSession("source",[first],fork:false)
        try addSession("child",[first,second],fork:true)
        try addSession("inherited",[first],fork:true)
        let forked=try Reader(.cline,home:forks).read().reading
        precondition(forked.total==129 && forked.events==2,"Inherited context counted again: \(forked.total)")
        var ambiguous=second
        ambiguous["ts"]=1767225601500
        try addSession("boundary",[ambiguous],fork:true)
        let uncertain=try Reader(.cline,home:forks).read().reading
        precondition(uncertain.total==129 && uncertain.partial)
        print("PASS Cline fork excludes inherited replies and rollup, retains new usage")
        let files=try fm.subpathsOfDirectory(atPath:history.path)
        var checked=0
        for file in files {
            let url=history.appendingPathComponent(file)
            guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {continue}
            let bytes=try Data(contentsOf:url)
            for marker in ["PRIVATE_USER_TEXT","PRIVATE_ANSWER_TEXT","PRIVATE_REQUEST_TEXT","/private/Example","/tmp/Other"] {
                precondition(bytes.range(of:Data(marker.utf8))==nil,"Raw content or path in Cline history")
            }
            checked+=1
        }
        precondition(checked>0)
        print("PASS no aggregateUsage, redirected or linked messages, no raw content in history")

        // Two Macs may have observed the same session before and after
        // message details appeared. A fresh Mac may have no logs to rescan.
        func seedDevice(_ device:URL,summary:Bool,extra:Bool)throws->Reading {
            let logs=device.appendingPathComponent("logs")
            let dir=logs.appendingPathComponent(".cline/data/sessions")
            try save(metadata("shared"),dir.appendingPathComponent("shared/shared.json"))
            if !summary {
                try save(["messages":[first]],dir.appendingPathComponent("shared/shared.messages.json"))
            }
            if extra {
                try save(metadata("other"),dir.appendingPathComponent("other/other.json"))
                try save(["messages":[second]],dir.appendingPathComponent("other/other.messages.json"))
            }
            return try Reader(.cline,home:logs,storage:device.appendingPathComponent("db")).read().reading
        }
        for localSummary in [true,false] {
            let dir=home.appendingPathComponent(localSummary ? "restore-into-summary":"restore-into-details")
            let source=dir.appendingPathComponent("source"),target=dir.appendingPathComponent("target")
            let local=try seedDevice(target,summary:localSummary,extra:false)
            let incoming=try seedDevice(source,summary:!localSummary,extra:true)
            check(local,[120],summary:localSummary)
            check(incoming,[9,120],summary:!localSummary)
            let other=incoming.rows.first{$0.total==9}!
            let expected=Set([local.rows[0].id,other.id])
            let file=dir.appendingPathComponent("cline.tphistory")
            let backup=try HistoryBackup163.save(base:source.appendingPathComponent("db"),to:file)
            let destination=target.appendingPathComponent("db")
            for replay in [false,true] {
                let result=try HistoryBackup163.restore(base:destination,file:file,approved:backup.digest,paused:[])
                let saved=try Reader(.cline,home:dir.appendingPathComponent("empty"),storage:destination).restore(now:Date())
                check(saved,[9,120],summary:localSummary)
                precondition(Set(saved.rows.map(\.id))==expected)
                precondition(result.inserted==(replay ? 0:1) && result.skipped==(replay ? 1:0) && result.conflicts==1)
            }
        }
        print("PASS Cline backup keeps local summary or details, adds unrelated usage and replays without duplication")

        // Recreate the old Mac writer's mixed history through the generic
        // backup API. It knows about record IDs, not Cline's summary IDs.
        let legacy=home.appendingPathComponent("mixed-backup")
        let rollups=legacy.appendingPathComponent("rollups"),details=legacy.appendingPathComponent("details")
        let shared=try seedDevice(rollups,summary:true,extra:false)
        let messagesOnly=try seedDevice(details,summary:false,extra:true)
        check(shared,[120],summary:true)
        check(messagesOnly,[9,120])
        let mixed=rollups.appendingPathComponent("db")
        do {
            let old=try History(base:mixed,provider:.cline)
            let names=DisplayNames()
            let local=try old.load(names:names)
            let other=try History(base:details.appendingPathComponent("db"),provider:.cline).load(names:names)
            let preview=try local.restoring(other.backup(),policies:[:])
            precondition(preview.added==2 && preview.skipped==0 && preview.conflicts==0)
            precondition(preview.ledger.previewRows.map(\.total).sorted()==[9,120,120])
            try old.commit(preview.ledger,merged:true,names:names,health:Health(),fingerprint:nil,quotaExpiry:nil,resume:nil)
        }
        let archive=legacy.appendingPathComponent("legacy.tphistory")
        let approval=try HistoryBackup163.save(base:mixed,to:archive)
        precondition(approval.count==3)
        let fresh=legacy.appendingPathComponent("fresh")
        for replay in [false,true] {
            let result=try HistoryBackup163.restore(base:fresh,file:archive,approved:approval.digest,paused:[])
            let saved=try Reader(.cline,home:legacy.appendingPathComponent("empty"),storage:fresh).restore(now:Date())
            check(saved,[9,120])
            precondition(Set(saved.rows.map(\.id))==Set(messagesOnly.rows.map(\.id)))
            precondition(result.inserted==(replay ? 0:2) && result.skipped==(replay ? 2:0) && result.conflicts==1)
        }
        print("PASS legacy mixed Cline backup restores message details once on a fresh Mac and reports the summary conflict")
    }
}
