import AppKit
import Observation

// Interactive providers own all input and output. Only a fixed completion code
// is handed back. Never inspect the Terminal window or the user's login files.
enum GuidedTool:Int,CaseIterable {
    case claude=1,legacy=3,openCode=5,cline=7,kilo=8
    var names:[String] {
        switch self {
        case .claude:return ["claude"]
        case .legacy:return ["gemini"]
        case .openCode:return ["opencode"]
        case .cline:return ["cline"]
        case .kilo:return ["kilo","kilocode"]
        }
    }
    var arguments:[String] {
        switch self {
        case .claude:return ["auth","login"]
        case .legacy:return []
        case .openCode:return ["auth","login"]
        case .cline:return ["auth"]
        case .kilo:return ["account","login"]
        }
    }
    var statusArguments:[String]? {
        switch self {
        case .claude:return ["auth","status","--json"]
        case .kilo:return ["account","status"]
        default:return nil
        }
    }
    func paths(home:URL=FileManager.default.homeDirectoryForCurrentUser,system:Bool=true)->[URL] {
        var bins=CLIPaths.bins(home:home,system:system)
        if self == .claude {bins.append(home.appendingPathComponent(".claude/local"))}
        if self == .openCode {bins.append(home.appendingPathComponent(".opencode/bin"))}
        return bins.flatMap{dir in names.map{dir.appendingPathComponent($0)}}
    }
    func script(cli:URL,folder:URL,checkOnly:Bool=false,launcher:URL?=nil)->String {
        func quote(_ s:String)->String {"'"+s.replacingOccurrences(of:"'",with:"'\\''")+"'"}
        func command(_ args:[String])->String {([cli.path]+args).map(quote).joined(separator:" ")}
        let login=command(arguments)
        let action:String
        if let status=statusArguments {
            // Exit success only means the command ran. Stream directly to
            // plutil and keep only a strictly typed boolean in the shell.
            // A text-only response cannot establish a verified account.
            let check="""
            setopt PIPE_FAIL
            check_status() {
              local answer
              answer=$(\(command(status)) 2>/dev/null | /usr/bin/plutil -extract loggedIn raw -expect bool - 2>/dev/null) || return 1
              [[ "$answer" == true ]]
            }
            """
            if checkOnly {
                action=check+"\nif check_status; then result=verified; fi"
            } else {
                let fallback=self == .kilo ? "else result=finished; ":""
                action=check+"\nif check_status; then result=verified\nelif "+login+"; then\n  if check_status; then result=verified; "+fallback+"fi\nfi"
            }
        } else if checkOnly {
            action="false"
        } else {
            action="if "+login+"; then result=finished; fi"
        }
        return """
        #!/bin/zsh -f
        umask 077
        cd \(quote(folder.path)) || exit 1
        export PATH=\(quote(CLIPaths.searchPath(for:launcher ?? cli)))
        export NO_UPDATE_NOTIFIER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 KILO_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_AUTOUPDATE=1 CLINE_NO_AUTO_UPDATE=1
        result=failed
        \(action)
        print -r -- "$result" > \(quote(folder.appendingPathComponent("result").path))
        print -r -- \(quote(L("请返回 Touken 查看登录状态。","Return to Touken to check your sign-in status.")))
        """
    }
}

@Observable final class GuidedSignIn {
    enum State:Equatable {
        case waiting,checking,verified,finished,failed,checkFailed,timeout,cancelled
        var label:String {
            switch self {
            case .waiting:return L("请在终端中完成登录。","Finish signing in through Terminal.")
            case .checking:return L("正在检查登录状态，不会发起授权。","Checking your sign-in without requesting access.")
            case .checkFailed:return L("无法确认登录状态。请重试或在终端登录。","Couldn’t verify sign-in. Try again or sign in through Terminal.")
            case .verified:return L("上次检查已确认登录。","Signed in at the last check.")
            case .finished:return L("终端操作已结束。请在工具中确认是否登录。","Terminal session ended. Check your sign-in in the tool.")
            case .failed:return L("登录未完成。请检查终端提示或重新检测工具。","Sign-in didn’t finish. Check Terminal for instructions or click Find Tools.")
            case .timeout:return L("等待超时。请在工具中确认是否登录。","Timed out. Check your sign-in in the tool.")
            case .cancelled:return L("已停止等待。重试前，请先结束终端里的登录操作。","Touken stopped waiting. Finish signing in through Terminal before retrying.")
            }
        }
    }
    private(set) var states=[GuidedTool:State]()
    private(set) var verifiedAt=[GuidedTool:Date]()
    @ObservationIgnored private var verifiedTarget=[GuidedTool:URL]()
    func displayedState(_ tool:GuidedTool,cli:URL?)->State? {
        let state=states[tool]
        if state == .verified {
            guard let cli,cli.resolvingSymlinksInPath()==verifiedTarget[tool] else {return nil}
        }
        return state
    }
    @ObservationIgnored private var tasks=[GuidedTool:Task<Void,Never>]()
    typealias Launch = @MainActor (URL) async throws -> Void
    @MainActor static func terminal(_ file:URL) async throws {
        let config=NSWorkspace.OpenConfiguration()
        _=try await NSWorkspace.shared.open([file],withApplicationAt:URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app"),configuration:config)
    }
    @MainActor func start(_ tool:GuidedTool,cli:URL,confirmed:URL,checkOnly:Bool=false,launch:Launch?=nil,
                          onFinish:@escaping @MainActor ()->Void) {
        guard tasks[tool]==nil else {return}
        let failure:State=checkOnly ? .checkFailed:.failed
        verifiedAt[tool]=nil;verifiedTarget[tool]=nil
        guard tool.names.contains(cli.lastPathComponent),CLIPaths.safe(cli),
              !checkOnly || tool.statusArguments != nil,
              cli.resolvingSymlinksInPath()==confirmed else {states[tool]=failure;return}
        states[tool]=checkOnly ? .checking:.waiting
        tasks[tool]=Task { @MainActor [weak self] in
            let fm=FileManager.default
            let folder=fm.temporaryDirectory.appendingPathComponent("TokenPreview-"+UUID().uuidString)
            defer {if !Task.isCancelled {self?.tasks[tool]=nil}}
            do {
                try Task.checkCancellation()
                try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                defer {try? fm.removeItem(at:folder)}
                let file=folder.appendingPathComponent("Connect-"+tool.names[0]+".command")
                guard CLIPaths.safe(cli),cli.resolvingSymlinksInPath()==confirmed else {throw OnlineIssue.unsafeCLI}
                try tool.script(cli:confirmed,folder:folder,checkOnly:checkOnly,launcher:cli).write(to:file,atomically:true,encoding:.utf8)
                try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
                try await (launch ?? Self.terminal)(file)
                let result=folder.appendingPathComponent("result")
                for _ in 0..<600 {
                    try Task.checkCancellation()
                    if let data=try? Data(contentsOf:result),!data.isEmpty {
                        guard CLIPaths.safe(cli),cli.resolvingSymlinksInPath()==confirmed else {throw OnlineIssue.unsafeCLI}
                        switch String(decoding:data,as:UTF8.self) {
                        case "verified\n" where tool.statusArguments != nil:
                            self?.verifiedTarget[tool]=confirmed
                            self?.verifiedAt[tool]=Date()
                            self?.states[tool] = .verified
                        case "finished\n" where !checkOnly && (tool.statusArguments == nil || tool == .kilo):self?.states[tool] = .finished
                        default:self?.states[tool]=failure;return
                        }
                        onFinish()
                        return
                    }
                    try await Task.sleep(for:.milliseconds(500))
                }
                self?.states[tool] = checkOnly ? .checkFailed:.timeout
            } catch {if !Task.isCancelled {self?.states[tool]=failure}}
        }
    }
    @MainActor func stop(_ tool:GuidedTool) {
        tasks.removeValue(forKey:tool)?.cancel()
        verifiedAt[tool]=nil;verifiedTarget[tool]=nil
        states[tool]=nil
    }
    @MainActor func cancel(_ tool:GuidedTool) {
        stop(tool)
        states[tool] = .cancelled
    }
    @MainActor func stopIfIdle(_ tool:GuidedTool) {
        if tasks[tool]==nil {states[tool]=nil;verifiedAt[tool]=nil;verifiedTarget[tool]=nil}
    }
    @MainActor func stopAll() {for tool in GuidedTool.allCases {stop(tool)}}
}
