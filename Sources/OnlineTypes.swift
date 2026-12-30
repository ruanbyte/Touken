import Foundation

struct OnlineWindow: Sendable, Equatable {
    static let validity:TimeInterval=300
    // Provider identifiers survive changes to translated labels and optional
    // period metadata. A duration alone cannot distinguish Copilot categories.
    enum Meter: Hashable, Sendable {
        case codex(Int), copilot(String)
        case credit, onDemand, monthly
        case named(String,Int)
        var identifier:String {
            switch self {
            case .codex(let minutes):return "limit-\(minutes)"
            case .copilot(let category):return "category-"+category
            case .credit:return "credits"
            case .onDemand:return "onDemand"
            case .monthly:return "monthly"
            case .named(let label,let minutes):return "named-\(minutes)-"+label
            }
        }
    }
    let label: String
    let remaining: Double
    let reset: Date?
    let minutes: Int
    let meter:Meter
    init(label:String,remaining:Double,reset:Date?,minutes:Int,meter:Meter?=nil) {
        self.label=label;self.remaining=remaining;self.reset=reset;self.minutes=minutes
        self.meter=meter ?? .named(label,minutes)
    }
    func current(observed:Date,at date:Date)->Bool {
        observed<=date && date.timeIntervalSince(observed)<Self.validity &&
        remaining.isFinite && (0...1).contains(remaining) && (reset.map{$0>date} ?? true)
    }
}
struct OnlineReport: Sendable, Equatable {
    let plan: String?
    let identity: String?
    let windows: [OnlineWindow]
    let observed: Date
}
enum OnlineIssue: Error, Sendable, Equatable {
    case regionRestricted, missingCLI, unsafeCLI, signedOut, expired, denied, noPlan, noQuota
    // A rejected CLI command tells us nothing about the account's sign-in method.
    case unsupportedCLI, unsupported, missingWindowDuration
    case rateLimited, offline, timeout, malformed, changedAccount, unavailable, grokRenewalFailed, grokReconnect, grokShell

    // Codex and Copilot wrap HTTP failures in JSON-RPC errors. A port
    // number or an expired certificate does not identify an expired login.
    static func rpc(code:Int?,message:String)->Self {
        switch code {
        case -32601,-32602:return .unsupportedCLI
        case 401:return .expired
        case 403:return .denied
        case 429:return .rateLimited
        default:break
        }
        let text=message.lowercased()
        func status(_ n:Int)->Bool {
            text.range(of:#"(?:^|\bhttp(?:/\d(?:\.\d)?)?\s+|\bstatus(?: code)?[:=]?\s*)\#(n)\b"#,
                       options:.regularExpression) != nil
        }
        if status(429) || text.contains("rate limit") || text.contains("too many requests") {return .rateLimited}
        if status(403) || text.contains("forbidden") {return .denied}
        if status(401) || text.range(of:#"\b(?:token|session|login|credentials?) (?:has |have |is )?expired\b|\bexpired (?:token|session|credentials?)\b"#,options:.regularExpression) != nil {return .expired}
        if ["not authenticated","not logged in","not signed in"].contains(where:text.contains) {return .signedOut}
        if text.contains("timeout") || text.contains("timed out") {return .timeout}
        if ["network","dns","connect","offline","error sending request"].contains(where:text.contains) {return .offline}
        return .unavailable
    }
}

// Discovery never evaluates shell profiles or runs package managers.
enum CLIPaths {
    static func bins(home:URL = FileManager.default.homeDirectoryForCurrentUser,system:Bool=true)->[URL] {
        let paths=[".local/bin",".bun/bin",".npm-global/bin","Library/pnpm",".volta/bin",".nvm/current/bin"]
        let nvm=home.appendingPathComponent(".nvm/versions/node")
        let versions=((try? FileManager.default.contentsOfDirectory(atPath:nvm.path)) ?? [])
            .filter{$0.wholeMatch(of:#/v[0-9]+(?:\.[0-9]+){2}/#) != nil}
            .sorted{$0.compare($1,options:.numeric) == .orderedDescending}
        return paths.map{home.appendingPathComponent($0)} +
            (system ? ["/opt/homebrew/bin","/usr/local/bin"].map{URL(fileURLWithPath:$0)}:[]) +
            versions.prefix(8).map{nvm.appendingPathComponent($0+"/bin")}
    }
    static func searchPath(for cli:URL)->String {
        let dir=cli.deletingLastPathComponent().path
        let standard=["/usr/bin","/bin","/usr/sbin","/sbin"]
        var paths=bins().map(\.path).filter{!$0.contains(":")}
        if paths.contains(dir) {paths.removeAll{$0==dir};paths.insert(dir,at:0)}
        return (standard+paths).joined(separator:":")
    }
    static func safe(_ url:URL)->Bool {
        let target=url.resolvingSymlinksInPath()
        guard url.isFileURL,url.path.hasPrefix("/"),!url.path.contains(":"),
              !url.path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              !target.path.hasPrefix("/private/tmp/"),!target.path.hasPrefix("/Volumes/"),
              FileManager.default.isExecutableFile(atPath:target.path) else {return false}
        var st=stat()
        guard lstat(target.path,&st)==0,st.st_mode & S_IFMT == S_IFREG,
              st.st_uid==getuid() || st.st_uid==0,st.st_mode & 0o022==0 else {return false}
        return true
    }
}

// The caller validates the executable and supplies a minimal environment.
// Drain both streams concurrently. No login output goes to disk or logs.
struct QuotaCommand:Sendable {
    let output:Data
    let error:Data
    let exit:Int32

    static func run(_ target:URL,arguments:[String],environment:[String:String],limit:Int,timeout:Duration) async throws -> Self {
        let p=Process(),out=Pipe(),err=Pipe()
        p.executableURL=target
        p.arguments=arguments
        p.standardInput=FileHandle.nullDevice
        p.standardOutput=out;p.standardError=err
        p.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp",isDirectory:true)
        p.environment=environment
        let pipes=[out,err].map(\.fileHandleForReading)
        for input in pipes {
            let fd=input.fileDescriptor
            guard fcntl(fd,F_SETFL,O_NONBLOCK)==0 else {throw OnlineIssue.unavailable}
        }
        try Task.checkCancellation()
        do {try p.run()} catch {throw OnlineIssue.unavailable}
        defer {for input in pipes {try? input.close()}}
        do {
            return try await collect(p,pipes:pipes,limit:limit,timeout:timeout)
        } catch {
            await stop(p)
            throw error
        }
    }

    // Stop only our own short-lived CLI. Cleanup must still run after
    // cancellation, including for tools that ignore SIGTERM.
    static func stop(_ p:Process) async {
        await Task.detached {
            guard p.isRunning else {return}
            p.terminate()
            for _ in 0..<8 where p.isRunning {try? await Task.sleep(for:.milliseconds(50))}
            if p.isRunning {
                _=Darwin.kill(p.processIdentifier,SIGKILL)
                for _ in 0..<10 where p.isRunning {try? await Task.sleep(for:.milliseconds(50))}
            }
        }.value
    }

    private static func collect(_ p:Process,pipes:[FileHandle],limit:Int,timeout:Duration) async throws ->Self {
        var streams=[Data(),Data()],buf=[UInt8](repeating:0,count:8192)
        let end=ContinuousClock.now.advanced(by:timeout)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now<end else {throw OnlineIssue.timeout}
            var received=false,closed=0
            for i in pipes.indices {
                let n=Darwin.read(pipes[i].fileDescriptor,&buf,buf.count)
                if n>0 {
                    guard streams[i].count+n<=limit else {throw OnlineIssue.malformed}
                    streams[i].append(buf,count:n)
                    received=true
                } else if n==0 {closed+=1}
                else if errno != EAGAIN && errno != EINTR {throw OnlineIssue.unavailable}
            }
            if !p.isRunning && closed==pipes.count {break}
            if !received {try await Task.sleep(for:.milliseconds(45))}
        }
        guard p.terminationReason == .exit else {throw OnlineIssue.unavailable}
        return Self(output:streams[0],error:streams[1],exit:p.terminationStatus)
    }
}
