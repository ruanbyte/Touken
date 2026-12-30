import AppKit
import SwiftUI

private actor TestVault:PhoneVault {
    var entries=[UUID:PushDestination]()
    private var locked:PhoneChannel?
    func lock(_ channel:PhoneChannel?){locked=channel}
    func add(_ value:PushDestination,id:UUID){entries[id]=value}
    func remove(_ channel:PhoneChannel,id:UUID){entries[id]=nil}
    func read(_ channel:PhoneChannel,id:UUID,interactive:Bool) throws -> PushDestination {
        guard channel != locked,let entry=entries[id] else {throw CancellationError()}
        return entry
    }
}
private actor Fixture {
    var fraction=0.23
    var bodies=[String]()
    var reset=Date()+3600
    func refill(){fraction=0.92;reset=reset+7*86400}
    func update(_ level:Double){fraction=level}
    var pause=false
    var continuation:CheckedContinuation<Void,Never>?
    func hold(){pause=true}
    func release(){pause=false;continuation?.resume();continuation=nil}
    func report(_ t:SubscriptionTool)->OnlineReport {
        if t == .copilot {
            let visible=OnlineWindow(label:"Chat",remaining:fraction,reset:reset,minutes:0,meter:.copilot("chat"))
            let other=OnlineWindow(label:"Completions",remaining:fraction>0.05 ? 0.3:fraction,reset:reset,minutes:0,meter:.copilot("completions"))
            return OnlineReport(plan:nil,identity:"private-identity",windows:[visible,other],observed:Date())
        }
        let w=OnlineWindow(label:"Weekly",remaining:fraction,reset:reset,minutes:10080,meter:.credit)
        return OnlineReport(plan:nil,identity:"private-identity",windows:[w],observed:Date())
    }
    func send(_ r:URLRequest) async ->(Data,HTTPURLResponse) {
        let body=String(decoding:r.httpBody!,as:UTF8.self)
        precondition(!body.contains("private-identity"))
        bodies.append(body)
        if pause && r.url!.host=="sctapi.ftqq.com" {await withCheckedContinuation{continuation=$0}}
        let result:String
        switch r.url!.host {
        case "api.day.app":result=#"{"code":200}"#
        case "sctapi.ftqq.com":result=#"{"code":0,"data":{"errno":0}}"#
        case "api.telegram.org":result=#"{"ok":true,"result":{"chat":{"type":"private","id":987654}}}"#
        default:fatalError("Unexpected service")
        }
        return (Data(result.utf8),HTTPURLResponse(url:r.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
    }
}
@main @MainActor enum AlertJourney {
    static func rollover() throws {
        let original=NSTimeZone.default
        defer {NSTimeZone.default=original}
        let midnight=ISO8601DateFormatter().date(from:"2027-01-01T00:00:00+08:00")!
        let first=midnight-10
        func sample(_ id:String,_ at:Date,_ reset:Date,_ balance:Double)->AlertItem {
            var v=AllowanceValue(client:2,period:id,remaining:balance,reset:reset,observed:at,minutes:0,verifiedAccount:true)
            v.alertID=id
            return AlertItem(value:v,started:at,explicit:false)
        }
        var rules=AlertRules(),book=PushLedger()
        rules.enabled=true;rules.target=UUID();rules.since=first-60
        rules.selected=["rolling","weekly"]
        NSTimeZone.default=TimeZone(identifier:"Asia/Singapore")!
        let hits=book.candidates([sample("weekly",first,first+86400,0.04),
            sample("rolling",first,midnight+60,0.03),sample("other",first,midnight+60,0)],rules:rules,at:first)
        precondition(hits.map(\.id)==["rolling","weekly"])
        let cardItem=sample("Demo · Weekly quota",first,midnight+60,0.05)
        let card=AlertMessage([cardItem],details:true,channel:.wechat)
        let amount=QuotaEntry.remainingText(0.05)
        precondition(card.title.prefix(30).hasPrefix(amount) && card.title.contains("Grok Build"))
        precondition(card.body.contains("Demo · Weekly quota") && card.body.contains(QuotaEntry.lowText(0.05)))
        let empty=AlertMessage([sample("week",first,midnight+60,0)],details:true,channel:.wechat)
        precondition(empty.title.hasPrefix(QuotaEntry.remainingText(0)) && empty.body.contains(QuotaEntry.lowText(0)))
        let hidden=AlertMessage([cardItem],details:false,channel:.wechat)
        precondition(hidden.title==AlertMessage([],details:false).title && hidden.body==AlertMessage([],details:false).body)
        let batch=AlertMessage(hits,details:true,channel:.wechat)
        precondition(batch.body.contains("rolling") && batch.body.contains("weekly") && !batch.body.contains("other"))
        for c in [PhoneChannel.bark,.telegram] {
            let original=AlertMessage([cardItem],details:true)
            let current=AlertMessage([cardItem],details:true,channel:c)
            precondition(current.title==original.title && current.body==original.body)
        }
        print("PASS WeChat truncated card, self-contained body, exhausted, hidden, batch, other channels unchanged")
        let message=AlertMessage(hits,details:true)
        precondition(message.body.contains("rolling") && message.body.contains("weekly") && !message.body.contains("other"))
        let ticket=UUID()
        book.reserve(hits,id:ticket);book.finish(ticket,.accepted,now:first)
        book=try JSONDecoder().decode(PushLedger.self,from:JSONEncoder().encode(book))
        NSTimeZone.default=TimeZone(identifier:"America/Los_Angeles")!
        rules.level=20
        let revised=sample("rolling",midnight+20,midnight+180,0.03)
        precondition(book.candidates([revised],rules:rules,at:midnight+20).isEmpty)
        precondition(book.candidates([revised],rules:rules,at:midnight+70).isEmpty)
        precondition(book.candidates([revised],rules:rules,at:midnight+180).isEmpty)
        let fresh=sample("rolling",midnight+181,midnight+3600,0.02)
        let weekly=sample("weekly",midnight+181,first+86400,0.02)
        precondition(book.candidates([fresh,weekly],rules:rules,at:midnight+181).isEmpty)
        book=try JSONDecoder().decode(PushLedger.self,from:JSONEncoder().encode(book))
        let restored=sample("rolling",midnight+182,midnight+3600,0.92)
        precondition(book.candidates([restored],rules:rules,at:midnight+182).isEmpty)
        let next=book.candidates([sample("rolling",midnight+183,midnight+3600,0.04),weekly],rules:rules,at:midnight+183)
        precondition(next.map(\.id)==["rolling"] && book.entries["weekly"]?.status == .accepted)
        var early=PushLedger()
        early.reserve(hits,id:ticket,rules:rules)
        early.finish(ticket,.accepted,now:first)
        let after=first+7*86400
        rules.level=5
        for (t,end,balance) in [(1.0,midnight+60,0.92),(2,midnight+60,0.04),(3,after,0.08),(4,after,0.01)] {
            let reading=sample("rolling",first+t,end,balance)
            precondition(early.candidates([reading],rules:rules,at:first+t).isEmpty)
            precondition(early.entries["rolling"] != nil)
        }
        let stale=sample("rolling",first+5,after+1,0.92)
        precondition(early.candidates([stale],rules:rules,at:first+305).isEmpty)
        precondition(early.entries["rolling"] != nil)
        let refill=sample("rolling",first+310,after+300,0.92)
        precondition(early.candidates([refill],rules:rules,at:first+310).isEmpty)
        early=try JSONDecoder().decode(PushLedger.self,from:JSONEncoder().encode(early))
        let drop=sample("rolling",first+320,after+300,0.04)
        precondition(early.candidates([drop],rules:rules,at:first+320).count==1)
        precondition(early.entries["weekly"]?.status == .accepted)
        early.reserve([drop],id:ticket,rules:rules)
        early.finish(ticket,.unknown,now:first+320)
        precondition(early.candidates([drop],rules:rules,at:first+321).isEmpty)
        var limited=PushLedger()
        limited.reserve(next,id:ticket);limited.finish(ticket,.limited(3600),now:midnight+181)
        let prior=sample("rolling",midnight+3780,midnight+7200,0.01)
        precondition(limited.candidates([prior],rules:rules,at:midnight+3782).isEmpty)
        let newer=sample("rolling",midnight+3783,midnight+7200,0.01)
        precondition(limited.candidates([newer],rules:rules,at:midnight+3783).count==1)
        print("PASS New Year, time zone switch, sorted opt-in batch, reset correction, independent windows and rate-limit recovery")
    }

    static func phoneDraft(_ model:Model,_ center:PhoneConnections,_ alerts:QuotaAlerts,recheckBark:() async throws->Void) async throws {
        let oldTab=model.ui.settingsTab,wasOpen=model.settings,original=alerts.rules(.wechat)
        model.ui.settingsTab=PreferencePane.notifications.rawValue
        model.settings=true
        var off=original
        off.enabled=false
        alerts.configure(off,for:.wechat)
        defer {
            alerts.configure(original,for:.wechat)
            model.ui.settingsTab=oldTab
            model.settings=wasOpen
        }
        let width=PreferenceLayout.detail-60
        func editors(_ expanded:Bool)->some View {
            HStack(alignment:.top,spacing:0) {
                AlertSettings(model:model,channel:.bark,connections:center,alerts:alerts,expanded:expanded).frame(width:width)
                AlertSettings(model:model,channel:.wechat,connections:center,alerts:alerts).frame(width:width)
            }
        }
        let host=NSHostingView(rootView:editors(true))
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:width*2,height:440),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.contentView=host
        panel.orderBack(nil)
        defer {panel.orderOut(nil);panel.contentView=nil}
        func toggleDetails(_ channel:PhoneChannel) async throws {
            panel.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            // The first row is Show quota details. Only dispatch to this panel.
            let point=NSPoint(x:(channel == .bark ? width:width*2)-18,y:host.bounds.height-11)
            for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                panel.sendEvent(event)
            }
            try await Task.sleep(for:.milliseconds(180))
        }
        try await Task.sleep(for:.milliseconds(150))
        let saved=alerts.rules(.bark),clean=host.fittingSize.height
        precondition(saved.enabled && !model.settingsLocked)
        try await toggleDetails(.bark)
        precondition(host.fittingSize.height>clean+5,"The phone editor didn't display its unsaved changes row")
        precondition(model.settingsLocked && model.exitProtection == .editing && model.shouldDelayUpdate,
                     "A phone rule draft can be replaced by a menu or notification action")
        precondition(alerts.rules(.bark)==saved && model.ui.pendingPhoneRules == [.bark])
        try await toggleDetails(.wechat)
        precondition(model.ui.pendingPhoneRules == [.bark,.wechat] && alerts.rules(.wechat)==off)
        host.rootView=editors(false)
        try await Task.sleep(for:.milliseconds(150))
        precondition(host.fittingSize.height<clean+5 && model.ui.pendingPhoneRules == [.bark,.wechat])
        // Advance only the delivery cutoff, as a successful revalidation does.
        alerts.configure(saved,for:.bark)
        let reverified=alerts.rules(.bark)
        precondition(reverified.since>saved.since)
        host.rootView=editors(true)
        try await Task.sleep(for:.milliseconds(150))
        precondition(host.fittingSize.height>clean+5 && model.ui.pendingPhoneRules == [.bark,.wechat])
        model.presentUpdates()
        model.leaveSettings(.pane(.notifications))
        precondition(model.ui.settingsTab==PreferencePane.notifications.rawValue && model.ui.settingsDeparture==nil)
        model.leaveSettings(.pane(.menu))
        precondition(model.ui.settingsTab==PreferencePane.notifications.rawValue && model.ui.settingsDeparture == .pane(.menu))
        model.ui.settingsDeparture=nil // Keep Editing
        // A rejected delivery disables the existing destination, even if
        // the user folded that channel while working on another one.
        host.rootView=editors(false)
        try await Task.sleep(for:.milliseconds(150))
        var rejected=reverified
        rejected.enabled=false
        alerts.configure(rejected,for:.bark)
        center.reject(.bark)
        try await Task.sleep(for:.milliseconds(150))
        precondition(center.inaccessible(.bark) && center.reference(.bark)==rejected.target)
        precondition(model.ui.pendingPhoneRules == [.bark,.wechat],"Rejection erased the folded draft for the same phone")
        try await recheckBark()
        host.rootView=editors(true)
        try await Task.sleep(for:.milliseconds(150))
        precondition(!center.inaccessible(.bark) && center.reference(.bark)==rejected.target)
        precondition(model.ui.pendingPhoneRules == [.bark,.wechat] && alerts.rules(.bark)==rejected)
        try await toggleDetails(.bark)
        precondition(model.ui.pendingPhoneRules == [.wechat] && model.settingsLocked)
        try await toggleDetails(.wechat)
        precondition(!model.settingsLocked && alerts.rules(.bark)==rejected && alerts.rules(.wechat)==off)
        try await toggleDetails(.wechat)
        model.leaveSettings(.close)
        precondition(model.settings && model.ui.settingsDeparture == .close)
        model.leaveSettings(.close,discardChanges:true)
        precondition(!model.settings && model.ui.settingsDeparture==nil && !model.settingsLocked)
        precondition(alerts.rules(.bark)==rejected && alerts.rules(.wechat)==off)
        alerts.configure(saved,for:.bark)
        print("PASS edits to two channels survive folding, rejection and revalidation, protect navigation and quit, and never enable a channel on discard")
    }

    static func main() async throws {
        try rollover()
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let domain="alerts.test."+UUID().uuidString,prefs=UserDefaults(suiteName:domain)!
        defer{prefs.removePersistentDomain(forName:domain)}
        let installation=try TestInstallation([.grok,.copilot])
        defer{installation.remove()}
        let f=Fixture()
        let accounts=AccountCenter(nil,detect:installation.detect,login:{_,_,_ in fatalError()},fetch:{t,_ in
            precondition(t != .codex)
            return await f.report(t)
        })
        defer{accounts.stop()}
        let model=Model(preferences:prefs,accounts:accounts)
        model.snapshot=try Sample.history(at:Date(),count:6,tools:[2])
        let vault=TestVault()
        var code=""
        var testTime=Date(),testResult=PushResult.accepted
        let center=PhoneConnections(prefs,vault:vault,clock:{testTime},prepare:{c,key,_ in
            PushDestination(channel:c,key:key,chatID:c == .telegram ? 987654:nil)
        },send:{_,title,_ in code=String(title.suffix(6));return testResult})
        let transport=AlertTransport(request:{await f.send($0)})
        let file=Sample.out.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:file)}
        let alerts=QuotaAlerts(defaults:prefs,file:file,connections:center,transport:transport)
        func pump() async throws {
            for _ in 0..<500 where accounts.state(.grok).busy {try await Task.sleep(for:.milliseconds(5))}
            for _ in 0..<10 {alerts.refresh(model,now:Date());try await Task.sleep(for:.milliseconds(10))}
        }
        func idle(_ c:PhoneChannel) async throws {
            for _ in 0..<500 where center.state(c).busy {try await Task.sleep(for:.milliseconds(5))}
        }
        accounts.connect(.grok)
        try await pump()
        let all=AlertItem.current(model,Date())
        precondition(all.count==1 && all[0].value.client==2,accounts.state(.grok).status(Date()))
        let item=all[0]
        precondition(PhoneChannel.available == [.bark,.wechat])
        precondition(!center.test(.telegram,input:"disabled"))
        let before=await f.bodies.count
        precondition(before==0)
        func render<V:View>(_ view:V,_ name:String,_ dark:Bool) throws {
            let host=NSHostingView(rootView:view.background(Color(nsColor:.windowBackgroundColor)))
            host.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            host.frame=NSRect(origin:.zero,size:host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let image=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name+".png"))
        }
        try render(NotificationPreferences(model:model).frame(width:580),"alert-settings",false)
        try render(PhoneAlertPreferences(model:model).preferencesGroup().frame(width:540),"alert-phone",true)
        try render(AlertSettings(model:model,channel:.bark).preferencesGroup().frame(width:480),"alert-rules",false)
        for c in PhoneChannel.available {try render(PhoneConnectionView(channel:c),c.rawValue,true)}
        for c in PhoneChannel.available {
            let key=c == .bark ? "SyntheticBark" : c == .wechat ? "SCT1234567890XX":"123456789:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
            center.test(c,input:key)
            try await idle(c)
            center.verify(c,code:code)
            try await idle(c)
            var rules=AlertRules()
            rules.target=center.reference(c)
            precondition(rules.target != nil)
            rules.enabled=true;rules.selected=[item.id];rules.details=c == .bark
            alerts.configure(rules,for:c)
        }
        try await phoneDraft(model,center,alerts) {
            testTime.addTimeInterval(20)
            precondition(center.test(.bark,input:""))
            try await idle(.bark)
            center.verify(.bark,code:code)
        }
        // Mirror the real pane width. Exercise all eight combinations, including
        // both connected channels, unavailable reasons and multiple quotas.
        do {
            let tools:[SubscriptionTool]=[.codex,.grok,.copilot]
            let mock=try TestInstallation(tools)
            defer {mock.remove()}
            let online=AccountCenter(nil,detect:mock.detect,login:{_,_,_ in fatalError()},fetch:{t,_ in
                if t == .copilot {return await f.report(t)}
                let w=OnlineWindow(label:L("周额度","Weekly quota"),remaining:0.99,reset:Date()+3600,minutes:10080,meter:.credit)
                return OnlineReport(plan:nil,identity:"private-identity",windows:[w],observed:Date())
            })
            defer {online.stop()}
            let page=Model(preferences:prefs,accounts:online)
            page.snapshot=model.snapshot
            page.quota=true
            for tool in tools {
                online.connect(tool)
                for _ in 0..<200 where online.state(tool).busy {try await Task.sleep(for:.milliseconds(10))}
            }
            let rows=AlertItem.current(page,Date())
            precondition(rows.count==4,"Expected four quotas, got \(rows.count)")
            prefs.set(5,forKey:"quotaAlertThreshold")
            MacMenuPreferences.shared.installAlertsForTests(prefs,delivery:.init(permission:{.authorized},submit:{_ in fatalError()},cancel:{_ in fatalError()}))
            var sizes=[NSSize]()
            for mask in 0..<8 {
                let editors=Set(PhoneChannel.available.enumerated().compactMap{mask & (1 << $0.offset) != 0 ? $0.element:nil})
                let view=NotificationPreferences(model:page,connections:center,alerts:alerts,editors:editors,unavailable:mask & 4 != 0)
                let dark=AppLanguage.isChinese ? mask%2==0:mask%2==1
                let width=PreferenceLayout.detail-60
                let surface=view.frame(width:width).padding(12).background(Color(nsColor:.windowBackgroundColor))
                    .environment(\.colorScheme,dark ? .dark:.light)
                let host=NSHostingView(rootView:surface)
                let window=NSPanel(contentRect:NSRect(x:0,y:0,width:width+24,height:440),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                window.isReleasedWhenClosed=false
                window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
                window.contentView=host
                window.orderBack(nil)
                defer {window.orderOut(nil);window.contentView=nil}
                try await Task.sleep(for:.milliseconds(80))
                window.setContentSize(host.fittingSize)
                try await Task.sleep(for:.milliseconds(70))
                host.layoutSubtreeIfNeeded()
                sizes.append(host.fittingSize)
                precondition(host.fittingSize.width==width+24)
                let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
                host.cacheDisplay(in:host.bounds,to:rep)
                let name="notifications-\(AppLanguage.active.rawValue)-\(mask).png"
                try rep.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name))
                if mask==7 {
                    let scroll=ScrollView { view }.preferenceScrolling().frame(width:width,height:434)
                        .background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark:.light)
                    let viewport=NSHostingView(rootView:scroll)
                    window.contentView=viewport
                    window.setContentSize(NSSize(width:width,height:434))
                    try await Task.sleep(for:.milliseconds(200))
                    func find(_ v:NSView)->NSScrollView? {
                        if let scroller=v as? NSScrollView {return scroller}
                        for child in v.subviews {if let match=find(child){return match}}
                        return nil
                    }
                    let native=find(viewport)!,doc=native.documentView!
                    precondition(doc.frame.height>native.contentSize.height*2)
                    let bottom=doc.isFlipped ? doc.bounds.maxY-native.contentSize.height:0
                    native.contentView.scroll(to:NSPoint(x:0,y:bottom))
                    native.reflectScrolledClipView(native.contentView)
                    try await Task.sleep(for:.milliseconds(150))
                    precondition(abs(native.documentVisibleRect.minY-bottom)<2)
                    let shot=viewport.bitmapImageRepForCachingDisplay(in:viewport.bounds)!
                    viewport.cacheDisplay(in:viewport.bounds,to:shot)
                    try shot.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent("bottom-"+AppLanguage.active.rawValue+".png"))
                    print("PASS native scroll to bottom",native.contentSize.height,doc.frame.height)
                }
            }
            for n in 0..<8 {
                for bit in [1,2,4] where n & bit == 0 {precondition(sizes[n|bit].height>sizes[n].height+90)}
            }
            print("PASS all eight phone and availability expansion states with Mac rules and four quotas")
        }
        for v in [0.18,0.04,0.03] {
            if v==0.04 {
                let other=alerts.rules(.bark)
                var expected=alerts.rules(.wechat)
                // Keep the real editor open across revalidation. An internal
                // delivery cutoff must not add the unsaved-changes row.
                let width=PreferenceLayout.detail-60
                let editor=AlertSettings(model:model,channel:.wechat,connections:center,alerts:alerts)
                let host=NSHostingView(rootView:editor.frame(width:width))
                let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:width,height:440),
                                  styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.isReleasedWhenClosed=false
                panel.contentView=host
                panel.orderBack(nil)
                defer {panel.orderOut(nil);panel.contentView=nil}
                try await Task.sleep(for:.milliseconds(100))
                let cleanHeight=host.fittingSize.height
                precondition(cleanHeight>100)
                testTime.addTimeInterval(20)
                testResult = .invalid
                precondition(center.test(.wechat,input:""))
                try await idle(.wechat)
                precondition(center.inaccessible(.wechat))
                // The low reading arrives during the outage. Delay evaluation
                // until after confirmation so only the per-channel cutoff can
                // distinguish the two deliveries.
                await f.update(v)
                accounts.refresh(.grok)
                for _ in 0..<500 where accounts.state(.grok).busy {try await Task.sleep(for:.milliseconds(5))}
                precondition(AlertItem.current(model,Date()).first?.value.remaining==v)
                testTime.addTimeInterval(20)
                testResult = .accepted
                precondition(center.test(.wechat,input:""))
                try await idle(.wechat)
                center.verify(.wechat,code:code)
                precondition(!center.inaccessible(.wechat))
                try await pump()
                let received=await f.bodies.count
                precondition(received==1 && alerts.ledger(.wechat).entries[item.id]==nil,
                             "Retest released a reading collected while the channel was rejected")
                expected.since=alerts.rules(.wechat).since
                precondition(alerts.rules(.wechat)==expected && alerts.rules(.bark)==other)
                precondition(alerts.ledger(.bark).entries[item.id]?.status == .accepted)
                precondition(abs(host.fittingSize.height-cleanHeight)<2,"Reverification marked a clean editor as changed")
                print("PASS retest discards only the rejected channel’s old reading and preserves both rules")
                await vault.lock(.wechat)
                accounts.refresh(.grok)
                try await pump()
                precondition(center.inaccessible(.wechat) && !center.inaccessible(.bark))
                await vault.lock(nil)
                testTime.addTimeInterval(20)
                precondition(center.test(.wechat,input:""))
                try await idle(.wechat)
                center.verify(.wechat,code:code)
                precondition(!center.inaccessible(.wechat))
                try await pump()
                let unlocked=await f.bodies.count
                precondition(unlocked==1 && alerts.ledger(.wechat).entries[item.id]==nil,
                             "Keychain unlock replayed a low reading from before confirmation")
                precondition(alerts.rules(.wechat).since>expected.since)
                expected.since=alerts.rules(.wechat).since
                precondition(alerts.rules(.wechat)==expected && alerts.rules(.bark)==other)
                precondition(abs(host.fittingSize.height-cleanHeight)<2)
                testTime.addTimeInterval(20)
                precondition(center.test(.wechat,input:""))
                try await idle(.wechat)
                center.verify(.wechat,code:code)
                precondition(alerts.rules(.wechat)==expected,"A healthy retest reset the delivery cutoff")
                print("PASS Keychain retest requires fresh readings, healthy retest and clean editor unchanged")
            }
            await f.update(v)
            accounts.refresh(.grok)
            try await pump()
            let count=await f.bodies.count
            precondition(count==(v>0.05 ? 0:2),"Unexpected deliveries \(count)")
        }
        let messages=await f.bodies
        precondition(messages.filter{$0.contains("Grok")}.count==1)
        for c in PhoneChannel.available {
            precondition(alerts.ledger(c).entries[item.id]?.status == .accepted)
        }
        // A second quota crosses its threshold while the first request is in flight.
        await f.update(0.18)
        accounts.disconnect(.grok)
        accounts.connect(.copilot)
        func waitForCopilot() async throws {
            for _ in 0..<500 where accounts.state(.copilot).busy {try await Task.sleep(for:.milliseconds(5))}
            precondition(!accounts.state(.copilot).busy)
        }
        func refreshCopilot() async throws {
            try await waitForCopilot()
            alerts.refresh(model,now:Date())
        }
        try await refreshCopilot()
        let categories=AlertItem.current(model,Date())
        precondition(categories.count==2 && categories.allSatisfy{$0.value.client==6})
        var bark=alerts.rules(.bark)
        bark.selected=Set(categories.map(\.id))
        alerts.configure(bark,for:.bark)
        var other=alerts.rules(.wechat)
        other.selected=bark.selected;other.level=20
        alerts.configure(other,for:.wechat)
        model.privacy=true
        alerts.refresh(model,now:Date())
        accounts.refresh(.copilot)
        try await refreshCopilot()
        model.privacy=false
        alerts.refresh(model,now:Date())
        let prior=await f.bodies.count
        precondition(prior==2)
        await f.hold()
        accounts.refresh(.copilot)
        try await refreshCopilot()
        for _ in 0..<100 where await f.bodies.count<3 {try await Task.sleep(for:.milliseconds(10))}
        let snapshot=try Data(contentsOf:file)
        precondition(!String(decoding:snapshot,as:UTF8.self).contains("private-identity"))
        let recovered=QuotaAlerts(defaults:prefs,file:file,connections:PhoneConnections(prefs,vault:vault),transport:transport)
        precondition(recovered.ledger(.wechat).entries.values.filter{$0.status == .unknown}.count==1)
        await f.update(0.04)
        accounts.refresh(.copilot)
        try await refreshCopilot()
        await f.release()
        for _ in 0..<100 where await f.bodies.count<5 {try await Task.sleep(for:.milliseconds(10))}
        try await Task.sleep(for:.milliseconds(40))
        let after=await f.bodies.count
        precondition(after==5)
        precondition(categories.allSatisfy{alerts.ledger(.wechat).entries[$0.id]?.status == .accepted})
        precondition(categories.allSatisfy{alerts.ledger(.bark).entries[$0.id]?.status == .accepted})
        print("PASS Copilot only, two categories, independent thresholds, privacy pause, pending recovery")
        let loaded=QuotaAlerts(defaults:prefs,file:file,connections:center,transport:transport)
        for c in PhoneChannel.available {precondition(loaded.ledger(c).entries[item.id]?.status == .accepted)}
        var rules=alerts.rules(.bark)
        rules.since=Date.distantPast;rules.selected=[item.id]
        var ledger=PushLedger()
        let now=Date()
        func reading(_ remaining:Double,_ age:Double=0)->AlertItem {
            var v=AllowanceValue(client:2,period:"week",remaining:remaining,reset:now+600,observed:now-age,minutes:10080,verifiedAccount:true)
            v.alertID=item.id
            return AlertItem(value:v,started:now-age,explicit:false)
        }
        for (input,expected) in [(reading(0.0501),0),(reading(0.05,299),1),(reading(0,300),0),(reading(0),1),(reading(0,-1),0)] {
            precondition(ledger.candidates([input],rules:rules,at:now).count==expected)
        }
        let ticket=UUID()
        ledger.reserve([reading(0.02)],id:ticket)
        ledger.finish(ticket,.unknown,now:now)
        precondition(ledger.candidates([reading(0)],rules:rules,at:now).isEmpty)
        var retry=PushLedger()
        retry.reserve([reading(0)],id:ticket)
        retry.finish(ticket,.failed,now:now)
        precondition(retry.candidates([reading(0)],rules:rules,at:now+61).isEmpty)
        let newer=reading(0,-62).value
        let refreshed=AlertItem(value:newer,started:now+61,explicit:false)
        precondition(retry.candidates([refreshed],rules:rules,at:now+62).count==1)
        // Recover both categories, then revoke WeChat while its next low
        // batch is already with the service. Its late success must be ignored.
        await f.refill()
        func refreshLoaded() async throws {
            accounts.refresh(.copilot)
            for _ in 0..<500 where accounts.state(.copilot).busy {try await Task.sleep(for:.milliseconds(5))}
            loaded.refresh(model,now:Date())
        }
        try await refreshLoaded()
        for c in PhoneChannel.available {
            precondition(categories.allSatisfy{loaded.ledger(c).entries[$0.id]==nil})
        }
        let reopened=QuotaAlerts(defaults:prefs,file:file,connections:center,transport:transport)
        await f.hold()
        await f.update(0.04)
        accounts.refresh(.copilot)
        for _ in 0..<500 where accounts.state(.copilot).busy {try await Task.sleep(for:.milliseconds(5))}
        reopened.refresh(model,now:Date())
        for _ in 0..<200 where await f.bodies.count<7 {try await Task.sleep(for:.milliseconds(5))}
        let submitted=await f.bodies.count
        precondition(submitted==7 && categories.allSatisfy{reopened.ledger(.wechat).entries[$0.id]?.status == .pending})
        center.disconnect(.wechat)
        await f.release()
        try await idle(.wechat)
        for _ in 0..<10 {reopened.refresh(model,now:Date());try await Task.sleep(for:.milliseconds(10))}
        let finalCount=await f.bodies.count
        precondition(finalCount==7 && !reopened.rules(.wechat).enabled && center.reference(.wechat)==nil)
        let final=QuotaAlerts(defaults:prefs,file:file,connections:center,transport:transport)
        precondition(categories.allSatisfy{final.ledger(.wechat).entries[$0.id]?.status == .unknown})
        precondition(categories.allSatisfy{final.ledger(.bark).entries[$0.id]?.status == .accepted})
        print("PASS early recovery persisted, one new batch per channel, revoke during send, late success ignored")
        // Resume All starts its own check before the menu observer runs.
        // Use the real pause/resume path with local fixtures and no second check.
        model.connect(using:LiveSources(home:installation.home,storage:installation.home.appendingPathComponent("db"),paused:[]))
        defer {model.disconnect()}
        for _ in 0..<500 where model.loading {try await Task.sleep(for:.milliseconds(10))}
        precondition(model.connected && !model.loading)
        await f.refill()
        accounts.refresh(.copilot)
        try await waitForCopilot()
        final.refresh(model,now:Date())
        precondition(categories.allSatisfy{final.ledger(.bark).entries[$0.id]==nil})
        await f.update(0.03)
        accounts.refresh(.copilot)
        try await waitForCopilot()
        precondition(AlertItem.current(model,Date()).first?.value.remaining==0.03)
        await model.pauseEverything()
        final.refresh(model,now:Date())
        precondition(accounts.requestsPaused && accounts.state(.copilot).reply==nil)
        await f.update(0.04)
        await model.resumeEverything(includeGap:true)
        let firstAttempt=accounts.state(.copilot).lastAttempt
        precondition(!accounts.requestsPaused && firstAttempt != nil)
        final.refresh(model,now:Date())
        try await waitForCopilot()
        final.refresh(model,now:Date())
        for _ in 0..<200 where final.ledger(.bark).entries[categories[0].id]?.status != .accepted {
            try await Task.sleep(for:.milliseconds(5))
        }
        let resumed=await f.bodies
        precondition(accounts.state(.copilot).lastAttempt==firstAttempt)
        precondition(resumed.count==finalCount+1 && resumed.last?.contains("4%")==true,
                     "First fresh low quota after Resume All was lost or stale")
        precondition(categories.allSatisfy{final.ledger(.bark).entries[$0.id]?.status == .accepted})
        print("PASS Resume All discards the old 3% reading and delivers the first new 4% reading exactly once")
        final.disconnectAll()
        for c in PhoneChannel.available {precondition(!final.rules(c).enabled && center.reference(c)==nil)}
        print("PASS no Codex: Grok 23→18→4→3, two isolated deliveries, privacy, restart, expiry, cutoff, unknown result, revoke")
    }
}
