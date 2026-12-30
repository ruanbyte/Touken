import SwiftUI
import AppKit
import UsageCore

// SwiftUI can move the actions as quota and pricing rows come and go.
// Locate the actual controls in the fixture without using the system pointer.
struct MenuActionProbe:NSViewRepresentable {
    final class Anchor:NSView {
        var id=""
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    let id:String
    func makeNSView(context:Context)->Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {view.id=id}
}

#if !WINDOW_PROBE
@main
#endif
@MainActor enum MenuBar168 {
    static func main() {
        let quota=ProcessInfo.processInfo.environment["TP_MENU_QUOTA_UI"]=="1"
        let interactive=quota || ProcessInfo.processInfo.environment["TP_MENU_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {
                if quota {try await quotaJourney()} else {try await run(interactive)}
                exit(0)
            }
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    // Drive the real status item and a fixture-only popover. No saved login or pointer input.
    private actor Meter {
        var calls=0
        private(set) var logins=0
        func signIn(){logins+=1}
        func fetch() throws -> OnlineReport {
            calls+=1
            if calls==3 || calls==6 {throw OnlineIssue.expired}
            if calls==5 {throw OnlineIssue.noQuota}
            let w=OnlineWindow(label:L("周额度","Weekly quota"),remaining:calls==1 ? 0:calls==2 ? 0.46:0.62,
                               reset:Date().addingTimeInterval(600),minutes:10080)
            return OnlineReport(plan:nil,identity:"PRIVATE",windows:[w],observed:Date())
        }
    }
    private enum Failure:Error {case missing(String)}
    static func quotaJourney() async throws {
        let suite="MenuQuota-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let installation=try TestInstallation([.codex,.grok])
        defer {installation.remove();prefs.removePersistentDomain(forName:suite)}
        ToolDiscovery.shared=ToolDiscovery(home:installation.home,system:false)
        let meter=Meter()
        let center=AccountCenter(nil,detect:installation.detect,login:{tool,_,_ in precondition(tool == .codex);await meter.signIn()},
                                 fetch:{tool,_ in
                                     if tool == .grok {throw OnlineIssue.expired}
                                     return try await meter.fetch()
                                 })
        defer {center.stop()}
        let model=Model(preferences:prefs,accounts:center)
        model.quota=true;model.ui.barStyle=4;model.ui.appearance=1
        model.snapshot=try Sample.history(at:Date(),count:12,tools:[0,7])
        let menu=MenuController.shared
        var time=Date(),opens=0
        menu.clock={time}
        menu.install(model){opens+=1}
        menu.selection.tool=0
        let panel=NSWindow(contentRect:CGRect(x:0,y:0,width:376,height:610),styleMask:.borderless,backing:.buffered,defer:false)
        let host=NSHostingView(rootView:MenuPanel(model:model,selection:menu.selection,maxHeight:728,firstOpen:false)
            .background(Color.previewPaper))
        panel.contentView=host;panel.orderBack(nil)
        defer {panel.orderOut(nil)}
        func show(_ name:String) async throws -> String {
            for _ in 0..<80 where center.state(.codex).busy || center.state(.codex).signingIn {try await Task.sleep(for:.milliseconds(25))}
            if name != "zero" && name != "stale" {time=Date()}
            menu.refresh()
            try await pause()
            panel.setContentSize(host.fittingSize)
            try await pause()
            try capture(panel,name)
            let tip=menu.item.button?.toolTip ?? ""
            guard !tip.contains("PRIVATE") else {throw Failure.missing("redaction")}
            print(name,tip.replacingOccurrences(of:"\n",with:" | "))
            let visible=model.allowances(at:time,client:nil)
            guard ((try? visibleControl(panel,"menu.quotaDisclosure")) != nil) == !visible.isEmpty else {
                throw Failure.missing("quota visibility "+name)
            }
            for forbidden in ["menu.checkLogin.codex","menu.refresh.codex","menu.quotaDetails.7","menu.localSetup","login.codex"] {
                guard (try? visibleControl(panel,forbidden)) == nil else {throw Failure.missing("unexpected "+forbidden)}
            }
            return tip
        }
        center.connect(.codex)
        try await pause()
        guard let observed=center.state(.codex).reply?.observed else {throw Failure.missing("connection")}
        time=observed.addingTimeInterval(299)
        let zero=try await show("zero")
        guard zero.localizedCaseInsensitiveContains(L("已用完","Used up")),zero.localizedCaseInsensitiveContains(L("重置","Resets")) else {throw Failure.missing("zero")}
        let windows=model.allowances(at:time,client:nil)
        precondition(windows.count==1 && MenuLabel.quotaText(current:windows)=="0%")
        try await press(panel,"menu.quotaDisclosure")
        try capture(panel,"zero-detail")
        try await press(panel,"menu.quotaDisclosure")
        try await press(panel,"menu.status")
        panel.setContentSize(host.fittingSize)
        try await pause()
        try await press(panel,"menu.status")
        time=observed.addingTimeInterval(300)
        let stale=try await show("stale")
        guard !stale.localizedCaseInsensitiveContains(L("读数已过期","reading expired")),!stale.localizedCaseInsensitiveContains(L("已用完","Used up")),center.state(.codex).menuReadingExpired(at:time) else {throw Failure.missing("expiry")}
        try await press(panel,"menu.status")
        panel.setContentSize(host.fittingSize)
        try await pause()
        _=try visibleControl(panel,"menu.expiredQuota.codex")
        try capture(panel,"stale-reason")
        try await press(panel,"menu.status")
        center.refresh(.codex)
        time=Date()
        let fresh=try await show("refreshed")
        guard fresh.contains(menuPercent(0.46)),!fresh.localizedCaseInsensitiveContains(L("过期","expired")),opens==0 else {throw Failure.missing("refresh")}
        let original=model.snapshot
        var mixed=clients.map{Reading(tool:$0,files:0)}
        let decoder=JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let fields:[String:Any]=["id":"test","scope":"demo","session":"demo","model":"demo","project":"demo",
            "provider":clients[0],"date":time.timeIntervalSince1970,"total":5330000,"cached":0,"written":0,"output":0]
        mixed[0]=Reading(tool:clients[0],files:1)
        mixed[0].rows=[MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),DisplayNames())]
        mixed[0].total=5330000
        mixed[4]=Reading(tool:clients[4],files:1,skipped:1,issues:["invalid"])
        model.ui.barStyle=3
        menu.selection.tool=nil
        // Round-tripping Date through Unix seconds can shift it by one ULP.
        // Exercise equality at the cutoff using the decoded timestamp itself.
        model.snapshot=Snapshot(mixed,now:mixed[0].rows[0].date)
        let exact=try await show("available")
        guard menu.lastLabel?.lines==["5.33M · 46%"],!exact.localizedCaseInsensitiveContains(L("仅统计","Available records only")),
              (try? visibleControl(panel,"menu.partialUsage")) == nil else {throw Failure.missing("unrelated placeholder")}
        mixed[4].issues=["inaccessible"]
        model.snapshot=Snapshot(mixed,now:time.addingTimeInterval(0.01))
        let partial=try await show("partial")
        guard menu.lastLabel?.lines==["5.33M · 46%"],partial.localizedCaseInsensitiveContains(L("仅统计","Available records only")),
              (try? visibleControl(panel,"menu.partialUsage")) != nil else {throw Failure.missing("real read error")}
        model.snapshot=original
        model.ui.barStyle=4
        print("PASS status item 5.33M · 46%, verified total survives an independent read failure with one panel notice")
        model.ui.appearance=2
        center.refresh(.codex)
        let login=try await show("login")
        guard !login.localizedCaseInsensitiveContains(L("登录","sign in")),!login.contains(menuPercent(0.46)),center.state(.codex).needsLogin else {throw Failure.missing("login")}
        center.beginLogin(.codex)
        time=Date()
        let restored=try await show("restored")
        guard restored.contains(menuPercent(0.62)),!restored.localizedCaseInsensitiveContains(L("登录","sign in")) else {throw Failure.missing("login refresh")}
        center.refresh(.codex)
        let unknown=try await show("unknown")
        guard !unknown.localizedCaseInsensitiveContains(L("未返回额度","No quota reported")),!unknown.localizedCaseInsensitiveContains(L("登录","sign in")),!unknown.localizedCaseInsensitiveContains(L("已用完","Used up")),center.state(.codex).error == .noQuota else {
            throw Failure.missing("unknown")
        }
        menu.selection.tool=7
        let guide=try await show("cline")
        guard !guide.localizedCaseInsensitiveContains(L("服务商","provider")),opens==0 else {throw Failure.missing("provider")}
        menu.showSettings(.accounts,account:7)
        guard opens==1,model.settings,model.ui.settingsTab==PreferencePane.accounts.rawValue,
              model.ui.accountSelection==7 else {throw Failure.missing("Cline settings")}
        model.quota=false
        menu.refresh()
        precondition(menu.item.button?.toolTip?.localizedCaseInsensitiveContains(L("服务商","provider"))==false)
        precondition(model.allowances(at:time,client:nil).isEmpty)
        guard let hidden=model.menuHiddenChecks,menu.item.button?.toolTip?.contains(hidden)==true else {throw Failure.missing("hidden checks")}
        model.settings=false
        menu.selection.tool=0
        model.quota=true
        center.refresh(.codex)
        try await pause()
        time=Date()
        let retry=try await show("check-login")
        guard !retry.localizedCaseInsensitiveContains(L("登录","sign in")),center.state(.codex).needsLogin else {throw Failure.missing("check login action")}
        center.refresh(.codex,checkOriginal:true)
        try await pause()
        guard await meter.logins==1 else {throw Failure.missing("check must not launch a second login")}
        time=Date()
        model.snapshot=Snapshot(clients.map { name in
            var reading=Reading(tool:name,files:0)
            reading.issues=["paused"]
            return reading
        },now:time)
        menu.selection.tool=nil
        let only=try await show("quota-only")
        guard only.localizedCaseInsensitiveContains(L("已连接额度查询","Quota checks connected")),only.localizedCaseInsensitiveContains(L("本机统计未开启","Local tracking off")),only.contains(menuPercent(0.62)) else {throw Failure.missing("quota only")}
        guard menu.lastLabel?.lines==["62%"],opens==1,!model.settings,model.menuLocalOff else {throw Failure.missing("no implicit local tracking")}
        print("PASS genuine quota-only display and explicit Settings recovery without implicit login or tracking")
        print("PASS official zero, expiration, no menu login, refreshed, unknown and missing CLI hidden")
        // Dispatch an existing opaque cycle token, never an actual system notification.
        var ledger=MenuAlertLedger()
        let ids=ledger.candidates(model.verifiedAllowances(at:time),threshold:100,now:time).map(\.id)
        guard let cycle=ids.first else {throw Failure.missing("verified quota cycle")}
        let preferences=MacMenuPreferences.shared
        model.settings=true
        model.ui.settingsTab=PreferencePane.subscriptions.rawValue
        model.ui.editingSubscription=2
        preferences.openNotification("quota."+cycle)
        guard opens==2, model.ui.editingSubscription==2,model.ui.settingsTab==PreferencePane.subscriptions.rawValue,
              preferences.quotaNotice==nil else {throw Failure.missing("draft protection")}
        model.ui.editingSubscription=nil
        preferences.openNotification("quota.expired",cycles:["expired",cycle])
        guard opens==3, model.ui.settingsTab==PreferencePane.accounts.rawValue,model.ui.accountSelection==0,
              preferences.quotaNotice==cycle else {throw Failure.missing("matching cycle")}
        let settings=NSHostingView(rootView:PreferencesView(model:model).background(Color.previewPaper))
        panel.contentView=settings;panel.setContentSize(settings.fittingSize)
        try await pause()
        _=try visibleControl(panel,"accounts.quotaAlert")
        try capture(panel,"quota-alert")
        time=time.addingTimeInterval(300)
        menu.refresh()
        try await Task.sleep(for:.milliseconds(1200))
        _=try visibleControl(panel,"accounts.expiredQuotaAlert")
        try capture(panel,"quota-expired")
        preferences.openNotification("quota."+cycle)
        guard opens==4,model.ui.accountSelection==nil,model.settings else {throw Failure.missing("expired cycle")}
        print("PASS notification preserves a draft, selects a verified grouped cycle and stops identifying it at expiry")
        model.settings=false
        panel.contentView=host
        center.connect(.grok)
        try await pause()
        _=try await show("grok-unavailable")
        try await press(panel,"menu.status")
        panel.setContentSize(host.fittingSize)
        try await pause()
        guard center.state(.grok).grokQueryExpired,menu.lastLabel?.lines==["62%"] else {throw Failure.missing("Grok must not lower the quota")}
        try capture(panel,"grok-access")
        try await press(panel,"menu.expiredQuota.grok")
        guard opens==5,model.settings,model.ui.settingsTab==PreferencePane.accounts.rawValue,
              model.ui.accountSelection==SubscriptionTool.grok.id else {throw Failure.missing("Grok settings")}
        print("PASS Grok recovery opens the right account from menu status without showing a false balance")
    }
    static func templateScales() {
        for scale in [1,2] {
            let lines=MenuLabel.lines(style:4,usage:"12.8M",quota:"0%",showQuota:true,height:22)
            let template=MenuLabel(lines:lines,help:"",height:22).template()
            let w=Int(template.size.width)*scale,h=22*scale
            let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,
                hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            let context=NSGraphicsContext(bitmapImageRep:bitmap)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current=context
            context.cgContext.scaleBy(x:CGFloat(scale),y:CGFloat(scale))
            let frame=CGRect(origin:.zero,size:template.size)
            context.cgContext.clear(frame)
            template.draw(in:frame,from:.zero,operation:.sourceOver,fraction:1)
            NSGraphicsContext.restoreGraphicsState()
            // Ignore the bird. Both lines need substantial text at this scale.
            for row in 0..<2 {
                let start=row*h/2
                let pixels=(start..<(start+h/2)).reduce(0) { count,y in
                    count+(21*scale..<w).filter{(bitmap.colorAt(x:$0,y:y)?.alphaComponent ?? 0)>0.4}.count
                }
                precondition(pixels>20*scale*scale)
            }
        }
        for style in [3,4] {
            precondition(MenuLabel.lines(style:style,usage:"—",quota:"46%",showQuota:true,height:22)==["46%"])
            precondition(MenuLabel.lines(style:style,usage:"0",quota:nil,showQuota:true,height:22)==["0"])
        }
        precondition(MenuLabel.lines(style:3,usage:"5.33M",quota:"46%",showQuota:true,height:22)==["5.33M · 46%"])
        precondition(MenuLabel.lines(style:3,usage:"0",quota:"0%",showQuota:true,height:22)==["0 · 0%"])
        precondition(MenuLabel.lines(style:4,usage:"12.8M",quota:"8%",showQuota:true,height:20)==["12.8M · 8%"])
        print("PASS two-line menu glyphs at 1x and 2x, fallback on short menu bars")
    }
    static func run(_ interactive:Bool) async throws {
        templateScales()
        // Template tint must reach the cheek and leave the eye transparent.
        let bird=MenuLabel(lines:[],help:"",height:22).template()
        precondition(bird.isTemplate && bird.size == NSSize(width:16,height:22))
        let pixels=NSBitmapImageRep(data:bird.tiffRepresentation!)!
        func opacity(_ x:Int,_ y:Int)->CGFloat {
            pixels.colorAt(x:x*pixels.pixelsWide/16,y:y*pixels.pixelsHigh/22)!.alphaComponent
        }
        precondition(opacity(5,9)<0.2 && opacity(3,12)>0.8 && opacity(11,8)>0.8)
        let suite="MenuBar-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let now=calendar.date(from:DateComponents(year:2026,month:4,day:15,hour:16,minute:30))!
        let decoder=JSONDecoder(),names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var sources=clients.map{Reading(tool:$0,files:0)}
        var source=Reading(tool:clients[0],files:1)
        for (i,t) in [-86400,-86399,-12600,-10900,-6400,-3500,-300,-120,-50,0,1].enumerated() {
            let total=i==0 ? 1000000:150000
            let fields:[String:Any]=["id":"PRIVATE-\(i)","scope":"PRIVATE","session":"PRIVATE-\(i%3)",
                "provider":clients[0],"model":"demo","project":"Example","total":total,"output":0,"written":0,
                "cached":25000,"date":now.addingTimeInterval(Double(t)).timeIntervalSince1970]
            source.rows.append(MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),names))
            source.total+=total
        }
        sources[0]=source
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        // Reproduce three saved shortcuts when only one has usage today.
        var mixed=sources
        let yesterday=calendar.date(byAdding:.day,value:-1,to:now)!
        let older=try Sample.history(at:yesterday,count:4,tools:[1,2])
        mixed[1]=older.readings[1]
        mixed[2]=older.readings[2]
        model.snapshot=Snapshot(mixed,now:now)
        model.ui.slots=[0,2,1]
        let today=MenuQuery(capture:now,period:0,client:nil,net:false,privacyEpoch:0)
        precondition(MenuDataset(snapshot:model.snapshot,query:today)?.measurableTools==[0])
        precondition(menuSlots(model)==[0,2,1])
        for (tool,want) in [(1,[0,2]),(2,[0]),(0,[])] {
            model.setMenuFavorite(tool,pinned:false)
            precondition(menuSlots(model)==want && PreviewUI(prefs).savedMenuSlots==want)
        }
        model.ui.resetMenuDisplayAndFavorites()
        precondition(menuSlots(model)==[0,1,2] && PreviewUI(prefs).savedMenuSlots==nil)
        print("PASS yesterday-only favorites remain pinned, explicit empty preference survives reopening")
        var partialPause=sources
        partialPause[1]=Reading(tool:clients[1],files:0,issues:["paused"])
        model.snapshot=Snapshot(partialPause,now:now)
        precondition(!model.menuLocalOff && model.pausedMenuTool(1)==1)
        precondition(model.pausedMenuTool(nil)==nil && model.pausedMenuTool(0)==nil)
        let stopped=MenuReadStatus(model,client:1,now:now)
        precondition(stopped.needsAttention && stopped.empty==partialPause[1].stateLabel)
        let table=try LocalPricing.adding(to:nil,currency:"USD",model:"demo",since:"2020-01-01",
                                          input:5,cacheRead:1.2,cacheWrite:nil,output:nil)
        model.snapshot=Snapshot(sources,now:now)
        precondition(model.pausedMenuTool(1)==nil)
        model.ui.net=false;model.ui.barStyle=6;model.ui.appearance=1
        model.savePricing(table)
        let q=MenuQuery(capture:now,period:0,client:nil,net:false,privacyEpoch:0,pricingRevision:model.ui.pricingRevision)
        let d=MenuDataset(snapshot:model.snapshot,query:q,pricing:table)!
        precondition(d.insights.recentCount(at:now)==3 && d.insights.recent.count==4)
        precondition(d.overall.total==1200000 && d.insights.change=="较昨日全天 +"+menuPercent(0.043))
        precondition(d.insights.compactPrice=="≈USD "+5.24.formatted(.number))
        model.revealRecentUsage(d)
        let report=model.ui.report!
        precondition(report.rows.map(\.id)==d.insights.recent.map(\.id))
        precondition(!report.hasChanges(in:model.snapshot) && model.ui.page == .sessions)
        model.returnFromReport()
        model.ui.barStyle=7
        precondition(PreviewUI(prefs).barStyle==7)
        prefs.set(17,forKey:"barStyle")
        precondition(PreviewUI(prefs).barStyle==4)
        model.ui.barStyle=6
        print("PASS menu preference compatibility, three distinct sessions, exact calls and report return")
        guard interactive else {return}
        let menu=MenuController.shared
        var opens=0
        var time=now
        menu.clock={time}
        menu.install(model){opens+=1}
        let button=menu.item.button!
        try await pause()
        guard let tip=button.toolTip,tip.contains(d.insights.compactPrice!),!tip.contains("PRIVATE") else {
            throw CocoaError(.fileReadUnknown)
        }
        let panel=NSWindow(contentRect:CGRect(x:0,y:0,width:376,height:610),styleMask:.borderless,backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        defer {panel.orderOut(nil)}
        func present<V:View>(_ view:V) async throws {
            let host=NSHostingView(rootView:view.background(Color.previewPaper))
            panel.contentView=host;panel.orderBack(nil)
            try await pause()
            panel.setContentSize(host.fittingSize)
            try await pause()
        }
        try await present(MenuPanel(model:model,selection:menu.selection,maxHeight:728,firstOpen:false))
        try capture(panel,"summary")
        try await press(panel,"menu.cost")
        if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
        try await pause()
        try capture(panel,"cost-details")
        try await press(panel,"menu.cost")
        if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
        try await pause()
        guard abs((panel.contentView?.bounds.width ?? 0)-376)<1 else {throw Failure.missing("menu width")}
        let activity=try visibleControl(panel,"menu.activity")
        let activityRect=activity.convert(activity.bounds,to:nil)
        try await press(panel,"menu.parts")
        if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
        try await pause()
        let expanded=try visibleControl(panel,"menu.activity")
        let expandedRect=expanded.convert(expanded.bounds,to:nil)
        print("Activity link frames",NSStringFromRect(activityRect),NSStringFromRect(expandedRect))
        guard abs((panel.contentView?.bounds.width ?? 0)-376)<1,
              abs(expandedRect.midX-activityRect.midX)<1,
              abs(expandedRect.maxX-357)<1,abs(activityRect.maxX-357)<1 else {
            throw Failure.missing("activity link position")
        }
        try await press(panel,"menu.parts")
        time=now.addingTimeInterval(840)
        menu.refresh()
        try await Task.sleep(for:.milliseconds(1200))
        if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
        try await pause()
        try capture(panel,"stale-activity")
        try await press(panel,"menu.recentUsage")
        precondition(opens==1 && model.ui.page == .sessions && model.ui.report?.rows.map(\.id)==d.insights.recent.map(\.id))
        precondition(model.ui.report?.bounds==d.insights.recentBounds)
        time=now
        model.returnFromReport()
        try await press(panel,"menu.pricing")
        precondition(opens==2 && model.ui.showingSpending && model.settings)
        model.settings=false;model.ui.showingSpending=false
        print("PASS menu buttons open the four exact records in three sessions and the pricing editor entry")
        model.ui.net=true;model.ui.appearance=2
        try await pause()
        try capture(panel,"net")
        model.ui.barStyle=7
        try await pause()
        precondition(button.toolTip?.contains(d.insights.recentLabel)==true)
        time=now.addingTimeInterval(900)
        menu.refresh()
        precondition(button.toolTip?.contains(d.insights.recentLabel)==false)
        time=now
        model.ui.barStyle=6;model.ui.net=false
        try await pause()
        model.savePricing(nil)
        try await pause()
        precondition(button.toolTip?.contains("≈USD")==false)
        model.savePricing(table)
        try await pause()
        precondition(button.toolTip?.contains("≈USD")==true)
        model.privacy=true
        try await pause()
        precondition(button.toolTip?.contains("USD")==false)
        model.privacy=false
        try await pause()
        try await filterJourney(model,panel,now)
        model.ui.settingsTab=PreferencePane.menu.rawValue
        try await present(PreferencesView(model:model))
        try capture(panel,"options")
        try await press(panel,"menu.manageRates")
        precondition(model.ui.showingSpending && model.ui.settingsTab==PreferencePane.subscriptions.rawValue)
        try capture(panel,"prices")
        print("PASS live price change, removal and restore, 15-minute expiry, gross and net")
    }
    static func filterJourney(_ model:Model,_ panel:NSWindow,_ now:Date) async throws {
        let menu=MenuController.shared,decoder=JSONDecoder(),names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func source(_ tool:Int,day:Int=0,cache:Int?=0)throws ->Reading {
            let n=tool==0 ? 500:1_000_000
            let date=calendar.date(byAdding:.day,value:day,to:now)!
            var fields:[String:Any]=["id":"test\(tool)","scope":"test","session":"test","provider":clients[tool],
                "model":"demo","project":"sample-\(tool)","date":date.timeIntervalSince1970,"total":n,"output":0,"written":0]
            if let cache {fields["cached"]=cache}
            var result=Reading(tool:clients[tool],files:1)
            result.rows=[MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),names)]
            result.total=n
            return result
        }
        var sources=clients.map{Reading(tool:$0,files:0)}
        sources[0]=try source(0,day:-1)
        sources[1]=try source(1)
        func resize() async throws {
            if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
            try await pause()
        }
        func render(_ name:String,at stamp:Date?=nil) async throws {
            model.snapshot=Snapshot(sources,now:stamp ?? now)
            menu.refresh()
            try await pause()
            try await resize()
            try capture(panel,name)
        }
        menu.selection.period=1
        try await render("filter-week")
        try await press(panel,"menu.tool.0")
        menu.selection.period=0
        try await render("filter-empty")
        guard menu.selection.tool==0,(try? visibleControl(panel,"menu.total"))==nil else {throw Failure.missing("silent broadening")}
        try await press(panel,"menu.lastWeek")
        if let content=panel.contentView {panel.setContentSize(content.fittingSize)}
        try await pause()
        try await press(panel,"menu.activity")
        precondition(menu.selection.tool==0 && model.ui.report?.client==0 && model.ui.report?.rows.map(\.total)==[500])
        model.returnFromReport()
        menu.selection.period=0
        model.ui.net=true
        sources[0]=try source(0,cache:nil)
        try await render("filter-missing-cache")
        precondition(menu.selection.tool==0)
        try await press(panel,"menu.includeCache")
        precondition(!model.ui.net && menu.selection.tool==0)
        sources[0]=try source(0,cache:500)
        model.ui.net=true
        try await render("filter-zero")
        try await press(panel,"menu.total")
        precondition(model.ui.report?.client==0 && model.ui.report?.rows.compactMap{$0.amount(net:true)}==[0])
        model.returnFromReport()
        sources[0]=Reading(tool:clients[0],files:0,issues:["paused"])
        model.ui.privacyEpoch+=1
        let originalClock=menu.clock
        defer {menu.clock=originalClock}
        menu.clock={now.addingTimeInterval(86400)}
        try await render("filter-paused")
        precondition(menu.selection.tool==0)
        _=try visibleControl(panel,"menu.pausedAccount")
        try await press(panel,"menu.status")
        try await resize()
        precondition((try? visibleControl(panel,"menu.refreshUsage"))==nil)
        precondition((try? visibleControl(panel,"menu.rescanUsage"))==nil)
        try await press(panel,"menu.pausedAccount")
        precondition(model.settings && model.ui.settingsTab==PreferencePane.accounts.rawValue && model.ui.accountSelection==0)
        model.settings=false
        model.ui.accountSelection=nil
        try await press(panel,"menu.showAll")
        precondition(menu.selection.tool==nil)
        try await resize()
        _=try visibleControl(panel,"menu.refreshUsage")
        _=try visibleControl(panel,"menu.rescanUsage")
        try await press(panel,"menu.status")
        print("PASS 7-day to empty today, return to a single tool, missing cache, real zero and explicit Show All")

        // A favorite without usage today remains selectable alongside active tools.
        menu.clock={now.addingTimeInterval(1)}
        model.ui.slots=[0,1,2]
        sources[0]=try source(0,day:-1)
        for i in 2...4 {sources[i]=try source(i)}
        try await render("filter-favorites",at:now.addingTimeInterval(1))
        for tool in [0,1,2] {_=try visibleControl(panel,"menu.tool.\(tool)")}
        try await press(panel,"menu.moreTools")
        try await resize()
        try await press(panel,"menu.favorite.1")
        try await resize()
        try await press(panel,"menu.chooseFavorite.4")
        precondition(model.ui.slots==[0,4,2] && !menu.selection.choosing)
        try await press(panel,"menu.moreTools")
        try await resize()
        try await press(panel,"menu.favorite.3")
        try await resize()
        try await press(panel,"menu.chooseFavorite.2")
        precondition(model.ui.slots==[0,4,3] && !menu.selection.choosing)
        model.ui.slots=[]
        try await render("filter-none",at:now.addingTimeInterval(1))
        precondition(menuSlots(model).isEmpty)
        try await press(panel,"menu.moreTools")
        try await resize()
        try await press(panel,"menu.toggleFavorite.1")
        precondition(menuSlots(model)==[1])
        menu.selection.doneChoosing()
        for i in 5..<clients.count {sources[i]=try source(i)}
        model.ui.followConnectedMenuTools()
        try await render("filter-all",at:now.addingTimeInterval(1))
        for tool in clients.indices {_=try visibleControl(panel,"menu.tool.\(tool)")}
        print("PASS paused tool opens its account, inactive favorites, no selection and nine tools")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
    static func visibleControl(_ window:NSWindow,_ identifier:String) throws -> MenuActionProbe.Anchor {
        func locate(_ view:NSView)->[MenuActionProbe.Anchor] {
            if let anchor=view as? MenuActionProbe.Anchor,anchor.id==identifier {return [anchor]}
            return view.subviews.flatMap(locate)
        }
        let hits=locate(window.contentView!)
        guard hits.count==1,let hit=hits.first,!hit.isHiddenOrHasHiddenAncestor,
              hit.visibleRect.contains(NSPoint(x:hit.bounds.midX,y:hit.bounds.midY)) else {
            throw Failure.missing(identifier)
        }
        return hit
    }
    static func press(_ window:NSWindow,_ identifier:String) async throws {
        let hit=try visibleControl(window,identifier)
        let point=hit.convert(NSPoint(x:hit.bounds.midX,y:hit.bounds.midY),to:nil)
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
            let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(e)
        }
        try await pause()
    }
    static func capture(_ window:NSWindow,_ name:String) throws {
        if ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1",CGPreflightScreenCaptureAccess(),window.windowNumber>0 {
            let shot=Process()
            shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments=["-x","-o","-l",String(window.windowNumber),Sample.out.appendingPathComponent(name+".png").path]
            try shot.run();shot.waitUntilExit()
            guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
            return
        }
        let view=window.contentView!
        let image=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name+".png"))
    }
}
