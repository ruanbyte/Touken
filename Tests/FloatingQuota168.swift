import SwiftUI
import AppKit

@main @MainActor enum FloatingQuota168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_RAIL_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {try layout();if interactive {try await run()};exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func layout() throws {
        let suite="StripLayout-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let ui=PreviewUI(prefs)
        precondition(!ui.floatingQuota && QuotaPlacement.load(prefs).edge == .right)
        let account=AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()})
        defer {account.stop()}
        let m=Model(preferences:prefs,accounts:account)
        m.snapshot=try Sample.history(at:Sample.clock,count:5,tools:[0])
        m.quota=false
        m.toggleFloatingQuota()
        precondition(!m.ui.floatingQuota && !m.canToggleFloatingQuota)
        m.quota=true
        m.toggleFloatingQuota()
        precondition(m.ui.floatingQuota && PreviewUI(prefs).floatingQuota)
        m.quota=false
        precondition(m.canToggleFloatingQuota)
        m.toggleFloatingQuota()
        precondition(!m.ui.floatingQuota && !PreviewUI(prefs).floatingQuota)
        let sample=Data(#"{"status":"ok","period":"weekly","usedPercent":2.25352112676}"#.utf8)
        let parsed=try GrokOnline.plan(sample,identity:nil,now:Sample.clock)
        guard let value=parsed.windows.first?.remaining else {preconditionFailure("Missing Grok quota")}
        precondition(abs(value-0.9774647887324)<1e-12 && menuPercent(value)==menuPercent(0.9775))
        precondition(menuPercent(value) != menuPercent(0.98))
        print("PASS toggle, disabled and paused state, persisted choice, fractional Grok quota")
        ui.floatingQuota=true
        precondition(PreviewUI(prefs).floatingQuota)
        prefs.set(Data("broken".utf8),forKey:QuotaPlacement.key)
        precondition(QuotaPlacement.load(prefs)==QuotaPlacement())
        let main=CGRect(x:0,y:20,width:1440,height:820),other=CGRect(x:-1000,y:-300,width:1000,height:700)
        for display in [main,other,CGRect(x:-600,y:20,width:540,height:405)] {
            for point in [CGPoint(x:display.minX,y:display.midY),CGPoint(x:display.maxX,y:display.midY),
                          CGPoint(x:display.midX,y:display.minY),CGPoint(x:display.midX,y:display.maxY)] {
                let position=QuotaPlacement.snap(point,in:display)
                for count in 0...6 {
                    let rail=position.frame(in:display,count:count)
                    precondition(display.contains(rail))
                    for index in 0..<count {
                        let detail=position.detail(size:CGSize(width:308,height:160),index:index,rail:rail,in:display)
                        precondition(display.contains(detail) && !detail.intersects(rail))
                    }
                }
                precondition(position.frame(in:main,count:6).intersection(main).height>0)
            }
        }
        precondition(QuotaPlacement.screen(CGPoint(x:-200,y:-20),in:[main,other])==other)
        print("PASS all edges, six tools, negative screens, small display, disconnected monitor and opt-in restoration")
    }
    static func run() async throws {
        let suite="FloatingWindow-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let installation=try TestInstallation([.codex,.grok,.copilot])
        defer {installation.remove()}
        ToolDiscovery.shared=ToolDiscovery(home:installation.home,system:false)
        let now=Date()
        let center=AccountCenter(nil,detect:installation.detect,login:{_,_,_ in fatalError()},fetch:{tool,_ in
            let fraction=tool == .codex ? 0.045:0.79
            let short=OnlineWindow(label:"5 小时额度",remaining:fraction,reset:now.addingTimeInterval(7500),minutes:300)
            let week=OnlineWindow(label:"周额度",remaining:0.85,reset:now.addingTimeInterval(300000),minutes:10080)
            return OnlineReport(plan:nil,identity:tool == .copilot ? nil:"PRIVATE",windows:[week,short],observed:now)
        })
        defer {center.stop()}
        let model=Model(preferences:prefs,accounts:center)
        model.quota=true
        model.ui.appearance=1
        model.snapshot=try Sample.history(at:now,count:100,tools:[0,2,6])
        for t in [SubscriptionTool.codex,.grok,.copilot] {center.connect(t)}
        for _ in 0..<90 where center.states.values.contains(where:{$0.busy}) {try await Task.sleep(for:.milliseconds(20))}
        let menu=MenuController.shared
        var opens=0
        var time=now
        menu.clock={time}
        menu.install(model){opens+=1}
        func visible(_ name:String)->NSWindow? {
            NSApp.windows.first{$0.isVisible && $0.identifier?.rawValue=="preview.quota."+name}
        }
        precondition(visible("strip")==nil)
        let header=NSHostingView(rootView:MenuPanel(model:model,selection:menu.selection,maxHeight:692,firstOpen:false)
            .background(Color.previewPaper))
        let panel=NSWindow(contentRect:NSRect(x:0,y:0,width:376,height:560),styleMask:.borderless,backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.contentView=header;panel.orderBack(nil)
        defer {panel.orderOut(nil)}
        try await pause()
        panel.setContentSize(header.fittingSize)
        try await pause()
        try capture(panel,"rail-menu-off")
        try await Sample.clickAction(panel,"menu.floatingQuota")
        try await pause()
        try capture(panel,"rail-menu")
        precondition(visible("strip") != nil && PreviewUI(prefs).floatingQuota)
        let sidebar=NSPanel(contentRect:NSRect(x:420,y:170,width:228,height:460),
                            styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        sidebar.isReleasedWhenClosed=false
        sidebar.contentView=NSHostingView(rootView:SidebarQuota(model:model).background(Color.previewPaper))
        sidebar.orderBack(nil)
        defer {sidebar.orderOut(nil)}
        try await pause()
        try await Sample.clickAction(sidebar,"sidebar.quota")
        try await pause()
        guard let detail=NSApp.windows.first(where:{$0.isVisible && !Sample.anchors($0,"sidebar.floatingQuota").isEmpty})
        else {throw Sample.ProbeFailure.missingOrClipped("sidebar.floatingQuota")}
        try capture(detail,"rail-quota-on")
        try await Sample.clickAction(detail,"sidebar.floatingQuota")
        precondition(!model.ui.floatingQuota && visible("strip")==nil && !PreviewUI(prefs).floatingQuota)
        try capture(detail,"rail-quota-off")
        try await Sample.clickAction(detail,"sidebar.floatingQuota")
        precondition(model.ui.floatingQuota && visible("strip") != nil && PreviewUI(prefs).floatingQuota)
        sidebar.orderOut(nil)
        try await Sample.clickAction(panel,"menu.floatingQuota")
        precondition(!model.ui.floatingQuota && visible("strip")==nil && opens==0,
                     "The menu shortcut must close the strip without navigating")
        print("PASS menu and sidebar popover both open and close the same floating bar")
        model.toggleFloatingQuota()
        try await pause()
        precondition(model.ui.floatingQuota)
        panel.orderOut(nil)
        guard let rail=visible("strip") else {throw CocoaError(.fileReadUnknown)}
        precondition(rail.level == .floating && !rail.canBecomeKey && !rail.canBecomeMain && !rail.isKeyWindow)
        let initial=rail.frame
        try capture(rail,"rail-light")
        try await press(rail,x:37,y:17)
        precondition(rail.frame==initial && prefs.data(forKey:QuotaPlacement.key)==nil)
        try await press(rail,x:37,y:60)
        precondition(opens==1 && model.ui.accountSelection==0 && model.settings)
        model.ui.editingSpending=true
        try await press(rail,x:37,y:126)
        precondition(opens==2 && model.ui.accountSelection==0)
        model.ui.editingSpending=false;model.settings=false
        model.ui.appearance=2;model.ui.reduce=true;model.ui.quotaRings=false
        try await pause()
        try capture(rail,"rail-dark")
        if let display=rail.screen?.visibleFrame {
            try await drag(rail,to:CGPoint(x:display.midX,y:display.maxY-10))
            guard rail.frame.width>rail.frame.height,QuotaPlacement.load(prefs).edge == .top else {
                print("drag failed",rail.frame)
                throw CocoaError(.fileWriteUnknown)
            }
            try capture(rail,"rail-top")
        }
        try await press(rail,x:rail.frame.width-20,y:37)
        precondition(!model.ui.floatingQuota && visible("strip")==nil && !PreviewUI(prefs).floatingQuota)
        print("PASS non-activation, no movement on click, account navigation, edit lock, drag to top, close and persist")
        let isolated=FloatingQuotaController{_ in}
        defer {isolated.hide()}
        model.ui.appearance=1
        isolated.present(FloatingReadings(model:model,now:now),model:model)
        isolated.inspect(0)
        try await pause()
        guard let info=isolated.detail,!info.canBecomeKey else {throw CocoaError(.fileReadUnknown)}
        try capture(info,"rail-detail")
        isolated.present(FloatingReadings(model:model,now:now.addingTimeInterval(300)),model:model)
        precondition(isolated.detail==nil)
        try await pause()
        precondition(isolated.window==nil)
        isolated.hide()
        model.ui.floatingQuota=true
        try await pause()
        precondition(visible("strip")?.frame.width==initial.height)
        model.ui.settingsTab=PreferencePane.menu.rawValue
        let project=URL(string:"https://github.com/Example/Touken")!
        var opened=[URL]()
        let settings=NSHostingView(rootView:PreferencesView(model:model,repositoryURL:project)
            .environment(\.openURL,OpenURLAction {url in opened.append(url);return .handled})
            .background(Color.previewPaper))
        panel.contentView=settings;panel.setContentSize(settings.fittingSize);panel.orderBack(nil)
        try await pause()
        try capture(panel,"rail-settings")
        precondition(opened.isEmpty)
        try await Sample.clickAction(panel,"settings.github")
        precondition(opened==[project] && model.ui.floatingQuota && opens==2)
        print("PASS GitHub settings link opens only the intended repository on click")
        precondition(MacMenuPreferences.shared.floatingStatus == .showing)
        time=now.addingTimeInterval(300)
        menu.refresh()
        try await pause()
        precondition(visible("strip")==nil && MacMenuPreferences.shared.floatingStatus == .waiting)
        try capture(panel,"rail-waiting")
        time=now
        menu.refresh()
        panel.orderOut(nil)
        model.quota=false
        try await pause()
        precondition(visible("strip")==nil && MacMenuPreferences.shared.floatingStatus == .paused)
        model.quota=true
        try await pause()
        precondition(visible("strip") != nil)
        center.suspendRequests()
        try await pause()
        precondition(visible("strip")==nil && MacMenuPreferences.shared.floatingStatus == .paused)
        model.ui.floatingQuota=false
        print("PASS hover details, expiration, restored position, master switch and revoked visibility")
    }
    static func drag(_ window:NSWindow,to end:CGPoint) async throws {
        let start=NSPoint(x:37,y:window.frame.height-17)
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseDragged,.leftMouseUp] {
            let loc=type == .leftMouseDown ? start:window.convertPoint(fromScreen:end)
            window.sendEvent(NSEvent.mouseEvent(with:type,location:loc,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                     windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        }
        try await pause()
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
    static func press(_ window:NSWindow,x:CGFloat,y:CGFloat) async throws {
        let point=NSPoint(x:x,y:window.contentView!.bounds.height-y)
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
