import CryptoKit
import Foundation

/// A candidate value only. The caller must confirm and commit against the same revision.
public struct RestorePreview {
    public let ledger: Ledger
    public let added, skipped, conflicts: Int
    public let projectSkipped: Int
    public let created: Date
    public let version: Int
}

// v2 stores rows in positional form. Keep every bit of each identifier
// using JSON's Base64 data encoding. No compression dictionary is needed.
struct BackupRow: Codable {
    let entry: Entry
    init(_ entry: Entry) { self.entry = entry }

    func encode(to encoder: Encoder) throws {
        guard entry.cost == nil else { throw LocalError.invalid }
        var row = encoder.unkeyedContainer()
        try row.encode(LocalVault.digest(entry.id))
        try row.encode(entry.provider)
        try row.encode(entry.scope == "—" ? nil : LocalVault.digest(entry.scope))
        try row.encode(entry.project)
        try row.encode(entry.session)
        try row.encode(entry.date)
        try row.encode(entry.model)
        try row.encode(entry.total)
        try row.encode(entry.cached)
        try row.encode(entry.written)
        try row.encode(entry.output)
        try row.encode(entry.series.map(LocalVault.digest))
        if let evidence = entry.attribution {
            try row.encode(evidence.source)
            try row.encode(LocalVault.digest(evidence.binding))
        }
        if entry.databaseSnapshot == true { try row.encode("database") }
        if entry.rejectedModel == true { try row.encode(true) }
    }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        func key() throws -> String {
            let bytes = try row.decode(Data.self)
            guard bytes.count == 32 else { throw LocalError.invalid }
            return Ledger.hexKey(bytes)
        }
        let id = try key()
        let provider = try row.decode(Provider.self)
        let scope = try row.decodeNil() ? "—" : key()
        var result = try Entry(id:id, provider:provider, scope:scope,
            project:row.decode(String.self), session:row.decode(String.self),
            date:row.decode(Date.self), model:row.decode(String?.self),
            total:row.decode(Int.self), cached:row.decode(Int?.self),
            written:row.decode(Int?.self), output:row.decode(Int?.self), cost:nil)
        if try !row.decodeNil() { result.series = try key() }
        // v7 adds one trailing true flag, after the optional two-field attribution.
        if let count = row.count, count - row.currentIndex >= 2 {
            let source = try row.decode(UsagePurpose.self)
            result.attribution = try UsageAttribution(binding:key(),source:source)
        }
        if !row.isAtEnd, provider.usesExclusiveDatabaseDays {
            guard try row.decode(String.self) == "database" else { throw LocalError.invalid }
            result.databaseSnapshot = true
        }
        if !row.isAtEnd { result.rejectedModel = try row.decode(Bool.self) }
        guard row.isAtEnd else { throw LocalError.invalid }
        entry = result
    }
}

extension Ledger {
    public static let backupVersion = 13
    public var hasGeminiTurns:Bool { activity.hasGeminiTurns }
    public var hasClaudeTurns:Bool { activity.hasClaudeTurns }
    public var requiresNewSourceSupport:Bool {
        health[.grokBuild] != nil || disputes.values.contains(.grokBuild) ||
            health[.copilot] != nil || disputes.values.contains(.copilot) ||
            facts.values.contains { $0.provider == .grokBuild || $0.provider == .copilot || ($0.provider == .cursor && $0.databaseSnapshot == true) }
    }
    private var needsDatabaseBackup:Bool {
        facts.values.contains { $0.databaseSnapshot == true } || health.values.contains { $0.issues?.contains(.overlap) == true }
    }
    public var hasRestoredGaps:Bool { health.values.contains { $0.restoredGap == true } }
    private var needsModelBackup: Bool { facts.values.contains { $0.rejectedModel == true } }
    public var taskExclusionCount: Int { activity.explicitExclusionCount }
    private var needsReviewBackup: Bool { activity.hasReviews || facts.values.contains { $0.purpose == .review } }
    private var needsCompactBackup: Bool { facts.values.contains { $0.attribution != nil } }
    public static let backupByteLimit = 32 * 1024 * 1024

    // Keep the ledger in plaintext, with a short header and a binary checksum.
    // The digest detects accidental damage. It does not authenticate the sender.
    public func backup() throws -> Data {
        guard !demo else { throw LocalError.demo }
        let timestamp = Int(Date().timeIntervalSince1970)
        // Older readers validate exact bytes and would reject new activity keys.
        // Keep writing the previous formats whenever the extra field is absent.
        let version = hasGeminiTurns ? Self.backupVersion : hasClaudeTurns ? 12 : requiresNewSourceSupport ? 11 : needsDatabaseBackup ? 10 : !excludedProjects.isEmpty ? 9 : hasRestoredGaps ? 8 : needsModelBackup ? 7 : activity.hasMultipleInputs ? 6 : activity.hasOutputs ? 5 : needsReviewBackup ? 4 : activity.hasNotices ? 3 : needsCompactBackup ? 2 : 1
        var bytes = Data("TokenCounter\n\(version)\n\(timestamp)\n".utf8)
        let body = try version == 1 ? saved() : compactBackup(version:version)
        guard bytes.count + body.count + SHA256.byteCount <= Self.backupByteLimit else {
            throw LocalError.tooLarge
        }
        bytes.append(body)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        return bytes
    }

    private static func unpack(_ bytes: Data) throws -> (Ledger, Date, Int) {
        guard bytes.count <= backupByteLimit else { throw LocalError.tooLarge }
        let payload = bytes.dropLast(SHA256.byteCount)
        let header = payload.prefix(64).split(separator: 10, maxSplits: 3, omittingEmptySubsequences: false)
        guard header.count == 4, header[0].elementsEqual("TokenCounter".utf8) else { throw LocalError.invalid }
        let version: Int
        if header[1].elementsEqual("1".utf8) { version = 1 }
        else if header[1].elementsEqual("2".utf8) { version = 2 }
        else if header[1].elementsEqual("3".utf8) { version = 3 }
        else if header[1].elementsEqual("4".utf8) { version = 4 }
        else if header[1].elementsEqual("5".utf8) { version = 5 }
        else if header[1].elementsEqual("6".utf8) { version = 6 }
        else if header[1].elementsEqual("7".utf8) { version = 7 }
        else if header[1].elementsEqual("8".utf8) { version = 8 }
        else if header[1].elementsEqual("9".utf8) { version = 9 }
        else if header[1].elementsEqual("10".utf8) { version = 10 }
        else if header[1].elementsEqual("11".utf8) { version = 11 }
        else if header[1].elementsEqual("12".utf8) { version = 12 }
        else if header[1].elementsEqual("13".utf8) { version = 13 }
        else { throw LocalError.unsupportedVersion }
        guard let seconds = Int(String(decoding: header[2], as: UTF8.self)),
              (0...253402300799).contains(seconds), header[2].elementsEqual(String(seconds).utf8),
              bytes.suffix(SHA256.byteCount).elementsEqual(SHA256.hash(data: payload))
        else { throw LocalError.invalid }

        let body = payload[header[3].startIndex...]
        // Compare against the writer for this exact format, including older
        // v1 archives with attribution. Reject unknown and duplicate keys.
        let source: Ledger
        if version == 1 {
            source = try Ledger.restore(body)
            guard !source.hasGeminiTurns, !source.hasClaudeTurns, !source.requiresNewSourceSupport, !source.needsDatabaseBackup, source.excludedProjects.isEmpty, !source.hasRestoredGaps, !source.needsModelBackup, !source.activity.hasMultipleInputs, !source.activity.hasOutputs, !source.activity.hasNotices, !source.needsReviewBackup,
                  try source.saved() == body else { throw LocalError.invalid }
        } else {
            source = try Ledger.restoreCompactBackup(body, version:version)
            guard source.hasGeminiTurns == (version == 13),
                  version >= 13 || source.hasClaudeTurns == (version == 12),
                  version >= 12 || source.requiresNewSourceSupport == (version == 11),
                  version >= 11 || source.needsDatabaseBackup == (version == 10),
                  version >= 10 || !source.excludedProjects.isEmpty == (version == 9),
                  version >= 9 || source.hasRestoredGaps == (version == 8),
                  version >= 8 || source.needsModelBackup == (version == 7),
                  version >= 7 || source.activity.hasMultipleInputs == (version == 6),
                  version >= 6 || source.activity.hasOutputs == (version == 5),
                  version >= 5 || source.needsReviewBackup == (version == 4),
                  version >= 4 || source.activity.hasNotices == (version == 3),
                  version >= 3 || source.needsCompactBackup,
                  try source.compactBackup(version:version) == body else { throw LocalError.invalid }
        }
        let dates = [source.updated] + source.health.values.flatMap { [$0.earliest, $0.latest, $0.lastSuccess] }
        guard dates.compactMap({ $0 }).allSatisfy({ (0...253402300799).contains($0.timeIntervalSince1970) }),
              Set(source.endpoints.keys).isDisjoint(with: source.facts.keys),
              Set(source.endpoints.keys).isDisjoint(with: source.disputes.keys)
        else { throw LocalError.invalid }
        return (source, Date(timeIntervalSince1970: Double(seconds)), version)
    }

    public func restoring(_ data: Data, policies: [Provider: CollectionPolicy]) throws -> RestorePreview {
        guard !demo else { throw LocalError.demo }
        guard !isWindow else { throw LocalError.notPermitted }
        let (source, created, version) = try Self.unpack(data)
        var rows = facts, watermarks = endpoints, issues = disputes
        var exclusions = blocked
        var skipped = 0, conflicts = 0, projectSkipped = 0
        // A foreign rule may conflict even without matching event IDs. Never
        // discard existing rows or marker-only tasks to make a rule fit.
        var projects = excludedProjects
        if !source.excludedProjects.isEmpty {
            let present = Set(facts.values.lazy.map(\.project)).union(activity.sessions.values.lazy.map(\.project))
            for key in source.excludedProjects {
                if present.contains(key) { conflicts += 1 }
                else { projects.insert(key) }
            }
        }
        var affected = Set<Provider>()
        for key in source.blocked {
            if facts[key] != nil || disputes[key] != nil || endpoints[key] != nil { conflicts += 1 }
            else { exclusions.insert(key) }
        }
        // A date marker can cover a different set of event IDs on this Mac.
        // Retain those events and disclose the collision in the preview.
        if exclusions.count > blocked.count {
            for row in facts.values where !source.blocked.contains(row.id) &&
                source.isDayBlocked(row.provider, date: row.date) &&
                !isDayBlocked(row.provider, date: row.date) { conflicts += 1 }
        }
        for (key, provider) in source.disputes {
            let policy = policies[provider] ?? CollectionPolicy()
            if blocked.contains(key) || policy.paused || !policy.gaps.isEmpty || issues[key] == provider {
                skipped += 1
            } else {
                conflicts += 1
                if facts[key] == nil && issues[key] == nil { issues[key] = provider }
            }
        }

        func excluded(_ row: Entry) -> Bool {
            let p = row.provider
            if blocked.contains(row.id) || isDayBlocked(p, date: row.date) ||
                source.isDayBlocked(p, date: row.date) { return true }
            guard let policy = policies[p] else { return false }
            return policy.paused || policy.gaps.contains {
                $0.from <= row.date && (row.series != nil || row.date < $0.until)
            }
        }

        // Importing a backup cannot supply or replace a local event's purpose
        // evidence. Preserve the entire local row. Only incompatible known
        // labels or differences in the actual measurement count as conflicts.
        func matchesLocal(_ incoming: Entry) -> Bool {
            guard let existing = facts[incoming.id],
                  existing.purpose == incoming.purpose || existing.purpose == .unknown || incoming.purpose == .unknown
            else { return false }
            var candidate = incoming
            candidate.attribution = existing.attribution
            return candidate == existing
        }

        // Legacy archives may lack the link between a cumulative row and its
        // endpoint. Only copy these counters as a whole into a clean ledger.
        let incoming = Dictionary(grouping: source.facts.values, by: \.series)
        let local = Dictionary(grouping: facts.values, by: \.series)
        let orphans = Set(source.endpoints.keys).subtracting(incoming.keys.compactMap { $0 })
        let intact = !orphans.isEmpty && facts.isEmpty && excludedProjects.isEmpty && blocked.isEmpty && disputes.isEmpty && endpoints.isEmpty &&
            !policies.values.contains { $0.paused || !$0.gaps.isEmpty } &&
            !source.facts.values.contains(where: excluded)
        if intact {
            for key in orphans { watermarks[key] = source.endpoints[key] }
        }
        let localCounters = Set(facts.values.filter { $0.series != nil }.map(\.session))
        let localEvents = Set((local[nil] ?? []).map(\.session))

        // 0.135 knew only the main counter. A verified parallel series
        // may join it only if the backup contains that exact local history.
        var parallelParents = [String:String]()
        for case let main? in incoming.keys where incoming[main]?.first?.provider == .codex {
            let second = Self.codexParallelSeries(main)
            if incoming[second] != nil { parallelParents[second] = main }
        }
        func matchesPrimary(_ series:String, _ first:Entry) -> Bool {
            guard first.provider == .codex, let main = parallelParents[series],
                  let prior = local[main], let copy = incoming[main], let sample = prior.first,
                  sample.session == first.session, sample.scope == first.scope, sample.provider == .codex,
                  !exclusions.contains(main), endpoints[main] != nil, endpoints[main] == source.endpoints[main],
                  prior.count == copy.count else { return false }
            return copy.allSatisfy { matchesLocal($0) && !excluded($0) }
        }

        let localFiles = databaseDays(oppositeTo:true)
        let localSnapshots = databaseDays(oppositeTo:false)
        for (series, batch) in incoming {
            if let series {
                guard let first = batch.first, first.session != "—",
                      first.provider == .codex || first.provider == .antigravity,
                      batch.allSatisfy({ $0.session == first.session && $0.provider == first.provider &&
                          $0.scope == first.scope && $0.total > 0 }),
                      source.blocked.contains(series) ||
                          batch.reduce(0, { $0 + $1.total }) <= (source.endpoints[series]?.after ?? 0)
                else { throw LocalError.invalid }
                if blocked.contains(series) || parallelParents[series].map(exclusions.contains) == true ||
                    batch.contains(where: excluded) {
                    skipped += batch.count
                    continue
                }
                // A cumulative series is indivisible. Count all records newly
                // suppressed by a project rule, not ones already excluded.
                if !excludedProjects.isEmpty && batch.contains(where: { excludedProjects.contains($0.project) }) {
                    skipped += batch.count
                    projectSkipped += batch.count
                    continue
                }
            }

            var additions = [Entry]()
            var inconsistent = false
            for row in batch {
                if series == nil && excluded(row) {
                    skipped += 1
                } else if series == nil && excludedProjects.contains(row.project) {
                    skipped += 1
                    projectSkipped += 1
                } else if row.provider.usesExclusiveDatabaseDays &&
                    (row.databaseSnapshot == true ? localFiles : localSnapshots).contains(Self.databaseDay(row.date,provider:row.provider,scope:row.scope)) {
                    conflicts += 1
                } else if matchesLocal(row) {
                    skipped += 1
                } else if facts[row.id] != nil || disputes[row.id] != nil {
                    conflicts += 1
                    inconsistent = true
                } else if series == nil {
                    if localCounters.contains(row.session) ||
                        (!orphans.isEmpty && !intact && (row.provider == .codex || row.provider == .antigravity)) {
                        conflicts += 1
                    } else {
                        rows[row.id] = row
                        affected.insert(row.provider)
                    }
                } else {
                    additions.append(row)
                }
            }
            guard let series, let first = additions.first else { continue }
            // No per-row counter offsets survive. Accept a continuation only
            // when the full local history matches and the new delta fits.
            let previous = local[series] ?? []
            let old = endpoints[series]
            let new = source.endpoints[series]
            if inconsistent || localEvents.contains(first.session) ||
                (previous.isEmpty && localCounters.contains(first.session) && !matchesPrimary(series,first)) ||
                !previous.allSatisfy({ source.facts[$0.id].map(matchesLocal) == true }) ||
                (old != nil && (previous.isEmpty || new == nil ||
                    additions.reduce(0, { $0 + $1.total }) > (new?.after ?? 0) - (old?.after ?? 0))) {
                conflicts += additions.count
                continue
            }
            watermarks[series] = new
            for row in additions { rows[row.id] = row }
            affected.insert(first.provider)
        }

        var status = health
        for p in affected {
            status[p]?.change = nil
            let dates = rows.values.lazy.filter { $0.provider == p }.map(\.date)
            status[p, default: Health()].earliest = dates.min()
            status[p, default: Health()].latest = dates.max()
        }
        let added = rows.count - count
        let labels = facts.isEmpty && groups == ProjectGroups() ? source.groups : groups
        // A backup from elsewhere must not recreate deleted task activity.
        // Only a complete restoration into an untouched ledger can take its boundaries.
        let pristine = !hasState && facts.isEmpty && disputes.isEmpty && endpoints.isEmpty &&
            policies.values.allSatisfy { !$0.paused && $0.gaps.isEmpty } && rows == source.facts
        // Carry only uncertainty, never a foreign last success, failure or skip
        // count. An untouched ledger may also lack an entire source. On merge,
        // a replay or a blocked row cannot alter established local coverage.
        for (provider, archived) in source.health where archived.incomplete &&
            (pristine || affected.contains(provider)) {
            status[provider, default:Health()].restoredGap = true
        }
        var tasks = pristine ? source.activity : activity
        if !pristine { conflicts += try tasks.mergeExclusions(from: source.activity) }
        let result = try Self.restore(facts: rows, disputes: issues, blocked: exclusions, endpoints: watermarks,
                                      health: status, updated: added > 0 ? Date() : updated, groups: labels,
                                      activity: tasks, excludedProjects: projects)
        return RestorePreview(ledger: result, added: added, skipped: skipped, conflicts: conflicts, projectSkipped: projectSkipped, created: created, version: version)
    }
}
