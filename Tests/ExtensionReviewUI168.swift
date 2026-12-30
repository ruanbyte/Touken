import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum ExtensionReviewUI168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_EXTENSION_UI"]=="1"
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        if interactive {NSApp.run()} else {dispatchMain()}
    }
    static func run(_ interactive:Bool) async throws {
        let root=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString)
        let now=Date()
        try Sample.extensionLog(at:root,now:now)
        defer {try? FileManager.default.removeItem(at:root)}
        let folder=root.appendingPathComponent("Example")
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=try Sample.contextSnapshot()
        model.ui.page = .project
        let tool=Provider.claude.rawValue
        model.paused=[]
        let inspection=model.ui.extensionInspection
        inspection.home=root
        func user() {inspection.begin(model,directory:nil,days:7,now:now)}
        user()
        precondition(inspection.request==nil)
        model.setTurnAnalysis(true)
        model.paused=[tool]
        user()
        precondition(inspection.request==nil)
        model.paused=[]
        user()
        let old=inspection.request!
        inspection.begin(model,directory:folder,days:30)
        await inspection.read(old,model:model)
        precondition(inspection.review==nil)
        await inspection.read(inspection.request!,model:model)
        precondition(inspection.review?.entries.map(\.name)==["build"])
        user()
        await inspection.read(inspection.request!,model:model)
        precondition(inspection.review?.entries.map(\.status)==["unseen","used","used","used"])
        let rule=LocalRules.Exclusion(tool:tool,start:now.addingTimeInterval(-4000),end:now.addingTimeInterval(-3000))
        model.rules.exclusions=[rule]
        user()
        await inspection.read(inspection.request!,model:model)
        precondition(inspection.review?.sessions==0 && inspection.review?.partial==true && inspection.review?.skipped==0)
        precondition(inspection.review?.entries.allSatisfy{$0.status=="unknown"}==true)
        model.rules.exclusions=[LocalRules.Exclusion(tool:tool,start:now.addingTimeInterval(-9000),end:now.addingTimeInterval(-6000))]
        user()
        await inspection.read(inspection.request!,model:model)
        precondition(inspection.review?.sessions==3 && inspection.review?.entries.first?.status=="unknown")
        model.rules=LocalRules()
        user()
        let selected=inspection.request!
        model.setTurnAnalysis(false)
        await inspection.read(selected,model:model)
        precondition(inspection.review==nil && inspection.request==nil)
        model.ui.checkingExtensions=true
        model.ui.discardSensitive()
        precondition(!model.ui.checkingExtensions)
        print("PASS extension permission, pause, project scope, stale request, revocation and excluded ranges")
        guard interactive else {return}
        let view=Overview(model:model).frame(width:1000,height:710)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:710),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        window.contentView=host
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        try capture(window,"extensions-project")
        try await press(window,x:635,y:242)
        guard let sheet=window.attachedSheet, model.ui.checkingExtensions else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(sheet,"extensions-consent")
        precondition(inspection.request==nil)
        try await press(sheet,x:80,y:180)
        precondition(model.analyzesTurns)
        guard let active=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(active,"extensions-first")
        precondition(inspection.request==nil)
        try await press(active,x:80,y:179)
        for dark in [false,true] {
            active.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            try await pause()
            precondition(inspection.review?.entries.count==4)
            try capture(active,dark ? "extensions-dark":"extensions-light")
        }
        try await press(active,x:459,y:106)
        try capture(active,"extensions-filter")
        let empty=root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:false)
        inspection.begin(model,directory:empty,days:30)
        try await pause()
        precondition(inspection.review?.entries.isEmpty==true)
        try capture(active,"extensions-empty")
        model.setTurnAnalysis(false)
        try await pause()
        precondition(window.attachedSheet==nil && inspection.request==nil && inspection.review==nil)
        print("PASS extension panel, consent, light and dark, empty project and privacy dismissal")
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
