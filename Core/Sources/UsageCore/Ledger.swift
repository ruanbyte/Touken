import Foundation
import CryptoKit

public struct Entry: Identifiable, Codable, Sendable, Equatable {
    // The ledger, sorted boards, search results and scalar filters all hold
    // the same measurements. Share the immutable payload instead of copying
    // every optional counter and label into every array and dictionary slot.
    private struct Fields:Codable,Sendable {
        let id:String
        let provider:Provider
        let scope, project, session:String
        let date:Date
        let model:String?
        let total:Int
        let cached, written, output:Int?
        let cost:Double?
        var series:String?
        // Keep the on-disk key used by 0.112 for database provenance.
        var kiloSnapshot:Bool?
        var rejectedModel:Bool?
        var attribution:UsageAttribution?
    }
    private final class Storage:Sendable {
        let fields:Fields
        init(_ fields:Fields) { self.fields = fields }
    }
    private var storage:Storage

    public var id:String { storage.fields.id }
    public var provider:Provider { storage.fields.provider }
    public var scope:String { storage.fields.scope }
    public var project:String { storage.fields.project }
    public var session:String { storage.fields.session }
    public var date:Date { storage.fields.date }
    public var model:String? { storage.fields.model }
    public var total:Int { storage.fields.total }
    public var cached:Int? { storage.fields.cached }
    public var written:Int? { storage.fields.written }
    public var output:Int? { storage.fields.output }
    public var cost:Double? { storage.fields.cost }

    // Refining one copy must never change an already published board.
    private mutating func revise(_ edit:(inout Fields)->Void) {
        var next = storage.fields
        edit(&next)
        storage = Storage(next)
    }
    var series:String? {
        get { storage.fields.series }
        set { revise { $0.series = newValue } }
    }
    var databaseSnapshot:Bool? {
        get { storage.fields.kiloSnapshot }
        set { revise { $0.kiloSnapshot = newValue } }
    }
    var rejectedModel:Bool? {
        get { storage.fields.rejectedModel }
        set { revise { $0.rejectedModel = newValue } }
    }
    var attribution:UsageAttribution? {
        get { storage.fields.attribution }
        set { revise { $0.attribution = newValue } }
    }
    public var modelLabelRejected:Bool { rejectedModel == true }
    public var purpose:UsagePurpose { attribution?.source ?? .unknown }

    // Import timing and cache refinements belong to this Mac, never to a
    // portable archive. Keep the original flat coding keys and nil semantics.
    public internal(set) var intakeTiming:IntakeTiming = .unknown
    public internal(set) var cacheRefined = false
    init(id:String, provider:Provider, scope:String, project:String, session:String,
         date:Date, model:String?, total:Int, cached:Int?, written:Int?, output:Int?,
         cost:Double?, series:String? = nil, databaseSnapshot:Bool? = nil, rejectedModel:Bool? = nil, attribution:UsageAttribution? = nil,
         intakeTiming:IntakeTiming = .unknown, cacheRefined:Bool = false) {
        storage = Storage(Fields(id:id,provider:provider,scope:scope,project:project,session:session,
            date:date,model:model,total:total,cached:cached,written:written,output:output,
            cost:cost,series:series,kiloSnapshot:databaseSnapshot,rejectedModel:rejectedModel,attribution:attribution))
        self.intakeTiming = intakeTiming
        self.cacheRefined = cacheRefined
    }
    public init(from decoder:Decoder) throws {
        storage = try Storage(Fields(from:decoder))
    }
    public func encode(to encoder:Encoder) throws {
        try storage.fields.encode(to:encoder)
    }

    // Measurement equality deliberately ignores this Mac's import history:
    // replay and backup reconciliation must never change ownership or counts.
    public static func == (a:Entry,b:Entry) -> Bool {
        a.id == b.id && a.provider == b.provider && a.scope == b.scope && a.project == b.project &&
        a.session == b.session && a.date == b.date && a.model == b.model && a.total == b.total &&
        a.cached == b.cached && a.written == b.written && a.output == b.output && a.cost == b.cost &&
        a.databaseSnapshot == b.databaseSnapshot && a.series == b.series && a.rejectedModel == b.rejectedModel && a.attribution == b.attribution
    }

    public func shown(net:Bool) -> Int? {
        net ? cached.map { total - $0 } : total
    }

    var valid: Bool {
        guard (0...1_000_000_000_000).contains(total), (0...253402300799).contains(date.timeIntervalSince1970) else { return false }
        if let databaseSnapshot {
            guard databaseSnapshot, provider.usesExclusiveDatabaseDays, series == nil, attribution == nil else { return false }
        }
        guard !cacheRefined || cached != nil,
              intakeTiming != .backfill || series == nil,
              intakeTiming != .uncertain || series != nil else { return false }
        if let rejectedModel {
            guard rejectedModel, provider == .codex, series == nil, model == nil else { return false }
        }
        if let a = attribution {
            guard provider == .codex, series == nil, session != "—", Ledger.keyOK(a.binding),
                  a.source == .unknown || a.binding != UsageAttribution.ambiguous.binding else { return false }
        }
        let parts = [cached, written, output].compactMap { $0 }
        return parts.allSatisfy { (0...total).contains($0) } && parts.reduce(0,+) <= total
    }
}

public struct Ranking: Identifiable {
    public let id: String
    public let total: Int
    public let cached, shown: Int?
    public let count: Int
}

public struct SourceState: Identifiable {
    public let id: Provider
    public let count: Int
    public let total, cached: Int?
    public let skipped, duplicates, conflicts: Int
    public let unavailable, hasGap, restoredGap: Bool
    public let lastSuccess, earliest, latest: Date?
    public let issues: [ScanIssue]
    public let change: SourceChange?
    public var incomplete: Bool { unavailable || hasGap || restoredGap || skipped > 0 || conflicts > 0 || !issues.isEmpty }

    /// An exclusion by itself limits coverage without signalling an import
    /// failure. Never explain away skipped rows whose cause is uncertain.
    public var onlyExclusions: Bool {
        !unavailable && !hasGap && !restoredGap && skipped == 0 && conflicts == 0 && issues == [.excluded]
    }
}

private struct Sums {
    var total: Int?
    var read: Int?
    var write: Int?
    var output: Int?
    var net: Int? {
        if let total, let read { return total-read }
        return nil
    }
    var cost: Double?
    var count = 0

    mutating func add(_ row:Entry) {
        if count == 0 { read = 0; write = 0; output = 0; cost = 0 }
        total = (total ?? 0) + row.total
        if let n = row.cached { read? += n } else { read = nil }
        if let n = row.written { write? += n } else { write = nil }
        if let n = row.output { output? += n } else { output = nil }
        if let value = row.cost { cost? += value } else { cost = nil }
        count += 1
    }

    init() {}
    init(_ rows: [Entry]) {
        for row in rows { add(row) }
    }
}

public struct Board {
    /// Copies of the same immutable snapshot share a search identity.
    public let searchID = UUID()
    public let recent: [Entry]
    public let changedLeaders: (full:String,net:String)?
    // Indexed by the same one-based project numbers shown in privacy mode.
    let projectProviders: [UInt64]
    private struct ProjectTotals {
        var sums = Sums()
        var providers: UInt64 = 0

        mutating func add(_ row: Entry) {
            sums.add(row)
            providers |= row.provider.searchBit
        }
    }

    public let rows: [Entry]
    public let total, cached, net, shown: Int?
    /// Input includes cache writes and, unless excluded, cache reads.
    /// Missing cache data can obscure net input without obscuring output.
    public let inputTokens, outputTokens: Int?
    public let cacheWriteTokens: Int?
    /// Net already excludes cache reads in either display mode. Without a
    /// separate write count, the rest of input cannot be split reliably.
    public var ordinaryInputTokens: Int? {
        guard let net, let cacheWriteTokens, let outputTokens else { return nil }
        return net - cacheWriteTokens - outputTokens
    }
    public var canChartComposition: Bool {
        (shareTotal ?? 0) > 0 && ordinaryInputTokens != nil
    }
    public let projects: [Ranking]
    public let projectNumbers:[String:Int]
    public let sources: [SourceState]
    /// A restored rule can coexist with local rows. It restricts coverage
    /// without changing the last import status or removing retained usage.
    public let excludedTools: [Provider]
    public let partial: Bool
    /// Partial rows retain their counts but cannot establish a share of the whole.
    public var shareTotal: Int? { partial ? nil : shown }
    public let cost: Double?
    public let excluding: Bool

    init(rows: [Entry], sources: [SourceState], excluding: Bool, excludedTools: [Provider]) {
        let sums = Sums(rows)
        self.rows = rows
        self.excluding = excluding
        self.sources = sources
        self.excludedTools = excludedTools
        partial = !excludedTools.isEmpty || sources.contains(where: \.incomplete)
        total = sums.total
        cached = sums.read
        cacheWriteTokens = sums.write
        net = sums.net
        cost = sums.cost
        shown = excluding ? sums.net : sums.total
        outputTokens = sums.output
        if let shown, let outputTokens { inputTokens = shown - outputTokens }
        else { inputTokens = nil }
        var byProject = [String:ProjectTotals]()
        var latest = [Entry]()
        for row in rows {
            byProject[row.project, default: ProjectTotals()].add(row)
            if latest.count < 3, !latest.contains(where: { $0.session == row.session }) {
                latest.append(row)
            }
        }
        recent = latest
        var numbers = [String:Int](minimumCapacity: byProject.count)
        var providers = [UInt64]()
        providers.reserveCapacity(byProject.count)
        for name in byProject.keys.sorted() {
            providers.append(byProject[name]!.providers)
            numbers[name] = providers.count
        }
        projectNumbers = numbers
        projectProviders = providers
        projects = byProject.map { name, totals in
            let x = totals.sums
            return Ranking(id:name,total:x.total ?? 0,cached:x.read,shown:excluding ? x.net : x.total,count:x.count)
        }.sorted {
            if $0.shown == $1.shown { return $0.id < $1.id }
            return ($0.shown ?? -1) > ($1.shown ?? -1)
        }
        changedLeaders = !partial && cached != nil ? Self.leaderChange(projects) : nil
    }

    public func sessionTotals() -> [String:Int] {
        var bySession = [String:Sums]()
        for row in rows { bySession[row.session,default:Sums()].add(row) }
        return bySession.compactMapValues { excluding ? $0.net : $0.total }
    }

    public func focus(project: String?, session: String?) -> Board {
        // The first three distinct session IDs also tell us whether the
        // entire snapshot already belongs to this one session.
        if (project == nil || (projects.count == 1 && projects.first?.id == project)),
           (session == nil || (recent.count == 1 && recent.first?.session == session)) {
            return self
        }
        let filtered = rows.filter { (project == nil || $0.project == project) && (session == nil || $0.session == session) }
        let scoped = sources.map { status in
            var s = Sums()
            for row in filtered where row.provider == status.id { s.add(row) }
            return SourceState(id:status.id,count:s.count,total:s.total,cached:s.read,
                               skipped:status.skipped,duplicates:status.duplicates,conflicts:status.conflicts,unavailable:status.unavailable,hasGap:status.hasGap,
                               restoredGap:status.restoredGap,lastSuccess:status.lastSuccess,earliest:status.earliest,latest:status.latest,
                               issues:status.issues,change:status.change)
        }
        return Board(rows:filtered, sources:scoped, excluding:excluding, excludedTools:excludedTools)
    }
}


struct Health: Codable, Equatable {
    var skipped = 0
    var duplicates = 0
    var unavailable = false
    var hasGap: Bool?
    // No archive can certify which local files covered the missed events.
    // Keep this separate from the current folder's access and pause state.
    var restoredGap: Bool?
    var incomplete: Bool {
        unavailable || hasGap == true || restoredGap == true || skipped > 0 || issues?.isEmpty == false
    }
    var issues: [ScanIssue]?
    var change: SourceChange?
    var lastSuccess, earliest, latest: Date?
}

private extension CounterRange {
    var valid: Bool {
        let parts = [cached,written,output].compactMap { $0 }
        return before >= 0 && after > before && after <= ImportCounts.limit &&
            parts.allSatisfy { (0...after).contains($0) } && parts.reduce(0,+) <= after
    }

    var endpoint: ImportCounts {
        get throws { try ImportCounts(after,cached:cached,written:written,output:output) }
    }
}

public enum EraseScope: Equatable {
    case all, day(Date,Provider?), excludeDay(Date,Provider?), provider(Provider), project(String), excludeProject(String), session(String)
}

public struct Ledger {
    public var groups = ProjectGroups()
    var history: HistoryIndex?
    var activity = TurnBook()
    public var isWindow:Bool { history != nil }
    public var residentCount:Int { facts.count }
    public var rawProjects:[String] {
        if let history { return history.projects.keys.filter { $0 != "—" }.sorted() }
        return Set(facts.values.lazy.map(\.project)).subtracting(["—"]).sorted()
    }
    private(set) var endpoints: [String:CounterRange] = [:]
    var facts: [String:Entry] = [:]
    private(set) var disputes: [String:Provider] = [:]
    private(set) var blocked = Set<String>()
    // Raw project identifiers only. Clearing a group must also erase its private labels.
    public internal(set) var excludedProjects = Set<String>()
    var health: [Provider:Health] = [:]
    public private(set) var demo = false
    public internal(set) var updated: Date?
    public var count: Int { history?.count ?? facts.count }
    public var latest: Date? { history?.latest ?? facts.values.lazy.map(\.date).max() }
    public var hasState: Bool { updated != nil || !health.isEmpty || !blocked.isEmpty || !excludedProjects.isEmpty || activity != TurnBook() }
    public var conflictedCount:Int { disputes.count }
    public private(set) var databaseOverlapCount = 0

    // Keep the first format for each UTC day. Different time zones must
    // not turn an already withheld import into an addition after reopening.
    struct DatabaseDay: Hashable {
        let provider:Provider
        let scope: String
        let day: Double
    }
    static func databaseDay(_ date: Date, provider:Provider, scope: String) -> DatabaseDay {
        DatabaseDay(provider:provider,scope:scope,day:(date.timeIntervalSince1970 / 86_400).rounded(.down))
    }
    func databaseDays(oppositeTo snapshot: Bool) -> Set<DatabaseDay> {
        Set(facts.values.lazy.filter { $0.provider.usesExclusiveDatabaseDays && ($0.databaseSnapshot == true) != snapshot }
            .map { Self.databaseDay($0.date,provider:$0.provider,scope:$0.scope) })
    }
    public var exclusionCount: Int { blocked.count + excludedProjects.count }
    public init() {}

    static func codexParallelSeries(_ primary:String) -> String {
        key("codex-parallel",primary)
    }

    static func key(_ parts: String...) -> String {
        let data = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return hexKey(SHA256.hash(data:Data(data.utf8)))
    }

    static func hexKey(_ digest:some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding:bytes,as:UTF8.self)
    }

    static func alias(_ source: String, _ prefix: String) -> String {
        if source == "—" || source.isEmpty { return "—" }
        return prefix + "-" + key(prefix,source).prefix(10).uppercased()
    }

    private static func modelLabel(_ name:String?) -> String? {
        guard let name, ImportBatch.knownModels.contains(name) else { return nil }
        return name
    }

    @discardableResult
    public mutating func merge(_ report:ParseReport, from provider:Provider, account:String? = nil,
                               workspace:String? = nil, origin:SourceChange.Origin = .manual,
                               now:Date = Date(), calendar:Calendar = .current,
                               backfillGaps:[CollectionPolicy.Gap] = []) throws -> Date? {
        try mergeReporting(report,from:provider,account:account,workspace:workspace,origin:origin,
                           now:now,calendar:calendar,backfillGaps:backfillGaps).last
    }

    /// A preview needs this attempt's difference, even when a replay leaves
    /// the historical "last nonempty change" in source health untouched.
    public mutating func mergeReporting(_ report:ParseReport, from provider:Provider, account:String? = nil,
                                        workspace:String? = nil, origin:SourceChange.Origin = .manual,
                                        now:Date = Date(), calendar:Calendar = .current,
                                        backfillGaps:[CollectionPolicy.Gap] = []) throws -> (last:Date?, change:SourceChange) {
        guard !demo else { throw LocalError.demo }
        guard !isWindow else { throw LocalError.notPermitted }
        guard report.rows.count <= 250000, (0...100_000_000).contains(report.skipped), (0...99_000_000).contains(report.duplicates) else { throw LocalError.invalid }
        let scope: String
        if account == nil && workspace == nil {
            scope = "—"
        } else {
            // A partially specified scope must never fall into the local-only ledger.
            guard let a = account, let w = workspace,
                  !a.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !w.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw LocalError.invalid }
            scope = Self.key(provider.rawValue,a,w)
        }
        guard !report.databaseSnapshot || provider.usesExclusiveDatabaseDays else { throw LocalError.invalid }
        let otherDays = provider.usesExclusiveDatabaseDays ? databaseDays(oppositeTo:report.databaseSnapshot) : []
        // Grok Build stores project metadata in Cursor's local store. The
        // Cursor estimate has no request IDs to match against the daemon.
        // Keep the first of those two measurements per UTC day. Dashboard
        // CSV remains independent of local Grok calls.
        var editorDays = Set<Double>()
        if provider == .grokBuild || (provider == .cursor && report.databaseSnapshot) {
            for row in facts.values where row.scope == scope {
                if (provider == .grokBuild && row.provider == .cursor && row.databaseSnapshot == true) ||
                    (provider == .cursor && row.provider == .grokBuild) {
                    editorDays.insert(Self.databaseDay(row.date,provider:provider,scope:scope).day)
                }
            }
        }
        // An Antigravity status sample is cumulative. Per-request exports and
        // status samples cannot safely be added within the same conversation.
        var gravityFormats = [String:Bool]()
        if provider == .antigravity {
            for entry in facts.values where entry.provider == .antigravity {
                gravityFormats[entry.session] = entry.series != nil
            }
        }
        var overlaps = 0
        var next = facts
        if facts.isEmpty { next.reserveCapacity(report.rows.count) }
        var watermarks = endpoints
        var added = Set<String>()
        var conflicts = disputes
        var state = Health(skipped:report.skipped,duplicates:report.duplicates)
        state.restoredGap = health[provider]?.restoredGap
        var difference = SourceChange(origin:origin,observed:now)
        let today = calendar.startOfDay(for:now)
        guard backfillGaps.isEmpty || origin == .backfill else { throw LocalError.invalid }
        let intake = try IntakeClassifier(now:now,today:today,approved:backfillGaps)
        state.record(report.issues)
        for key in report.conflicts {
            guard !key.isEmpty else { throw LocalError.invalid }
            let id = Self.key(provider.rawValue,scope,key)
            if !blocked.contains(id) {
                conflicts[id] = provider
                next.removeValue(forKey:id)
            }
        }
        // Normalize split cumulative files in chronological order. Keep ordinary
        // response events in input order so replay never moves a verified parent.
        let snapshots = report.rows.filter { $0.cumulative != nil }.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            return ($0.cumulative?.after ?? 0) < ($1.cumulative?.after ?? 0)
        }
        var lastProject = "", lastProjectAlias = "—", lastSession = "", lastSessionAlias = "—"
        for i in 0..<(report.rows.count + snapshots.count) {
            let usage: Usage
            if i < report.rows.count {
                guard report.rows[i].cumulative == nil else { continue }
                usage = report.rows[i]
            } else { usage = snapshots[i-report.rows.count] }
            guard !usage.id.isEmpty else { throw LocalError.invalid }
            let id = Self.key(provider.rawValue,scope,usage.id)
            if blocked.contains(id) || conflicts[id] != nil || isDayBlocked(provider,date:usage.date) { state.duplicates += 1; continue }
            // Reject before touching the session watermark, including the first
            // snapshot of a session that has never been seen on this device.
            if !lastProject.utf8.elementsEqual(usage.project.utf8) {
                lastProject = usage.project
                lastProjectAlias = Self.alias(usage.project,"P")
            }
            if excludedProjects.contains(lastProjectAlias) { state.duplicates += 1; continue }
            if (!otherDays.isEmpty && otherDays.contains(Self.databaseDay(usage.date,provider:provider,scope:scope))) ||
                (!editorDays.isEmpty && editorDays.contains(Self.databaseDay(usage.date,provider:provider,scope:scope).day)) {
                overlaps += 1
                state.skipped += 1
                continue
            }
            if i == 0 || !lastSession.utf8.elementsEqual(usage.session.utf8) || usage.session.isEmpty {
                lastSession = usage.session
                lastSessionAlias = usage.session == "—" ? "—" : Self.alias(Self.key(provider.rawValue,scope,usage.session),"S")
            }
            if provider == .antigravity {
                let cumulative = usage.cumulative != nil
                let series = Self.key("cumulative",provider.rawValue,scope,usage.session)
                if (gravityFormats[lastSessionAlias].map { $0 != cumulative } ?? false) ||
                    (!cumulative && (watermarks[series] != nil || blocked.contains(series))) {
                    overlaps += 1
                    state.skipped += 1
                    continue
                }
            }
            var cumulativeKey:String?
            var total = usage.total
            var cached = usage.cached
            var written = usage.written
            var output = usage.output
            if let range = usage.cumulative {
                guard range.valid, usage.session != "—", usage.total > 0, usage.total <= range.after - range.before
                else { throw LocalError.invalid }
                let main = Self.key("cumulative",provider.rawValue,scope,usage.session)
                let parallel = provider == .codex && usage.parallelCodex
                let series = parallel ? Self.codexParallelSeries(main) : main
                if parallel && blocked.contains(main) { state.skipped += 1; continue }
                if let prior = next[id], prior.series != series, provider == .codex {
                    state.duplicates += 1
                    continue
                }
                guard !blocked.contains(series) else { state.skipped += 1; continue }
                if let old = watermarks[series] {
                    if range.after <= old.after {
                        if next[id] == nil { state.skipped += 1 }
                        else { state.duplicates += 1 }
                        continue
                    }
                    if old.after > range.after - total {
                        guard let change = try? range.endpoint.delta(from:old.endpoint) else {
                            state.skipped += 1
                            continue
                        }
                        total = change.total
                        cached = change.cached
                        written = change.written
                        output = change.output
                    }
                }
                watermarks[series] = range
                cumulativeKey = series
            }
            if provider == .antigravity { gravityFormats[lastSessionAlias] = cumulativeKey != nil }
            var entry = Entry(id:id,provider:provider,scope:scope,project:lastProjectAlias,
                              session:lastSessionAlias,date:usage.date,model:Self.modelLabel(usage.model),
                              total:total,cached:cached,written:written,output:output,cost:nil,series:cumulativeKey,databaseSnapshot:report.databaseSnapshot ? true : nil,
                              rejectedModel:usage.responseLabel == .rejected ? true : nil,attribution:usage.attribution)
            guard entry.valid else { throw LocalError.invalid }
            if let prior = next[id] {
                if provider == .claude, usage.claudeCompletion, prior.output == 0,
                   prior.date == entry.date, prior.session == entry.session, prior.project == entry.project,
                   prior.model == entry.model, prior.cached == entry.cached, prior.written == entry.written,
                   entry.total > prior.total, entry.output == entry.total - prior.total {
                    entry.intakeTiming = prior.intakeTiming
                    entry.cacheRefined = prior.cacheRefined
                    next[id] = entry
                    continue
                }
                // Replays never move a response to another day or project.
                let different = prior.model != nil && entry.model != nil && prior.model != entry.model
                let rejected = prior.rejectedModel == true || entry.rejectedModel == true ||
                    (provider == .codex && usage.responseLabel != nil && different)
                // Editor workspace metadata is optional. It can fill a missing
                // association but cannot move an already attributed message.
                let project = (provider == .cursor && report.databaseSnapshot) || provider == .grokBuild
                    ? (prior.project == "—" ? entry.project : prior.project)
                    : provider.replayProject(prior.project,entry.project)
                var enriched = Entry(id:id,provider:provider,scope:scope,project:project ?? prior.project,
                    session:prior.session,date:prior.date,model:rejected ? nil : prior.model ?? entry.model,total:prior.total,
                    cached:prior.cached ?? entry.cached,written:prior.written ?? entry.written,
                    output:prior.output ?? entry.output,cost:nil,databaseSnapshot:prior.databaseSnapshot,rejectedModel:rejected ? true : nil,
                    attribution:UsageAttribution.merge(prior.attribution,entry.attribution))
                enriched.intakeTiming = prior.intakeTiming
                enriched.cacheRefined = prior.cacheRefined ||
                    (!added.contains(id) && prior.cached == nil && entry.cached != nil)
                let incompatible = prior.databaseSnapshot != entry.databaseSnapshot || prior.total != entry.total || prior.session != entry.session ||
                    project == nil || !enriched.valid ||
                    (different && !rejected) ||
                    (entry.cached != nil && entry.cached != enriched.cached) ||
                    (entry.output != nil && entry.output != enriched.output) ||
                    (entry.written != nil && entry.written != enriched.written)
                if incompatible {
                    conflicts[id] = provider
                    next.removeValue(forKey:id)
                } else {
                    state.duplicates += 1
                    if prior != enriched { next[id] = enriched }
                }
            } else {
                entry.intakeTiming = intake.timing(entry)
                next[id] = entry
                added.insert(id)
            }
        }
        // A late marker can refine an existing response, never create one.
        if provider == .codex {
            for (raw,claim) in report.purposeUpdates {
                let id = Self.key(provider.rawValue,scope,raw.id)
                let owner = Self.alias(Self.key(provider.rawValue,scope,raw.session),"S")
                guard var row = next[id], let prior = row.attribution, row.provider == provider,
                      row.scope == scope, row.session == owner,
                      prior.binding == claim.binding || claim == .ambiguous else { continue }
                row.attribution = UsageAttribution.merge(prior,claim)
                next[id] = row
            }
        }
        guard state.skipped <= 100_000_000, state.duplicates <= 100_000_000, next.count + conflicts.count + blocked.count + excludedProjects.count + watermarks.count <= 500000 else { throw LocalError.tooLarge }
        if conflicts.count != disputes.count {
            for (id,p) in conflicts where p == provider && disputes[id] == nil {
                if let previous = facts[id] { difference.retract(previous) }
            }
        }
        if provider.supportsTurns, !report.turns.isEmpty {
            let prior = self
            activity.ingest(report.turns,provider:provider,scope:scope,blocked:blocked,excludedProjects:excludedProjects) { prior.isDayBlocked(provider,date:$0) }
        }
        endpoints = watermarks
        let prune = conflicts.count != disputes.count && groups != ProjectGroups()
        disputes = conflicts
        var missingCache = false
        for row in next.values where row.provider == provider {
            if provider.tracksCacheSubtotal && (row.cached == nil || row.written == nil) { missingCache = true }
            if added.contains(row.id) { difference.insert(row,today:today) }
            else if let original = facts[row.id], row != original {
                difference.enrich(row,extraOutput:row.total - original.total)
            }
            state.earliest = min(state.earliest ?? row.date,row.date)
            state.latest = max(state.latest ?? row.date,row.date)
        }
        facts = next
        if prune { groups.retain(Set(rawProjects)) }
        updated = now
        databaseOverlapCount = overlaps
        var coverage = report.issues
        if overlaps > 0 { coverage.insert(.overlap) }
        if missingCache { coverage.insert(.missingCache) }
        state.record(coverage)
        state.change = difference.changed ? difference : health[provider]?.change
        state.lastSuccess = updated
        health[provider] = state
        return (added.lazy.compactMap { next[$0]?.date }.max(),difference)
    }

    public func healthCounts(_ provider:Provider) -> (skipped:Int, duplicates:Int) {
        let h = health[provider] ?? Health()
        return (h.skipped,h.duplicates)
    }

    public func isUnavailable(_ provider:Provider) -> Bool { health[provider]?.unavailable ?? false }
    public mutating func markGap(_ provider:Provider) {
        health[provider,default:Health()].hasGap = true
    }
    public mutating func fail(_ provider:Provider) {
        health[provider,default:Health()].unavailable = true
    }

    static func dayKey(_ p:Provider?,_ day:Date, zone:TimeZone = .current) -> String {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let d = calendar.dateComponents([.year,.month,.day],from:day)
        return Self.key("exclude-day",p?.rawValue ?? "*","\(d.year ?? 0)-\(d.month ?? 0)-\(d.day ?? 0)")
    }
    public func isDayBlocked(_ p:Provider,date:Date) -> Bool {
        !blocked.isEmpty && (blocked.contains(Self.dayKey(p,date)) || blocked.contains(Self.dayKey(nil,date)))
    }

    /// Test only a selected civil day. No enumeration of past dates or
    /// plaintext list of excluded dates is kept.
    public func dayExclusions(on date:Date, provider:Provider? = nil, zone:TimeZone = .current) -> [Provider] {
        guard !blocked.isEmpty else { return [] }
        let tools = provider.map { [$0] } ?? Provider.allCases
        if blocked.contains(Self.dayKey(nil,date,zone:zone)) { return tools }
        return tools.filter { blocked.contains(Self.dayKey($0,date,zone:zone)) }
    }

    // Only the vault may publish this change. Never accept arbitrary
    // exclusions to delete, or reconstitute previously erased usage.
    mutating func reopenDay(_ date:Date, provider:Provider?, zone:TimeZone) throws
        -> (removed:[String],added:[String]) {
        let all = Self.dayKey(nil,date,zone:zone)
        let split = blocked.remove(all) != nil
        var removed = split ? [all] : [], added = [String]()
        for tool in Provider.allCases {
            let key = Self.dayKey(tool,date,zone:zone)
            if provider == nil || provider == tool {
                if blocked.remove(key) != nil { removed.append(key) }
            } else if split && blocked.insert(key).inserted {
                added.append(key)
            }
        }
        guard !removed.isEmpty else { throw LocalError.notPermitted }
        return (removed,added)
    }

    private func matching(_ scope:EraseScope, calendar:Calendar = .current) -> (Entry) -> Bool {
        switch scope {
        case .all: return { _ in true }
        case let .day(day,p), let .excludeDay(day,p):
            guard let range = calendar.dateInterval(of:.day,for:day) else { return { _ in false } }
            return { (p == nil || $0.provider == p) && $0.date >= range.start && $0.date < range.end }
        case let .provider(p): return { $0.provider == p }
        case let .project(project), let .excludeProject(project): return { [groups] in groups.resolve($0.project) == project }
        case let .session(session): return { $0.session == session && session != "—" }
        }
    }
    /// A cold date must be loaded before it can be reviewed. Never report a
    /// partial count as the number of records a full-ledger erase will remove.
    public func affected(_ scope:EraseScope, calendar:Calendar = .current) -> Int? {
        if case .all = scope { return count }
        if let history {
            switch scope {
            case .all: return count
            case .day(let day,_), .excludeDay(let day,_):
                guard let required = try? HistoryIndex.buckets(for:day,calendar:calendar),
                      required.subtracting(history.loaded).allSatisfy({ history.ids[$0] == nil }) else { return nil }
            case .provider(let provider): return history.providers[provider] ?? 0
            case .project(let id), .excludeProject(let id):
                guard groups.resolve(id) == id else { return 0 }
                return groups.members(of:id).reduce(0) { $0 + (history.projects[$1] ?? 0) }
            case .session(let id): return history.sessionCount(id)
            }
        }
        let match = matching(scope,calendar:calendar)
        return facts.values.reduce(0) { $0 + (match($1) ? 1 : 0) }
    }

    public mutating func remove(_ scope:EraseScope) {
        guard !isWindow else { return }
        if case .all = scope { clear(); return }
        if case let .excludeProject(id) = scope {
            guard id != "—", groups.resolve(id) == id, facts.values.contains(where: { $0.project == id }) else { return }
            excludedProjects.formUnion(groups.members(of:id))
        }
        // A withdrawn row may no longer be present to identify its provider.
        // Drop the compact import receipts on every deletion, even an empty day.
        for p in Provider.allCases { health[p]?.change = nil }
        if case let .excludeDay(day,p) = scope { blocked.insert(Self.dayKey(p,day)) }
        let removed = facts.values.filter(matching(scope))
        activity.erase(scope,removed:removed,groups:groups)
        let providers = Set(removed.map(\.provider))
        for row in removed {
            blocked.insert(row.id)
            facts.removeValue(forKey:row.id)
            if let series = row.series {
                blocked.insert(series)
                endpoints.removeValue(forKey:series)
            }
        }
        // Earlier JSON snapshots did not link cumulative rows to endpoints.
        // Never retain a historical counter when its attribution is ambiguous.
        if removed.contains(where: { $0.series == nil && ($0.provider == .codex || $0.provider == .antigravity) }) {
            let linked = Set(facts.values.compactMap(\.series))
            for key in Array(endpoints.keys) where !linked.contains(key) {
                blocked.insert(key)
                endpoints.removeValue(forKey:key)
            }
        }
        if case let .provider(p) = scope {
            for key in disputes.compactMap({ $0.value == p ? $0.key : nil }) {
                blocked.insert(key)
                disputes.removeValue(forKey:key)
            }
            health.removeValue(forKey:p)
        }
        for provider in providers {
            let rows = facts.values.filter { $0.provider == provider }
            if rows.isEmpty { health.removeValue(forKey:provider) }
            else {
                health[provider]?.earliest = rows.map(\.date).min()
                health[provider]?.latest = rows.map(\.date).max()
                if provider.tracksCacheSubtotal, let issues = health[provider]?.issues,
                   issues.contains(.missingCache), rows.allSatisfy({ $0.cached != nil && $0.written != nil }) {
                    health[provider]?.record(Set(issues).subtracting([.missingCache]))
                }
            }
        }
        groups.retain(Set(rawProjects))
        if facts.isEmpty { updated = nil }
    }

    public mutating func clear() {
        guard !isWindow else { return }
        activity.erase(.all,removed:[],groups:groups)
        groups = ProjectGroups()
        blocked.formUnion(endpoints.keys)
        endpoints.removeAll()
        blocked.formUnion(facts.keys)
        blocked.formUnion(disputes.keys)
        facts.removeAll()
        disputes.removeAll()
        health.removeAll()
        updated = nil
    }

    public func board(on day:Date, provider:Provider? = nil, net:Bool = false,
                      calendar:Calendar = .current, through:Date? = nil) -> Board {
        let interval = calendar.dateInterval(of:.day,for:day)
        let start = interval?.start ?? day
        let end = interval?.end ?? day
        var rows = facts.values.filter { (provider == nil || $0.provider == provider) &&
            $0.date >= start && $0.date < end && $0.date <= (through ?? end) }
        rows.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        let sources = sourceStates(provider:provider, rows:rows)
        let grouped = groups == ProjectGroups() ? rows : rows.map(mapped)
        return Board(rows:grouped,sources:sources,excluding:net,
                     excludedTools:dayExclusions(on:day,provider:provider,zone:calendar.timeZone))
    }

    func sourceStates(provider:Provider?, rows:[Entry]) -> [SourceState] {
        Provider.allCases.filter { provider == nil || $0 == provider }.map { p in
            let h = health[p] ?? Health()
            var s = Sums()
            for row in rows where row.provider == p { s.add(row) }
            return SourceState(id:p,count:s.count,total:s.total,cached:s.read,skipped:h.skipped,
                               duplicates:h.duplicates,conflicts:disputes.values.filter { $0 == p }.count,unavailable:h.unavailable,hasGap:h.hasGap == true,
                               restoredGap:h.restoredGap == true,lastSuccess:h.lastSuccess,earliest:h.earliest,latest:h.latest,issues:h.issues ?? [],change:h.change)
        }
    }

    func mapped(_ row:Entry) -> Entry {
        let project = groups.resolve(row.project)
        guard project != row.project else { return row }
        return Entry(id:row.id,provider:row.provider,scope:row.scope,project:project,session:row.session,
                     date:row.date,model:row.model,total:row.total,cached:row.cached,written:row.written,
                     output:row.output,cost:row.cost,series:row.series,databaseSnapshot:row.databaseSnapshot,rejectedModel:row.rejectedModel,attribution:row.attribution,
                     intakeTiming:row.intakeTiming,cacheRefined:row.cacheRefined)
    }

    private struct Archive<Row: Codable>: Codable {
        let version: Int
        var groups: ProjectGroups? = nil
        let rows: [Row]
        let disputed: [String:Provider]
        let blocked: [String]
        let endpoints: [String:CounterRange]
        let health: [String:Health]
        let updated: Date?
        var activity:TurnBook? = nil
        var excludedProjects:[String]? = nil
    }
    private static func encode<T:Encodable>(_ value:T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    public func saved() throws -> Data { try archive(version:1) { $0 } }

    func compactBackup(version:Int = 2) throws -> Data { try archive(version:version, row:BackupRow.init) }

    private func archive<Row:Codable>(version:Int, row:(Entry)->Row) throws -> Data {
        guard !demo else { throw LocalError.demo }
        guard !isWindow else { throw LocalError.notPermitted }
        return try Self.encode(Archive(version:version,groups:groups,rows:facts.values.sorted{$0.id < $1.id}.map(row),
                                       disputed:disputes,blocked:blocked.sorted(),endpoints:endpoints,
                                       health:Dictionary(uniqueKeysWithValues:health.map { ($0.key.rawValue,$0.value) }),
                                       updated:updated,activity:activity == TurnBook() ? nil : activity,
                                       excludedProjects:excludedProjects.isEmpty ? nil : excludedProjects.sorted()))
    }

    public static func restore(_ bytes:Data) throws -> Ledger {
        try restoreArchive(bytes, version:1) { (row:Entry) in row }
    }

    static func restoreCompactBackup(_ bytes:Data, version:Int = 2) throws -> Ledger {
        try restoreArchive(bytes, version:version) { (row:BackupRow) in row.entry }
    }

    private static func restoreArchive<Row:Codable>(_ bytes:Data, version:Int, entry:(Row)->Entry) throws -> Ledger {
        let a = try JSONDecoder().decode(Archive<Row>.self,from:bytes)
        guard a.version == version else { throw LocalError.unsupportedVersion }
        guard a.rows.count + a.blocked.count + a.disputed.count + a.endpoints.count <= 500000 else { throw LocalError.tooLarge }
        var rows = [String:Entry]()
        for item in a.rows {
            let row = entry(item)
            guard rows.updateValue(row,forKey:row.id) == nil else { throw LocalError.invalid }
        }
        var health = [Provider:Health]()
        for (key,value) in a.health {
            guard let p = Provider(rawValue:key) else { throw LocalError.invalid }
            health[p] = value
        }
        let projects = Set(a.excludedProjects ?? [])
        if let ids = a.excludedProjects {
            guard !ids.isEmpty, ids == projects.sorted() else { throw LocalError.invalid }
        }
        let blocked = Set(a.blocked)
        guard blocked.count == a.blocked.count else { throw LocalError.invalid }
        return try restore(facts:rows,disputes:a.disputed,blocked:blocked,endpoints:a.endpoints,
                           health:health,updated:a.updated,groups:a.groups ?? ProjectGroups(),activity:a.activity ?? TurnBook(),excludedProjects:projects)
    }
    static func keyOK(_ id:String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func aliasOK(_ value:String, _ prefix:String) -> Bool {
        value == "—" || (value.utf8.count == 12 && value.hasPrefix(prefix) &&
                value.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) || (65...70).contains($0) })
    }
    static func validStoredEntry(_ entry:Entry) -> Bool {
        (entry.series.map(keyOK) ?? true) && entry.valid && entry.cost == nil && keyOK(entry.id)
            && (entry.scope == "—" || keyOK(entry.scope)) && entry.model == modelLabel(entry.model)
            && aliasOK(entry.project,"P-") && aliasOK(entry.session,"S-")
    }
    static func restore(facts:[String:Entry],disputes:[String:Provider],blocked:Set<String>,
                        endpoints:[String:CounterRange],health:[Provider:Health],updated:Date?,
                        groups:ProjectGroups = ProjectGroups(), history:HistoryIndex? = nil,
                        activity:TurnBook = TurnBook(), excludedProjects:Set<String> = []) throws -> Ledger {
        guard (history?.count ?? facts.count) + blocked.count + disputes.count + endpoints.count + excludedProjects.count <= 500000 else { throw LocalError.tooLarge }
        var book = Ledger()
        guard excludedProjects.allSatisfy({ $0 != "—" && aliasOK($0,"P-") }),
              history.map({ excludedProjects.isDisjoint(with:$0.projects.keys) }) ?? true
        else { throw LocalError.invalid }
        book.excludedProjects = excludedProjects
        guard activity.valid, activity.sessions.values.allSatisfy({ session in
            !excludedProjects.contains(session.project) &&
            blocked.isDisjoint(with:session.rounds.keys) && session.rounds.values.allSatisfy {
                blocked.isDisjoint(with:$0.replies.keys)
            }
        }) else { throw LocalError.invalid }
        book.activity = activity
        book.blocked = blocked
        book.groups = groups
        guard book.blocked.allSatisfy(keyOK),
              disputes.keys.allSatisfy(keyOK), book.blocked.isDisjoint(with:disputes.keys)
        else { throw LocalError.invalid }
        guard endpoints.keys.allSatisfy(keyOK), book.blocked.isDisjoint(with:endpoints.keys),
              endpoints.values.allSatisfy({ $0.valid }) else { throw LocalError.invalid }
        book.endpoints = endpoints
        book.disputes = disputes
        book.updated = updated
        var gravityFormats = [String:Bool]()
        for (key,entry) in facts {
            if entry.provider == .antigravity {
                let cumulative = entry.series != nil
                if let prior = gravityFormats.updateValue(cumulative, forKey:entry.session), prior != cumulative {
                    throw LocalError.invalid
                }
            }
            guard key == entry.id, validStoredEntry(entry),
                  !book.blocked.contains(entry.id), !excludedProjects.contains(entry.project), book.disputes[entry.id] == nil
            else { throw LocalError.invalid }
        }
        book.facts = facts
        if facts.values.contains(where:{ $0.databaseSnapshot == true }) {
            guard book.databaseDays(oppositeTo:true).isDisjoint(with:book.databaseDays(oppositeTo:false)) else { throw LocalError.invalid }
        }
        book.history = history
        if groups != ProjectGroups() { book.groups.retain(Set(book.rawProjects)) }
        for (p,value) in health {
            guard value.valid
            else { throw LocalError.invalid }
            book.health[p] = value
        }
        return book
    }

    public func export(day:Date, provider:Provider?, net:Bool, calendar:Calendar = .current) throws -> Data {
        guard !demo else { throw LocalError.demo }
        guard !isWindow else { throw LocalError.notPermitted }
        return try daySummary(day:day,provider:provider,net:net,calendar:calendar)
    }

    // The vault can also supply a snapshot containing the entire requested
    // day. Reject any missing nonempty bucket before aggregating a window.
    func daySummary(day:Date, provider:Provider?, net:Bool, calendar:Calendar) throws -> Data {
        if let index = history {
            let required = try HistoryIndex.buckets(for:day,calendar:calendar)
            guard required.subtracting(index.loaded).allSatisfy({ index.ids[$0] == nil }) else {
                throw LocalError.notPermitted
            }
        }
        let board = board(on:day,provider:provider,net:net,calendar:calendar)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        let obj: [String:Any] = ["version":1,"date":fmt.string(from:day),"timezone":calendar.timeZone.identifier,
            "provider":provider?.rawValue ?? "all","excludingCache":net,"count":board.rows.count,"partial":board.partial,
            "total":board.total as Any? ?? NSNull(),"cacheRead":board.cached as Any? ?? NSNull(),
            "excludingCacheTotal":board.net as Any? ?? NSNull(),"shown":board.shown as Any? ?? NSNull()]
        return try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys])
    }
}

extension Ledger {
    public static func example(at now:Date = Date()) -> Ledger {
        var book = Ledger()
        book.demo = true
        book.updated = now
        let calendar = Calendar.current
        let daily = [127000,82000,168000,96000,56000,146000,73000]
        for (offset,day) in daily.enumerated() {
            let date = calendar.date(byAdding:.day,value:-offset,to:now) ?? now
            let start = calendar.startOfDay(for:date)
            let room = date.timeIntervalSince(start)
            for (index,split) in [40,35,30,14,8].enumerated() {
                let a = index < 3
                let normal = index == 4 ? day - [40,35,30,14].reduce(0) { $0 + day*$1/127 } : day*split/127
                let amount = offset == 1 ? [22000,20000,12000,18000,10000][index] : normal
                let cache = offset == 1 ? [18000,17000,11000,0,0][index] : (a ? amount*6/7 : 0)
                let exactCache = offset == 0 && a ? [34000,30000,26000][index] : cache
                let id = "sample-\(offset)-\(index)"
                // A label that appears only before the three retained turns.
                // The usual label also occurs on a compaction, under a different response.
                let early = offset == 3 && index == 0
                let compacted = early || (offset == 1 && index == 1)
                book.facts[id] = Entry(id:id,provider:a ? .codex : .claude,scope:"Demo",
                    project:a ? "Northstar" : "Paper Trail",session:a ? (index == 2 ? "Search" : "Timeline") : "Export",
                    date:date.addingTimeInterval(-min(Double(index*940),room*Double(index)/6)),
                    model:a ? (early ? "gpt-5-mini" : "gpt-5") : "claude-sonnet-4",total:amount,cached:exactCache,written:0,
                    output:amount/12,cost:Double(amount-exactCache)*0.000003+Double(exactCache)*0.0000003,
                    attribution:compacted ? UsageAttribution(binding:Ledger.key(id),source:.compaction) : nil)
            }
        }
        book.activity = TurnBook.demo(rows:book.facts)
        return book
    }
}

extension Board {
    private static func leaderChange(_ projects: [Ranking]) -> (full:String,net:String)? {
        guard projects.count >= 2 else { return nil }
        func leader(_ amount:(Ranking)->Int) -> String? {
            var high = -1
            var id:String?
            for project in projects {
                let n = amount(project)
                if n > high { high = n; id = project.id }
                else if n == high { id = nil }
            }
            return id
        }
        guard let full = leader({ $0.total }), let net = leader({ $0.total - ($0.cached ?? 0) }),
              full != net else { return nil }
        return (full, net)
    }
}
