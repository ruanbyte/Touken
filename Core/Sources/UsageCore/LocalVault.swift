import Foundation
import SQLite3

/// Single serial owner. The comparison snapshot shares Ledger's copy-on-write storage.
public final class LocalVault {
    #if DEBUG
    // Per-connection counters for the isolated history benchmark.
    public private(set) var ledgerReads = 0
    public private(set) var windowRequests = 0
    public var residentRows: Int? { baseline?.residentCount }
    #endif
    private enum Failure: Error { case database(Int32), stale, pending, ambiguousArchive }
    private let db: OpaquePointer
    private let legacy: URL
    private var baseline: Ledger?
    private weak var ownershipSnapshot:OwnershipReport.Snapshot?
    private var revision: Int64 = 0 { didSet { ownershipSnapshot = nil } }
    private var dataVersion: Int64 = 0 { didSet { ownershipSnapshot = nil } }
    public private(set) var pending = false

    // pending=1 checkpoints a normal erase. pending=2 also requires the
    // caller's idempotent directory cleanup, even after a process restart.
    private let finishReset: (() throws -> Void)?
    public convenience init(directory: URL, finishReset: (() throws -> Void)? = nil) throws {
        try self.init(directory: directory, capacity: UpgradeSafety.available, finishReset: finishReset)
    }

    init(directory: URL, capacity: (URL) -> Int64?, finishReset: (() throws -> Void)? = nil) throws {
        self.finishReset = finishReset
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // macOS temporary directories commonly go through the /var symlink.
        guard let root = realpath(directory.path, nil) else { throw LocalError.notPermitted }
        defer { free(root) }
        let parent = URL(fileURLWithPath: String(cString: root), isDirectory: true)
        legacy = parent.appendingPathComponent("summaries-v1.json")
        let file = parent.appendingPathComponent("summaries-v2.sqlite")
        // SQLite would silently initialize a truncated, zero-byte database.
        if FileManager.default.fileExists(atPath: file.path) {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw LocalError.invalid }
        }
        // Preflight before SQLite creates a file. An interrupted migration
        // with an existing database is checked again below if still empty.
        let newDatabase = !FileManager.default.fileExists(atPath: file.path)
        func checkLegacySpace(_ legacy: URL) throws {
            guard FileManager.default.fileExists(atPath: legacy.path) else { return }
            let info = try legacy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  let bytes = info.fileSize, bytes > 0 else { throw LocalError.invalid }
            try UpgradeSafety.checkSpace(bytes: UInt64(bytes), free: capacity(parent))
        }
        if newDatabase { try checkLegacySpace(legacy) }
        var connection: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
        guard code == SQLITE_OK, let connection else {
            sqlite3_close_v2(connection)
            throw Failure.database(code)
        }
        db = connection
        sqlite3_busy_timeout(db, 120)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
        try execute("PRAGMA trusted_schema=OFF; PRAGMA cache_size=-4096; PRAGMA secure_delete=ON")
        let version = try number("PRAGMA user_version")
        if version == 0 {
            guard try number("SELECT count(*) FROM sqlite_schema") == 0 else { throw LocalError.unsupportedVersion }
            if !newDatabase { try checkLegacySpace(legacy) }
            try execute("PRAGMA auto_vacuum=FULL")
        } else {
            let base = try tableVersion()
            if version != base {
                // Refuse newer metadata before enabling WAL. Older readers
                // would silently drop rules when rewriting a snapshot.
                guard [4,8,12].contains(version - base) else { throw LocalError.unsupportedVersion }
                struct Header: Decodable {
                    let health: [String: Health]
                    let excludedProjects: [String]?
                }
                let header = try statement("SELECT metadata FROM status WHERE id=1") { s in
                    guard try step(s) else { throw LocalError.invalid }
                    return try JSONDecoder().decode(Header.self,from:blob(s))
                }
                guard version == base + Self.formatOffset(
                    gaps:header.health.values.contains(where:{ $0.restoredGap == true }),
                    projects:header.excludedProjects?.isEmpty == false) else {
                    throw LocalError.unsupportedVersion
                }
            }
        }
        guard try number("PRAGMA secure_delete") == 1,
              try statement("PRAGMA journal_mode=WAL", { s in
                  try step(s) && text(s, 0) == "wal"
              }) else { throw LocalError.notPermitted }
        try execute("PRAGMA synchronous=FULL; PRAGMA journal_size_limit=0")
        if version == 0 {
            try initialize()
        }
        pending = try number("SELECT pending FROM status WHERE id=1") != 0
    }

    deinit { sqlite3_close_v2(db) }

    private var hasLegacy: Bool { FileManager.default.fileExists(atPath: legacy.path) }

    private func oldBook() throws -> Ledger {
        let info = try legacy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              size <= 256 * 1024 * 1024 else { throw LocalError.invalid }
        return try Ledger.restore(Data(contentsOf: legacy, options: .mappedIfSafe))
    }

    // A failed first transaction leaves no schema. A crash after COMMIT leaves
    // both versions and a migration flag. Neither case can silently resurrect v1.
    private func initialize() throws {
        let migrate = hasLegacy
        let initial = migrate ? try oldBook() : Ledger()
        try transaction {
            try execute("""
                CREATE TABLE status(
                  id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL,
                  pending INTEGER NOT NULL, migrating INTEGER NOT NULL, metadata BLOB NOT NULL
                ) STRICT;
                CREATE TABLE items(
                  kind INTEGER NOT NULL CHECK(kind BETWEEN 1 AND 4),
                  id BLOB NOT NULL CHECK(length(id)=32), value BLOB NOT NULL, PRIMARY KEY(kind,id)
                ) STRICT, WITHOUT ROWID;
                INSERT INTO status VALUES(1,0,0,\(migrate ? 1 : 0),x'');
                PRAGMA user_version=2;
                """)
            _ = try apply(initial, over: Ledger(), cleaning: false)
        }
    }

    public func loadForDisplay(now:Date,calendar:Calendar = .current) throws -> Ledger {
        try load(keeping:HistoryIndex.needed(day:now,now:now,calendar:calendar))
    }
    public func load() throws -> Ledger { try load(keeping:nil) }

    private func load(keeping days:Set<Int>?) throws -> Ledger {
        baseline = nil
        try retry()
        let (book, current) = try transaction {
            guard try number("SELECT pending FROM status") == 0 else { throw Failure.pending }
            let migrating = try number("SELECT migrating FROM status") == 1
            let book = try read(keeping:migrating ? nil : days)
            if migrating {
                if hasLegacy {
                    let original = try oldBook()
                    guard original.facts == book.facts, original.endpoints == book.endpoints,
                          original.disputes == book.disputes, original.blocked == book.blocked,
                          original.excludedProjects == book.excludedProjects, original.health == book.health, original.updated == book.updated,
                          original.groups == book.groups, original.activity == book.activity
                    else { throw Failure.ambiguousArchive }
                    try FileManager.default.removeItem(at: legacy)
                }
                try execute("UPDATE status SET migrating=0")
            } else if hasLegacy { throw Failure.ambiguousArchive }
            dataVersion = try number("PRAGMA data_version")
            return (book, try number("SELECT revision FROM status"))
        }
        baseline = book
        revision = current
        // A projected history keeps only recent days. Drop the SQLite read
        // cache from the full pass, without evicting it on small appends.
        if book.isWindow { sqlite3_db_release_memory(db) }
        return book
    }

    // A window is a view of one committed revision, never a replacement
    // ledger. Destructive operations and archive tools request the full ledger.
    private func requireCurrent() throws {
        guard !pending, !hasLegacy,
              try number("SELECT revision FROM status WHERE pending=0 AND migrating=0") == revision
        else { throw Failure.stale }
        // A schema-only change on a different connection also changes
        // data_version. Revalidate complete snapshots, reject stale pages.
        let version = try number("PRAGMA data_version")
        if version != dataVersion {
            guard let old = baseline, !old.isWindow else { throw Failure.stale }
            let disk = try read()
            guard disk.facts == old.facts, disk.blocked == old.blocked, disk.excludedProjects == old.excludedProjects,
                  disk.endpoints == old.endpoints, disk.disputes == old.disputes,
                  disk.groups == old.groups, disk.activity == old.activity, disk.health == old.health, disk.updated == old.updated
            else { throw Failure.stale }
            dataVersion = version
        }
    }

    /// Reading a full snapshot (including for a preview that may be cancelled)
    /// must not evict the window used by navigation and incremental imports.
    public func expanded() throws -> Ledger {
        guard let original = baseline else { throw Failure.stale }
        guard original.isWindow else {
            try requireCurrent()
            return original
        }
        let full = try transaction {
            try requireCurrent()
            return try read()
        }
        guard full.count == original.count else { throw LocalError.invalid }
        return full
    }

    /// A synchronous edit can reuse the full snapshot for the commit diff.
    /// On cancellation or a failed validation the previous window stays live.
    public func withWorkingLedger<T>(_ edit: (Ledger) throws -> T) throws -> T {
        let page = baseline, startingRevision = revision
        let full = try expanded()
        baseline = full
        defer {
            if revision == startingRevision { baseline = page }
        }
        return try edit(full)
    }

    /// Keep the published window unchanged. Most exports already have the
    /// entire day in memory. A cold request reads only its missing UTC buckets.
    public func exportDay(_ day:Date,provider:Provider?,net:Bool,calendar:Calendar = .current) throws -> Data {
        guard var page = baseline, !pending, !page.demo else { throw LocalError.notPermitted }
        let required = try HistoryIndex.buckets(for:day,calendar:calendar)
        try transaction {
            try requireCurrent()
            if var index = page.history {
                let missing = required.subtracting(index.loaded)
                if !missing.isEmpty {
                    page.facts = page.facts.filter { required.contains(HistoryIndex.bucket($0.value.date)) }
                    try visitColdDays(missing,index:index) { page.facts[$0.id] = $0 }
                    index.loaded = required
                    page.history = index
                }
            }
        }
        try Task.checkCancellation()
        return try page.daySummary(day:day,provider:provider,net:net,calendar:calendar)
    }

    /// Evaluate on the serial store actor. Visit missing UTC buckets inside
    /// the same revision without enlarging or replacing the published window.
    public func modelPeriod(ending day:Date, days:Int, calendar:Calendar) throws -> ModelPeriod {
        guard let page = baseline, !pending else { throw Failure.pending }
        var period = try ModelPeriod(page,ending:day,days:days,calendar:calendar)
        try period.addLoaded(page)
        try transaction {
            try requireCurrent()
            if let index = page.history {
                try visitColdDays(period.buckets.subtracting(index.loaded),index:index) { period.add($0) }
            }
        }
        return period
    }

    /// Collect all panel scopes in one pass without evicting the selected
    /// history or changing the resident window for a foreground switch.
    public func panelWeek(ending day: Date, calendar: Calendar = .current) throws -> PanelWeek {
        guard let page = baseline, !pending else { throw Failure.pending }
        guard day.timeIntervalSinceReferenceDate.isFinite else { throw LocalError.invalid }
        var result = PanelWeek(book:page, ending:day, calendar:calendar)
        var changes = ChangeSampler(ending:day,throughNow:true,calendar:calendar)
        for (i, row) in page.facts.values.enumerated() {
            if i.isMultiple(of:512) { try Task.checkCancellation() }
            result.add(row,sampling:&changes)
        }
        let cold = page.history.map { result.utcDays.subtracting($0.loaded) } ?? []
        if let index = page.history, cold.contains(where: { index.ids[$0] != nil }) {
            try transaction {
                try requireCurrent()
                try visitColdDays(cold, index:index) { result.add($0,sampling:&changes) }
            }
        } else {
            try requireCurrent()
        }
        try Task.checkCancellation()
        result.finish(changes)
        return result
    }

    public func periodComparison(_ query:PeriodComparison.Query) throws -> PeriodComparison {
        guard let page = baseline, !pending else { throw Failure.pending }
        var sampler = try PeriodSampler(book:page,query:query)
        try sampler.addLoaded(page)
        try transaction {
            try requireCurrent()
            if let index = page.history {
                try visitColdDays(sampler.buckets.subtracting(index.loaded),index:index) { sampler.add($0) }
            }
        }
        return try sampler.result()
    }

    public func usagePeriods(_ query: UsagePeriods.Query) throws -> UsagePeriods {
        guard let page = baseline, !pending else { throw Failure.pending }
        var result = try UsagePeriods(book:page,query:query)
        try result.addLoaded(page)
        try transaction {
            try requireCurrent()
            if let index = page.history {
                try visitColdDays(result.buckets.subtracting(index.loaded),index:index) { result.add($0) }
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func visitColdDays(_ days:Set<Int>, index:HistoryIndex, consume:(Entry)->Void) throws {
        guard !days.isEmpty else { return }
        let decoder = JSONDecoder()
        try statement("SELECT value,lower(hex(id)) FROM items WHERE kind=1 AND id=?1") { s in
            for day in days {
                try Task.checkCancellation()
                if try index.visit(day:day,consume:consume) { continue }
                guard let keys = index.ids[day] else { continue }
                try keys.withUnsafeBytes { (ptr:UnsafeRawBufferPointer) in
                    for offset in stride(from:0,to:ptr.count,by:32) {
                        if offset.isMultiple(of:8192) { try Task.checkCancellation() }
                        try check(sqlite3_bind_blob(s,1,ptr.baseAddress!.advanced(by:offset),32,transient))
                        guard try step(s), let id = text(s,1) else { throw LocalError.invalid }
                        let row = try decoder.decode(Fact.self,from:blob(s)).entry(id)
                        guard Ledger.validStoredEntry(row),HistoryIndex.bucket(row.date) == day else { throw LocalError.invalid }
                        consume(row)
                        try check(sqlite3_reset(s))
                    }
                }
            }
        }
    }

    /// The working set contains the current local day and the selected week.
    /// SQLite remains the only persistent store. No schema changes are needed.
    public func window(day:Date, now:Date, calendar:Calendar = .current) throws -> Ledger {
        #if DEBUG
        windowRequests += 1
        #endif
        guard var page = baseline, !pending else { throw Failure.pending }
        guard page.count > 8192 else { return page }
        let days = try HistoryIndex.needed(day:day,now:now,calendar:calendar)
        if var index = page.history {
            // Navigation between empty dates need not copy a dense current day.
            if days.symmetricDifference(index.loaded).allSatisfy({ index.ids[$0] == nil }) {
                try requireCurrent()
                index.loaded = days
                page.history = index
                baseline = page
                return page
            }
            var rows = [String:Entry]()
            for row in page.facts.values where days.contains(HistoryIndex.bucket(row.date)) { rows[row.id] = row }
            try transaction {
                try requireCurrent()
                try visitColdDays(days.subtracting(index.loaded),index:index) { rows[$0.id] = $0 }
            }
            index.loaded = days
            page.history = index
            page.facts = rows
        } else {
            try requireCurrent()
            guard page.facts.values.contains(where:{ !days.contains(HistoryIndex.bucket($0.date)) }) else { return page }
            var index = HistoryIndex(loaded:days)
            index.activity = ActivityIndex(page.activity)
            var rows = [String:Entry]()
            for row in page.facts.values {
                try index.add(row)
                if days.contains(HistoryIndex.bucket(row.date)) { rows[row.id] = row }
            }
            page.history = index
            page.facts = rows
        }
        baseline = page
        return page
    }

    /// Normalize up to 512 responses at a time and commit all batches together.
    /// Exact replays can stay on disk. Anything requiring reconciliation rolls
    /// the whole operation back and is retried with the ordinary full ledger.
    private enum FastPath: Error { case reconcile }
    public func mergeResponses(_ report:ParseReport, from provider:Provider, gap:Bool,
                               now:Date,calendar:Calendar = .current) throws -> Ledger? {
        // A late purpose marker may refer to rows outside this window, or to
        // an earlier batch. Let the full ledger reconcile it before any writes.
        // Day-level cross-format overlap checks require cold history too.
        guard provider != .kilo, !report.databaseSnapshot, report.purposeUpdates.isEmpty else { return nil }
        // A cold page can omit the other format of an existing conversation
        // or editor day. Only an empty ledger can skip that comparison.
        if [.antigravity,.grokBuild,.cursor].contains(provider), baseline?.count != 0 { return nil }
        guard let page = baseline, !pending, (!report.rows.isEmpty || !report.turns.isEmpty), report.rows.count <= 100_000,
              report.conflicts.isEmpty, report.rows.allSatisfy({ $0.cumulative == nil }),
              page.isWindow || (page.count == 0 && report.rows.count > 8192) else { return nil }
        var index = try page.history ?? HistoryIndex(loaded:HistoryIndex.needed(day:now,now:now,calendar:calendar))
        var result = page
        result.history = nil
        if provider.supportsTurns, !report.turns.isEmpty {
            result.activity.ingest(report.turns,provider:provider,scope:"—",blocked:page.blocked,excludedProjects:page.excludedProjects) { page.isDayBlocked(provider,date:$0) }
            guard index.activity.follow(result.activity) else { return nil }
        }
        var health = Health(skipped:report.skipped,duplicates:report.duplicates)
        var difference = SourceChange(origin:.folder,observed:now)
        let today = calendar.startOfDay(for:now)
        // This path only inserts or replays identical rows. Preserve a gap
        // from cold history until full reconciliation or deletion.
        var coverage = report.issues
        if provider.tracksCacheSubtotal && (page.health[provider]?.issues?.contains(.missingCache) == true ||
            report.rows.contains(where: { $0.cached == nil || $0.written == nil })) {
            coverage.insert(.missingCache)
        }
        health.record(coverage)
        health.earliest = page.health[provider]?.earliest
        health.restoredGap = page.health[provider]?.restoredGap
        health.latest = page.health[provider]?.latest
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        do {
            try transaction {
                try requireCurrent()
                try statement("SELECT value FROM items WHERE kind=1 AND id=?1") { read in
                    try statement("INSERT INTO items VALUES(1,?1,?2) ON CONFLICT DO NOTHING") { write in
                        for start in stride(from:0,to:report.rows.count,by:512) {
                            try Task.checkCancellation()
                            let end = min(start+512,report.rows.count)
                            var chunk = page
                            chunk.history = nil
                            chunk.facts = [:]
                            chunk.groups = ProjectGroups()
                            try chunk.merge(.init(rows:Array(report.rows[start..<end])),from:provider,
                                            origin:.folder,now:now,calendar:calendar)
                            guard chunk.facts.count == end-start,chunk.disputes == page.disputes
                            else { throw FastPath.reconcile }
                            for row in chunk.facts.values {
                                let key = try Self.digest(row.id)
                                // Inserts dominate a new history. On replay, avoid
                                // encoding thousands of already persisted values.
                                var found = false
                                if page.count > 0 {
                                    try bind(key,to:read,at:1)
                                    found = try step(read)
                                    if !found { try check(sqlite3_reset(read)) }
                                }
                                if !found {
                                    try bind(key,to:write,at:1)
                                    try bind(encoder.encode(Fact(row)),to:write,at:2)
                                    try finish(write)
                                    if sqlite3_changes(db) == 0 {
                                        try bind(key,to:read,at:1)
                                        guard try step(read) else { throw LocalError.invalid }
                                        found = true
                                    }
                                }
                                if found {
                                    let prior = try decoder.decode(Fact.self,from:blob(read)).entry(row.id)
                                    guard prior == row else { throw FastPath.reconcile }
                                    index.activity.bind(prior)
                                    health.duplicates += 1
                                    try check(sqlite3_reset(read))
                                } else {
                                    difference.insert(row,today:today)
                                    try index.add(row,digest:key)
                                    if index.loaded.contains(HistoryIndex.bucket(row.date)) { result.facts[row.id] = row }
                                    health.earliest = min(health.earliest ?? row.date,row.date)
                                    health.latest = max(health.latest ?? row.date,row.date)
                                }
                            }
                        }
                    }
                }
                result.history = index
                result.updated = now
                health.change = difference.changed ? difference : page.health[provider]?.change
                health.lastSuccess = result.updated
                if gap { health.hasGap = true }
                result.health[provider] = health
                try saveMetadata(result,pending:0)
            }
        } catch FastPath.reconcile { return nil }
        revision += 1
        baseline = result
        if report.rows.count > 8192 { sqlite3_db_release_memory(db) }
        return result
    }

    /// Record a scan with no new usage without faulting in the cold history.
    /// Empty and unchanged folders should not cause periodic database writes.
    public func updateCoverage(_ provider:Provider, unavailable:Bool, issues:Set<ScanIssue>? = nil,
                               gap:Bool? = nil, skipped:Int? = nil) throws -> Ledger? {
        guard var page = baseline, !pending else { throw Failure.pending }
        try requireCurrent()
        let old = page.health[provider] ?? Health()
        var h = old
        h.unavailable = unavailable
        if let skipped {
            guard (0...100_000_000).contains(skipped) else { throw LocalError.invalid }
            h.skipped = skipped
        }
        if var issues {
            if old.issues?.contains(.missingCache) == true { issues.insert(.missingCache) }
            h.record(issues)
        }
        if let gap { h.hasGap = gap ? true : nil }
        guard h != old else { return nil }
        page.health[provider] = h
        try transaction {
            try requireCurrent()
            try saveMetadata(page,pending:0)
        }
        revision += 1
        baseline = page
        return page
    }

    /// A dated exception to the monotonic exclusions rule. Compute the
    /// change here from the current revision, never from an incoming ledger.
    /// Exclusions are fully loaded even when most facts are on disk.
    public func reopenDay(_ day:Date, provider:Provider?, zone:TimeZone = .current) throws -> Ledger {
        guard !pending, var next = baseline, !next.demo, zone == .current,
              day.timeIntervalSinceReferenceDate.isFinite else { throw LocalError.notPermitted }
        let delta = try next.reopenDay(day,provider:provider,zone:zone)
        try transaction {
            try requireCurrent()
            guard zone == .current else { throw Failure.stale }
            try statement("DELETE FROM items WHERE kind=?1 AND id=?2") { remove in
                for id in delta.removed {
                    try check(sqlite3_bind_int(remove,1,Kind.blocked.rawValue))
                    try bind(Self.digest(id),to:remove,at:2)
                    try finish(remove)
                    guard sqlite3_changes(db) == 1 else { throw Failure.stale }
                }
            }
            try statement("INSERT INTO items VALUES(?1,?2,x'')") { insert in
                for id in delta.added {
                    try check(sqlite3_bind_int(insert,1,Kind.blocked.rawValue))
                    try bind(Self.digest(id),to:insert,at:2)
                    try finish(insert)
                }
            }
            try saveMetadata(next,pending:0)
        }
        revision += 1
        baseline = next
        return next
    }

    // Only this operation can lift one project rule. Ordinary saves and
    // backup merges may add rules, but may never remove them.
    public func reopenProject(_ id:String) throws -> Ledger {
        guard !pending, var next = baseline, !next.demo,
              next.excludedProjects.remove(id) != nil else { throw LocalError.notPermitted }
        try transaction {
            try requireCurrent()
            try saveMetadata(next,pending:0)
        }
        revision += 1
        baseline = next
        return next
    }

    public func save(_ ledger: Ledger) throws {
        try commit(ledger, cleaning: false)
    }

    public func erase(to ledger: Ledger) throws {
        try commit(ledger, cleaning: true)
    }

    // The version is the oldest compatible layout. v2 stores only usage,
    // v3 adds remembered limits, v4 stores ordinary batches. Only v5 can
    // represent both pending and posted versions of the same transaction.
    // Exactly one archive table is allowed, independent of saved limits.
    private enum BillingTable: String {
        case budgets = "budget_settings"
        case statements = "statement_archive"
        case postedStatements = "posted_statement_archive"
    }

    private func hasTable(_ table: BillingTable) throws -> Bool {
        try number("SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='\(table.rawValue)'") == 1
    }

    private func hasOwnership() throws -> Bool {
        try number("SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='usage_owners'") == 1
    }

    // Local ownership doubles the 16 prior layouts (18...33). Older clients
    // must not erase facts without removing their corresponding local aliases.
    private func tableVersion() throws -> Int64 {
        try billingVersion() + (hasOwnership() ? 16 : 0)
    }

    private func billingVersion() throws -> Int64 {
        if try hasTable(.postedStatements) {
            guard try !hasTable(.statements) else { throw LocalError.unsupportedVersion }
            return 5
        }
        if try hasTable(.statements) { return 4 }
        return try hasTable(.budgets) ? 3 : 2
    }

    // Each group of four formats retains the billing layout (2...5).
    // Gaps alone use 6...9, project rules 10...13, both 14...17.
    private static func formatOffset(gaps:Bool, projects:Bool) -> Int64 {
        (gaps ? 4 : 0) + (projects ? 8 : 0)
    }
    private static func formatOffset(_ book:Ledger) -> Int64 {
        formatOffset(gaps:book.hasRestoredGaps,projects:!book.excludedProjects.isEmpty)
    }
    private func setVersion(for book:Ledger) throws {
        try execute("PRAGMA user_version=\(try tableVersion() + Self.formatOffset(book))")
    }

    private func billingData(_ table: BillingTable, limit: Int) throws -> Data? {
        guard try hasTable(table) else { return nil }
        return try statement("SELECT payload FROM \(table.rawValue) WHERE id=1") { s in
            guard try step(s), sqlite3_column_bytes(s,0) <= limit else { throw LocalError.invalid }
            return try blob(s)
        }
    }

    private func readBudgets() throws -> BudgetPreferences {
        guard let data = try billingData(.budgets,limit:128*1024) else { return BudgetPreferences() }
        return try BudgetPreferences(validating:data)
    }

    private func readStatements() throws -> StatementArchive {
        let table: BillingTable = try hasTable(.postedStatements) ? .postedStatements : .statements
        guard let data = try billingData(table,limit:StatementArchive.byteLimit) else {
            return StatementArchive()
        }
        let archive = try StatementArchive(validating:data)
        guard archive.count > 0, archive.postings.isEmpty == (table == .statements)
        else { throw LocalError.invalid }
        return archive
    }

    public func budgetPreferences() throws -> BudgetPreferences {
        guard baseline != nil else { throw Failure.stale }
        return try transaction {
            try requireCurrent()
            return try readBudgets()
        }
    }

    public func statementArchive() throws -> StatementArchive {
        guard baseline != nil else { throw Failure.stale }
        return try transaction {
            try requireCurrent()
            return try readStatements()
        }
    }

    public func replaceBudgetPreferences(_ next: BudgetPreferences, replacing prior: BudgetPreferences) throws {
        try replaceBilling(.budgets,prior:prior,next:next,read:readBudgets) {
            try next.count == 0 ? nil : next.encoded()
        }
    }

    public func replaceStatementArchive(_ next: StatementArchive, replacing prior: StatementArchive) throws {
        let table: BillingTable = next.postings.isEmpty ? .statements : .postedStatements
        try replaceBilling(table,prior:prior,next:next,read:readStatements) {
            try next.count == 0 ? nil : next.encoded()
        }
    }

    // Compare the caller's snapshot even when the requested change is a
    // no-op. Table presence, schema version and cleanup flag commit together.
    private func replaceBilling<Value: Equatable>(_ table: BillingTable, prior: Value, next: Value,
                                                  read: () throws -> Value, encode: () throws -> Data?) throws {
        guard let baseline else { throw Failure.stale }
        let changed = prior != next
        try transaction {
            try requireCurrent()
            guard try read() == prior else { throw Failure.stale }
            guard changed else { return }
            // Switch formats atomically on the first posting or final undo.
            // Never leave a second, stale archive accessible to older clients.
            if table != .budgets {
                let other: BillingTable = table == .statements ? .postedStatements : .statements
                if try hasTable(other) { try execute("DROP TABLE \(other.rawValue)") }
            }
            if let data = try encode() {
                try execute("""
                    CREATE TABLE IF NOT EXISTS \(table.rawValue)(
                      id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL
                    ) STRICT;
                    """)
                try statement("INSERT OR REPLACE INTO \(table.rawValue) VALUES(1,?1)") { s in
                    try bind(data,to:s,at:1)
                    try finish(s)
                }
            } else {
                try execute("DROP TABLE IF EXISTS \(table.rawValue)")
            }
            try setVersion(for:baseline)
            try execute("UPDATE status SET revision=revision+1, pending=1 WHERE id=1")
        }
        guard changed else { return }
        revision += 1
        pending = true
        try retry()
    }

    /// The display window, missing days and cross-date identity checks must
    /// all refer to the same committed revision, even when a second app writes.
    public func ownershipReport(_ query:OwnershipQuery) throws -> OwnershipReport {
        guard let page = baseline else { throw Failure.stale }
        try Task.checkCancellation()
        let report = try transaction(readOnly:true) {
            try requireCurrent()
            let snapshot:OwnershipReport.Snapshot
            if let cached = ownershipSnapshot, cached.provider == query.provider {
                snapshot = cached
            } else {
                var bindings = OwnershipReport.Bindings()
                let owners = try readOwnership { owner, row in
                    if row.provider == query.provider { bindings.record(owner,scope:row.scope) }
                }
                snapshot = OwnershipReport.Snapshot(query.provider,owners,bindings)
            }
            return try OwnershipReport(page:page,query:query,owners:snapshot.owners,known:snapshot) { bounds, add in
                guard let index = page.history else { return }
                // Intersect existing UTC buckets instead of allocating one
                // element for every calendar day between user-selected dates.
                let missing = Set(index.ids.keys.filter { day in
                    let start = Double(day)*86400
                    return !index.loaded.contains(day) && start < bounds.upperBound.timeIntervalSince1970
                        && start + 86400 > bounds.lowerBound.timeIntervalSince1970
                })
                try visitColdDays(missing,index:index,consume:add)
            }
        }
        // Another writer may have committed during the read-only transaction.
        try requireCurrent()
        ownershipSnapshot = report.snapshot
        return report
    }

    // These aliases stay outside Ledger, portable backups and usage exports.
    // A missing measurement invalidates the mapping.
    private func readOwnership(_ visit:((UsageOwner,Entry)->Void)? = nil) throws -> [String:UsageOwner] {
        guard try hasOwnership() else { return [:] }
        let decoder = JSONDecoder()
        var result = [String:UsageOwner]()
        var last:(bytes:Data,owner:UsageOwner)?
        try statement("""
            SELECT o.owner,lower(hex(i.id)) \(visit == nil ? "" : ",i.value") FROM usage_owners o
            LEFT JOIN items i ON i.kind=1 AND i.id=o.id
            """) { s in
            while try step(s) {
                if result.count.isMultiple(of:512) { try Task.checkCancellation() }
                guard result.count < 500_000, sqlite3_column_bytes(s,0) <= 512,
                      let id = text(s,1), Ledger.keyOK(id), result[id] == nil else { throw LocalError.invalid }
                // Bulk edits usually store the same pair of aliases many times.
                // Reuse only an exact copy of already validated bytes.
                let bytes = try blob(s)
                let owner:UsageOwner
                if let last, last.bytes == bytes { owner = last.owner }
                else {
                    owner = try decoder.decode(UsageOwner.self,from:bytes)
                    last = (bytes,owner)
                }
                if let visit {
                    let row = try decoder.decode(Fact.self,from:blob(s,column:2)).entry(id)
                    guard Ledger.validStoredEntry(row) else { throw LocalError.invalid }
                    visit(owner,row)
                }
                result[id] = owner
            }
        }
        guard !result.isEmpty else { throw LocalError.invalid }
        return result
    }

    public func ownership() throws -> [String:UsageOwner] {
        guard baseline != nil else { throw Failure.stale }
        return try transaction {
            try requireCurrent()
            return try readOwnership()
        }
    }

    public func replaceOwnership(_ next:[String:UsageOwner], replacing prior:[String:UsageOwner]) throws {
        guard let baseline else { throw Failure.stale }
        let changed = prior != next
        try transaction {
            try requireCurrent()
            guard try readOwnership() == prior else { throw Failure.stale }
            guard changed else { return }
            guard next.count <= baseline.count else { throw LocalError.invalid }
            if next.isEmpty {
                try execute("DROP TABLE usage_owners")
            } else {
                if prior.isEmpty {
                    try execute("""
                        CREATE TABLE usage_owners(
                            id BLOB PRIMARY KEY CHECK(length(id)=32),
                            owner BLOB NOT NULL CHECK(length(owner) BETWEEN 1 AND 512)
                        ) STRICT, WITHOUT ROWID
                        """)
                }
                try statement("DELETE FROM usage_owners WHERE id=?1") { s in
                    for id in prior.keys where next[id] == nil {
                        try Task.checkCancellation()
                        try bind(Self.digest(id),to:s,at:1)
                        try finish(s)
                    }
                }
                let encoder = JSONEncoder()
                try statement("""
                    INSERT OR REPLACE INTO usage_owners(id,owner)
                    SELECT id,?2 FROM items WHERE kind=1 AND id=?1
                    """) { s in
                    for (id,owner) in next where prior[id] != owner {
                        try Task.checkCancellation()
                        try bind(Self.digest(id),to:s,at:1)
                        try bind(encoder.encode(owner),to:s,at:2)
                        try finish(s)
                        guard sqlite3_changes(db) == 1 else { throw LocalError.invalid }
                    }
                }
            }
            if prior.isEmpty || next.isEmpty { try setVersion(for:baseline) }
            try execute("UPDATE status SET revision=revision+1, pending=1 WHERE id=1")
        }
        guard changed else { return }
        revision += 1
        pending = true
        try retry()
    }

    public func reset() throws {
        try commit(Ledger(), cleaning: true, resetting: true)
    }

    private func commit(_ ledger: Ledger, cleaning: Bool, resetting: Bool = false) throws {
        guard !ledger.demo else { throw LocalError.demo }
        guard !pending else { throw Failure.pending }
        guard !ledger.isWindow else { throw LocalError.notPermitted }
        if baseline == nil { _ = try load() }
        let old = try expanded()
        guard resetting || (old.blocked.isSubset(of:ledger.blocked) &&
              old.excludedProjects.isSubset(of:ledger.excludedProjects)) else { throw Failure.stale }
        let needsCleanup = try transaction {
            try requireCurrent()
            if resetting {
                try execute("""
                    DROP TABLE IF EXISTS posted_statement_archive;
                    DROP TABLE IF EXISTS statement_archive;
                    DROP TABLE IF EXISTS budget_settings;
                    DROP TABLE IF EXISTS usage_owners;
                    PRAGMA user_version=2;
                    """)
            }
            return try apply(ledger, over: old, cleaning: cleaning, resetAccess: resetting && finishReset != nil)
        }
        revision += 1
        baseline = ledger
        if needsCleanup {
            pending = true
            try retry()
        }
    }

    // The cleanup bit is committed in the same transaction as all changes.
    // If a reader pins a pre-delete frame, no save or read can skip this step.
    public func retry() throws {
        let mode = try number("SELECT pending FROM status")
        pending = mode != 0
        guard pending else { return }
        let current = try number("SELECT revision FROM status")
        let code = sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        guard code == SQLITE_OK else { throw Failure.database(code) }
        try transaction {
            guard try number("SELECT revision FROM status") == current else { throw Failure.stale }
            guard mode == 1 || mode == 2 else { throw LocalError.invalid }
            if mode == 2 {
                guard let finishReset else { throw Failure.pending }
                try finishReset()
            }
            try execute("UPDATE status SET pending=0")
        }
        pending = false
        // Only the clean status page can remain if a new reader arrived.
        sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }

    private struct Metadata: Codable {
        let health: [String: Health]
        let activity: TurnBook?
        let excludedProjects: [String]?
        let updated: Date?
        let groups: ProjectGroups
        let count: Int
        init(_ book: Ledger) {
            health = Dictionary(uniqueKeysWithValues: book.health.map { ($0.key.rawValue, $0.value) })
            activity = book.activity == TurnBook() ? nil : book.activity
            excludedProjects = book.excludedProjects.isEmpty ? nil : book.excludedProjects.sorted()
            updated = book.updated
            groups = book.groups
            count = book.count + book.disputes.count + book.blocked.count + book.endpoints.count
        }
    }

    // Omit the primary key, constant nil cost and verbose field names from each stored event.
    private struct Fact: Codable {
        let p: Provider
        var a:String
        let j, s:String
        let d: Date
        let m, series: String?
        // Optional so pre-attribution SQLite rows still decode without migration.
        let u: UsageAttribution?
        // 0.20 can still read the measurement as unclassified. The review
        // category is recovered only by readers that understand this flag.
        let review: Bool?
        let kiloSnapshot: Bool?
        let rejectedModel: Bool?
        let i: IntakeTiming?
        let r: Bool?
        let t: Int
        let c, w, o: Int?
        init(_ row: Entry) {
            p = row.provider; a = row.scope; j = row.project; s = row.session
            d = row.date; m = row.model; t = row.total; series = row.series
            c = row.cached; w = row.written; o = row.output
            i = row.intakeTiming == .unknown ? nil : row.intakeTiming
            r = row.cacheRefined ? true : nil
            kiloSnapshot = row.databaseSnapshot
            rejectedModel = row.rejectedModel
            review = row.purpose == .review ? true : nil
            u = row.attribution.map { reviewSource in
                reviewSource.source == .review ? UsageAttribution(binding:reviewSource.binding,source:.unknown) : reviewSource
            }
        }
        func entry(_ id: String) throws -> Entry {
            var attribution = u
            if let review {
                guard review, let u, u.source == .unknown else { throw LocalError.invalid }
                attribution = UsageAttribution(binding:u.binding,source:.review)
            }
            guard r != false, r == nil || c != nil,
                  i != .backfill || series == nil, i != .uncertain || series != nil else { throw LocalError.invalid }
            return Entry(id: id, provider: p, scope: a, project: j, session: s, date: d,
                  model: m, total: t, cached: c, written: w, output: o, cost: nil, series: series, databaseSnapshot:kiloSnapshot, rejectedModel: rejectedModel, attribution: attribution,
                  intakeTiming:i ?? .unknown,cacheRefined:r ?? false)
        }
    }
    private enum Kind: Int32 { case fact = 1, dispute, blocked, endpoint }

    // Ledger uses lowercase hexadecimal IDs. Store the same 256 bits once per key.
    static func digest(_ id: String) throws -> Data {
        guard id.utf8.count == 64 else { throw LocalError.invalid }
        func nibble(_ value: UInt8) throws -> UInt8 {
            switch value {
            case 48...57: return value - 48
            case 97...102: return value - 87
            default: throw LocalError.invalid
            }
        }
        var result = Data(count: 32)
        try result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var input = id.utf8.makeIterator()
            for index in bytes.indices {
                guard let high = input.next(), let low = input.next() else { throw LocalError.invalid }
                bytes[index] = try nibble(high) << 4 | nibble(low)
            }
        }
        return result
    }

    private func read(keeping days:Set<Int>? = nil) throws -> Ledger {
        #if DEBUG
        ledgerReads += 1
        #endif
        let decoder = JSONDecoder()
        let meta = try statement("SELECT metadata FROM status WHERE id=1") { s in
            guard try step(s) else { throw LocalError.invalid }
            return try decoder.decode(Metadata.self, from: blob(s))
        }
        // Recheck on every reload, including changes by another instance.
        let hasGaps = meta.health.values.contains { $0.restoredGap == true }
        let projects = Set(meta.excludedProjects ?? [])
        if let ids = meta.excludedProjects {
            guard !ids.isEmpty, ids == projects.sorted() else { throw LocalError.invalid }
        }
        guard try number("PRAGMA user_version") == tableVersion() +
            Self.formatOffset(gaps:hasGaps,projects:!projects.isEmpty) else {
            throw LocalError.unsupportedVersion
        }
        guard (0...500_000).contains(meta.count) else { throw LocalError.tooLarge }
        var health = [Provider: Health]()
        for (name, value) in meta.health {
            guard let provider = Provider(rawValue: name) else { throw LocalError.invalid }
            health[provider] = value
        }
        var facts = [String: Entry](), disputes = [String: Provider]()
        var blocked = Set<String>(), endpoints = [String: CounterRange]()
        var history:HistoryIndex?
        if meta.count > 8192 {
            let total = try number("SELECT count(*) FROM items WHERE kind=1")
            guard (0...Int64(meta.count)).contains(total) else { throw LocalError.invalid }
            if let days, total > 8192 {
                history = HistoryIndex(loaded:days)
                if let tasks = meta.activity { history?.activity = ActivityIndex(tasks) }
                // Exclusions and disputes must be validated against *all* keys,
                // even those that will not be kept in the display window.
                guard try number("""
                    SELECT EXISTS(SELECT 1 FROM items bad JOIN items fact ON fact.id=bad.id
                      WHERE bad.kind IN (2,3) AND fact.kind=1)
                    """) == 0 else { throw LocalError.invalid }
            } else { facts.reserveCapacity(Int(total)) }
        }
        var count = 0
        // A scope is frequently the same 64-byte ID for the whole import.
        // Reuse only identical bytes, with no pool retained across reads.
        var previousScope = ""
        try statement("SELECT value,kind,lower(hex(id)) FROM items") { s in
            while try step(s) {
                count += 1
                if count.isMultiple(of:512) { try Task.checkCancellation() }
                guard count <= meta.count, let kind = Kind(rawValue: sqlite3_column_int(s, 1)),
                      sqlite3_column_bytes(s, 2) == 64, let id = text(s, 2) else { throw LocalError.invalid }
                switch kind {
                case .fact:
                    var fact = try decoder.decode(Fact.self, from: blob(s))
                    if fact.a.utf8.elementsEqual(previousScope.utf8) { fact.a = previousScope }
                    else { previousScope = fact.a }
                    let row = try fact.entry(id)
                    if history != nil {
                        guard Ledger.validStoredEntry(row), !projects.contains(row.project) else { throw LocalError.invalid }
                        try history?.add(row)
                        if days?.contains(HistoryIndex.bucket(row.date)) != true { continue }
                    }
                    facts[id] = row
                case .dispute: disputes[id] = try decoder.decode(Provider.self, from: blob(s))
                case .blocked:
                    guard sqlite3_column_bytes(s, 0) == 0 else { throw LocalError.invalid }
                    blocked.insert(id)
                case .endpoint: endpoints[id] = try decoder.decode(CounterRange.self, from: blob(s))
                }
            }
        }
        guard count == meta.count else { throw LocalError.invalid }
        return try Ledger.restore(facts: facts, disputes: disputes, blocked: blocked, endpoints: endpoints,
                                  health: health, updated: meta.updated, groups: meta.groups, history:history,
                                  activity:meta.activity ?? TurnBook(),excludedProjects:projects)
    }

    private func apply(_ book: Ledger, over old: Ledger, cleaning: Bool, resetAccess: Bool = false) throws -> Bool {
        var removedFacts = false
        let encoder = JSONEncoder()
        try statement("DELETE FROM items WHERE kind=?1 AND id=?2") { remove in
            try statement("INSERT OR REPLACE INTO items VALUES(?1,?2,?3)") { put in
                func write(_ kind: Kind, _ id: String, _ data: Data? = nil) throws {
                    let s = data == nil ? remove : put
                    try check(sqlite3_bind_int(s, 1, kind.rawValue))
                    try bind(Self.digest(id), to: s, at: 2)
                    if let data { try bind(data, to: s, at: 3) }
                    try finish(s)
                }
                for key in old.facts.keys where book.facts[key] == nil {
                    try write(.fact,key)
                    removedFacts = true
                }
                for key in old.disputes.keys where book.disputes[key] == nil { try write(.dispute, key) }
                for key in old.endpoints.keys where book.endpoints[key] == nil { try write(.endpoint, key) }
                for key in old.blocked where !book.blocked.contains(key) { try write(.blocked, key) }
                for (id, row) in book.facts {
                    if let prior = old.facts[id], prior == row, prior.intakeTiming == row.intakeTiming,
                       prior.cacheRefined == row.cacheRefined { continue }
                    guard row.valid else { throw LocalError.invalid }
                    try write(.fact, id, encoder.encode(Fact(row)))
                }
                for (id, value) in book.disputes where old.disputes[id] != value {
                    try write(.dispute, id, encoder.encode(value))
                }
                for (id, range) in book.endpoints where old.endpoints[id] != range {
                    try write(.endpoint, id, encoder.encode(range))
                }
                for id in book.blocked where !old.blocked.contains(id) { try write(.blocked, id, Data()) }
            }
        }
        // Reconciliation can withdraw a row even in a normal import. Prune
        // only after all row replacements, never on an unrelated append.
        var needsCleanup = cleaning
        if removedFacts, try hasOwnership() {
            try execute("""
                DELETE FROM usage_owners WHERE NOT EXISTS
                  (SELECT 1 FROM items i WHERE i.kind=1 AND i.id=usage_owners.id)
                """)
            if sqlite3_changes(db) > 0 {
                needsCleanup = true
                if try number("SELECT EXISTS(SELECT 1 FROM usage_owners)") == 0 {
                    try execute("DROP TABLE usage_owners")
                    try setVersion(for:book)
                }
            }
        }
        try saveMetadata(book,pending:resetAccess ? 2 : (needsCleanup ? 1 : 0))
        return needsCleanup
    }

    private func saveMetadata(_ book:Ledger,pending:Int32) throws {
        // Reject inputs that a later restore would be unable to open.
        if Self.formatOffset(book) != (baseline.map(Self.formatOffset) ?? 0) {
            try setVersion(for:book)
        }
        let metadata = Metadata(book)
        guard metadata.count + book.excludedProjects.count <= 500_000, book.activity.valid, book.health.values.allSatisfy(\.valid) else { throw LocalError.tooLarge }
        let encoder = JSONEncoder()
        try statement("UPDATE status SET revision=revision+1, pending=?1, metadata=?2") { s in
            try check(sqlite3_bind_int(s, 1, pending))
            try bind(encoder.encode(metadata), to: s, at: 2)
            try finish(s)
        }
    }

    // MARK: SQLite
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Failure.database(code) }
    }
    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil))
    }
    private func transaction<T>(readOnly:Bool = false,_ work: () throws -> T) throws -> T {
        try execute(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let result = try work()
            try Task.checkCancellation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var s: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &s, nil))
        guard let s else { throw LocalError.invalid }
        defer { sqlite3_finalize(s) }
        return try body(s)
    }
    private func step(_ s: OpaquePointer) throws -> Bool {
        let code = sqlite3_step(s)
        if code == SQLITE_ROW { return true }
        guard code == SQLITE_DONE else { throw Failure.database(code) }
        return false
    }
    private func finish(_ s: OpaquePointer) throws {
        guard try !step(s) else { throw LocalError.invalid }
        try check(sqlite3_reset(s))
    }
    private func number(_ query: String) throws -> Int64 {
        try statement(query) { s in
            guard try step(s) else { throw LocalError.invalid }
            return sqlite3_column_int64(s, 0)
        }
    }
    private func text(_ s: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(s, column).map { String(cString: $0) }
    }
    private func blob(_ s: OpaquePointer, column:Int32 = 0) throws -> Data {
        guard let bytes = sqlite3_column_blob(s, column) else { throw LocalError.invalid }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, column)))
    }
    private func bind(_ data: Data, to s: OpaquePointer, at index: Int32) throws {
        if data.isEmpty { try check(sqlite3_bind_zeroblob(s, index, 0)); return }
        try data.withUnsafeBytes { bytes in
            try check(sqlite3_bind_blob64(s, index, bytes.baseAddress, UInt64(bytes.count), transient))
        }
    }
}
