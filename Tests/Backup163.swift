import Darwin
import CryptoKit
import Foundation
import SQLite3
import UsageCore

// Uses two independently seeded Mac-like homes. Never access History.location.
@main enum Backup163 {
    typealias Backup=HistoryBackup163
    enum Failure:Error {case expected,inject}
    static func reject(_ action:()throws->Void)throws {
        do {try action()} catch {return}
        throw Failure.expected
    }
    static func expectVersion(_ action:()throws->Void)throws {
        do {try action()} catch LocalError.unsupportedVersion {return}
        throw Failure.expected
    }
    @MainActor static func checkVersion(_ base:URL,home:URL,summary:Backup.Summary,file:URL) async throws {
        let codex=Provider.codex.rawValue,claude=Provider.claude.rawValue
        let db=base.appendingPathComponent(codex+"/summaries-v2.sqlite")
        do {
            var handle:OpaquePointer?
            defer {sqlite3_close(handle)}
            guard sqlite3_open_v2(db.path,&handle,SQLITE_OPEN_READWRITE,nil)==SQLITE_OK,
                  sqlite3_exec(handle,"PRAGMA user_version=999999",nil,nil,nil)==SQLITE_OK else {throw Failure.expected}
        }
        let original=try Data(contentsOf:db)
        let suite="tp.fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        model.chooseRefresh(.manual)
        let sources=LiveSources(home:home,storage:base,paused:[])
        model.startSetup(.local,sources:sources,excludingLocal:Set(clients).subtracting([codex]))
        defer {if model.connected {model.disconnect()}}
        for _ in 0..<200 where model.loading {try await Task.sleep(for:.milliseconds(20))}
        let index=clients.firstIndex(of:codex)!
        let reading=model.snapshot.readings[index]
        let info=SourceHistory(model,reading)
        precondition(reading.unsupportedHistory && reading.unavailable && !reading.issues.contains("storage"))
        precondition(!info.canClear && info.status==L("历史版本不兼容","Incompatible history version"))
        precondition(model.affectedTools.contains(index))
        let controls=HistoryBackupControls(model:model)
        let version=controls.failure(LocalError.unsupportedVersion)
        precondition(version.contains(L("兼容版本","compatible version")))
        let reader=Reader(.codex,home:home,storage:base)
        for error in [LocalError.invalid,.notPermitted] {
            let failed=reader.failed(error)
            precondition(!failed.unsupportedHistory && failed.issues==["storage"] && controls.failure(error) != version)
            precondition(SourceHistory(model,failed).canClear && failed.clearHistoryWarning==nil)
        }
        let legacy=reader.failed(History.StoreIssue.legacyStore)
        precondition(!legacy.unsupportedHistory && legacy.issues==["unsupported","legacyStore"])
        try expectVersion {_=try Backup.restore(base:base,file:file,approved:summary.digest,paused:[claude])}
        let mixed=controls.trackingNotice(summary.tools)
        precondition(mixed.blocked && mixed.message.contains(codex) && mixed.message.contains(version))
        precondition(mixed.blockingTitle==L("本机历史版本不兼容","Incompatible Local History"))
        precondition(controls.trackingNotice([codex]).blocked)
        let off=controls.trackingNotice([claude])
        precondition(off.blocked && off.message.contains(L("未开启","Tracking off")) && !off.message.contains(L("暂停","Paused")))
        // A compatible source can still be restored if the user pauses the
        // incompatible one. Never silently drop an active tool from a restore.
        let active=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        active.paused=[]
        active.snapshot=Snapshot(clients.map{$0==codex ? reading:Reading(tool:$0,files:1)})
        let ready=HistoryBackupControls(model:active)
        let both=ready.trackingNotice(summary.tools)
        precondition(both.blocked && both.message.contains(codex) && !both.message.contains(claude))
        precondition(!ready.trackingNotice([claude]).blocked)
        active.paused=[codex]
        let skipping=ready.trackingNotice(summary.tools)
        precondition(!skipping.blocked && skipping.message.contains(codex) && !skipping.message.contains(claude))
        await model.pauseSource(index)
        let paused=model.snapshot.readings[index]
        precondition(paused.paused && paused.unsupportedHistory && SourceHistory(model,paused).canClear)
        precondition(paused.clearHistoryWarning==version)
        let stopped=controls.trackingNotice(summary.tools)
        precondition(stopped.blocked && stopped.message.contains(L("暂停","Paused")) && stopped.message.contains(L("未开启","Tracking off")))
        model.disconnect()
        let reopened=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        reopened.connect(using:LiveSources(home:home,storage:base,paused:reopened.paused))
        defer {reopened.disconnect()}
        for _ in 0..<200 where reopened.loading {try await Task.sleep(for:.milliseconds(20))}
        let unchecked=reopened.snapshot.readings[index]
        precondition(unchecked.paused && !unchecked.unsupportedHistory && SourceHistory(reopened,unchecked).canClear)
        precondition(unchecked.clearHistoryWarning?.contains(L("未核实","hasn’t verified"))==true)
        await reopened.pauseEverything()
        let suspended=HistoryBackupControls(model:reopened).trackingNotice(summary.tools)
        precondition(suspended.blocked && suspended.message.contains(PreferencePane.data.title))
        let after=try Data(contentsOf:db)
        precondition(after==original)
        print("PASS incompatible history preserved, ordinary storage errors and tracking choices remain distinct")
    }
    static func checkIndexVersion(_ base:URL,home:URL,summary:Backup.Summary,file:URL)throws {
        let dir=base.appendingPathComponent(Provider.codex.rawValue)
        let index=dir.appendingPathComponent("display.json")
        let db=dir.appendingPathComponent("summaries-v2.sqlite")
        let original=try Data(contentsOf:db)
        let output=base.deletingLastPathComponent().appendingPathComponent("future-index.tphistory")
        var future=try JSONSerialization.jsonObject(with:Data(contentsOf:index)) as! [String:Any]
        future["version"]=2
        future["newMetadata"]="KEEP"
        // A newer index may still decode as v1, or it may have changed shape.
        for bytes in [try JSONSerialization.data(withJSONObject:future),Data(#"{"version":2,"newMetadata":"KEEP"}"#.utf8)] {
            try bytes.write(to:index)
            try expectVersion {_=try Reader(.codex,home:home,storage:base).read()}
            try expectVersion {_=try Backup.save(base:base,to:output)}
            try expectVersion {_=try Backup.restore(base:base,file:file,approved:summary.digest,paused:[Provider.claude.rawValue])}
            let preserved=try Data(contentsOf:index),ledger=try Data(contentsOf:db)
            precondition(preserved==bytes && ledger==original && !FileManager.default.fileExists(atPath:output.path))
        }
        // Size limits must stop a scan before it replaces an unreadable
        // index, even when that index came from a future release.
        let large=Data(#"{"version":2,"newMetadata":"KEEP"}"#.utf8)+Data(repeating:32,count:History.indexByteLimit)
        try large.write(to:index)
        do {
            _=try Reader(.codex,home:home,storage:base).read()
            throw Failure.expected
        } catch LocalError.tooLarge {}
        let preserved=try Data(contentsOf:index),ledger=try Data(contentsOf:db)
        precondition(preserved==large && ledger==original)
        // Missing or damaged caches can still be regenerated from the ledger.
        try FileManager.default.removeItem(at:index)
        for damaged in [nil,Data("{".utf8),Data(#"{"version":1}"#.utf8)] as [Data?] {
            try damaged?.write(to:index)
            let reading=try Reader(.codex,home:home,storage:base).read().reading
            let rebuilt=try JSONDecoder().decode(HistoryIndex.self,from:Data(contentsOf:index))
            precondition(reading.events==1 && rebuilt.count==1 && rebuilt.version==1)
        }
        print("PASS future display indexes survive scans and backup operations, damaged indexes still rebuild")
    }
    static func expectLegacy(_ action:()throws->Void)throws {
        do {try action()} catch Backup.Failure.legacyRestore {return}
        throw Failure.expected
    }
    static func disputedHistory(_ root:URL)throws {
        let base=root.appendingPathComponent("disputed-source")
        let target=root.appendingPathComponent("disputed-device")
        let file=root.appendingPathComponent("disputed.tphistory")
        func seed(_ dir:URL,_ id:String,conflicts:[String]=[])throws->Ledger {
            let history=try History(base:dir,provider:.claude), names=DisplayNames()
            var book=try history.load(names:names)
            let event=Usage(id:id,date:Date(timeIntervalSince1970:1_730_000_000),
                            project:"/test/SharedProject",session:"session",model:"claude-sonnet-4-5",
                            total:1245,cached:300,written:120,output:80)
            try book.merge(ParseReport(rows:[event],conflicts:conflicts),from:.claude)
            try history.commit(book,merged:true,names:names,health:Health(),fingerprint:nil,quotaExpiry:nil,resume:nil)
            return book
        }
        let book=try seed(base,"valid",conflicts:["unresolved"])
        let summary=try Backup.save(base:base,to:file)
        precondition(summary.count==1 && book.conflictedCount==1)
        func restore(_ dir:URL)throws->Backup.Result {
            try Backup.restore(base:dir,file:file,approved:summary.digest,paused:[])
        }
        let first=try restore(target)
        precondition(first.inserted==1 && first.skipped==0 && first.conflicts==0 && first.unresolved==1)
        let replay=try restore(target)
        precondition(replay.inserted==0 && replay.skipped==1 && replay.conflicts==0 && replay.unresolved==1,
                     "A repeated dispute marker counted as a second skipped record")
        let mixed=root.appendingPathComponent("disputed-mixed")
        _=try seed(mixed,"other")
        let merged=try restore(mixed)
        let stored=try History(base:mixed,provider:.claude).load(names:DisplayNames())
        precondition(merged.inserted==1 && merged.skipped==0 && merged.conflicts==0 && merged.unresolved==1)
        precondition(stored.count==2 && stored.conflictedCount==1)
        let localEvent=root.appendingPathComponent("disputed-local-event")
        let local=try seed(localEvent,"unresolved")
        let collision=try restore(localEvent)
        let protected=try History(base:localEvent,provider:.claude).load(names:DisplayNames())
        precondition(collision.inserted==1 && collision.skipped==0 && collision.conflicts==1 && collision.unresolved==0)
        precondition(protected.count==2 && protected.conflictedCount==0 && local.previewRows.allSatisfy{protected.previewRows.contains($0)})
        let localDispute=root.appendingPathComponent("disputed-local-marker")
        let prior=try seed(localDispute,"other",conflicts:["valid"])
        let blocked=try restore(localDispute)
        let unchanged=try History(base:localDispute,provider:.claude).load(names:DisplayNames())
        precondition(blocked.inserted==0 && blocked.skipped==0 && blocked.conflicts==1 && blocked.unresolved==1)
        let sameHistory=try unchanged.saved()==prior.saved()
        precondition(sameHistory && unchanged.conflictedCount==1)
        let native=try book.restoring(book.backup(),policies:[:])
        precondition(native.added==0 && native.skipped==2 && native.conflicts==0)
        print("PASS backup counts records separately from unresolved disputes and retains same-ID warnings")
    }
    // Opt in because this exercises real SQLite and .tphistory I/O at scale.
    // The destination has already read a duplicate, a conflict and a newer row.
    static func largeMerge(_ root:URL)throws {
        let base=root.appendingPathComponent("large-source")
        let target=root.appendingPathComponent("large-device")
        let file=root.appendingPathComponent("large.tphistory")
        let count=140_000
        func event(_ n:Int,total:Int=1245)->Usage {
            Usage(id:"response-\(n)",date:Date(timeIntervalSince1970:1_730_000_000+Double(n)*10),
                  project:"/test/SharedProject",session:"session-\(n/100)",model:"claude-sonnet-4-5",
                  total:total,cached:300,written:120,output:80)
        }
        func seed(_ dir:URL,_ events:[Usage])throws->Ledger {
            let history=try History(base:dir,provider:.claude)
            let names=DisplayNames()
            var book=try history.load(names:names)
            try book.merge(ParseReport(rows:events),from:.claude)
            try history.commit(book,merged:true,names:names,health:Health(),fingerprint:nil,quotaExpiry:nil,resume:nil)
            return book
        }
        let size=try seed(base,(0..<count).map{event($0)}).saved().count
        // Plain Claude rows use the original ledger encoding in the old
        // intermediate archive. Cross its limit without padding the file.
        precondition(size>32*1024*1024)
        let local=try seed(target,[event(0),event(1,total:1500),event(count,total:1800)])
        let summary=try Backup.save(base:base,to:file)
        precondition(summary.count==count && summary.tools==[Provider.claude.rawValue])
        print("Large backup verified · \(count) Claude rows · \(size) ledger bytes")
        func checkTarget()throws->Data {
            let merged=try History(base:target,provider:.claude).load(names:DisplayNames())
            precondition(merged.count==count+1 && local.previewRows.allSatisfy{merged.previewRows.contains($0)})
            precondition(merged.previewRows.reduce(0){$0+$1.total}==(count-1)*1245+1500+1800)
            return Data(SHA256.hash(data:try merged.saved()))
        }
        let merged=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[])
        precondition(merged.inserted==count-2 && merged.skipped==1 && merged.conflicts==1)
        let first=try checkTarget()
        let replay=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[])
        precondition(replay.inserted==0 && replay.skipped==count-1 && replay.conflicts==1)
        let second=try checkTarget()
        precondition(first==second)
        print("PASS large backup merges into existing history, preserves local conflicts and replays unchanged")
    }
    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        let fm=FileManager.default
        let args=CommandLine.arguments
        let child=args.count==3 && args[1]=="--interrupt"
        let runID=child ? UUID(uuidString:args[2])! : UUID()
        let root=Sample.fixtureRoot
            .appendingPathComponent("tp-backup-"+runID.uuidString,isDirectory:true)
        let base=root.appendingPathComponent("archive")
        let target=root.appendingPathComponent("device")
        let file=root.appendingPathComponent("backup.tphistory")
        let interrupted=root.appendingPathComponent("interrupted")
        if child {
            let approval=try Backup.inspect(file)
            _=try Backup.restore(base:interrupted,file:file,approved:approval.digest,paused:[]) {step in
                if step==1 {_exit(73)} // No catch, defer, or other in-process cleanup.
            }
            throw Failure.expected
        }
        defer {try? fm.removeItem(at:root)}
        func interrupt()throws {
            let process=Process()
            process.executableURL=URL(fileURLWithPath:args[0])
            process.arguments=["--interrupt",runID.uuidString]
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationReason == .exit && process.terminationStatus==73)
        }
        func seed(_ dir:URL,_ ids:[Int],claude:Bool,tier:String?=nil) throws {
            let home=root.appendingPathComponent(dir.lastPathComponent+"-home")
            let log=home.appendingPathComponent(".codex/sessions/rollout-test.jsonl")
            let extra=home.appendingPathComponent(".claude/projects/test/claude.jsonl")
            for item in [log,extra] {try fm.createDirectory(at:item.deletingLastPathComponent(),withIntermediateDirectories:true)}
            var lines=[#"{"type":"session_meta","payload":{"id":"case","cwd":"/test/SharedProject"}}"#]
            if let tier {
                lines.append(#"{"type":"event_msg","timestamp":"2025-03-01T22:00:00Z","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"\#(tier)"}}}"#)
            }
            for n in ids {
                lines.append(#"{"type":"token_usage_record","timestamp":"2025-03-02T00:00:0\#(n)Z","payload":{"response_id":"id\#(n)","model":"gpt-5.6","usage":{"input_tokens":10,"cached_input_tokens":2,"output_tokens":\#(n+1)}}}"#)
            }
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:log)
            let c=try Reader(.codex,home:home,storage:dir).read()
            precondition(c.reading.events==ids.count)
            if claude {
                let line = #"{"type":"assistant","sessionId":"two","uuid":"test","cwd":"/test/SharedProject","timestamp":"2025-03-02T00:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"MUST_NOT_EXPORT"}],"model":"claude-sonnet-4-5","id":"test","usage":{"speed":"fast","cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":1},"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5}}}"#
                try Data((line+"\n").utf8).write(to:extra)
                let a=try Reader(.claude,home:home,storage:dir).read()
                precondition(a.reading.events==1)
                let h=try History(base:dir,provider:.codex)
                let names=DisplayNames()
                let book=try h.load(names:names)
                var health=h.index!.health
                health.archiveTimeKeys=Set(book.previewRows.map(\.id))
                try h.commit(book,merged:true,names:names,health:health,fingerprint:nil,quotaExpiry:nil,resume:nil)
            }
        }
        func rows(_ dir:URL,_ provider:Provider = .codex)throws->Reading {
            try Reader(provider,home:root.appendingPathComponent("empty"),storage:dir).restore(now:Date())
        }
        try disputedHistory(root)
        try seed(base,[0,1],claude:true,tier:"priority")
        try seed(target,[1,2],claude:false,tier:"flex")
        // Per-Mac phone rules must neither travel with history nor be replaced on restore.
        let localRules=target.appendingPathComponent("quota-alerts.json")
        let localBytes=Data(#"{"marker":"DESTINATION_ONLY"}"#.utf8)
        try localBytes.write(to:localRules)
        try Data(#"{"marker":"MUST_NOT_EXPORT_PHONE_RULES"}"#.utf8)
            .write(to:base.appendingPathComponent("quota-alerts.json"))
        try Data("MUST_NOT_EXPORT_DAMAGED".utf8).write(to:base.appendingPathComponent("quota-alerts.json.damaged-fixture"))
        let existing=try rows(target)
        let summary=try Backup.save(base:base,to:file)
        precondition(summary.count==3 && summary.tools.count==2)
        let data=try Data(contentsOf:file)
        let text=String(decoding:data,as:UTF8.self)
        precondition(!text.contains("MUST_NOT_EXPORT") && !text.contains("/test/") && text.contains("SharedProject"))
        // A valid outer checksum does not make an impossible or unrelated
        // price annotation safe. Also exercise a pre-supplement v1 file.
        let prefix=Data("TokenPreview-History-1\n".utf8)
        let envelope=try JSONSerialization.jsonObject(with:data.dropFirst(prefix.count).dropLast(32)) as! [String:Any]
        let records=envelope["records"] as! [[String:Any]]
        let position=records.firstIndex{$0["tool"] as? String==Provider.claude.rawValue}!
        let annotations=records[position]["pricing"] as! [String:[String:Any]]
        let key=annotations.keys.first!
        precondition(annotations.count==1 && Set(annotations[key]!.keys)==["duration","speed"])
        precondition(!text.contains("thread_settings") && !text.contains("service_tier"))
        let alternate=root.appendingPathComponent("variant.tphistory")
        func variant(_ fields:[[String:Any]],version:Int=1)throws {
            var copy=envelope
            copy["version"]=version
            copy["records"]=fields
            var payload=prefix
            payload.append(try JSONSerialization.data(withJSONObject:copy))
            payload.append(contentsOf:SHA256.hash(data:payload))
            try payload.write(to:alternate)
        }
        let future=root.appendingPathComponent("future")
        try seed(future,[3],claude:false)
        try await checkVersion(future,home:root.appendingPathComponent("empty"),summary:summary,file:file)
        let futureIndex=root.appendingPathComponent("future-index")
        try seed(futureIndex,[3],claude:false)
        try checkIndexVersion(futureIndex,home:root.appendingPathComponent("empty"),summary:summary,file:file)
        try variant(records,version:2)
        try expectVersion {_=try Backup.inspect(alternate)}
        do {
            var wrong=records
            let bytes=Data(base64Encoded:records[position]["ledger"] as! String)!
            var ledger=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
            ledger["version"]=999999
            wrong[position]["ledger"]=try JSONSerialization.data(withJSONObject:ledger).base64EncodedString()
            try variant(wrong)
            try expectVersion {_=try Backup.inspect(alternate)}
            var damaged=try Data(contentsOf:alternate)
            damaged[damaged.count-1] ^= 1
            try damaged.write(to:alternate)
            do {_=try Backup.inspect(alternate);throw Failure.expected} catch Backup.Failure.invalid {}
        }
        do {
            let encoded=Data(base64Encoded:records[position]["ledger"] as! String)!
            var ledger=try JSONSerialization.jsonObject(with:encoded) as! [String:Any]
            ledger["updated"] = -1_000_000_000  // Before 1970 in Foundation reference seconds.
            let altered=try Ledger.restore(JSONSerialization.data(withJSONObject:ledger))
            let canonical=try altered.saved()
            var bad=records
            bad[position]["ledger"]=canonical.base64EncodedString()
            try variant(bad)
            precondition((try? Backup.inspect(alternate))==nil,
                         "Inspection must reject impossible ledger dates before any target is chosen")
        }
        do {
            let restricted=root.appendingPathComponent("restricted")
            try seed(restricted,[3],claude:false)
            let store=try History(base:restricted,provider:.codex), names=DisplayNames()
            var local=try store.load(names:names)
            let original=try local.saved()
            let excludedProject=local.previewRows.first!.project
            local.remove(.excludeProject(excludedProject))
            precondition(local.count==0 && local.hasState)
            // A write must not create a sidecar which the same reader would
            // discard, nor commit the new SQLite rows ahead of that rejection.
            let huge=String(repeating:"x",count:16*1024*1024)
            var rejected=false
            do {try store.commit(local,merged:true,names:names,health:Health(),fingerprint:huge,quotaExpiry:nil,resume:nil)}
            catch LocalError.tooLarge {rejected=true}
            let retained=try History(base:restricted,provider:.codex).load(names:DisplayNames()).saved()
            precondition(rejected && retained==original,"Oversized index replaced the last readable history")
            try store.commit(local,merged:true,names:names,health:Health(),fingerprint:nil,quotaExpiry:nil,resume:nil)
            let result=try Backup.restore(base:restricted,file:file,approved:summary.digest,paused:[])
            precondition(result.inserted==1 && result.skipped==2 && result.conflicts==0,
                         "Rows excluded by project count once, even on a fresh destination")
        }
        print("PASS preflight checks ledger dates, index size before committing, and exact excluded-project counts")
        for invalid in [["missing":["speed":"fast"]], [key:["speed":"flex"]],
                        [key:["duration":["hours":["_0":2]]]]] as [[String:[String:Any]]] {
            var fields=records
            fields[position]["pricing"]=invalid
            try variant(fields)
            try reject {_=try Backup.inspect(alternate)}
        }
        try variant(records.map{var row=$0;row["pricing"]=nil;return row})
        let oldFormat=try Backup.inspect(alternate)
        let oldTarget=root.appendingPathComponent("old-format")
        let imported=try Backup.restore(base:oldTarget,file:alternate,approved:oldFormat.digest,paused:[])
        let unannotated=try rows(oldTarget,.claude)
        precondition(imported.inserted==3 && unannotated.events==1 && unannotated.rows[0].hourWrite==nil && unannotated.rows[0].pricingSpeed==nil)
        print("PASS legacy backups, known measurement fields only, orphan keys and impossible pricing metadata rejected")
        try reject {_=try Backup.save(base:target,to:file)}
        let unchanged=try Data(contentsOf:file)
        precondition(unchanged==data)
        print("PASS two SQLite providers, project display labels only, no overwrite")
        var broken=data
        broken[broken.count-3] ^= 1
        let bad=root.appendingPathComponent("invalid")
        try broken.write(to:bad)
        try reject {_=try Backup.inspect(bad)}
        let link=root.appendingPathComponent("link")
        try fm.createSymbolicLink(at:link,withDestinationURL:file)
        try reject {_=try Backup.inspect(link)}
        try reject {_=try Backup.restore(base:target,file:file,approved:Data(),paused:[])}
        print("PASS corrupt file, symlink and post-approval replacement refused")
        var injected=false
        try reject {
            _=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[]) {step in
                if step==1 {injected=true;throw Failure.inject}
            }
        }
        let old=try rows(target)
        precondition(injected && old.total==existing.total && old.events==existing.events)
        print("PASS injected second provider failure rolls back first")

        let firstRun=try Backup.recoverInterruptedRestore(base:interrupted)
        precondition(!firstRun && !fm.fileExists(atPath:interrupted.path))
        try seed(interrupted,[1,2],claude:false)
        let pending=interrupted.appendingPathComponent(".restore-pending")
        let db=Provider.codex.rawValue+"/summaries-v2.sqlite"
        let original=try Data(contentsOf:interrupted.appendingPathComponent(db))
        try interrupt()
        let staged=try Data(contentsOf:pending.appendingPathComponent(db))
        let live=try Data(contentsOf:interrupted.appendingPathComponent(db))
        precondition(staged==original && live != original)
        try reject {_=try Backup.restore(base:interrupted,file:file,approved:summary.digest,paused:[])}
        try reject {_=try Backup.save(base:interrupted,to:root.appendingPathComponent("mixed.tphistory"))}
        let held=root.appendingPathComponent("held")
        try fm.moveItem(at:pending,to:held)
        try fm.createSymbolicLink(at:pending,withDestinationURL:held)
        try reject {_=try Backup.recoverInterruptedRestore(base:interrupted)}
        try fm.removeItem(at:pending)
        try fm.moveItem(at:held,to:pending)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:pending.path)
        try reject {_=try Backup.recoverInterruptedRestore(base:interrupted)}
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:pending.path)
        let startup=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        startup.prepareHistory(at:interrupted)
        precondition(startup.historyRecovered && !startup.historyBlocked)
        let restored=try Data(contentsOf:interrupted.appendingPathComponent(db))
        let againOnLaunch=try Backup.recoverInterruptedRestore(base:interrupted)
        let second=try rows(interrupted,.claude)
        precondition(restored==original && second.events==0 && !againOnLaunch && !fm.fileExists(atPath:pending.path))
        print("PASS process exit after first swap, unsafe pending paths refused, startup restores original files once")

        try interrupt()
        // The first swap already restored id0. Include it in the next
        // source image so the expected count includes that retained record.
        try seed(interrupted,[0,1,2,3],claude:false)
        let newer=try Data(contentsOf:interrupted.appendingPathComponent(db))
        let blocked=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        blocked.prepareHistory(at:interrupted)
        blocked.connect(using:LiveSources(home:root.appendingPathComponent("empty"),storage:interrupted,paused:[]))
        precondition(blocked.historyBlocked && !blocked.historyRecovered && !blocked.loading && !blocked.connected)
        let untouched=try Data(contentsOf:interrupted.appendingPathComponent(db))
        let retained=try Data(contentsOf:pending.appendingPathComponent(db))
        precondition(newer != live && newer==untouched && retained==original)
        print("PASS changed live vault after interruption blocks startup and preserves both versions")

        let legacy=root.appendingPathComponent("legacy")
        try seed(legacy,[1,2],claude:false)
        let scratch=legacy.appendingPathComponent(".restore-"+UUID().uuidString)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let nearMiss=legacy.appendingPathComponent(".restore-"+UUID().uuidString+"-copy")
        try fm.copyItem(at:base,to:nearMiss)
        let staging=legacy.appendingPathComponent(".restore-staging-"+UUID().uuidString)
        try fm.copyItem(at:base,to:staging)
        let noRecovery=try Backup.recoverInterruptedRestore(base:legacy)
        let cleanFile=root.appendingPathComponent("clean.tphistory")
        let clean=try Backup.save(base:legacy,to:cleanFile)
        let duplicate=try Backup.restore(base:legacy,file:cleanFile,approved:clean.digest,paused:[])
        precondition(!noRecovery && clean.count==2 && duplicate.inserted==0)
        print("PASS empty legacy directory, unrelated name and unpublished modern staging leave healthy history usable")

        // The old app staged .restore-UUID/<provider>/summaries-v2.sqlite,
        // then exchanged one whole provider at a time without a journal.
        try seed(scratch,[0,1,2],claude:true)
        let codex=Provider.codex.rawValue
        let oldLive=try Data(contentsOf:legacy.appendingPathComponent(db))
        let incoming=try Data(contentsOf:scratch.appendingPathComponent(db))
        let swap=renamex_np(scratch.appendingPathComponent(codex).path,
                            legacy.appendingPathComponent(codex).path,UInt32(RENAME_SWAP))
        precondition(swap==0 && oldLive != incoming)
        let mixedFile=root.appendingPathComponent("legacy-mixed.tphistory")
        try expectLegacy {_=try Backup.recoverInterruptedRestore(base:legacy)}
        try expectLegacy {_=try Backup.save(base:legacy,to:mixedFile)}
        try expectLegacy {_=try Backup.restore(base:legacy,file:file,approved:summary.digest,paused:[])}
        let upgraded=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        upgraded.prepareHistory(at:legacy)
        upgraded.connect(using:LiveSources(home:root.appendingPathComponent("empty"),storage:legacy,paused:[]))
        precondition(upgraded.historyBlocked && upgraded.legacyRestoreBlocked && !upgraded.historyRecovered && upgraded.accounts.requestsPaused)
        precondition(!upgraded.connected && !upgraded.loading && !fm.fileExists(atPath:mixedFile.path))
        let keptLive=try Data(contentsOf:legacy.appendingPathComponent(db))
        let keptOld=try Data(contentsOf:scratch.appendingPathComponent(db))
        precondition(keptLive==incoming && keptOld==oldLive)
        precondition(fm.fileExists(atPath:scratch.appendingPathComponent(Provider.claude.rawValue+"/summaries-v2.sqlite").path))
        print("PASS legacy partial swap blocks startup, backup and restore while preserving both copies")

        let partial=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[Provider.claude.rawValue])
        let mixed=try rows(target)
        precondition(partial.inserted==1 && partial.paused==1 && mixed.events==3 && mixed.total==36)
        precondition(mixed.rows.filter(\.archiveTime).count==1)
        let afterMerge=try History(base:target,provider:.codex).load(names:DisplayNames())
        precondition(afterMerge.previewRows.sorted{$0.total<$1.total}.map(\.pricingSpeed)==["fast","flex","flex"])
        let full=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[])
        let claude=try rows(target,.claude)
        precondition(claude.events==1 && full.inserted==1)
        precondition(claude.rows.first?.pricingSpeed=="fast" && claude.rows.first?.hourWrite==1)
        let again=try Backup.restore(base:target,file:file,approved:summary.digest,paused:[])
        precondition(again.inserted==0)
        let afterAgain=try History(base:target,provider:.codex).load(names:DisplayNames())
        precondition(afterMerge.previewPricing==afterAgain.previewPricing)
        print("PASS preserved local and imported speed tiers and one-hour cache writes on clean, merged and repeated restores")
        let afterRestore=try Data(contentsOf:localRules)
        precondition(afterRestore==localBytes && !text.contains("quota-alerts.json"))
        print("PASS mobile notification settings excluded from history backup, destination unchanged after repeated restores")
        print("PASS older history adds missing rows, preserves newer local data, archive timestamps, paused source and deduplication")
        let concurrent=root.appendingPathComponent("concurrent")
        try seed(concurrent,[2],claude:false)
        try reject {
            _=try Backup.restore(base:concurrent,file:file,approved:summary.digest,paused:[]) {step in
                if step==0 {try seed(concurrent,[2,3],claude:false)}
            }
        }
        let latest=try rows(concurrent)
        precondition(latest.events==2 && latest.total==27)
        print("PASS post-staging changes are preserved and abort the swap")

        let cache=root.appendingPathComponent("live")
        let suite="tp.fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        let model=Model(preferences:prefs,accounts:accounts)
        model.chooseRefresh(.manual)
        model.updateRules{$0.exclude(Provider.claude.rawValue,from:.distantPast,until:.distantFuture)}
        model.connect(using:LiveSources(home:root.appendingPathComponent("empty"),storage:cache,paused:[]))
        defer {model.disconnect()}
        for _ in 0..<200 where model.loading {try await Task.sleep(for:.milliseconds(20))}
        precondition(model.connected && model.snapshot.events.isEmpty)
        let result=try await model.withHistoryPaused {
            try Backup.restore(base:cache,file:file,approved:summary.digest,paused:[])
        }
        for _ in 0..<200 where model.originalSnapshot.events.count<3 {try await Task.sleep(for:.milliseconds(20))}
        precondition(result.inserted==3 && model.originalSnapshot.events.count==3 && model.snapshot.events.count==2)
        precondition(!model.clearing && model.refreshPolicy == .manual)
        print("PASS manual refresh restores visible cache and keeps device exclusions without login or network")
        do {
            try await model.withHistoryPaused {throw Backup.Failure.rollback}
            throw Failure.expected
        } catch Backup.Failure.rollback {}
        model.recount()
        precondition(model.historyBlocked && model.accounts.requestsPaused && !model.connected && !model.loading)
        print("PASS ambiguous rollback keeps current-session readers, export and refresh stopped")

        // Switch immediately, before the first restored preview can be
        // published. Cancelling an automatic scan must not cancel the preview.
        let other=root.appendingPathComponent("switch")
        let switched=Model(accounts:AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()}))
        let optOut=Set(clients).subtracting([Provider.codex.rawValue,Provider.claude.rawValue])
        switched.startSetup(.local,sources:LiveSources(home:root.appendingPathComponent("empty"),storage:other,paused:[]),excludingLocal:optOut)
        defer {switched.disconnect()}
        for _ in 0..<200 where switched.loading {try await Task.sleep(for:.milliseconds(20))}
        precondition(switched.connected && switched.refreshPolicy != .manual && switched.snapshot.events.isEmpty)
        let beforeChecks=switched.sync.checks
        let merged=try await switched.withHistoryPaused {
            try Backup.restore(base:other,file:file,approved:summary.digest,paused:optOut)
        }
        let loadingAfterMerge=switched.loading
        switched.chooseRefresh(.manual)
        for _ in 0..<200 where switched.loading || switched.snapshot.events.count != merged.inserted {
            try await Task.sleep(for:.milliseconds(20))
        }
        precondition(merged.inserted==3 && switched.snapshot.events.count==3,
                     "Switching to manual lost the restored preview (\(switched.snapshot.events.count) rows)")
        precondition(loadingAfterMerge && !switched.loading && switched.waiting.isEmpty)
        precondition(switched.sync.checks.allSatisfy { beforeChecks[$0.key]==$0.value })
        precondition(switched.paused==optOut)
        print("PASS immediate switch to manual keeps restored history, without a new scan or resuming paused tools")
        if ProcessInfo.processInfo.environment["TOUKEN_LARGE_BACKUP_TEST"]=="1" {
            try largeMerge(root)
        }
    }
}
