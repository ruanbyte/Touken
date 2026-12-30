import CryptoKit
import Foundation

/// Synchronous progress. File counts include invalid or unchanged files, not sessions.
/// Only the final scan states coverage.
public enum FolderScanProgress: Equatable, Sendable {
    case indexing(checked: Int, total: Int)
    case checking(checked: Int, total: Int)
    /// Within a single large JSONL body, bytes through the last processed
    /// newline out of this pass's byte range. An unfinished tail keeps it below total.
    case reading(processed: Int, total: Int)
}

public struct FolderScan: Sendable {
    public let report: ParseReport?
    public internal(set) var databaseSource:Bool = false
    public internal(set) var sessionQuota:CodexSessionQuota? = nil
    /// A changed folder may have skips to report (or clear) even without
    /// new usage. Idle checks must not replace the last merge diagnostics.
    public let coverageSkips: Int?
    public let bytesRead: Int
    public let matched: Int
    public let partial: Bool
    public let indexLimited: Bool
    public let issues: Set<ScanIssue>
    public internal(set) var excludedFolders: Int = 0
    /// Compressed files withheld because ownership or archive integrity
    /// could not be established. A validated empty chain is not a failure.
    public internal(set) var unverifiedArchives: Int = 0

    // An intentionally pruned subtree says nothing about its contents. The
    // ledger still records .excluded, so missing usage remains a subtotal.
    public var unavailable: Bool {
        matched == 0 && (excludedFolders == 0 || partial || indexLimited || issues != [.excluded])
    }
}

/// Owned by one serial worker per active grant. Discard on disconnect or failed ledger commit.
/// No filesystem access is retained between calls.
public final class FolderScanner {
    private var previous = FolderState()
    private var expandedBudget = FolderReader.budget
    private lazy var databases = LiveDatabaseScanner()
    private lazy var grok = GrokBuildScanner()

    public static func acceptsDatabase(_ url:URL, provider:Provider) -> Bool {
        LiveDatabaseScanner.accepts(url,provider:provider)
    }

    public static func acceptsGrok(_ url:URL, projects:Bool = false) -> Bool {
        projects ? GrokBuildScanner.acceptsProjects(url) : GrokBuildScanner.accepts(url)
    }
    private var identity:FolderIdentity?

    public init(identity:FolderIdentity? = nil) { self.identity = identity }

    /// Validate a picked directory without enumerating it. Every scan
    /// rechecks the same constraints on its own descriptor.
    public static func acceptsOpenCodeFolder(_ url: URL) -> Bool {
        (try? FolderReader(url, provider: .opencode)) != nil
    }

    public static func acceptsTaskFolder(_ url: URL, provider: Provider) -> Bool {
        provider.usesClineTasks && (try? FolderReader(url, provider: provider)) != nil
    }

    public static func acceptsPiFolder(_ url: URL, provider: Provider) -> Bool {
        provider.usesPiSessions && (try? FolderReader(url, provider: provider)) != nil
    }

    init(indexLimit: Int) { previous.indexLimit = indexLimit }
    init(expandedBudget: Int) { self.expandedBudget = expandedBudget }

    public func scan(_ url: URL, provider: Provider, force: Bool = false,
                     policy: CollectionPolicy = CollectionPolicy(),
                     exclusions: [FolderExclusion] = [], sessionQuotaAt:Date? = nil,
                     archiveStorage:URL? = nil, archiveIdentity:FolderIdentity? = nil,
                     projectStorage:URL? = nil, projectIdentity:FolderIdentity? = nil,
                     includeCompressed: Bool = false,
                     progress: (@Sendable (FolderScanProgress) -> Void)? = nil) throws -> FolderScan {
        try Task.checkCancellation()
        guard !policy.paused else { throw LocalError.notPermitted }
        // Only selected, identity-pinned directories enter the specialized readers.
        if provider == .grokBuild || Self.acceptsDatabase(url,provider:provider) {
            let root = try FolderIdentity.read(url)
            guard identity == nil || identity == root else { throw LocalError.notPermitted }
            let scan:FolderScan
            if provider == .grokBuild {
                scan = try grok.scan(url,identity:root,force:force,policy:policy,exclusions:exclusions,
                                     projectStorage:projectStorage,projectIdentity:projectIdentity)
            } else {
                scan = try databases.scan(url,provider:provider,identity:root,force:force,policy:policy,exclusions:exclusions)
            }
            guard try FolderIdentity.read(url) == root else { throw LocalError.notPermitted }
            try Task.checkCancellation()
            identity = root
            return scan
        }
        let rules = Set(exclusions)
        let archives = includeCompressed && provider == .codex
        let reader = try FolderReader(url, exclusions: rules, provider: provider,
                                      includeCompressed: archives, expandedBudget: expandedBudget)
        if let identity, identity != reader.identity { throw LocalError.notPermitted }
        identity = reader.identity
        if let archiveStorage {
            guard archives, let archiveIdentity else { throw LocalError.notPermitted }
            try reader.attachArchive(archiveStorage,identity:archiveIdentity,rules:rules)
        } else if archiveIdentity != nil { throw LocalError.notPermitted }
        let resetRequested = force || previous.includeCompressed != archives || previous.archiveIdentity != archiveIdentity ||
            previous.provider != provider || previous.policy.gaps != policy.gaps ||
            previous.exclusions != rules || !(previous.piPath ?? "").utf8.elementsEqual((reader.piPath ?? "").utf8)
        // Mark matching files by their position in the previous successful
        // scan. No new array of paths, sort, or family graph on an idle pass.
        let compare = !resetRequested && previous.idlePartial != nil
        var seen = [Bool](repeating: false, count: compare ? previous.files.count : 0)
        try reader.discover(provider) { file in
            guard compare, let slot = previous.files[file.path], !seen[slot],
                  previous.progress[slot].stamp == file.stamp else { return false }
            seen[slot] = true
            return true
        }
        try Task.checkCancellation()
        // Exclusions describe current coverage. Keep them out of the cached
        // read errors, so an idle pass can also clear a vanished exclusion.
        func coverage(_ issues: Set<ScanIssue>) -> Set<ScanIssue> {
            reader.excludedFolders > 0 ? issues.union([.excluded]) : issues
        }
        if compare, !reader.partial, reader.files.isEmpty, !seen.contains(false), let partial = previous.idlePartial {
            return FolderScan(report: nil, coverageSkips: nil, bytesRead: 0, matched: seen.count,
                              partial: partial, indexLimited: previous.indexLimited, issues: coverage(previous.issues),
                              excludedFolders: reader.excludedFolders, unverifiedArchives: previous.unverifiedArchives)
        }
        if compare {
            for (path, slot) in previous.files where seen[slot] {
                reader.include(FolderFile(path: path, stamp: previous.progress[slot].stamp))
            }
        }
        reader.prioritize()
        let reset = resetRequested || previous.shouldRebuild(after: reader.files)
        var state = reset ? FolderState(indexLimit: previous.indexLimit) : previous
        state.includeCompressed = archives
        state.archiveIdentity = archiveIdentity
        state.policy = policy
        state.exclusions = rules
        state.provider = provider
        state.piPath = reader.piPath
        let limits = provider == .codex ? sessionQuotaAt.map(SessionSamples.init) : nil
        var report = try state.collect(reader, provider: provider, limits:limits, notify: progress)
        if reader.excludedFolders > 0 { report?.issues.insert(.excluded) }
        try Task.checkCancellation()
        previous = state
        return FolderScan(report: report, sessionQuota:limits?.latest, coverageSkips: report == nil ? state.skipped : nil,
                          bytesRead: reader.bytesRead, matched: reader.files.count,
                          partial: reader.partial || state.indexLimited, indexLimited: state.indexLimited,
                          issues: coverage(state.issues), excludedFolders: reader.excludedFolders,
                          unverifiedArchives: state.unverifiedArchives)
    }
}

private struct Progress {
    let stamp: FolderFile.Stamp
    var witnesses = CodexWitnesses()
    var archiveChain:CodexArchiveChain?
    var archiveRejected = false
    var boundary: SHA256.Digest?
    var offset = 0
    var bodyStart = 0
    var indexed = false
    var header: CodexHeader?
    var rollout: Rollout?
    var claudeTurn: PromptTurn?
    var pendingClaude: [String:Usage] = [:]
    var skipped = 0
    var issues: Set<ScanIssue> = []
    var signalIssues: Set<ScanIssue> = []
    var stopped = false
    var consumed = false

    var verified: Bool {
        issues.isEmpty && offset == stamp.size && rollout?.responseMode == true && rollout?.usedLegacy == false
    }
}

// This scratch value lives for one scan only. Discard a file on failed reads.
private final class SessionSamples {
    let now:Date
    var latest:CodexSessionQuota?
    init(_ now:Date) { self.now = now }
    func add(_ sample:CodexSessionQuota?) {
        if let sample { latest = latest?.merging(sample) ?? sample }
    }
}

private struct FolderState {
    var archiveIdentity:FolderIdentity?
    var unverifiedArchives = 0
    var includeCompressed = false
    var provider: Provider?
    // Keep the large parser states out of unused hash buckets between scans.
    // Publish the index and its values together, after all retries.
    private(set) var files: [String: Int] = [:]
    private(set) var progress: [Progress] = []

    private func saved(_ path: String) -> Progress? {
        files[path].map { progress[$0] }
    }

    var policy = CollectionPolicy()
    var piPath: String?
    var piFiles: [String: PiFile] = [:]
    var exclusions = Set<FolderExclusion>()
    // nil requires a retry even with identical metadata (for example transient I/O failure).
    var idlePartial: Bool?
    var skipped = 0
    var issues: Set<ScanIssue> = []
    // Standalone sessions need no replay cache. Each active fork tree owns
    // its evidence, so removing the last child releases the entire tree.
    var responses: [String: [String: Usage]] = [:]
    var indexCount = 0
    var indexLimit = 100_000
    var indexLimited = false

    func shouldRebuild(after discovered: [FolderFile]) -> Bool {
        guard indexLimited || indexCount >= indexLimit else { return false }
        let stamps = Dictionary(discovered.map { ($0.path, $0.stamp) }, uniquingKeysWith: { _, b in b })
        return files.contains { path, slot in
            let old = progress[slot]
            guard let stamp = stamps[path] else { return true }
            return stamp.inode != old.stamp.inode || stamp.device != old.stamp.device ||
                (stamp.size <= old.stamp.size && stamp != old.stamp)
        }
    }

    mutating func collect(_ reader: FolderReader, provider: Provider, limits:SessionSamples?,
                          notify: (@Sendable (FolderScanProgress) -> Void)?) throws -> ParseReport? {
        if provider.usesPiSessions {
            return try collectPi(reader, provider: provider, notify: notify)
        }
        var next: [String: Progress] = [:]
        next.reserveCapacity(reader.files.count)
        let discoveryIncomplete = reader.partial
        // An unsupported sibling (e.g. .gz) cannot provide any readings.
        // Only an unfinished read of a selected file defers reconciliation.
        var retry = false
        var pending: [String: [FolderFile]] = [:]
        var merged = ImportBatch(provider: provider)
        var conflicts = Set<String>()
        let limit = 100_000, bytesPerRow = 180
        var capacity = limit
        var unreadBytes = 0
        let total = reader.files.count
        if includeCompressed {
            for cursor in progress {
                reader.remainingWitnesses -= cursor.witnesses.values.count
                reader.remainingArchiveEntries -= cursor.archiveChain?.count ?? 0
            }
        }
        let bodyProgress = total == 1 ? notify : nil
        var checked = 0
        func advance(_ count: Int) throws {
            checked += count
            guard let notify else { return }
            notify(.checking(checked: checked, total: total))
            try Task.checkCancellation()
        }
        if total > 0 {
            if provider == .codex { notify?(.indexing(checked: 0, total: total)) }
            else { try advance(0) }
        }
        for (index, file) in reader.files.enumerated() {
            try Task.checkCancellation()
            do {
                let cursor = try autoreleasepool { try prepare(file, provider, reader) }
                // Use the validated offset, including any unfinished line. A rewrite
                // or replacement starts over. Non-Codex files merge during this loop,
                // so stop updating the hint once ImportBatch consumes it.
                if reader.files.count > 1, !cursor.consumed, !cursor.stopped,
                   unreadBytes < bytesPerRow || merged.capacityHint > 0 {
                    unreadBytes += min(file.stamp.size - cursor.offset, 256 * 1024 * 1024)
                    merged.capacityHint = min(limit, unreadBytes / bytesPerRow)
                }
                if provider == .codex {
                    next[file.path] = cursor
                    if let header = cursor.header {
                        pending[header.id, default: []].append(file)
                    }
                } else {
                    let (end, report) = try consume(file, cursor, provider, reader, root: nil, capacity: capacity,
                                                   bodyProgress: bodyProgress)
                    next[file.path] = end
                    if let report {
                        capacity -= report.rows.count + report.conflicts.count
                        append(report, to: &merged, conflicts: &conflicts, family: nil, ancestors: [])
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                retry = true
                next[file.path] = saved(file.path)
                reader.note(error)
            }
            if provider == .codex { notify?(.indexing(checked: index + 1, total: total)) }
            else { try advance(1) }
        }
        if provider == .codex, total > 0 {
            try Task.checkCancellation()
            try advance(0)
            // A missing or invalid header is already a decision for that file.
            let rejected = total - pending.values.reduce(0) { $0 + $1.count }
            if rejected > 0 { try advance(rejected) }
        }

        let parents = Set(next.values.compactMap { $0.header?.parent })
        let families = Set(next.values.compactMap { cursor -> String? in
            guard let h = cursor.header, h.parent == nil, parents.contains(h.id) else { return nil }
            return h.id
        })
        // Replacing or truncating even one copy invalidates that tree's old
        // evidence. Rebuild just the affected tree while there is capacity.
        let stale = Set(files.compactMap { path, slot -> String? in
            let old = progress[slot]
            guard old.indexed, let rollout = old.rollout,
                  next[path]?.rollout == nil || old.issues.contains(.ancestry) else { return nil }
            return rollout.verifiedRoot ?? rollout.session
        })
        for family in responses.keys where !families.contains(family) || stale.contains(family) {
            indexCount -= responses.removeValue(forKey: family)?.count ?? 0
        }

        // Authorize descendants only after *every* copy of the parent has been checked.
        var roots: [String: String] = [:]
        var chains: [String: Set<String>] = [:]
        for _ in 0..<32 where !pending.isEmpty {
            let ready = pending.compactMap { id, copies -> String? in
                // Legacy guardian headers must never enter the modern
                // response path, even when a parent happens to be modern.
                guard !copies.contains(where:{
                    guard let h = next[$0.path]?.header else { return false }
                    return h.archiveSubagent && h.spawnParent == nil
                }) else { return nil }
                let parent = copies.first.flatMap { next[$0.path]?.header?.parent }
                guard copies.allSatisfy({ next[$0.path]?.header?.parent == parent }),
                      parent.map({ roots[$0] != nil && chains[$0]?.isDisjoint(with: merged.disputedOwners) == true })
                        ?? true else { return nil }
                return id
            }.sorted(by: >)
            if ready.isEmpty { break }
            for id in ready {
                try Task.checkCancellation()
                guard let copies = pending.removeValue(forKey: id) else { continue }
                var verified = true
                let parent = copies.first.flatMap { next[$0.path]?.header?.parent }
                let root = parent.flatMap { roots[$0] }
                let ancestors = parent.flatMap { chains[$0] } ?? []
                guard copies.allSatisfy({ next[$0.path]?.header?.accepts(root: root) == true }) else {
                    reader.issues.insert(.ancestry)
                    try advance(copies.count)
                    continue
                }
                let family = families.contains(root ?? id) ? (root ?? id) : nil
                let created = copies.first.flatMap { next[$0.path]?.header?.created }
                let consistent = copies.allSatisfy { next[$0.path]?.header?.created == created }
                for file in copies {
                    guard var cursor = next[file.path] else {
                        verified = false
                        try advance(1)
                        continue
                    }
                    if let family, (!cursor.indexed || stale.contains(family)), cursor.rollout != nil {
                        // A new fork needs its previously standalone parent's evidence.
                        cursor.offset = cursor.bodyStart
                        cursor.rollout = nil
                        cursor.consumed = false
                        cursor.stopped = false
                        cursor.skipped = 0
                        cursor.issues = []
                        cursor.signalIssues = []
                        cursor.witnesses = CodexWitnesses()
                    }
                    cursor.indexed = family != nil
                    do {
                        let samples = parent == nil && cursor.header?.spawnParent == nil ? limits.map { SessionSamples($0.now) } : nil
                        let (end, report) = try consume(file, cursor, provider, reader, root: root, capacity: capacity, samples:samples,
                                                       created: consistent ? created : nil, ancestors: ancestors,
                                                       singleArchive: copies.count == 1 && file.compressed && parent == nil,
                                                       bodyProgress: bodyProgress)
                        if !end.stopped { limits?.add(samples?.latest) }
                        next[file.path] = end
                        if !end.verified { verified = false }
                        if let report {
                            capacity -= report.rows.count + report.conflicts.count
                            let extra = append(report, to: &merged, conflicts: &conflicts,
                                               family: end.rollout?.responseMode == true ? family : nil, ancestors: ancestors)
                            if !extra.isEmpty {
                                next[file.path]?.issues.formUnion(extra)
                                verified = false
                            }
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch let error as CodexArchive.Failure {
                        // A frame can fail validation after yielding JSON. Discard
                        // the complete file-local batch, including its header.
                        var failed = Progress(stamp:file.stamp)
                        failed.issues.insert(error == .oversized ? .capacity : .invalid)
                        failed.stopped = true
                        next[file.path] = failed
                        verified = false
                    }
                    catch {
                        retry = true
                        next[file.path] = saved(file.path)
                        verified = false
                        reader.note(error)
                    }
                    try advance(1)
                }
                if verified && parents.contains(id) {
                    roots[id] = root ?? id
                    chains[id] = ancestors.union([merged.sessionAlias(id)])
                }
            }
        }
        // Also fence the first claimant on future incremental scans where
        // neither disputed response is read again. Tree rebuilds clear it.
        if !merged.disputedOwners.isEmpty {
            for path in next.keys {
                if let id = next[path]?.header?.id, merged.disputedOwners.contains(merged.sessionAlias(id)) {
                    next[path]?.issues.insert(.conflict)
                }
            }
        }
        if includeCompressed && !pending.isEmpty {
            try resolveArchives(reader, pending:&pending, next:&next, retry:&retry,
                                capacity:&capacity, merged:&merged, advance:advance)
        }
        if !pending.isEmpty {
            reader.issues.insert(.ancestry)
            // A missing ancestor can have released the replay index. If the
            // ancestor returns, rebuild child evidence before allowing grandchildren.
            for copies in pending.values {
                for file in copies { next[file.path]?.indexed = false }
                try advance(copies.count)
            }
        }
        var packed: [Progress] = []
        unverifiedArchives = 0
        if includeCompressed {
            for (path,cursor) in next where path.hasSuffix(".jsonl.zst") {
                if cursor.archiveRejected || cursor.header == nil || cursor.stopped ||
                    (!cursor.consumed && cursor.header?.parent != nil && !retry) {
                    unverifiedArchives += 1
                }
            }
        }
        packed.reserveCapacity(next.count)
        files = next.mapValues { cursor in
            packed.append(cursor)
            return packed.count - 1
        }
        progress = packed
        reader.issues.formUnion(merged.signals.issues)
        var report = try? merged.finish(excluding: conflicts, allowSignalsOnly: true)
        if !(report?.conflicts.isEmpty ?? true) { reader.issues.insert(.conflict) }
        if indexLimited { reader.issues.insert(.capacity) }
        // Rows are incremental. Parser skips instead describe all currently
        // tracked file prefixes, including files that yielded no valid rows.
        skipped = 0
        for cursor in progress {
            skipped += cursor.skipped
            reader.issues.formUnion(cursor.issues)
            reader.issues.formUnion(cursor.signalIssues)
            if cursor.consumed && !cursor.stopped && cursor.offset < cursor.stamp.size {
                reader.issues.insert(.unfinished)
            }
        }
        report?.skipped += skipped
        guard (report?.skipped ?? skipped) <= 100_000_000 else { throw LocalError.tooLarge }
        issues = reader.issues
        report?.issues = issues
        idlePartial = discoveryIncomplete || retry || files.count != reader.files.count ? nil : (reader.partial || indexLimited)
        return report
    }

    /// A fork can precede its parent, or the parent can disappear while
    /// the fork remains unchanged. Recheck ancestry against this pass only.
    /// Reuse parsed measurements, never transcript bytes or resolved parents.
    private mutating func collectPi(_ reader: FolderReader, provider: Provider,
                                    notify: (@Sendable (FolderScanProgress) -> Void)?) throws -> ParseReport? {
        guard let piPath else { throw LocalError.notPermitted }
        var next: [String: PiFile] = [:]
        var retry = reader.partial
        var batch = ImportBatch(provider: provider, policy: policy)
        var available = FolderReader.budget
        var malformedBudget = 500_000
        indexLimited = false
        indexCount = 0
        let total = reader.files.count
        if total > 0 { notify?(.checking(checked: 0, total: total)) }
        for (index, file) in reader.files.enumerated() {
            try Task.checkCancellation()
            defer { notify?(.checking(checked: index + 1, total: total)) }
            let size = file.stamp.size
            guard size > 0 else { reader.issues.insert(.unfinished); continue }
            guard size <= min(4 * 1024 * 1024, available) else { reader.issues.insert(.capacity); continue }
            available -= size
            do {
                let parsed: PiFile
                if saved(file.path)?.stamp == file.stamp, let cached = piFiles[file.path] {
                    parsed = cached
                } else {
                    let bytes = try reader.withFile(file) { try reader.read($0, at: 0, count: size) }
                    // A partially written parent is not reliable ancestry evidence.
                    guard bytes.last == 10 else { reader.issues.insert(.unfinished); continue }
                    do {
                        parsed = try autoreleasepool { try PiFile(bytes, path: piPath + "/" + file.path) }
                    } catch is CancellationError { throw CancellationError() }
                    catch let error as LocalError { throw error }
                    catch { batch.skip(.invalid); continue }
                }
                guard parsed.invalid <= malformedBudget else { reader.issues.insert(.capacity); continue }
                malformedBudget -= parsed.invalid
                guard parsed.count <= indexLimit - indexCount else {
                    indexLimited = true
                    reader.issues.insert(.capacity)
                    continue
                }
                indexCount += parsed.count
                next[file.path] = parsed
            } catch is CancellationError { throw CancellationError() }
            catch LocalError.tooLarge { reader.issues.insert(.capacity) }
            catch { retry = true; reader.note(error) }
        }
        try Task.checkCancellation()
        try Importer.piFamily(reader.files.compactMap { next[$0.path] }, batch: &batch)
        piFiles = next
        files = [:]
        progress = reader.files.enumerated().map { slot, file in
            files[file.path] = slot
            return Progress(stamp: file.stamp)
        }
        reader.issues.formUnion(batch.issues)
        issues = reader.issues
        skipped = batch.skipped
        idlePartial = retry ? nil : reader.partial
        var report = try? batch.finish()
        report?.issues = issues
        return report
    }

    @discardableResult
    private mutating func append(_ report: ParseReport, to merged: inout ImportBatch,
                                 conflicts: inout Set<String>, family: String?, ancestors: Set<String>) -> Set<ScanIssue> {
        var extra: Set<ScanIssue> = []
        merged.duplicates += report.duplicates
        conflicts.formUnion(report.conflicts)
        for (id,claim) in report.purposeUpdates { merged.refine(id,with:claim) }
        for signal in report.turns { merged.signals.append(signal) }
        guard let family else {
            merged.appendConfirmed(report.rows)
            return extra
        }
        for id in report.conflicts {
            if let prior = responses[family]?[id] { merged.disputedOwners.insert(prior.session) }
        }
        for row in report.rows {
            var evidence = row
            if row.cumulative == nil {
                if let prior = responses[family]?[row.id] {
                    guard let reconciled = ImportBatch.reconcile(prior, row, provider:merged.provider, inherited: ancestors.contains(prior.session)) else {
                        merged.disputedOwners.insert(prior.session)
                        merged.disputedOwners.insert(row.session)
                        extra.insert(.conflict)
                        conflicts.insert(row.id)
                        merged.skipped += 1
                        continue
                    }
                    evidence = reconciled
                } else if indexCount >= indexLimit {
                    // Root measurements remain safe. Block unverifiable descendants,
                    // but never prevent unrelated sessions from reporting new work.
                    extra.insert(.capacity)
                    indexLimited = true
                    merged.skipped += 1
                    if ancestors.isEmpty { merged.record(row, inherited: false) }
                    continue
                } else {
                    indexCount += 1
                }
                responses[family, default: [:]][row.id] = evidence
            }
            merged.record(evidence, inherited: false)
        }
        return extra
    }

    private func prepare(_ file: FolderFile, _ provider: Provider, _ reader: FolderReader) throws -> Progress {
        let previous = saved(file.path)
        if let previous, previous.stamp == file.stamp { return previous }
        let size = file.stamp.size
        var cursor = Progress(stamp: file.stamp)
        guard provider == .codex || provider == .claude else { return cursor }
        guard size <= 256 * 1024 * 1024 else { throw LocalError.tooLarge }
        return try reader.withFile(file) { fd in
            if !file.compressed, let previous, previous.stamp.device == file.stamp.device, previous.stamp.inode == file.stamp.inode,
               size > previous.stamp.size, previous.stamp.size > 0, previous.header != nil || provider == .claude,
               try reader.boundary(fd, size: previous.stamp.size) == previous.boundary {
                cursor.offset = previous.offset
                cursor.bodyStart = previous.bodyStart
                cursor.indexed = previous.indexed
                cursor.rollout = previous.rollout
                cursor.claudeTurn = previous.claudeTurn
                cursor.witnesses = previous.witnesses
                cursor.pendingClaude = previous.pendingClaude
                cursor.header = previous.header
                cursor.skipped = previous.skipped
                cursor.issues = previous.issues
                cursor.signalIssues = previous.signalIssues
                cursor.stopped = previous.stopped
            } else if provider == .codex {
                do {
                    let end = file.compressed ? size : min(size, FolderReader.lineLimit + 1)
                    cursor.offset = try reader.lines(fd, from: 0, to: end, header: true, compressed: file.compressed) { data in
                        guard let data, let line = try JSONSerialization.jsonObject(with: data) as? ImportObject
                        else { throw ImportIssue.invalid }
                        let header = try CodexHeader(line,compressed:file.compressed)
                        guard header.id.utf8.count <= 256, (header.parent?.utf8.count ?? 0) <= 256,
                              (header.project?.utf8.count ?? 0) <= 4096 else { throw ImportIssue.invalid }
                        cursor.header = header
                        return false
                    }
                    cursor.bodyStart = cursor.offset
                    if cursor.header == nil {
                        cursor.issues.insert(size > FolderReader.lineLimit ? .capacity : .unfinished)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch let error as LocalError { throw error }
                catch CodexArchive.Failure.oversized { cursor.issues.insert(.capacity) }
                catch { cursor.issues.insert(.invalid) }
            }
            if !file.compressed { cursor.boundary = try reader.boundary(fd, size: size) }
            return cursor
        }
    }

    private func consume(_ file: FolderFile, _ initial: Progress, _ provider: Provider, _ reader: FolderReader,
                         root: String?, capacity: Int, samples:SessionSamples? = nil, created: Date? = nil, ancestors: Set<String> = [], singleArchive:Bool = false,
                         bodyProgress: (@Sendable (FolderScanProgress) -> Void)?) throws -> (Progress, ParseReport?) {
        var cursor = initial
        if let header = cursor.header {
            if let rollout = cursor.rollout, rollout.verifiedRoot != root {
                // Reparenting an already observed session cannot safely change its event keys.
                throw ImportIssue.invalid
            }
            if cursor.rollout == nil {
                cursor.rollout = Rollout(header, verifiedRoot: root, created: created)
            } else if created == nil {
                cursor.rollout?.created = nil
            }
        }
        guard !cursor.consumed else { return (cursor, nil) }
        cursor.consumed = true
        let size = file.stamp.size
        if provider == .opencode || provider.usesClineTasks, size == 0 { cursor.issues.insert(.unfinished) }
        guard !cursor.stopped, cursor.offset < size else { return (cursor, nil) }
        return try reader.withFile(file) { fd in
            var batch = ImportBatch(provider: provider, policy: policy)
            batch.ancestors = ancestors
            if let root { batch.priorEvidence = responses[root] ?? [:] }
            batch.signals.limit = 50_000
            batch.claudeTurn = cursor.claudeTurn
            batch.pendingClaude = cursor.pendingClaude
            if provider == .codex || provider == .claude {
                batch.capacityHint = min(50_000,capacity,(size-cursor.offset)/180)
                var parallel = CodexParallelHistory()
                let end = try reader.lines(fd, from: cursor.offset, to: size, compressed: file.compressed,
                                           progress: size - cursor.offset >= 256 * 1024 ? bodyProgress : nil) { data in
                    try Task.checkCancellation()
                    try autoreleasepool {
                        do {
                            guard let data else {
                                cursor.witnesses.incomplete = true
                                batch.skip(.capacity)
                                batch.claudeTurn = nil
                                cursor.rollout?.baselineMissing = true
                                return
                            }
                            if data.isEmpty { return }
                            if provider == .claude {
                                guard let text = String(data: data, encoding: .utf8) else { throw ImportIssue.invalid }
                                batch.claude(text)
                            } else {
                                guard let line = (try? JSONSerialization.jsonObject(with:data)) as? ImportObject else {
                                    cursor.witnesses.incomplete = true
                                    throw ImportIssue.invalid
                                }
                                if includeCompressed { cursor.witnesses.observe(line,reader:reader) }
                                if line.field("type") == "session_meta" {
                                    if cursor.rollout?.acceptPreamble(line) == true { return }
                                    cursor.stopped = true
                                    throw ImportIssue.invalid
                                }
                                do { try cursor.rollout?.process(line, batch: &batch) }
                                catch {
                                    if singleArchive, let header = cursor.header { parallel.reject(line,header:header) }
                                    throw error
                                }
                                if let samples, let session = cursor.rollout?.session {
                                    samples.add(CodexSessionQuota.sample(line,bytes:data,session:session,now:samples.now,batch:batch))
                                }
                            }
                        } catch {
                            batch.claudeTurn = nil
                            cursor.rollout?.baselineMissing = true
                            batch.skipped += 1
                        }
                        // A trailing message or replay adds no row. Hitting the
                        // exact evidence limit must not discard the whole file.
                        guard batch.recordCount <= min(capacity, 50_000) else { throw LocalError.tooLarge }
                    }
                    return !cursor.stopped
                }
                if singleArchive, end == size, !cursor.stopped, cursor.offset == cursor.bodyStart,
                   cursor.rollout?.responseMode == false, let header = cursor.header {
                    try parallel.recover(cursor.witnesses,header:header,batch:&batch,limit:min(capacity,50_000))
                }
                cursor.offset = end
                cursor.claudeTurn = batch.claudeTurn
                cursor.pendingClaude = batch.pendingClaude
                cursor.skipped += batch.skipped
                cursor.issues.formUnion(batch.issues)
                cursor.signalIssues.formUnion(batch.signals.issues)
                return (cursor, try? batch.finish(allowSignalsOnly: true))
            }
            guard size <= 4 * 1024 * 1024 else { throw LocalError.tooLarge }
            let report = try autoreleasepool { () -> ParseReport? in
                let data = try reader.read(fd, at: 0, count: size)
                if provider.usesClineTasks {
                    // A task is a rewritten JSON array. Reparse changed files
                    // in full and let the ledger reconcile existing requests.
                    let task = try reader.taskID(file)
                    do { _ = try batch.clineTask(data, taskID: task) }
                    catch is CancellationError { throw CancellationError() }
                    catch let error as LocalError { throw error }
                    catch { batch.skip(.invalid) }
                    if batch.recordCount == 0 && !batch.issues.contains(.conflict) {
                        var empty = ParseReport(skipped: batch.skipped)
                        empty.issues = batch.issues
                        return empty
                    }
                    return try batch.finish()
                }
                if provider == .opencode {
                    let ids = try reader.openCodeIDs(file)
                    guard var text = String(data: data, encoding: .utf8) else { return nil }
                    if text.first == "\u{feff}" { text.removeFirst() }
                    guard let measured = try? batch.opencode(text, expectedSession: ids.session,
                                                             expectedMessage: ids.message) else { return nil }
                    guard measured else { return ParseReport() }
                    return try? batch.finish()
                }
                return try? Importer.parse(data, provider: provider, policy: policy)
            }
            guard (report?.rows.count ?? 0) + (report?.conflicts.count ?? 0) <= capacity else { throw LocalError.tooLarge }
            cursor.offset = size
            cursor.skipped = report?.skipped ?? 0
            cursor.issues.formUnion(report?.issues ?? [.invalid])
            return (cursor, report)
        }
    }
}

private extension FolderState {
    /// A legacy child cannot vouch for a descendant. Read its entire archive
    /// separately and wait for all available witnesses before accepting rows.
    func resolveArchives(_ reader:FolderReader, pending:inout [String:[FolderFile]],
                         next:inout [String:Progress], retry:inout Bool, capacity:inout Int,
                         merged:inout ImportBatch, advance:(Int) throws -> Void) throws {
        let candidates = pending.filter { _,files in
            files.allSatisfy { next[$0.path]?.header?.archiveSubagent == true && $0.compressed }
        }
        guard !candidates.isEmpty else { return }
        for (id,copies) in candidates {
            pending.removeValue(forKey:id)
            for file in copies {
                try Task.checkCancellation()
                if var cursor = next[file.path], let header = cursor.header, !cursor.consumed {
                    var chain = CodexArchiveChain()
                    do {
                        cursor.offset = try reader.withFile(file) { fd in
                            try reader.lines(fd,from:0,to:file.stamp.size,compressed:true) { data in
                                try Task.checkCancellation()
                                autoreleasepool {
                                    guard let data, let line = (try? JSONSerialization.jsonObject(with:data)) as? ImportObject else {
                                        chain.invalid = true
                                        return
                                    }
                                    cursor.witnesses.observe(line,reader:reader)
                                    guard !chain.invalid else { return }
                                    if reader.remainingArchiveEntries <= 0 {
                                        chain.invalid = true
                                        cursor.issues.insert(.capacity)
                                        return
                                    }
                                    let before = chain.count
                                    do { try chain.accept(line,header:header) }
                                    catch { chain.invalid = true }
                                    reader.remainingArchiveEntries -= chain.count - before
                                }
                                return true
                            }
                        }
                        cursor.archiveChain = chain
                        cursor.consumed = true
                        next[file.path] = cursor
                    } catch is CancellationError { throw CancellationError() }
                    catch let error as CodexArchive.Failure {
                        cursor.stopped = true
                        cursor.consumed = true
                        cursor.issues.insert(error == .oversized ? .capacity : .invalid)
                        next[file.path] = cursor
                    } catch {
                        reader.note(error)
                        retry = true
                    }
                }
                try advance(1)
            }
        }
        guard !retry else { reader.issues.insert(.ancestry); return }
        var owners = [CodexMeasurement:String]()
        var shared = Set<CodexMeasurement>()
        var sources = [String:[Progress]]()
        for cursor in next.values {
            try Task.checkCancellation()
            guard !cursor.witnesses.exhausted else { reader.issues.insert(.capacity); return }
            guard let h = cursor.header else { continue }
            sources[h.id,default:[]].append(cursor)
            for value in cursor.witnesses.values.signatures {
                if let other = owners[value], other != h.id {
                    shared.insert(value)
                } else { owners[value] = h.id }
            }
        }
        for copies in candidates.values {
            try Task.checkCancellation()
            let files = copies.compactMap { next[$0.path] }
            guard let header = files.first?.header, let parent = header.parent, let roots = sources[parent],
                  roots.allSatisfy({ root in
                      root.header?.parent == nil && root.consumed && !root.stopped && !root.witnesses.incomplete &&
                      root.offset == root.stamp.size && root.rollout?.usedLegacy == true && root.rollout?.responseMode == false &&
                      root.rollout?.baseline != nil && root.issues.isSubset(of:[.invalid])
                  }),
                  let chain = files.compactMap({ $0.archiveChain }).max(by:{ $0.count < $1.count }),
                  files.allSatisfy({ child in
                      guard let h = child.header, let series = child.archiveChain else { return false }
                      return child.offset == child.stamp.size && !child.stopped && !series.invalid &&
                          h.parent == parent && h.project == header.project && h.created == header.created &&
                          h.spawnParent == header.spawnParent && h.inheritsContext == header.inheritsContext &&
                          h.envelope == header.envelope && h.accepts(root:parent) && series.isPrefix(of:chain)
                  }),
                  let first = try chain.firstOwned(header:header,parents:roots.map(\.witnesses),shared:shared) else {
                for file in copies {
                    let series = next[file.path]?.archiveChain
                    next[file.path]?.archiveRejected = series?.count != 0 || series?.invalid == true
                }
                reader.issues.insert(.ancestry)
                continue
            }
            for file in copies { next[file.path]?.archiveRejected = false }
            guard chain.count > first, !chain.emitted else { continue }
            guard chain.count - first <= capacity else { reader.issues.insert(.capacity); retry = true; continue }
            var batch = ImportBatch(provider:.codex,policy:policy)
            try chain.append(to:&batch,header:header,from:first)
            if let report = try? batch.finish() {
                merged.appendConfirmed(report.rows)
                capacity -= report.rows.count
            }
            for file in copies {
                next[file.path]?.archiveChain?.emitted = true
                next[file.path]?.issues.formUnion(batch.issues)
            }
        }
    }
}
