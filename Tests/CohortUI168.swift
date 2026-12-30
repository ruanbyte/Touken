import AppKit
import SwiftUI
import UsageCore

// Re-read a synthetic, consented source. The opt-in AppKit probe sends
// events only to its own windows; it never moves the system pointer.
@main @MainActor enum CohortUI168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_COHORT_UI"]=="1"
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        if interactive {NSApp.run()} else {dispatchMain()}
    }
    static func run(_ interactive:Bool) async throws {
        let home=Sample.fixtureRoot.appendingPathComponent("study-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        let pricing=try Sample.cohortLog(at:home)
        let rows=try Reader(.codex,home:home).read(analyzeTurns:true).reading
        var readings=clients.map{Reading(tool:$0)}
        readings[0]=rows
        let snapshot=Snapshot(readings,now:calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:17))!)
        let data=CohortAnalysis(rows:snapshot.events,net:false,pricing:pricing)
        var f=CohortFilter(models:data.models,preferred:"gpt-5-mini")
        precondition(f.a=="gpt-5-mini" && f.b=="gpt-5")
        let all=f.result(data)!
        precondition(all.left.turns==4 && all.right.turns==5 && all.excluded["mixed"]==1)
        f.edits=true
        let pair=f.result(data)!
        precondition(pair.left.turns==3 && pair.right.turns==4 && pair.excluded["noEdit"]==2)
        precondition(pair.right.retriedTurns==1 && pair.right.noRetryRate==0.75)
        precondition(pair.right.cost?.median==0.003 && abs(pair.right.cost!.p90-0.0068)<1e-10)
        precondition(pair.right.tokens?.median==330 && abs(pair.right.tokens!.p90-748)<1e-8)
        precondition(pair.right.input?.median==240 && pair.right.output?.median==30 && pair.right.context?.median==300)
        precondition(pair.right.samples[3].ordinal==4)
        f.metric = .context
        f.from="200";f.through="400"
        let band=f.result(data)!
        precondition(band.left.turns==2 && band.right.turns==2 && band.excluded["outside"]==3)
        for invalid in ["401","-1","1.5","NaN","9007199254740992"," 8","3e2"] {
            f.from=invalid
            precondition(f.error != nil && f.result(data)==nil)
        }
        print("PASS native cohort controls, actual scanner, two model samples, write evidence, price interpolation, bands")
        guard interactive else {return}
        let domain="cohort-ui-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer {prefs.removePersistentDomain(forName:domain)}
        prefs.set(pricing.data,forKey:LocalPricing.preferenceKey)
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        model.chooseRefresh(.manual)
        let sources=LiveSources(home:home,storage:home.appendingPathComponent("history"),paused:[],interval:60)
        model.startSetup(.local,sources:sources,excludingLocal:Set(clients.dropFirst()))
        defer {model.disconnect()}
        for _ in 0..<400 {
            if model.connected && !model.loading {break}
            try await Task.sleep(for:.milliseconds(20))
        }
        precondition(!model.analyzesTurns && model.snapshot.events.count==11)
        let off=calendar.dateComponents([.day],from:calendar.startOfDay(for:snapshot.captured),
            to:calendar.startOfDay(for:model.snapshot.captured)).day!
        model.range(0,off)
        model.ui.page = .model
        let view=Overview(model:model).frame(width:1080,height:740)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1080,height:740),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        window.contentView=host
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        try capture(window,"cohort-overview")
        try await press(window,x:826,y:320)
        guard let panel=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(panel,"cohort-first")
        let prompt=panel.contentView!.bounds
        try await press(panel,x:prompt.width-80,y:prompt.height-34)
        for _ in 0..<50 {
            if model.analyzesTurns && panel.contentView!.bounds.width>700 {break}
            try await Task.sleep(for:.milliseconds(80))
        }
        guard model.analyzesTurns,window.attachedSheet===panel,panel.contentView!.bounds.width>700 else {
            if let visible=window.attachedSheet {try capture(visible,"cohort-unexpected")}
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        print("PASS first enable retained the original sheet and opened the newly authorized sample")
        for dark in [false,true] {
            panel.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            try await pause()
            try capture(panel,dark ? "cohort-dark":"cohort")
        }
        try await press(panel,x:30,y:100)
        try await press(panel,x:640,y:100)
        try capture(panel,"cohort-band")
        try await press(panel,x:282,y:163)
        try capture(panel,"cohort-samples")
        try await press(panel,x:257,y:293)
        guard let detail=panel.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(detail,"cohort-turn")
        model.setTurnAnalysis(false)
        try await pause()
        precondition(window.attachedSheet==nil)
        print("PASS same-sheet enrollment, light/dark comparison, only edits, band, sample to turn and revoke")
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
