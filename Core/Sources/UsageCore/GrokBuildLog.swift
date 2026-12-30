import Foundation

// Grok Build Agent Window local-loop traces. The CLI, Grok Bot, cloud
// requests and context snapshots are different sources of evidence.
private struct GrokMeasurement: Equatable {
    let date: Date
    let counts: ImportCounts
    let model: String?
    let modelKey: String
    var eventKey: String { String(date.timeIntervalSince1970) }
}

// Cached between passes. No transcript, file body, raw conversation ID,
// workspace path or untrusted model label survives the parser.
struct GrokBuildLog {
    fileprivate var measurements = [GrokMeasurement]()
    fileprivate var owners = [String:String]()
    fileprivate var disputed = Set<String>()
    fileprivate var invalid = 0
    fileprivate var excluded = 0
    fileprivate var incomplete = false

    static func read(_ file: FolderFile, reader: FolderReader, policy: CollectionPolicy) throws -> GrokBuildLog {
        let parser = GrokParser(policy:policy)
        let end = try reader.withFile(file) { fd in
            try reader.lines(fd,from:0,to:file.stamp.size) { bytes in
                try Task.checkCancellation()
                try autoreleasepool { try parser.accept(bytes) }
                return true
            }
        }
        parser.log.incomplete = end != file.stamp.size
        return parser.log
    }

    var count: Int { measurements.count }
    var hasConversations: Bool { !owners.isEmpty }
    var conversations: Set<String> { Set(owners.values) }

    static func report(_ logs: [GrokBuildLog], paths: [String:String],
                       policy: CollectionPolicy) throws -> ParseReport {
        var batch = ImportBatch(provider:.grokBuild,policy:policy)
        var events = [String:GrokMeasurement]()
        var owners = [String:String]()
        var uncertain = Set<String>(), conflicts = Set<String>()
        for log in logs {
            if log.invalid > 0 { batch.skip(.invalid,count:log.invalid) }
            if log.excluded > 0 { batch.skip(.excluded,count:log.excluded) }
            if log.incomplete { batch.skip(.unfinished,count:0) }
            uncertain.formUnion(log.disputed)
            for (key,owner) in log.owners {
                if let old = owners.updateValue(owner,forKey:key), old != owner { uncertain.insert(key) }
            }
            for event in log.measurements {
                let key = event.eventKey
                if let prior = events[key] {
                    if prior == event { batch.duplicates += 1 }
                    else { conflicts.insert(key) }
                } else { events[key] = event }
            }
        }
        // A token line carries no request ID. Keep a stable identity when
        // completion, project permission or an index entry arrives later.
        for (key,event) in events {
            try Task.checkCancellation()
            let path = uncertain.contains(key) ? nil : owners[key].flatMap { paths[$0] }
            batch.add(event.counts,date:event.date,key:["editor",key],session:nil,project:path,model:event.model)
        }
        if !conflicts.isEmpty { batch.skip(.conflict,count:conflicts.count) }
        guard batch.recordCount > 0 else {
            var empty = ParseReport(skipped:batch.skipped)
            empty.issues = batch.issues
            return empty
        }
        let ids = Set(conflicts.map { batch.hash(["event","editor",$0]) })
        return try batch.finish(excluding:ids)
    }
}

private final class GrokParser {
    private static let begin = "@anysphere/agent-host:turn-routing: Selected Agent Host turn runtime "
    private static let end = "agent-host:storage: Turn terminal blob reads "
    private static let marker = Data(" DEBUG Setting token details for client token ring meta=".utf8)
    private static let pattern = try! NSRegularExpression(pattern:
        #"^([0-9T:.+Z-]{20,35}) DEBUG Setting token details for client token ring meta=\{[^{}\r\n]*?loop: "local_loop", action: "([a-zA-Z0-9_]+)", modelName: "([^"\r\n]{1,160})", usedTokens: (\d+), maxTokens: \d+, inputTokens: (\d+), outputTokens: (\d+), cacheReadTokens: (\d+), cacheWriteTokens: (\d+)\}\r?$"#)
    private struct Turn: Hashable {
        let conversation, request: UUID
    }
    private struct Candidate {
        let model, action: String
        var events = [String]()
    }
    private var pending = [Turn:Candidate]()
    private var seen = Set<Turn>()
    private var broken = false
    private let batch: ImportBatch
    var log = GrokBuildLog()

    init(policy: CollectionPolicy) {
        batch = ImportBatch(provider:.grokBuild,policy:policy)
    }

    // Begin and end must agree on both IDs within this file. Neither
    // adjacency nor the nearest timestamp is ownership evidence.
    private func boundary(_ line: Data, start: Bool) throws {
        let payload = Data(line.dropFirst((start ? Self.begin : Self.end).utf8.count))
        guard let obj = try? JSONSerialization.jsonObject(with:payload) as? ImportObject,
              let cid = obj[start ? "conversationId" : "sessionId"] as? String, let conversation = UUID(uuidString:cid),
              let rid = obj[start ? "generationUUID" : "turnId"] as? String, let request = UUID(uuidString:rid)
        else { broken = true; return }
        let turn = Turn(conversation:conversation,request:request)
        if start {
            guard seen.count < 100_000 else { throw LocalError.tooLarge }
            guard seen.insert(turn).inserted, obj["runtime"] as? String == "managed-local",
                  let model = obj.field("modelId"), model.utf8.count <= 160,
                  let action = obj.field("actionCase"), action.utf8.count <= 64
            else { broken = true; return }
            pending[turn] = Candidate(model:model,action:action)
        } else if let candidate = pending.removeValue(forKey:turn) {
            let owner = batch.hash(["conversation",conversation.uuidString])
            for key in candidate.events {
                if let old = log.owners.updateValue(owner,forKey:key), old != owner { log.disputed.insert(key) }
            }
        } else { broken = true }
        if pending.isEmpty { broken = false }
    }

    func accept(_ bytes: Data?) throws {
        guard let bytes else { log.invalid += 1; broken = true; return }
        let start = bytes.starts(with:Self.begin.utf8)
        if start || bytes.starts(with:Self.end.utf8) {
            guard bytes.count <= 8192 else { broken = true; return }
            return try boundary(bytes,start:start)
        }
        guard let first = bytes.first, (48...57).contains(first),
              bytes.prefix(100).range(of:Self.marker) != nil else { return }
        guard bytes.count <= 8192, let line = String(data:bytes,encoding:.utf8),
              let match = Self.pattern.firstMatch(in:line,range:NSRange(line.startIndex...,in:line))
        else { log.invalid += 1; return }
        func field(_ index:Int) -> String { (line as NSString).substring(with:match.range(at:index)) }
        guard let date = try? ImportBatch.timestamp(field(1)) else { log.invalid += 1; return }
        guard !batch.excludes(date,cumulative:false,created:nil) else { log.excluded += 1; return }
        let v = (4...8).compactMap { Int(field($0)) }
        guard v.count == 5, v.allSatisfy({ (0...1_000_000_000).contains($0) }),
              v[0] == v[1] + v[2], v[3] + v[4] <= v[1],
              let counts = try? ImportCounts(v[0],cached:v[3],written:v[4],output:v[2])
        else { log.invalid += 1; return }
        guard log.count < 100_000 else { throw LocalError.tooLarge }
        // Input already contains both cache buckets. The logged model
        // records selection only; auto and unfamiliar labels stay unknown.
        let model = field(3)
        let event = GrokMeasurement(date:date,counts:counts,model:ImportBatch.knownModels.contains(model) ? model : nil,
                                    modelKey:batch.hash(["selection",model]))
        if !broken, pending.count == 1, let (turn,request) = pending.first,
           model == request.model, field(2) == request.action {
            pending[turn]?.events.append(event.eventKey)
        }
        log.measurements.append(event)
    }
}
