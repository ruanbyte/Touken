import SwiftUI
import AppKit
import UsageCore
import Darwin

// Inert discovery markers only. Every AccountCenter using these paths must
// inject both login and fetch, never run a CLI or touch a saved login.
struct TestInstallation {
    let home:URL
    let paths:[SubscriptionTool:URL]

    // CLI discovery deliberately rejects /private/tmp. A managed test run
    // owns a separate private directory in Caches and can remove it even
    // if an assertion terminates the child before its defer runs.
    private static func fixtureParent(_ fm:FileManager)throws->URL {
        let cache=try fm.url(for:.cachesDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        guard let path=ProcessInfo.processInfo.environment["TOUKEN_TEST_INSTALL_ROOT"] else {return cache}
        let parent=URL(fileURLWithPath:path,isDirectory:true)
        guard parent.path==path,parent.deletingLastPathComponent().path==cache.resolvingSymlinksInPath().path,
              parent.lastPathComponent.wholeMatch(of:#/TokenPreview-tests\.[A-Za-z0-9_-]{8,}/#) != nil
        else {throw CocoaError(.fileWriteNoPermission)}
        let fd=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard fd>=0 else {throw CocoaError(.fileWriteNoPermission)}
        defer {close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode & 0o777==0o700
        else {throw CocoaError(.fileWriteNoPermission)}
        return parent
    }

    init(_ tools:[SubscriptionTool],geminiDesktop:Bool=false) throws {
        let fm=FileManager.default
        let parent=try Self.fixtureParent(fm)
        let root=parent.appendingPathComponent("TokenPreview-fixture-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        func marker(_ relative:String) throws -> URL {
            let url=root.appendingPathComponent(relative)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try Data("Token Preview fixture".utf8).write(to:url)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
            return url
        }
        do {
            var installed=[SubscriptionTool:URL]()
            for t in tools {
                installed[t]=try marker((t == .grok ? ".grok/bin/":".local/bin/")+t.executable)
            }
            if geminiDesktop {
                let app="Applications/Gemini.app/Contents/"
                _=try marker(app+"MacOS/mock")
                let info=["CFBundleExecutable":"mock","CFBundleIdentifier":"com.google.GeminiMacOS","CFBundlePackageType":"APPL"]
                try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
                    .write(to:root.appendingPathComponent(app+"Info.plist"))
            }
            paths=installed
            home=root
        } catch {
            try? fm.removeItem(at:root)
            throw error
        }
    }
    func detect(_ tool:SubscriptionTool)->URL? {paths[tool]}
    func remove() {try? FileManager.default.removeItem(at:home)}
}

enum Sample {
    // Foundation's temporaryDirectory can ignore the runner's private
    // TMPDIR on macOS and normalize /private/var to the /var symlink.
    // History intentionally refuses symlinks anywhere in a vault path.
    static var fixtureRoot:URL {
        let path=ProcessInfo.processInfo.environment["TMPDIR"] ?? "/private/tmp"
        guard let resolved=realpath(path,nil) else {preconditionFailure("Missing test workspace")}
        defer {free(resolved)}
        return URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
    }
    #if CANDIDATE_TEST
    enum ProbeFailure:Error {case missingOrClipped(String)}
    @MainActor static func anchors(_ window:NSWindow,_ identifier:String)->[NSView] {
        func locate(_ view:NSView)->[NSView] {
            if let anchor=view as? ActionProbe.Anchor,anchor.id==identifier {return [anchor]}
            return view.subviews.flatMap(locate)
        }
        return window.contentView.map(locate) ?? []
    }
    @MainActor static func actionPoint(_ window:NSWindow,_ identifier:String,fraction:CGFloat=0.5)throws->NSPoint {
        let hits=anchors(window,identifier)
        guard hits.count==1,let control=hits.first,!control.isHiddenOrHasHiddenAncestor,
              !control.bounds.isEmpty,control.visibleRect.contains(control.bounds) else {
            throw ProbeFailure.missingOrClipped(identifier)
        }
        let local=NSPoint(x:control.bounds.minX+control.bounds.width*fraction,y:control.bounds.midY)
        return control.convert(local,to:nil)
    }
    // Find the rendered control in this process, including in Mac-only layouts
    // with fewer pickers. Do not move the pointer or click another window.
    @MainActor static func clickAction(_ window:NSWindow,_ identifier:String,fraction:CGFloat=0.5) async throws {
        let point=try actionPoint(window,identifier,fraction:fraction)
        print("Window-local press",identifier,point)
        func event(_ type:NSEvent.EventType)->NSEvent {
            NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        NSApp.postEvent(event(.leftMouseUp),atStart:true)
        window.sendEvent(event(.leftMouseDown))
        try await Task.sleep(for:.milliseconds(350))
    }
    #endif
    static let out = URL(fileURLWithPath:CommandLine.arguments[1])
    // Glass is composited by WindowServer. Capture only the requested fixture
    // window and retain the offscreen render to diagnose rendering differences.
    @MainActor static func composite(_ window:NSWindow,_ name:String) throws {
        guard ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1" else {return}
        guard CGPreflightScreenCaptureAccess(),window.windowNumber>0 else {throw CocoaError(.fileReadNoPermission)}
        let shot=Process()
        shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
        shot.arguments=["-x","-o","-l",String(window.windowNumber),out.appendingPathComponent(name+"-window.png").path]
        try shot.run()
        shot.waitUntilExit()
        guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
    }

    // macOS does not expose the hosted SwiftUI descendants inside the same
    // process. Target the fixture PID only, never a named or frontmost app.
    @MainActor static func activate(_ identifier:String) async throws {
        let task=Process()
        task.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
        task.arguments=["-l","JavaScript","-e","""
        ObjC.import('ApplicationServices')
        function attr(e,k) {
            const v=Ref()
            if ($.AXUIElementCopyAttributeValue(e,$('AX'+k),v)===0) return ObjC.castRefToObject(v[0])
        }
        function go(e) {
            const id=attr(e,'Identifier')
            if(id && ObjC.unwrap(id)==='\(identifier)' && $.AXUIElementPerformAction(e,$("AXPress"))===0)return true
            const c=attr(e,'Children')
            if(c)for(let i=0;i<c.count;i++)if(go(c.objectAtIndex(i)))return true
            return false
        }
        if(!go($.AXUIElementCreateApplication(\(ProcessInfo.processInfo.processIdentifier))))throw Error("Cannot press \(identifier)")
        """]
        try task.run()
        for _ in 0..<150 where task.isRunning {try await Task.sleep(for:.milliseconds(50))}
        guard !task.isRunning,task.terminationStatus==0 else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await Task.sleep(for:.milliseconds(480))
    }

    static let clock = Date(timeIntervalSince1970:1798048080)
    static func contextSnapshot(tenSessions:Bool=false) throws -> Snapshot {
        let now=calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:17))!
        var readings=clients.map{Reading(tool:$0,files:1)}
        let decoder=JSONDecoder(), names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func emit(_ n:Int,_ residual:Int,_ read:Int?,_ write:Int?,_ output:Int,_ project:String="A") throws {
            let total=residual+(read ?? 0)+output
            var row:[String:Any]=["id":"PRIVATE-ROW-\(n)","provider":clients[0],"scope":"PRIVATE-SCOPE",
                "project":project,"model":"gpt-5","session":"PRIVATE-SESSION-\(n)","total":total,"output":output,
                "date":now.timeIntervalSince1970-Double((tenSessions ? 11:7)-n)*3600]
            if let read {row["cached"]=read}
            if let write {row["written"]=write}
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[0].rows.append(MeasureRow(entry,names))
            readings[0].total+=total
        }
        try emit(1,30_000,0,0,5_000)
        try emit(2,70_000,25_000,10_000,3_000)
        try emit(3,200_000,0,0,10_000)
        try emit(4,78_000,20_000,nil,1_000,"B")
        try emit(5,tenSessions ? 900:90_000,0,0,0,"B")
        try emit(6,100_000,nil,0,0,"C")
        if tenSessions {
            for i in 7...10 {try emit(i,3_000,500,0,200,"C")}
        }
        var snapshot=Snapshot(readings,now:now)
        snapshot.names=["A":"代码审阅","B":"产品文档","C":"示例项目"]
        return snapshot
    }
    // A main conversation, its worker and an older log without origin
    // metadata. No turn-analysis permission is needed to read the headers.
    // Three sessions, ten turns. Seven edit observations, two review turns,
    // and one turn with two primary models. Prices are artificial fixtures.
    static func extensionLog(at home:URL,now:Date=Date())throws {
        func put(_ path:String,_ text:String)throws {
            let file=home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(text.utf8).write(to:file,options:.withoutOverwriting)
        }
        try put(".claude.json",#"{"mcpServers":{"docs.api":{"env":{"KEY":"PRIVATE-KEY"}}}}"#)
        try put(".claude/agents/unused.md","---\nname: writer\n---\nPRIVATE-TEXT")
        try put(".claude/commands/frontend/test.md","PRIVATE-COMMAND")
        try put(".claude/skills/review/SKILL.md","PRIVATE-SKILL")
        try put("Example/.mcp.json",#"{"mcpServers":{"build":{"command":"PRIVATE-PROCESS"}}}"#)
        let stamp=ISO8601DateFormatter().string(from:now.addingTimeInterval(-3600))
        func line(_ n:Int,_ content:Any,_ type:String="assistant")throws->String {
            let row:[String:Any]=["type":type,"sessionId":"s\(n)","uuid":"\(type)-\(n)","timestamp":stamp,
                "cwd":home.appendingPathComponent("Example").path,"message":["role":type,"id":"m\(n)","content":content]]
            return String(decoding:try JSONSerialization.data(withJSONObject:row),as:UTF8.self)
        }
        let first=try line(1,[["type":"tool_use","id":"t1","name":"mcp__docs_api__find","input":["private":"PRIVATE-CONTENT"]],
                              ["type":"tool_use","id":"t2","name":"Skill","input":["skill":"review"]]])
        let rows=try [first,first,line(2,"<command-name>/frontend:test</command-name>\nPRIVATE-ARGS","user"),line(2,[]),line(3,[])]
        try put(".claude/projects/test/session.jsonl",rows.joined(separator:"\n"))
    }
    static func adviceLog(at home:URL,now:Date=Date(),missingRead:Bool=false)throws ->LocalPricing {
        let dir=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let anchor=calendar.date(byAdding:.day,value:-1,to:calendar.startOfDay(for:now))!.addingTimeInterval(9*3600)
        let clock=ISO8601DateFormatter()
        var table:LocalPricing?
        for (m,model) in ["gpt-5","gpt-5-mini"].enumerated() {
            let price:Double=m==0 ? 10:5
            table=try LocalPricing.adding(to:table,currency:"USD",model:model,since:"2020-01-01",
                                          input:price,cacheRead:price,cacheWrite:price,output:price)
            for file in 0..<3 {
                let id="PRIVATE-advice-\(m)-\(file)"
                var lines=[#"{"type":"session_meta","payload":{"id":"\#(id)","source":"cli","cwd":"/tmp/Example"}}"#]
                for j in 0..<20 {
                    let turn="\(id)-\(j)",prompt=j<10 ? "修复":"新增"
                    let start=anchor.addingTimeInterval(Double((m*3+file)*3600+j*60))
                    func add(_ offset:Double,_ kind:String,_ payload:String) {
                        let time=clock.string(from:start.addingTimeInterval(offset))
                        lines.append(#"{"type":"\#(kind)","timestamp":"\#(time)","payload":{\#(payload)}}"#)
                    }
                    add(0,"event_msg",#""type":"task_started","turn_id":"\#(turn)""#)
                    add(1,"event_msg",#""type":"user_message","message":"\#(prompt) PRIVATE-CONTENT""#)
                    add(2,"response_item",#""type":"custom_tool_call","name":"apply_patch","call_id":"w\#(turn)""#)
                    add(3,"event_msg",#""type":"patch_apply_end","call_id":"w\#(turn)","success":true"#)
                    if file==0 && j==10 && m==1 {add(4,"event_msg",#""type":"retry","attempt":1"#)}
                    let cache=missingRead && m==1 && file==0 && j==0 ? "":#""cached_input_tokens":200,"#
                    add(5,"token_usage_record",#""response_id":"r\#(turn)","thread_id":"\#(id)","model":"\#(model)","usage":{"input_tokens":900,\#(cache)"cache_write_input_tokens":0,"output_tokens":100}"#)
                    add(6,"event_msg",#""type":"task_complete","turn_id":"\#(turn)""#)
                }
                try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:dir.appendingPathComponent("rollout-\(id).jsonl"),options:.withoutOverwriting)
            }
        }
        return table!
    }
    static func cohortLog(at home:URL)throws ->LocalPricing {
        let dir=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let models=["gpt-5","gpt-5-mini"]
        var table:LocalPricing?
        for (i,values) in [[1,2,4,8,3],[2,3,7,4],[1]].enumerated() {
            let id="PRIVATE-study-\(i)"
            var lines=[#"{"type":"session_meta","payload":{"id":"\#(id)","source":"cli","cwd":"/tmp/Study"}}"#]
            func add(_ minute:Int,_ type:String,_ payload:String) {
                let at=String(format:"2026-12-22T%02d:%02d:00Z",1+i,minute)
                lines.append(#"{"type":"\#(type)","timestamp":"\#(at)","payload":\#(payload)}"#)
            }
            for (j,n) in values.enumerated() {
                let minute=10*j
                let edit=i==2 || j != values.count-1
                let name=edit ? "apply_patch":"read_file"
                let topic=edit ? "修复":"审阅"
                add(minute,"event_msg",#"{"type":"task_started","turn_id":"t\#(j)"}"#)
                add(minute,"event_msg",#"{"type":"user_message","message":"\#(topic) PRIVATE-CONTENT-DO-NOT-COPY"}"#)
                add(minute+1,"response_item",#"{"type":"function_call","call_id":"k\#(j)","name":"\#(name)","arguments":"{\"path\":\"PRIVATE-path\"}"}"#)
                add(minute+2,"response_item",#"{"type":"function_call_output","call_id":"k\#(j)","success":true}"#)
                if i==0 && j==1 {add(minute+3,"event_msg",#"{"type":"retry","attempt":1}"#)}
                for k in i==2 ? [0,1]:[i] {
                    add(minute+4+k,"token_usage_record",#"{"response_id":"\#(id)-r-\#(j)-\#(k)","thread_id":"\#(id)","model":"\#(models[k])","usage":{"input_tokens":\#(n*100),"cached_input_tokens":\#(n*20),"cache_write_input_tokens":0,"output_tokens":\#(n*10)}}"#)
                }
                add(minute+6,"event_msg",#"{"type":"task_complete","turn_id":"t\#(j)"}"#)
            }
            try Data((lines.joined(separator:"\n")+"\n").utf8)
                .write(to:dir.appendingPathComponent("rollout-study-\(i).jsonl"),options:.withoutOverwriting)
            if i<2 {
                let rate:Double = i==0 ? 10:5
                table=try LocalPricing.adding(to:table,currency:"USD",model:models[i],since:"2026-01-01",
                                              input:rate,cacheRead:rate/2,cacheWrite:rate,output:rate)
            }
        }
        return table!
    }
    static func agentLog(at home:URL)throws {
        let root=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        for (index,id) in ["root","worker","legacy"].enumerated() {
            let meta=[
                #"{"id":"root","source":"cli"}"#,
                #"{"id":"worker","session_id":"root","parent_thread_id":"root","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"root"}}}}"#,
                #"{"id":"legacy"}"#
            ][index]
            let session=id=="worker" ? "root":id
            let file=root.appendingPathComponent("rollout-\(index).jsonl")
            let input=[900,300,100][index]
            var data=[#"{"type":"session_meta","payload":\#(meta)}"#]
            for day in [21,22] {
                let stamp="2026-12-\(day)T0\(index+1):00:00Z"
                let amount=day==22 ? input:input/2
                data.append(#"{"type":"token_usage_record","timestamp":"\#(stamp)","payload":{"thread_id":"\#(id)","session_id":"\#(session)","response_id":"\#(id)-r-\#(day)","model":"gpt-5","usage":{"input_tokens":\#(amount),"cached_input_tokens":50,"cache_write_input_tokens":0,"output_tokens":100}}}"#)
            }
            try Data((data.joined(separator:"\n")+"\n").utf8).write(to:file,options:.withoutOverwriting)
        }
    }
    // The same compact log drives real scanner, authorization, export and
    // interface tests. The first turn spans two models, the last row has
    // no turn. Filtering one model must not export the other's retry.
    static func turnLog(at home:URL)throws {
        let file=home.appendingPathComponent(".codex/sessions/rollout-turns.jsonl")
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var lines=[#"{"type":"session_meta","payload":{"id":"session-MUST_NOT_COPY","cwd":"/tmp/Sample"}}"#]
        func put(_ minute:Int,_ type:String,_ json:String) {
            let stamp=String(format:"2026-01-12T03:%02d:00Z",minute)
            lines.append(#"{"timestamp":"\#(stamp)","type":"\#(type)","payload":\#(json)}"#)
        }
        func usage(_ minute:Int,_ model:String,_ input:Int) {
            put(minute,"token_usage_record",#"{"response_id":"response-MUST_NOT_COPY-\#(minute)","model":"\#(model)","usage":{"input_tokens":\#(input),"cached_input_tokens":100,"cache_write_input_tokens":0,"output_tokens":500}}"#)
        }
        let tasks=["修复","审阅","编写文档","调研","重构"]
        for (i,task) in tasks.enumerated() {
            let minute=i*10
            put(minute,"event_msg",#"{"type":"task_started","turn_id":"t\#(i)"}"#)
            put(minute,"event_msg",#"{"type":"user_message","message":"\#(task) PROMPT_MUST_NOT_COPY"}"#)
            if i==0 {
                usage(1,"gpt-5",1000)
                put(1,"response_item",#"{"type":"function_call","call_id":"step-a","name":"read_file","arguments":"{\"path\":\"MUST_NOT_COPY\"}"}"#)
                put(2,"response_item",#"{"type":"function_call_output","call_id":"step-a","success":true}"#)
                put(2,"event_msg",#"{"type":"error","message":"ERROR_MUST_NOT_COPY"}"#)
                put(3,"event_msg",#"{"type":"retry","attempt":1}"#)
                put(4,"response_item",#"{"type":"function_call","call_id":"step-b","name":"exec_command","arguments":"{\"cmd\":\"MUST_NOT_COPY\"}"}"#)
            }
            usage(minute+5,"gpt-5.6",1250*(i+1))
            put(minute+6,"event_msg",#"{"type":"task_complete","turn_id":"t\#(i)"}"#)
        }
        usage(58,"gpt-5.6",600)
        try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:file,options:.withoutOverwriting)
    }
    // Two completed days, each with a main Claude message, an advisor charge
    // and a Codex response. A replay with a new timestamp is not a new call.
    static func callHistory() throws->Snapshot {
        let root=fixtureRoot.appendingPathComponent("calls-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        func file(_ name:String,_ lines:[String])throws {
            let path=root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:path)
        }
        let days=["01","02"]
        let codex=[#"{"type":"session_meta","payload":{"id":"private-session","cwd":"/private/Test"}}"#]+days.map { day in
            #"{"type":"token_usage_record","timestamp":"2025-03-\#(day)T00:03:00Z","payload":{"response_id":"r\#(day)","model":"gpt-5.6","usage":{"input_tokens":10,"cached_input_tokens":2,"cache_write_input_tokens":0,"output_tokens":5}}}"#
        }
        let claude=days.map {day in
            #"{"type":"assistant","sessionId":"private-session","timestamp":"2025-03-\#(day)T00:01:00Z","message":{"role":"assistant","id":"m\#(day)","content":[{"type":"text","text":"MUST_NOT_EXPORT"}],"usage":{"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5,"iterations":[{"type":"advisor_message","input_tokens":4,"cache_read_input_tokens":2,"cache_creation_input_tokens":0,"output_tokens":1}]}}}"#
        }
        try file(".codex/sessions/rollout-test.jsonl",codex)
        try file(".claude/projects/test/claude.jsonl",claude+[claude[1].replacingOccurrences(of:"00:01:00",with:"00:02:00")])
        var readers=clients.map{Reading(tool:$0)}
        for (i,p) in [Provider.codex,.claude].enumerated() {
            let store=root.appendingPathComponent("history")
            let reader=Reader(p,home:root,storage:store)
            let result=try reader.read().reading
            precondition(result.events==(i==0 ? 2:4))
            precondition(result.rows.filter{$0.primaryCall==true}.count==2)
            precondition(result.rows.filter{$0.primaryCall==false}.count==(i==0 ? 0:2))
            let again=Reader(p,home:root,storage:store)
            let restored=try again.restore(now:Date())
            precondition(restored.rows.allSatisfy{$0.primaryCall==nil})
            readers[i]=try again.read(force:true).reading
            precondition(readers[i].rows.allSatisfy{$0.primaryCall != nil})
        }
        return Snapshot(readers,now:ISO8601DateFormatter().date(from:"2025-03-05T00:00:00Z")!)
    }
    // Reproducible on a clean machine, without copying any daily history.
    static func history(at now:Date, count:Int, tools:[Int] = [0,0,1],modelName:String="Sample",
                        sampleShare:Bool=false,singleProject:Bool=false) throws -> Snapshot {
        precondition(!tools.isEmpty && tools.allSatisfy { clients.indices.contains($0) })
        let decoder = JSONDecoder(), catalog = DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings = clients.map { Reading(tool:$0) }
        for index in 0..<count {
            let tool = tools[index % tools.count]
            // 4×189 + 76×147 + 21×146 = 14,994. Each row has 5 cache reads.
            let amount = sampleShare ? (index < 4 ? 189:index < 80 ? 147:146) : 100 + index % 99
            let session = sampleShare ? index / 4:index / 5
            let fields:[String:Any] = [
                "id":"sample-\(index)","provider":clients[tool],"scope":"synthetic",
                "project":singleProject ? "Single Project":"p\(sampleShare ? session % 17:index % 17)","session":"s\(session)",
                "date":now.timeIntervalSince1970 - Double(count-index)*60,
                "total":amount,"cached":5,"written":2,"output":11,"model":modelName
            ]
            let entry = try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields))
            readings[tool].files = 1
            readings[tool].rows.append(MeasureRow(entry,catalog))
            readings[tool].total += amount
        }
        return Snapshot(readings,now:now)
    }
    static func read(_ path:String, at now:Date) throws -> Snapshot {
        let data = try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:path))) as! [String:Any]
        let projects=data["projects"] as! [String], models=data["models"] as! [String], values=data["rows"] as! [[Int?]]
        var readings = clients.map{Reading(tool:$0)}
        let decoder = JSONDecoder(),catalog=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        for (id,v) in values.enumerated() {
            let i = v[1]!
            var rec:[String:Any] = ["id":String(id), "provider":clients[i],"scope":"demo","project":String(v[2]!),"session":v[4]! == 0 ? "—":String(v[4]!),"date":v[0]!,"total":v[5]!,"cached":v[6]!,"output":v[7]!,"written":v[8]!]
            let model = models[v[3]!]
            if model != "模型未知" {rec["model"] = model.replacingOccurrences(of:"（所选）",with:"")}
            let r=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:rec))
            readings[i].files=1
            readings[i].rows.append(MeasureRow(r,catalog))
            readings[i].total += v[5]!
        }
        var snap=Snapshot(readings,now:now)
        for (i,name) in projects.enumerated() {snapshotName(&snap,i,name)}
        return snap
    }
    static func snapshotName(_ s:inout Snapshot,_ i:Int,_ n:String) {s.names[String(i)] = n}

}
