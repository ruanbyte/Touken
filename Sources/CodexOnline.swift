import Foundation
import CryptoKit
import Darwin

/// The CLI owns login. We only ask its local stdio server for read-only
/// account metadata. No model calls, token refresh requests, or auth files.
enum CodexOnline {
    static func fetch(cli:URL) async throws -> OnlineReport {
        let job = Task.detached(priority:.utility) { try read(cli:cli,timeout:18) }
        return try await withTaskCancellationHandler(operation:{ try await job.value },
                                                     onCancel:{ job.cancel() })
    }

    private struct AccountReply:Decodable,Equatable {
        struct Account:Decodable,Equatable {
            let type:String
            let planType, email, workspaceName:String?
        }
        let account:Account?
        let userId:String?
    }
    private struct LimitsReply:Decodable {
        struct Window:Decodable {
            let usedPercent:Int
            let windowDurationMins:Int?
            let resetsAt:Int?
        }
        struct Bucket:Decodable {
            let limitId,planType,rateLimitReachedType:String?
            let spendControlReached:Bool?
            let primary,secondary:Window?
        }
        let accountId:String?
        let ordinaryUsageAllowed:Bool?
        let rateLimits:Bucket?
        let rateLimitsByLimitId:[String:Bucket]?
    }

    private static let plans = [
        "free":"Free","go":"Go","plus":"Plus","pro":"Pro","prolite":"Pro Lite","promax":"Pro Max",
        "team":"Team","business":"Business","enterprise":"Enterprise","edu":"Edu",
        "edu_plus":"Edu Plus","edu_pro":"Edu Pro","self_serve_business_prolite":"Business Pro Lite",
        "self_serve_business_usage_based":"Business","enterprise_cbp_usage_based":"Enterprise"
    ]
    private static func report(_ account:AccountReply, _ limits:LimitsReply, now:Date) throws -> OnlineReport {
        // Additional buckets are for other metered products, not the user's Codex allowance.
        let bucket:LimitsReply.Bucket
        if let codex=limits.rateLimitsByLimitId?["codex"] {
            bucket=codex
        } else if let single=limits.rateLimits,
                  single.limitId=="codex" || (single.limitId==nil && (limits.rateLimitsByLimitId?.isEmpty ?? true)) {
            bucket=single
        } else {throw OnlineIssue.noQuota}
        guard bucket.limitId == nil || bucket.limitId=="codex" else {throw OnlineIssue.malformed}
        let reached=bucket.rateLimitReachedType
        guard bucket.spendControlReached != true, reached==nil || reached=="rate_limit_reached"
        else {throw OnlineIssue.denied}
        var windows=[OnlineWindow]()
        for w in [bucket.primary,bucket.secondary].compactMap({$0}) {
            guard let minutes=w.windowDurationMins else {throw OnlineIssue.missingWindowDuration}
            guard (1...525_600).contains(minutes),(0...100).contains(w.usedPercent),
                  !windows.contains(where:{$0.minutes==minutes}) else {throw OnlineIssue.malformed}
            let reset=w.resetsAt.map {Date(timeIntervalSince1970:Double($0))}
            if let reset {
                guard reset>now else {continue}
                guard reset.timeIntervalSince(now)<=Double(minutes*60+120) else {throw OnlineIssue.malformed}
            }
            let label=minutes==10_080 ? L("周额度","Weekly quota") : minutes==300 ? L("5 小时额度","5-hour quota") :
                minutes%1440==0 ? L("\(minutes/1440) 天额度","\(minutes/1440)-day quota") :
                minutes%60==0 ? L("\(minutes/60) 小时额度","\(minutes/60)-hour quota") : L("\(minutes) 分钟额度","\(minutes)-minute quota")
            windows.append(OnlineWindow(label:label,remaining:Double(100-w.usedPercent)/100,
                                        reset:reset,minutes:minutes,meter:.codex(minutes)))
        }
        guard !windows.isEmpty else {throw OnlineIssue.noQuota}
        if (limits.ordinaryUsageAllowed==false || reached != nil) && !windows.contains(where:{$0.remaining==0}) {
            throw OnlineIssue.denied
        }
        let plan=(bucket.planType ?? account.account?.planType).flatMap {plans[$0]}.map{"ChatGPT "+$0}
        var identity:String?
        if let user=account.userId ?? account.account?.email,!user.isEmpty,
           let org=limits.accountId,!org.isEmpty {
            // Keep a one-way account/workspace binding only. Never log the reply or user identifier.
            let input="codex|\(user.utf8.count)|\(user)|\(org)"
            identity=Data(SHA256.hash(data:Data(input.utf8))).base64EncodedString()
        }
        return OnlineReport(plan:plan,identity:identity,windows:windows,observed:now)
    }

    private static func classify(_ error:[String:Any])->OnlineIssue {
        .rpc(code:error["code"] as? Int,message:error["message"] as? String ?? "")
    }

    // Run on a worker, never waiting on the main thread. Launch the selected
    // executable directly, with no shell, API key environment or project cwd.
    static func read(cli:URL,timeout:TimeInterval) throws -> OnlineReport {
        try Task.checkCancellation()
        guard cli.isFileURL,FileManager.default.isExecutableFile(atPath:cli.path) else {throw OnlineIssue.missingCLI}
        let p=Process(), input=Pipe(), output=Pipe()
        p.executableURL=cli.resolvingSymlinksInPath()
        p.arguments=["app-server"]
        p.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp",isDirectory:true)
        p.environment=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),
                       "PATH":CLIPaths.searchPath(for:cli),"LANG":"en_US.UTF-8"]
        p.standardInput=input
        p.standardOutput=output
        p.standardError=FileHandle.nullDevice
        let finished=DispatchSemaphore(value:0)
        p.terminationHandler={_ in finished.signal()}
        let end=ProcessInfo.processInfo.systemUptime+timeout
        do {try p.run()} catch {throw OnlineIssue.unavailable}
        let writer=input.fileHandleForWriting, reader=output.fileHandleForReading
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
        var buffer=Data(), bytes=[UInt8](repeating:0,count:8192), remaining=2*1024*1024
        func line() throws -> Data {
            while true {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < end else {throw OnlineIssue.timeout}
                if let i=buffer.firstIndex(of:10) {
                    let result=Data(buffer[..<i])
                    buffer.removeSubrange(...i)
                    return result
                }
                var fd=pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
                let n=poll(&fd,1,100)
                if n==0 || (n<0 && errno==EINTR) {continue}
                guard n>0 else {throw OnlineIssue.unavailable}
                let count=Darwin.read(fd.fd,&bytes,bytes.count)
                if count<0 && errno==EINTR {continue}
                guard count>0 else {throw OnlineIssue.unavailable}
                remaining-=count
                guard remaining>=0 else {throw OnlineIssue.malformed}
                buffer.append(contentsOf:bytes.prefix(count))
            }
        }
        func send(_ id:Int?,_ method:String,_ params:[String:Any]) throws {
            try Task.checkCancellation()
            var doc:[String:Any]=["method":method,"params":params]
            if let id {doc["id"]=id}
            do {try writer.write(contentsOf:JSONSerialization.data(withJSONObject:doc)+Data([10]))}
            catch {throw OnlineIssue.unavailable}
        }
        func call<T:Decodable>(_ id:Int,_ method:String,_ params:[String:Any]) throws -> T {
            try send(id,method,params)
            while true {
                let data=try line()
                guard let doc=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw OnlineIssue.malformed}
                if doc["method"] != nil {continue}
                guard doc["id"] as? Int==id else {throw OnlineIssue.malformed}
                if let error=doc["error"] as? [String:Any] {throw classify(error)}
                guard let result=doc["result"] as? [String:Any],
                      let value=try? JSONDecoder().decode(T.self,from:JSONSerialization.data(withJSONObject:result))
                else {throw OnlineIssue.malformed}
                return value
            }
        }
        struct Initialized:Decodable {}
        let _:Initialized=try call(1,"initialize",["clientInfo":["name":"token_preview","version":"0.159.0"]])
        try send(nil,"initialized",[:])
        let user:AccountReply=try call(2,"account/read",["refreshToken":false])
        guard let account=user.account else {throw OnlineIssue.signedOut}
        guard account.type=="chatgpt" else {throw account.type=="apiKey" ? OnlineIssue.noPlan : .unsupported}
        let limits:LimitsReply=try call(3,"account/rateLimits/read",["excludeResetCreditDetails":true])
        let confirm:AccountReply=try call(4,"account/read",["refreshToken":false])
        guard confirm==user else {throw OnlineIssue.changedAccount}
        return try report(user,limits,now:Date())
    }
}
