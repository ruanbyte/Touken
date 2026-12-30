import AppKit
import SwiftUI

@main @MainActor enum Protection168 {
    static let ui=ProcessInfo.processInfo.environment["CLAUDE_PROTECTION_UI"]=="1"
    static func main() {
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(ui ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await exercise();exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func exercise() async throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("Claude 保护 '"+UUID().uuidString)
        let workspace=URL(fileURLWithPath:fm.currentDirectoryPath)
        let setup=ClaudeSetup(home:root,resources:workspace.appendingPathComponent("Helpers/claude"))
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let directory=root.appendingPathComponent(".claude")
        try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let file=directory.appendingPathComponent("settings.json")
        let original=Data("{\r\n  \"env\":{\"key\":\"PRIVATE_FIXTURE\"}\r\n}\r\n".utf8)
        try original.write(to:file)
        try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:file.path)
        func check(_ request:ClaudeSetup.Request,_ expected:ClaudeSetup.State,_ enabled:Bool=true) async -> ClaudeSetup.Protection.Plan? {
            let response=await setup.protect(request,enabled:enabled)
            precondition(response.state==expected,"Expected \(expected), got \(response.state)")
            return response.plan
        }
        for invalid in ["0","0001","1.5","-1","1e2","１","9999999999"," "] {
            precondition(ClaudeSetup.Protection.limit(invalid)==nil)
        }
        precondition(ClaudeSetup.Protection.limit("")==0 && ClaudeSetup.Protection.limit("10")==10)
        _=await check(.status,.absent)
        _=await check(.preview(block:true,cap:1),.paused,false)
        _=await check(.preview(block:false,cap:-1),.invalid)
        let plan=await check(.preview(block:true,cap:0),.preview)!
        precondition(plan.block && plan.existing && !plan.combined)
        _=await check(.commit(plan,authorizeBlock:false),.invalid)
        _=await check(.commit(plan,authorizeBlock:true),.paused,false)
        precondition(!setup.recorded(.protection))
        try (original+Data(" ".utf8)).write(to:file)
        _=await check(.commit(plan,authorizeBlock:true),.changed)
        precondition(!setup.recorded(.protection))
        try original.write(to:file)
        try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:file.path)
        _=await check(.commit(plan,authorizeBlock:true),.applied)
        let active=await setup.protect(.status,enabled:false)
        precondition(active.state == .connected && active.block == true && active.cap==0)
        print("PASS no implicit changes, stale plan, invalid limits, explicit authorization and pause boundary")
        let installed=try Data(contentsOf:file)
        let settings=try JSONSerialization.jsonObject(with:installed) as! [String:Any]
        let hooks=settings["hooks"] as! [String:[[String:[[String:Any]]]]]
        func run(_ name:String,_ n:Int)throws -> [String:Any] {
            let command=hooks[name]![0]["hooks"]![0]["command"] as! String
            let p=Process(),input=Pipe(),output=Pipe()
            p.currentDirectoryURL=root
            p.environment=["HOME":root.path,"PATH":"/usr/bin:/bin","NODE_OPTIONS":"--invalid-test"]
            p.executableURL=URL(fileURLWithPath:"/bin/sh")
            p.arguments=["-c",command]
            p.standardInput=input;p.standardOutput=output
            try p.run()
            let data:[String:Any]=["hook_event_name":name,"session_id":"PRIVATE_SESSION","tool_input":["path":"PRIVATE_PATH"],
                "tool_name":"Read","tool_use_id":"use-\(n)","error":"PRIVATE_ERROR","prompt_id":"test"]
            try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:data))
            try input.fileHandleForWriting.close()
            p.waitUntilExit()
            precondition(p.terminationStatus==0)
            let result=try output.fileHandleForReading.readToEnd() ?? Data()
            return result.isEmpty ? [:]:try JSONSerialization.jsonObject(with:result) as! [String:Any]
        }
        for i in 1...3 {_=try run("PostToolUseFailure",i)}
        let blocked=try run("PreToolUse",4)
        let notice=blocked["systemMessage"] as! String
        let code=String(notice.firstMatch(of:#/--code ([0-9a-f]{24})/#)!.1)
        precondition(blocked["continue"] as? Bool == false && !(blocked["stopReason"] as! String).contains(code))
        _=await check(.allowOnce("invalid"),.invalidCode)
        _=await check(.allowOnce(code),.allowed,false)
        _=await check(.allowOnce(code),.invalidCode)
        let next=try run("PreToolUse",5)
        precondition(next.count==1 && next["systemMessage"] != nil)
        let blockedAgain=try run("PreToolUse",6)
        precondition(blockedAgain["continue"] as? Bool == false)
        let state=try String(contentsOf:root.appendingPathComponent(".token-preview/protect-global/state.json"),encoding:.utf8)
        precondition(!state.contains("PRIVATE_"))
        print("PASS installed commands, sanitized environment, single-use stdin exception and no raw tool data")
        let quota=await setup.preview(enabled:true)
        let connected=await setup.commit(quota.plan!,enabled:true)
        precondition(connected.state == .applied)
        _=await check(.previewUndo,.barrier,false)
        let removal=await setup.preview(enabled:false)
        let result=await setup.commit(removal.plan!,enabled:false)
        precondition(result.state == .restored)
        let undo=await check(.previewUndo,.preview,false)!
        try (installed+Data(" ".utf8)).write(to:file)
        _=await check(.commit(undo,authorizeBlock:false),.conflict,false)
        try installed.write(to:file)
        _=await check(.commit(undo,authorizeBlock:false),.restored,false)
        let final=try Data(contentsOf:file),attributes=try fm.attributesOfItem(atPath:file.path)
        precondition(!setup.recorded(.protection) && final==original && attributes[.posixPermissions] as? Int == 0o640)
        print("PASS combined reverse undo, paused access, external edits preserved, exact bytes and permissions")
        if ui {try await interact(setup)}
    }

    // Exercise only the fixture window. No global pointer or personal Claude configuration.
    static func interact(_ setup:ClaudeSetup) async throws {
        let view=ClaudeProtectionDetail(enabled:true,setup:setup).padding(16)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:480,height:485),styleMask:[.titled],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        w.contentView=host
        w.appearance=NSAppearance(named:.aqua)
        w.orderBack(nil)
        defer {w.close()}
        func click(_ name:String,sheet:Bool,trailing:CGFloat,y:CGFloat) async throws {
            for _ in 0..<35 where (w.attachedSheet != nil) != sheet {try await Task.sleep(for:.milliseconds(100))}
            try await Task.sleep(for:.milliseconds(650))
            precondition((w.attachedSheet != nil)==sheet,"Missing surface before "+name)
            let target=w.attachedSheet ?? w
            let size=target.contentView!.bounds.size
            if CGPreflightScreenCaptureAccess() {
                let p=Process()
                p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
                p.arguments=["-x","-o","-l",String(target.windowNumber),Sample.out.appendingPathComponent(name+".png").path]
                try p.run();p.waitUntilExit()
                precondition(p.terminationStatus==0)
            }
            print(name,size)
            let point=NSPoint(x:size.width-trailing,y:y>0 ? y:size.height+y)
            for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let e=NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:target.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                target.sendEvent(e)
            }
        }
        try await click("settings",sheet:false,trailing:50,y:-27)
        try await click("options",sheet:true,trailing:64,y:33)
        try await click("cancel",sheet:true,trailing:128,y:33)
        try await click("reopen",sheet:false,trailing:50,y:-27)
        precondition(!setup.recorded(.protection))
        try await click("preview",sheet:true,trailing:64,y:33)
        try await click("confirm",sheet:true,trailing:60,y:33)
        for _ in 0..<25 where !setup.recorded(.protection) {try await Task.sleep(for:.milliseconds(100))}
        let installed=await setup.protect(.status,enabled:true)
        precondition(installed.state == .connected && installed.block == false)
        w.appearance=NSAppearance(named:.darkAqua)
        try await click("enabled",sheet:false,trailing:55,y:-27)
        try await click("restore",sheet:true,trailing:60,y:33)
        for _ in 0..<25 where setup.recorded(.protection) {try await Task.sleep(for:.milliseconds(100))}
        precondition(!setup.recorded(.protection))
        print("PASS native options, preview, cancel, warning-only apply and undo in light and dark")
        try await click("again",sheet:false,trailing:54,y:-27)
        try await click("block",sheet:true,trailing:236,y:-67)
        try await click("draft",sheet:true,trailing:58,y:33)
        try await click("noConsent",sheet:true,trailing:60,y:33)
        precondition(!setup.recorded(.protection))
        try await click("consent",sheet:true,trailing:430,y:78)
        try await click("authorize",sheet:true,trailing:60,y:33)
        for _ in 0..<25 where !setup.recorded(.protection) {try await Task.sleep(for:.milliseconds(100))}
        let blocking=await setup.protect(.status,enabled:true)
        guard blocking.block == true else {throw CocoaError(.validationMissingMandatoryProperty)}
        for _ in 0..<30 where w.attachedSheet != nil {try await Task.sleep(for:.milliseconds(100))}
        let recovery=NSHostingView(rootView:ClaudeRecovery(setup:setup)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center))
        recovery.sizingOptions=[]
        w.contentView=recovery
        try await click("recovery",sheet:false,trailing:240,y:242)
        try await click("recoveryOptions",sheet:true,trailing:45,y:33)
        for _ in 0..<30 where w.attachedSheet != nil {try await Task.sleep(for:.milliseconds(100))}
        precondition(w.attachedSheet==nil)
        let reversal=await setup.protect(.previewUndo,enabled:false)
        let outcome=await setup.protect(.commit(reversal.plan!,authorizeBlock:false),enabled:false)
        precondition(outcome.state == .restored)
        print("PASS native blocking requires extra consent, post-disconnect recovery opens and closes")
    }
}
