import Darwin
import Foundation

/// A folder grant covers only direct children in a known SQLite layout.
/// Keep measurements and file stamps between passes, never SQLite connections,
/// message bodies or database pages. The ledger owns confirmed history.
final class LiveDatabaseScanner {
    private struct Entry {
        let stamps: [CursorSnapshot.Stamp?]
        let report: ParseReport
        // Retry a capacity-limited file only once earlier files free space.
        var requiredRows: Int = 0
    }
    private var files = [String:Entry]()
    private var bound: FolderIdentity?
    private var source: Provider?
    private var gaps = [CollectionPolicy.Gap]()
    private var rules = Set<FolderExclusion>()
    private var previousIssues = Set<ScanIssue>()

    // Match complete directory components, not a generic "conversations",
    // "share" or "kilo" directory. Source paths follow CodeBurn's macOS roots.
    static func accepts(_ url: URL, provider: Provider) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0),
              (url.host ?? "").isEmpty || url.host == "localhost" else { return false }
        let parts = url.path.split(separator: "/")
        guard !parts.contains("."), !parts.contains("..") else { return false }
        switch provider {
        case .copilot: return parts.last == ".copilot"
        case .opencode: return parts.suffix(3).elementsEqual([".local","share","opencode"])
        case .kilo: return parts.suffix(3).elementsEqual([".local","share","kilo"])
        case .antigravity:
            guard parts.last == "conversations", parts.count >= 3 else { return false }
            let parent = parts[parts.count-2]
            if parts[parts.count-3] == ".gemini" {
                return ["antigravity","antigravity-cli","antigravity-ide","antigravity-acp"].contains(parent)
            }
            guard parts.dropLast(3).suffix(3).elementsEqual(["Library","Application Support","orca"]) else { return false }
            return parts.suffix(3).elementsEqual(["antigravity-chat","antigravity-acp","conversations"]) ||
                (parts[parts.count-3] == "agy-sessions" && !parent.hasPrefix("."))
        default: return false
        }
    }

    private static func matches(_ name: String, _ provider: Provider) -> Bool {
        guard name.hasSuffix(".db"), name.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 46 || $0 == 95
        }) else { return false }
        switch provider {
        case .copilot: return name == "session-store.db"
        case .antigravity: return UUID(uuidString:String(name.dropLast(3))) != nil
        case .opencode: return name.hasPrefix("opencode")
        case .kilo: return name.hasPrefix("kilo")
        default: return false
        }
    }

    func scan(_ url: URL, provider: Provider, identity: FolderIdentity?, force: Bool,
              policy: CollectionPolicy, exclusions: [FolderExclusion]) throws -> FolderScan {
        try Task.checkCancellation()
        guard !policy.paused, Self.accepts(url,provider:provider) else { throw LocalError.notPermitted }
        let directory = SelectedFile.noFollowURL(url)
        let fd = open(directory.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LocalError.notPermitted }
        guard let stream = fdopendir(fd) else { close(fd); throw LocalError.notPermitted }
        defer { closedir(stream) }
        let denied = Set(exclusions)
        let reader = try FolderReader(directory,exclusions:denied)
        var info = stat()
        var buffer = [CChar](repeating:0,count:Int(MAXPATHLEN))
        guard fstat(fd,&info) == 0, FolderIdentity(fd,info) == reader.identity,
              identity == nil || identity == reader.identity, bound == nil || bound == reader.identity,
              fcntl(fd,F_GETPATH,&buffer) == 0, let actual = String(validatingUTF8:buffer),
              Self.accepts(URL(fileURLWithPath:actual),provider:provider) else { throw LocalError.notPermitted }

        var names = [String](), issues = Set<ScanIssue>()
        var remaining = 24_000
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let item = readdir(stream) else {
                if errno != 0 { throw LocalError.notPermitted }
                break
            }
            guard remaining > 0 else { issues.insert(.capacity); break }
            remaining -= 1
            let name = withUnsafeBytes(of:&item.pointee.d_name) {
                String(bytes:$0.prefix(Int(item.pointee.d_namlen)),encoding:.utf8)
            }
            guard let name, Self.matches(name,provider) else { continue }
            guard names.count < 4096 else { issues.insert(.capacity); break }
            names.append(name)
        }

        let reset = force || source != provider || gaps != policy.gaps || rules != denied
        var next = [String:Entry]()
        var remainingBytes = FolderReader.budget, remainingRows = 100_000
        var changed = reset, skipped = 0
        var merged = ImportBatch(provider:provider)
        var conflicts = Set<String>()
        for name in names.sorted() {
            try Task.checkCancellation()
            do {
                let stamps = try CursorSnapshot.stamps(fd,name:name)
                let previous = reset ? nil : files[name]
                let entry: Entry
                if let previous, previous.stamps == stamps,
                   previous.requiredRows == 0 || previous.requiredRows > remainingRows {
                    entry = previous
                } else {
                    // Exhausting this pass's budget is temporary. Do not cache
                    // it as a permanently oversized file on the next pass.
                    if let main = stamps[0], main.size <= CursorSnapshot.limit,
                       (stamps[1]?.size ?? 0) <= CursorSnapshot.limit,
                       main.size + (stamps[1]?.size ?? 0) > remainingBytes {
                        issues.insert(.capacity)
                        continue
                    }
                    entry = try autoreleasepool {
                        try read(fd,name:name,provider:provider,stamps:stamps,policy:policy,remaining:&remainingBytes)
                    }
                    changed = true
                }
                let report = entry.report
                let size = report.rows.count + report.conflicts.count
                guard size <= remainingRows else {
                    var omitted = ParseReport(skipped:1)
                    omitted.issues.insert(.capacity)
                    next[name] = Entry(stamps:stamps,report:omitted,requiredRows:size)
                    issues.insert(.capacity)
                    skipped += 1
                    continue
                }
                remainingRows -= size
                next[name] = entry
                issues.formUnion(report.issues)
                skipped += report.skipped
                guard previous?.stamps != stamps || (previous?.requiredRows ?? 0) > 0 else { continue }

                // A WAL append changes the file, not all historical events.
                // Forward edits to the ledger for normal conflict handling.
                let old = Dictionary(uniqueKeysWithValues:(previous?.report.rows ?? []).map { ($0.id,$0) })
                for row in report.rows where old[row.id] != row {
                    try Task.checkCancellation()
                    merged.record(row,inherited:false)
                }
                merged.duplicates += report.duplicates
                conflicts.formUnion(report.conflicts)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Do not cache races or denied reads. The next pass retries.
                issues.insert((error as? DatabaseImportError) == .active ? .unfinished : .inaccessible)
            }
        }
        try Task.checkCancellation()
        guard try FolderReader(directory,exclusions:denied).identity == reader.identity else {
            throw LocalError.notPermitted
        }
        changed = changed || files.count != next.count || issues != previousIssues
        var report: ParseReport?
        if merged.recordCount > 0 || !conflicts.isEmpty {
            report = try merged.finish(excluding:conflicts)
            report?.databaseSnapshot = provider.usesExclusiveDatabaseDays
            report?.skipped += skipped
            issues.formUnion(report?.issues ?? [])
            report?.issues = issues
        }
        guard (report?.skipped ?? skipped) <= 100_000_000 else { throw LocalError.tooLarge }
        try Task.checkCancellation()
        files = next
        bound = reader.identity
        source = provider
        gaps = policy.gaps
        rules = denied
        previousIssues = issues
        var result = FolderScan(report:report,coverageSkips:changed && report == nil ? skipped : nil,
            bytesRead:FolderReader.budget - remainingBytes,matched:names.count,partial:!issues.isEmpty,
            indexLimited:issues.contains(.capacity),issues:issues)
        result.databaseSource = true
        return result
    }

    private func read(_ fd:Int32, name:String, provider:Provider, stamps:[CursorSnapshot.Stamp?],
                      policy:CollectionPolicy, remaining:inout Int) throws -> Entry {
        var report: ParseReport
        do {
            let bytes = try CursorSnapshot.read(fd,name:name,remaining:&remaining)
            let session = provider == .antigravity ? String(name.dropLast(3)).lowercased() : nil
            let parsed = try Importer.databaseSnapshot(bytes,provider:provider,policy:policy,conversationID:session)
            report = parsed.report
            // A session total has no reliable event date. It cannot be put
            // on the timeline or added to the per-message total.
            if parsed.summarySessions > 0 {
                report.skipped += parsed.summarySessions
                report.issues.insert(.unfinished)
            }
        } catch let error as DatabaseImportError where error != .active {
            report = ParseReport(skipped:1)
            report.issues.insert(error == .limit ? .capacity : .invalid)
        }
        guard try CursorSnapshot.stamps(fd,name:name) == stamps else { throw DatabaseImportError.active }
        return Entry(stamps:stamps,report:report)
    }
}
