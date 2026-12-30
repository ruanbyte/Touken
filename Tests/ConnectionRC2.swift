import Foundation

private actor Fixture {
    var next="A"
    var calls=0
    func select(_ value:String){next=value}
    func read() throws -> OnlineReport {
        calls += 1
        if next=="denied" {throw OnlineIssue.regionRestricted}
        if next=="switch" {throw OnlineIssue.changedAccount}
        if next=="offline" {throw OnlineIssue.offline}
        let now=Date()
        let windows=[
            OnlineWindow(label:"5h",remaining:0.25,reset:now.addingTimeInterval(-1),minutes:300),
            OnlineWindow(label:"week",remaining:0.75,reset:now.addingTimeInterval(30),minutes:10080)]
        return OnlineReport(plan:nil,identity:next,windows:windows,observed:now)
    }
}

@main struct ConnectionRC2 {
    @MainActor static func checkHistory(_ prefs:UserDefaults) throws {
        let sample=try Sample.history(at:Sample.clock,count:12)
        var seen=Set<Date>()
        let rows=Array(sample.readings[0].rows.filter{seen.insert($0.date).inserted}.sorted{$0.date<$1.date}.prefix(4))
        precondition(rows.count==4)
        var readings=clients.map{Reading(tool:$0)}
        readings[0]=Reading(tool:clients[0],rows:rows,files:1,recoveredRows:1,retainedRows:2)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=Snapshot(readings,now:Sample.clock)
        func history()->SourceHistory {SourceHistory(model,model.snapshot.readings[0])}
        let end=rows[3].date.addingTimeInterval(1)
        model.updateRules{$0.exclude(clients[1],from:rows[0].date,until:end)}
        precondition(history().summary==nil && !history().hasRules && history().canClear)
        precondition(history().disclosureTitle=="已计入历史总量")
        model.updateRules{$0.exclude(clients[0],from:end,until:end.addingTimeInterval(1))}
        precondition(history().summary==nil && history().disclosureTitle.contains("排除前"))
        model.updateRules{$0.exclude(clients[0],from:rows[0].date,until:rows[2].date)}
        precondition(history().summary=="本机保存 4 条，已计入 2 条，已排除 2 条" && history().canClear)
        model.updateRules{rules in
            rules.exclusions.removeAll()
            rules.exclude(nil,from:rows[0].date,until:end)
        }
        let hidden=history()
        precondition(hidden.summary=="本机保存 4 条，已全部排除" && hidden.canClear && hidden.status=="已全部排除")
        precondition(hidden.disclosureTitle.contains("排除前") && hidden.inclusionNote.contains("仅未排除"))
        precondition(model.snapshot.readings[0].retainedRows==2 && model.snapshot.readings[0].recoveredRows==1)
        model.updateRules{$0.exclusions.removeAll()}
        precondition(history().counted==4 && history().summary==nil)
        readings[0]=Reading(tool:clients[0],pendingFiles:1,pendingRows:3)
        model.unmodified=nil
        model.snapshot=Snapshot(readings,now:Sample.clock)
        precondition(history().saved==0 && history().summary==nil && history().status.contains("待确认") && history().canClear)
        prefs.set([clients[0]],forKey:"pausedSources")
        prefs.set([clients[0]],forKey:"keptOnPause")
        let paused=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        let stopped=Reading(tool:clients[0],issues:["paused"])
        let kept=SourceHistory(paused,stopped)
        precondition(kept.status=="已暂停读取" && kept.summary==nil && kept.canClear)
        paused.rules.allSuspended=Set(clients)
        precondition(!SourceHistory(paused,stopped).canClear)
        print("PASS saved and counted history, rule scope, partial and full exclusions, pending and paused records")
    }

    @MainActor static func wait(_ c:AccountCenter) async throws {
        for _ in 0..<500 {
            if !c.states.values.contains(where:{$0.busy}) {return}
            try await Task.sleep(for:.milliseconds(10))
        }
        fatalError("query did not finish")
    }
    @MainActor static func main() async throws {
        let install=try TestInstallation([.codex,.antigravity])
        defer {install.remove()}
        let suite="TokenPreviewFixture-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let mock=Fixture()
        func center()->AccountCenter {
            AccountCenter(prefs,detect:install.detect,login:{_,_,_ in fatalError()},fetch:{_,_ in try await mock.read()})
        }
        let first=center()
        first.connect(.codex)
        try await wait(first)
        first.refreshDue(at:Date().addingTimeInterval(40))
        try await wait(first)
        let calls=await mock.calls
        precondition(calls==2)
        print("PASS later reset remains reachable after earlier window expired")
        await mock.select("B")
        first.refresh(.codex)
        try await wait(first)
        precondition(first.state(.codex).error == .changedAccount)
        let restored=center()
        restored.refreshDue(at:Date().addingTimeInterval(3600))
        precondition(restored.state(.codex).error == .changedAccount && !restored.state(.codex).busy)
        restored.refresh(.codex,checkOriginal:true)
        try await wait(restored)
        precondition(restored.state(.codex).reply==nil && restored.state(.codex).identity=="A")
        await mock.select("offline")
        restored.refresh(.codex,checkOriginal:true)
        try await wait(restored)
        precondition(!restored.state(.codex).automatic && restored.state(.codex).reply==nil)
        await mock.select("A")
        restored.refresh(.codex,checkOriginal:true)
        try await wait(restored)
        precondition(restored.state(.codex).reply?.identity=="A" && center().state(.codex).automatic)
        restored.disconnect(.codex)
        print("PASS account switch, relaunch, failed recheck and original binding recovery")
        await mock.select("switch")
        restored.connect(.codex)
        try await wait(restored)
        await mock.select("B")
        restored.refresh(.codex,checkOriginal:true)
        precondition(!restored.state(.codex).busy && restored.state(.codex).reply == nil)
        restored.disconnect(.codex)
        restored.refreshPolicy = .manual
        restored.connect(.codex)
        try await wait(restored)
        restored.refreshDue(at:Date().addingTimeInterval(3600))
        precondition(!restored.state(.codex).busy && restored.state(.codex).reply?.identity=="B")
        restored.disconnect(.codex)
        restored.refreshPolicy = .smart
        print("PASS interrupted first binding requires explicit reconnect, manual policy holds")
        await mock.select("denied")
        restored.connect(.antigravity)
        try await wait(restored)
        await mock.select("offline")
        restored.refresh(.antigravity)
        try await wait(restored)
        restored.refreshDue(at:Date().addingTimeInterval(3600))
        precondition(!restored.state(.antigravity).automatic && !restored.state(.antigravity).busy)
        await mock.select("A")
        restored.refresh(.antigravity)
        try await wait(restored)
        precondition(restored.state(.antigravity).automatic && center().state(.antigravity).automatic)
        restored.stop()
        print("PASS regional pause survives offline retry and clears only on success")

        let guided=GuidedSignIn(),fm=FileManager.default
        let link=install.home.appendingPathComponent("claude")
        let original=install.paths[.codex]!.resolvingSymlinksInPath()
        try fm.createSymbolicLink(at:link,withDestinationURL:original)
        var inspected=false
        guided.start(.claude,cli:link,confirmed:original,checkOnly:true,launch:{file in
            let body=try String(contentsOf:file,encoding:.utf8)
            precondition(body.contains(original.path) && !body.contains(link.path))
            inspected=true
            try fm.removeItem(at:link)
            try fm.createSymbolicLink(at:link,withDestinationURL:install.paths[.antigravity]!)
            try Data("verified\n".utf8).write(to:file.deletingLastPathComponent().appendingPathComponent("result"))
        },onFinish:{fatalError("CLI changed")})
        for _ in 0..<500 where guided.states[.claude] == .checking {try await Task.sleep(for:.milliseconds(10))}
        precondition(inspected && guided.states[.claude] == .checkFailed && guided.verifiedAt[.claude]==nil)
        let updated=link.resolvingSymlinksInPath()
        guided.start(.claude,cli:link,confirmed:updated,checkOnly:true,launch:{file in
            try Data("verified\n".utf8).write(to:file.deletingLastPathComponent().appendingPathComponent("result"))
        },onFinish:{})
        for _ in 0..<500 where guided.states[.claude] == .checking {try await Task.sleep(for:.milliseconds(10))}
        precondition(guided.displayedState(.claude,cli:link) == .verified)
        try fm.removeItem(at:link)
        precondition(guided.displayedState(.claude,cli:nil)==nil)
        try fm.createSymbolicLink(at:link,withDestinationURL:original)
        precondition(guided.displayedState(.claude,cli:link)==nil)
        print("PASS guided terminal action pins reviewed target and ignores replacement result")
        try checkHistory(prefs)
    }
}
