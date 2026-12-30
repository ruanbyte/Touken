import AppKit
import SwiftUI

@main @MainActor enum PairJourney168 {
    static func main() {
        setbuf(stdout,nil)
        let ui=ProcessInfo.processInfo.environment["TP_PAIR_HUB_UI"]=="1"
        NSApplication.shared.setActivationPolicy(ui ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await verify(ui);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }

    static func verify(_ ui:Bool) async throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("pair journey "+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let resources=ProcessInfo.processInfo.environment["TP_PAIR_RESOURCES"].map{URL(fileURLWithPath:$0)} ??
            URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("Helpers")
        func setup(_ name:String,_ amount:Int)throws -> ClaudeSetup {
            let home=root.appendingPathComponent(name)
            let logs=home.appendingPathComponent(".codex/sessions")
            for path in [logs,home.appendingPathComponent("Library/Application Support")] {
                try fm.createDirectory(at:path,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            }
            func event(_ id:String,_ n:Int)->String {
                #"{"type":"token_usage_record","timestamp":"2026-01-01T00:00:00Z","payload":{"response_id":"PRIVATE-\#(id)","thread_id":"PRIVATE-session","usage":{"input_tokens":\#(n-100),"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":100,"total_tokens":\#(n)}}}"#
            }
            let rows=[#"{"type":"session_meta","payload":{"id":"PRIVATE-session","source":"cli","cwd":"/PRIVATE/work"}}"#,
                      event("shared",20000),event(name,amount)]
            try Data((rows.joined(separator:"\n")+"\n").utf8).write(to:logs.appendingPathComponent("rollout-PRIVATE.jsonl"))
            return ClaudeSetup(home:home,resources:resources.appendingPathComponent("claude"))
        }
        let a=try setup("A",80000),b=try setup("B",40000)
        let left=PairLibrary(home:a.home),right=PairLibrary(home:b.home)
        let invite=root.appendingPathComponent("私人邀请.tpinvite")
        let suite="Pair-"+UUID().uuidString,prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        model.snapshot=Snapshot(clients.map{Reading(tool:$0,files:1)})
        model.paused=[]
        precondition(model.pairTools.count==9)
        model.paused=[clients[0]]
        model.rules.exclusions=[LocalRules.Exclusion(tool:clients[1],start:Date.distantPast,end:Date())]
        precondition(model.pairTools.count==7 && !model.pairTools.contains("claude") && !model.pairTools.contains("codex"))
        model.rules.exclusions=[LocalRules.Exclusion(tool:nil,start:Date.distantPast,end:Date())]
        precondition(model.pairTools.isEmpty)
        model.paused=[]; model.rules=LocalRules()
        for name in ["","..","../escape","a/b","   ",".hidden","x:y","x\u{202e}y",String(repeating:"z",count:33)] {
            precondition(!PairLibrary.valid(name))
        }
        let newList=try left.folders()
        precondition(newList.isEmpty && !fm.fileExists(atPath:left.root.path))
        let first=await left.add("书房 Mac",invitation:invite,create:true,setup:a)
        let second=await right.add("随身 Mac",invitation:invite,create:false,setup:b)
        guard first.state=="paired",second.state=="paired",let serverID=first.identity,let clientID=second.identity,
              let local=try left.folders().first,let remote=try right.folders().first else {
            print("Enrollment failed",first.state,second.state)
            throw CocoaError(.fileReadUnknown)
        }
        let prior=try Data(contentsOf:invite)
        let duplicate=await left.add("书房 Mac",invitation:invite,create:true,setup:a)
        let retained=try Data(contentsOf:invite)
        precondition(duplicate.state=="exists" && prior==retained)
        try fm.removeItem(at:invite)
        print("PASS signed helpers create and join, duplicate preserved, nine tools gated by pause and exclusions")
        if ui {try await inspect(model,a,root)}
        let server=PairTransfer(setup:a,folder:local,identity:serverID,role:"server",tools:["codex"])
        let client=PairTransfer(setup:b,folder:remote,identity:clientID,role:"client",tools:["codex"])
        defer {server.stop();client.stop()}
        let file=root.appendingPathComponent("PRIVATE-snapshot.json")
        let sample=#"{"events":[{"tool":"codex","at":"2026-02-03T02:00:00+08:00","total":40},{"tool":"claude","at":"2026-02-04T09:00:00Z","total":80}]}"#
        try Data(sample.utf8).write(to:file)
        let selected=SelectedSnapshot(url:file)
        precondition(selected.name=="PRIVATE-snapshot.json" && !selected.name.contains("/"))
        let expected=SnapshotDetails(first:"2026-02-02",last:"2026-02-04",tools:["claude","codex"])
        let details=await a.inspectSnapshot(file)
        precondition(details==expected && !expected.description.contains("PRIVATE") && expected.description.contains("UTC"))
        var frozen=server.begin(.file(file)).makeAsyncIterator()
        let staged=await frozen.next()
        precondition(staged?.state=="ready" && staged?.total==120 && staged?.details==details)
        server.stop()
        let finished=await frozen.next()
        precondition(finished==nil)
        print("PASS basename only, UTC-normalized selection and frozen preview agree before approval")
        var denied=client.begin(.tools(["claude"])).makeAsyncIterator()
        let refused=await denied.next()
        precondition(refused?.state=="invalid")
        var leftSteps=server.begin(.tools(["codex"])).makeAsyncIterator()
        var rightSteps=client.begin(.tools(["codex"])).makeAsyncIterator()
        let l=await leftSteps.next(),r=await rightSteps.next()
        guard l?.state=="ready",r?.state=="ready",l?.total==100000,r?.total==60000 else {
            print("Preview failed",l?.state ?? "-",r?.state ?? "-",l?.total ?? -1,r?.total ?? -1)
            throw CocoaError(.fileReadCorruptFile)
        }
        let waiting=await a.pairReading(local,nil)
        precondition(waiting.summary==nil && waiting.role=="server")
        server.start("127.0.0.1",0)
        let active=await leftSteps.next()
        guard active?.state=="listening",let port=active?.port else {
            print("Listen failed",active?.state ?? "-")
            throw CocoaError(.fileReadUnknown)
        }
        client.start("127.0.0.1",port)
        let sent=await rightSteps.next(),received=await leftSteps.next()
        guard sent?.state=="synced",received?.state=="synced" else {
            print("Sync failed",sent?.state ?? "-",received?.state ?? "-")
            throw CocoaError(.fileReadUnknown)
        }
        let x=await a.pairReading(local,nil),y=await b.pairReading(remote,nil)
        precondition(x.summary?.total==140000 && x.summary?.overlap==20000 && y.summary?.total==140000)
        print("PASS Swift → both native workers → Codex logs → TLS → Mac totals 100000 + 60000 - 20000 = 140000")
        var pending=server.begin(.tools(["codex"])).makeAsyncIterator()
        let repeatPreview=await pending.next()
        precondition(repeatPreview?.state=="ready")
        server.start("127.0.0.1",0)
        let listener=await pending.next()
        precondition(listener?.state=="listening")
        server.stop()
        let end=await pending.next()
        precondition(end==nil)
        let old=await b.pairReading(remote,nil)
        precondition(old.summary?.total==140000)
        let revoked=await a.pairReading(local,serverID)
        precondition(revoked.state == .revoked)
        var withdrawn=server.begin(.tools(["codex"])).makeAsyncIterator()
        let late=await withdrawn.next()
        precondition(late?.state=="changed")
        print("PASS stop finishes stream, original summary retained, revoked grant rejects a restart")
    }

    static func inspect(_ model:Model,_ setup:ClaudeSetup,_ root:URL) async throws {
        let invitation=root.appendingPathComponent("window.tpinvite")
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:500,height:400),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance=NSAppearance(named:.aqua)
        defer {window.orderOut(nil)}
        let view=PairHub(model:model,setup:setup,close:{},invitationLocation:{create in create ? invitation:nil})
        let content=NSHostingView(rootView:view.background(Color.previewPaper))
        window.contentView=content
        window.orderBack(nil)
        func capture(_ label:String) async throws {
            try await Task.sleep(for:.milliseconds(600))
            window.setContentSize(content.fittingSize)
            try await Task.sleep(for:.milliseconds(350))
            let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds)!
            content.cacheDisplay(in:content.bounds,to:bitmap)
            let path=Sample.out.appendingPathComponent("devices-"+label+".png")
            try bitmap.representation(using:.png,properties:[:])!.write(to:path)
        }
        func click(_ x:CGFloat,_ y:CGFloat) async throws {
            func event(_ type:NSEvent.EventType)->NSEvent {
                NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:y),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
            }
            let up=event(.leftMouseUp)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.03){NSApp.postEvent(up,atStart:false)}
            window.sendEvent(event(.leftMouseDown))
            try await Task.sleep(for:.milliseconds(220))
        }
        try await capture("home")
        try await click(117,content.bounds.height-121)
        try await capture("new")
        try await click(394,38)
        try await capture("invited")
        guard FileManager.default.fileExists(atPath:invitation.path) else {throw CocoaError(.fileNoSuchFile)}
        try await click(390,38)
        try await capture("detail")
        try await click(255,38)
        try await capture("transfer")
        guard content.bounds.width==510 else {throw CocoaError(.validationMissingMandatoryProperty)}
        print("PASS device list, new invitation, actual enrollment, detail and sync picker")
    }
}
