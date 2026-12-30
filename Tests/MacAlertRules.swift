import AppKit
import Foundation
import UserNotifications

private actor AlertVault:ProviderVault {
    private var items=[UUID:String]()
    func add(_ value:String,id:UUID,for provider:ProviderQuery.Provider) async throws {items[id]=value}
    func read(_ id:UUID,for provider:ProviderQuery.Provider) async throws -> String {items[id]!}
    func remove(_ id:UUID,for provider:ProviderQuery.Provider) async throws {items[id]=nil}
}

@main @MainActor struct MacAlertRules {
    static func main() async throws {
        let now=Date(),reset=now+3600
        func reading(_ value:Double,identity:String="private-workspace",observed:Date=now,
                     until:Date?=nil)->MenuAlertLedger.Reading {
            var state=OnlineState()
            state.enabled=true
            state.identity=identity
            let window=OnlineWindow(label:"Weekly",remaining:value,reset:until ?? reset,minutes:10080,meter:.credit)
            state.reply=OnlineReport(plan:nil,identity:identity,windows:[window],observed:observed)
            let result=VerifiedAllowance.current([.init(.grok,state:state)],at:observed)
            return MenuAlertLedger.Reading(result[0])
        }
        var ledger=MenuAlertLedger()
        var rules=AlertRules()
        rules.overrides[SubscriptionTool.grok.id]=5
        let low=reading(0.05)
        func eligible(_ item:MenuAlertLedger.Reading,at date:Date=now)->[MenuAlertLedger.Alert] {
            ledger.candidates([item],now:date){rules.threshold($0,mac:20)}
        }
        precondition(eligible(reading(0.0501)).isEmpty)
        rules.excluded.insert(low.value.alertID)
        precondition(eligible(low).isEmpty)
        rules.excluded=[]
        let sent=eligible(low)
        precondition(sent.count==1 && sent[0].id==low.cycle)
        ledger.record(sent)
        ledger=MenuAlertLedger(ledger.sent)
        precondition(eligible(reading(0.03,until:reset+600)).isEmpty)
        precondition(eligible(reading(0.02,until:reset-60)).isEmpty)
        precondition(eligible(reading(0.01,observed:reset+5,until:reset+600),at:reset+5).isEmpty)
        precondition(eligible(reading(0.01,identity:"another")).count==1)
        let fresh=reading(0.04,observed:reset+600,until:reset+7200)
        precondition(eligible(fresh,at:reset+600).isEmpty)
        ledger=MenuAlertLedger(ledger.sent)
        precondition(ledger.hasAlerted(fresh.value,at:reset+600))
        precondition(eligible(reading(0.92,observed:reset+610,until:reset+7200),at:reset+610).isEmpty)
        precondition(eligible(reading(0.04,observed:reset+620,until:reset+7200),at:reset+620).count==1)
        // 168.0.63 stored both a cycle hash and an item digest.
        ledger=MenuAlertLedger([sent[0].id:reset,sent[0].item:reset])
        let newEnd=now+7*86400
        precondition(eligible(reading(0.92,observed:now+10),at:now+10).isEmpty)
        precondition(eligible(reading(0.04,observed:now+20),at:now+20).isEmpty)
        precondition(eligible(reading(0.92,observed:now+120,until:newEnd),at:now+120).isEmpty)
        ledger=MenuAlertLedger(ledger.sent)
        let early=reading(0.04,observed:now+300,until:newEnd)
        let again=eligible(early,at:now+300)
        precondition(again.count==1)
        ledger.record(again)
        precondition(eligible(early,at:now+300).isEmpty)
        precondition(MenuAlertLedger.selected([sent[0].id],from:[fresh])==nil)
        print("PASS Mac threshold, exclusion, corrected cycle, fresh rollover, account change")

        let name="MacAlertRules."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        defer {prefs.removePersistentDomain(forName:name)}
        prefs.set(RefreshPolicy.manual.rawValue,forKey:RefreshPolicy.key)
        var calls=0,providerTime=now
        let access=ProviderAccess(prefs,vault:AlertVault(),clock:{providerTime}) { service,_,_,bind in
            calls+=1
            precondition(service == .go)
            let binding=ProviderQuery.Binding(kind:"workspace-member",scope:"PRIVATE",key:nil,expires:nil)
            await bind(binding)
            let windows:[ProviderQuery.Window]=[
                .init(period:"rolling",label:"5 h",used:97,remaining:3,reset:reset,expires:now+300,limited:false),
                .init(period:"weekly",label:"Week",used:89,remaining:11,reset:reset+7200,expires:now+300,limited:false)]
            return .init(binding:binding,observed:providerTime,expires:now+300,windows:windows,balance:nil)
        }
        let installation=try TestInstallation([.copilot])
        defer {installation.remove()}
        let center=AccountCenter(nil,providers:access,detect:installation.detect,login:{_,_,_ in fatalError()}) {tool,_ in
            precondition(tool == .copilot)
            let window=OnlineWindow(label:"Chat",remaining:0.02,reset:reset,minutes:0,meter:.copilot("chat"))
            return .init(plan:nil,identity:"fixture",windows:[window],observed:Date())
        }
        defer {center.stop()}
        let model=Model(preferences:prefs,accounts:center)
        model.quota=true
        model.snapshot=try Sample.history(at:now,count:15,tools:[5])
        access.connect(.go,token:"PRIVATE-FAKE")
        for _ in 0..<200 where access.state(.go).busy {try await Task.sleep(for:.milliseconds(10))}
        let items=MenuAlertLedger.readings(model,at:now)
        precondition(items.count==2 && model.verifiedAllowances(at:now).isEmpty)
        precondition(items.allSatisfy{rules.threshold($0.value,mac:20)==0})
        let original=QuotaAlerts.shared.rules(nil)
        defer {QuotaAlerts.shared.configure(original,for:nil)}
        rules.selected=Set(items.map{$0.value.alertID})
        rules.overrides[5]=20
        QuotaAlerts.shared.configure(rules,for:nil)
        var submissions=[UNNotificationRequest]()
        var permitted=true
        var permissionChecks=0
        let delivery=MacMenuPreferences.Delivery(permission:{permissionChecks+=1;return permitted ? .authorized:.denied},
            submit:{submissions.append($0)},cancel:{_ in fatalError("unexpected cancellation")})
        func restore()->MacMenuPreferences {
            let mac=MacMenuPreferences()
            mac.installAlertsForTests(prefs,delivery:delivery)
            return mac
        }
        func settle(_ mac:MacMenuPreferences) async throws {
            for _ in 0..<200 {
                if !mac.alertPendingForTests {return}
                try await Task.sleep(for:.milliseconds(10))
            }
            throw CocoaError(.coderInvalidValue)
        }
        precondition(restore().threshold==0)
        prefs.set(99,forKey:"quotaAlertThreshold")
        precondition(restore().threshold==0)
        prefs.set(5,forKey:"quotaAlertThreshold")
        let refusalName=name+".denied",refused=MacMenuPreferences()
        let refusalPrefs=UserDefaults(suiteName:refusalName)!
        defer {refusalPrefs.removePersistentDomain(forName:refusalName)}
        refusalPrefs.set(5,forKey:"quotaAlertThreshold")
        var recovered=[UNNotificationRequest]()
        refused.installAlertsForTests(refusalPrefs,delivery:.init(permission:delivery.permission,
            submit:{recovered.append($0)},cancel:delivery.cancel))
        permitted=false
        refused.notifyIfNeeded(model,now:now)
        try await settle(refused)
        precondition(refused.alertError != nil && recovered.isEmpty && permissionChecks==1)
        permitted=true
        let mac=restore()
        mac.notifyIfNeeded(model,now:now)
        mac.notifyIfNeeded(model,now:now)
        try await settle(mac)
        precondition(submissions.count==1 && calls==1)
        let message=submissions[0].content
        let ids=message.userInfo["cycles"] as! [String]
        precondition(ids.count==2 && message.body.contains("3%") && message.body.contains("11%"))
        precondition(message.body.contains("OpenCode Go") && !message.body.contains("PRIVATE"))
        precondition(ids.first==items[0].cycle)
        precondition(MenuAlertLedger.selected(ids,from:items)?.value.remaining==0.03)
        precondition(MenuAlertLedger.selected(ids,from:[items[1]])?.value.remaining==0.11)
        let next=restore()
        precondition(items.allSatisfy{next.hasAlerted($0.value,at:now)})
        next.notifyIfNeeded(model,now:now)
        try await settle(next)
        precondition(submissions.count==1)
        // No relaunch or visit to Settings. Repainting the same sample must
        // not trigger permission requests or submissions in a loop.
        func repaint(_ instance:MacMenuPreferences) async throws {
            for _ in 0..<3 {
                instance.notifyIfNeeded(model,now:Date())
                try await settle(instance)
            }
        }
        func freshGo() async throws {
            providerTime=Date()
            access.refresh(.go)
            for _ in 0..<200 where access.state(.go).busy {try await Task.sleep(for:.milliseconds(10))}
            precondition(!access.state(.go).busy)
        }
        try await repaint(refused)
        precondition(permissionChecks==2 && recovered.isEmpty)
        try await freshGo()
        try await repaint(refused)
        precondition(refused.alertError==nil && permissionChecks==3 && recovered.count==1,
                     "Mac alerts stayed blocked after permission was restored and quota refreshed")

        let retryName=name+".retry",retry=MacMenuPreferences()
        let retryPrefs=UserDefaults(suiteName:retryName)!
        defer {retryPrefs.removePersistentDomain(forName:retryName)}
        retryPrefs.set(5,forKey:"quotaAlertThreshold")
        var attempts=0
        retry.installAlertsForTests(retryPrefs,delivery:.init(permission:delivery.permission,submit:{_ in
            attempts+=1
            if attempts==1 {throw CocoaError(.fileWriteUnknown)}
        },cancel:{_ in fatalError("unexpected cancellation")}))
        try await repaint(retry)
        precondition(attempts==1 && retry.alertError != nil && permissionChecks==4)
        try await freshGo()
        try await repaint(retry)
        precondition(attempts==2 && retry.alertError==nil && permissionChecks==5 && calls==3,
                     "Mac alerts did not retry a transient submission failure exactly once on a fresh check")
        precondition(items.allSatisfy{retry.hasAlerted($0.value,at:Date())})
        print("PASS same-instance Mac recovery after denial or submission error, no retries on repaint")
        // Simulate a short sleep while two quota requests are in flight. Both
        // replies are newly timestamped after wake, but their checks predate it.
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let menu=MenuController.shared,awake=MacMenuPreferences.shared
        menu.install(model) {}
        defer {NSStatusBar.system.removeStatusItem(menu.item)}
        let wakePrefs=UserDefaults(suiteName:name+".wake")!
        defer {wakePrefs.removePersistentDomain(forName:name+".wake")}
        wakePrefs.set(5,forKey:"quotaAlertThreshold")
        awake.installAlertsForTests(wakePrefs,delivery:delivery)
        access.refresh(.go)
        center.connect(.copilot)
        let start=center.state(.copilot).lastAttempt
        precondition(start != nil && access.state(.go).busy && center.state(.copilot).busy)
        let wake=Date()
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didWakeNotification,object:nil)
        providerTime=Date()
        func settleMenu() async throws {
            for _ in 0..<200 where access.state(.go).busy || center.state(.copilot).busy {
                try await Task.sleep(for:.milliseconds(10))
            }
            precondition(!access.state(.go).busy && !center.state(.copilot).busy)
            menu.refresh()
            try await settle(awake)
        }
        try await settleMenu()
        let current=MenuAlertLedger.readings(model,at:Date())
        precondition(current.count==3 && current.allSatisfy{$0.value.observed>=wake})
        precondition(submissions.count==1,"Mac submitted quota alerts from checks started before wake")
        precondition(calls==4 && center.state(.copilot).lastAttempt==start && model.refreshPolicy == .manual)
        awake.openNotification(submissions[0].identifier,cycles:ids)
        precondition(awake.quotaNotice==ids.first && model.ui.accountSelection==5)
        // The first explicit refresh should deliver only its own fresh readings.
        providerTime=Date()
        access.refresh(.go)
        try await settleMenu()
        precondition(submissions.count==2 && calls==5 && submissions[1].content.body.contains("OpenCode Go"))
        precondition(center.state(.copilot).lastAttempt==start)
        center.refresh(.copilot)
        try await settleMenu()
        precondition(submissions.count==3 && submissions[2].content.body.contains("Chat"))
        // Go finishes while hidden. Copilot starts hidden but finishes after
        // showing quotas. Neither should be replayed on a new Mac ledger.
        let hiddenName=name+".hidden",hidden=MacMenuPreferences()
        let hiddenPrefs=UserDefaults(suiteName:hiddenName)!
        defer {hiddenPrefs.removePersistentDomain(forName:hiddenName)}
        hiddenPrefs.set(5,forKey:"quotaAlertThreshold")
        hidden.installAlertsForTests(hiddenPrefs,delivery:delivery)
        model.quota=false
        hidden.notifyIfNeeded(model,now:Date())
        providerTime=Date()
        access.refresh(.go)
        try await settleMenu()
        center.refresh(.copilot)
        precondition(center.state(.copilot).busy)
        model.quota=true
        hidden.notifyIfNeeded(model,now:Date())
        try await settleMenu()
        hidden.notifyIfNeeded(model,now:Date())
        try await settle(hidden)
        precondition(submissions.count==3,"Mac replayed a reading from a hidden quota check")
        model.privacy=true
        center.refresh(.copilot)
        try await settleMenu()
        hidden.notifyIfNeeded(model,now:Date())
        try await settle(hidden)
        precondition(submissions.count==4 && submissions[3].content.body.contains("Chat") &&
                     !submissions[3].content.body.contains("OpenCode Go"))
        print("PASS hidden and in-flight readings discarded, fresh Mac alert preserved in privacy mode")
        center.disconnect(.copilot)
        print("PASS pre-wake checks suppressed, manual mode retained, original click target and fresh Go and Copilot deliveries")
        access.disconnect(.go)
        precondition(MenuAlertLedger.readings(model,at:now).isEmpty)
        print("PASS Mac defaults, simulated denial, Go opt-in, combined request, click targets, launch and revocation")
    }
}
