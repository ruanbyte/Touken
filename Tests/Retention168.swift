import SwiftUI
import AppKit

@main @MainActor enum Retention168 {
    static func main() {
        setbuf(stdout,nil)
        let interactive=ProcessInfo.processInfo.environment["TP_RETENTION_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await exercise(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func exercise(_ interactive:Bool) async throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("retention-"+UUID().uuidString)
        let directory=home.appendingPathComponent(".claude")
        let target=directory.appendingPathComponent("settings.json")
        let unrelated=directory.appendingPathComponent("projects/example.jsonl")
        try fm.createDirectory(at:unrelated.deletingLastPathComponent(),withIntermediateDirectories:true,
                               attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let original=Data("{\"cleanupPeriodDays\":90,\"other\":9007199254740993}\r\n".utf8)
        try original.write(to:target)
        let old=Data("PRIVATE_FIXTURE".utf8)
        try old.write(to:unrelated)
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1)],ofItemAtPath:unrelated.path)
        let resources=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("Helpers/claude")
        let setup=ClaudeSetup(home:home,resources:resources)
        let reset=RetentionRequest(action:.preview,days:nil)
        func check(_ request:RetentionRequest,_ state:RetentionResult.State,_ enabled:Bool=true) async -> RetentionResult {
            let result=await setup.retention(request,enabled:enabled)
            precondition(result.state==state,"Expected \(state), got \(result.state)")
            return result
        }
        for text in ["0","-1","03","30.5","９","3e1","36501"," 30",""] {precondition(RetentionRequest.parse(text)==nil)}
        precondition(RetentionRequest.parse("1")==1 && RetentionRequest.parse("36500")==36500)
        _=await check(reset,.paused,false)
        let preview=await check(reset,.preview)
        precondition(preview.before==90 && preview.after==nil && preview.shortens==true)
        precondition(preview.commitment(accepted:false)==nil && !setup.recorded(.retention))
        let approved=preview.commitment(accepted:true)!
        _=await check(approved,.paused,false)
        _=await check(.init(action:.apply,days:nil,confirm:preview.confirm),.shorter)
        try (original+Data(" ".utf8)).write(to:target,options:.atomic)
        _=await check(approved,.changed)
        try original.write(to:target,options:.atomic)
        let fresh=await check(reset,.preview)
        _=await check(fresh.commitment(accepted:true)!, .applied)
        let installed=await check(.init(action:.status),.applied)
        precondition(installed.before==nil && installed.after==90)
        let undo=await check(.init(action:.previewUndo),.undoPreview,false)
        _=await check(undo.commitment(accepted:false)!, .undone,false)
        let restored=try Data(contentsOf:target)
        precondition(restored==original)
        print("PASS retention reset, dangerous shortening needs new confirmation, unchanged file restored exactly")
        let custom=home.appendingPathComponent("other")
        try fm.createDirectory(at:custom,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let alt=ClaudeSetup(home:home,resources:resources,customDirectory:custom.path)
        let plan=await alt.retention(.init(action:.preview,days:60),enabled:true)
        precondition(plan.state == .preview && plan.missing==true)
        let saved=await alt.retention(plan.commitment(accepted:false)!,enabled:true)
        precondition(saved.state == .applied)
        let clear=await alt.retention(.init(action:.previewUndo),enabled:false)
        precondition(clear.state == .undoPreview && clear.shortens==true && clear.commitment(accepted:false)==nil)
        let removed=await alt.retention(clear.commitment(accepted:true)!,enabled:false)
        precondition(removed.state == .undone && !fm.fileExists(atPath:custom.appendingPathComponent("settings.json").path))
        print("PASS isolated custom directory, shortening on undo separately confirmed while paused")
        if interactive {try await interact(setup,target,original)}
        let untouched=try Data(contentsOf:unrelated),settings=try Data(contentsOf:target)
        precondition(untouched==old && settings==original)
        print("PASS old transcript unchanged, no client launched")
    }
    private struct Host:View {
        let setup:ClaudeSetup
        @State private var show=false
        var body:some View {
            Color.clear.onAppear{show=true}.sheet(isPresented:$show){RetentionSheet(setup:setup,enabled:true)}
        }
    }
    static func interact(_ setup:ClaudeSetup,_ file:URL,_ original:Data) async throws {
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:710,height:560),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:Host(setup:setup))
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        guard let panel=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        func show(_ name:String) async throws {
            try await pause()
            print(name,panel.contentView!.bounds)
            try capture(panel,"retention-"+name)
        }
        func click() async throws {
            let size=panel.contentView!.bounds.size
            try await press(panel,x:size.width-64,y:size.height-38)
        }
        panel.appearance=NSAppearance(named:.aqua)
        try await show("light")
        try await press(panel,x:225,y:168)
        try await click()
        try await show("preview")
        try await click()
        let unchanged=try Data(contentsOf:file)
        precondition(unchanged==original)
        panel.appearance=NSAppearance(named:.darkAqua)
        try await press(panel,x:32,y:229)
        try await show("dark")
        try await click()
        try await show("applied")
        let current=try String(contentsOf:file,encoding:.utf8)
        precondition(!current.contains("cleanupPeriodDays"))
        try await click()
        try await show("undo")
        try await click()
        try await pause()
        let after=try Data(contentsOf:file)
        precondition(after==original)
        print("PASS retention sheet, light and dark, unchecked confirmation cannot write, explicit reset, undo")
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
