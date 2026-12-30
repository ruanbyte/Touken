import Foundation

/// Encoded only for the channel's Keychain item. Never serialize it as preferences.
struct PushDestination: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let channel: PhoneChannel
    fileprivate let key: String
    fileprivate let chatID: Int64?

    init(channel: PhoneChannel, key: String, chatID: Int64? = nil) {
        self.channel = channel
        self.key = key
        self.chatID = chatID
    }

    var description: String { "PushDestination(redacted)" }
    var debugDescription: String { description }

    // Revalidate even after decoding from Keychain. Only canonical ASCII path segments.
    fileprivate var valid: Bool {
        switch channel {
        case .bark:
            return chatID == nil && key.wholeMatch(of: #/[A-Za-z0-9_-]{8,128}/#) != nil
        case .wechat:
            // Turbo documents the SCT prefix, not a numeric fourth character.
            // Keep the bounded, path-safe suffix. Pairing still requires a delivered code.
            return chatID == nil && key.wholeMatch(of: #/SCT[A-Za-z0-9_-]{9,161}/#) != nil
        case .telegram:
            return (chatID ?? 0) > 0 && AlertTransport.botID(key) != nil
        }
    }
}

struct AlertTransport: Sendable {
    enum Issue: LocalizedError {
        case input, busy, expired, unavailable, cancelled
        var errorDescription: String? {
            switch self {
            case .input: return L("请检查推送地址或密钥。","Check the push address or key.")
            case .busy: return L("此机器人已在使用或有积压消息，请通过 BotFather 另建专用机器人。","This bot is in use or has a backlog. Create a dedicated bot with BotFather.")
            case .expired: return L("配对已超时，请重新开始。","Pairing timed out. Start again.")
            case .unavailable: return L("暂时无法验证，请检查网络或稍后重试。","Couldn’t verify. Check the network or try later.")
            case .cancelled: return L("已取消配对。","Pairing cancelled.")
            }
        }
    }

    typealias Request = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let request: Request
    private static let responseLimit = 256 * 1024
    private static let barkBase = "https://api.day.app/"

    init() {
        #if CANDIDATE_TEST
        request = { _ in throw Issue.unavailable }
        #else
        request = { try await Self.http($0) }
        #endif
    }
    init(request: @escaping Request) { self.request = request }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func http(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.expectedContentLength <= responseLimit else {
            throw Issue.unavailable
        }
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < responseLimit else { throw Issue.unavailable }
            bytes.append(byte)
        }
        return (bytes, http)
    }

    private func post(_ address: String, data: Data, form: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: address), data.count <= 64 * 1024 else { throw Issue.input }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.httpBody = data
        req.setValue(form ? "application/x-www-form-urlencoded" : "application/json", forHTTPHeaderField: "Content-Type")
        try Task.checkCancellation()
        let (bytes, response) = try await request(req)
        guard response.url == url, !(300..<400).contains(response.statusCode),
              bytes.count <= Self.responseLimit else { throw Issue.unavailable }
        return (bytes, response)
    }

    // Read literal fields from Bark's Copy button. Never invoke a shell,
    // fetch the pasted URL, or forward any example parameters.
    static func barkDevice(in input:String)->String? {
        guard input.utf8.count<=4096 else {return nil}
        let value=input.trimmingCharacters(in:.whitespacesAndNewlines)
        var address=value
        var payload:String?
        if value.hasPrefix("curl ") {
            var rest=value[...]
            func token()->String? {
                while let c=rest.first,c.isWhitespace || c=="\\" {rest.removeFirst()}
                guard let first=rest.first else {return nil}
                if rest.hasPrefix("$'") {rest.removeFirst()}
                if let q=rest.first,q=="'" || q=="\"" {
                    rest.removeFirst()
                    guard let end=rest.firstIndex(of:q) else {return nil}
                    let result=String(rest[..<end])
                    rest=rest[rest.index(after:end)...]
                    return result
                }
                guard first != "$" else {return nil}
                let part=rest.prefix{!$0.isWhitespace && $0 != "\\"}
                rest=rest.dropFirst(part.count)
                return String(part)
            }
            guard token()=="curl" else {return nil}
            var url:String?
            while !rest.isEmpty {
                guard let arg=token() else {return nil}
                switch arg {
                case "-X","--request":
                    guard let verb=token(),["GET","POST"].contains(verb) else {return nil}
                case "-H","--header":
                    guard let h=token(),h.lowercased().hasPrefix("content-type:") else {return nil}
                case "-d","--data","--data-raw","--json":
                    guard let field=token(),!field.hasPrefix("@") else {return nil}
                    if field.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("{") {
                        guard payload==nil else {return nil}
                        payload=field
                    } else if !field.contains("=") || field.lowercased().contains("device_key") {return nil}
                default:
                    guard url==nil,arg.hasPrefix(barkBase) else {return nil}
                    url=arg
                }
            }
            guard let url else {return nil}
            address=url
        }
        guard address.hasPrefix(barkBase),!address.contains(where:{"#\\\r\n;|$".contains($0)}) else {return nil}
        let segments=address.dropFirst(barkBase.count).split(separator:"?",maxSplits:1,omittingEmptySubsequences:false)
        if segments.count==2 {
            let allowed:Set<String>=["title","subtitle","body","group","ttl","sound","badge","level","isArchive"]
            guard let query=URLComponents(string:"https://api.day.app/?"+segments[1])?.queryItems,
                  !query.isEmpty,query.allSatisfy({allowed.contains($0.name)}) else {return nil}
        }
        let parts=segments[0].split(separator:"/",omittingEmptySubsequences:false)
        guard (1...4).contains(parts.count),let first=parts.first else {return nil}
        let key:String
        if first=="push" {
            guard parts.count==1,let payload,
                  let object=try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? [String:Any],
                  let device=object["device_key"] as? String,object["device_keys"]==nil,
                  payload.components(separatedBy:"\"device_key\"").count==2,
                  !payload.contains("\\u") else {return nil}
            key=device
        } else {
            guard payload?.contains("device_key") != true else {return nil}
            key=String(first)
        }
        return PushDestination(channel:.bark,key:key).valid ? key:nil
    }

    func prepare(_ channel: PhoneChannel, input: String, link: @escaping @Sendable (URL) -> Void) async throws -> PushDestination {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= (channel == .bark ? 4096:2048) else { throw Issue.input }
        guard !Task.isCancelled else { throw Issue.cancelled }
        if channel == .telegram {
            do { return try await pair(value, link: link) }
            catch {
                // Network and decoding errors can contain the token, identifiers or response data.
                if Task.isCancelled { throw Issue.cancelled }
                throw (error as? Issue) ?? Issue.unavailable
            }
        }
        let key:String
        if channel == .bark {
            guard let device=Self.barkDevice(in:value) else {throw Issue.input}
            key=device
        } else {key=value}
        let target = PushDestination(channel: channel, key: key)
        guard target.valid else { throw Issue.input }
        return target
    }

    private struct Reply: Decodable {
        let code: Int?
        let message: String?
        let data: Receipt?
        struct Receipt: Decodable { let errno: Int?; let error: String? }

        // Different Turbo/Bark versions report limits and revoked keys as
        // business errors under HTTP 200. Never persist or display their text.
        var rejection: PushResult {
            let detail = ((message ?? "") + (data?.error ?? "")).lowercased()
            if ["超过每日","每日上限","次数上限","超过限制","达到上限","频率限制","过于频繁",
                "rate limit","too many requests","quota exceeded"].contains(where:detail.contains) {
                return .limited(3600)
            }
            if ["未绑定","未关注","无效","不存在","已重置","invalid key","invalid device","invalid sendkey",
                "device not found","unregistered","baddevicetoken"].contains(where:detail.contains) {
                return .invalid
            }
            return .unknown
        }
    }

    private struct BotReply<T: Decodable>: Decodable {
        let ok: Bool
        let result: T?
        let error_code: Int?
        let parameters: Parameters?
        struct Parameters: Decodable { let retry_after: Int? }
    }
    private struct User: Decodable {
        let id: Int64
        let is_bot: Bool
        let username: String?
    }
    private struct Chat: Decodable {
        let type: String
        let id: Int64
    }
    private struct Message: Decodable {
        let chat: Chat
        let from: User?
        let text: String?
        let date: Int64?
    }
    private struct Update: Decodable { let message: Message? }
    private struct Hook: Decodable { let url: String }

    fileprivate static func botID(_ token: String) -> Int64? {
        guard token.wholeMatch(of: #/[1-9][0-9]{3,18}:[A-Za-z0-9_-]{20,128}/#) != nil else { return nil }
        return Int64(token.prefix(while: { $0 != ":" }))
    }

    private func telegram<T: Decodable>(_ key: String, _ method: String, data: Data = Data("{}".utf8)) async throws -> T {
        let (bytes, response) = try await post("https://api.telegram.org/bot\(key)/\(method)", data:data)
        let reply = try? JSONDecoder().decode(BotReply<T>.self, from: bytes)
        if response.statusCode == 409 || reply?.error_code == 409 { throw Issue.busy }
        if [401,403,404].contains(response.statusCode) { throw Issue.input }
        guard response.statusCode == 200, reply?.ok == true, let result = reply?.result else { throw Issue.unavailable }
        return result
    }

    private func pair(_ key: String, link: @escaping @Sendable (URL) -> Void) async throws -> PushDestination {
        guard let id = Self.botID(key) else { throw Issue.input }
        let bot: User = try await telegram(key, "getMe")
        guard bot.is_bot, bot.id == id, let name = bot.username,
              name.wholeMatch(of: #/[A-Za-z0-9_]{5,32}/#) != nil else { throw Issue.input }
        let hook: Hook = try await telegram(key, "getWebhookInfo")
        guard hook.url.isEmpty else { throw Issue.busy }
        let nonce = UUID().uuidString
        guard let url = URL(string: "https://t.me/\(name)?start=\(nonce)") else { throw Issue.input }
        try Task.checkCancellation()
        let earliest = Int64(Date().timeIntervalSince1970) - 10
        let end = ContinuousClock.now.advanced(by: .seconds(120))
        link(url)
        // Do not set an offset or allowed_updates: that would acknowledge unrelated
        // messages or change this bot's existing subscription. Stop for a full queue.
        while ContinuousClock.now < end {
            let updates: [Update] = try await telegram(key, "getUpdates", data: Data(#"{"timeout":5,"limit":100}"#.utf8))
            try Task.checkCancellation()
            guard ContinuousClock.now < end else { throw Issue.expired }
            let matches = updates.compactMap { update -> Int64? in
                guard let m = update.message, m.chat.type == "private", m.chat.id > 0,
                      let sender = m.from, !sender.is_bot, sender.id == m.chat.id,
                      let sent = m.date, sent >= earliest, sent <= Int64(Date().timeIntervalSince1970) + 10,
                      m.text == "/start " + nonce else { return nil }
                return m.chat.id
            }
            let chats = Set(matches)
            if chats.count > 1 { throw Issue.busy }
            if let chat = chats.first { return PushDestination(channel: .telegram, key:key, chatID:chat) }
            if updates.count >= 100 { throw Issue.busy }
            try await Task.sleep(for:.seconds(updates.isEmpty ? 1 : 2))
        }
        throw Issue.expired
    }

    func send(_ destination: PushDestination, title: String, body: String) async -> PushResult {
        guard destination.valid else { return .invalid }
        guard !Task.isCancelled, !title.isEmpty, title.utf8.count <= 1024, body.utf8.count <= 8192 else { return .failed }
        let channel = destination.channel, key = destination.key
        do {
            let bytes: Data, response: HTTPURLResponse
            switch channel {
            case .bark:
                let json = ["device_key":key, "title":title, "body":body, "isArchive":"0"]
                (bytes,response) = try await post(Self.barkBase + "push", data: JSONEncoder().encode(json))
            case .wechat:
                let safe = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
                guard let t = title.addingPercentEncoding(withAllowedCharacters:safe),
                      let b = body.addingPercentEncoding(withAllowedCharacters:safe) else { return .failed }
                let fields = "channel=9&title=\(t)&desp=\(b)"
                (bytes,response) = try await post("https://sctapi.ftqq.com/\(key).send", data:Data(fields.utf8), form:true)
            case .telegram:
                guard let chat = destination.chatID else { return .invalid }
                let json = ["chat_id":String(chat), "text":body.isEmpty ? title : title + "\n" + body]
                (bytes,response) = try await post("https://api.telegram.org/bot\(key)/sendMessage", data: JSONEncoder().encode(json))
            }
            let status = response.statusCode
            let bot = channel == .telegram ? try? JSONDecoder().decode(BotReply<Message>.self, from:bytes) : nil
            let reply = channel == .telegram ? nil : try? JSONDecoder().decode(Reply.self, from:bytes)
            if status == 429 || bot?.error_code == 429 || reply?.code == 429 {
                let seconds = bot?.parameters?.retry_after ?? response.value(forHTTPHeaderField:"Retry-After").flatMap(Int.init) ?? 300
                return .limited(max(1, min(seconds, 86_400)))
            }
            if [401,403,404].contains(status) || [401,403,404].contains(bot?.error_code ?? reply?.code ?? 0) { return .invalid }
            guard status == 200 else { return reply?.rejection ?? .unknown }
            switch channel {
            case .bark:
                return reply?.code == 200 ? .accepted : (reply?.rejection ?? .unknown)
            case .wechat:
                guard reply?.code == 0, reply?.data?.errno == 0 else { return reply?.rejection ?? .unknown }
                return .accepted
            case .telegram:
                guard bot?.ok == true, let target = bot?.result?.chat else { return .unknown }
                return target.type == "private" && target.id == destination.chatID ? .accepted : .invalid
            }
        } catch let error as URLError where [.cannotFindHost,.cannotConnectToHost,.notConnectedToInternet,.dnsLookupFailed].contains(error.code) {
            return .failed
        } catch {
            return .unknown
        }
    }
}
