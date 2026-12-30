import AppKit
import SwiftUI

@main @MainActor enum ModelDefault168 {
    typealias Request=ModelDefaultRequest
    static func main() {
        setbuf(stdout,nil)
        let interactive=ProcessInfo.processInfo.environment["TP_DEFAULT_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await exercise(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func exercise(_ interactive:Bool) async throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("fixture-"+UUID().uuidString)
        let project=home.appendingPathComponent("项目 Alpha")
        let folder=project.appendingPathComponent(".claude")
        let file=folder.appendingPathComponent("settings.local.json")
        let shared=folder.appendingPathComponent("settings.json")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let workspace=URL(fileURLWithPath:fm.currentDirectoryPath)
        let setup=ClaudeSetup(home:home,resources:workspace.appendingPathComponent("Helpers/claude"))
        let original=Data("{\r\n  \"model\":\"opus\", \"env\":{\"tag\":\"PRIVATE_FIXTURE\"},\"other\":90071992547409991\r\n}\r\n".utf8)
        try original.write(to:file)
        func check(_ request:Request,_ state:ModelDefaultResult.State,_ enabled:Bool=true) async -> ModelDefaultResult {
            let reply=await setup.projectDefault(request,enabled:enabled)
            precondition(reply.state==state,"Expected \(state), got \(reply.state)")
            return reply
        }
        let preview=Request(action:.preview,directory:project.path,scope:.local,model:"sonnet")
        let undo=Request(action:.previewUndo,directory:project.path,scope:.local)
        let status=Request(action:.status,directory:project.path,scope:.local)
        _=await check(preview,.paused,false)
        _=await check(Request(action:.preview,directory:project.path,scope:.local,model:"--exec"),.invalid)
        let plan=await check(preview,.preview)
        precondition(plan.before=="opus" && plan.after=="sonnet" && !setup.recorded(.defaults))
        let commit=preview.confirmed(by:plan)!
        precondition(undo.confirmed(by:plan)==nil)
        _=await check(commit,.paused,false)
        try (original+Data("\n".utf8)).write(to:file,options:.atomic)
        _=await check(commit,.changed)
        precondition(!setup.recorded(.defaults))
        try original.write(to:file,options:.atomic)
        let current=await check(preview,.preview)
        _=await check(preview.confirmed(by:current)!, .applied)
        let installed=await check(status,.applied)
        precondition(installed.active==true && installed.before=="sonnet" && setup.recorded(.defaults))
        let reverse=await check(undo,.undoPreview,false)
        var edited=try String(contentsOf:file,encoding:.utf8)
        edited=edited.replacingOccurrences(of:"PRIVATE_FIXTURE",with:"new")
        try Data(edited.utf8).write(to:file,options:.atomic)
        _=await check(undo.confirmed(by:reverse)!, .changed,false)
        let merge=await check(undo,.undoPreview,false)
        precondition(merge.merge==true && merge.after=="opus")
        _=await check(undo.confirmed(by:merge)!, .undone,false)
        let restored=try String(contentsOf:file,encoding:.utf8)
        precondition(restored==String(decoding:original,as:UTF8.self).replacingOccurrences(of:"PRIVATE_FIXTURE",with:"new"))
        print("PASS signed host, preview, no write while paused, stale apply and undo, selective restore after pause")
        let add=Request(action:.preview,directory:project.path,scope:.project,model:"opus")
        let clear=Request(action:.previewUndo,directory:project.path,scope:.project)
        let newFile=await check(add,.preview)
        precondition(newFile.missing==true && !fm.fileExists(atPath:shared.path))
        _=await check(add.confirmed(by:newFile)!, .applied)
        let removal=await check(clear,.undoPreview)
        precondition(removal.removeFile==true)
        _=await check(clear.confirmed(by:removal)!, .undone)
        let kept=try String(contentsOf:file,encoding:.utf8)
        precondition(!fm.fileExists(atPath:shared.path) && kept==restored)
        print("PASS shared file creation, removal and local scope isolation")
        guard interactive else {return}
        try await interact(setup,project,file)
    }
    private struct Host:View {
        let setup:ClaudeSetup, project:URL
        @State private var show=false
        var body:some View {
            Color.clear.onAppear{show=true}.sheet(isPresented:$show) {
                ModelDefaultSheet(test:setup,folder:project,suggestion:"sonnet")
            }
        }
    }
    static func interact(_ setup:ClaudeSetup,_ project:URL,_ file:URL) async throws {
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:720,height:640),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:Host(setup:setup,project:project))
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        guard let panel=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        func show(_ name:String) async throws {
            try await pause()
            print(name,panel.contentView!.bounds)
            try capture(panel,"defaults-"+name)
        }
        func click(_ x:CGFloat=70) async throws {
            let frame=panel.contentView!.bounds
            try await press(panel,x:frame.width-x,y:frame.height-39)
        }
        panel.appearance=NSAppearance(named:.aqua)
        try await show("light")
        try await click()
        try await show("preview")
        try await click(52)
        try await show("applied")
        let installed=try String(contentsOf:file,encoding:.utf8)
        precondition(installed.contains("sonnet"))
        try Data(installed.replacingOccurrences(of:"new",with:"after").utf8).write(to:file,options:.atomic)
        panel.appearance=NSAppearance(named:.darkAqua)
        try await click()
        try await show("dark")
        try await click()
        try await show("restored")
        let final=try String(contentsOf:file,encoding:.utf8)
        precondition(final.contains("opus") && final.contains("after"))
        print("PASS model defaults sheet, light and dark, real apply, merge preview and undo")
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
