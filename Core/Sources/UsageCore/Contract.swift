import Foundation

public enum LocalError: Error { case invalid, demo, unsupportedVersion, tooLarge, notPermitted }

public enum Provider: String, CaseIterable, Codable, Sendable {
    case codex = "Codex", claude = "Claude Code", cursor = "Cursor", gemini = "Gemini CLI", antigravity = "Antigravity", opencode = "OpenCode"
    case cline = "Cline", kilo = "Kilo Code", ibmBob = "IBM Bob"
    case pi = "Pi", omp = "OMP", copilot = "GitHub Copilot"

    case grokBuild = "Grok Build"

    public static let quickConnections:[Provider] = [.codex,.claude,.grokBuild,.gemini,.antigravity,.opencode,.copilot,.cline,.kilo]
    public var isPreviewConnection:Bool { [.gemini,.antigravity,.opencode,.copilot,.cline,.kilo].contains(self) }

    public var supportsTasks:Bool { supportsTurns || self == .cursor || self == .antigravity }
    var supportsTurns:Bool { self == .codex || usesPromptTurns }
    var usesPromptTurns:Bool { self == .claude || self == .gemini }
    public var usesPiSessions: Bool { self == .pi || self == .omp }
    var usesExclusiveDatabaseDays: Bool { self == .kilo || self == .cursor }
    var tracksCacheSubtotal: Bool { usesClineTasks || usesPiSessions }
}

public struct CounterRange: Codable, Equatable, Sendable {
    public let before, after: Int
    public let cached, written, output: Int?
}

public struct Usage: Equatable, Sendable {
    var attribution: UsageAttribution?
    // Only stable Codex response IDs allow a model dispute to be separated
    // from a measurement dispute. A missing label alone can be enriched.
    enum ResponseLabel: Sendable { case eligible, rejected }
    var responseLabel: ResponseLabel?
    // Ephemeral proof, never a persisted request ID or transcript.
    var claudeCompletion = false
    // Verified only while reading an entire compressed Codex root.
    var parallelCodex = false
    public let id: String
    public let date: Date
    public let project: String
    public let session: String
    public let model: String?
    public let total: Int
    public let cached: Int?
    public let written: Int?
    public let output: Int?
    // Response-based events have no cumulative range. Store the optional
    // legacy snapshot out of line instead of reserving all its counters per row.
    private indirect enum Legacy:Equatable,Sendable { case snapshot(CounterRange) }
    private let legacy:Legacy?
    public var cumulative:CounterRange? {
        guard case .snapshot(let value)? = legacy else { return nil }
        return value
    }
    public init(id: String, date: Date, project: String, session: String, model: String? = nil,
                total: Int, cached: Int?, written: Int? = nil, output: Int? = nil, cumulative: CounterRange? = nil) {
        self.id = id
        self.date = date
        self.project = project
        self.session = session
        self.model = model
        self.total = total
        self.cached = cached
        self.written = written
        self.output = output
        self.legacy = cumulative.map(Legacy.snapshot)
    }
}

/// Coarse scan diagnostics. Never carry a file name, identifier or raw record.
public enum ScanIssue: String, Codable, CaseIterable, Sendable {
    case ancestry, unfinished, invalid, conflict, capacity, inaccessible, excluded, missingCache, overlap
}

/// Explicit Codex events only. These identifiers use the same local aliases
/// as Usage. No raw thread, turn, response or directory value is retained.
public struct TurnSignal: Equatable, Sendable {
    // A classifier label from Codex's async reviewer. This does not extend
    // the set of names accepted as response or ordinary usage evidence.
    static let reviewModels = ImportBatch.knownModels.filter { $0.hasPrefix("gpt-") }.union(["gpt-5.6-luna"])
    public enum Kind: Hashable, Sendable {
        case started, completed, interrupted, failed, response(String), review(String)
    }
    public let session, project, turn: String
    public let parent: String?
    public let date: Date
    public let kind: Kind
    // A turn-level observation carried with an owned response for validation.
    // This is not a link from an input to a specific model invocation.
    var noticeAt: Date?
    var output: TurnOutput?
}

/// A response ID may be shared by a fork replay. Even a withdrawal
/// must apply only to the session that produced the original evidence.
struct PurposeUpdateKey: Hashable, Sendable {
    let id: String
    let session: String
}

public struct ParseReport: Sendable {
    // Only the explicit standalone importer can set this. Task files lack
    // a message id shared with the Kilo SQLite store.
    var databaseSnapshot = false
    var purposeUpdates: [PurposeUpdateKey:UsageAttribution] = [:]
    public internal(set) var turns: [TurnSignal] = []
    public var rows: [Usage]
    public var skipped: Int
    public var duplicates: Int
    public var conflicts: [String]
    public internal(set) var issues: Set<ScanIssue> = []
    public init(rows: [Usage] = [], skipped: Int = 0, duplicates: Int = 0, conflicts: [String] = []) {
        self.rows = rows
        self.skipped = skipped
        self.duplicates = duplicates
        self.conflicts = conflicts
    }
}
