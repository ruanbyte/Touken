// Adapted from CodeBurn, Copyright (c) 2026 AgentSeal, MIT (see LICENSE).
import Foundation

/// A single explicitly requested workspace activity lookup. The caller supplies
/// the key for this request only. No account discovery, retries or persistence.
public struct OpenRouterClient: Sendable {
    public enum Issue: Error, Equatable, Sendable {
        case invalidKey, unauthorized, forbidden, rateLimited, tooLarge, invalidResponse, offline, timeout
        case retryAt(Date)
    }

    private let testProtocol: URLProtocol.Type?
    private let now: @Sendable () -> Date
    public init() { testProtocol = nil; now = { Date() } }
    init(testProtocol: URLProtocol.Type, now: @escaping @Sendable () -> Date = { Date() }) {
        self.testProtocol = testProtocol
        self.now = now
    }

    // Adapted from mac/Sources/CodeBurnMenubar/Data/CodexSubscriptionService.swift
    // parseRetryAfterHeader. Preserve absolute dates and subsecond receipt times
    // so a truncated interval never makes a retry eligible too early.
    static func parseRetryAfterHeader(_ value: String?, now: Date) -> Date? {
        guard let value, value.utf8.count <= 64, now.timeIntervalSince1970.isFinite else { return nil }
        let text = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let maxSeconds = 7 * 24 * 60 * 60
        if text.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let seconds = Int(text), (1...maxSeconds).contains(seconds) else { return nil }
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        guard text.utf8.count == 29, text.hasSuffix(" GMT") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        f.isLenient = false
        guard let date = f.date(from: text), f.string(from: date) == text,
              date > now, date.timeIntervalSince(now) <= TimeInterval(maxSeconds) else { return nil }
        return date
    }

    /// Reject accidental pastes from other services and header injection.
    /// The prefix alone cannot prove what permissions the issuer granted.
    public static func accepts(key: String) -> Bool {
        key.hasPrefix("sk-or-") && (16...512).contains(key.utf8.count) &&
        key.utf8.allSatisfy { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 95: true
            default: false
            }
        }
    }

    // Adapted from CodeBurn's mac/Sources/CodeBurnMenubar/Data/Telemetry.swift
    // makeConfiguration(). No upstream headers, destinations or event data.
    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpAdditionalHeaders = ["User-Agent":"Token Counter"]
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return configuration
    }

    public func fetch(workspace: UUID, key: String) async throws -> Data {
        try Task.checkCancellation()
        guard Self.accepts(key: key) else { throw Issue.invalidKey }
        let id = workspace.uuidString.lowercased()
        let url = URL(string:"https://\(Self.host)/api/v1/activity?workspace_id=\(id)&group_by=workspace")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return try await send(request, limit:OpenRouterActivity.byteLimit)
    }

    // CodeBurn CodexSubscriptionService.fetchWithToken, restricted to a single GET.
    // Never follow a redirect, refresh on 401, or fetch a companion resource.
    func codexUsage(workspace:String, access:String) async throws -> Data {
        var request = URLRequest(url:URL(string:"https://chatgpt.com/backend-api/wham/usage")!)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField:"Accept")
        request.setValue("Bearer " + access, forHTTPHeaderField:"Authorization")
        request.setValue(workspace, forHTTPHeaderField:"ChatGPT-Account-Id")
        return try await send(request, limit:65536)
    }

    private func send(_ request:URLRequest, limit:Int) async throws -> Data {
        try Task.checkCancellation()
        guard let url = request.url else { throw Issue.invalidResponse }
        let configuration = Self.makeConfiguration()
        if let testProtocol { configuration.protocolClasses = [testProtocol] }
        let (stream, result) = AsyncThrowingStream<Data, Error>.makeStream()
        let delegate = Receiver(endpoint: url, limit:limit, result: result, now: now)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            task.resume()
            for try await data in stream {
                try Task.checkCancellation()
                return data
            }
            throw CancellationError()
        } onCancel: {
            result.finish(throwing: CancellationError())
            task.cancel()
        }
    }

    private static let host = "openrouter.ai"
    static func challengeDisposition(_ space: URLProtectionSpace, expectedHost:String = "openrouter.ai") -> URLSession.AuthChallengeDisposition {
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == expectedHost, !space.isProxy() else { return .cancelAuthenticationChallenge }
        return .performDefaultHandling
    }

    // One task per session. URLSession's default delegate queue serializes all
    // mutations of the buffer. Only a complete, bounded response leaves it.
    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let endpoint: URL
        let limit:Int
        let result: AsyncThrowingStream<Data, Error>.Continuation
        let now: @Sendable () -> Date
        var body = Data()

        init(endpoint: URL, limit:Int, result: AsyncThrowingStream<Data, Error>.Continuation,
             now: @escaping @Sendable () -> Date) {
            self.endpoint = endpoint
            self.limit = limit
            self.result = result
            self.now = now
        }

        // CodeBurn redirect refusal, from the same file as makeConfiguration().
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            result.finish(throwing: Issue.invalidResponse)
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let action = OpenRouterClient.challengeDisposition(challenge.protectionSpace, expectedHost:endpoint.host ?? "")
            if action == .cancelAuthenticationChallenge { result.finish(throwing: Issue.unauthorized) }
            completionHandler(action, nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let issue: Issue
            if let http = response as? HTTPURLResponse, http.url == endpoint {
                switch http.statusCode {
                case 200 where http.mimeType?.lowercased() == "application/json":
                    if http.expectedContentLength <= Int64(limit) {
                        completionHandler(.allow)
                        return
                    }
                    issue = .tooLarge
                case 401: issue = .unauthorized
                case 403: issue = .forbidden
                case 429:
                    let header = http.value(forHTTPHeaderField: "Retry-After")
                    issue = OpenRouterClient.parseRetryAfterHeader(header, now: now())
                        .map(Issue.retryAt) ?? .rateLimited
                default: issue = .invalidResponse
                }
            } else { issue = .invalidResponse }
            result.finish(throwing: issue)
            completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= limit - body.count else {
                result.finish(throwing: Issue.tooLarge)
                dataTask.cancel()
                return
            }
            body.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            // Never surface provider error text, URLs, response data or underlying errors.
            if let error {
                switch (error as? URLError)?.code {
                case .timedOut: result.finish(throwing: Issue.timeout)
                case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                     .cannotFindHost, .dnsLookupFailed: result.finish(throwing: Issue.offline)
                default: result.finish(throwing: Issue.invalidResponse)
                }
            } else if body.isEmpty {
                result.finish(throwing: Issue.invalidResponse)
            } else {
                result.yield(body)
                result.finish()
            }
        }
    }
}
