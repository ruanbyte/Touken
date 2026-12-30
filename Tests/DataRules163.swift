import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum DataRules163 {
    static func waitUntil(_ check:()->Bool) async throws {
        for _ in 0..<240 {
            if check() {return}
            try await Task.sleep(for:.milliseconds(50))
        }
        preconditionFailure("Timed out waiting for the isolated source")
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let id="local.tokenpreview.test."+UUID().uuidString
        let root=Sample.fixtureRoot.appendingPathComponent(id,isDirectory:true)
        let home=root.appendingPathComponent("home"), db=root.appendingPathComponent("db")
        let file=home.appendingPathComponent(".claude/projects/test/claude.jsonl")
        let prefs=UserDefaults(suiteName:id)!
        let fm=FileManager.default
        defer {try? fm.removeItem(at:root);prefs.removePersistentDomain(forName:id)}
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let now=ISO8601DateFormatter().string(from:Date().addingTimeInterval(-5))
        let line = #"{"type":"assistant","sessionId":"one","uuid":"test","cwd":"/test/shared","timestamp":"\#(now)","message":{"role":"assistant","content":[],"model":"claude-sonnet-4-5","id":"test","usage":{"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5}}}"#
        try (line+"\n").write(to:file,atomically:true,encoding:.utf8)
        let m=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let sources=LiveSources(home:home,storage:db,paused:[],interval:0.2)
        m.connect(using:sources)
        try await waitUntil {m.connected && !m.loading && m.snapshot.history==18}
        let cache=CacheComposition(m.snapshot.events)
        precondition(cache.totals.read.value==4 && cache.totals.written.value==1 && cache.readShare=="22.22%")
        m.jump(rows:m.snapshot.events,bounds:m.periodRange.bounds,client:1,title:"test")
        await m.pauseSource(1)
        precondition(m.ui.report==nil && m.snapshot.history==0 && m.keptOnPause.contains("Claude Code"))
        precondition(Model(preferences:prefs).keptOnPause.contains("Claude Code"))
        let database=db.appendingPathComponent("Claude Code/summaries-v2.sqlite")
        precondition(fm.fileExists(atPath:database.path))

        try await Task.sleep(for:.milliseconds(150))
        let iso=ISO8601DateFormatter()
        iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let current=iso.string(from:Date())
        let extra=line.replacingOccurrences(of:now,with:current).replacingOccurrences(of:"one",with:"two")
                         .replacingOccurrences(of:"test",with:"second")
        try (line+"\n"+extra+"\n").write(to:file,atomically:true,encoding:.utf8)
        try await Task.sleep(for:.milliseconds(140))
        await m.changeSource("Claude Code",resume:true)
        try await waitUntil {!m.loading && m.originalSnapshot.history==36}
        precondition(m.snapshot.history==18 && m.rules.exclusions.count==1)
        m.recount(1)
        try await waitUntil {!m.loading}
        precondition(m.snapshot.history==18 && LocalRules(prefs).project(m.originalSnapshot).history==18)
        print("PASS resume excludes intervening event, retained on full rescan and rules reload")
        m.updateRules{$0.exclusions=[]}
        precondition(m.snapshot.history==36 && m.snapshot.names.count==2)
        let numbered=Set(m.snapshot.names.values)
        precondition(numbered==["shared · 1","shared · 2"])
        let group=LocalRules.Group(title:"Merged",keys:Set(m.snapshot.names.keys))
        m.updateRules{$0.groups=[group]}
        precondition(m.snapshot.history==36 && m.snapshot.names.count==1 && m.snapshot.names[group.id]=="Merged")
        m.privacy=true
        precondition(!m.name(group.id).contains("Merged"))
        m.updateRules{$0.groups=[]}
        precondition(m.snapshot.history==36 && m.snapshot.names.count==2)
        precondition(Set(m.snapshot.names.values)==numbered)
        print("PASS opt-in backfill, merge, privacy and undo")
        await m.pauseEverything()
        precondition(m.accounts.requestsPaused && m.snapshot.history==0 && m.paused.count==9)
        let relaunched=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        precondition(relaunched.paused.count==9 && relaunched.accounts.requestsPaused)
        await m.resumeEverything(includeGap:true)
        try await waitUntil {!m.loading}
        precondition(m.paused.isEmpty && !m.accounts.requestsPaused && m.snapshot.history==36)
        print("PASS pause all, launch state and resume with backfill")
        m.jump(rows:m.snapshot.events,bounds:m.periodRange.bounds,client:nil,title:"全部工具")
        m.ui.filter.client=0
        let epoch=m.ui.privacyEpoch
        let prior=m.originalSnapshot
        await m.pauseSource(1)
        m.ui.filter.client=nil
        let hidden=try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames)
        precondition(m.ui.privacyEpoch>epoch && m.ui.report==nil && hidden.matches.isEmpty)
        print("PASS pause invalidates an all-tools report narrowed to another tool and the pending menu query")

        // Give the existing pause a deterministic, second-resolution witness.
        let tool=clients[1],rows=prior.readings[1].rows
        let witness=rows.first{$0.date==ISO8601DateFormatter().date(from:now)!}!
        let start=witness.date.addingTimeInterval(0.25)
        precondition(m.updateRules{$0.beginPause(tool,rows:rows,now:start)})
        var before=LocalRules(prefs)
        before.finishPause(tool,includeGap:false,now:Date(),operation:nil)
        precondition(before.exclusions.first?.seenAtStart==[witness.id])
        precondition(m.keptOnPause.contains(tool) && !sources.active.contains(1))
        // Move only the stopped synthetic writer's directory inside the fixture.
        // The real clear path must see an empty directory and never use the Trash.
        let vault=database.deletingLastPathComponent()
        try fm.moveItem(at:vault,to:root.appendingPathComponent("held"))
        try fm.createDirectory(at:vault,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        guard try !CacheControl.hasHistory(tool,in:sources) else {preconditionFailure("Unexpected fixture files")}
        await m.changeSource(tool,resume:false)
        precondition(!m.clearError && m.rules.pausedSince[tool]==start,"Clearing history discarded the existing pause")
        let ledger=SourceHistory(m,m.snapshot.readings[1])
        precondition(!ledger.inactive && !ledger.canClear && !m.keptOnPause.contains(tool))
        await sources.suspend(sources.active)
        m.disconnect()

        let restored=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        precondition(restored.protectedPauses.contains(tool) && !restored.keptOnPause.contains(tool))
        let readers=LiveSources(home:home,storage:db,paused:restored.paused)
        restored.connect(using:readers)
        try await waitUntil {restored.connected && !restored.loading}
        let reopened=SourceHistory(restored,restored.snapshot.readings[1])
        precondition(!reopened.inactive && !reopened.canClear && !restored.keptOnPause.contains(tool))
        precondition(restored.protectedPauses.contains(tool) && restored.rules.pausedSince[tool]==start)
        precondition(restored.rules.canSkipPause(tool,at:Date()) && !readers.active.contains(1))
        var include=LocalRules(prefs)
        include.finishPause(tool,includeGap:true,now:Date(),operation:nil)
        precondition(include.pausedSince[tool]==nil && include.exclusions.isEmpty && include.project(prior).history==36)
        await restored.changeSource(tool,resume:true)
        try await waitUntil {!restored.loading && restored.originalSnapshot.history==36}
        let exclusion=LocalRules(prefs).exclusions.first
        precondition(exclusion?.start==start && exclusion?.seenAtStart==[] && restored.snapshot.history==0)
        var legacy=LocalRules()
        legacy.pausedSince[tool]=start
        legacy.forgetPausedRows(tool)
        legacy.finishPause(tool,includeGap:false,now:Date(),operation:nil)
        precondition(legacy.exclusions.count==1 && legacy.exclusions[0].seenAtStart==nil)
        precondition(legacy.visible(witness.date,tool,id:witness.id) && !legacy.visible(start,tool))
        await readers.suspend(readers.active)
        restored.disconnect()
        print("PASS clearing paused history keeps both resume choices, forgets old IDs and never reports an empty store as retained")
    }
}
