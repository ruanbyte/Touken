// Adapted from CodeBurn CodexSubscriptionService and CodexCredentialStore.
// Copyright (c) 2026 AgentSeal, MIT. No credential persistence or OAuth refresh.
import Foundation
import CryptoKit

/// One explicit file selection. Only non-secret connection state lasts between
/// reads. The digest binds subsequent GETs to the exact file initially approved.
public struct CodexQuotaConnection: Sendable {
    public enum Issue: Error { case invalidFile, changed, expired, identity, malformed, offline, limited }
    private typealias Object = [String:Any]
    private let file:URL
    private let fingerprint:Data
    private let user:String
    private let workspace:String
    private let grant:QuotaIdentity
    /// Stable across login renewal. Only this opaque value, not either ID, is stored.
    public var accountBinding: Data {
        Data(SHA256.hash(data:Data(("codex-v1" + "\0" + user + "\0" + workspace).utf8)))
    }
    public let expires:Date
    public var workspaceLabel:String { String(workspace.suffix(6)) }
    public private(set) var monitor = QuotaMonitor()

    private static func checkedObject(_ data:Data) throws -> Object {
        let (root, fields) = try EvidenceJSON.object(data,depthLimit:12)
        func count(_ value:Any) -> Int {
            if let obj = value as? Object { return obj.values.reduce(obj.count) { $0 + count($1) } }
            if let arr = value as? [Any] { return arr.reduce(0) { $0 + count($1) } }
            return 0
        }
        guard fields == count(root) else { throw Issue.malformed }
        return root
    }

    private static func read(_ url:URL) throws -> (digest:Data,access:String,account:String) {
        guard url.lastPathComponent == "auth.json",
              let data = try? SelectedFile.read(url,extension:"json",limit:65536),
              let root = try? checkedObject(data),
              root["auth_mode"] == nil || root["auth_mode"] as? String == "chatgpt",
              let tokens = root["tokens"] as? Object,
              let workspace = try? tokens.token("account_id"),
              let access = tokens["access_token"] as? String,
              (16...32768).contains(access.utf8.count),
              access.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || [45,46,95].contains($0) })
        else { throw Issue.invalidFile }
        return (Data(SHA256.hash(data:data)),access,workspace)
    }

    public init(selectedFile:URL, now:Date = Date(), requiring binding:Data? = nil) throws {
        let snapshot = try Self.read(selectedFile)
        // Unverified claims are only preflight constraints. A successful TLS
        // response must independently identify the same user and workspace.
        let parts = snapshot.access.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { throw Issue.invalidFile }
        var encoded = String(parts[1]).replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        encoded += String(repeating:"=",count:(4 - encoded.count % 4) % 4)
        guard let payload = Data(base64Encoded:encoded), let claims = try? Self.checkedObject(payload),
              let exp = try? claims.time("exp"),
              let auth = claims["https://api.openai.com/auth"] as? Object,
              let subject = try? auth.token("chatgpt_user_id"),
              auth["chatgpt_account_id"] as? String == snapshot.account,
              let identity = QuotaIdentity(user:subject,workspace:snapshot.account)
        else { throw Issue.identity }
        guard now < exp else { throw Issue.expired }
        file = selectedFile
        fingerprint = snapshot.digest
        user = subject
        workspace = snapshot.account
        expires = exp
        grant = identity
        if let binding, binding != accountBinding { throw Issue.identity }
        monitor.select(identity)
    }

    private func access(at time:Date) throws -> String {
        guard time < expires else { throw Issue.expired }
        guard let current = try? Self.read(file), current.digest == fingerprint else { throw Issue.changed }
        return current.access
    }

    #if DEBUG
    public func simulatedRead(_ stub:URLProtocol.Type) async throws -> Self {
        try await refreshed(using:OpenRouterClient(testProtocol:stub),now:{ Date() })
    }
    #endif

    public func refreshed() async throws -> Self {
        try await refreshed(using:OpenRouterClient(), now:{ Date() })
    }

    func refreshed(using client:OpenRouterClient, now:@Sendable () -> Date) async throws -> Self {
        try Task.checkCancellation()
        var next = self
        let start = now()
        guard let ticket = next.monitor.begin(at:start) else { throw Issue.identity }
        let response:Data
        do {
            response = try await client.codexUsage(workspace:workspace,access:access(at:start))
        } catch let error as OpenRouterClient.Issue {
            switch error {
            case .unauthorized, .forbidden: throw Issue.expired
            case .rateLimited, .retryAt: throw Issue.limited
            case .offline, .timeout: throw Issue.offline
            default: throw Issue.malformed
            }
        }
        try Task.checkCancellation()
        let end = now()
        _ = try access(at:end)
        let projection = try project(response)
        guard next.monitor.receive(projection,for:ticket,verified:grant,at:end) else { throw Issue.malformed }
        return next
    }

    /// Convert the primary Codex rate_limit only. Never add model-specific
    /// limits, credits, or spend-control percentages to a token allowance.
    private func project(_ data:Data) throws -> Data {
        let root = try Self.checkedObject(data)
        guard root["user_id"] as? String == user, root["account_id"] as? String == workspace
        else { throw Issue.identity }
        func flag(_ object:Object,_ name:String) throws -> Bool {
            guard let value = object[name] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID()
            else { throw Issue.malformed }
            return value.boolValue
        }
        guard let limits = root["rate_limit"] as? Object else { throw Issue.malformed }
        let allowed = try flag(limits,"allowed")
        let reached = try flag(limits,"limit_reached")
        var bucket:Object = ["limitId":"codex"]
        if let spend = root["spend_control"] as? Object {
            bucket["spendControlReached"] = try flag(spend,"reached")
        } else if root["spend_control"] != nil && !(root["spend_control"] is NSNull) {
            throw Issue.malformed
        }
        for obj in [root,limits] where obj["individual_limit"] != nil && !(obj["individual_limit"] is NSNull) {
            bucket["individualLimit"] = true
        }
        for slot in ["primary","secondary"] {
            guard let item = limits[slot+"_window"], !(item is NSNull) else { continue }
            guard let window = item as? Object else { throw Issue.malformed }
            let seconds = try window.integer("limit_window_seconds")
            guard seconds > 0, seconds % 60 == 0 else { throw Issue.malformed }
            bucket[slot] = ["usedPercent":try window.integer("used_percent"),"windowDurationMins":seconds/60,
                            "resetsAt":try window.integer("reset_at")]
        }
        guard bucket["primary"] != nil || bucket["secondary"] != nil else { throw Issue.malformed }
        return try JSONSerialization.data(withJSONObject:["accountId":workspace,
            "ordinaryUsageAllowed":allowed && !reached,"rateLimits":bucket])
    }
}
