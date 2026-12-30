import AppKit
import SwiftUI

@main @MainActor enum ClaudeSetup168 {
    static func main() {
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(ProcessInfo.processInfo.environment["CLAUDE_SETUP_UI"]=="1" ? .accessory : .prohibited)
        Task { @MainActor in
            do {try await exercise();exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func exercise() async throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("Claude ' "+UUID().uuidString)
        let resources=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("Helpers/claude")
        let setup=ClaudeSetup(home:home,resources:resources)
        let config=home.appendingPathComponent(".claude")
        let settings=config.appendingPathComponent("settings.json")
        let files=home.appendingPathComponent(".token-preview/claude-setup")
        let cache=home.appendingPathComponent(".token-preview/claude/usage.json")
        let backup=files.appendingPathComponent("settings.backup")
        let script=files.appendingPathComponent("collector.mjs")
        try fm.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let fake=home.appendingPathComponent("node")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to:fake)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:fake.path)
        precondition(!ClaudeSetup.trusted(fake))
        guard setup.runtime() != nil else {preconditionFailure("Requires a signed Node.js 24.2+ release")}
        let other=ClaudeSetup(home:home,resources:resources,customDirectory:home.path)
        let unsupported=await other.preview(enabled:true)
        precondition(unsupported.state == .configDir)
        let empty=await setup.preview(enabled:true)
        precondition(empty.plan?.action == .apply && empty.plan?.existing == false && !fm.fileExists(atPath:config.path))
        let blocked=await setup.commit(empty.plan!,enabled:false)
        precondition(blocked.state == .paused && !fm.fileExists(atPath:config.path))
        let added=await setup.commit(empty.plan!,enabled:true)
        precondition(added.state == .applied && fm.fileExists(atPath:settings.path))
        let paused=await setup.status(enabled:false)
        precondition(paused.state == .paused && paused.sample == nil)
        let removal=await setup.preview(enabled:false)
        precondition(removal.plan?.action == .undo && removal.plan?.existing == false)
        let removed=await setup.commit(removal.plan!,enabled:false)
        precondition(removed.state == .restored && !fm.fileExists(atPath:settings.path))
        precondition(!fm.fileExists(atPath:files.path) && !fm.fileExists(atPath:cache.path))
        print("PASS Claude signed runtime, default directory, read-only preview, pause blocks apply and permits undo")

        let existing=Data(#"{"statusLine":{"type":"command","command":"touch do_not_run"}}"#.utf8)
        try existing.write(to:settings)
        let custom=await setup.preview(enabled:true)
        let untouched=try Data(contentsOf:settings)
        precondition(custom.state == .custom && custom.plan == nil && untouched == existing)
        let original=Data(#"{"env":{"secret":"PRIVATE_FIXTURE"},"count":90071992547409999}"#.utf8)
        try original.write(to:settings)
        try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:settings.path)
        let first=await setup.preview(enabled:true)
        precondition(first.plan?.existing == true && !fm.fileExists(atPath:backup.path))
        let changed=original+Data("\r\n".utf8)
        try changed.write(to:settings)
        let refused=await setup.commit(first.plan!,enabled:true)
        precondition(refused.state == .changed && !fm.fileExists(atPath:files.path))
        let ready=await setup.preview(enabled:true)
        let applied=await setup.commit(ready.plan!,enabled:true)
        precondition(applied.state == .applied)
        let installed=try Data(contentsOf:settings), saved=try Data(contentsOf:backup)
        precondition(saved == changed)
        for url in [settings,backup,script,cache] {
            let attrs=try fm.attributesOfItem(atPath:url.path)
            precondition(attrs[.posixPermissions] as? Int == 0o600)
        }
        let object=try JSONSerialization.jsonObject(with:installed) as! [String:Any]
        let command=(object["statusLine"] as! [String:String])["command"]!
        precondition(command.hasPrefix("/usr/bin/env -i ") && command.contains("collector.mjs") && !command.contains("Helpers/"))
        let process=Process(),input=Pipe()
        process.executableURL=URL(fileURLWithPath:"/bin/sh")
        process.arguments=["-c",command]
        process.environment=["HOME":home.path,"PATH":"/usr/bin:/bin","NODE_OPTIONS":"--invalid-for-test"]
        process.currentDirectoryURL=home
        process.standardInput=input
        process.standardOutput=FileHandle.nullDevice
        try process.run()
        let epoch=Int(Date().timeIntervalSince1970)
        let fixture=#"{"session_id":"PRIVATE_FIXTURE","rate_limits":{"five_hour":{"used_percentage":0,"resets_at":\#(epoch+1800)},"seven_day":{"used_percentage":26.5,"resets_at":\#(epoch+18000)}}}"#
        try input.fileHandleForWriting.write(contentsOf:Data(fixture.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let projection=try String(contentsOf:cache,encoding:.utf8)
        precondition(process.terminationStatus == 0 && !projection.contains("PRIVATE_FIXTURE"))
        let active=await setup.status(enabled:true)
        precondition(active.state == .connected && active.sample?.valid(at:Date()).map(\.remaining) == [100,73.5])
        let hidden=await setup.status(enabled:false)
        precondition(hidden.sample == nil)
        let expires=Date(timeIntervalSince1970:Double(active.sample!.observedAt+300))
        precondition(active.sample!.valid(at:expires).isEmpty)
        print("PASS Claude custom command preserved, stale apply rejected, private backup, installed command and official windows")

        let undo=await setup.preview(enabled:true)
        precondition(undo.plan?.action == .undo)
        try (installed+Data(" ".utf8)).write(to:settings)
        let conflict=await setup.status(enabled:true)
        precondition(conflict.state == .conflict && conflict.sample == nil)
        let stale=await setup.commit(undo.plan!,enabled:true)
        precondition(stale.state == .conflict && fm.fileExists(atPath:backup.path))
        try installed.write(to:settings)
        try fm.removeItem(at:script)
        let damaged=await setup.status(enabled:true)
        precondition(damaged.state == .damaged && damaged.sample == nil)
        let recover=await setup.preview(enabled:true)
        let restored=await setup.commit(recover.plan!,enabled:true)
        let after=try Data(contentsOf:settings), attrs=try fm.attributesOfItem(atPath:settings.path)
        precondition(restored.state == .restored && after == changed && attrs[.posixPermissions] as? Int == 0o640)
        precondition(!fm.fileExists(atPath:files.path) && !fm.fileExists(atPath:cache.path))
        print("PASS Claude stale undo blocked, unverified data hidden, missing collector recovery and exact bytes and mode")
        if ProcessInfo.processInfo.environment["CLAUDE_SETUP_UI"]=="1" {
            try await interact(setup,settings:settings,original:changed)
        }
    }

    // Events target only our fixture's NSWindow. No system pointer or app activation.
    enum Failure:Error {case missing(String)}
    static func interact(_ setup:ClaudeSetup,settings:URL,original:Data) async throws {
        let host=NSHostingView(rootView:ClaudeStatusDetail(enabled:true,setup:setup).padding(16)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(Color.white))
        host.sizingOptions=[]
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:490,height:500),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance=NSAppearance(named:.aqua)
        window.contentView=host
        window.orderBack(nil)
        defer {window.close()}
        func press(_ id:String,_ screenshot:String) async throws {
            for _ in 0..<50 {
                try await Task.sleep(for:.milliseconds(100))
                guard (window.attachedSheet==nil) == (id=="preview"),
                      let target=(window.attachedSheet ?? window).contentView,let w=target.window else {continue}
                try await Task.sleep(for:.milliseconds(550))
                let image=target.bitmapImageRepForCachingDisplay(in:target.bounds)!
                target.cacheDisplay(in:target.bounds,to:image)
                // AppKit sheet backgrounds are transparent outside the window server.
                let surface=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:image.pixelsWide,pixelsHigh:image.pixelsHigh,
                    bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:surface)
                let rect=NSRect(origin:.zero,size:surface.size)
                NSColor.white.setFill()
                rect.fill()
                image.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
                NSGraphicsContext.restoreGraphicsState()
                try surface.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent("claude-"+screenshot+".png"))
                let point=NSPoint(x:target.bounds.width-(id=="cancel" ? 140:58),
                                  y:id=="preview" ? target.bounds.height-28:34)
                for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                    let e=NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:w.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                    w.sendEvent(e)
                }
                return
            }
            throw Failure.missing(id)
        }
        try await press("preview","detail")
        try await press("cancel","preview")
        let before=try Data(contentsOf:settings)
        precondition(before==original && !setup.recorded())
        try await press("preview","detail")
        try await press("confirm","apply")
        for _ in 0..<40 where !setup.recorded() {try await Task.sleep(for:.milliseconds(100))}
        try await press("preview","connected")
        precondition(setup.recorded())
        try await press("confirm","undo")
        for _ in 0..<40 where setup.recorded() {try await Task.sleep(for:.milliseconds(100))}
        let after=try Data(contentsOf:settings)
        precondition(after==original && !setup.recorded())
        print("PASS Claude window-local controls, cancellation, confirmed setup and exact undo")
    }
}
