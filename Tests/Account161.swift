import Foundation
import AppKit
import SwiftUI
import UsageCore

private actor Fixture161 {
    var id:String?="A"
    var calls=0
    private var beforeReply:(@MainActor @Sendable () throws -> Void)?
    func select(_ id:String?){self.id=id}
    func intercept(_ run:@escaping @MainActor @Sendable () throws -> Void) {beforeReply=run}
    func load() async throws ->OnlineReport {
        calls+=1
        let w=OnlineWindow(label:"week",remaining:0.21,reset:Date().addingTimeInterval(790),minutes:10080)
        let reply=OnlineReport(plan:nil,identity:id,windows:[w],observed:Date())
        let run=beforeReply
        beforeReply=nil
        try await run?()
        return reply
    }
}

@main @MainActor enum Account161 {
    static func waitUntilIdle(_ center:AccountCenter,_ tool:SubscriptionTool = .codex) async throws {
        for _ in 0..<100 {
            if !center.state(tool).busy {return}
            try await Task.sleep(for:.milliseconds(10))
        }
        fatalError("fixture timeout")
    }
    static func grokLogin(_ installation:TestInstallation) async throws {
        let file=installation.home.appendingPathComponent(".grok/auth.json")
        precondition(GrokOnline.authLocation(cli:installation.paths[.grok]!).path==file.path,"Run fixtures with GROK_HOME unset")
        try Data().write(to:file)
        let change:@Sendable (Int) throws -> Void = { n in
            let stamp=Date(timeIntervalSince1970:1_700_000_000+Double(n))
            try FileManager.default.setAttributes([.modificationDate:stamp],ofItemAtPath:file.path)
        }
        let mock=Fixture161()
        let center=AccountCenter(nil,detect:installation.detect,login:{_,_,_ in fatalError("unexpected login")},
                                 fetch:{tool,_ in precondition(tool == .grok);return try await mock.load()})
        defer {center.stop()}
        let model=Model(accounts:center)
        model.quota=true
        center.refreshPolicy = .manual
        func check(_ visible:Bool) {
            let now=Date(),state=center.state(.grok)
            let values=model.allowances(at:now,client:nil)
            var ledger=MenuAlertLedger()
            let alerts=ledger.candidates(.grok,state:state,threshold:30,now:now)
            precondition(values.count == (visible ? 1:0) && alerts.count==values.count)
            precondition((MenuLabel.quotaText(current:values) != nil)==visible)
            precondition(model.quotaDetails(at:now,tool:.grok).count==values.count)
        }
        center.connect(.grok)
        try await waitUntilIdle(center,.grok)
        check(true)
        center.refresh(.grok)
        check(true)
        try await waitUntilIdle(center,.grok)
        try change(1)
        center.refreshDue()
        check(false)
        precondition(!center.state(.grok).busy)
        precondition(center.state(.grok).grokCheckPending && center.state(.grok).showsGrokRecovery)
        center.refresh(.grok)
        try await waitUntilIdle(center,.grok)
        check(true)
        try change(2)
        center.refresh(.grok)
        check(false)
        try await waitUntilIdle(center,.grok)
        check(true)
        await mock.intercept {try change(3)}
        center.refresh(.grok)
        try await waitUntilIdle(center,.grok)
        check(false)
        let calls=await mock.calls
        precondition(calls==5 && !center.state(.grok).accountChanged)
        center.refreshPolicy = .thirty
        center.refreshDue()
        try await waitUntilIdle(center,.grok)
        check(true)
        await mock.select("B")
        try change(4)
        center.refreshDue()
        precondition(center.state(.grok).busy)
        check(false)
        try await waitUntilIdle(center,.grok)
        precondition(center.state(.grok).accountChanged && center.state(.grok).identity=="A")
        check(false)
        center.disconnect(.grok)
        try change(5)
        center.refreshDue()
        precondition(!center.state(.grok).busy)
        center.connect(.grok)
        try await waitUntilIdle(center,.grok)
        precondition(center.state(.grok).identity=="B")
        check(true)
        await mock.intercept {
            try change(6)
            center.refreshDue()
            precondition(center.state(.grok).busy && center.state(.grok).reply==nil)
            center.disconnect(.grok)
        }
        center.refresh(.grok)
        try await waitUntilIdle(center,.grok)
        let total=await mock.calls
        precondition(total==9 && !center.state(.grok).enabled && center.state(.grok).error==nil)
        check(false)
        print("PASS Grok unchanged login, manual and scheduled changes, in-flight invalidation, account binding and cancelled ticket")
    }
    static func status(_ tool:GuidedTool,dir:URL,json:String,code:Int) throws ->String {
        let cli=dir.appendingPathComponent(tool.names[0])
        let fixture="#!/bin/sh\n[ \"$*\" = '\(tool.statusArguments!.joined(separator:" "))' ] || exit 91\necho '\(json)'\nexit \(code)\n"
        try Data(fixture.utf8).write(to:cli)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        let test=tool.script(cli:cli,folder:dir,checkOnly:true)
        precondition(!test.contains("'login'"))
        let script=dir.appendingPathComponent("check.zsh")
        try test.write(to:script,atomically:true,encoding:.utf8)
        let process=Process()
        process.executableURL=URL(fileURLWithPath:"/bin/zsh")
        process.arguments=["-f",script.path]
        process.environment=["HOME":dir.path,"TMPDIR":dir.path,"PATH":"/usr/bin:/bin"]
        process.standardOutput=FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus==0)
        return try String(contentsOf:dir.appendingPathComponent("result"),encoding:.utf8)
    }
    static func main() async throws {
        let installation=try TestInstallation([.codex,.grok,.copilot,.antigravity],geminiDesktop:true)
        defer {installation.remove()}
        try await grokLogin(installation)
        try await GrokRecovery.run()
        let suite="account-fixture-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let dir=installation.home
        let mock=Fixture161()
        func make()->AccountCenter {
            AccountCenter(prefs,detect:installation.detect,login:{_,_,_ in fatalError("unexpected login")},fetch:{_,_ in try await mock.load()})
        }
        let center=make()
        let offers=center.offers
        precondition(offers.count==4)
        var choices=SetupChoices()
        precondition(choices.selected(offers).isEmpty)
        choices.set(offers[0],enabled:true,in:[offers[0]])
        precondition(choices.selected(offers)==[offers[0]])
        for offer in offers.dropFirst() {choices.set(offer,enabled:true,in:offers)}
        choices.set(offers[1],enabled:false,in:offers)
        let moved=AccountOffer(tool:offers[0].tool,path:"/different")
        precondition(choices.selected([moved]+offers.dropFirst())==Array(offers.suffix(2)))
        precondition(SetupCapability.detail(ToolDiscovery.geminiID).contains("不计入"))
        let clineDetail=SetupCapability.detail(GuidedTool.cline.rawValue)
        precondition(clineDetail.contains("CLI 会话") && !clineDetail.contains("不含"))
        precondition(SetupCapability.detail(GuidedTool.claude.rawValue).contains("状态栏"))
        precondition(GuidedTool.claude.quotaNote.contains("官方状态栏"))
        print("PASS fresh/discovered offers default off, explicit selection is path-scoped; desktop scope and Cline CLI support")
        center.choose(.codex,url:dir.appendingPathComponent("other"))
        precondition(center.state(.codex).rejectedSelection)
        center.discover(userInitiated:true)
        precondition(!center.state(.codex).rejectedSelection && center.state(.codex).error == nil && center.offers==offers)
        let calls=await mock.calls
        precondition(calls==0)
        print("PASS invalid CLI selection recovered without authorization or requests")
        let model=Model(preferences:prefs,accounts:center)
        center.refreshPolicy = .thirty
        center.connect(.codex)
        try await waitUntilIdle(center)
        let s=center.state(.codex)
        guard let start=s.reply?.observed else {fatalError("no synthetic response")}
        let after=start.addingTimeInterval(300)
        guard let last=s.lastAttempt else {fatalError("no synthetic query time")}
        precondition(s.status(after).contains("等待额度更新"))
        precondition(s.schedule(.thirty,at:after) == "下次查询约 "+localText(last.addingTimeInterval(1800),"HH:mm"))
        precondition(s.schedule(.thirty,at:last.addingTimeInterval(1800)) == "即将查询")
        precondition(RefreshPolicy.smart.onlineLabel == "每 2 分钟查询一次额度")
        precondition(RefreshPolicy.minute.onlineLabel == RefreshPolicy.smart.onlineLabel)
        precondition(RefreshPolicy.five.onlineLabel == "每 5 分钟查询一次额度")
        precondition(RefreshPolicy.manual.onlineLabel.contains("手动"))
        precondition(s.status(start.addingTimeInterval(800)).contains("等待额度更新"))
        precondition(s.schedule(.manual,at:after).contains("手动"))
        print("PASS 30-minute schedule, stale and reset readings hidden")
        let folder=dir.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let t=Date()
        let date=ISO8601DateFormatter().string(from:t)
        let log="""
        {"type":"session_meta","payload":{"id":"test","cwd":"/synthetic/nine"}}
        {"timestamp":"\(date)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":5,"window_minutes":300,"resets_at":\(Int(t.timeIntervalSince1970)+3600)},"secondary":{"used_percent":54,"window_minutes":10080,"resets_at":\(Int(t.timeIntervalSince1970)+183600)}}}}

        """
        try log.write(to:folder.appendingPathComponent("rollout-nine.jsonl"),atomically:true,encoding:.utf8)
        let sample=try FolderScanner().scan(folder,provider:.codex,force:true,sessionQuotaAt:t).sessionQuota
        precondition(sample != nil)
        let snapshot=Snapshot([Reading(tool:"Codex",files:1,quota:sample)],now:t)
        model.snapshot=snapshot
        precondition(model.allowances(at:t,client:0).first?.remaining==0.21)
        model.quota=false
        precondition(model.allowances(at:t,client:0).isEmpty && !model.permitsQuotaScenario(at:t))
        model.quota=true
        await mock.select("B")
        center.refresh(.codex)
        try await waitUntilIdle(center)
        precondition(center.state(.codex).accountChanged)
        center.disconnect(.codex)
        func verify(_ m:Model){
            let live=m.allowances(at:t,client:0)
            let details=m.quotaDetails(at:t.addingTimeInterval(600),tool:.codex)
            precondition(live.isEmpty && details.isEmpty && !m.permitsQuotaScenario(at:t))
            precondition(MenuLabel.quotaText(current:live)==nil)
        }
        verify(model)
        center.stop()
        let restored=make()
        let m=Model(preferences:prefs,accounts:restored)
        m.snapshot=snapshot
        verify(m)
        await mock.select(nil)
        restored.connect(.codex)
        try await waitUntilIdle(restored)
        precondition(restored.codexSnapshotQuarantined && restored.state(.codex).reply==nil)
        restored.disconnect(.codex)
        await mock.select("B")
        restored.connect(.codex)
        try await waitUntilIdle(restored)
        precondition(restored.state(.codex).identity=="B")
        restored.disconnect(.codex)
        verify(m)
        precondition(!restored.codexSnapshotQuarantined && !make().codexSnapshotQuarantined)
        precondition(m.quotaDetails(at:Date().addingTimeInterval(1),tool:.codex).isEmpty)
        restored.stop()
        print("PASS changed account, disconnect, restart, identity missing, verified reconnect, disconnect again; no stale local menu or estimate")
        for tool in [GuidedTool.claude,.kilo] {
            for (json,code,expected) in [(#"{"loggedIn":true}"#,0,"verified"),(#"{"loggedIn":false}"#,0,"failed"),(#"{"loggedIn":"true"}"#,0,"failed"),(#"{"loggedIn":true}"#,75,"failed"),("unstructured",0,"failed")] {
                let result=try status(tool,dir:dir,json:json,code:code)
                precondition(result==expected+"\n")
            }
        }
        print("PASS typed login status required; negative, text, malformed and failing responses refused")
        let tools=ToolDiscovery(home:dir,system:false)
        let cli=dir.appendingPathComponent("claude")
        precondition(!tools.select(.claude,cli:dir.appendingPathComponent("kilo")))
        precondition(tools.select(.claude,cli:cli) && tools.guidedPaths[.claude]==cli && tools.contains(1))
        let guided=GuidedSignIn()
        let confirmed=cli.resolvingSymlinksInPath()
        guided.start(.claude,cli:cli,confirmed:confirmed,checkOnly:true,
                     launch:{_ in try await Task.sleep(for:.seconds(4))}) {fatalError("cancelled action returned")}
        guided.cancel(.claude)
        precondition(guided.states[.claude] == .cancelled)
        guided.start(.claude,cli:cli,confirmed:confirmed,checkOnly:true,launch:{file in
            try Data("verified\n".utf8).write(to:file.deletingLastPathComponent().appendingPathComponent("result"))
        }) {}
        for _ in 0..<100 where guided.states[.claude] == .checking {
            try await Task.sleep(for:.milliseconds(10))
        }
        precondition(guided.displayedState(.claude,cli:cli) == .verified)
        tools.select(.claude,cli:nil)
        precondition(!tools.contains(1))
        print("PASS manual terminal tool discovery, invalid selection, cancel/retry, restore automatic")
    }
}

// Exercise the real login reader, binding and scheduler together. The only
// executable is an inert marker. No Grok command or HTTP request is allowed.
@MainActor private enum GrokRecovery {
    @MainActor final class Fixture {
        let install:TestInstallation
        let file:URL
        let suite="test.grokRecovery."+UUID().uuidString
        let prefs:UserDefaults
        let identity:String
        var checks=0, renewals=0, logins=0
        var failCheck:OnlineIssue?
        var failRenewal:OnlineIssue?
        var loginUpdatesQuota=true
        var replaceOnSecondRead:String?
        var duringRenewal:(() -> Void)?
        var stamp=1_700_000_000

        init() async throws {
            install=try TestInstallation([.grok])
            file=install.home.appendingPathComponent(".grok/auth.json")
            let cli=install.paths[.grok]!
            precondition(GrokOnline.authLocation(cli:cli).path==file.path,"Unset GROK_HOME before running")
            prefs=UserDefaults(suiteName:suite)!
            try Self.write(file,user:"A",expired:false,stamp:stamp)
            let access=try await GrokOnline.check(cli:cli,binding:nil,renewal:nil,read:{ id in
                OnlineReport(plan:nil,identity:id,windows:[],observed:Date())
            })
            identity=access.report.identity!
        }
        func remove() {
            prefs.removePersistentDomain(forName:suite)
            install.remove()
        }
        private static func write(_ file:URL,user:String,expired:Bool,stamp:Int) throws {
            let date=ISO8601DateFormatter().string(from:Date().addingTimeInterval(expired ? -60:90))
            let body=["https://auth.x.ai::test":["user_id":user,"auth_mode":"oidc","expires_at":date,"key":"fixture-\(stamp)"]]
            try JSONEncoder().encode(body).write(to:file)
            try FileManager.default.setAttributes([.posixPermissions:0o600,.modificationDate:Date(timeIntervalSince1970:Double(stamp))],ofItemAtPath:file.path)
        }
        func write(_ user:String="A",expired:Bool,keepStamp:Bool=false) throws {
            if !keepStamp {stamp+=1}
            try Self.write(file,user:user,expired:expired,stamp:stamp)
        }
        func service() -> AccountCenter {
            let center=AccountCenter(prefs,detect:install.detect,login:{ tool,_,_ in
                precondition(tool == .grok)
                try await self.login()
            },fetch:{ tool,_ in
                precondition(tool == .grok)
                return try await self.read()
            })
            center.testGrokRenew={ id,rejected in try await self.renew(id,rejected) }
            center.refreshPolicy = .thirty
            return center
        }
        func login() throws {
            logins+=1
            if loginUpdatesQuota {try write(expired:false)}
        }
        func read() throws -> OnlineReport {
            checks+=1
            if checks==2,let replaceOnSecondRead {try write(replaceOnSecondRead,expired:false)}
            if let failCheck {throw failCheck}
            let window=OnlineWindow(label:"Quota",remaining:0.97,reset:nil,minutes:10080,meter:.credit)
            return OnlineReport(plan:"Fixture",identity:identity,windows:[window],observed:Date())
        }
        func renew(_ id:String,_ rejected:Bool) throws {
            precondition(id==identity && rejected==(failCheck == .expired))
            renewals+=1
            duringRenewal?()
            if let failRenewal {throw failRenewal}
            try write(expired:false)
        }
        var binding:String? {prefs.string(forKey:"online.grok.binding")}
    }
    static func idle(_ center:AccountCenter) async throws ->OnlineState {
        for _ in 0..<300 {
            let s=center.state(.grok)
            if !s.busy && !s.signingIn {return s}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw OnlineIssue.timeout
    }
    static func firstUse() async throws {
        let f=try await Fixture()
        defer {f.remove()}
        let c=f.service()
        defer {c.stop()}
        try f.write(expired:true)
        c.start()
        precondition(!c.state(.grok).enabled && f.checks==0 && f.renewals==0)
        c.setAutomaticConnections(true)
        var s=try await idle(c)
        precondition(s.verifiedAccount && f.binding==f.identity && f.checks==1 && f.renewals==1)
        precondition(s.validWindows(Date()).first?.remaining==0.97 && f.logins==0)

        c.suspendRequests()
        try f.write(expired:true)
        let next=f.service()
        defer {next.stop()}
        next.start()
        s=try await idle(next)
        precondition(s.verifiedAccount && f.checks==2 && f.renewals==2)
        // The next regular check is 30 minutes away. mtime doesn't change.
        try f.write(expired:true,keepStamp:true)
        next.refreshDue(at:s.grokExpiration!)
        precondition(next.state(.grok).busy && next.state(.grok).reply==nil)
        s=try await idle(next)
        precondition(s.verifiedAccount && f.renewals==3 && f.checks==3)
        next.refreshPolicy = .manual
        try f.write(expired:true,keepStamp:true)
        next.refreshDue(at:s.grokExpiration!)
        s=try await idle(next)
        precondition(s.grokQueryExpired && s.reply==nil && f.renewals==3 && f.checks==3)
        next.refreshPolicy = .smart
        next.refreshDue()
        s=try await idle(next)
        precondition(s.verifiedAccount && f.renewals==4 && f.checks==4,"Automatic checks must resume after manual expiry")
        print("PASS first connection, relaunch, clock-only expiry, manual suppression and automatic resumption")

        f.failCheck = .expired
        next.refresh(.grok)
        s=try await idle(next)
        precondition(s.grokQueryExpired && s.offersSignIn && s.reply==nil && f.checks==6 && f.renewals==5)
        next.refreshDue()
        next.refreshDue(at:Date().addingTimeInterval(3600))
        s=try await idle(next)
        precondition(f.checks==6 && f.renewals==5 && f.logins==0,"Repeated 401 must not loop on a CLI rewrite")
        f.failCheck=nil
        try f.write(expired:false)
        next.refreshDue()
        s=try await idle(next)
        precondition(s.verifiedAccount && f.checks==7 && f.renewals==5)
        try f.write("B",expired:true)
        next.refreshDue()
        s=try await idle(next)
        precondition(s.accountChanged && s.reply==nil && !s.offersSignIn && f.binding==f.identity)
        next.restoreGrokQuota()
        next.beginLogin(.grok)
        precondition(!next.state(.grok).busy && f.logins==0 && f.checks==7 && f.renewals==5)
        try f.write(expired:true)
        next.refresh(.grok,checkOriginal:true)
        s=try await idle(next)
        precondition(s.verifiedAccount && !s.accountChanged && f.checks==8 && f.renewals==6)
        print("PASS bounded retry, external login rewrite, changed-account quarantine and original account recovery")
    }
    static func upgrade() async throws {
        let f=try await Fixture()
        defer {f.remove()}
        try f.write(expired:true)
        f.prefs.set(["grok"],forKey:"online.autoConnect.clients.v1")
        let c=f.service()
        defer {c.stop()}
        c.start()
        var s=try await idle(c)
        precondition(s.grokQueryExpired && f.binding==nil && f.renewals==0 && f.checks==0)
        f.failCheck = .offline
        c.restoreGrokQuota()
        s=try await idle(c)
        precondition(s.error == .offline && f.binding==nil && f.renewals==1 && f.checks==1)
        f.failCheck=nil
        c.refresh(.grok)
        s=try await idle(c)
        precondition(s.verifiedAccount && f.binding==f.identity && f.checks==2)
        try f.write(expired:true)
        f.failRenewal = .expired
        c.refreshDue()
        s=try await idle(c)
        precondition(s.grokQueryExpired && s.offersSignIn && f.renewals==2 && f.checks==2 && f.logins==0)
        c.beginLogin(.grok)
        s=try await idle(c)
        precondition(s.verifiedAccount && f.logins==1 && f.checks==3)
        c.disconnect(.grok)
        try f.write(expired:true)
        c.refreshDue()
        c.restoreGrokQuota()
        s=try await idle(c)
        precondition(!s.enabled && s.optedOut && f.binding==nil && f.renewals==2 && f.checks==3)
        print("PASS legacy grants, explicit restore, no binding on failure, interactive fallback and opt-out")
    }
    static func existingUnbound() async throws {
        let f=try await Fixture()
        defer {f.remove()}
        try f.write(expired:true)
        f.prefs.set(true,forKey:"online.grok.connected")
        f.prefs.set(f.install.paths[.grok]!.resolvingSymlinksInPath().path,forKey:"online.grok.trusted")
        let c=f.service()
        defer {c.stop()}
        c.start()
        var s=try await idle(c)
        precondition(s.enabled && s.grokQueryExpired && f.binding==nil)
        c.refreshDue(at:Date().addingTimeInterval(3600))
        c.refresh(.grok)
        s=try await idle(c)
        precondition(s.grokQueryExpired && f.checks==0 && f.renewals==0)
        f.failRenewal = .grokRenewalFailed
        c.restoreGrokQuota()
        s=try await idle(c)
        precondition(s.offersSignIn && s.error == .grokRenewalFailed && f.binding==nil && f.renewals==1)
        c.refreshDue(at:Date().addingTimeInterval(3600))
        s=try await idle(c)
        precondition(s.grokQueryExpired && f.renewals==1 && f.checks==0)
        f.failRenewal=nil
        c.restoreGrokQuota()
        s=try await idle(c)
        precondition(s.verifiedAccount && f.binding==f.identity && f.renewals==2)
        try f.write(expired:true)
        f.failRenewal = .grokRenewalFailed
        c.refreshDue()
        s=try await idle(c)
        precondition(s.error == .grokRenewalFailed && s.reply==nil && f.renewals==3)
        c.refreshDue(at:s.lastAttempt!.addingTimeInterval(15))
        precondition(!c.state(.grok).busy)
        f.failRenewal=nil
        c.refreshDue(at:s.lastAttempt!.addingTimeInterval(1800))
        s=try await idle(c)
        precondition(s.verifiedAccount && f.renewals==4 && f.logins==0)
        c.suspendRequests()
        try f.write(expired:true)
        c.refreshDue()
        c.refresh(.grok)
        precondition(!c.state(.grok).busy && c.state(.grok).reply==nil && f.renewals==4)
        print("PASS connected but unbound upgrade, single-use grant, transient failure backoff, pause")
    }
    static func independentLogin() async throws {
        for missing in [true,false] {
            let f=try await Fixture()
            defer {f.remove()}
            if missing {try FileManager.default.removeItem(at:f.file)}
            else {try f.write(expired:true);f.failRenewal = .expired}
            f.loginUpdatesQuota=false
            let c=f.service()
            defer {c.stop()}
            c.connect(.grok)
            var s=try await idle(c)
            precondition(s.offersSignIn && f.binding==nil && f.logins==0)
            c.beginLogin(.grok)
            s=try await idle(c)
            precondition(s.grokLoginUnsupported && s.showsGrokRecovery && !s.offersSignIn && f.binding==nil && f.logins==1)
            c.beginLogin(.grok)
            c.refreshDue(at:Date().addingTimeInterval(3600))
            precondition(!c.state(.grok).signingIn && !c.state(.grok).busy && f.checks==0)
            try f.write(expired:false)
            c.refreshDue()
            s=try await idle(c)
            precondition(s.verifiedAccount && f.checks==1 && f.logins==1)
        }
        print("PASS independent CLI login cannot masquerade as quota access, valid external login restores checks")
    }
    static func laterInstallation() async throws {
        let f=try await Fixture()
        defer {f.remove()}
        try f.write(expired:true)
        let before=AccountCenter(f.prefs,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {before.stop()}
        before.setAutomaticConnections(true)
        before.suspendRequests()
        let c=f.service()
        defer {c.stop()}
        // The CLI can finish writing a fresh login just after cancellation.
        // Neither billing nor a new binding may follow that write.
        f.duringRenewal={ [weak c] in c?.disconnect(.grok) }
        c.start()
        var s=try await idle(c)
        precondition(s.optedOut && f.renewals==1 && f.checks==0 && f.binding==nil)
        c.refreshDue()
        f.duringRenewal=nil
        c.connect(.grok)
        s=try await idle(c)
        precondition(s.verifiedAccount && f.renewals==1 && f.checks==1 && f.logins==0)
        print("PASS delayed install, disconnect during renewal, reconnect with fresh login and no extra renewal")
    }
    static func racingLogin() async throws {
        for user in ["A","B"] {
            let f=try await Fixture()
            defer {f.remove()}
            f.replaceOnSecondRead=user
            f.failCheck = .expired
            let c=f.service()
            defer {c.stop()}
            c.connect(.grok)
            var s=try await idle(c)
            precondition(s.reply==nil && f.binding==nil && f.checks==2 && f.renewals==1)
            f.failCheck=nil
            c.refreshDue()
            s=try await idle(c)
            if user=="A" {precondition(s.verifiedAccount && f.checks==3)}
            else {precondition(s.accountChanged && f.checks==2 && f.binding==nil)}
        }
        print("PASS a login arriving during the final 401 is rechecked or quarantined, never swallowed")
    }
    // Drive the signed-client path with only a synthetic v2 command surface.
    // Do not create auth.json, a legacy executable, or any real sign-in.
    static func reviewedWrapper() async throws {
        let install=try TestInstallation([.grok])
        defer {install.remove()}
        let tool=install.paths[.grok]!
        let target=tool.resolvingSymlinksInPath()
        let file=install.home.appendingPathComponent(".grok/auth.json")
        try Data("{}".utf8).write(to:file)
        let suite="test.touken.grok.wrapper."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        // An unsigned launcher cannot establish which Grok session it uses.
        // Check both a new selection and a fingerprint accepted by an older app.
        let initial=AccountCenter(nil,detect:install.detect)
        defer {initial.stop()}
        initial.connect(.grok,confirmed:target)
        let fresh=try await idle(initial)
        precondition(!fresh.enabled && fresh.error == .unsafeCLI && fresh.loginChange==nil)
        prefs.set(target.path,forKey:"online.grok.trusted")
        prefs.set(true,forKey:"online.grok.connected")
        prefs.set(try CLITrust.fingerprint(target),forKey:"online.grok.reviewedFingerprint")
        let restored=AccountCenter(prefs,detect:install.detect)
        defer {restored.stop()}
        restored.start()
        let state=try await idle(restored)
        precondition(state.error == .unsafeCLI && state.loginChange==nil && !state.offersSignIn)
        print("PASS unverified Grok wrappers cannot access legacy sessions or offer sign-in")
    }
    static func unifiedCLI() async throws {
        let install=try TestInstallation([.grok])
        defer {install.remove()}
        let root=install.home.appendingPathComponent("unified/.grok")
        let tool=root.appendingPathComponent("bin/grok")
        let fm=FileManager.default
        try fm.createDirectory(at:tool.deletingLastPathComponent(),withIntermediateDirectories:true)
        let script=#"""
        #!/bin/sh
        set -eu
        test "$GROK_HOME" = "\#(root.path)"
        test "$BROWSER" = /usr/bin/false
        test -z "${XAI_API_KEY:-}${GROK_API_KEY:-}${CURSOR_API_KEY:-}"
        cd "$GROK_HOME"
        echo "$*" >> calls
        case "$*" in
          --version) echo 'grok 2.0.25 (test, public 1.0.116) [unified]' ;;
          'whoami --format json')
            case "$(cat account)" in
              none) echo '{"status":"unauthenticated","isAuthenticated":false,"hasAccessToken":false,"hasRefreshToken":false}' ;;
              *) printf '{"status":"authenticated","isAuthenticated":true,"userId":"%s"}\n' "$(cat account)" ;;
            esac ;;
          'usage --json')
            case "$(cat mode)" in
              stale) echo ok >mode; echo '401 unauthorized' >&2; exit 1 ;;
              revoked) echo '401 unauthorized' >&2; exit 1 ;;
              limited) echo 'Too many requests' >&2; exit 1 ;;
              offline) echo 'network error' >&2; exit 1 ;;
              shell) echo "Error: grok usage can't show your plan's usage here yet. Run /usage inside grok instead." >&2; exit 1 ;;
              team) echo 'Usage limits are managed by your team.'; exit 0 ;;
              loggedout) echo 'Not signed in. Run grok login.' >&2; exit 1 ;;
              changed) echo other >account ;;
              missing) echo "Grok's background service can't report usage yet" >&2; exit 1 ;;
            esac
            echo '{"status":"ok","plan":"Pro","period":"weekly","usedPercent":42.5,"resetsAt":"2099-01-04T22:56:08Z","payAsYouGo":{"mode":"disabled"},"partialFailure":null}' ;;
          *) exit 77 ;;
        esac
        """#
        try script.write(to:tool,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
        @Sendable func set(_ key:String,_ value:String) throws {
            try value.write(to:root.appendingPathComponent(key),atomically:true,encoding:.utf8)
        }
        func count(_ cmd:String)->Int {
            let log=try? String(contentsOf:root.appendingPathComponent("calls"),encoding:.utf8)
            return log?.split(separator:"\n").filter{$0==cmd}.count ?? 0
        }
        let suite="test.touken.unified."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        func service()->AccountCenter {
            let c=AccountCenter(prefs,detect:install.detect,login:{tool,_,_ in
                precondition(tool == .grok)
                try set("login","yes")
                if FileManager.default.fileExists(atPath:root.appendingPathComponent("no-login").path) {return}
                try set("mode","ok")
                try set("account","example-account")
            },fetch:{_,_ in fatalError("Unexpected legacy quota request")})
            c.testGrokRenew={_,_ in fatalError("Unexpected legacy renewal")}
            c.testGrokCommand=GrokOnline.runner(cli:tool,target:tool)
            return c
        }
        try set("account","none")
        try set("mode","ok")
        let c=service()
        defer {c.stop()}
        c.start()
        precondition(count("--version")==0)
        c.setAutomaticConnections(true)
        var s=try await idle(c)
        precondition(s.grokSource == .unified && s.needsLogin && s.offersSignIn && count("usage --json")==0)
        precondition(!fm.fileExists(atPath:root.appendingPathComponent("login").path))
        try set("no-login","true")
        c.beginLogin(.grok)
        s=try await idle(c)
        precondition(s.offersSignIn && s.loginMessage != nil && s.reply==nil)
        try fm.removeItem(at:root.appendingPathComponent("no-login"))
        c.beginLogin(.grok)
        s=try await idle(c)
        precondition(s.verifiedAccount && s.reply?.plan=="Pro" && s.validWindows(Date()).first?.remaining==0.575)
        precondition(s.grokExpiration==nil && s.loginChange==nil && count("usage --json")==1)
        precondition(!fm.fileExists(atPath:root.appendingPathComponent("auth.json").path))
        let binding=prefs.string(forKey:"online.grok.binding")
        precondition(binding==s.identity && binding != "example-account")
        print("PASS 2.x only, signed out at exit 0, explicit login, real subprocess arguments, quota, no legacy data")
        c.suspendRequests()
        let next=service()
        defer {next.stop()}
        next.start()
        s=try await idle(next)
        precondition(s.verifiedAccount && s.identity==binding && count("usage --json")==2)
        try set("mode","stale")
        next.refreshDue(at:s.lastAttempt!.addingTimeInterval(121))
        s=try await idle(next)
        precondition(s.verifiedAccount && count("usage --json")==4)
        try set("mode","revoked")
        next.refresh(.grok)
        s=try await idle(next)
        precondition(s.offersSignIn && s.needsLogin && s.reply==nil && count("usage --json")==6)
        next.beginLogin(.grok)
        s=try await idle(next)
        precondition(s.verifiedAccount && count("usage --json")==7)
        try set("mode","offline")
        next.refresh(.grok)
        s=try await idle(next)
        precondition(!s.offersSignIn && s.error == .offline && count("usage --json")==8)
        try set("mode","missing")
        next.refresh(.grok)
        s=try await idle(next)
        precondition(s.grokLoginUnsupported && !s.offersSignIn && count("usage --json")==9)
        try set("mode","limited")
        next.refresh(.grok)
        s=try await idle(next)
        precondition(s.error == .rateLimited && !s.offersSignIn && count("usage --json")==10)
        next.refresh(.grok)
        precondition(!next.state(.grok).busy)
        next.suspendRequests()
        try set("mode","changed")
        let switched=service()
        defer {switched.stop()}
        switched.start()
        s=try await idle(switched)
        precondition(s.accountChanged && s.reply==nil && s.identity==binding && count("usage --json")==11)
        switched.refresh(.grok,checkOriginal:true)
        s=try await idle(switched)
        precondition(s.accountChanged && count("usage --json")==11)
        try set("mode","ok")
        try set("account","example-account")
        switched.refresh(.grok,checkOriginal:true)
        s=try await idle(switched)
        precondition(s.verifiedAccount && count("usage --json")==12)
        switched.refreshPolicy = .manual
        switched.refreshDue(at:Date().addingTimeInterval(5000))
        precondition(!switched.state(.grok).busy)
        switched.disconnect(.grok)
        switched.refreshDue()
        precondition(!switched.state(.grok).enabled && count("usage --json")==12)
        print("PASS 2.x schedule, bounded renewal, re-login, outage, unsupported daemon, backoff, account switch, manual and opt-out")
        switched.stop()
        let cases:[(String,OnlineIssue)]=[("shell",.grokShell),("team",.noQuota),("loggedout",.signedOut)]
        for (mode,issue) in cases {
            try set("mode",mode)
            let check=service()
            check.connect(.grok)
            s=try await idle(check)
            precondition(s.error==issue && s.reply==nil && s.offersSignIn == (issue == .signedOut))
            if mode=="shell" {precondition(s.guidance(for:.grok)?.contains("/usage")==true)}
            check.stop()
        }
        print("PASS 2.x shell guidance, team-managed usage and rejected sign-in")
        for legacy in [false,true] {
            prefs.removePersistentDomain(forName:suite)
            prefs.set(["grok"],forKey:"online.autoConnect.clients.v1")
            prefs.set(true,forKey:"online.autoConnect.grokFirstRenewal.v1")
            if legacy {
                prefs.set("old",forKey:"online.grok.binding")
                prefs.set(true,forKey:"online.grok.connected")
                prefs.set(install.paths[.grok]!.resolvingSymlinksInPath().path,forKey:"online.grok.trusted")
            }
            let before=count("whoami --format json")
            let upgrade=service()
            upgrade.start()
            s=try await idle(upgrade)
            precondition(s.grokMigration && count("whoami --format json")==before)
            try set("mode","offline")
            upgrade.connectUnifiedGrok()
            s=try await idle(upgrade)
            precondition(s.error == .offline && s.identity == (legacy ? "old":nil))
            precondition(prefs.string(forKey:"online.grok.binding")==s.identity)
            let reads=count("whoami --format json")
            try set("account","other")
            try set("mode","ok")
            upgrade.refreshDue(at:Date().addingTimeInterval(600))
            upgrade.refresh(.grok)
            s=try await idle(upgrade)
            precondition(s.grokMigration && !s.verifiedAccount && count("whoami --format json")==reads)
            try set("account","none")
            upgrade.connectUnifiedGrok()
            s=try await idle(upgrade)
            precondition(s.offersSignIn && s.identity == (legacy ? "old":nil))
            upgrade.beginLogin(.grok)
            s=try await idle(upgrade)
            precondition(s.verifiedAccount && s.identity==binding && prefs.string(forKey:"online.grok.binding")==binding)
            upgrade.stop()
        }
        print("PASS 2.x legacy auto-discovery, failed migration, switch before retry, login and atomic rebind")
    }
    static func run() async throws {
        try await reviewedWrapper()
        try await unifiedCLI()
        try await firstUse()
        try await upgrade()
        try await existingUnbound()
        try await independentLogin()
        try await laterInstallation()
        try await racingLogin()
    }
}
