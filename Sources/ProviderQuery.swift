import Foundation
import CryptoKit

// One observation for an explicitly supplied credential. No local credential
// discovery, HTTP cache, account names, history writes or automatic retries.
struct ProviderQuery: Sendable {
    enum Provider: String, CaseIterable, Codable, Sendable {
        case go = "opencode-go", kilo
    }
    enum Issue: String, Error, Equatable, Sendable {
        case credential, expired, denied, limited, changed, malformed, stale, timeout, unavailable, cancelled
    }
    struct Binding: Codable, Equatable, Sendable {
        let kind: String
        let scope: String
        let key: String?       // SHA-256 of the public Go key ID, never the credential
        let expires: Date?
    }
    struct Window: Equatable, Sendable {
        let period: String
        let label: String
        let used: Int
        let remaining: Int
        let reset: Date
        let expires: Date
        let limited: Bool
    }
    struct Balance: Equatable, Sendable {
        let credits: Double
        let isDepleted: Bool
    }
    struct Report: Equatable, Sendable {
        let binding: Binding
        let observed: Date
        let expires: Date      // Each window can expire earlier, at its reset.
        let windows: [Window]
        let balance: Balance?
    }

    typealias OnBind = @Sendable (Binding) async -> Void
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let now: @Sendable () -> Date
    private let timeout: Duration
    private let send: Transport

    init(now: @escaping @Sendable () -> Date, timeout: Duration = .seconds(15), send: @escaping Transport) {
        self.now = now
        self.timeout = timeout
        self.send = send
    }

    static func read(_ provider: Provider, token: String, expected: Binding? = nil,
                     onBind: @escaping OnBind = { _ in }) async throws -> Report {
        let reader = ProviderQuery(now: {Date()}, send: {try await http($0)})
        return try await reader.query(provider, token: token, expected: expected, onBind: onBind)
    }

    func query(_ provider: Provider, token: String, expected: Binding? = nil,
               onBind: @escaping OnBind = { _ in }) async throws -> Report {
        do {
            try check(expected?.expires)
            guard token.utf8.count <= 16384 else { throw Issue.credential }
            // All three Go calls share this deadline. A cancelled owner also
            // cancels the URLSession task and discards any in-flight result.
            let result = try await withThrowingTaskGroup(of: Report.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    switch provider {
                    case .go: return try await go(token, expected, onBind)
                    case .kilo: return try await kilo(token, expected, onBind)
                    }
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw Issue.timeout
                }
                guard let first = try await group.next() else { throw Issue.cancelled }
                return first
            }
            try check(result.binding.expires)
            let time = now()
            guard result.observed <= time, time < result.expires,
                  result.windows.allSatisfy({time < $0.expires}) else { throw Issue.stale }
            return result
        } catch {
            if Task.isCancelled || error is CancellationError { throw Issue.cancelled }
            if let issue = error as? Issue { throw issue }
            if (error as? URLError)?.code == .timedOut { throw Issue.timeout }
            // Transport and decoder errors can embed response text or headers.
            throw Issue.unavailable
        }
    }

    private func check(_ expiry: Date?) throws {
        try Task.checkCancellation()
        if let expiry, now() >= expiry { throw Issue.expired }
    }

    private enum Endpoint: String {
        case me = "https://opencode.ai/console/api/v2/me"
        case usage = "https://opencode.ai/inference/go/v1/usage"
        case profile = "https://ai-gateway.kilo.ai/api/v1/profile"
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let maxBytes = 64 * 1024
    private static let ttl: TimeInterval = 300

    private static func http(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Issue.unavailable }
        try checkResponse(http, request)
        var data = Data()
        for try await byte in stream {
            guard data.count < maxBytes else { throw Issue.malformed }
            data.append(byte)
        }
        return (data, http)
    }

    private static func checkResponse(_ response: HTTPURLResponse, _ request: URLRequest) throws {
        guard response.url == request.url else { throw Issue.unavailable }
        switch response.statusCode {
        case 200: break
        case 401: throw Issue.expired
        case 403: throw Issue.denied
        case 429: throw Issue.limited
        default: throw Issue.unavailable
        }
        guard let type = response.value(forHTTPHeaderField: "Content-Type"),
              type.lowercased().wholeMatch(of: #/application/json\s*(?:;.*)?/#) != nil else { throw Issue.malformed }
        if let raw = response.value(forHTTPHeaderField: "Content-Length") {
            guard let length = Int(raw), (0...maxBytes).contains(length) else { throw Issue.malformed }
        }
    }

    private typealias Object = [String:Any]
    private typealias Reading = (body: Object, observed: Date)
    private func get(_ endpoint: Endpoint, _ token: String, _ expiry: Date?) async throws -> Reading {
        var request = URLRequest(url: URL(string:endpoint.rawValue)!, cachePolicy:.reloadIgnoringLocalCacheData,
                                 timeoutInterval:15)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField:"Authorization")
        request.setValue("application/json", forHTTPHeaderField:"Accept")
        request.setValue("no-store, no-cache", forHTTPHeaderField:"Cache-Control")
        try check(expiry)
        let (data, response) = try await send(request)
        try check(expiry)
        try Self.checkResponse(response, request)
        let fmt = Self.formatter("EEE, dd MMM yyyy HH:mm:ss 'GMT'")
        let time = now()
        guard let date = response.value(forHTTPHeaderField:"Date"),
              let observed = fmt.date(from:date), fmt.string(from:observed) == date,
              observed <= time, time < observed + Self.ttl,
              (response.value(forHTTPHeaderField:"Age") ?? "0") == "0" else { throw Issue.stale }
        guard data.count <= Self.maxBytes, let object = Self.json(data) else { throw Issue.malformed }
        return (try Self.measured(object), observed)
    }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.timeZone = .gmt
        fmt.dateFormat = pattern
        fmt.isLenient = false
        return fmt
    }

    private static func instant(_ raw: Any?) throws -> Date {
        guard let text = raw as? String, let match = text.wholeMatch(of:
            #/([0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9])(?:\.([0-9]{1,9}))?(Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])/#
        ), let second = formatter("yyyy-MM-dd'T'HH:mm:ssXXXXX").date(from:String(match.1) + match.3) else {
            throw Issue.malformed
        }
        return second + (match.2.flatMap {Double("0." + $0)} ?? 0)
    }

    private static func json(_ data: Data) -> Object? {
        guard !data.contains(0), String(data:data,encoding:.utf8) != nil else { return nil }
        return (try? JSONSerialization.jsonObject(with:data)) as? Object
    }
    // Foundation bridges JSON numbers and booleans through NSNumber. A
    // missing credit balance or a boolean false must never become zero.
    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }
    private static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
    private static func measured(_ value: Any?) throws -> Object {
        guard let object = value as? Object, object["error"] == nil else { throw Issue.malformed }
        for key in ["official","verified"] where object[key] != nil {
            guard boolean(object[key]) == true else { throw Issue.malformed }
        }
        for key in ["estimated","isEstimated","is_estimated","isEstimate","projected","stale","cached"] where object[key] != nil {
            guard boolean(object[key]) == false else { throw Issue.malformed }
        }
        if let source = object["source"] {
            guard let name = source as? String,
                  !["estimat","project","cache"].contains(where:name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased().hasPrefix)
            else { throw Issue.malformed }
        }
        return object
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data:data).map {String(format:"%02x",$0)}.joined()
    }

    private func bind(_ kind: String, actor: String, group: String?, key: String?, expires: Date?,
                      expected: Binding?, onBind: OnBind) async throws -> Binding {
        // The provider adapter hashes this same JSON array, including
        // the literal null for a personal Kilo account.
        let scope = String(Self.digest(try JSONEncoder().encode([kind,actor,group])).prefix(24))
        if let expected {
            guard expected.kind == kind, expected.scope == scope, expected.key == key else { throw Issue.changed }
        }
        let cutoff = [expected?.expires, expires].compactMap{$0}.min()
        try check(cutoff)
        let result = Binding(kind:kind,scope:scope,key:key,expires:cutoff)
        // Pin a verified identity even if reading the subsequent meter fails.
        await onBind(result)
        try check(cutoff)
        return result
    }

    // https://opencode.ai/console/api/v2/openapi.json defines credential.user
    // for personal_key and credential.service_account for service_key.
    private func goIdentity(_ token: String, _ expected: Binding?, _ onBind: OnBind) async throws -> (Binding, Date) {
        let (body, observed) = try await get(.me, token, expected?.expires)
        let credential = try Self.measured(body["credential"])
        let workspace = try Self.measured(body["workspace"])
        guard let kind = credential["kind"] as? String, ["personal_key","service_key"].contains(kind),
              let group = workspace["id"] as? String, group.utf8.count <= 64,
              group.wholeMatch(of:#/(?:org|wrk)_[a-zA-Z0-9_]+/#) != nil,
              let key = credential["key_id"] as? String, key.utf8.count <= 64,
              key.wholeMatch(of:#/(?:sk|key)_[a-zA-Z0-9_]+/#) != nil else { throw Issue.malformed }
        let member = kind == "personal_key"
        let account = try Self.measured(credential[member ? "user" : "service_account"])
        guard let actor = account["id"] as? String, actor.utf8.count <= 64,
              actor.wholeMatch(of:member ? #/(?:user|acc)_[a-zA-Z0-9_]+/# : #/svcacct_[a-zA-Z0-9_]+/#) != nil
        else { throw Issue.malformed }
        let expiry = credential["expires_at"]
        let expires = expiry is NSNull ? nil : try Self.instant(expiry)
        let binding = try await bind(member ? "workspace-member" : "workspace-service",
                                     actor:actor,group:group,key:Self.digest(Data(key.utf8)),expires:expires,
                                     expected:expected,onBind:onBind)
        return (binding, observed)
    }

    private func go(_ token: String, _ expected: Binding?, _ onBind: OnBind) async throws -> Report {
        guard token.wholeMatch(of:#/oc_sk_[a-zA-Z0-9_-]+/#) != nil else { throw Issue.credential }
        let (before, start) = try await goIdentity(token, expected, onBind)
        let (body, observed) = try await get(.usage, token, before.expires)
        let usage = try Self.measured(body["usage"])
        let (binding, end) = try await goIdentity(token, before, onBind)
        let time = now()
        let expires = min(binding.expires ?? .distantFuture, min(start,observed,end) + Self.ttl)
        guard max(start,observed,end) <= time, time < expires else { throw Issue.stale }
        let periods = [("rolling",L("5 小时","5 hours"),5),("weekly",L("每周","Weekly"),7*24),("monthly",L("账单月","Billing month"),32*24)]
        let windows = try periods.map { period,label,hours -> Window in
            let meter = try Self.measured(usage[period])
            guard let value = Self.number(meter["percent"]), let used = Int(exactly:value), (0...100).contains(used),
                  let status = meter["status"] as? String,
                  status == "ok" || (status == "rate-limited" && used == 100) else { throw Issue.malformed }
            let reset = try Self.instant(meter["resetsAt"])
            // HTTP Date omits the fractional part of the server time.
            guard time < reset, reset < observed + TimeInterval(hours * 3600 + 1) else { throw Issue.stale }
            return Window(period:period,label:label,used:used,remaining:100-used,reset:reset,
                          expires:min(expires,reset),limited:status == "rate-limited")
        }
        return Report(binding:binding,observed:observed,expires:expires,windows:windows,balance:nil)
    }

    private static func kiloID(_ raw: Any?) -> String? {
        guard let id = raw as? String, id.wholeMatch(of:#/[a-zA-Z0-9_-]{1,256}/#) != nil else { return nil }
        return id
    }

    // JWT hints reject obvious token mix-ups before transmission. Only Kilo's
    // profile endpoint authenticates the caller and supplies the account ID.
    private static func kiloGrant(_ token: String) throws -> (String?, Date) {
        guard let jwt = token.wholeMatch(of:#/[a-zA-Z0-9_-]+\.([a-zA-Z0-9_-]+)\.[a-zA-Z0-9_-]+/#) else {
            throw Issue.credential
        }
        var encoded = jwt.1.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        encoded += String(repeating:"=",count:(4 - encoded.utf8.count % 4) % 4)
        guard let payload = Data(base64Encoded:encoded), let claims = json(payload),
              claims["iss"] as? String == "https://uts.kiloapps.io",
              claims["scope"] as? String == "kilo-gateway:profile.read",
              let seconds = number(claims["exp"]), Int(exactly:seconds) != nil, abs(seconds) <= 9_007_199_254_740_991
        else { throw Issue.credential }
        if let subject = claims["sub"] {
            guard let id = subject as? String, !id.isEmpty, !id.hasPrefix("bot-sa-") else { throw Issue.credential }
        }
        let org = kiloID(claims["org"])
        guard claims["org"] == nil || claims["org"] is NSNull || org != nil else { throw Issue.credential }
        return (org, Date(timeIntervalSince1970:seconds))
    }

    private func kilo(_ token: String, _ expected: Binding?, _ onBind: OnBind) async throws -> Report {
        let (approved, expiry) = try Self.kiloGrant(token)
        let (body, observed) = try await get(.profile, token, min(expected?.expires ?? .distantFuture,expiry))
        let account = try Self.measured(body["account"])
        guard let actor = Self.kiloID(account["id"]) else { throw Issue.malformed }
        var group: String?
        if !(body["organization"] is NSNull) {
            let org = try Self.measured(body["organization"])
            guard let id = Self.kiloID(org["id"]) else { throw Issue.malformed }
            group = id
        }
        guard approved == group else { throw Issue.changed }
        let binding = try await bind(group == nil ? "personal" : "organization",actor:actor,group:group,
                                     key:nil,expires:expiry,expected:expected,onBind:onBind)
        let balance = try Self.measured(body["balance"])
        guard let credits = Self.number(balance["credits"]), let depleted = Self.boolean(balance["isDepleted"]),
              depleted == (credits <= 0) else { throw Issue.malformed }
        return Report(binding:binding,observed:observed,expires:min(binding.expires ?? expiry,observed + Self.ttl),
                      windows:[],balance:Balance(credits:credits,isDepleted:depleted))
    }
}
