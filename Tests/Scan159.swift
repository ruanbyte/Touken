import Foundation
import SQLite3
import UsageCore

// All fixtures live under one synthetic home. No user sessions, preferences
// or installed CLIs are needed to reproduce the 0.156 audit cases.
@main @MainActor enum Scan159 {
    static let fm = FileManager.default
    static func main() throws {
        setbuf(stdout,nil)
        let root = Sample.fixtureRoot.appendingPathComponent("scan159-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let home = root.appendingPathComponent("home")
        let active = home.appendingPathComponent(".codex/sessions")
        let archive = home.appendingPathComponent(".codex/archived_sessions")
        try fm.createDirectory(at:archive,withIntermediateDirectories:true)
        let file = archive.appendingPathComponent("rollout-test.jsonl")
        let day = calendar.date(byAdding:.day,value:-2,to:calendar.startOfDay(for:Date()))!
        let ten = calendar.date(bySettingHour:10,minute:0,second:0,of:day)!
        let eleven = ten.addingTimeInterval(3600)
        let today = ten.addingTimeInterval(-3600)
        let yesterday = calendar.date(byAdding:.day,value:-1,to:ten)!.addingTimeInterval(1800)
        var lines = [#"{"type":"session_meta","payload":{"id":"case","cwd":"/test/shared"}}"#]
        for (i,t) in [yesterday,today].enumerated() {
            let stamp = ISO8601DateFormatter().string(from:t)
            lines.append(#"{"type":"token_usage_record","timestamp":"\#(stamp)","payload":{"response_id":"id\#(i)","model":"foo","usage":{"input_tokens":10,"cached_input_tokens":2,"output_tokens":5}}}"#)
        }
        try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:file)
        precondition(Reader.discovered(at:home).contains(0))
        let store = root.appendingPathComponent("storage")
        func check(_ reader:Reader,force:Bool=false)throws {
            let reading = try reader.read(now:ten,force:force).reading
            precondition(reading.events == 2 && reading.total == 30 && !reading.absent,
                         "\(reading.events) \(reading.total) \(reading.issues)")
            precondition(!reading.issues.contains("inaccessible") && reading.retainedRows == 0)
        }
        do {
            let reader = Reader(.codex,home:home,storage:store)
            reader.trackOpenLogs=true
            try check(reader)
            try check(reader)
            precondition(reader.activeLogs.isEmpty,"An archived session was watched as an active log")
        }
        let reader = Reader(.codex,home:home,storage:store)
        reader.trackOpenLogs=true
        try check(reader)
        try fm.createDirectory(at:active,withIntermediateDirectories:true)
        try check(reader)
        let clone = active.appendingPathComponent(file.lastPathComponent)
        try fm.copyItem(at:file,to:clone)
        try check(reader)
        try check(reader,force:true)
        let watched=reader.activeLogs.map(\.id)
        precondition(watched.count==1)
        let unavailable=archive.appendingPathComponent("rollout-old.jsonl.gz")
        try Data().write(to:unavailable)
        let partial=try reader.read(now:ten).reading
        precondition(partial.issues.contains("inaccessible") && partial.events==2)
        precondition(reader.activeLogs.map(\.id)==watched,"An unrelated archive disabled the active log")
        try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:clone.path)
        let denied=try reader.read(now:ten).reading
        precondition(denied.issues.contains("inaccessible") && reader.activeLogs.isEmpty,
                     "A saved cursor kept an unreadable file under observation")
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:clone.path)
        try fm.removeItem(at:archive)
        try check(reader)
        precondition(reader.activeLogs.map(\.id)==watched)
        try fm.moveItem(at:active,to:archive)
        try check(reader)
        precondition(reader.activeLogs.isEmpty,"Moving the active root left an old log under observation")
        print("PASS Codex archive alone, cached reopen, active + archive overlap, forced scan and moving the only root: 2 rows, 30 tokens")

        let feed = Feed(home:home)
        let first = try feed.refresh(now:ten)!
        let sameMinute = try feed.refresh(now:ten.addingTimeInterval(20))
        precondition(sameMinute == nil)
        let resumed = try feed.refresh(now:eleven)!
        func idle(_ reading:Reading,_ checked:Date?) -> Snapshot? {
            let tick = SourceUpdate(epoch:0,index:0,reading:reading,changed:false,checked:checked,forced:false)
            return LiveSources.nextFrame(first.readings,previous:first,batch:[tick])
        }
        precondition(idle(first.readings[0],nil) == nil)
        precondition(idle(first.readings[0],ten.addingTimeInterval(20)) == nil)
        precondition(idle(Reading(tool:clients[0],issues:["storage"]),eleven) == nil)
        let second = idle(first.readings[0],eleven)!
        precondition(second.captured == resumed.captured && second.history == resumed.history)
        precondition(second.projectedRows == 0 && second.captured == eleven)
        precondition(first.readings.map(\.revision) == second.readings.map(\.revision))
        let model = Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.period = 0
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,
                             report:model.ui.report,names:model.visibleNames)
        }
        model.snapshot = first
        let earlier = try query()
        model.snapshot = second
        let later = try query()
        precondition(earlier.count.total == 15 && later.count.total == 15)
        precondition(earlier.comparison?.totals.amount.value == 15 && later.comparison?.totals.amount.value == 15)
        model.snapshot = first
        model.jump(rows:earlier.rows,bounds:earlier.key.period.bounds,client:0,title:"Codex")
        model.snapshot = second
        let frozen = try query()
        precondition(frozen.captured == ten && frozen.rows.count == 1)
        let rollover = try feed.refresh(now:calendar.date(byAdding:.day,value:1,to:ten)!)!
        precondition(rollover.today == 0 && rollover.projectedRows == 2)
        print("PASS idle comparison 10:00 → 11:00, full yesterday stays 15, unchanged revisions, zero projected rows, frozen report and midnight")
        try verifyAntigravity(home)
        try verifyLegacy(root)
        try verifyActiveLogSelection(root)
        try verifyLongRollout(root)
    }

    static func verifyActiveLogSelection(_ root:URL) throws {
        let home=root.appendingPathComponent("active-monitor")
        let folder=home.appendingPathComponent(".claude/projects/example")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let now=Date().addingTimeInterval(-60)
        let stamp=ISO8601DateFormatter().string(from:now)
        let logs=(0..<6).map{_ in folder.appendingPathComponent(UUID().uuidString+".jsonl")}
        func log(_ i:Int)->URL {logs[i]}
        for i in 0..<6 {
            let line = #"{"type":"assistant","sessionId":"s\#(i)","uuid":"r\#(i)","cwd":"/test/shared","timestamp":"\#(stamp)","message":{"role":"assistant","content":[],"model":"claude-sonnet-4-5","id":"m\#(i)","usage":{"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5}}}"#
            try Data((line+"\n").utf8).write(to:log(i))
            try fm.setAttributes([.modificationDate:now.addingTimeInterval(Double(i))],ofItemAtPath:log(i).path)
        }
        let reader=Reader(.claude,home:home)
        reader.trackOpenLogs=true
        let result=try reader.read()
        precondition(result.reading.events==6 && reader.activeLogs.count==4)
        func setReadable(_ i:Int,_ readable:Bool) throws {
            try fm.setAttributes([.posixPermissions:readable ? 0o600:0],ofItemAtPath:log(i).path)
        }
        func target(_ i:Int) throws -> String {
            let a=try fm.attributesOfItem(atPath:log(i).path)
            return "\(a[.systemNumber] as! NSNumber):\(a[.systemFileNumber] as! NSNumber)"
        }
        let ids=try (0..<6).map(target)
        precondition(reader.activeLogs.map(\.id)==[5,4,3,2].map{ids[$0]})
        try setReadable(5,false)
        let blocked=try reader.read()
        precondition(blocked.reading.issues.contains("inaccessible"))
        precondition(reader.activeLogs.map(\.id)==[4,3,2,1].map{ids[$0]},"An unreadable cursor occupied a live slot")
        for i in 2...4 {try setReadable(i,false)}
        _=try reader.read()
        precondition(reader.activeLogs.map(\.id)==[ids[1],ids[0]],"All readable logs lost their watches")
        for i in 2...5 {try setReadable(i,true)}
        _=try reader.read()
        precondition(reader.activeLogs.map(\.id)==[5,4,3,2].map{ids[$0]})
        // Exceed the Claude size limit without reading or allocating the sparse extent.
        let length=try Data(contentsOf:log(5)).count
        let sparse=try FileHandle(forWritingTo:log(5))
        defer {try? sparse.close()}
        try sparse.truncate(atOffset:256*1024*1024+1)
        try setReadable(5,false)
        let capped=try reader.read()
        precondition(capped.reading.issues.contains("capacity"))
        precondition(reader.activeLogs.map(\.id)==[4,3,2,1].map{ids[$0]},"An oversized denied log kept its watch")
        try setReadable(5,true)
        try sparse.truncate(atOffset:UInt64(length))
        try sparse.close()
        _=try reader.read()
        precondition(reader.activeLogs.map(\.id)==[5,4,3,2].map{ids[$0]})
        print("PASS unreadable and oversized logs release slots, readable logs resume in recency order")
        let recent=reader.activeLogs[0],queue=DispatchQueue(label:"test.log-watch")
        guard let good=recent.watch(on:queue,changed:{}) else {preconditionFailure("Missing active log")}
        good.cancel()
        let latest=log(5),moved=home.appendingPathComponent("moved")
        // Write after discovery and before arming. Catch-up belongs on the
        // source queue after registration, even if no further event arrives.
        let writer=try FileHandle(forWritingTo:latest)
        try writer.seekToEnd()
        try writer.write(contentsOf:Data("\n".utf8))
        let caught=DispatchSemaphore(value:0)
        guard let armed=recent.watch(on:queue,changed:{
            dispatchPrecondition(condition:.onQueue(queue))
            caught.signal()
        }) else {preconditionFailure("Missing watch for a growing log")}
        precondition(caught.wait(timeout:.now()+2) == .success,"Missed the append before registration")
        armed.cancel()
        try writer.close()
        try fm.linkItem(at:latest,to:moved)
        precondition(recent.watch(on:queue,changed:{})==nil)
        try fm.removeItem(at:latest)
        try fm.createSymbolicLink(at:latest,withDestinationURL:moved)
        precondition(recent.watch(on:queue,changed:{})==nil)
        try fm.removeItem(at:latest)
        try fm.copyItem(at:moved,to:latest)
        precondition(recent.watch(on:queue,changed:{})==nil,"A replacement inherited the old watch")
        print("PASS four most recent Claude logs, no archive, linked file or replaced file")
    }

    // A session can grow past the read slice without any record being too
    // large. Split a usage record across the cut, then append to the file.
    static func verifyLongRollout(_ root:URL) throws {
        let home=root.appendingPathComponent("long")
        let dir=home.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let file=dir.appendingPathComponent("rollout-long.jsonl")
        let stamp=ISO8601DateFormatter().string(from:Date().addingTimeInterval(-60))
        func usage(_ n:Int)->Data {
            Data((#"{"type":"token_usage_record","timestamp":"\#(stamp)","payload":{"response_id":"r\#(n)","model":"foo","usage":{"input_tokens":\#(n),"output_tokens":5}}}"#+"\n").utf8)
        }
        try Data((#"{"type":"session_meta","payload":{"id":"long","cwd":"/test"}}"#+"\n").utf8).write(to:file)
        let writer=try FileHandle(forWritingTo:file)
        defer {try? writer.close()}
        let start=try writer.seekToEnd()
        let chunk=512*1024
        func padding(_ count:Int)->Data {
            let prefix="{\"type\":\"response_item\",\"payload\":{\"text\":\"",suffix="\"}}\n"
            return Data((prefix+String(repeating:"x",count:count-prefix.utf8.count-suffix.utf8.count)+suffix).utf8)
        }
        try writer.write(contentsOf:usage(1))
        let pad=padding(chunk)
        for _ in 0..<511 {try writer.write(contentsOf:pad)}
        try writer.write(contentsOf:padding(chunk-usage(1).count-20))
        let boundary=try writer.offset()
        precondition(boundary == start+256*1024*1024-20)
        try writer.write(contentsOf:usage(2))
        let scanner=FolderScanner()
        let first=try scanner.scan(dir,provider:.codex,includeCompressed:true)
        precondition(first.issues == [.capacity] && first.report?.rows.map(\.total)==[6])
        let second=try scanner.scan(dir,provider:.codex,includeCompressed:true)
        precondition(second.issues.isEmpty && second.report?.rows.map(\.total)==[7])
        precondition(second.bytesRead<65536)
        let reader=Reader(.codex,home:home)
        let initial=try reader.read().reading
        precondition(initial.total==13 && initial.events==2 && !initial.issues.contains("capacity"))
        try writer.write(contentsOf:usage(3))
        let updated=try reader.read().reading
        precondition(updated.total==21 && updated.events==3 && reader.bytesRead<65536)
        let replay=try reader.read(force:true).reading
        precondition(replay.total==21 && replay.events==3 && !replay.issues.contains("capacity"))
        print("PASS long Codex session: split record, bounded continuation, append, forced replay")
    }

    static func verifyLegacy(_ root:URL) throws {
        let base = root.appendingPathComponent("legacy")
        let folder = base.appendingPathComponent(clients[0])
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let legacy = folder.appendingPathComponent("summaries-v1.json")
        let bytes = Data("{}".utf8)
        try bytes.write(to:legacy)
        let feed = Feed(home:root.appendingPathComponent("empty"),storage:base,paused:Set(clients.dropFirst()))
        let r = try feed.refresh()!.readings[0]
        precondition(r.issues == ["unsupported","legacyStore"] && r.unavailable)
        do {
            try CacheControl.clear(clients[0],in:base) {_ in preconditionFailure("unexpected move")}
            preconditionFailure("unexpected clear")
        } catch LocalError.notPermitted {}
        let after = try Data(contentsOf:legacy)
        precondition(after == bytes && !fm.fileExists(atPath:folder.appendingPathComponent("summaries-v2.sqlite").path))
        print("PASS unrecognized v1 history identified separately, no read migration or removal")
    }

    static func verifyAntigravity(_ home:URL) throws {
        let folder = home.appendingPathComponent("Library/Application Support/orca/agy-sessions")
        func fixture(_ path:URL,_ i:Int) throws {
            let response = String(format:"%03d",i).utf8.map{String(format:"%02X",$0)}.joined()
            var db:OpaquePointer?
            defer {sqlite3_close(db)}
            guard sqlite3_open(path.path,&db) == SQLITE_OK,sqlite3_exec(db,"""
                CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
                CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
                INSERT INTO steps VALUES(1,X'0A060880E2CFAA06');
                INSERT INTO gen_metadata VALUES(1,X'0A0F220D10071805200228045A03\(response)120101');
                """,nil,nil,nil) == SQLITE_OK else {throw LocalError.invalid}
        }
        let reader = Reader(.antigravity,home:home)
        try fm.createDirectory(at:folder.appendingPathComponent("empty"),withIntermediateDirectories:true)
        var seen = 0
        for count in [0,123,124,200] {
            for i in seen..<count {
                let dir = folder.appendingPathComponent("\(i)/conversations")
                try fm.createDirectory(at:dir,withIntermediateDirectories:true)
                try fixture(dir.appendingPathComponent(UUID().uuidString+".db"),i)
            }
            seen = count
            let dirs = Reader.directories(.antigravity,home:home).filter{$0.contains("agy-sessions/")}
            precondition(dirs.count == count,"\(count) expected, \(dirs.count) found")
            let r = try reader.read().reading
            precondition(r.files == count && r.total == count*18 && !r.issues.contains("capacity"),
                         "\(r.files) \(r.total) \(r.issues)")
        }
        let duplicate = folder.appendingPathComponent("duplicate/conversations")
        try fm.copyItem(at:folder.appendingPathComponent("0"),to:duplicate.deletingLastPathComponent())
        let repeated = try reader.read().reading
        precondition(repeated.files == 201 && repeated.events == 200 && repeated.total == 3600)
        let denied = folder.appendingPathComponent("denied/conversations")
        try fm.createDirectory(at:denied,withIntermediateDirectories:true)
        try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:denied.path)
        defer {try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:denied.path)}
        let partial = try reader.read().reading
        precondition(partial.issues.contains("inaccessible") && partial.total == 3600)
        print("PASS Antigravity 0/123/124/200 directories, 200 distinct SQLite conversations (3600 tokens), empty folder, duplicate, denied path marked incomplete")
    }
}
