import AppKit
import Foundation

// Every online operation is intercepted. The two Terminal scripts execute
// only local, synthetic CLIs and write argument names to a temporary folder.
@main @MainActor enum Consent159 {
    actor Requests {
        var tools=[SubscriptionTool]()
        var identity="fixture"
        func switchAccount(to value:String) {identity=value}
        func read(_ tool:SubscriptionTool) ->OnlineReport {
            tools.append(tool)
            return OnlineReport(plan:nil,identity:identity,windows:[],observed:Date())
        }
    }
    static func wait(_ done:()->Bool) async throws {
        for _ in 0..<500 {
            if done() {return}
            try await Task.sleep(for:.milliseconds(20))
        }
        preconditionFailure("Timed out waiting for consent flow")
    }
    static func automatic() async throws {
        let install=try TestInstallation(SubscriptionTool.allCases)
        defer {install.remove()}
        let suite="test.auto."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let requests=Requests()
        var installed=Set<SubscriptionTool>([.codex,.copilot])
        let login:AccountCenter.Login={_,_,_ in preconditionFailure("Login requires an explicit action")}
        let fetch:AccountCenter.Fetch={tool,url in
            precondition(url==install.detect(tool))
            let reply=await requests.read(tool)
            if tool == .copilot {throw OnlineIssue.signedOut}
            return reply
        }
        func make()->AccountCenter {
            AccountCenter(prefs,detect:{installed.contains($0) ? install.detect($0):nil},login:login,fetch:fetch)
        }
        let center=make()
        let model=Model(preferences:prefs,accounts:center)
        let sources=LiveSources(home:install.home,storage:install.home.appendingPathComponent("db"),paused:[])
        let before=await requests.tools
        precondition(!center.automaticConnections && before.isEmpty)
        model.startSetup(.automatic,sources:sources)
        try await wait {model.connected && !model.loading && center.states.values.allSatisfy{!$0.busy}}
        let first=await requests.tools
        precondition(first.count==2 && Set(first)==installed && center.state(.copilot).needsLogin)
        precondition(center.automaticConnections && sources.active==Set(clients.indices) && sources.active.count==9)
        center.setAutoDiscovery(.grok,enabled:false)
        precondition(center.state(.grok).optedOut)
        center.setAutoDiscovery(.grok,enabled:true)
        precondition(!center.state(.grok).optedOut && !center.state(.grok).enabled)
        await model.pauseEverything()
        precondition(center.requestsPaused && center.state(.codex).enabled)
        center.disconnect(.codex)
        precondition(center.state(.codex).optedOut && !center.state(.codex).enabled)
        installed.formUnion([.antigravity,.grok])
        center.refreshDue()
        center.discover(userInitiated:true)
        let paused=await requests.tools
        precondition(center.requestsPaused && paused==first && center.states.values.allSatisfy{$0.reply==nil})
        await model.resumeEverything(includeGap:true)
        try await wait {center.states.values.allSatisfy{!$0.busy}}
        let resumed=await requests.tools
        precondition(resumed.count==5 && Set(resumed.suffix(3))==installed.subtracting([.codex]))
        precondition(center.state(.codex).optedOut && !center.state(.codex).enabled)
        let reopened=make()
        precondition(reopened.automaticConnections && !reopened.state(.codex).enabled)
        reopened.start()
        try await wait {reopened.states.values.allSatisfy{!$0.busy}}
        let after=await requests.tools
        precondition(after.count==8 && Set(after.suffix(3))==installed.subtracting([.codex]))
        reopened.stop()
        model.disconnect()
        let stopped=make()
        stopped.start()
        stopped.refreshDue(at:Date().addingTimeInterval(3600))
        let final=await requests.tools
        precondition(!stopped.automaticConnections && stopped.states.values.allSatisfy{!$0.enabled} && final==after)
        stopped.stop()
        print("PASS one grant covers nine readers, four official clients, signed-out guidance, late install, pause, opt-out, restart and revoke")

        prefs.removePersistentDomain(forName:suite)
        installed=[.codex]
        let unsigned=AccountCenter(prefs,detect:install.detect,fetch:fetch)
        unsigned.setAutomaticConnections(true)
        try await wait {unsigned.states.values.allSatisfy{!$0.busy}}
        let untouched=await requests.tools
        precondition(unsigned.states.values.allSatisfy{!$0.enabled} && untouched==after)
        unsigned.stop()
        let manual=make()
        manual.refreshPolicy = .manual
        manual.setAutomaticConnections(true)
        try await wait {manual.states.values.allSatisfy{!$0.busy}}
        installed.insert(.grok)
        manual.refreshDue(at:Date().addingTimeInterval(3600))
        precondition(!manual.state(.grok).enabled && manual.state(.codex).enabled)
        // A per-tool switch must not double as Find Tools. In manual mode
        // Grok remains unqueried until the user explicitly requests discovery.
        manual.setAutoDiscovery(.copilot,enabled:false)
        manual.setAutoDiscovery(.copilot,enabled:true)
        try await wait {manual.states.values.allSatisfy{!$0.busy}}
        let beforeFind=await requests.tools
        precondition(!manual.state(.copilot).optedOut && !manual.state(.grok).enabled && beforeFind==after+[.codex],
                     "Changing Copilot started an unrelated manual quota check")
        manual.discover(userInitiated:true)
        try await wait {manual.states.values.allSatisfy{!$0.busy}}
        let checked=await requests.tools
        precondition(checked==after+[.codex,.grok])
        manual.setAutomaticConnections(false)
        installed.insert(.copilot)
        manual.refreshPolicy = .smart
        manual.refreshDue()
        precondition(!manual.state(.copilot).enabled && manual.state(.grok).enabled)
        manual.stop()
        print("PASS vendor verification blocks unsigned fixtures, manual policy, disabling future connections keeps existing choices")

        // Stop one granted client and revoke future discovery *while* paused.
        // A newly installed client must not connect during resume or relaunch.
        prefs.removePersistentDomain(forName:suite)
        installed=[.codex,.copilot]
        let limited=make()
        let local=Model(preferences:prefs,accounts:limited)
        let readers=LiveSources(home:install.home,storage:install.home.appendingPathComponent("limited"),paused:[])
        local.startSetup(.automatic,sources:readers)
        try await wait {local.connected && !local.loading && limited.states.values.allSatisfy{!$0.busy}}
        let granted=await requests.tools
        precondition(granted.count==checked.count+2 && Set(granted.suffix(2))==installed)
        await local.pauseEverything()
        limited.disconnect(.codex)
        limited.setAutomaticConnections(false)
        installed.insert(.grok)
        limited.discover(userInitiated:true)
        let held=await requests.tools
        precondition(held==granted && limited.requestsPaused && !limited.automaticConnections)
        await local.resumeEverything(includeGap:true)
        try await wait {limited.states.values.allSatisfy{!$0.busy}}
        let allowed=await requests.tools
        precondition(allowed==granted+[.copilot] && !limited.state(.grok).enabled)
        let restored=make()
        precondition(!restored.automaticConnections && restored.state(.codex).optedOut)
        restored.start()
        try await wait {restored.states.values.allSatisfy{!$0.busy}}
        let fresh=await requests.tools
        precondition(fresh==allowed+[.copilot] && !restored.state(.grok).enabled)
        restored.stop()
        local.disconnect()
        print("PASS paused revocations, no future discovery on resume or reopen, only the remaining grant checks again")

        // Resume with a newly installed client, keeping the original auto-connect grant.
        prefs.removePersistentDomain(forName:suite)
        installed=[]
        let pending=make()
        let dashboard=Model(preferences:prefs,accounts:pending)
        defer {dashboard.disconnect()}
        dashboard.chooseRefresh(.manual)
        dashboard.startSetup(.automatic,sources:LiveSources(home:install.home,storage:install.home.appendingPathComponent("manual"),paused:[]))
        try await wait {dashboard.connected && !dashboard.loading}
        let baseline=await requests.tools
        await dashboard.pauseEverything()
        precondition(pending.requestsPaused && pending.automaticConnections)
        installed=[.codex]
        await dashboard.resumeEverything(includeGap:true)
        let afterManualResume=await requests.tools
        precondition(baseline==afterManualResume && !pending.state(.codex).enabled)
        precondition(SetupOutcome(dashboard,at:Date()).quotaStatus?.contains("查找新工具")==true)
        pending.discover(userInitiated:true)
        try await wait {pending.state(.codex).enabled && !pending.state(.codex).busy}
        let searched=await requests.tools
        precondition(searched==baseline+[.codex])
        print("PASS manual resume gives a Find Tools action and waits for it before using the grant")

        // Both are now eligible. Opting back into Copilot should connect
        // Copilot immediately, leaving the other tool for Find Tools.
        pending.setAutoDiscovery(.copilot,enabled:false)
        installed.formUnion([.copilot,.grok])
        pending.discover()
        pending.setAutoDiscovery(.copilot,enabled:true)
        try await wait {pending.states.values.allSatisfy{!$0.busy}}
        let optedBackIn=await requests.tools
        precondition(optedBackIn==searched+[.copilot] && pending.state(.copilot).needsLogin && !pending.state(.grok).enabled)
        pending.discover(userInitiated:true)
        try await wait {pending.states.values.allSatisfy{!$0.busy}}
        let discovered=await requests.tools
        precondition(discovered==optedBackIn+[.grok])
        print("PASS a single manual opt-in checks only its tool, Find Tools checks remaining candidates once")
    }
    static func statusLine() throws {
        let stamp=Date(timeIntervalSince1970:1_800_000_000)
        let data=Data(#"{"schema":"token-preview/claude-statusline/v1","observedAt":1800000000,"rate_limits":{"five_hour":{"used_percentage":100,"resets_at":1800000002},"seven_day":{"used_percentage":35,"resets_at":1800010000}}}"#.utf8)
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString)
        let file=home.appendingPathComponent(".token-preview/claude/usage.json")
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:home)}
        try data.write(to:file)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        let status=ClaudeStatus.read(home:home)!
        precondition(status.valid(at:stamp).map(\.remaining)==[0,65])
        precondition(status.valid(at:stamp.addingTimeInterval(-1)).isEmpty)
        precondition(status.valid(at:stamp.addingTimeInterval(2)).map(\.remaining)==[65])
        precondition(status.valid(at:stamp.addingTimeInterval(300)).isEmpty)
        try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:file.path)
        precondition(ClaudeStatus.read(home:home)==nil)
        let malformed=String(decoding:data,as:UTF8.self).replacingOccurrences(of:":100,",with:":true,")
        let partial=try JSONDecoder().decode(ClaudeStatus.self,from:Data(malformed.utf8))
        precondition(partial.valid(at:stamp).map(\.remaining)==[65])
        print("PASS Claude status line zero, independent resets, privacy, expiration and partial response")
    }
    static func restoreCustomCLI() async throws {
        let install=try TestInstallation([.codex])
        defer {install.remove()}
        let suite="test.custom.cli."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let requests=Requests()
        let cli=install.paths[.codex]!
        let target=cli.resolvingSymlinksInPath()
        // Use the production fingerprint check on an inert file. Fetch is
        // intercepted, no login is requested, and no standard CLI is visible.
        let center=AccountCenter(prefs,detect:{_ in nil},fetch:{tool,url in
            precondition(tool == .codex && url == cli)
            return await requests.read(tool)
        })
        defer {center.stop()}
        let model=Model(preferences:prefs,accounts:center)
        center.choose(.codex,url:cli)
        center.connect(.codex,confirmed:target)
        try await wait {!center.state(.codex).busy}
        let first=center.state(.codex)
        precondition(first.manual && first.requiresReview && first.verifiedAccount)
        let controls=AccountControls(model:model,tool:.codex)
        precondition(controls.cliDisplayPath==cli.path)
        model.setPrivacy(true)
        precondition(controls.cliDisplayPath=="codex" && AccountControls(model:model,tool:.codex).cliDisplayPath=="codex")
        precondition(center.state(.codex).path==cli && center.state(.codex).boundPath==target.path)
        let removed=install.home.appendingPathComponent("removed")
        try FileManager.default.moveItem(at:cli,to:removed)
        center.discover()
        let absent=center.state(.codex)
        precondition(absent.error == .missingCLI && absent.replacement == nil && absent.reply == nil)

        try Data("reinstalled fixture".utf8).write(to:cli)
        center.discover(userInitiated:true)
        precondition(center.state(.codex).replacement == nil,"A non-executable file cannot be approved")
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        center.discover(userInitiated:true)
        let pending=center.state(.codex)
        precondition(pending.error == .unsafeCLI && pending.replacement == cli,"Recheck the user-selected CLI after an in-place reinstall")
        center.repair(.codex,confirmed:removed)
        center.refreshDue(at:Date().addingTimeInterval(3600))
        center.requestsPaused=true
        center.repair(.codex,confirmed:target)
        center.requestsPaused=false
        let unapproved=center.state(.codex)
        let calls=await requests.tools
        precondition(calls == [.codex] && !unapproved.busy && unapproved.replacement == cli && unapproved.trust == first.trust)

        await requests.switchAccount(to:"other")
        center.repair(.codex,confirmed:target)
        try await wait {!center.state(.codex).busy}
        let changed=center.state(.codex)
        precondition(changed.manual && changed.path == cli && changed.replacement == nil && changed.trust != first.trust)
        precondition(prefs.string(forKey:AccountCenter.key(.codex,"cli")) == cli.path)
        precondition(changed.accountChanged && changed.error == .changedAccount && changed.identity == "fixture" && changed.reply == nil)
        center.refreshDue(at:Date().addingTimeInterval(3600))
        precondition(!center.state(.codex).busy)
        await requests.switchAccount(to:"fixture")
        center.refresh(.codex,checkOriginal:true)
        try await wait {!center.state(.codex).busy}
        let final=await requests.tools
        precondition(final == [.codex,.codex,.codex] && center.state(.codex).verifiedAccount && !center.automaticConnections)
        precondition(controls.cliDisplayPath=="codex")
        model.setPrivacy(false)
        precondition(controls.cliDisplayPath==cli.path)
        print("PASS CLI display path hides the selected folder on toggle and reopen, while verification keeps the resolved path")
        print("PASS in-place custom CLI reinstall requires fresh approval, preserves the selection and verifies the original account")
    }
    static func main() async throws {
        try statusLine()
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await restoreCustomCLI()
        try await automatic()
        let a=try TestInstallation([.codex,.grok,.copilot])
        defer{a.remove()}
        let b=try TestInstallation([.codex])
        defer{b.remove()}
        let suite="test.consent."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer{prefs.removePersistentDomain(forName:suite)}
        let requests=Requests()
        let read:AccountCenter.Fetch={tool,_ in await requests.read(tool)}
        let login:AccountCenter.Login={_,_,_ in preconditionFailure("Unexpected login")}
        let path=a.paths[.codex]!.resolvingSymlinksInPath()
        prefs.set(true,forKey:"online.codex.connected")
        prefs.set(path.path,forKey:"online.codex.trusted")
        let initial=AccountCenter(prefs,detect:a.detect,login:login,fetch:read)
        let model=Model(preferences:prefs,accounts:initial)
        model.restore()
        precondition(!model.connected)
        let source=LiveSources(home:a.home,storage:a.home.appendingPathComponent("db"),paused:[],interval:60)
        model.startSetup(.local,sources:source)
        try await wait {model.connected && !model.loading}
        initial.start()
        model.recount()
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didWakeNotification,object:nil)
        initial.refreshDue(at:Date().addingTimeInterval(3600))
        try await wait {!model.loading}
        let reopened=AccountCenter(prefs,detect:a.detect,login:login,fetch:read)
        reopened.start()
        let before=await requests.tools
        precondition(before.isEmpty && !initial.state(.codex).enabled && !reopened.state(.codex).enabled)
        precondition(prefs.bool(forKey:"readLocalUsage") && !prefs.bool(forKey:"online.codex.connected"))
        reopened.stop()
        model.disconnect()
        print("PASS interrupted setup, local-only selection, wake, manual recheck and reopen make zero online requests")

        var expanded=false
        let center=AccountCenter(prefs,detect:{t in t == .codex || expanded ? a.detect(t):nil},login:login,fetch:read)
        let shown=center.offers
        precondition(shown.map(\.tool)==[.codex])
        expanded=true
        center.connectAvailable(shown)
        try await wait {center.states.values.allSatisfy{!$0.busy}}
        let first=await requests.tools
        precondition(first==[.codex] && center.offered==[.grok,.copilot])
        print("PASS single-provider approval stays limited across discovery")
        var changed=false
        let stale=AccountCenter(nil,detect:{t in t == .codex ? (changed ? b.detect(t):a.detect(t)):nil},login:login,fetch:read)
        let prior=stale.offers
        changed=true
        stale.connectAvailable(prior)
        precondition(!stale.state(.codex).enabled && stale.offers != prior)
        stale.stop()
        print("PASS replacing a suggested path before approval does not authorize its replacement")

        // A saved, vendor-approved path is deliberately excluded from discovery.
        // It can still disappear between presenting and submitting the choices.
        let selected=try TestInstallation([.codex,.copilot])
        defer {selected.remove()}
        let pinned=selected.paths[.codex]!
        let customSuite="test.offers."+UUID().uuidString
        let saved=UserDefaults(suiteName:customSuite)!
        defer {saved.removePersistentDomain(forName:customSuite)}
        saved.set(pinned.path,forKey:AccountCenter.key(.codex,"cli"))
        let choices=AccountCenter(saved,detect:selected.detect,login:login,fetch:read)
        let all=choices.offers
        precondition(all.count==2 && choices.state(.codex).manual)
        precondition(choices.revalidateOffers(all)==all)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:pinned.path)
        let valid=choices.revalidateOffers(all)
        precondition(valid.map(\.tool)==[.copilot] && choices.offers==valid,
                     "A saved path that stopped being executable remained eligible for setup")
        let afterValidation=await requests.tools
        precondition(afterValidation==first && choices.state(.codex).manual && !choices.state(.copilot).enabled)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:pinned.path)
        choices.discover(userInitiated:true)
        precondition(choices.offers==all && choices.state(.codex).manual)
        print("PASS saved sign-in tool unavailable at approval, valid choice retained and explicit rediscovery recovers")

        let resumed=AccountCenter(prefs,detect:a.detect,login:login,fetch:read)
        resumed.testVendorValid={_,_ in false}
        resumed.start()
        try await wait {!resumed.state(.codex).busy}
        let stopped=resumed.state(.codex)
        precondition(stopped.error == .unsafeCLI && stopped.reply == nil && stopped.replacement != nil)
        resumed.refreshDue(at:Date().addingTimeInterval(3600))
        resumed.refresh(.codex)
        try await wait {!resumed.state(.codex).busy}
        let unchanged=await requests.tools
        precondition(unchanged==first)
        resumed.stop()
        center.stop()
        let relogin=AccountCenter(nil,detect:a.detect,login:login,fetch:{_,_ in throw OnlineIssue.signedOut})
        relogin.connect(.copilot)
        try await wait {!relogin.state(.copilot).busy}
        precondition(relogin.state(.copilot).needsLogin)
        let loginModel=Model(accounts:relogin)
        precondition(loginModel.exitProtection == nil)
        relogin.beginLogin(.copilot)
        guard loginModel.exitProtection == .authorization && loginModel.shouldDelayUpdate else {
            print("FAIL interactive account sign-in must delay installation")
            exit(1)
        }
        relogin.cancelLogin(.copilot)
        precondition(!loginModel.shouldDelayUpdate)
        relogin.testVendorValid={_,_ in false}
        relogin.beginLogin(.copilot)
        try await wait {!relogin.state(.copilot).signingIn}
        precondition(relogin.state(.copilot).error == .unsafeCLI)
        precondition(loginModel.exitProtection == nil)
        relogin.stop()
        print("PASS same-path vendor trust change stops automatic refresh, retries and interactive sign-in")

        // A nil login callback forces the production trust path for this inert
        // executable. No login action is invoked and fetch is always intercepted.
        let checked=AccountCenter(prefs,detect:b.detect,fetch:read)
        let custom=b.paths[.codex]!
        precondition(checked.offers.isEmpty)
        checked.connect(.codex)
        precondition(!checked.state(.codex).enabled)
        checked.connect(.codex,confirmed:custom.resolvingSymlinksInPath())
        try await wait {!checked.state(.codex).busy}
        precondition(checked.state(.codex).reply != nil)
        try Data("new fixture".utf8).write(to:custom)
        let reload=AccountCenter(prefs,detect:b.detect,fetch:read)
        reload.start()
        try await wait {!reload.state(.codex).busy}
        let actual=await requests.tools
        precondition(actual==[.codex,.codex] && reload.state(.codex).error == .unsafeCLI)
        reload.stop()
        checked.stop()
        print("PASS explicit review required for custom CLI, content change blocks restored connection")

        for tool in [GuidedTool.claude,.kilo] {
            let cli=a.home.appendingPathComponent(tool.names[0])
            let log=a.home.appendingPathComponent("calls-"+tool.names[0])
            let fake="#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$HOME/calls-\(tool.names[0])\"\nexit 75\n"
            try fake.write(to:cli,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
            let guided=GuidedSignIn()
            guided.start(tool,cli:cli,confirmed:cli.resolvingSymlinksInPath(),checkOnly:true,launch:{file in
                let p=Process()
                p.executableURL=file
                p.environment=["HOME":a.home.path,"PATH":"/usr/bin:/bin"]
                p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
                try p.run()
                try await wait {!p.isRunning}
            }) {preconditionFailure("Failed status check cannot indicate success")}
            try await wait {guided.states[tool] != .checking}
            let arguments=try String(contentsOf:log,encoding:.utf8)
            precondition(arguments==tool.statusArguments!.joined(separator:" ")+"\n")
            precondition(guided.states[tool] == .checkFailed && guided.verifiedAt[tool]==nil)
            print("PASS",tool.names[0],"temporary status failure invokes exactly one check and zero login actions")
        }
    }
}
