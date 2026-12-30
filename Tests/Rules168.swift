import AppKit
import Foundation
import UsageCore

@main @MainActor enum Rules168 {
    static func waitUntil(_ ready:()->Bool,line:UInt=#line) async throws {
        for _ in 0..<240 {
            if ready() {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        preconditionFailure("Timed out waiting for the synthetic source",line:line)
    }
    static func main() async throws {
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        if ProcessInfo.processInfo.environment["TOKEN_PREVIEW_MEASURE_RULES"]=="1" {
            try projectionTiming()
        }
        try filters()
        try await damagedAndInterrupted()
        try await pauseAndBackup()
    }
    static func projectionTiming() throws {
        let now=Date()
        let source=try Sample.history(at:now,count:12000)
        let i=source.readings.indices.max { source.readings[$0].events < source.readings[$1].events }!
        var raw=source.readings
        let row=raw[i].rows.removeLast()
        raw[i].total-=row.total
        let snapshot=Snapshot(raw,now:now)
        var rules=LocalRules()
        rules.groups=[.init(title:"合并",keys:[row.origin.key])]
        rules.exclude(nil,from:row.date.addingTimeInterval(-3600),until:row.date)
        let visible=rules.project(snapshot)
        var added=source.readings[i]
        added.appendedTo=raw[i].revision
        added.revision=UUID()
        func timed(_ title:String,_ work:()->Snapshot) -> Snapshot {
            let start=Date()
            let result=work()
            print(title,"ms",Date().timeIntervalSince(start)*1000,"projected",result.projectedRows)
            return result
        }
        print("Fixture rows",snapshot.events.count)
        func check(_ reading:Reading,changed:Bool) -> Snapshot {
            let item=SourceUpdate(epoch:0,index:i,reading:reading,changed:changed,checked:now.addingTimeInterval(60),forced:false)
            return rules.refreshed([item],raw:snapshot,visible:visible,paused:[])!.1
        }
        let idle=timed("idle") {check(raw[i],changed:false)}
        let append=timed("append") {check(added,changed:true)}
        let rebuilt=timed("rebuild") {rules.project(source)}
        precondition(idle.projectedRows==0 && append.projectedRows==1 && append.history==rebuilt.history)
        precondition(append.events.map(\.id)==rebuilt.events.map(\.id) && append.names==rebuilt.names)
        rules.exclusions=[]
        let changed=timed("rule change") {rules.project(source)}
        precondition(changed.history==source.history)
    }

    static func filters() throws {
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let day=calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:10))!
        let decoder=JSONDecoder(), names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings=clients.map{Reading(tool:$0,files:1)}
        for (id,project,model) in [("old","A","One"),("new","B","Two")] {
            let row:[String:Any]=["id":id,"provider":clients[1],"scope":"synthetic","project":project,
                                  "session":id,"date":day.timeIntervalSince1970,"total":100,"model":model]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[1].rows.append(MeasureRow(entry,names))
            readings[1].total+=100
            readings[1].incomplete+=1
        }
        let snapshot=Snapshot(readings,now:day.addingTimeInterval(60))
        m.snapshot=snapshot
        m.range(0)
        m.ui.page = .activity
        m.ui.filter=SelectionScope(client:1,project:"A")
        m.search="One"
        func verify(_ count:Int=1) throws {
            let query=try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames)
            let data=try ActivityExport(events:query.matches,name:m.name).data(.json)
            precondition(m.search=="One" && m.ui.filter.client==1 && query.matches.count==count)
            precondition(!String(decoding:data,as:UTF8.self).contains("Two"))
        }
        try verify()
        m.updateRules{$0.exclude(clients[0],from:day.addingTimeInterval(-86400*3),until:day.addingTimeInterval(-86400*2))}
        precondition(m.ui.filter.project=="A")
        try verify()
        let rename=LocalRules.Group(title:"Single",keys:["A"])
        m.updateRules{$0.groups=[rename]}
        precondition(m.ui.filter.project==rename.id)
        try verify()
        m.updateRules{$0.groups=[]}
        precondition(m.ui.filter.project=="A")
        try verify()
        m.jump(rows:snapshot.events,bounds:m.periodRange.bounds,client:1,title:"sample")
        m.ui.filter=SelectionScope(client:1,project:"A")
        m.search="One"
        m.updateRules{$0.exclusions=[]}
        precondition(m.ui.report?.rows.count==2)
        try verify()
        m.updateRules{$0.exclude(clients[1],from:day,until:day.addingTimeInterval(1))}
        precondition(m.ui.report?.rows.count==0)
        precondition(m.snapshot.readings[1].incomplete==0 && !m.snapshot.readings[1].partial)
        try verify(0)
        m.returnFromReport()
        try verify(0)
        print("PASS unrelated rule preserves project, search, frozen report and export scope; active exclusion removes matches")

        var r=LocalRules()
        r.beginPause(clients[1],rows:[readings[1].rows[0]],now:day.addingTimeInterval(0.2))
        r.finishPause(clients[1],includeGap:false,now:day.addingTimeInterval(2.7),operation:nil)
        let restored=try JSONDecoder().decode(LocalRules.self,from:JSONEncoder().encode(r))
        precondition(restored.project(snapshot).events.map(\.row.id)==["old"])
        precondition(restored.visible(day.addingTimeInterval(0.1),clients[1],id:"before"))
        precondition(!restored.visible(day.addingTimeInterval(0.3),clients[1],id:"during"))
        precondition(restored.visible(day.addingTimeInterval(2.7),clients[1],id:"after"))
        let legacy=#"{"groups":[],"pausedSince":{},"exclusions":[{"id":"B7B468DE-F653-4355-902C-C55EC9A54C52","start":0,"end":20}]}"#
        let old=try JSONDecoder().decode(LocalRules.self,from:Data(legacy.utf8))
        precondition(old.exclusions.count==1 && !old.visible(Date(timeIntervalSinceReferenceDate:10),clients[1]))
        print("PASS same-second existing ID preserved, new ID excluded, fractional and legacy boundaries intact")

        var before=readings
        before[1].total-=before[1].rows.removeLast().total
        before[1].incomplete-=1
        before[1].revision=UUID()
        var group=LocalRules()
        group.groups=[rename]
        group.beginAll(Set(clients),readings:before,now:day.addingTimeInterval(0.2))
        let bytes=try JSONEncoder().encode(group)
        var restarted=try JSONDecoder().decode(LocalRules.self,from:bytes)
        restarted.finishAll(includeGap:false,now:day.addingTimeInterval(2.7))
        let visible=restarted.project(snapshot)
        precondition(visible.events.map(\.row.id)==["old"] && visible.names[rename.id]=="Single")
        precondition(visible.readings[1].incomplete==1 && visible.readings[1].total==100)
        precondition(restarted.exclusions.count==clients.count && restarted.exclusionGroups.count==1)
        precondition(restarted.exclusions.allSatisfy{$0.seenAtStart != nil})
        func tick(_ at:Date)->(Snapshot,Snapshot)? {
            let update=SourceUpdate(epoch:0,index:1,reading:readings[1],changed:false,checked:at,forced:false)
            return restarted.refreshed([update],raw:snapshot,visible:visible,paused:[])
        }
        let later=day.addingTimeInterval(3600)
        let (raw,idle)=tick(later)!
        precondition(raw.projectedRows==0 && idle.projectedRows==0 && idle.captured==later)
        precondition(idle.names==visible.names && idle.events.map(\.id)==visible.events.map(\.id))
        precondition(idle.readings.map(\.revision)==visible.readings.map(\.revision))
        let (_,tomorrow)=tick(calendar.date(byAdding:.day,value:1,to:day)!)!
        precondition(tomorrow.projectedRows==1 && tomorrow.today==0 && tomorrow.history==100)
        // Exercise the same-day append paths independently of the sample clock.
        let now=Date()
        let oldRaw=Snapshot(before,now:now),oldVisible=restarted.project(oldRaw)
        var more=readings[1]
        more.appendedTo=before[1].revision;more.revision=UUID()
        let change=SourceUpdate(epoch:0,index:1,reading:more,changed:true,checked:now,forced:false)
        let (_,skipped)=restarted.refreshed([change],raw:oldRaw,visible:oldVisible,paused:[])!
        precondition(skipped.projectedRows==0 && skipped.history==100 && skipped.events.map(\.row.id)==["old"])
        restarted.exclusions=[]
        let (_,appended)=restarted.refreshed([change],raw:oldRaw,visible:restarted.project(oldRaw),paused:[])!
        precondition(appended.projectedRows==1 && appended.history==200 && appended.readings[1].incomplete==2)
        precondition(appended.events.map(\.id)==restarted.project(Snapshot(readings,now:now)).events.map(\.id))
        print("PASS group restart preserves same-second IDs, visible diagnostic counts and idle projections across midnight")
    }

    static func damagedAndInterrupted() async throws {
        let id="local.tokenpreview.test."+UUID().uuidString
        let prefs=UserDefaults(suiteName:id)!
        let root=Sample.fixtureRoot.appendingPathComponent(id,isDirectory:true)
        let fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:root);prefs.removePersistentDomain(forName:id)}
        func fresh()->Model {
            Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        }
        func sources()->LiveSources {
            LiveSources(home:root,storage:root.appendingPathComponent("db"),paused:[],interval:3600)
        }
        precondition(!fresh().readingBlocked)
        let backwards = #"{"groups":[],"pausedSince":{},"exclusions":[{"id":"B7B468DE-F653-4355-902C-C55EC9A54C52","start":20,"end":0}]}"#
        for bytes in [Data("{".utf8),Data(backwards.utf8)] {
            prefs.set(bytes,forKey:LocalRules.key)
            let m=fresh()
            precondition(m.readingBlocked && m.paused==Set(clients) && m.accounts.requestsPaused)
            m.startSetup(.automatic,sources:sources())
            m.connect(using:sources())
            m.apply(Snapshot([Reading(tool:clients[0],files:1)]))
            await m.resumeEverything(includeGap:true)
            precondition(!m.connected && !m.loading && m.accounts.requestsPaused)
            let changed=m.updateRules{$0.exclude(nil,from:.distantPast,until:.distantFuture)}
            precondition(!changed && prefs.data(forKey:LocalRules.key)==bytes)
            precondition(!m.rules.visible(Date(),clients[0]) && m.rules.project(Snapshot([Reading(tool:clients[0])])).readings.isEmpty)
        }
        prefs.set("invalid",forKey:LocalRules.key)
        precondition(fresh().readingBlocked && prefs.string(forKey:LocalRules.key)=="invalid")
        print("PASS malformed, invalid and wrong-type rules block setup, publication, account requests and rule writes")

        var legacy=LocalRules()
        legacy.allSuspended=[clients[0],clients[1]]
        legacy.beginPause(clients[0],rows:[],now:Date().addingTimeInterval(-60))
        let bytes=try JSONEncoder().encode(legacy)
        prefs.set(bytes,forKey:LocalRules.key)
        prefs.set(clients,forKey:"pausedSources")
        prefs.set(clients,forKey:"keptOnPause")
        let interrupted=fresh(), readers=sources()
        interrupted.connect(using:readers)
        try await waitUntil {interrupted.connected && !interrupted.loading}
        precondition(readers.active.isEmpty && !interrupted.rules.canSkipPause(at:Date()))
        await interrupted.resumeEverything(includeGap:false)
        precondition(interrupted.accounts.requestsPaused && readers.active.isEmpty)
        precondition(prefs.data(forKey:LocalRules.key)==bytes)
        await interrupted.resumeEverything(includeGap:true)
        try await waitUntil {!interrupted.loading}
        let restored=fresh()
        precondition(readers.active==[0,1] && !restored.accounts.requestsPaused)
        precondition(restored.paused==Set(clients.dropFirst(2)) && restored.keptOnPause==restored.paused)
        precondition(restored.rules.allSuspended==nil && restored.rules.pausedSince.isEmpty)
        await readers.suspend(readers.active)
        interrupted.disconnect()
        print("PASS missing legacy start refuses skip; explicit backfill preserves earlier individual pauses after restart")
    }

    static func pauseAndBackup() async throws {
        let id="local.tokenpreview.test."+UUID().uuidString
        let root=Sample.fixtureRoot.appendingPathComponent(id,isDirectory:true)
        let home=root.appendingPathComponent("home"), db=root.appendingPathComponent("db")
        let file=home.appendingPathComponent(".claude/projects/test/claude.jsonl")
        let prefs=UserDefaults(suiteName:id)!
        let fm=FileManager.default
        defer {try? fm.removeItem(at:root); prefs.removePersistentDomain(forName:id)}
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        func line(_ key:String,_ date:Date)->String {
            let stamp=ISO8601DateFormatter().string(from:date)
            return #"{"type":"assistant","sessionId":"\#(key)","uuid":"\#(key)","cwd":"/test/sample","timestamp":"\#(stamp)","message":{"role":"assistant","content":[],"model":"claude-sonnet-4-5","id":"\#(key)","usage":{"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5}}}"#+"\n"
        }
        let first=line("one",Date().addingTimeInterval(-5))
        try first.write(to:file,atomically:true,encoding:.utf8)
        let m=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let readers=LiveSources(home:home,storage:db,paused:[],interval:0.2)
        m.connect(using:readers)
        try await waitUntil {m.connected && !m.loading && m.snapshot.history==18}
        await m.pauseEverything()
        let paused=LocalRules(prefs)
        let start=paused.pausedSince[clients[1]]!
        precondition(paused.allSuspended==Set(clients) && Set(paused.pausedSince.keys)==Set(clients))
        precondition(Set(paused.pausedSince.values)==[start])
        let relaunch=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        precondition(relaunch.paused==Set(clients) && relaunch.keptOnPause==relaunch.paused)
        try (first+line("two",start)).write(to:file,atomically:true,encoding:.utf8)
        await m.resumeEverything(includeGap:false)
        try await waitUntil {!m.loading && m.originalSnapshot.history==36}
        let saved=LocalRules(prefs)
        precondition(m.snapshot.history==18 && saved.project(m.originalSnapshot).history==18)
        precondition(saved.pausedSince.isEmpty && saved.allSuspended==nil)
        precondition(Set(saved.exclusions.map(\.end)).count==1)
        let resumed=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        precondition(resumed.paused.isEmpty && !resumed.accounts.requestsPaused)
        precondition(saved.exclusionGroups.count==1 && saved.exclusionGroups.first?.items.count==clients.count)
        m.recount(1)
        try await waitUntil {!m.loading}
        precondition(m.snapshot.history==18)
        let operation=saved.exclusionGroups[0].id
        m.updateRules{$0.exclusions.removeAll{$0.operation==operation}}
        precondition(m.snapshot.history==36 && m.rules.exclusions.isEmpty)
        print("PASS pause-all hides new second-resolution event through rescan and preference reload; single undo restores batch")
        try await m.withHistoryPaused {try backup(db:db,root:root)}
        // Wait for pending file reads before removing their private store.
        await readers.suspend(readers.active)
        m.disconnect()
    }

    nonisolated static func backup(db:URL,root:URL)throws {
        typealias Backup=HistoryBackup163
        let fm=FileManager.default
        let folder=db.appendingPathComponent("Claude Code")
        let metadata=folder.appendingPathComponent(".DS_Store"), dest=root.appendingPathComponent("backup.tphistory")
        try Data("metadata".utf8).write(to:metadata)
        let saved=try Backup.save(base:db,to:dest)
        precondition(saved.count==2)
        do {
            _=try Backup.restore(base:db,file:dest,approved:saved.digest,paused:[])
            preconditionFailure("Restore accepted unknown file")
        } catch Backup.Failure.unexpectedStore(let tool) {precondition(tool=="Claude Code")}
        let data=try Data(contentsOf:metadata)
        precondition(data==Data("metadata".utf8))
        try fm.removeItem(at:metadata)
        try fm.createSymbolicLink(at:metadata,withDestinationURL:dest)
        do {
            _=try Backup.save(base:db,to:root.appendingPathComponent("other.tphistory"))
            preconditionFailure("Backup accepted Finder metadata symlink")
        } catch Backup.Failure.unexpectedStore(let tool) {precondition(tool=="Claude Code")}
        print("PASS backup accepts ordinary Finder metadata, rejects symlink, restore protects unknown files")
    }
}
