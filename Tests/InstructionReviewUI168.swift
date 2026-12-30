import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum InstructionReviewUI168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_GUIDE_UI"]=="1"
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        if interactive {NSApp.run()} else {dispatchMain()}
    }
    static func run(_ interactive:Bool) async throws {
        let root=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString)
        let folder=root.appendingPathComponent("Example")
        let other=root.appendingPathComponent("other/Example")
        let manager=FileManager.default
        defer {try? manager.removeItem(at:root)}
        for url in [folder,other,folder.appendingPathComponent(".claude")] {
            try manager.createDirectory(at:url,withIntermediateDirectories:true)
        }
        func write(_ path:String,_ value:String) throws {
            try Data(value.utf8).write(to:folder.appendingPathComponent(path),options:.atomic)
        }
        try write("CLAUDE.md","@review.md\n@./missing.md\n")
        try write("review.md",String(repeating:"PRIVATE-DO-NOT-EXPORT\n",count:240))
        try write(".claude/CLAUDE.md","@../review.md\n")
        try write("CLAUDE.local.md","")
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=try Sample.contextSnapshot()
        model.ui.page = .project
        let inspection=model.ui.instructionInspection
        precondition(inspection.request==nil && inspection.review==nil)
        model.ui.checkingInstructions=true
        inspection.select(folder,model:model)
        let stale=inspection.request!
        inspection.select(other,model:model)
        await inspection.read(stale)
        precondition(inspection.review==nil)
        await inspection.read(inspection.request!)
        precondition(inspection.review?.entries.isEmpty==true && !inspection.failed)
        inspection.select(folder,model:model)
        let request=inspection.request!
        await inspection.read(request)
        let result=inspection.review!
        precondition(result.entries.map(\.expandedLines)==[242,241,0] && result.partial)
        precondition(result.uniqueLines==243 && result.uniqueFiles==4)
        precondition(result.entries.first?.estimate==546)
        inspection.select(root.appendingPathComponent("missing"),model:model)
        precondition(inspection.review==nil)
        await inspection.read(inspection.request!)
        precondition(inspection.failed && inspection.review==nil)
        model.privacy=true
        precondition(inspection.request==nil && !inspection.failed && !model.ui.checkingInstructions)
        model.ui.checkingInstructions=true
        inspection.select(folder,model:model)
        await inspection.read(stale)
        precondition(inspection.request==nil && inspection.review==nil)
        model.privacy=false
        inspection.select(folder,model:model)
        precondition(!model.ui.checkingInstructions && inspection.request==nil)
        model.ui.checkingInstructions=true
        inspection.select(folder,model:model)
        precondition(inspection.request?.directory==folder)
        model.ui.discardSensitive()
        print("PASS hidden names block instruction review on re-entry and discard late folder selections")
        print("PASS project selection, stale scan, duplicate names, unknown and partial reads, scope revocation")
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
        try capture(window,"guide-project")
        try await press(window,x:740,y:242)
        guard let sheet=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(sheet,"guide-first")
        inspection.select(folder,model:model)
        for dark in [false,true] {
            sheet.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            try await pause()
            precondition(inspection.review?.uniqueLines==243)
            try capture(sheet,dark ? "guide-dark":"guide-light")
        }
        try write("review.md","one line\n")
        try await press(sheet,x:63,y:sheet.contentView!.bounds.height-35)
        precondition(inspection.review?.uniqueLines==4)
        inspection.select(other,model:model)
        try await pause()
        precondition(inspection.review?.entries.isEmpty==true)
        try capture(sheet,"guide-empty")
        model.ui.discardSensitive()
        try await pause()
        precondition(window.attachedSheet==nil && inspection.request==nil && inspection.review==nil)
        print("PASS project panel, light and dark, replacement, empty directory and privacy dismissal")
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
