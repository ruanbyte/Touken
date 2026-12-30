import Foundation

/// A transient comparison of fields supplied by the user. No identifier below is
/// joinable to Ledger or to another file. In particular, a thread is not a request.
public struct ModelEvidenceReport: Sendable {
    public struct Context: Sendable, Hashable {
        public let provider: String
        public let account, workspace: Int
    }
    public struct Scope: Sendable, Hashable {
        public let context: Context
        public let thread, turn: Int
        public let subagent: Bool
    }
    public enum Finding: Sendable {
        case same, different, possibleAlias, dedicatedCompaction, missingRequest, missingResponse, ambiguous, invalidTime, invalidClaim
    }
    /// A file claim about the entire response, never a bill per output item.
    public enum Role: Sendable, CaseIterable {
        case answer, tool, mixed, shared, title, compaction, review, unknown
    }
    /// Only for a work attempt registered before send. Missing refers to
    /// this file's client events, not billing, delivery or server execution.
    public enum WorkReceipt:String, Sendable { case matched, missing, conflict, unpaired }
    public enum Intent: String, Sendable { case work, title, compaction, review, unknown }
    /// A unique, measured response whose model names cannot be compared.
    /// These observations must never change a comparison or route count.
    public struct AdditionalUsage: Sendable {
        public let role: Role
        public let sharedWork: Role?
        public let tokens: Int
    }
    public struct Request: Sendable {
        public let scope: Scope
        public let sent: Date
        public let selection, requested, reported: String?
        public let created: Date?
        public let finding: Finding
        public let intent: Intent
        public let workReceipt: WorkReceipt?
        /// The file claims both item and turn completion. False means unverified,
        /// never proof of non-delivery. Earlier formats have no such field.
        public let finalMessageMatched: Bool?
        /// Scoped user text items explicitly included on this send. May
        /// include history. Not additive across sends or a billing unit.
        public let userInputs: Int?
        /// Repeated explicit IDs among earlier sends in this turn. May include
        /// attempts with no completed response. Never a count of charges.
        public let repeatedInputs: Int?
        /// One-based position of the work response referenced by this send.
        /// The referenced input and usage do not belong to this request.
        public let previousRequest: Int?
        public let role: Role?
        /// Extra detail only, never an additional charge or standalone role.
        public let sharedWork: Role?
        public let totalTokens: Int?
        public let additional: AdditionalUsage?

        fileprivate func matches(_ filter: RequestFilter) -> Bool {
            let role = self.role ?? additional?.role
            return switch filter {
            case .all: true
            case .work: [.answer, .tool, .mixed].contains(role)
            case .finalMessages: finalMessageMatched == true
            case .receiptGap: workReceipt != nil && workReceipt != .matched
            case .shared: role == .shared
            case .supporting: [.title, .compaction, .review].contains(role)
            case .unknownPurpose: role == .unknown
            case .different: finding == .different
            case .additional: additional != nil
            case .unresolved: ![Finding.same, .different].contains(finding)
            }
        }
    }
    public struct Route: Sendable {
        public let scope: Scope
        public let observed: Date
        public let from, to: String
        public let hasReason: Bool
    }
    /// An explicit notification has turn scope only. Never pick a winning
    /// attempt based on proximity, a matching target, or a unique completion.
    public struct RouteContext: Sendable {
        public let route:Route
        public let recorded:Int
        public let comparable:Int
        /// Only same-scope comparable labels. A name match does not bind a notice.
        public let responseLabels:Set<String>
    }
    public var routeContexts:[RouteContext] {
        var counts:[Scope:(recorded:Int, comparable:Int)] = [:]
        var labels = [Scope:Set<String>]()
        for request in requests {
            counts[request.scope,default:(0,0)].recorded += 1
            if request.finding == .same || request.finding == .different {
                counts[request.scope]?.comparable += 1
                if let name = request.reported { labels[request.scope,default:[]].insert(name) }
            }
        }
        return routes.map { route in
            let count = counts[route.scope]
            return RouteContext(route:route,recorded:count?.recorded ?? 0,comparable:count?.comparable ?? 0,
                                responseLabels:labels[route.scope] ?? [])
        }
    }
    public struct AccountUsage: Sendable {
        public let context: Context
        public let observed: Date
        public let model: String
    }

    /// nil if the source cannot enumerate requests or the supplied data is inconsistent.
    public let requestCount: Int?
    public let includesRoles: Bool
    public struct RoleTotal: Sendable {
        public let role: Role
        public let models: [String]
        public let tokens, count, differences: Int
    }
    private var canSummarize: Bool {
        guard includesRoles, let context = requests.first?.scope.context else { return false }
        func belongs(_ scope: Scope) -> Bool { scope.context == context && !scope.subagent }
        return requests.allSatisfy { belongs($0.scope) } && routes.allSatisfy { belongs($0.scope) }
    }

    /// A missing cell means no eligible evidence. Account aggregates and local
    /// model labels must never populate a cell, even for a unique label.
    public struct ModelRoles: Sendable {
        public let model: String
        public fileprivate(set) var tokens = [Role:Int]()
    }
    public var rolesByModel: [ModelRoles] { wholeFile.rolesByModel }
    public var roleTotals: [RoleTotal] { wholeFile.roleTotals }

    // Thread numbers are local to one import. They include the actor in the
    // parser's alias key, even if a main thread and two agents use the same ID.
    fileprivate let importID = UUID()
    public struct ThreadKey: Hashable, Sendable {
        fileprivate let importID: UUID
        public let context: Context
        public let thread: Int
        public let subagent: Bool
    }

    private func key(_ scope: Scope) -> ThreadKey {
        ThreadKey(importID:importID, context:scope.context, thread:scope.thread, subagent:scope.subagent)
    }

    public struct ThreadSummary: Sendable {
        public let key: ThreadKey
        public fileprivate(set) var attempts = 0
        public fileprivate(set) var paired = 0
        public fileprivate(set) var differences = 0
        public fileprivate(set) var notices = 0
    }

    /// Group the already evaluated findings in one pass. A notice without
    /// requests is discoverable but can never populate a usage cell.
    public var threadSummaries: [ThreadSummary] {
        var order = [ThreadKey]()
        var values = [ThreadKey:ThreadSummary]()
        func include(_ key: ThreadKey) {
            if values[key] == nil {
                order.append(key)
                values[key] = ThreadSummary(key:key)
            }
        }
        for row in requests {
            let k = key(row.scope)
            include(k)
            values[k]?.attempts += 1
            if !row.matches(.unresolved) { values[k]?.paired += 1 }
            if row.matches(.different) { values[k]?.differences += 1 }
        }
        for route in routes {
            let k = key(route.scope)
            include(k)
            values[k]?.notices += 1
        }
        return order.compactMap { values[$0] }
    }

    public var threadKeys: [ThreadKey] { threadSummaries.map(\.key) }

    public var wholeFile: Breakdown {
        Breakdown(report:self, thread:nil, requestIndices:Array(requests.indices), routeContexts:routeContexts)
    }

    /// Never reparse a subset. A conflicting response outside this view must
    /// still make the original pairing ambiguous. Account totals stay separate.
    public func breakdown(for thread: ThreadKey) -> Breakdown? {
        guard thread.importID == importID else { return nil }
        let indices = requests.indices.filter { key(requests[$0].scope) == thread }
        let notices = routeContexts.filter { key($0.route.scope) == thread }
        guard !indices.isEmpty || !notices.isEmpty else { return nil }
        return Breakdown(report:self, thread:thread, requestIndices:indices, routeContexts:notices)
    }

    public struct Breakdown: Sendable {
        fileprivate let report: ModelEvidenceReport
        public let thread: ThreadKey?
        public let requestIndices: [Int]
        public let routeContexts: [RouteContext]
        public var pairedCount: Int { requestIndices.count - indices(matching:.unresolved).count }
        public var differingCount: Int { indices(matching:.different).count }
        public var additionalTokens: Int? {
            guard canSummarize else { return nil }
            let amounts = requestIndices.compactMap { report.requests[$0].additional?.tokens }
            return amounts.isEmpty ? nil : amounts.reduce(0,+)
        }
        public var canSummarize: Bool { report.includesRoles && (thread != nil || report.canSummarize) }
        public var mixedResponseLabels: [Scope:Int] {
            let all = report.mixedResponseLabels
            guard let thread else { return all }
            return all.filter { report.key($0.key) == thread }
        }

        /// File positions for each turn with more than one response label.
        /// This summary stays independent of the request list's display filter.
        public var multiModelTurns: [[Int]] {
            let mixed = mixedResponseLabels
            guard canSummarize, !mixed.isEmpty else { return [] }
            let eligible = requestIndices.filter { i in
                let q = report.requests[i]
                return mixed[q.scope] != nil && q.role != nil && q.reported != nil
            }
            return Dictionary(grouping:eligible) { report.requests[$0].scope }
                .values.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
        }

        public func indices(matching filter: RequestFilter) -> [Int] {
            requestIndices.filter { report.requests[$0].matches(filter) }
        }

        public var rolesByModel: [ModelRoles] {
            guard canSummarize else { return [] }
            var rows = [String:ModelRoles]()
            for i in requestIndices {
                let request = report.requests[i]
                guard let label = request.reported, let role = request.role, let tokens = request.totalTokens else { continue }
                rows[label, default:ModelRoles(model:label)].tokens[role,default:0] += tokens
            }
            return rows.values.sorted { $0.model < $1.model }
        }

        public var roleTotals: [RoleTotal] {
            guard canSummarize else { return [] }
            let members = requestIndices.map { report.requests[$0] }
            return Role.allCases.compactMap { role in
                let rows = members.filter { $0.role == role }
                guard !rows.isEmpty else { return nil }
                return RoleTotal(role:role, models:Set(rows.compactMap(\.reported)).sorted(),
                                 tokens:rows.compactMap(\.totalTokens).reduce(0,+), count:rows.count,
                                 differences:rows.filter { $0.finding == .different }.count)
            }
        }
    }

    public let requests: [Request]
    public let routes: [Route]
    public let usage: [AccountUsage]
    public let excludedEvents, unmatchedResponses: Int
    public var pairedCount: Int { requests.filter { [.same, .different].contains($0.finding) }.count }
    public var differingCount: Int { requests.filter { $0.finding == .different }.count }

    /// File-wide, before any UI filter. Only comparable response labels count.
    /// Multiple names may reflect auxiliary calls and cannot identify a final answer.
    public var mixedResponseLabels: [Scope:Int] {
        var labels = [Scope:Set<String>]()
        for row in requests where row.finding == .same || row.finding == .different {
            if let name = row.reported { labels[row.scope, default:[]].insert(name) }
        }
        return labels.mapValues(\.count).filter { $0.value > 1 }
    }

    public enum RequestFilter: Hashable, Sendable {
        case all, work, finalMessages, receiptGap, shared, supporting, unknownPurpose, different, unresolved, additional
    }
    /// Keep original row numbers when filtering. A missing response and an
    /// ambiguous binding must never count as model discrepancies.
    public func indices(matching filter: RequestFilter) -> [Int] {
        requests.indices.filter { requests[$0].matches(filter) }
    }

    public static let byteLimit = 512 * 1024
    public static let eventLimit = 1_000

    public static func parse(_ bytes: Data) throws -> Self {
        let file = try EvidenceJSON.read(bytes)
        var batch = EvidenceBatch(version: file.version)
        for event in file.events {
            try batch.append(event)
        }
        return try batch.report(complete: file.complete)
    }
}

private typealias Report = ModelEvidenceReport
private typealias Object = [String: Any]

private struct EvidenceBatch {
    // Opaque equality within a single import. Never match on time, order or a model name.
    private struct Key: Hashable {
        let scope: [String]
        let id: String

        // Binding still requires the exact actor, thread and turn. The
        // projection code for a response must also be unique in its source.
        var sourceID: Key { Key(scope: Array(scope.prefix(3)), id: id) }
    }
    private let version: Int
    private var includesRoles: Bool { version >= 2 }
    init(version: Int) { self.version = version }

    private typealias Intent = Report.Intent
    private enum Output: String { case answer, tool, commentary, reasoning, compaction, other }

    private struct Sent {
        let intent: Intent
        let workReceipt: Report.WorkReceipt?
        let finalMessageMatched: Bool?
        let userInputs: Int?
        let repeatedInputs, previousRequest: Int?
        let invalidClaim: Bool
        let scope: Report.Scope
        let key: Key
        let response: Key?
        let time: Date
        let selection, model: String?
    }
    private struct Received {
        let created: Date
        // Only a dedicated response.compaction may omit the model.
        let model: String?
        let tokens: Int?
        let outputs: Set<Output>

        var workOutput: Report.Role? {
            let actions = outputs.subtracting([.compaction, .commentary, .reasoning])
            if actions == [.answer] { return .answer }
            if actions == [.tool] { return .tool }
            if actions == [.answer, .tool] { return .mixed }
            return nil
        }

        func role(for intent: Intent) -> Report.Role {
            // Progress and reasoning can accompany one or more functional outputs.
            let actions = outputs.subtracting([.commentary, .reasoning])
            switch intent {
            case .compaction: return outputs == [.compaction] ? .compaction : .unknown
            case .title: return actions == [.answer] ? .title : .unknown
            case .review: return actions == [.answer] ? .review : .unknown
            case .work:
                // An inline compaction can share the completed response with work.
                // Its usage and response label cannot be split between the two.
                guard let workOutput else { return .unknown }
                return actions.contains(.compaction) ? .shared : workOutput
            case .unknown: return .unknown
            }
        }
    }
    private var requests = [Sent]()
    private var responses = [Key: [Received]]()
    private var answerCounts = [Report.Scope: Int]()
    private var ids = Set<Key>()
    private var duplicates = Set<Key>()
    private var claimed = Set<Key>()
    private var seenReplies = Set<Key>()
    private var reused = Set<Key>()
    private var routes = [Report.Route]()
    private var usage = [Report.AccountUsage]()
    private var excluded = 0
    private var aliases = [[String]: Int]()
    private var serials = [Int: Int]()

    private mutating func alias(_ parts: [String]) -> Int {
        if let n = aliases[parts] { return n }
        serials[parts.count, default: 0] += 1
        let n = serials[parts.count]!
        aliases[parts] = n
        return n
    }

    mutating func append(_ event: Object) throws {
        let common: Set<String> = ["kind", "provider", "account", "workspace"]
        let kind = try event.token("kind")
        let provider = try event.token("provider")
        guard provider == "codex" || (version < 5 && provider == "openai") else { throw LocalError.invalid }
        let account = try [provider, event.token("account")]
        let workspace = try account + [event.token("workspace")]
        let context = Report.Context(provider: provider, account: alias(account), workspace: alias(workspace))

        switch kind {
        case "model/verification", "fallback":
            try event.limit(common.union(["model", "time"]))
            if event["model"] != nil { _ = try event.modelName("model") }
            if event["time"] != nil { _ = try event.time("time") }
            excluded += 1
            return
        case "accountUsage":
            try event.limit(common.union(["model", "time"]))
            usage.append(try .init(context: context, observed: event.time("time"), model: event.modelName("model")))
            return
        default: break
        }

        let actor = try event.token("agent")
        guard actor == "main" || (version < 5 && actor.hasPrefix("sub-") && actor.count > 4) else { throw LocalError.invalid }
        let keys = common.union(["agent", "threadId", "turnId"])
        let thread = try workspace + [actor, event.token("threadId")]
        let turn = try thread + [event.token("turnId")]
        let scope = Report.Scope(context: context, thread: alias(thread), turn: alias(turn), subagent: actor != "main")
        switch kind {
        case "request":
            var allowed = keys.union(["id", "responseId", "time", "selection", "model"])
            let invalidClaim = event["issue"] != nil
            if invalidClaim {
                guard version >= 3, event["issue"] as? String == "invalidClaim",
                      event["responseId"] == nil else { throw LocalError.invalid }
                allowed.insert("issue")
            }
            var intent = Intent.unknown
            if includesRoles {
                allowed.insert("intent")
                guard let value = try Intent(rawValue: event.token("intent")),
                      value != .review || version >= 4 else { throw LocalError.invalid }
                intent = value
            }
            var userInputs: Int?
            if version >= 6 {
                allowed.insert("userInputs")
                if !(event["userInputs"] is NSNull) {
                    let count = try event.integer("userInputs")
                    guard ((version == 6 ? 1 : 0)...256).contains(count), intent == .work, event["responseId"] != nil else {
                        throw LocalError.invalid
                    }
                    userInputs = count
                }
            }
            var repeatedInputs, previousRequest: Int?
            if version >= 7 {
                allowed.formUnion(["repeatedInputs", "previousRequest"])
                if !(event["repeatedInputs"] is NSNull) {
                    let n = try event.integer("repeatedInputs")
                    guard let userInputs, (0...userInputs).contains(n) else { throw LocalError.invalid }
                    repeatedInputs = n
                }
                if !(event["previousRequest"] is NSNull) {
                    let n = try event.integer("previousRequest")
                    guard n > 0, n <= requests.count, intent == .work, event["responseId"] != nil,
                          requests[n-1].scope == scope, requests[n-1].intent == .work,
                          requests[n-1].response != nil else { throw LocalError.invalid }
                    previousRequest = n
                }
            }
            var receipt:Report.WorkReceipt?
            if version >= 8 {
                allowed.insert("workReceipt")
                if event["workReceipt"] is NSNull {
                    guard intent != .work else { throw LocalError.invalid }
                } else {
                    guard let value = try Report.WorkReceipt(rawValue:event.token("workReceipt")),
                          intent == (value == .matched ? .work : .unknown),
                          (value == .unpaired) == (event["responseId"] == nil)
                    else { throw LocalError.invalid }
                    receipt = value
                }
            }
            var finalMessageMatched: Bool?
            if version >= 5 {
                allowed.insert("finalMessage")
                switch try event.token("finalMessage") {
                case "matched": finalMessageMatched = true
                case "unverified": finalMessageMatched = false
                default: throw LocalError.invalid
                }
            }
            try event.limit(allowed)
            let key = try Key(scope: turn, id: event.token("id"))
            if !ids.insert(key).inserted { duplicates.insert(key) }
            var response: Key?
            if event["responseId"] != nil {
                let binding = try Key(scope: turn, id: event.token("responseId"))
                let code = binding.sourceID
                if !claimed.insert(code).inserted { reused.insert(code) }
                response = binding
            }
            let choice = try event["selection"] == nil ? nil : event.modelName("selection", allowAuto: true)
            let model = try event["model"] == nil ? nil : event.modelName("model")
            requests.append(try .init(intent: intent, workReceipt:receipt, finalMessageMatched: finalMessageMatched, userInputs: userInputs,
                                      repeatedInputs:repeatedInputs, previousRequest:previousRequest, invalidClaim: invalidClaim,
                                      scope: scope, key: key, response: response, time: event.time("time"),
                                      selection: choice, model: model))
        case "response":
            try event.limit(keys.union(["response"]))
            guard let body = event["response"] as? Object else { throw LocalError.invalid }
            var allowed: Set<String> = ["id", "object", "created_at"]
            let reported: String?
            if version >= 3 && body["object"] as? String == "response.compaction" {
                guard body["outputs"] as? [String] == ["compaction"] else { throw LocalError.invalid }
                reported = nil
            } else {
                guard body["object"] as? String == "response", body["status"] as? String == "completed"
                else { throw LocalError.invalid }
                allowed.formUnion(["status", "model"])
                reported = try body.modelName("model")
            }
            var tokens: Int?
            var outputs = Set<Output>()
            if includesRoles {
                allowed.formUnion(["totalTokens", "outputs"])
                let amount = try body.integer("totalTokens")
                guard (1...1_000_000_000_000).contains(amount),
                      let values = body["outputs"] as? [String], (1...256).contains(values.count)
                else { throw LocalError.invalid }
                for value in values {
                    guard let output = Output(rawValue: value) else { throw LocalError.invalid }
                    // Count before deduplicating labels, including orphan and mixed replies.
                    if version >= 5 && output == .answer { answerCounts[scope, default: 0] += 1 }
                    outputs.insert(output)
                }
                tokens = amount
            }
            try body.limit(allowed)
            let key = try Key(scope: turn, id: body.token("id"))
            let code = key.sourceID
            if !seenReplies.insert(code).inserted { reused.insert(code) }
            responses[key, default: []].append(try .init(created: body.time("created_at"), model: reported,
                                                           tokens: tokens, outputs: outputs))
        case "model/rerouted":
            guard provider == "codex" else { throw LocalError.invalid }
            try event.limit(keys.union(["time", "fromModel", "toModel", "reason"]))
            // The source may include sensitive policy metadata. Never retain its value.
            if event["reason"] != nil { _ = try event.token("reason") }
            routes.append(try .init(scope: scope, observed: event.time("time"), from: event.modelName("fromModel"),
                                    to: event.modelName("toModel"), hasReason: event["reason"] != nil))
        default:
            throw LocalError.invalid
        }
    }

    func report(complete: Bool) throws -> Report {
        var unattached = responses.values.reduce(0) { $0 + $1.count }
        var rows = [Report.Request]()
        var priorCapacity = [Report.Scope:Int]()
        var inputGaps = Set<Report.Scope>()
        var finalScopes = Set<Report.Scope>(), blockedScopes = Set<Report.Scope>()
        for sent in requests {
            if version >= 8 && finalScopes.contains(sent.scope) { throw LocalError.invalid }
            let replies = sent.response.flatMap { responses[$0] } ?? []
            var reply: Received?
            let result: Report.Finding
            if duplicates.contains(sent.key) || sent.response.map({ reused.contains($0.sourceID) }) == true || replies.count > 1 {
                result = .ambiguous
            } else if sent.invalidClaim {
                result = .invalidClaim
            } else if let item = replies.first {
                reply = item
                unattached -= 1
                if item.created < sent.time {
                    result = .invalidTime
                } else if sent.model == nil {
                    result = .missingRequest
                } else if let request = sent.model, let reported = item.model {
                    if request == reported {
                        result = .same
                    } else if EvidenceJSON.family(request) == EvidenceJSON.family(reported) {
                        result = .possibleAlias
                    } else {
                        result = .different
                    }
                } else {
                    result = sent.intent == .compaction ? .dedicatedCompaction : .ambiguous
                }
            } else {
                result = sent.model == nil ? .missingRequest : .missingResponse
            }
            let eligible = includesRoles && (result == .same || result == .different)
            let role = eligible ? reply?.role(for: sent.intent) : nil
            if let receipt = sent.workReceipt, receipt != .unpaired {
                guard let reply, reply.model != nil, reply.created >= sent.time,
                      result != .ambiguous else { throw LocalError.invalid }
            }
            if version >= 8 {
                // Match the capture rule. A final result cannot be chosen by
                // position after an unknown, interrupted or competing reply.
                if sent.finalMessageMatched == true {
                    guard !blockedScopes.contains(sent.scope) else { throw LocalError.invalid }
                    finalScopes.insert(sent.scope)
                } else if reply?.role(for:sent.intent) != .tool && reply?.role(for:sent.intent) != .compaction {
                    blockedScopes.insert(sent.scope)
                }
            }
            if sent.finalMessageMatched == true {
                guard sent.intent == .work, role == .answer, answerCounts[sent.scope] == 1
                else { throw LocalError.invalid }
            }
            var additional: Report.AdditionalUsage?
            if (result == .possibleAlias || result == .dedicatedCompaction),
               let reply, let amount = reply.tokens {
                let purpose = reply.role(for:sent.intent)
                additional = .init(role:purpose,sharedWork:purpose == .shared ? reply.workOutput : nil,tokens:amount)
            }
            var parent: Int?
            if let n = sent.previousRequest {
                let prior = rows[n-1]
                guard prior.sent <= sent.time, prior.created.map({ $0 <= sent.time }) ?? true else {
                    throw LocalError.invalid
                }
                if eligible && [.same, .different].contains(prior.finding) { parent = n }
            }
            if let count = sent.repeatedInputs {
                guard !inputGaps.contains(sent.scope), let capacity = priorCapacity[sent.scope],
                      count <= capacity else { throw LocalError.invalid }
            }
            if sent.intent == .work && sent.userInputs == nil {
                inputGaps.insert(sent.scope)
            } else if sent.intent == .work || sent.intent == .unknown {
                // An interrupted send may have carried input even without a receipt.
                priorCapacity[sent.scope, default:0] += (sent.userInputs ?? 256) - (sent.repeatedInputs ?? 0)
            }
            rows.append(.init(scope: sent.scope, sent: sent.time, selection: sent.selection, requested: sent.model,
                         reported: reply?.model, created: reply?.created, finding: result,
                         intent:sent.intent, workReceipt:sent.workReceipt, finalMessageMatched:sent.finalMessageMatched,
                         userInputs:eligible ? sent.userInputs : nil,
                         repeatedInputs:eligible ? sent.repeatedInputs : nil, previousRequest:parent,
                         role:role, sharedWork:role == .shared ? reply?.workOutput : nil,
                         totalTokens: eligible ? reply?.tokens : nil, additional:additional))
        }
        let known = complete && !rows.isEmpty && duplicates.isEmpty && reused.isEmpty && unattached == 0
            && !rows.contains { $0.finding == .invalidTime || $0.finding == .ambiguous }
        return .init(requestCount: known ? rows.count : nil, includesRoles: includesRoles, requests: rows, routes: routes, usage: usage,
                     excludedEvents: excluded, unmatchedResponses: unattached)
    }
}

enum EvidenceJSON {
    // Fixed vocabulary. A version suffix alone cannot distinguish an alias from a different deployment.
    static let models: Set<String> = ImportBatch.knownModels.filter { $0.hasPrefix("gpt-") }

    static func family(_ name: String) -> String {
        models.contains(name) ? name : String(name.dropLast(11))
    }

    static func object(_ bytes: Data, depthLimit: Int = 4) throws -> (root: [String: Any], fields: Int) {
        // This ASCII projection needs no JSON escapes. Count keys before Foundation
        // collapses duplicate fields. Bound nesting before handing data to the parser.
        var depth = 0, fields = 0, quoted = false
        for byte in bytes {
            guard byte < 128, byte != 92, byte != 0 else { throw LocalError.invalid }
            if byte == 34 { quoted.toggle() }
            if quoted { continue }
            switch byte {
            case 123, 91: depth += 1
            case 125, 93: depth -= 1
            case 58: fields += 1
            default: break
            }
            guard depth >= 0 && depth <= depthLimit else { throw LocalError.invalid }
        }
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? Object else { throw LocalError.invalid }
        return (root, fields)
    }

    fileprivate static func read(_ bytes: Data) throws -> (version: Int, complete: Bool, events: [Object]) {
        guard bytes.count <= Report.byteLimit else { throw LocalError.tooLarge }
        let (root, fields) = try object(bytes, depthLimit: 5)
        let version = try root.integer("version")
        guard (1...8).contains(version),
              let complete = root["complete"] as? NSNumber, CFGetTypeID(complete) == CFBooleanGetTypeID(),
              let events = root["events"] as? [Object], !events.isEmpty else { throw LocalError.invalid }
        try root.limit(["version", "complete", "events"])
        guard events.count <= Report.eventLimit else { throw LocalError.tooLarge }
        let parsedFields = events.reduce(root.count) { $0 + $1.count + (($1["response"] as? Object)?.count ?? 0) }
        guard parsedFields == fields else { throw LocalError.invalid }
        return (version, complete.boolValue, events)
    }
}

extension Dictionary where Key == String, Value == Any {
    func limit(_ allowed: Set<String>) throws {
        guard keys.allSatisfy(allowed.contains) else { throw LocalError.invalid }
    }

    func integer(_ key: String) throws -> Int {
        guard let value = self[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(value),
              let number = Int(value.stringValue) else { throw LocalError.invalid }
        return number
    }

    func time(_ key: String) throws -> Date {
        let seconds = try integer(key)
        guard (1...253402300799).contains(seconds) else { throw LocalError.invalid }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    func token(_ key: String) throws -> String {
        guard let text = self[key] as? String, (1...96).contains(text.utf8.count),
              !text.hasPrefix("sk-"), text.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                  || [45, 46, 47, 95].contains($0)
              }) else { throw LocalError.invalid }
        return text
    }

    func modelName(_ key: String, allowAuto: Bool = false) throws -> String {
        let name = try token(key)
        if EvidenceJSON.models.contains(name) || (allowAuto && name == "auto") { return name }
        let suffix = name.suffix(11)
        let parts = suffix.split(separator: "-", omittingEmptySubsequences: false)
        guard EvidenceJSON.models.contains(EvidenceJSON.family(name)), parts.map(\.count) == [0, 4, 2, 2],
              let year = Int(parts[1]), let month = Int(parts[2]), let day = Int(parts[3]),
              DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian))
        else { throw LocalError.invalid }
        return name
    }
}
