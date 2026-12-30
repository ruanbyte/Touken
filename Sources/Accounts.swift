import Foundation
import AppKit
import Observation
import Security
import CryptoKit

enum SubscriptionTool:Int, CaseIterable, Identifiable, Sendable {
    case codex = 0, grok = 2, antigravity = 4, copilot = 6
    var id:Int {rawValue}
    var title:String {clients[id]}
    var executable:String {
        switch self {case .codex:return "codex"; case .grok:return "grok"; case .antigravity:return "agy";case .copilot:return "copilot"}
    }
    var isGoogle:Bool {self == .antigravity}
    var requiresVendor:Bool {isGoogle || self == .grok}
    var host:String {isGoogle ? "Google":self == .codex ? "OpenAI":self == .copilot ? "GitHub":"xAI"}
    var paths:[String] {
        let home=FileManager.default.homeDirectoryForCurrentUser
        let standard=CLIPaths.bins().map{$0.appendingPathComponent(executable).path}
        let apps=["/Applications",home.path+"/Applications"]
        switch self {
        case .antigravity:return standard+GoogleQuota.homebrewPaths()+apps.map{$0+"/Gemini.app/Contents/Helpers/agy"}
        case .grok:return [home.path+"/.grok/bin/grok"]+standard
        case .codex:return standard+apps.flatMap{[$0+"/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",$0+"/Codex.app/Contents/Resources/codex"]}
        case .copilot:return standard
        }
    }
    func isSafe(_ url:URL) -> Bool {
        (url.lastPathComponent==executable || (isGoogle && url.lastPathComponent=="antigravity")) && CLIPaths.safe(url)
    }
    // Only known vendor installations participate in bulk opt-in. A custom CLI
    // can still be connected separately after reviewing its resolved location.
    func vendorSigned(_ url:URL,discovery:Bool=false)->Bool {
        if isGoogle {return GoogleQuota.trusted(self,url.resolvingSymlinksInPath(),discovery:discovery)}
        var target=url.resolvingSymlinksInPath()
        let team:String
        switch self {
        case .codex:
            team="2DC432GLL2"
            for suffix in ["/Contents/Resources/codex-cli/bin/codex","/Contents/Resources/codex"] where target.path.hasSuffix(suffix) {
                target=URL(fileURLWithPath:String(target.path.dropLast(suffix.count)))
                break
            }
        case .grok:team="5Y6N3AJ54S"
        case .copilot:team="VEKTX9H2N7"
        case .antigravity:return false
        }
        var code:SecStaticCode?,rule:SecRequirement?
        let condition="anchor apple generic and certificate leaf[subject.OU] = \""+team+"\""
        guard SecStaticCodeCreateWithPath(target as CFURL,[],&code)==errSecSuccess,let code,
              SecRequirementCreateWithString(condition as CFString,[],&rule)==errSecSuccess,let rule else {return false}
        // Discovery may cheaply identify a candidate. Only the complete check
        // below authorizes execution, including the enclosing app's resources.
        let flags=discovery ? SecCSFlags(rawValue:kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources) : SecCSFlags()
        return SecStaticCodeCheckValidity(code,flags,rule)==errSecSuccess
    }
    func candidate(_ url:URL)->Bool {
        isSafe(url) && (!requiresVendor || vendorSigned(url,discovery:true))
    }
    var detected:URL? {
        // An unsigned wrapper earlier on PATH must not obscure the signed app.
        // Keep the wrapper only as a fallback for individual manual review.
        var fallback:URL?
        for path in paths {
            let url=URL(fileURLWithPath:path)
            guard candidate(url) else {continue}
            if requiresVendor || vendorSigned(url,discovery:true) {return url}
            if fallback == nil {fallback=url}
        }
        return fallback
    }
}

// Capture the exact scope presented to the user before any re-discovery.
struct AccountOffer:Identifiable,Equatable {
    let tool:SubscriptionTool
    let path:String
    var id:Int {tool.id}
}

// A user-reviewed, non-vendor CLI must be re-approved when its bytes change.
// Existing 0.156 connections default to vendor verification, never implicit
// approval of an unsigned replacement at a previously known path.
enum CLITrust:Equatable,Sendable {
    case vendor, reviewed(String)
    static func fingerprint(_ target:URL) throws -> String {
        let file=try FileHandle(forReadingFrom:target)
        defer {try? file.close()}
        var hash=SHA256()
        while let chunk=try file.read(upToCount:1024*1024),!chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data:chunk)
        }
        return Data(hash.finalize()).base64EncodedString()
    }
    func validate(_ tool:SubscriptionTool,cli:URL,target:URL) async throws {
        try Task.checkCancellation()
        guard tool.isSafe(cli),cli.resolvingSymlinksInPath()==target else {throw OnlineIssue.unsafeCLI}
        let accepted:Bool
        switch self {
        case .vendor:accepted=tool.vendorSigned(cli)
        case .reviewed(let pin):accepted = !tool.requiresVendor && (try? Self.fingerprint(target))==pin
        }
        try Task.checkCancellation()
        guard accepted,cli.resolvingSymlinksInPath()==target else {throw OnlineIssue.unsafeCLI}
    }
}

extension OnlineIssue {
    var label:String {
        switch self {
        case .regionRestricted:return L("Google 提示当前地区不可用","Google reports a region restriction")
        case .missingCLI:return L("未找到命令行工具","CLI not found")
        case .unsafeCLI:return L("请重新选择可信的命令行工具","Choose a trusted CLI")
        case .signedOut:return L("需要登录","Sign-in required")
        case .expired:return L("登录已过期","Sign-in expired")
        case .denied:return L("无权查询额度","Quota access denied")
        case .noPlan:return L("当前使用 API 密钥","Using an API key")
        case .unsupportedCLI:return L("命令行工具无法处理此请求","CLI couldn’t process the request")
        case .missingWindowDuration:return L("未返回额度周期长度","Quota period length missing")
        case .unsupported:return L("当前登录方式不支持订阅额度","No subscription quota for this sign-in method")
        case .noQuota:return L("账户未返回额度","No quota reported")
        case .rateLimited:return L("请求过于频繁，稍后重试","Rate limited. Try again later.")
        case .timeout:return L("查询超时","Check timed out")
        case .offline:return L("无法连接额度服务","Can’t reach the quota service")
        case .malformed:return L("无法解析返回的额度","Couldn’t read the quota response")
        case .changedAccount:return L("账户或工作区已更换","Account or workspace changed")
        case .unavailable:return L("额度服务暂不可用","Quota service unavailable")
        case .grokRenewalFailed:return L("Grok 续期未完成","Couldn’t renew Grok access")
        case .grokReconnect:return L("需连接 Grok 2.x","Connect Grok 2.x")
        case .grokShell:return L("请在 Grok 中查看额度","Check quota in Grok")
        }
    }
    var temporary:Bool {
        switch self {
        case .timeout,.rateLimited,.offline,.unavailable,.malformed,.grokRenewalFailed: return true
        default:return false
        }
    }
}

struct OnlineState {
    var tool:SubscriptionTool?
    var enabled=false
    var optedOut=false
    var signingIn=false
    var loginMessage:String?
    var grokQueryExpired:Bool {tool == .grok && (error == .expired || error == .grokRenewalFailed)}
    var grokLoginUnsupported:Bool {tool == .grok && (error == .unsupportedCLI || error == .grokShell)}
    var grokMigration:Bool {tool == .grok && error == .grokReconnect}
    var grokCheckPending:Bool {tool == .grok && enabled && !optedOut && reply == nil && error == nil && !busy && !signingIn}
    var needsLogin:Bool { enabled && !grokQueryExpired && (error == .expired || error == .signedOut || error == .noPlan || error == .regionRestricted) }
    // An expired quota token is not proof of sign-out. Offer interactive
    // recovery, but never open a browser during a normal refresh.
    var offersSignIn:Bool {
        if tool == .grok && accountChanged {return false}
        return needsLogin || (enabled && grokQueryExpired)
    }
    var showsGrokRecovery:Bool {
        tool == .grok && enabled && !optedOut && (accountChanged || error != nil || grokCheckPending ||
            (grokSource == .unified && reply != nil && !verifiedAccount))
    }
    var requiresReview=false
    var replacement:URL?
    var canOffer:Bool { !requiresReview && !enabled && !optedOut && path != nil && error == nil }

    var path:URL?
    var manual=false
    // Rejecting a picker result must not invalidate the previous selection.
    var rejectedSelection=false
    var reply:OnlineReport?
    var checked:Date?
    var error:OnlineIssue?
    var busy=false
    var retry:Date?
    var identity:String?
    var boundPath:String?
    var trust:CLITrust = .vendor
    var lastAttempt:Date?
    var loginChange:Date?
    var grokExpiration:Date?
    enum GrokSource {case legacy,unified}
    var grokSource:GrokSource?
    var allowsUnifiedGrok=false
    var requiresGrokMigration:Bool {
        guard tool == .grok else {return false}
        if let identity {return !identity.hasPrefix("grok2:")}
        return !allowsUnifiedGrok
    }
    // These pauses outlive transient transport errors and CLI repairs.
    // A successful read of the original binding or disconnect clears them.
    var accountChanged=false
    var regionDenied=false
    var automatic:Bool {
        guard !accountChanged,!regionDenied else {return false}
        if grokSource == .unified && requiresGrokMigration {return false}
        return error == nil || error?.temporary == true || error == .expired || error == .signedOut || error == .noQuota || grokLoginUnsupported
    }
    var nextReset:Date? {
        let cutoff=lastAttempt ?? .distantPast
        return reply?.windows.compactMap(\.reset).filter{$0>cutoff}.min()
    }
    func schedule(_ policy:RefreshPolicy,at now:Date)->String {
        guard let interval=policy.onlineInterval else {return L("仅手动更新","Manual refresh only")}
        guard let lastAttempt else {return policy.onlineLabel}
        var next=lastAttempt.addingTimeInterval(interval)
        if policy == .smart,let nextReset {next=min(next,nextReset)}
        return next<=now ? L("即将查询","Checking soon"):L("下次查询约 ","Next check around ")+localText(next,"HH:mm")
    }
    var verifiedAccount:Bool {
        guard let identity,!identity.isEmpty else {return false}
        return identity==reply?.identity
    }
    // Official clients without a stable identity can show an explicitly
    // unverified reading in their own detail only. No historical fallback.
    func activeReply(at date:Date)->OnlineReport? {
        guard enabled,!optedOut,!accountChanged,!regionDenied,!signingIn,error == nil,
              grokExpiration.map({date<$0}) ?? true,
              let reply,reply.identity==identity,reply.observed<=date else {return nil}
        return reply
    }
    func validWindows(_ date:Date)->[OnlineWindow] {
        guard let reply=activeReply(at:date) else {return []}
        return reply.windows.filter {$0.current(observed:reply.observed,at:date)}
    }
    func status(_ date:Date) -> String {
        if signingIn {return L("等待浏览器授权","Awaiting browser approval")}
        if busy {return L("正在查询…","Checking…")}
        if tool == .grok && error == .unsupportedCLI {return L("当前登录未提供额度","No quota access for this sign-in")}
        if grokCheckPending {return L("待检查额度","Quota check pending")}
        if tool == .grok && error == .expired {return L("Grok 额度查询已过期","Grok quota access expired")}
        if let error {return error.label}
        if !enabled {return path == nil ? L("未找到命令行工具","CLI not found"):L("未开启在线查询","Online checks off")}
        if let reply {
            if reply.windows.isEmpty {return L("已连接 · 账户未提供额度","Connected · No quota reported")}
            if !validWindows(date).isEmpty {return verifiedAccount ? L("已连接","Connected"):L("查看额度 · 账户未核实","Quota only · Account unverified")}
            return L("已连接 · 等待额度更新","Connected · Waiting for quota")
        }
        return L("已连接 · 尚未查询","Connected · No checks yet")
    }
}

// Created once per dashboard. Local log readers never execute a CLI. A user
// chooses individual clients or grants automatic discovery. No credentials or quotas are stored.
@Observable final class AccountCenter {
    let providers:ProviderAccess
    var refreshPolicy:RefreshPolicy = .smart
    // Save only the expressly supported clients, never a wildcard for new providers.
    private static let automaticKey="online.autoConnect.clients.v1"
    // Older auto-connect notices covered renewal only after a successful
    // binding. Don't turn an upgrade into permission for a first renewal.
    private static let grokDiscoveryKey="online.autoConnect.grokFirstRenewal.v1"
    private static let unifiedDiscoveryKey="online.autoConnect.grokUnified.v1"
    enum GrokGrant {case legacy,legacyRenewal,current}
    private var grokDiscovery:GrokGrant = .legacy
    private(set) var automaticClients=Set<SubscriptionTool>()
    var automaticConnections:Bool {!automaticClients.isEmpty}

    // Retain the legacy switch marker. An identity-less reply still cannot
    // release a previous account quarantine, even across disconnect and launch.
    private var codexSnapshotCutoff:Date?
    var codexSnapshotQuarantined:Bool {codexSnapshotCutoff == .distantFuture}
    private func setCodexCutoff(_ date:Date) {
        codexSnapshotCutoff=date
        prefs?.set(date,forKey:Self.key(.codex,"snapshotCutoff"))
    }
    typealias Login = @Sendable (SubscriptionTool,URL,String) async throws -> Void
    typealias Fetch = @Sendable (SubscriptionTool,URL) async throws -> OnlineReport
    private(set) var states=[SubscriptionTool:OnlineState]()
    #if TOUKEN_ALERT_DEMO
    @MainActor func sampleQuota(_ percent:Int,account:String,reset:Date) {
        let now=Date()
        var state=OnlineState(tool:.grok)
        state.enabled=true
        state.identity=account
        state.lastAttempt=now
        let w=OnlineWindow(label:L("演示 · 周额度","Demo · Weekly quota"),remaining:Double(percent)/100,
                           reset:reset,minutes:10080,meter:.credit)
        state.reply=OnlineReport(plan:nil,identity:account,windows:[w],observed:now)
        states=[.grok:state]
    }
    #endif
    @ObservationIgnored private let prefs:UserDefaults?
    @ObservationIgnored private let fetch:Fetch?
    @ObservationIgnored private let login:Login?
    @ObservationIgnored private let detect:(SubscriptionTool)->URL?
    @ObservationIgnored private var loginTasks=[SubscriptionTool:Task<Void,Never>]()
    @ObservationIgnored private var pending=[SubscriptionTool:Task<Void,Never>]()
    @ObservationIgnored private var tickets=[SubscriptionTool:UUID]()
    @ObservationIgnored private var loop:Task<Void,Never>?
    static func key(_ tool:SubscriptionTool,_ name:String) ->String {"online.\(tool.executable).\(name)"}
    init(_ prefs:UserDefaults?, providers:ProviderAccess?=nil, detect:@escaping (SubscriptionTool)->URL? = {$0.detected},
         login:Login? = nil, fetch:Fetch? = nil) {
        self.prefs=prefs
        self.providers=providers ?? ProviderAccess(prefs)
        // Retire the browser adapter even for upgrades with a live legacy binding.
        // These keys belong only to Touken. Never touch the browser's state.
        if let prefs {
            for key in ["geminiWebProfile","online.ardia.binding","online.ardia.cli","online.ardia.trusted",
                        "online.ardia.connected","online.ardia.optOut","online.ardia.regionDenied"] where prefs.object(forKey:key) != nil {
                prefs.removeObject(forKey:key)
            }
        }
        self.fetch=fetch
        self.detect=detect
        self.login=login
        let granted=Set(prefs?.stringArray(forKey:Self.automaticKey) ?? [])
        automaticClients=Set(SubscriptionTool.allCases.filter{granted.contains($0.executable)})
        if automaticClients.contains(.grok) {
            if prefs?.bool(forKey:Self.unifiedDiscoveryKey)==true {grokDiscovery = .current}
            else if prefs?.bool(forKey:Self.grokDiscoveryKey)==true {grokDiscovery = .legacyRenewal}
        }
        codexSnapshotCutoff=prefs?.object(forKey:Self.key(.codex,"snapshotCutoff")) as? Date
        if prefs?.bool(forKey:Self.key(.codex,"accountChanged")) == true {
            setCodexCutoff(.distantFuture)
        }
        for t in SubscriptionTool.allCases {
            var s=OnlineState(tool:t)
            let k=Self.key
            s.identity=prefs?.string(forKey:k(t,"binding"))
            let selected=prefs?.string(forKey:k(t,"cli"))
            s.manual=selected != nil
            s.boundPath=prefs?.string(forKey:k(t,"trusted"))
            if let pin=prefs?.string(forKey:k(t,"reviewedFingerprint")) {s.trust = .reviewed(pin)}
            let pinned=s.boundPath.map{URL(fileURLWithPath:$0)}
            s.path=selected.map{URL(fileURLWithPath:$0)} ?? pinned.flatMap{t.candidate($0) ? $0:nil} ?? detect(t)
            s.optedOut=prefs?.bool(forKey:k(t,"optOut")) == true
            s.enabled = !s.optedOut && prefs?.bool(forKey:k(t,"connected")) == true && s.boundPath != nil
            if s.enabled {
                if t == .grok {s.allowsUnifiedGrok=prefs?.bool(forKey:k(t,"unifiedAllowed"))==true}
                s.accountChanged=prefs?.bool(forKey:k(t,"accountChanged")) == true
                s.regionDenied=t.isGoogle && prefs?.bool(forKey:k(t,"regionDenied")) == true
                if s.accountChanged {s.error = .changedAccount}
                else if s.regionDenied {s.error = .regionRestricted}
            }
            s.requiresReview=needsReview(t,s.path)
            states[t]=s
        }
    }
    private func valid(_ t:SubscriptionTool,_ url:URL)->Bool {
        #if CANDIDATE_TEST
        if login != nil && fetch != nil {return t.isSafe(url)}
        #endif
        return t.candidate(url)
    }
    private func needsReview(_ t:SubscriptionTool,_ url:URL?)->Bool {
        #if CANDIDATE_TEST
        if login != nil && fetch != nil {return false}
        #endif
        return url.map{!t.vendorSigned($0,discovery:true)} ?? false
    }
    private func bind(_ tool:SubscriptionTool,_ s:inout OnlineState,cli:URL,confirmed:URL?) ->Bool {
        let target=cli.resolvingSymlinksInPath()
        if let confirmed,confirmed != target {return false}
        let review=needsReview(tool,cli)
        if review {
            guard confirmed != nil,!tool.requiresVendor,let pin=try? CLITrust.fingerprint(target) else {return false}
            s.trust = .reviewed(pin)
            prefs?.set(pin,forKey:Self.key(tool,"reviewedFingerprint"))
        } else {
            s.trust = .vendor
            prefs?.removeObject(forKey:Self.key(tool,"reviewedFingerprint"))
        }
        s.requiresReview=review
        s.boundPath=target.path
        prefs?.set(target.path,forKey:Self.key(tool,"trusted"))
        return true
    }
    @MainActor private func authorize(_ tool:SubscriptionTool,_ s:OnlineState,cli:URL) async throws {
        guard let path=s.boundPath,cli.resolvingSymlinksInPath().path==path,tool.isSafe(cli) else {throw OnlineIssue.unsafeCLI}
        #if CANDIDATE_TEST
        if login != nil && fetch != nil && s.trust == .vendor {
            guard testVendorValid(tool,cli) else {throw OnlineIssue.unsafeCLI}
            return
        }
        #endif
        try await s.trust.validate(tool,cli:cli,target:URL(fileURLWithPath:path))
    }
    #if CANDIDATE_TEST
    @ObservationIgnored var testVendorValid:(SubscriptionTool,URL)->Bool = {_,_ in true}
    // Only a synthetic installation with an explicit renewal stub exercises
    // the login-file path. Other intercepted requests never read a session.
    @ObservationIgnored var testGrokRenew:(@Sendable (String,Bool) async throws -> Void)?
    @ObservationIgnored var testGrokCommand:GrokOnline.Run?

    @MainActor func testGrokReading(_ report:OnlineReport,expires:Date) {
        precondition(login != nil && fetch != nil)
        states[.grok]=OnlineState(tool:.grok,enabled:true,reply:report,identity:report.identity,
                                  lastAttempt:report.observed,grokExpiration:expires)
    }
    #endif
    deinit {loop?.cancel(); for task in loginTasks.values {task.cancel()}; for task in pending.values {task.cancel()}}
    func state(_ t:SubscriptionTool)->OnlineState {states[t] ?? OnlineState()}
    var requestsPaused:Bool {
        get {providers.paused}
        set {providers.paused=newValue}
    }
    @MainActor func suspendRequests() {
        requestsPaused=true
        providers.suspend()
        for t in SubscriptionTool.allCases {
            cancelLogin(t)
            pending.removeValue(forKey:t)?.cancel()
            tickets[t]=nil
            states[t]?.busy=false
            states[t]?.reply=nil
            states[t]?.lastAttempt=nil
        }
    }
    @MainActor func start() {
        guard loop==nil else {return}
        loop=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(15))} catch {return}
                guard let self else {return}
                self.refreshDue()
            }
        }
        refreshDue()
    }
    @MainActor func stop() {
        providers.stop()
        setAutomaticConnections(false)
        loop?.cancel();loop=nil
        for t in SubscriptionTool.allCases {disconnect(t,explicit:false)}
    }
    @MainActor func disconnect(_ t:SubscriptionTool,explicit:Bool=true) {
        loginTasks.removeValue(forKey:t)?.cancel()
        tickets[t]=nil
        pending.removeValue(forKey:t)?.cancel()
        let old=state(t)
        let optOut=explicit || old.optedOut
        states[t]=OnlineState(tool:t,optedOut:optOut,requiresReview:old.requiresReview,path:old.path,manual:old.manual)
        prefs?.set(optOut,forKey:Self.key(t,"optOut"))
        if t == .grok {prefs?.removeObject(forKey:Self.key(t,"unifiedAllowed"))}
        for key in ["binding","trusted","connected","regionDenied","accountChanged","reviewedFingerprint"] {prefs?.removeObject(forKey:Self.key(t,key))}
    }
    @MainActor func choose(_ t:SubscriptionTool, url:URL?) {
        guard !state(t).enabled else {return}
        var s=state(t)
        if let url,!valid(t,url) {s.error = .unsafeCLI;s.rejectedSelection=true;states[t]=s;return}
        s.rejectedSelection=false
        s.manual=url != nil;s.path=url ?? detect(t)
        s.requiresReview=needsReview(t,s.path)
        prefs?.set(url?.path,forKey:Self.key(t,"cli"))
        s.error=s.path == nil ? .missingCLI:nil
        states[t]=s
    }
    @MainActor func connect(_ t:SubscriptionTool,confirmed:URL?=nil,offeredPath:String?=nil,grokGrant:GrokGrant = .current) {
        guard !requestsPaused else {return}
        var s=state(t)
        guard !s.enabled else {return}
        if s.path == nil && !s.manual {s.path=detect(t)}
        guard let url=s.path,valid(t,url),
              offeredPath.map({url.resolvingSymlinksInPath().path==$0}) ?? true,
              bind(t,&s,cli:url,confirmed:confirmed) else {
            s.error=s.path == nil ? .missingCLI:.unsafeCLI;states[t]=s;return
        }
        s.enabled=true
        s.rejectedSelection=false
        s.optedOut=false
        prefs?.removeObject(forKey:Self.key(t,"optOut"))
        s.error=nil
        prefs?.set(true,forKey:Self.key(t,"connected"))
        if t == .grok {
            s.allowsUnifiedGrok=grokGrant == .current
            prefs?.set(s.allowsUnifiedGrok,forKey:Self.key(t,"unifiedAllowed"))
        }
        states[t]=s
        refresh(t,grokIntent:grokGrant == .legacy ? .regular:.allowFirstRenewal)
        start()
    }
    // Automatic discovery never invokes login or approves a custom path.
    // Turning it off leaves existing connections under individual control.
    @MainActor func setAutomaticConnections(_ enabled:Bool) {
        guard enabled else {
            grokDiscovery = .legacy
            prefs?.removeObject(forKey:Self.unifiedDiscoveryKey)
            prefs?.removeObject(forKey:Self.grokDiscoveryKey)
            automaticClients.removeAll()
            prefs?.removeObject(forKey:Self.automaticKey)
            return
        }
        guard !requestsPaused else {return}
        automaticClients=Set(SubscriptionTool.allCases)
        grokDiscovery = .current
        prefs?.set(true,forKey:Self.unifiedDiscoveryKey)
        prefs?.set(true,forKey:Self.grokDiscoveryKey)
        prefs?.set(automaticClients.map(\.executable).sorted(),forKey:Self.automaticKey)
        discover(userInitiated:true)
        start()
    }
    @MainActor func setAutoDiscovery(_ tool:SubscriptionTool,enabled:Bool) {
        guard automaticClients.contains(tool),!state(tool).enabled else {return}
        if !enabled {disconnect(tool);return}
        guard !requestsPaused else {return}
        states[tool]?.optedOut=false
        prefs?.removeObject(forKey:Self.key(tool,"optOut"))
        discover(userInitiated:true,only:tool)
    }
    var automaticCandidates:[SubscriptionTool] {
        offered.filter { tool in
            let s=state(tool)
            return automaticClients.contains(tool) && !s.manual && !s.rejectedSelection
        }
    }
    @MainActor private func connectDiscovered(only tool:SubscriptionTool?=nil) {
        guard !requestsPaused,automaticConnections else {return}
        let candidates=automaticCandidates
        for offer in offers where (tool == nil || tool==offer.tool) && candidates.contains(offer.tool) {
            connect(offer.tool,offeredPath:offer.path,grokGrant:grokDiscovery)
        }
    }
    // Automatic connections use standard locations only. An existing custom CLI
    // can be offered for repair, never approved by a rescan.
    @MainActor func discover(userInitiated:Bool=false,only tool:SubscriptionTool?=nil) {
        // Changing a single client's opt-in must not grant another client
        // a manual refresh or dismiss its pending program review.
        for t in SubscriptionTool.allCases where tool == nil || tool==t {
            var s=state(t)
            if s.enabled {
                guard !s.busy,!s.signingIn else {continue}
                let current=s.path.flatMap{t.isSafe($0) ? $0.resolvingSymlinksInPath().path:nil}
                if current == nil || current != s.boundPath || s.error == .unsafeCLI || s.error == .missingCLI {
                    let selected=s.manual ? s.path.flatMap{valid(t,$0) ? $0:nil}:nil
                    let found=selected ?? detect(t)
                    let issue:OnlineIssue=found == nil ? .missingCLI:.unsafeCLI
                    if s.replacement != found || s.error != issue {
                        s.reply=nil;s.replacement=found;s.error=issue;states[t]=s
                    }
                }
                continue
            }
            if userInitiated && s.rejectedSelection {
                s.rejectedSelection=false
                if let path=s.path,valid(t,path) {
                    s.error=nil
                    s.requiresReview=needsReview(t,path)
                }
                states[t]=s
            }
            if s.manual {
                // A missing custom path can return, but discovery must never
                // switch it to another installation or approve it automatically.
                if s.error == .missingCLI, let path=s.path, valid(t,path) {
                    s.error=nil
                    s.requiresReview=needsReview(t,path)
                    states[t]=s
                }
                continue
            }
            let found=detect(t)
            if found != s.path || (userInitiated && s.error != nil) {
                s.path=found
                s.requiresReview=needsReview(t,found)
                s.error=nil
                states[t]=s
            }
        }
        if userInitiated {connectDiscovered(only:tool)}
    }
    @MainActor func repair(_ t:SubscriptionTool,confirmed:URL) {
        guard !requestsPaused else {return}
        var s=state(t)
        guard s.enabled,!s.busy,!s.signingIn,let url=s.replacement,
              url.resolvingSymlinksInPath()==confirmed,valid(t,url) else {discover();return}
        // Keep identity binding so a changed account remains quarantined.
        guard bind(t,&s,cli:url,confirmed:confirmed) else {return}
        s.manual=s.manual && s.path==url
        s.path=url;s.replacement=nil
        s.grokSource=nil;s.loginChange=nil;s.grokExpiration=nil
        s.error=nil;s.retry=nil;s.loginMessage=nil
        if !s.manual {prefs?.removeObject(forKey:Self.key(t,"cli"))}
        states[t]=s
        refresh(t)
    }
    var offered:[SubscriptionTool] {
        SubscriptionTool.allCases.filter {state($0).canOffer}
    }
    var offers:[AccountOffer] {
        offered.compactMap { t in
            guard let cli=state(t).path else {return nil}
            return AccountOffer(tool:t,path:cli.resolvingSymlinksInPath().path)
        }
    }
    // Discovery alone preserves a custom location and can miss a replacement
    // at the same path. Check eligibility before committing any setup choices.
    @MainActor func revalidateOffers(_ selected:[AccountOffer])->[AccountOffer] {
        discover()
        for offer in offers where selected.contains(offer) {
            let tool=offer.tool
            var s=state(tool)
            guard let path=s.path else {continue}
            if !valid(tool,path) {s.error = .missingCLI}
            else if needsReview(tool,path) {s.requiresReview=true}
            else {continue}
            states[tool]=s
        }
        return offers.filter(selected.contains)
    }
    #if CANDIDATE_TEST
    @MainActor func connectAvailable() {connectAvailable(offers)}
    #endif
    @MainActor func connectAvailable(_ approved:[AccountOffer]) {
        discover()
        for offer in offers where approved.contains(offer) {
            connect(offer.tool,offeredPath:offer.path)
        }
        start()
    }
    @MainActor func beginLogin(_ t:SubscriptionTool) {
        guard !requestsPaused else {return}
        var s=state(t)
        guard s.offersSignIn,!s.busy,!s.signingIn,let url=s.path,let trusted=s.boundPath else {return}
        guard t.isSafe(url),url.resolvingSymlinksInPath().path==trusted else {
            s.error = .unsafeCLI;states[t]=s;return
        }
        let token=UUID()
        let perform:Login=login ?? {try await LoginFlow.run($0,cli:$1,trustedPath:$2)}
        tickets[t]=token
        s.signingIn=true;s.loginMessage=nil;s.retry=nil;states[t]=s
        loginTasks[t]=Task { @MainActor [weak self] in
            var message:String?
            do {
                try await self?.authorize(t,s,cli:url)
                try Task.checkCancellation()
                guard self?.tickets[t]==token else {return}
                try await perform(t,url,trusted)
            }
            catch OnlineIssue.unsafeCLI {
                guard let self,self.tickets[t]==token,!Task.isCancelled else {return}
                self.loginTasks[t]=nil;self.tickets[t]=nil
                var current=self.state(t)
                current.signingIn=false;current.error = .unsafeCLI;current.reply=nil
                self.states[t]=current
                self.discover()
                return
            }
            catch OnlineIssue.regionRestricted {
                guard let self,self.tickets[t]==token,!Task.isCancelled else {return}
                self.loginTasks[t]=nil; self.tickets[t]=nil
                var current=self.state(t)
                self.prefs?.set(true,forKey:Self.key(t,"regionDenied"))
                current.regionDenied=true;current.signingIn=false;current.error = .regionRestricted; current.reply=nil
                self.states[t]=current
                return
            }
            catch OnlineIssue.timeout {message=L("登录超时，请重试。","Sign-in timed out. Try again.")}
            catch {message=L("登录未完成，请重试。","Sign-in didn’t finish. Try again.")}
            guard !Task.isCancelled,let self,self.tickets[t]==token else {return}
            self.loginTasks[t]=nil
            self.tickets[t]=nil
            var updated=self.state(t)
            updated.signingIn=false
            updated.loginMessage=message
            self.states[t]=updated
            if t == .grok && message != nil {return}
            self.refresh(t,grokIntent:t == .grok ? .afterSignIn:.regular)
        }
    }
    @MainActor func cancelLogin(_ t:SubscriptionTool) {
        var s=state(t)
        guard s.signingIn else {return}
        tickets[t]=nil
        loginTasks.removeValue(forKey:t)?.cancel()
        s.signingIn=false
        s.loginMessage=L("已停止等待，可重新登录。若已在浏览器完成，请检查登录状态。","Touken stopped waiting. Try signing in again, or click Check Sign-In if you finished in your browser.")
        states[t]=s
    }
    @MainActor func refreshDue(at now:Date=Date()) {
        guard !requestsPaused else {return}
        providers.refreshDue(refreshPolicy,at:now)
        discover()
        // Invalidate the old balance even in manual mode or while a read is in flight.
        let grokChange=checkGrokLogin(at:now)
        guard let interval=refreshPolicy.onlineInterval else {return}
        connectDiscovered()
        for t in SubscriptionTool.allCases {
            let s=state(t)
            guard s.enabled,!s.busy,!s.signingIn,s.automatic else {continue}
            if let retry=s.retry,retry>now {continue}
            if t == .grok {
                // A known deadline survives manual mode until the first
                // check. A failed renewal clears it, so it cannot loop.
                if grokChange != s.loginChange || (s.grokQueryExpired && s.grokExpiration != nil) {
                    refresh(t)
                    continue
                }
                if s.error == .expired || s.grokLoginUnsupported {continue}
            }
            let crossed=s.nextReset.map{$0<=now} ?? false
            if (crossed && refreshPolicy == .smart) || now.timeIntervalSince(s.lastAttempt ?? .distantPast)>=interval ||
                (s.lastAttempt ?? .distantPast)>now { refresh(t) }
        }
    }
    @MainActor private func checkGrokLogin(at now:Date=Date())->Date? {
        let s=state(.grok)
        guard s.enabled,let path=s.path else {return nil}
        #if CANDIDATE_TEST
        if testGrokCommand != nil {return nil}
        #endif
        // Unified Grok owns its session, independently of any v1 files.
        guard s.trust == .vendor,s.grokSource != .unified,s.grokSource == .legacy || fetch != nil,
              path.resolvingSymlinksInPath().path==s.boundPath else {return nil}
        let stamp=GrokOnline.loginDate(cli:path)
        // A rewritten login might just be a token renewal. Keep the account
        // binding, but do not show its previous balance until it is verified.
        if let expires=s.grokExpiration,expires<=now,s.reply != nil {
            states[.grok]?.reply=nil
            states[.grok]?.error = .expired
        } else if stamp != s.loginChange,s.reply != nil {states[.grok]?.reply=nil}
        return stamp
    }
    @MainActor func refresh(_ t:SubscriptionTool,checkOriginal:Bool=false) {
        refresh(t,checkOriginal:checkOriginal,grokIntent:.regular)
    }

    @MainActor func restoreGrokQuota() {
        let state=state(.grok)
        guard state.grokQueryExpired,!state.accountChanged else{return}
        refresh(.grok,grokIntent:.allowFirstRenewal)
    }

    // Replacing a legacy binding requires a separate user action. Never
    // treat two different unified accounts as a version migration.
    @MainActor func connectUnifiedGrok() {
        let s=state(.grok)
        guard !requestsPaused,s.enabled,s.grokMigration,!s.busy,!s.signingIn,!s.accountChanged,
              let path=s.path,let trusted=s.boundPath,path.resolvingSymlinksInPath().path==trusted,
              valid(.grok,path),!needsReview(.grok,path) else {return}
        refresh(.grok,grokIntent:.migrate)
    }

    private enum GrokIntent {case regular,allowFirstRenewal,afterSignIn,migrate}
    @MainActor private func refresh(_ t:SubscriptionTool,checkOriginal:Bool=false,grokIntent:GrokIntent) {
        guard !requestsPaused else {return}
        let grokChange=t == .grok ? checkGrokLogin():nil
        var s=state(t)
        guard s.enabled,!s.busy,!s.signingIn,
              !s.accountChanged || (s.identity != nil && (checkOriginal || s.error != .changedAccount)) else {return}
        if s.error == .rateLimited,let retry=s.retry,retry>Date(){return}
        guard let url=s.path,let trusted=s.boundPath,t.isSafe(url),url.resolvingSymlinksInPath().path==trusted else {
            s.reply=nil;s.error=s.path == nil ? .missingCLI:.unsafeCLI;states[t]=s;return
        }
        if t == .grok {s.loginChange=grokChange}
        // Only a user-confirmed migration (or its sign-in step) can replace
        // a legacy identity. A failed request never unbinds the old account.
        let migrating=s.requiresGrokMigration && !s.accountChanged && s.grokSource == .unified &&
            (grokIntent == .migrate || (s.error == .signedOut && (grokIntent == .afterSignIn || checkOriginal)))
        let ticket=UUID()
        let pinned=URL(fileURLWithPath:trusted)
        let read=fetch
        var run:GrokOnline.Run? = t == .grok && read==nil && s.trust == .vendor
            ? GrokOnline.runner(cli:url,target:pinned) : nil
        var useSession=read==nil
        var renew:@Sendable (String,Bool) async throws -> Void = { identity,rejected in
            try await GrokOnline.renew(cli:url,trusted:pinned,file:GrokOnline.authLocation(cli:url),
                                       binding:identity,rejected:rejected)
        }
        #if CANDIDATE_TEST
        if let testGrokRenew,read != nil {useSession=true;renew=testGrokRenew}
        if t == .grok,let testGrokCommand,read != nil {useSession=true;run=testGrokCommand}
        #endif
        let renewal = t == .grok && grokIntent != .afterSignIn && s.trust == .vendor && (!s.accountChanged || checkOriginal)
            ? GrokOnline.Renewal(allowFirstCheck:grokIntent == .allowFirstRenewal,perform:renew) : nil
        tickets[t]=ticket
        s.busy=true;s.lastAttempt=Date();states[t]=s
        pending[t]=Task { @MainActor [weak self] in
            let result:Result<OnlineReport,OnlineIssue>
            var session:GrokOnline.CheckedQuota?
            var rejected:Date?
            var source=s.grokSource
            do {
                try await self?.authorize(t,s,cli:url)
                try Task.checkCancellation()
                guard self?.tickets[t]==ticket else {return}
                let report:OnlineReport
                if let read,t != .grok || !useSession {
                    report=try await read(t,url)
                }else{
                    // Execute the authorized target, not a mutable symlink.
                    switch t {
                    case .copilot:report=try await CopilotOnline.fetch(cli:pinned)
                    case .codex:report=try await CodexOnline.fetch(cli:pinned)
                    case .antigravity:report=try await GoogleQuota.fetch(cli:pinned,checkLogin:true)
                    case .grok:
                        if let run,try await GrokOnline.unified(run) {
                            source = .unified
                            if s.requiresGrokMigration && !migrating {
                                throw s.accountChanged ? OnlineIssue.changedAccount:OnlineIssue.grokReconnect
                            }
                            report=try await GrokOnline.checkUnified(binding:migrating ? nil:s.identity,run:run)
                            if migrating && report.identity==nil {throw OnlineIssue.malformed}
                        } else {
                            guard !migrating else {throw OnlineIssue.unsafeCLI}
                            source = .legacy
                            let checked=try await GrokOnline.check(cli:url,binding:s.identity,renewal:renewal,
                                read:read.map { fetch in { @Sendable _ in try await fetch(.grok,url) } })
                            session=checked
                            report=checked.report
                        }
                    }
                }
                guard t.isSafe(url),url.resolvingSymlinksInPath().path==trusted else {throw OnlineIssue.unsafeCLI}
                result = .success(report)
            }
            catch let failure as GrokOnline.Rejection {
                rejected=failure.modified
                result = .failure(failure.issue)
            }
            catch {result = .failure(error as? OnlineIssue ?? .unavailable)}
            guard !Task.isCancelled,let self,self.tickets[t]==ticket else {return}
            if t == .grok {
                self.states[t]?.grokSource=source
                if source == .unified {
                    self.states[t]?.loginChange=nil
                    self.states[t]?.grokExpiration=nil
                    if grokIntent == .afterSignIn,case .failure(.signedOut)=result {
                        self.states[t]?.loginMessage=L("Grok 仍未确认登录。请检查终端中的账号，或查看官网用量。","Grok still reports you’re signed out. Check your account in Terminal or view usage online.")
                    }
                    self.finish(t,result,migratingGrok:migrating)
                    if case .failure(.unsafeCLI)=result {self.discover()}
                    return
                }
            }
            if t == .grok,case let .failure(issue)=result {
                if let rejected {self.states[t]?.loginChange=rejected}
                // A legacy login may finish without updating auth.json.
                if (grokIntent == .afterSignIn || s.grokLoginUnsupported) && (issue == .expired || issue == .signedOut) {
                    self.finish(t,.failure(.unsupportedCLI))
                    return
                }
            }
            if t == .grok,case .success=result {
                // Compare against the post-renewal stamp. Any later change
                // during billing must still invalidate the reading.
                guard GrokOnline.loginDate(cli:url)==(session?.modified ?? s.loginChange) else {
                    self.finish(t,.failure(.unavailable))
                    return
                }
                if let session {
                    self.states[t]?.loginChange=session.modified
                    self.states[t]?.grokExpiration=session.expires
                }
            }
            self.finish(t,result)
            if case .failure(.unsafeCLI)=result {self.discover()}
        }
    }
    @MainActor private func finish(_ t:SubscriptionTool,_ result:Result<OnlineReport,OnlineIssue>,migratingGrok:Bool=false) {
        var s=state(t)
        s.busy=false;s.checked=Date();s.retry=nil
        pending[t]=nil;tickets[t]=nil
        switch result {
        case let .success(r):
            let replacingLegacy=migratingGrok && s.requiresGrokMigration && r.identity?.hasPrefix("grok2:")==true
            if let id=s.identity,id != r.identity,!replacingLegacy {s.error = .changedAccount;s.reply=nil}
            else if t == .codex && codexSnapshotQuarantined && r.identity == nil {
                s.error = .changedAccount;s.reply=nil
            }
            else if r.identity?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == true ||
                r.observed>Date() || r.observed<(s.reply?.observed ?? .distantPast) ||
                Date().timeIntervalSince(r.observed)>=OnlineWindow.validity || r.windows.contains(where:{
                !$0.remaining.isFinite || !(0...1).contains($0.remaining)
            }) {s.error = .malformed;s.reply=nil}
            else {
                s.loginMessage=nil;s.error=nil;s.reply=r;s.identity=r.identity
                if t == .codex && codexSnapshotQuarantined && r.identity != nil {
                    setCodexCutoff(Date())
                }
                s.regionDenied=false;s.accountChanged=false
                prefs?.removeObject(forKey:Self.key(t,"accountChanged"))
                prefs?.removeObject(forKey:Self.key(t,"regionDenied"))
                prefs?.set(r.identity,forKey:Self.key(t,"binding"))
            }
        case let .failure(error):
            if t == .grok {s.grokExpiration=nil}
            if t.isGoogle && error == .regionRestricted {
                s.regionDenied=true
                prefs?.set(true,forKey:Self.key(t,"regionDenied"))
            }
            let restricted=s.regionDenied
            s.error=restricted && error == .signedOut ? .regionRestricted:error
            if restricted && error == .signedOut && s.loginMessage == nil {
                s.loginMessage=L("agy 仍未登录。上次授权因地区限制被拒绝，请核对 Google 账号所属地区。","agy is still signed out. Google denied authorization due to a region restriction. Check your Google account’s region.")
            }
            s.reply=nil
            if error == .rateLimited {s.retry=Date().addingTimeInterval(300)}
        }
        if s.error == .changedAccount {
            s.accountChanged=true
            if t == .codex {setCodexCutoff(.distantFuture)}
            prefs?.set(true,forKey:Self.key(t,"accountChanged"))
        }
        states[t]=s
    }
}
