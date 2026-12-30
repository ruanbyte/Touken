import Foundation

/// Candidate model labels under an explicit completeness assumption. No request-level
/// model evidence, IDs, timestamps or account metadata are returned to the caller.
public struct ThreadReconciliation: Sendable {
    public enum Status: Sendable { case unique, multiple, noSolution, limitReached }
    public struct Request: Sendable {
        public let number, turn, totalTokens: Int
        public let candidates: [String]
        public let markedCompaction: Bool
    }
    /// Marginal extrema over complete assignments. Bounds for different models
    /// need not occur together. Unmarked usage has no established purpose.
    public struct CompressionBounds: Sendable, Equatable {
        public let model: String
        public let total: Int
        public let minimum: Int
        public let maximum: Int
        public var minimumUnexplained: Int { total - maximum }
    }
    public let compression: [CompressionBounds]
    public let status: Status
    public let requests: [Request]
    public let groupCount, attempts: Int
    public static let byteLimit = 512 * 1024
    static let requestLimit = 32, groupLimit = 8, attemptLimit = 50_000

    public static func read(_ url: URL) throws -> Self {
        try parse(ModelEvidenceReport.readFile(url, limit: byteLimit))
    }

    public static func parse(_ data: Data) throws -> Self {
        guard data.count <= byteLimit else { throw LocalError.tooLarge }
        let (root, rawFields) = try EvidenceJSON.object(data)
        let version = try root.integer("version")
        var allowed: Set<String> = ["version", "complete", "account", "workspace", "threadId", "responses", "threadUsage"]
        if version == 2 { allowed.insert("compactions") }
        try root.limit(allowed)
        guard version == 1 || version == 2,
              let complete = root["complete"] as? NSNumber,
              CFGetTypeID(complete) == CFBooleanGetTypeID(), complete.boolValue,
              let responses = root["responses"] as? [Object], !responses.isEmpty,
              let summary = root["threadUsage"] as? Object,
              let groups = summary["groups"] as? [Object], !groups.isEmpty else { throw LocalError.invalid }
        guard responses.count <= requestLimit, groups.count <= groupLimit else { throw LocalError.tooLarge }
        func scope(_ object: Object) throws -> [String] {
            try ["account", "workspace", "threadId"].map { try object.token($0) }
        }
        let identity = try scope(root)
        try summary.limit(["account", "workspace", "threadId", "groups"])
        guard try scope(summary) == identity else { throw LocalError.invalid }

        var fields = root.count + summary.count
        var ids = [String:Int](), turns = [String: Int]()
        var rows = [(turn: Int, amounts: Amounts)]()
        var responseSum = Amounts(), groupSum = Amounts()
        func measurement(_ response: Object) throws -> (id:String, turn:String, amounts:Amounts) {
            try response.limit(["account", "workspace", "threadId", "turnId", "responseId", "usage"])
            guard try scope(response) == identity,
                  let usage = response["usage"] as? Object else { throw LocalError.invalid }
            try usage.limit(["inputTokens", "cachedInputTokens", "outputTokens", "totalTokens"])
            fields += response.count + usage.count
            return try (response.token("responseId"),response.token("turnId"),Amounts(usage))
        }
        for response in responses {
            let row = try measurement(response)
            guard ids[row.id] == nil else { throw LocalError.invalid }
            ids[row.id] = rows.count
            try responseSum.add(row.amounts)
            let turn = turns[row.turn] ?? (turns.count + 1)
            turns[row.turn] = turn
            rows.append((turn,row.amounts))
        }
        // v2 repeats the normalized measurements from the separate compaction
        // events. They are claims, not additional usage or authenticated proof.
        var marked = Set<Int>()
        if version == 2 {
            guard let claims = root["compactions"] as? [Object], !claims.isEmpty,
                  claims.count <= rows.count else { throw LocalError.invalid }
            for claim in claims {
                let row = try measurement(claim)
                guard let i = ids[row.id], turns[row.turn] == rows[i].turn,
                      rows[i].amounts == row.amounts, marked.insert(i).inserted else { throw LocalError.invalid }
            }
        }

        var keys = Set<[String?]>()
        var models = [String](), remaining = [Amounts]()
        for group in groups {
            try group.limit(["model", "reasoningEffort", "speed", "inputTokens", "cachedInputTokens",
                             "outputTokens", "totalTokens", "netNewInputTokens"])
            fields += group.count
            let model = try group.modelName("model")
            func optional(_ key: String) throws -> String? {
                guard let value = group[key], !(value is NSNull) else { return nil }
                return try group.token(key)
            }
            let key = try [model, optional("reasoningEffort"), optional("speed")]
            let amounts = try Amounts(group)
            guard keys.insert(key).inserted, try group.integer("netNewInputTokens") == amounts.fresh
            else { throw LocalError.invalid }
            try groupSum.add(amounts)
            models.append(model)
            remaining.append(amounts)
        }
        // Foundation may collapse duplicate names. Every admitted object is counted above.
        guard fields == rawFields else { throw LocalError.invalid }

        // Different effort or speed buckets can have the same model name.
        // Sum those within each solution before taking min or max.
        let names = Set(models).sorted()
        let indices = models.map { names.firstIndex(of:$0)! }
        var totals = Array(repeating:0,count:names.count)
        for i in remaining.indices { totals[indices[i]] += remaining[i].total }
        var low = totals, high = Array(repeating:0,count:names.count)
        var attempts = 0
        var candidates = Array(repeating: Set<String>(), count: rows.count)
        var assignment = Array(repeating: 0, count: rows.count)
        var status = Status.noSolution

        // Larger responses usually have fewer destinations. Keep presentation in file order.
        let order = rows.indices.sorted { rows[$0].amounts.total > rows[$1].amounts.total }
        func search(_ depth: Int) throws -> Bool {
            if depth == order.count {
                // Equal sums and nonnegative residuals imply every group is exhausted.
                status = status == .noSolution ? .unique : .multiple
                for i in rows.indices { candidates[i].insert(models[assignment[i]]) }
                if !marked.isEmpty {
                    var counts = Array(repeating:0,count:names.count)
                    for i in marked { counts[indices[assignment[i]]] += rows[i].amounts.total }
                    for m in names.indices {
                        low[m] = min(low[m],counts[m])
                        high[m] = max(high[m],counts[m])
                    }
                }
                return true
            }
            let i = order[depth]
            for g in remaining.indices {
                guard attempts < attemptLimit else { return false }
                attempts += 1
                if attempts.isMultiple(of: 1024) { try Task.checkCancellation() }
                let previous = remaining[g]
                guard let rest = previous.subtracting(rows[i].amounts) else { continue }
                remaining[g] = rest
                assignment[i] = g
                guard try search(depth + 1) else { return false }
                remaining[g] = previous
            }
            return true
        }
        if responseSum == groupSum, rows.count >= groups.count, try !search(0) {
            status = .limitReached
        }
        let results = rows.indices.map { i in
            Request(number: i + 1, turn: rows[i].turn, totalTokens: rows[i].amounts.total,
                    candidates: status == .limitReached ? [] : candidates[i].sorted(),
                    markedCompaction: marked.contains(i))
        }
        let resolved = status == .unique || status == .multiple
        let bounds = !marked.isEmpty && resolved ? names.indices.map {
            CompressionBounds(model:names[$0],total:totals[$0],minimum:low[$0],maximum:high[$0])
        } : []
        return Self(compression:bounds, status:status, requests:results, groupCount:groups.count, attempts:attempts)
    }

    private typealias Object = [String: Any]
    // Disjoint components, so cached input cannot be spent twice.
    private struct Amounts: Equatable {
        var fresh = 0, cached = 0, output = 0
        var total: Int { fresh + cached + output }
        init() {}

        init(_ row: Object) throws {
            let input = try row.integer("inputTokens")
            cached = try row.integer("cachedInputTokens")
            output = try row.integer("outputTokens")
            let reported = try row.integer("totalTokens")
            guard cached >= 0, cached <= input, output >= 0, reported > 0,
                  output <= reported, reported - output == input else { throw LocalError.invalid }
            fresh = input - cached
        }

        mutating func add(_ part: Self) throws {
            guard part.total <= Int.max - total else { throw LocalError.invalid }
            fresh += part.fresh
            cached += part.cached
            output += part.output
        }

        func subtracting(_ part: Self) -> Self? {
            guard fresh >= part.fresh, cached >= part.cached, output >= part.output else { return nil }
            var rest = self
            rest.fresh -= part.fresh
            rest.cached -= part.cached
            rest.output -= part.output
            return rest
        }
    }

    public static let sample = """
    {"version":1,"complete":true,"account":"A","workspace":"W","threadId":"T",
     "responses":[
      {"account":"A","workspace":"W","threadId":"T","turnId":"1","responseId":"r1","usage":{"inputTokens":100,"cachedInputTokens":80,"outputTokens":5,"totalTokens":105}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"1","responseId":"r2","usage":{"inputTokens":20,"cachedInputTokens":0,"outputTokens":4,"totalTokens":24}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"2","responseId":"r3","usage":{"inputTokens":20,"cachedInputTokens":0,"outputTokens":4,"totalTokens":24}}],
     "threadUsage":{"account":"A","workspace":"W","threadId":"T","groups":[
      {"model":"gpt-5.4","reasoningEffort":"high","speed":null,"inputTokens":100,"cachedInputTokens":80,"netNewInputTokens":20,"outputTokens":5,"totalTokens":105},
      {"model":"gpt-5-mini","reasoningEffort":null,"speed":null,"inputTokens":20,"cachedInputTokens":0,"netNewInputTokens":20,"outputTokens":4,"totalTokens":24},
      {"model":"gpt-5.3-codex","reasoningEffort":null,"speed":null,"inputTokens":20,"cachedInputTokens":0,"netNewInputTokens":20,"outputTokens":4,"totalTokens":24}]}}
    """
    public static let example = try! parse(Data(sample.utf8))

    public static let compressionSample = """
    {"version":2,"complete":true,"account":"A","workspace":"W","threadId":"T",
     "responses":[
      {"account":"A","workspace":"W","threadId":"T","turnId":"1","responseId":"r1","usage":{"inputTokens":100,"cachedInputTokens":80,"outputTokens":5,"totalTokens":105}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"1","responseId":"r2","usage":{"inputTokens":20,"cachedInputTokens":0,"outputTokens":4,"totalTokens":24}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"2","responseId":"r3","usage":{"inputTokens":20,"cachedInputTokens":0,"outputTokens":4,"totalTokens":24}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"2","responseId":"r4","usage":{"inputTokens":50,"cachedInputTokens":10,"outputTokens":10,"totalTokens":60}}],
     "compactions":[
      {"account":"A","workspace":"W","threadId":"T","turnId":"1","responseId":"r1","usage":{"inputTokens":100,"cachedInputTokens":80,"outputTokens":5,"totalTokens":105}},
      {"account":"A","workspace":"W","threadId":"T","turnId":"2","responseId":"r3","usage":{"inputTokens":20,"cachedInputTokens":0,"outputTokens":4,"totalTokens":24}}],
     "threadUsage":{"account":"A","workspace":"W","threadId":"T","groups":[
      {"model":"gpt-5.4","inputTokens":100,"cachedInputTokens":80,"netNewInputTokens":20,"outputTokens":5,"totalTokens":105},
      {"model":"gpt-5-mini","inputTokens":20,"cachedInputTokens":0,"netNewInputTokens":20,"outputTokens":4,"totalTokens":24},
      {"model":"gpt-5.3-codex","inputTokens":70,"cachedInputTokens":10,"netNewInputTokens":60,"outputTokens":14,"totalTokens":84}]}}
    """
    public static let compressionExample = try! parse(Data(compressionSample.utf8))
}
