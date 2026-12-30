import CryptoKit
import Foundation

public enum Importer {
    public struct DirectoryMatch: Identifiable, Equatable, Sendable {
        public let id: String
        public let provider: Provider
    }

    /// Compare exact working-directory bytes to existing aliases only. Never open,
    /// normalize or resolve a path, and never treat a vendor project hash as a path.
    public static func directoryMatches(path: String, projects: [String]) -> [DirectoryMatch] {
        guard path.hasPrefix("/"), path.utf8.count <= 4096, !path.utf8.contains(0) else { return [] }
        return [Provider.codex, .claude, .pi, .omp, .copilot, .grokBuild].compactMap { provider in
            var batch = ImportBatch(provider: provider)
            let id = Ledger.alias(batch.alias(path, "P"), "P")
            return projects.contains(id) ? DirectoryMatch(id: id, provider: provider) : nil
        }
    }

    /// Parses only caller-supplied bytes. Never discovers files or contacts a provider.
    public static func parse(_ data: Data, provider: Provider,
                             policy: CollectionPolicy = CollectionPolicy(), taskID: String? = nil) throws -> ParseReport {
        guard !policy.paused else { throw LocalError.notPermitted }
        if let taskID {
            guard provider.usesClineTasks else { throw ImportIssue.invalid }
            return try clineTasks([data], provider: provider, policy: policy, taskIDs: [taskID])
        }
        guard var text = String(data: data, encoding: .utf8) else { throw ImportIssue.invalid }
        if text.first == "\u{feff}" { text.removeFirst() }
        var batch = ImportBatch(provider: provider, policy: policy)
        switch provider {
        case .cline, .kilo, .ibmBob: throw ImportIssue.invalid // Identity requires the task directory.
        case .pi, .omp: return try piSessions([data], provider: provider, policy: policy, paths: [])
        case .claude: batch.claude(text)
        case .gemini: batch.gemini(text)
        case .codex: batch.codex(text)
        case .copilot, .grokBuild: throw ImportIssue.invalid // Requires a database or a verified log directory.
        case .cursor: try batch.cursor(text)
        case .antigravity: batch.antigravity(text)
        case .opencode:
            if try !batch.opencode(text) { return ParseReport() }
        }
        return try batch.finish()
    }
}

enum ImportIssue: Error { case invalid }
typealias ImportObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func field(_ key: String) -> String? {
        guard let value = self[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    func object(_ key: String) -> ImportObject? { self[key] as? ImportObject }

    func countValue(_ key: String) throws -> Int? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let result = Int(number.stringValue), (0...ImportCounts.limit).contains(result)
        else { throw ImportIssue.invalid }
        return result
    }

    func checkMeasured() throws {
        for key in ["estimated", "isEstimated", "costIsEstimated", "is_estimated", "tokensEstimated"] {
            if let flag = self[key], (flag as? Bool) != false { throw ImportIssue.invalid }
        }
        if field("source")?.lowercased().hasPrefix("estimat") == true { throw ImportIssue.invalid }
    }

    func required(_ key: String) throws -> String {
        guard let result = field(key) else { throw ImportIssue.invalid }
        return result
    }
}

struct ImportCounts: Equatable {
    // Bounds all arithmetic on untrusted counters, including partial sums.
    static let limit = 1_000_000_000_000
    let total: Int
    let cached: Int?
    let written: Int?
    let output: Int?

    init(_ total: Int, cached: Int?, written: Int? = nil, output: Int? = nil) throws {
        guard (1...Self.limit).contains(total), (cached ?? 0) + (written ?? 0) + (output ?? 0) <= total
        else { throw ImportIssue.invalid }
        self.total = total
        self.cached = cached
        self.written = written
        self.output = output
    }

    func delta(from previous: Self?) throws -> Self {
        guard let previous else { return self }
        func difference(_ new: Int?, _ old: Int?) throws -> Int? {
            guard let new, let old else { return nil }
            guard new >= old else { throw ImportIssue.invalid }
            return new - old
        }
        return try Self(total - previous.total, cached: difference(cached, previous.cached),
                        written: difference(written, previous.written), output: difference(output, previous.output))
    }

    func range(for change: Self) -> CounterRange {
        CounterRange(before: total - change.total, after: total, cached: cached, written: written, output: output)
    }

    /// Claude, Cursor and statusLine report disjoint buckets. Absent fields
    /// cannot stand for zero. A reported total can still be useful by itself.
    static func disjoint(input: Int?, output: Int?, cached: Int?, written: Int?, total: Int?) throws -> Self {
        let parts = [input, output, cached, written].compactMap { $0 }
        let sum = parts.reduce(0, +)
        guard let value = total ?? (parts.count == 4 ? sum : nil),
              parts.count == 4 ? value == sum : value >= sum else { throw ImportIssue.invalid }
        return try Self(value, cached: cached, written: written, output: output)
    }
}

extension Provider {
    // Replayed Claude or Gemini messages can omit cwd or projectHash.
    // Fill a missing project only. Two different known projects still conflict.
    func replayProject(_ first:String,_ second:String) -> String? {
        if first == second { return first }
        guard usesPromptTurns else { return nil }
        if first == "—" { return second }
        return second == "—" ? first : nil
    }
}

struct ImportBatch {
    let provider: Provider
    var skipped = 0
    var duplicates = 0
    private var rows: [Usage] = []
    private var index: [String: Int] = [:]
    private var conflicts: Set<String> = []
    private var needsIndex = false
    // Only the last pair survives between rows in this temporary batch.
    private var lastProject: (value: String, alias: String)?
    private var lastSession: (value: String, alias: String)?
    var recordCount: Int { rows.count }
    var signals = ImportTurnSignals()
    var claudeTurn: PromptTurn?
    var pendingClaude: [String:Usage] = [:]
    var purposeUpdates: [PurposeUpdateKey:UsageAttribution] = [:]

    mutating func refine(_ id:PurposeUpdateKey, with proof:UsageAttribution) {
        purposeUpdates[id] = UsageAttribution.merge(purposeUpdates[id],proof)
    }

    func responseID(_ root:String, _ response:String) -> String {
        hash(["event","response",root,response])
    }
    // Only a verified ancestor can supply a replay. The folder path stages
    // one file at a time, borrowing earlier evidence until that file returns.
    var ancestors: Set<String> = []
    // A collision discovered later in a breadth-first pass must disqualify
    // the first claimant too, regardless of the order its siblings arrived.
    var disputedOwners: Set<String> = []
    var priorEvidence: [String: Usage] = [:]
    mutating func sessionAlias(_ id: String) -> String { alias(id, "S") }
    // Wait for actual usage before reserving capacity. Large transcripts may
    // have almost no counters. This estimate is never a limit on accepted rows.
    var capacityHint = 0

    private let gaps: [CollectionPolicy.Gap]
    private var classifiedSkips = 0
    private var reasons: Set<ScanIssue> = []

    mutating func skip(_ reason: ScanIssue, count: Int = 1) {
        reasons.insert(reason)
        classifiedSkips += count
        skipped += count
    }

    mutating func includePromptFile(_ report:ParseReport) {
        appendConfirmed(report.rows)
        for signal in report.turns { signals.append(signal) }
        reasons.formUnion(report.issues)
        classifiedSkips += report.skipped
        skipped += report.skipped
        duplicates += report.duplicates
    }

    var issues: Set<ScanIssue> {
        var result = reasons
        if skipped > classifiedSkips { result.insert(.invalid) }
        if !conflicts.isEmpty { result.insert(.conflict) }
        return result
    }

    init(provider: Provider, policy: CollectionPolicy = CollectionPolicy()) {
        self.provider = provider
        gaps = policy.gaps
    }

    // Reject before assigning an event ID or reconciling a duplicate. A paused
    // observation cannot enrich, move or withdraw the original measurement.
    func excludes(_ date: Date, cumulative: Bool, created: Date?) -> Bool {
        gaps.contains { gap in
            guard gap.from <= date else { return false }
            if date < gap.until { return true }
            guard cumulative else { return false }
            guard let created, created <= date else { return true }
            return created < gap.until
        }
    }

    // ISO8601FormatStyle normalizes out-of-range days. Validate the
    // Gregorian components once, without a second DateFormatter parse.
    private static func validCivilTime(_ value:String) -> Bool {
        let b = Array(value.utf8.prefix(19))
        guard b.count == 19 else { return false }
        func pair(_ i:Int) -> Int { (Int(b[i])-48)*10 + Int(b[i+1])-48 }
        let y = pair(0)*100 + pair(2), m = pair(5), d = pair(8)
        guard (1...12).contains(m), d >= 1, pair(11) < 24, pair(14) < 60, pair(17) < 60 else { return false }
        switch m {
        case 2: return d <= ((y%4==0 && (y%100 != 0 || y%400==0)) ? 29 : 28)
        case 4,6,9,11: return d <= 30
        default: return d <= 31
        }
    }

    static func timestamp(_ value: String) throws -> Date {
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?(Z|[+-](0[0-9]|1[0-4]):[0-5][0-9])\z"#
        guard value.utf8.count <= 35, value.range(of: pattern, options: .regularExpression) != nil,
              validCivilTime(value),
              let date = try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))),
              date.timeIntervalSince1970 >= 1_000_000_000, date <= Date().addingTimeInterval(300)
        else { throw ImportIssue.invalid }
        return date
    }

    static func decode(_ text: String) throws -> ImportObject {
        guard let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? ImportObject else {
            throw ImportIssue.invalid
        }
        return result
    }

    static func lines(_ text: String) -> [Substring] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    }

    mutating func jsonLines(_ text: String, process: (inout Self, ImportObject) throws -> Void) {
        for line in Self.lines(text) where !line.allSatisfy(\.isWhitespace) {
            do { try process(&self, Self.decode(String(line))) }
            catch { skipped += 1 }
        }
    }

    private static let hex = Array("0123456789abcdef".utf8)

    // Length framing prevents collisions when an identifier contains a delimiter.
    func hash(_ fields: [String], bytes length: Int = 16) -> String {
        let seed = ([provider.rawValue] + fields).map { "\($0.utf8.count):\($0)" }.joined()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length * 2)
        for byte in SHA256.hash(data: Data(seed.utf8)).prefix(length) {
            bytes.append(Self.hex[Int(byte >> 4)])
            bytes.append(Self.hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    fileprivate mutating func alias(_ value: String?, _ label: String) -> String {
        guard let value else { return "—" }
        // String equality normalizes Unicode. These identifiers are based on
        // the original UTF-8 bytes, including distinct normalization forms.
        let last = label == "P" ? lastProject : lastSession
        if let last, last.value.utf8.elementsEqual(value.utf8) { return last.alias }
        let alias = "\(label)-" + hash([label, value]).prefix(16)
        if value.utf8.count <= 4096 {
            if label == "P" { lastProject = (value, alias) } else { lastSession = (value, alias) }
        }
        return alias
    }

    // No model fallback and no arbitrary text from user-controlled fields.
    static let knownModels: Set<String> = [
        "gpt-4o", "gpt-4o-mini", "gpt-4.1", "gpt-4.1-mini", "gpt-5-mini", "gpt-5-nano",
        "gpt-5-codex", "gpt-5.1", "gpt-5.2", "gpt-5.2-codex", "gpt-5.4-mini",
        "gpt-5", "gpt-5.3-codex", "gpt-5.4", "gpt-5.5", "gpt-5.6", "gpt-5.6-sol",
        "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.3-astra",
        "claude-sonnet-4-20250514", "claude-opus-4-20250514",
        // Exact labels from CodeBurn's src/data/litellm-snapshot.json.
        // Claude Code can also record a third-party provider's model.
        "deepseek-v4-pro", "deepseek-v4-flash",
        "claude-haiku-4-5", "claude-haiku-4-5-20251001",
        "claude-opus-4", "claude-opus-4-5", "claude-opus-4-5-20251101",
        "claude-opus-4-6", "claude-opus-4-6-20260205", "claude-opus-4-7",
        "claude-opus-4-7-20260416", "claude-opus-4-8", "claude-sonnet-4",
        "claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "claude-sonnet-4-6",
        // CodeBurn provider labels (src/providers/{copilot,cursor,gemini}.ts,
        // AgentSeal 2026, MIT). Keep exact names, never fill in an auto model.
        "claude-haiku-4.5", "claude-sonnet-4.5", "claude-sonnet-4.6",
        "claude-opus-4.5", "claude-opus-4.6", "claude-opus-4.7",
        "claude-4.5-opus-high-thinking", "claude-4-opus", "claude-4-sonnet-thinking",
        "claude-4.5-sonnet-thinking", "claude-4.6-sonnet", "composer-1", "grok-code-fast-1", "grok-4.7",
        "gpt-5.2-low", "gpt-5.1-codex-high", "gemini-3-pro",
        "gemini-3.1-pro-preview", "gemini-3-flash-preview", "gemini-3.5-flash",
        "gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.0-flash",
        "Gemini 3.1 Pro (High)", "Gemini 3.5 Flash (High)", "composer-2.5-fast"
    ]

    mutating func signal(_ kind: TurnSignal.Kind, at date: Date, turn: String, session: String,
                         project: String?, parent: String?, noticeAt: Date? = nil, output:TurnOutput? = nil) {
        if excludes(date, cumulative: false, created: nil) {
            signals.issues.insert(.excluded)
            return
        }
        let key = hash(["turn", session, turn], bytes: 32)
        let value = TurnSignal(session: alias(session, "S"), project: alias(project, "P"), turn: key,
                               parent: parent.map { alias($0, "S") }, date: date, kind: kind, noticeAt:noticeAt, output:output)
        signals.append(value)
    }

    @discardableResult
    mutating func add(_ counts: ImportCounts, date: Date, key: [String], responseID: String? = nil,
                      session: String?, project: String? = nil, model: String?,
                      responseLabel: Usage.ResponseLabel? = nil, claudeCompletion: Bool = false,
                      attribution: UsageAttribution? = nil, inherited: Bool = false, replayOwner: String? = nil, cumulative: CounterRange? = nil, created: Date? = nil,
                      parallelCodex: Bool = false) -> Usage? {
        if excludes(date, cumulative: cumulative != nil, created: created) {
            skip(.excluded)
            return nil
        }
        let id = responseID ?? hash(["event"] + key)
        if let replayOwner {
            let expected = sessionAlias(replayOwner)
            let owner = priorEvidence[id]?.session ?? index[id].map { rows[$0].session }
            guard ancestors.contains(expected), owner == expected else {
                skip(.ancestry)
                return nil
            }
        }
        var row = Usage(id: id, date: date, project: alias(project, "P"), session: alias(session, "S"),
                        model: model.flatMap { Self.knownModels.contains($0) ? $0 : nil },
                        total: counts.total, cached: counts.cached, written: counts.written,
                        output: counts.output, cumulative: cumulative)
        row.responseLabel = responseLabel
        row.claudeCompletion = claudeCompletion
        row.parallelCodex = parallelCodex
        row.attribution = attribution
        record(row, inherited: inherited)
        return row
    }

    // A single file has already reconciled its own IDs. Reuse its array and
    // avoid a second index until a later file actually needs to match an ID.
    mutating func appendConfirmed(_ incoming: [Usage]) {
        if rows.isEmpty && conflicts.isEmpty {
            rows = incoming
            needsIndex = !rows.isEmpty
        } else {
            for row in incoming { record(row, inherited: false) }
        }
    }

    mutating func record(_ row: Usage, inherited: Bool) {
        if capacityHint > 0 && rows.count >= 512 {
            rows.reserveCapacity(capacityHint)
            index.reserveCapacity(capacityHint)
            capacityHint = 0
        }
        let id = row.id
        // Two files can report [0,120] and [40,120] for the same endpoint.
        // Only the ledger has the persisted baseline to resolve this overlap.
        if row.cumulative != nil {
            rows.append(row)
            return
        }
        if needsIndex {
            for (i, prior) in rows.enumerated() where prior.cumulative == nil { index[prior.id] = i }
            needsIndex = false
        }
        if conflicts.contains(id) {
            disputedOwners.insert(row.session)
            skip(.conflict)
        } else if let offset = index[id] {
            let old = rows[offset]
            // Replays can carry a later timestamp. Keep the earliest observed
            // evidence in file order, never move usage to the day of a replay.
            if let merged = Self.reconcile(old, row, provider:provider, inherited: inherited && ancestors.contains(old.session)) {
                rows[offset] = merged
                duplicates += 1
            } else {
                disputedOwners.insert(old.session)
                disputedOwners.insert(row.session)
                conflicts.insert(id)
                skip(.conflict, count: 2)
            }
        } else {
            index[id] = rows.count
            rows.append(row)
        }
    }

    static func reconcile(_ old: Usage, _ new: Usage, provider:Provider, inherited: Bool) -> Usage? {
        func compatible<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a == nil || b == nil || a == b }
        if provider == .claude, old.total != new.total, old.date == new.date,
           old.session == new.session, old.project == new.project, old.model == new.model,
           old.cached == new.cached, old.written == new.written {
            let (final, prefix) = old.total > new.total ? (old,new) : (new,old)
            if final.claudeCompletion && prefix.output == 0 && final.output == final.total - prefix.total {
                return final
            }
        }
        let sameResponse = old.responseLabel != nil && new.responseLabel != nil
        let different = !compatible(old.model, new.model)
        guard old.total == new.total, compatible(old.cached, new.cached),
              compatible(old.written, new.written), compatible(old.output, new.output),
              let project = inherited ? old.project : provider.replayProject(old.project,new.project),
              inherited || (old.session == new.session && (sameResponse || !different)),
              let values = try? ImportCounts(old.total, cached: old.cached ?? new.cached,
                  written: old.written ?? new.written, output: old.output ?? new.output)
        else { return nil }
        // A fork may repeat an ancestor's response. Validate conflicts above,
        // but only a copy from the same owner can fill missing measurements.
        if inherited { return old }
        let rejected = old.responseLabel == .rejected || (sameResponse &&
            (new.responseLabel == .rejected || different))
        let label = old.model ?? new.model
        var row = Usage(id: old.id, date: old.date, project: project, session: old.session,
                     model: rejected ? nil : label, total: old.total,
                     cached: values.cached, written: values.written, output: values.output)
        row.claudeCompletion = old.claudeCompletion || new.claudeCompletion
        row.responseLabel = rejected ? .rejected : old.responseLabel
        row.attribution = UsageAttribution.merge(old.attribution,new.attribution)
        return row
    }

    consuming func finish(excluding disputed: Set<String> = [], allowSignalsOnly: Bool = false) throws -> ParseReport {
        conflicts.formUnion(disputed)
        if needsIndex && (signals.hasResponses || !purposeUpdates.isEmpty) {
            for (i, row) in rows.enumerated() where row.cumulative == nil { index[row.id] = i }
        }
        for (id,claim) in purposeUpdates {
            guard let i = index[id.id] else { continue }
            purposeUpdates.removeValue(forKey:id)
            guard rows[i].session == id.session else { continue }
            let prior = rows[i].attribution
            if let prior, claim == .ambiguous || claim.binding == prior.binding {
                rows[i].attribution = UsageAttribution.merge(prior,claim)
            }
        }
        var turns = signals.confirmed(rows: rows, index: index, conflicts: conflicts, provider:provider)
        if provider.usesPromptTurns, !turns.isEmpty {
            // A discarded duplicate or a conflict cannot start or finish a task.
            let measured = Set(turns.compactMap { signal -> String? in
                if case .response = signal.kind { return signal.turn }
                return nil
            })
            turns.removeAll { !measured.contains($0.turn) }
        }
        guard !rows.isEmpty || !conflicts.isEmpty || reasons.contains(.excluded) ||
                (provider.usesPiSessions && reasons.contains(.ancestry)) || (allowSignalsOnly && (!turns.isEmpty || !purposeUpdates.isEmpty)) else {
            throw ImportIssue.invalid
        }
        index = [:]
        if !conflicts.isEmpty { rows.removeAll { conflicts.contains($0.id) } }
        var report = ParseReport(rows: rows, skipped: skipped, duplicates: duplicates, conflicts: conflicts.sorted())
        report.issues = issues.union(signals.issues)
        report.turns = turns
        report.purposeUpdates = purposeUpdates
        return report
    }
}
