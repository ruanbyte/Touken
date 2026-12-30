import Foundation
import Darwin
import AppKit

/// The provider owns the browser, callback and credential storage. Launch only
/// in response to the user's sign-in action. Do not retain OAuth output.
enum LoginFlow {
    static func run(_ tool:SubscriptionTool, cli:URL) async throws {
        try await run(tool,cli:cli,trustedPath:cli.resolvingSymlinksInPath().path)
    }

    static func run(_ tool:SubscriptionTool, cli:URL, trustedPath:String,
                    timeout:Duration = .seconds(300)) async throws {
        try Task.checkCancellation()
        let target=cli.resolvingSymlinksInPath()
        guard target.path==trustedPath, tool.isSafe(cli),
              !tool.isGoogle || GoogleQuota.trusted(tool,target),
              cli.resolvingSymlinksInPath()==target else {throw OnlineIssue.unsafeCLI}
        let p=Process()
        p.executableURL=target
        p.arguments=tool == .grok ? ["login","--oauth"]:["login"]
        if tool.executable=="copilot" {p.arguments=["--disable-client-telemetry","--no-auto-update","login","--web-flow"]}
        p.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp",isDirectory:true)
        var env=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),
                 "PATH":CLIPaths.searchPath(for:cli),"LANG":"en_US.UTF-8"]
        if tool.isGoogle {env["AGY_CLI_DISABLE_AUTO_UPDATE"]="true"}
        if tool == .grok {
            let file=GrokOnline.authLocation(cli:cli)
            env["GROK_HOME"]=file.deletingLastPathComponent().path
        }
        p.environment=env
        p.standardInput=FileHandle.nullDevice
        p.standardOutput=FileHandle.nullDevice
        var notice=tool == .antigravity ? try RegionNotice():nil
        if let pipe=notice?.pipe {p.standardError=pipe}
        else {p.standardError=FileHandle.nullDevice}
        try Task.checkCancellation()
        do {try p.run()} catch {throw OnlineIssue.unavailable}
        let deadline=ContinuousClock.now.advanced(by:timeout)
        do {
            while p.isRunning {
                try Task.checkCancellation()
                try notice?.drain()
                guard ContinuousClock.now < deadline else {throw OnlineIssue.timeout}
                try await Task.sleep(for:.milliseconds(150))
            }
            try Task.checkCancellation()
            try notice?.drain()
        } catch {
            // Give the CLI a chance to close its callback listener, even if
            // the waiting task was cancelled. Never block the UI thread.
            await QuotaCommand.stop(p)
            throw error
        }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            throw OnlineIssue.signedOut
        }
    }

    // Match only the known agy rejection while draining stderr. Keep just
    // a prefix length between reads, never an authorization URL or browser code.
    private struct RegionNotice {
        let pipe=Pipe()
        private static let phrase=Array("not currently available in your location".utf8)
        private var prefix=0

        init() throws {
            let fd=pipe.fileHandleForReading.fileDescriptor
            let flags=fcntl(fd,F_GETFL)
            guard flags != -1,fcntl(fd,F_SETFL,flags | O_NONBLOCK) != -1 else {
                throw OnlineIssue.unavailable
            }
        }
        mutating func drain() throws {
            let fd=pipe.fileHandleForReading.fileDescriptor
            var buffer=[UInt8](repeating:0,count:8192)
            // Bound each poll. A helper inheriting stderr must not block cancellation.
            for _ in 0..<32 {
                let n=Darwin.read(fd,&buffer,buffer.count)
                guard n>0 else {return}
                for byte in buffer.prefix(n) {
                    prefix = byte == Self.phrase[prefix] ? prefix+1 : (byte == Self.phrase[0] ? 1:0)
                    if prefix == Self.phrase.count {throw OnlineIssue.regionRestricted}
                }
            }
        }
    }
}
