import Foundation
import CryptoKit
import Darwin

/// Read-only stdio RPC. The CLI resolves the active account; no tokens,
/// model sessions, prompts, login commands or local credential files here.
enum CopilotOnline {
    static func fetch(cli:URL) async throws -> OnlineReport {
        let task=Task.detached(priority:.utility) {try read(cli:cli,timeout:18)}
        return try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
    }

    private struct Auth:Decodable,Equatable {
        let isAuthenticated:Bool
        let host,login,copilotPlan:String?
        var binding:String? {
            guard let login,!login.isEmpty else {return nil}
            let source="copilot|\((host ?? "").lowercased())|\(login.lowercased())"
            return Data(SHA256.hash(data:Data(source.utf8))).base64EncodedString()
        }
    }
    private struct Quota:Decodable {
        struct Snapshot:Decodable {
            let isUnlimitedEntitlement:Bool
            let entitlementRequests:Double
            let remainingPercentage:Double?
            let resetDate:String?
        }
        let quotaSnapshots:[String:Snapshot]
    }
    private struct Reply<T:Decodable>:Decodable {
        struct Failure:Decodable {
            let code:Int
            let message:String
            var issue:OnlineIssue {.rpc(code:code,message:message)}
        }
        let jsonrpc:String
        let id:Int?
        let method:String?
        let result:T?
        let error:Failure?
    }

    // account.getQuota reports per-category entitlements. Do not infer
    // session or weekly limits from the monthly quota, or from local usage.
    private static func report(_ auth:Auth,_ quota:Quota,now:Date) throws ->OnlineReport {
        let labels=[("premium_interactions",L("高级请求","Premium requests")),("chat",L("聊天","Chat")),("completions",L("代码补全","Completions"))]
        var windows=[OnlineWindow]()
        let iso=ISO8601DateFormatter(),fractional=ISO8601DateFormatter()
        fractional.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        for (key,label) in labels {
            guard let q=quota.quotaSnapshots[key],!q.isUnlimitedEntitlement,
                  q.entitlementRequests>0,let left=q.remainingPercentage else {continue}
            guard (0...100).contains(left) else {throw OnlineIssue.malformed}
            var reset:Date?
            if let raw=q.resetDate {
                guard let date=iso.date(from:raw) ?? fractional.date(from:raw) else {throw OnlineIssue.malformed}
                guard date>now else {continue}
                reset=date
            }
            windows.append(OnlineWindow(label:label,remaining:left/100,reset:reset,minutes:0,meter:.copilot(key)))
        }
        guard !windows.isEmpty else {throw OnlineIssue.noQuota}
        let plans=["individual_pro":"Pro","individual_pro_plus":"Pro+","business":"Business","enterprise":"Enterprise","free":"Free"]
        let plan=auth.copilotPlan.flatMap{plans[$0]}.map{"Copilot "+$0}
        return OnlineReport(plan:plan,identity:auth.binding,windows:windows,observed:now)
    }

    static func read(cli:URL,timeout:TimeInterval) throws ->OnlineReport {
        try Task.checkCancellation()
        guard cli.isFileURL,FileManager.default.isExecutableFile(atPath:cli.path) else {throw OnlineIssue.missingCLI}
        let p=Process(),input=Pipe(),output=Pipe()
        p.executableURL=cli
        p.arguments=["--headless","--no-auto-update","--stdio","--disable-client-telemetry"]
        p.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp",isDirectory:true)
        p.environment=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),"LANG":"en_US.UTF-8",
                       "PATH":CLIPaths.searchPath(for:cli),"GH_PROMPT_DISABLED":"1","GIT_TERMINAL_PROMPT":"0"]
        p.standardInput=input;p.standardOutput=output;p.standardError=FileHandle.nullDevice
        let finished=DispatchSemaphore(value:0)
        p.terminationHandler={_ in finished.signal()}
        let end=ProcessInfo.processInfo.systemUptime+timeout
        do {try p.run()} catch {throw OnlineIssue.unavailable}
        let writer=input.fileHandleForWriting,reader=output.fileHandleForReading
        defer {
            try? writer.close()
            if finished.wait(timeout:.now()+0.2) == .timedOut && p.isRunning {
                p.terminate()
                if finished.wait(timeout:.now()+0.3) == .timedOut && p.isRunning {
                    _=Darwin.kill(p.processIdentifier,SIGKILL)
                    _=finished.wait(timeout:.now()+0.5)
                }
            }
            try? reader.close()
        }
        guard fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else {throw OnlineIssue.unavailable}
        let maxBytes=512*1024,separator=Data("\r\n\r\n".utf8)
        var buffer=Data(),bytes=[UInt8](repeating:0,count:8192),remaining=maxBytes
        func receive() throws {
            while true {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime<end else {throw OnlineIssue.timeout}
                var fd=pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
                let n=poll(&fd,1,80)
                if n==0 || (n<0 && errno==EINTR) {continue}
                guard n>0 else {throw OnlineIssue.unavailable}
                let count=Darwin.read(fd.fd,&bytes,bytes.count)
                if count<0 && errno==EINTR {continue}
                guard count>0 else {throw OnlineIssue.unavailable}
                remaining-=count
                guard remaining>=0 else {throw OnlineIssue.malformed}
                buffer.append(contentsOf:bytes.prefix(count))
                return
            }
        }
        func frame() throws ->Data {
            while buffer.range(of:separator)==nil {
                guard buffer.count<4096 else {throw OnlineIssue.malformed}
                try receive()
            }
            guard let header=buffer.range(of:separator),header.lowerBound-buffer.startIndex<=4096,
                  let raw=String(data:buffer[..<header.lowerBound],encoding:.ascii) else {throw OnlineIssue.malformed}
            let lengths=raw.lowercased().components(separatedBy:"\r\n").filter{$0.hasPrefix("content-length:")}
            guard lengths.count==1,let count=Int(lengths[0].dropFirst(15).trimmingCharacters(in:.whitespaces)),
                  (1...maxBytes).contains(count) else {throw OnlineIssue.malformed}
            buffer.removeSubrange(..<header.upperBound)
            while buffer.count<count {try receive()}
            let body=Data(buffer.prefix(count))
            buffer.removeFirst(count)
            return body
        }
        func call<T:Decodable>(_ id:Int,_ method:String) throws ->T {
            try Task.checkCancellation()
            let request=Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{}}"#.utf8)
            do {try writer.write(contentsOf:Data("Content-Length: \(request.count)\r\n\r\n".utf8)+request)}
            catch {throw OnlineIssue.unavailable}
            for _ in 0..<64 {
                try Task.checkCancellation()
                let body=try frame()
                guard let reply=try? JSONDecoder().decode(Reply<T>.self,from:body),reply.jsonrpc=="2.0" else {throw OnlineIssue.malformed}
                if reply.method != nil && reply.id==nil {continue}
                guard reply.id==id,reply.method==nil else {throw OnlineIssue.malformed}
                if let error=reply.error {throw error.issue}
                guard let result=reply.result else {throw OnlineIssue.malformed}
                return result
            }
            throw OnlineIssue.malformed
        }
        let auth:Auth=try call(1,"auth.getStatus")
        guard auth.isAuthenticated else {throw OnlineIssue.signedOut}
        let quota:Quota=try call(2,"account.getQuota")
        let confirm:Auth=try call(3,"auth.getStatus")
        guard confirm==auth else {throw OnlineIssue.changedAccount}
        return try report(auth,quota,now:Date())
    }
}
