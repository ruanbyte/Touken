// Grok Build protocol and billing rules adapted from CodeBurn (MIT, © 2026 AgentSeal).
// Only Grok itself may renew a session. No copies of credentials or redirects.
import Foundation
import Darwin
import CryptoKit
import Security

enum GrokOnline {
    // Unified Grok owns its login, refresh token and billing transport.
    // Never run a prompt, provide a session ID, or inspect a legacy login.
    enum Command:Sendable {
        case version, account, about, usage
        var arguments:[String] {
            switch self {
            case .version:return ["--version"]
            case .account:return ["whoami","--format","json"]
            case .about:return ["about","--json"]
            case .usage:return ["usage","--json"]
            }
        }
    }
    typealias Run = @Sendable (Command) async throws ->QuotaCommand

    // AccountCenter has authenticated the resolved vendor binary. Do not
    // re-resolve a mutable link as the executable between account checks.
    static func runner(cli:URL,target:URL)->Run {
        var file=stat()
        guard lstat(target.path,&file)==0 else {return {_ in throw OnlineIssue.missingCLI}}
        let inode=file.st_ino, device=file.st_dev, change=file.st_ctimespec
        let environment=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),
                         "GROK_HOME":authLocation(cli:cli).deletingLastPathComponent().path,
                         "PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8",
                         "NO_COLOR":"1","BROWSER":"/usr/bin/false","CI":"1"]
        return { command in
            var current=stat()
            guard cli.resolvingSymlinksInPath()==target,CLIPaths.safe(target),
                  lstat(target.path,&current)==0,current.st_dev==device,current.st_ino==inode,
                  current.st_ctimespec.tv_sec==change.tv_sec,current.st_ctimespec.tv_nsec==change.tv_nsec,
                  target.resolvingSymlinksInPath()==target else {throw OnlineIssue.unsafeCLI}
            return try await QuotaCommand.run(target,arguments:command.arguments,environment:environment,
                                              limit:128*1024,timeout:.seconds(command == .version ? 4:18))
        }
    }

    static func unified(_ run:Run) async throws ->Bool {
        let result=try await run(.version)
        guard result.exit==0 else {throw OnlineIssue.unavailable}
        let version=String(decoding:result.output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        if version.range(of:#"(?i)^grok(?: build| cli)? v?2\.\d+\.\d+\b"#,options:.regularExpression) != nil {return true}
        if version.range(of:#"(?i)^grok(?: build| cli)? v?1\.\d+\.\d+\b"#,options:.regularExpression) != nil {return false}
        throw OnlineIssue.unsupportedCLI
    }

    private static func problem(_ text:String)->OnlineIssue {
        let msg=text.lowercased()
        func code(_ value:Int)->Bool {
            msg.range(of:"\\b\(value)\\b",options:.regularExpression) != nil
        }
        if code(429) || ["too many requests","rate limited","rate_limit"].contains(where:msg.contains) {return .rateLimited}
        if msg.contains("timed out") || msg.contains("timeout") {return .timeout}
        if ["network","connection refused","connect error","offline","dns error","failed to connect"].contains(where:msg.contains) {return .offline}
        if msg.contains("can't show your plan") || msg.contains("run /usage inside grok") {return .grokShell}
        if ["unknown command","unexpected argument","unrecognized subcommand","can't report usage","update grok"].contains(where:msg.contains) {return .unsupportedCLI}
        if code(403) || msg.contains("forbidden") {return .denied}
        if code(401) || ["not logged in","not signed in","not_signed_in","unauthenticated","invalid_grant","login required","sign in again","session expired","token expired","token has expired","token revoked","invalid refresh token","refresh token is invalid","unauthorized"].contains(where:msg.contains) {return .signedOut}
        if msg.contains("managed by your team") || msg.contains("team_managed") {return .noQuota}
        return .unavailable
    }

    private static func payload(_ result:QuotaCommand) throws ->Data {
        guard result.exit==0 else {
            throw problem(String(decoding:result.error+result.output,as:UTF8.self))
        }
        return result.output
    }

    private struct Identifier:Decodable {
        let value:String
        init(from decoder:Decoder)throws {
            let c=try decoder.singleValueContainer()
            if let number=try? c.decode(UInt64.self) {value=String(number)}
            else {value=try c.decode(String.self)}
        }
    }
    private struct Account:Decodable {
        let isAuthenticated:Bool
        let userId:Identifier?
        let email:String?
        let userEmail:String?
        let teamId:Identifier?
    }
    private struct About:Decodable {let userEmail:String?}

    private static func account(_ run:Run) async throws ->String? {
        try Task.checkCancellation()
        let data=try payload(await run(.account))
        guard let user=try? JSONDecoder().decode(Account.self,from:data) else {throw OnlineIssue.malformed}
        guard user.isAuthenticated else {throw OnlineIssue.signedOut}
        func nonempty(_ raw:String?)->String? {
            guard let value=raw?.trimmingCharacters(in:.whitespacesAndNewlines),!value.isEmpty,value.utf8.count<=512,
                  value.rangeOfCharacter(from:.controlCharacters)==nil else {return nil}
            return value
        }
        var principal=nonempty(user.userId?.value)
        if principal==nil {
            var email=nonempty(user.email) ?? nonempty(user.userEmail)
            if email==nil {
                try Task.checkCancellation()
                let info=try payload(await run(.about))
                email=nonempty((try? JSONDecoder().decode(About.self,from:info))?.userEmail)
            }
            guard let email,email.contains("@") else {return nil}
            principal="email:"+email.lowercased()
        }
        guard var principal else {return nil}
        if let team=user.teamId {
            guard let id=nonempty(team.value) else {throw OnlineIssue.malformed}
            principal+="\0team:\(id)"
        }
        // V1 issuer IDs and v2 account IDs are different namespaces.
        return "grok2:"+digest(principal)
    }

    private struct Usage:Decodable {
        let status:String
        let plan:String?
        let period:String?
        let usedPercent:Double?
        let resetsAt:String?
        let partialFailure:Failure?
        // A non-null value means the service could only return part of
        // the result, regardless of the error detail's wire format.
        struct Failure:Decodable {init(from decoder:Decoder) {}}
    }

    static func plan(_ data:Data,identity:String?,now:Date) throws ->OnlineReport {
        guard let usage=try? JSONDecoder().decode(Usage.self,from:data) else {
            if String(decoding:data,as:UTF8.self).contains("Usage limits are managed by your team") {throw OnlineIssue.noQuota}
            throw OnlineIssue.malformed
        }
        guard usage.status=="ok" else {throw problem(usage.status)}
        guard usage.partialFailure==nil else {throw OnlineIssue.unavailable}
        guard let used=usage.usedPercent,used.isFinite,(0...100).contains(used) else {throw OnlineIssue.malformed}
        let reset=date(usage.resetsAt)
        if usage.resetsAt != nil && reset==nil {throw OnlineIssue.malformed}
        if let reset,reset<=now {throw OnlineIssue.noQuota}
        let label:String,minutes:Int
        switch usage.period?.lowercased() {
        case "weekly":label=L("周额度","Weekly quota");minutes=10080
        case "monthly":label=L("月额度","Monthly quota");minutes=0
        case "daily":label=L("日额度","Daily quota");minutes=1440
        default:label=L("积分额度","Credit limit");minutes=0
        }
        let window=OnlineWindow(label:label,remaining:(100-used)/100,reset:reset,minutes:minutes,meter:.credit)
        return OnlineReport(plan:normalized(usage.plan),identity:identity,windows:[window],observed:now)
    }

    static func checkUnified(binding:String?,run:Run) async throws ->OnlineReport {
        let original=try await account(run)
        if let binding,binding != original {throw OnlineIssue.changedAccount}
        // whoami lets Grok refresh its own session. A service rejection may
        // race a refresh. Verify the same account before a single retry.
        for attempt in 0...1 {
            try Task.checkCancellation()
            let report:OnlineReport
            do {
                let data=try payload(await run(.usage))
                report=try plan(data,identity:original,now:Date())
            } catch OnlineIssue.signedOut where attempt==0 && original != nil {
                guard try await account(run)==original else {throw OnlineIssue.changedAccount}
                continue
            }
            guard try await account(run)==original else {throw OnlineIssue.changedAccount}
            try Task.checkCancellation()
            return report
        }
        throw OnlineIssue.signedOut
    }

    private static func digest(_ id:String)->String {
        SHA256.hash(data:Data(("grok-build\0"+id).utf8)).map{String(format:"%02x",$0)}.joined()
    }

    private struct Login: Decodable {
        let key: String?
        let auth_mode: String?
        let expires_at: String?
        let user_id: String?
    }
    private struct Credential {
        let token: String
        let identity: String?
        let expires: Date?
        let modified: Date
        var expired:Bool {expires.map{$0<=Date()} ?? false}
    }
    private struct Billing: Decodable {
        struct Period: Decodable { let start, end, type: String? }
        struct Amount: Decodable { let val: Double? }
        struct Config: Decodable {
            let creditUsagePercent: Double?
            let currentPeriod: Period?
            let billingPeriodEnd, subscriptionTier: String?
            let used, monthlyLimit, onDemandUsed, onDemandCap: Amount?
            }
        let config: Config?
        let subscriptionTier: String?
    }
    private struct Settings: Decodable { let subscription_tier_display: String? }

    static func authLocation(cli: URL, environment: [String:String] = ProcessInfo.processInfo.environment,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let directory = environment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !directory.isEmpty {
            return URL(fileURLWithPath:(directory as NSString).expandingTildeInPath).appendingPathComponent("auth.json")
        }
        let folder = cli.deletingLastPathComponent()
        if ["bin","downloads"].contains(folder.lastPathComponent),
           folder.deletingLastPathComponent().lastPathComponent == ".grok" {
            return folder.deletingLastPathComponent().appendingPathComponent("auth.json")
        }
        return home.appendingPathComponent(".grok/auth.json")
    }

    private static func date(_ value:String?) -> Date? {
        guard let value else {return nil}
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        if let parsed = format.date(from:value) { return parsed }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from:value)
    }

    private static func modified(_ info:stat)->Date {
        Date(timeIntervalSince1970:Double(info.st_mtimespec.tv_sec)+Double(info.st_mtimespec.tv_nsec)/1e9)
    }

    static func loginDate(cli:URL)->Date? {
        var info=stat()
        guard lstat(authLocation(cli:cli).path,&info)==0 else {return nil}
        return modified(info)
    }

    private static func readLogin(_ file:URL) throws -> Credential {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else {throw errno == ENOENT ? OnlineIssue.signedOut : OnlineIssue.denied}
        defer {close(fd)}
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= 131072 else {throw OnlineIssue.denied}
        var data = Data(count:Int(info.st_size))
        let n = data.withUnsafeMutableBytes { p in Darwin.read(fd,p.baseAddress,p.count) }
        guard n == info.st_size,
              let entries = try? JSONDecoder().decode([String:Login].self,from:data) else {throw OnlineIssue.malformed}
        let active = entries.filter { $0.key.hasPrefix("https://auth.x.ai::") && $0.value.key?.isEmpty == false }
        guard active.count <= 1 else { throw OnlineIssue.changedAccount }
        guard let login = active.first?.value ?? entries["https://accounts.x.ai/sign-in"],
              let token = login.key,!token.isEmpty else {throw OnlineIssue.signedOut}
        if let mode = login.auth_mode, !["oidc","oauth","oauth2"].contains(mode.lowercased()) {
            throw OnlineIssue.unsupported
        }
        guard token.utf8.count <= 16384, token.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {throw OnlineIssue.denied}
        let expires=date(login.expires_at)
        if login.expires_at != nil && expires == nil {throw OnlineIssue.malformed}
        let identity = login.user_id.flatMap { id -> String? in
            guard !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return nil}
            return digest(id)
        }
        return Credential(token:token,identity:identity,expires:expires,modified:modified(info))
    }

    struct Renewal:Sendable {
        // Existing grants allow silent renewal of an already linked account.
        // New consent or an explicit Restore action covers one first check.
        let allowFirstCheck:Bool
        let perform:@Sendable (_ identity:String,_ rejected:Bool) async throws -> Void
    }
    struct CheckedQuota:Sendable {
        let report:OnlineReport
        let expires:Date?
        let modified:Date
    }
    // Only consume the version actually checked. A login that arrives
    // between a rejection and the UI update still needs its own check.
    struct Rejection:Error {
        let issue:OnlineIssue
        let modified:Date
    }

    // Pin an unbound identity only in memory, for this one operation. Never
    // pass the login itself to the launcher, store it, or expose it to fixtures.
    static func check(cli:URL,binding:String?,renewal:Renewal?,
                      read:(@Sendable (String?) async throws -> OnlineReport)?=nil) async throws -> CheckedQuota {
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath:cli.path) else {throw OnlineIssue.missingCLI}
        let file=authLocation(cli:cli)
        let initial=try readLogin(file)
        if let binding,binding != initial.identity {throw OnlineIssue.changedAccount}
        let account=initial.identity
        func verified() throws ->Credential {
            try Task.checkCancellation()
            let login=try readLogin(file)
            guard login.identity==account,account != nil || login.token==initial.token else {throw OnlineIssue.changedAccount}
            return login
        }
        func recover(_ old:Credential,rejected:Bool) async throws ->Credential {
            var login=try verified()
            if login.expired || (rejected && login.token==old.token) {
                guard let account,!account.isEmpty,let renewal,binding != nil || renewal.allowFirstCheck else {
                    throw OnlineIssue.expired
                }
                do {try await renewal.perform(account,rejected)}
                catch let issue as OnlineIssue where issue == .grokRenewalFailed || issue == .expired {
                    let current=try verified()
                    if !current.expired && (!rejected || current.token != old.token) {return current}
                    throw Rejection(issue:issue,modified:current.modified)
                }
                login=try verified()
            }
            // Never replay a credential the server has already refused.
            guard !login.expired,!rejected || login.token != old.token else {
                throw Rejection(issue:.expired,modified:login.modified)
            }
            return login
        }
        var login=initial
        var recovered=false
        if login.expired {
            recovered=true
            login=try await recover(login,rejected:false)
        }
        while true {
            try Task.checkCancellation()
            let result:OnlineReport
            do {
                if let read {result=try await read(account)}
                else {result=try await fetch(credential:login)}
            } catch OnlineIssue.expired {
                if recovered {
                    _=try verified()
                    throw Rejection(issue:.expired,modified:login.modified)
                }
                // xAI can invalidate a session before its local deadline. One
                // renewed credential, at most one retry, no sign-in UI here.
                recovered=true
                login=try await recover(login,rejected:true)
                continue
            }
            let current=try verified()
            guard result.identity==account else {throw OnlineIssue.changedAccount}
            guard !current.expired else {throw OnlineIssue.expired}
            guard current.token==login.token else {throw OnlineIssue.unavailable}
            return CheckedQuota(report:result,expires:current.expires,modified:login.modified)
        }
    }

    // A legacy install may renew its own session. Never launch a second
    // installation on behalf of a newer client.
    static func renewalCLI(cli:URL,trusted:URL,file:URL,home:URL=FileManager.default.homeDirectoryForCurrentUser)->URL? {
        let root=home.appendingPathComponent(".grok")
        let downloads=root.appendingPathComponent("downloads")
        let candidate=trusted
        guard cli.path==root.appendingPathComponent("bin/grok").path,
              cli.resolvingSymlinksInPath()==trusted,
              trusted.deletingLastPathComponent().path==downloads.path,
              file.path==root.appendingPathComponent("auth.json").path,
              candidate.resolvingSymlinksInPath()==candidate,CLIPaths.safe(candidate) else {return nil}
        for directory in [root,root.appendingPathComponent("bin"),downloads] {
            var st=stat()
            guard lstat(directory.path,&st)==0,st.st_mode & S_IFMT == S_IFDIR,
                  st.st_uid==getuid(),st.st_mode & 0o022==0 else {return nil}
        }
        let condition = #"anchor apple generic and certificate leaf[subject.OU] = "5Y6N3AJ54S" and identifier "xai-grok-pager" and cdhash H"17021f0dfa1b3d4b19fa200ae6f89ea2f286df55""#
        var code:SecStaticCode?,requirement:SecRequirement?
        guard SecStaticCodeCreateWithPath(candidate as CFURL,[],&code)==errSecSuccess,let code,
              SecRequirementCreateWithString(condition as CFString,[],&requirement)==errSecSuccess,let requirement,
              SecStaticCodeCheckValidity(code,[],requirement)==errSecSuccess,
              candidate.resolvingSymlinksInPath()==candidate,
              cli.resolvingSymlinksInPath()==trusted else {return nil}
        return candidate
    }

    static func renew(cli:URL,trusted:URL,file:URL,binding:String,rejected:Bool) async throws {
        let home=FileManager.default.homeDirectoryForCurrentUser
        guard let binary=renewalCLI(cli:cli,trusted:trusted,file:file,home:home) else {throw OnlineIssue.expired}
        let current=try readLogin(file)
        guard current.identity==binding else {throw OnlineIssue.changedAccount}
        guard current.expired || rejected else {return}
        let process=Process()
        process.executableURL=binary
        process.arguments=["models"]
        process.environment=["HOME":home.path,"GROK_HOME":file.deletingLastPathComponent().path,
                             "PATH":"/usr/bin:/bin","BROWSER":"/usr/bin/false","CI":"1"]
        process.currentDirectoryURL=home
        process.standardInput=FileHandle.nullDevice
        process.standardOutput=FileHandle.nullDevice
        process.standardError=FileHandle.nullDevice
        try Task.checkCancellation()
        do {try process.run()} catch {throw OnlineIssue.grokRenewalFailed}
        let deadline=ContinuousClock.now.advanced(by:.seconds(10))
        do {
            while process.isRunning {
                guard ContinuousClock.now<deadline else {throw OnlineIssue.grokRenewalFailed}
                try await Task.sleep(for:.milliseconds(100))
            }
        } catch {
            await Task.detached {
                guard process.isRunning else {return}
                process.terminate()
                for _ in 0..<8 where process.isRunning {try? await Task.sleep(for:.milliseconds(50))}
                if process.isRunning {_=Darwin.kill(process.processIdentifier,SIGKILL)}
            }.value
            throw error
        }
        // A failed command is not proof of sign-out. A fresh verified file
        // takes precedence even when the model-list request itself failed.
        if process.terminationStatus != 0 {
            let updated=try readLogin(file)
            guard updated.identity==binding else {throw OnlineIssue.changedAccount}
            if updated.expired {throw OnlineIssue.grokRenewalFailed}
        }
    }

    private enum Endpoint:String {
        case billing = "https://cli-chat-proxy.grok.com/v1/billing?format=credits"
        case settings = "https://cli-chat-proxy.grok.com/v1/settings"
    }
    private final class NoRedirect:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func checkStatus(_ code:Int) throws {
        switch code {
        case 200: break
        case 401: throw OnlineIssue.expired
        case 403: throw OnlineIssue.denied
        case 429: throw OnlineIssue.rateLimited
        case 300...399: throw OnlineIssue.denied
        default: throw OnlineIssue.unavailable
        }
    }

    private static func request(_ endpoint:Endpoint,credential:Credential) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = endpoint == .billing ? 10 : 4
        config.waitsForConnectivity = false
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        let url = URL(string:endpoint.rawValue)!
        var req = URLRequest(url:url)
        req.httpMethod = "GET"
        req.timeoutInterval = config.timeoutIntervalForResource
        req.setValue("Bearer "+credential.token,forHTTPHeaderField:"Authorization")
        req.setValue("xai-grok-cli",forHTTPHeaderField:"x-xai-token-auth")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.setValue("TokenPreview",forHTTPHeaderField:"User-Agent")
        do {
            let (stream,response) = try await session.bytes(for:req)
            guard let http = response as? HTTPURLResponse,http.url == url else {throw OnlineIssue.denied}
            try checkStatus(http.statusCode)
            let limit = 524288
            guard http.expectedContentLength <= limit else {throw OnlineIssue.malformed}
            var body = Data()
            for try await byte in stream {
                guard body.count < limit else {throw OnlineIssue.malformed}
                body.append(byte)
            }
            return body
        } catch let e as OnlineIssue {throw e}
        catch {
            if Task.isCancelled {throw CancellationError()}
            if (error as? URLError)?.code == .timedOut {throw OnlineIssue.timeout}
            throw OnlineIssue.offline
        }
    }

    private static func normalized(_ plan:String?) -> String? {
        guard var name = plan?.trimmingCharacters(in:.whitespacesAndNewlines),!name.isEmpty else {return nil}
        if name.hasPrefix("SUBSCRIPTION_TIER_") {name=String(name.dropFirst("SUBSCRIPTION_TIER_".count))}
        guard name.count<=48, name.range(of:"^[A-Za-z0-9+ ._-]+$",options:.regularExpression) != nil else {return nil}
        switch name.lowercased().filter(\.isLetter) {
        case "supergrokheavy","heavy":return "SuperGrok Heavy"
        case "supergrok":return "SuperGrok"
        case "none","unknown","unspecified":return nil
        default:return name
        }
    }

    static func report(_ data:Data,settings:Data?,identity:String?,now:Date) throws -> OnlineReport {
        guard let body = try? JSONDecoder().decode(Billing.self,from:data),
              let config = body.config else {throw OnlineIssue.malformed}
        let display = settings.flatMap {try? JSONDecoder().decode(Settings.self,from:$0)}?.subscription_tier_display
        let plan = normalized(display) ?? normalized(config.subscriptionTier) ?? normalized(body.subscriptionTier)
        let start = date(config.currentPeriod?.start)
        let endRaw = config.currentPeriod?.end ?? config.billingPeriodEnd
        let end = date(endRaw)
        if (endRaw != nil && end == nil) || (config.currentPeriod?.start != nil && start == nil) {
            throw OnlineIssue.malformed
        }
        if let end, end <= now {throw OnlineIssue.noQuota}
        if let start, start > now {throw OnlineIssue.noQuota}
        let period = config.currentPeriod?.type?.uppercased()
        let length = start.flatMap { first in end.map { $0.timeIntervalSince(first) / 86400 } }
        let weekly = period?.hasSuffix("WEEKLY") == true || length.map{(6.9...7.1).contains($0)} == true
        let monthly = period?.hasSuffix("MONTHLY") == true || length.map{(27.9...31.1).contains($0)} == true
        var label = weekly ? L("周额度","Weekly quota") : monthly ? L("月额度","Monthly quota") : L("积分额度","Credit limit")
        var minutes = weekly ? 10080 : 0
        let remaining:Double, meter:OnlineWindow.Meter
        // Subtract in the original unit. 1 - 0.95 is just above 0.05,
        // so an exact 5% balance would miss its reminder.
        func balance(_ used:Double,_ cap:Double)throws ->Double {
            guard used.isFinite,used>=0,cap.isFinite,cap>0 else {throw OnlineIssue.malformed}
            return max(0,cap-used)/cap
        }
        if let percent = config.creditUsagePercent {
            remaining=try balance(percent,100)
            meter = .credit
        } else if let consumed = config.onDemandUsed?.val,let cap = config.onDemandCap?.val,cap>0 {
            remaining=try balance(consumed,cap)
            meter = .onDemand
            label = L("按需用量上限","On-demand spending limit")
            minutes = 0
        } else if let consumed = config.used?.val,let cap = config.monthlyLimit?.val,cap>0 {
            remaining=try balance(consumed,cap)
            meter = .monthly
            label = L("月额度","Monthly quota")
            minutes = 0
        } else {
            guard plan != nil else {throw OnlineIssue.noQuota}
            return OnlineReport(plan:plan,identity:identity,windows:[],observed:now)
        }
        let window=OnlineWindow(label:label,remaining:remaining,reset:end,minutes:minutes,meter:meter)
        return OnlineReport(plan:plan,identity:identity,windows:[window],observed:now)
    }

    static func fetch(cli:URL,binding:String?=nil) async throws -> OnlineReport {
        do {return try await check(cli:cli,binding:binding,renewal:nil).report}
        catch let failure as Rejection {throw failure.issue}
    }

    private static func fetch(credential:Credential) async throws ->OnlineReport {
        let billing=try await request(.billing,credential:credential)
        try Task.checkCancellation()
        let settings=try? await request(.settings,credential:credential)
        try Task.checkCancellation()
        return try report(billing,settings:settings,identity:credential.identity,now:Date())
    }
}
