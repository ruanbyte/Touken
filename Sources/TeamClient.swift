import AppKit
import Darwin

enum TeamPeriod:Equatable,Sendable {
    case automatic(Int)
    case history(from:String,until:String,resend:Bool)
}

enum TeamCommand:Sendable {
    case plan(PairSource,TeamPeriod),schedule(String)
    case status,setup(String),preview(PairSource),push(String),resolve(String,Bool),logout
}

struct TeamDay:Decodable,Sendable {
    let date:String,numbers:[String:Int]
}

struct TeamReply:Decodable,Sendable {
    var state:String
    var url:String?,enabled:Bool?,destination:String?,issuer:String?,mode:String?,lastSync:String?,result:String?,
        revocation:String?,retryAfter:String?,sent:Int?,uncertain:[String]?,days:[TeamDay]?,localSources:[String]?,
        incomplete:Bool?,confirm:String?,expires:String?,message:String?,authorization:String?,incompleteTools:[String]?,
        from:String?,until:String?,resend:Bool?,every:Int?,nextCheck:String?

    static func error(_ message:String)->Self {Self(state:"error",message:message)}
}

// A new process handles each operation. Only a preview seen in this sheet can
// authorize opening a browser. The helper rechecks the actual data and service.
final class TeamClient:Identifiable,@unchecked Sendable {
    private let setup:ClaudeSetup?
    private let openURL:@MainActor (URL)->Bool
    let tools:[String]
    private let lock=NSLock()
    private var current:Job?
    private struct Approval {
        let code:String,endpoint:String,destination:String,every:Int?,tools:[String]
    }
    private var approval:Approval?
    // The managed session needs its own process lifetime. Move (never copy)
    // the one-use consent from the sheet before starting the worker.
    func takeSchedule(_ code:String)->(client:TeamClient,interval:Int,destination:String)? {
        lock.withLock {
            guard let pin=approval,pin.code==code,let every=pin.every else {return nil}
            approval=nil
            let owner=TeamClient(setup:setup,tools:pin.tools,openURL:openURL)
            owner.approval=pin
            return (owner,every,pin.destination)
        }
    }
    init(setup:ClaudeSetup?,tools:[String],openURL:@escaping @MainActor (URL)->Bool = {NSWorkspace.shared.open($0)}) {
        self.setup=setup;self.tools=tools;self.openURL=openURL
    }

    private struct Request:Encodable {
        let action:String
        var url:String?,tools:[String]?,file:String?,confirm:String?,day:String?,received:Bool?
        var from:String?,until:String?,resend:Bool?,every:Int?

        func covers(_ reply:TeamReply)->Bool {
            guard reply.every==every,reply.resend==(resend ?? false),
                  let start=reply.from,let end=reply.until,start<end,
                  (from==nil || (from==start && until==end)),
                  let days=reply.days,days.count<=180,days.allSatisfy({start<=$0.date && $0.date<end}) else {return false}
            if let tools {
                guard let sources=reply.localSources,sources.sorted()==tools.sorted() else {return false}
            }
            return true
        }
    }

    // Only an immediate handoff may consume a preview. Stopping or changing
    // the selection also invalidates any unconsumed confirmation.
    private func detach()->(Job?,Approval?) {
        lock.withLock {
            defer {current=nil;approval=nil}
            return (current,approval)
        }
    }
    func run(_ command:TeamCommand)->AsyncStream<TeamReply> {
        let (prior,pin)=detach()
        prior?.cancel()
        let (stream,output)=AsyncStream<TeamReply>.makeStream()
        func fail(_ message:String)->AsyncStream<TeamReply> {
            output.yield(.error(message));output.finish();return stream
        }
        guard let setup else {return fail(L("无法加载团队同步组件，请重新打开应用。","Couldn’t load team sync. Reopen Touken."))}
        let request:Request
        switch command {
        case .status:request=Request(action:"status")
        case .logout:request=Request(action:"logout")
        case .resolve(let day,let received):request=Request(action:"resolve",day:day,received:received)
        case .setup(let raw):
            let address=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard let url=URL(string:address),Self.permitted(url),url.query==nil else {
                return fail(L("请输入团队提供的 HTTPS 地址，不含账号、参数或片段。","Enter your team’s HTTPS URL without credentials, query parameters, or a fragment."))
            }
            request=Request(action:"setup",url:address)
        case .preview(let source),.plan(let source,_):
            var preview=Request(action:"preview")
            switch source {
            case .tools(let ids):
                guard !ids.isEmpty,Set(ids).count==ids.count,Set(ids).isSubset(of:tools) else {
                    return fail(L("请重新选择可读取的工具。","Reselect tools that Touken can read."))
                }
                preview.tools=ids
            case .file(let url):
                guard url.isFileURL else {return fail(L("请选择本机的用量快照。","Choose a usage snapshot on this Mac."))}
                preview.file=url.path
            }
            if case .plan(_,let period)=command {
                switch period {
                case .automatic(let interval):
                    guard preview.tools != nil,[60,1440].contains(interval) else {return fail(L("定时同步仅支持本机工具，每小时或每天检查一次。","Scheduled sync checks local tools only, once an hour or once a day."))}
                    preview.every=interval
                case .history(let from,let until,let resend):
                    guard from<until else {return fail(L("请检查历史日期范围。","Check the date range."))}
                    preview.from=from;preview.until=until;preview.resend=resend
                }
            }
            request=preview
        case .push(let code),.schedule(let code):
            let recurring:Bool
            if case .schedule=command {recurring=true} else {recurring=false}
            guard pin?.code==code,(pin?.every != nil)==recurring else {return fail(L("请重新核对发送方式和内容。","Review the delivery method and data again."))}
            request=Request(action:recurring ? "schedule":"push",confirm:code)
        }
        guard let bytes=try? JSONEncoder().encode(request),bytes.count<4096 else {return fail(L("地址或路径过长，请检查后重试。","The URL or path is too long. Check it and try again."))}
        let job=Job(output:output)
        lock.withLock {current=job}
        output.onTermination={ [weak job] _ in job?.cancel() }
        DispatchQueue.global(qos:.userInitiated).async { [weak self,openURL] in
            job.run(setup,bytes,request,pin,openURL) { reply in
                guard let self,let code=reply.confirm,let endpoint=reply.authorization,let destination=reply.destination else {return}
                self.lock.withLock {
                    if self.current===job {self.approval=Approval(code:code,endpoint:endpoint,destination:destination,every:request.every,tools:request.tools ?? [])}
                }
            }
        }
        return stream
    }

    func stop(afterExit:(@MainActor ()->Void)?=nil) {
        let (job,_)=detach()
        job?.cancel()
        if let afterExit {
            (job?.exited ?? DispatchGroup()).notify(queue:.main) {Task { @MainActor in afterExit() }}
        }
    }
    deinit {stop()}

    private static func permitted(_ url:URL)->Bool {
        guard let host=url.host,!host.isEmpty,url.user==nil,url.password==nil,url.fragment==nil else {return false}
        #if CANDIDATE_TEST
        if host=="127.0.0.1",url.scheme=="http" {return true}
        #endif
        return url.scheme=="https"
    }

    static func loginURL(_ raw:String,endpoint:String)->URL? {
        guard let url=URL(string:raw),permitted(url),
              let query=url.query,raw==endpoint+"?"+query,
              let items=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems,
              items.contains(where:{$0.name=="response_type" && $0.value=="code"}),
              items.contains(where:{$0.name=="code_challenge_method" && $0.value=="S256"}) else {return nil}
        return url
    }

    private final class Job:@unchecked Sendable {
        let output:AsyncStream<TeamReply>.Continuation
        let process=Process(),input=Pipe(),pipe=Pipe()
        let lock=NSLock()
        let exited=DispatchGroup()
        var done=false,runningSchedule=false
        init(output:AsyncStream<TeamReply>.Continuation) {self.output=output;exited.enter()}
        func cancel() {finish(nil,abort:true)}
        func finish(_ reply:TeamReply?,abort:Bool=false) {
            let deliver=lock.withLock {
                if done {return false}
                done=true
                try? input.fileHandleForWriting.close()
                // The helper handles SIGTERM during sign-in and delivery so
                // it can close the callback server and revoke the session.
                if abort,process.isRunning {process.terminate()}
                return true
            }
            if deliver {
                if let reply {output.yield(reply)}
                output.finish()
            }
        }
        func run(_ setup:ClaudeSetup,_ data:Data,_ request:Request,_ pin:Approval?,
                 _ openURL:@escaping @MainActor (URL)->Bool,_ approve:(TeamReply)->Void) {
            let action=request.action
            defer {
                if process.processIdentifier>0 {process.waitUntilExit()}
                try? pipe.fileHandleForReading.close()
                exited.leave()
            }
            do {
                let folder=setup.resources.deletingLastPathComponent().appendingPathComponent("team")
                let scripts=["native","index","state","wire","oidc"].map{folder.appendingPathComponent($0+".mjs")}
                process.executableURL=try setup.checkedRuntime(scripts)
                process.arguments=[scripts[0].path]
                process.environment=["HOME":setup.home.path,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","TOUKEN_LANGUAGE":AppLanguage.active.rawValue]
                process.currentDirectoryURL=folder
                process.standardInput=input;process.standardOutput=pipe;process.standardError=FileHandle.nullDevice
                guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else {throw ClaudeSetup.State.invalid}
                try lock.withLock {
                    guard !done else {throw CancellationError()}
                    try process.run()
                    try input.fileHandleForWriting.write(contentsOf:data+Data([10]))
                }
                DispatchQueue.global().asyncAfter(deadline:.now()+(action=="push" || action=="schedule" ? 540:120)) { [weak self] in
                    guard let self,!self.lock.withLock({self.runningSchedule}) else {return}
                    self.finish(.error(L("操作超时，请查看接收记录后再试。","Timed out. Check delivery status before trying again.")),abort:true)
                }
                var pending=Data(),opened=false
                while true {
                    let chunk=pipe.fileHandleForReading.availableData
                    guard !chunk.isEmpty,pending.count+chunk.count<=131072 else {throw ClaudeSetup.State.invalid}
                    pending.append(chunk)
                    while let end=pending.firstIndex(of:10) {
                        let reply=try JSONDecoder().decode(TeamReply.self,from:pending[..<end])
                        pending.removeSubrange(...end)
                        switch (action,reply.state) {
                        case ("push","login"),("schedule","login"):
                            guard !opened,let endpoint=pin?.endpoint,let raw=reply.url,let url=TeamClient.loginURL(raw,endpoint:endpoint)
                                else {throw ClaudeSetup.State.invalid}
                            opened=true
                            let didOpen=DispatchQueue.main.sync {
                                !lock.withLock{done} && openURL(url)
                            }
                            guard didOpen else {
                                finish(.error(L("未能打开登录页。请检查默认浏览器后重新预览。","Couldn’t open the sign-in page. Check your default browser, then preview again.")),abort:true)
                                return
                            }
                            output.yield(TeamReply(state:"login"))
                            continue
                        case ("schedule","scheduled"):
                            guard opened,let interval=pin?.every,reply.every==interval,reply.mode=="schedule",
                                  reply.enabled==true,reply.uncertain?.isEmpty==true,reply.nextCheck != nil
                                else {throw ClaudeSetup.State.invalid}
                            lock.withLock {runningSchedule=true}
                            output.yield(reply)
                            continue
                        case ("preview","preview"):
                            guard request.covers(reply) else {throw ClaudeSetup.State.invalid}
                            if reply.confirm != nil {
                                guard reply.incomplete==false,(request.every != nil || reply.days?.isEmpty==false),
                                      reply.destination != nil,reply.issuer != nil,
                                      let raw=reply.authorization,let url=URL(string:raw),
                                      TeamClient.permitted(url),url.query==nil else {throw ClaudeSetup.State.invalid}
                                approve(reply)
                            }
                        case ("push","sent"):
                            guard opened,reply.uncertain?.isEmpty==true,reply.result=="delivered" else {throw ClaudeSetup.State.invalid}
                        case ("status","idle"),("status","status"),("setup","status"),("logout","status"),
                             ("resolve","status"),(_,"error"):break
                        default:throw ClaudeSetup.State.invalid
                        }
                        finish(reply)
                        return
                    }
                }
            } catch ClaudeSetup.State.runtime {
                finish(.error(L("团队同步需要官方签名的 Node.js 24。请安装后再试。","Team sync requires an officially signed build of Node.js 24. Install it and try again.")),abort:true)
            } catch {
                finish(.error(action=="push" || action=="schedule" ? L("未能确认发送结果，请先与管理员核对接收记录。","Couldn’t confirm delivery. Check with your team admin before retrying."):L("团队同步组件未能完成操作，请重新打开后再试。","Team sync couldn’t finish. Reopen Touken and try again.")),abort:true)
            }
        }
    }
}
