import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum GitReview168 {
    static func main() {
        setbuf(stdout,nil)
        let interactive=ProcessInfo.processInfo.environment["TP_GIT_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func run(_ interactive:Bool) async throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("git-review-"+UUID().uuidString)
        let repo=home.appendingPathComponent("示例项目")
        try fm.createDirectory(at:repo,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        let module=repo.appendingPathComponent("fixture.mjs")
        let linked=home.appendingPathComponent("link")
        try Data().write(to:module)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:module.path)
        precondition(ClaudeSetup.safeGitModule(module))
        try fm.createSymbolicLink(at:linked,withDestinationURL:repo)
        precondition(!ClaudeSetup.safeGitModule(linked.appendingPathComponent("fixture.mjs")))
        try fm.removeItem(at:linked)
        try fm.createSymbolicLink(at:linked,withDestinationURL:module)
        precondition(!ClaudeSetup.safeGitModule(linked))
        try fm.removeItem(at:linked)
        try fm.setAttributes([.posixPermissions:0o622],ofItemAtPath:module.path)
        precondition(!ClaudeSetup.safeGitModule(module))
        try fm.removeItem(at:module)
        @discardableResult func git(_ args:String...) throws ->String {
            let job=Process(),output=Pipe()
            job.executableURL=URL(fileURLWithPath:"/usr/bin/git")
            job.currentDirectoryURL=repo
            job.environment=["HOME":home.path,"GIT_CONFIG_GLOBAL":"/dev/null","GIT_CONFIG_NOSYSTEM":"1",
                             "GIT_ALLOW_PROTOCOL":"","GIT_CEILING_DIRECTORIES":home.path,"PATH":"/usr/bin:/bin"]
            job.arguments=["-c","core.hooksPath=/dev/null","-c","user.name=fixture","-c","user.email=fixture"]+args
            job.standardOutput=output
            try job.run()
            job.waitUntilExit()
            precondition(job.terminationStatus==0)
            return String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
                .trimmingCharacters(in:.whitespacesAndNewlines)
        }
        try git("init","--quiet","--template=","--initial-branch=main")
        try git("commit","--quiet","--allow-empty","-m","PRIVATE")
        let commit=try git("rev-parse","HEAD")
        try git("update-ref","refs/pull/23/head",commit)
        let tree=home.appendingPathComponent("附加工作树")
        try git("worktree","add","-q","-b","feature/panel",tree.path)
        let now=Date(), clock=ISO8601DateFormatter()
        typealias Object=[String:Any]
        func line(_ id:String,_ branch:String,_ input:Int,_ seconds:Double,dir:URL?=nil)->Object {
            var message:Object=["id":id,"role":"assistant","model":"claude-sonnet-4",
                "usage":["input_tokens":input,"cache_read_input_tokens":100,"cache_creation_input_tokens":30,"output_tokens":20]]
            if id=="a" {
                message["content"]=[["type":"tool_use","id":"private-action","name":"Bash",
                                     "input":["command":"git commit -m test"]] as Object]
            }
            return ["type":"assistant","message":message,"sessionId":"private-session","cwd":(dir ?? repo).path,
                    "gitBranch":branch,"timestamp":clock.string(from:now.addingTimeInterval(seconds))]
        }
        let result:Object=["type":"user","sessionId":"private-session","cwd":repo.path,
            "timestamp":clock.string(from:now.addingTimeInterval(-3595)),
            "message":["role":"user","content":[["type":"tool_result","tool_use_id":"private-action","content":"PRIVATE"]]] as Object,
            "toolUseResult":["gitOperation":["commit":["sha":commit]]]]
        let lines=[line("a","main",850,-3600),result,line("b","fix/search",2850,-1800),line("c","main",850,-900),
                   line("d","feature/panel",1350,-600,dir:tree),line("e","foreign",9999,-300,dir:home)]
        let log=home.appendingPathComponent(".claude/projects/fixture/log.jsonl")
        try fm.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        var bytes=Data()
        for item in lines {bytes.append(try JSONSerialization.data(withJSONObject:item));bytes.append(10)}
        try bytes.write(to:log)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=try Sample.contextSnapshot()
        model.ui.page = .project
        model.paused=[]
        let inspection=model.ui.gitInspection
        let workspace=URL(fileURLWithPath:fm.currentDirectoryPath)
        inspection.setup=ClaudeSetup(home:home,resources:workspace.appendingPathComponent("Helpers/claude"))
        func begin(_ net:Bool=false,base:String="main") {
            inspection.start(model,repo:repo,worktrees:[tree],base:base,pullRefs:true,tools:["claude"],days:7,net:net)
        }
        func wait() async throws {
            for _ in 0..<400 where inspection.busy {try await Task.sleep(for:.milliseconds(30))}
            precondition(!inspection.busy)
        }
        begin()
        precondition(!inspection.busy && inspection.review==nil)
        model.setTurnAnalysis(true)
        model.paused=[Provider.claude.rawValue]
        begin()
        precondition(!inspection.busy)
        model.paused=[]
        begin()
        model.setTurnAnalysis(false)
        try await wait()
        precondition(inspection.review==nil)
        model.setTurnAnalysis(true)
        begin()
        try await wait()
        guard let r=inspection.review else {print(inspection.error ?? "missing");throw CocoaError(.fileReadUnknown)}
        precondition(r.total==6500 && r.count==4 && r.branches.map(\.total)==[3000,2000,1500])
        precondition(r.worktrees.first?.sessions==1 && r.worktrees.first?.branches?.count==2)
        precondition(r.branches[1].cacheRead==200 && r.branches[1].sessions==1 && r.branches[1].calls==2)
        precondition(r.outputs.contains{$0.name==commit && $0.state=="merged" && $0.total==1000 && $0.pullHeads==[23]})
        print("PASS signed helper, branch switch, distinct sessions, local base and PR, linked worktree")
        begin(true)
        try await wait()
        precondition(inspection.review?.total==6100)
        model.rules.exclusions=[LocalRules.Exclusion(tool:nil,start:now.addingTimeInterval(-2000),end:now.addingTimeInterval(-1200))]
        begin()
        try await wait()
        precondition(inspection.review?.total==3500)
        model.rules=LocalRules()
        begin(base:"not-found")
        try await wait()
        precondition(inspection.error != nil && inspection.review==nil)
        begin()
        model.ui.discardSensitive()
        try await wait()
        let preserved=try Data(contentsOf:log)
        precondition(inspection.review==nil && preserved==bytes)
        print("PASS opt-in, pause, revocation, stale result, net cache, missing branch, exclusions and unchanged source")
        guard interactive else {return}
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:710),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:Overview(model:model).frame(width:1000,height:710))
        host.sizingOptions=[]
        window.contentView=host
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        try capture(window,"git-project")
        try await press(window,x:540,y:242)
        guard let sheet=window.attachedSheet,model.ui.checkingGit else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(sheet,"git-first")
        precondition(inspection.review==nil && !inspection.busy)
        model.ui.checkingGit=false
        try await pause()
        let panel=NSWindow(contentRect:NSRect(x:0,y:0,width:644,height:510),styleMask:.borderless,backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        let content=NSHostingView(rootView:GitSheet(model:model,inspection:inspection,repo:repo,worktrees:[tree],
            base:"main",pullRefs:true,tools:["claude"],net:false).background(Color.previewPaper))
        content.sizingOptions=[]
        panel.appearance=NSAppearance(named:.aqua)
        panel.contentView=content
        panel.orderBack(nil)
        defer {panel.orderOut(nil)}
        try await pause()
        try capture(panel,"git-ready")
        try await press(panel,x:568,y:476)
        try await wait()
        try await pause()
        guard inspection.review?.total==6500 else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(panel,"git-branches")
        try await press(panel,x:124,y:212)
        try capture(panel,"git-detail")
        panel.appearance=NSAppearance(named:.darkAqua)
        try await press(panel,x:284,y:132)
        try capture(panel,"git-output")
        try await press(panel,x:138,y:132)
        try capture(panel,"git-trees")
        model.setTurnAnalysis(false)
        try await pause()
        precondition(inspection.review==nil)
        print("PASS project entry, explicit start, Git totals and privacy dismissal")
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
