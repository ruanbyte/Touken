import Foundation
import CryptoKit
import UsageCore
import Darwin

struct Origin {
    // Old indexes store this synthetic name in Chinese. Match the existing path
    // key so a real project with the same name is never translated.
    private static let homeID=Data(SHA256.hash(data:Data(NSHomeDirectory().utf8))).base64EncodedString()
    let key:String, name:String
    init(key:String,name:String) {self.key=key; self.name=name}
    init(_ row:Entry,_ catalog:DisplayNames) {
        if let label = catalog.label(row.project) {
            key=label.0
            name=label.0 == Self.homeID ? L("个人目录","Home folder"):label.1
        } else if row.project == "—" {
            (key,name) = ("-",L("未指定项目","No project"))
        } else {
            (key,name) = (row.project,row.provider.rawValue + " · " + row.project.suffix(5))
        }
    }
}
struct MissingParts:OptionSet {
    let rawValue:Int
    static let read = Self(rawValue:1), output = Self(rawValue:2), write = Self(rawValue:4), input = Self(rawValue:8)
}
// Entry already shares immutable storage with the ledger. Keep just that
// handle and the display labels in each row instead of copying every counter
// into the reader, day projection, sorted arrays and frozen exports.
private struct LabelKey:Hashable {
    let scope:String, session:String, project:String, model:String?
    let rejected:Bool
    init(_ e:Entry) {
        scope=e.scope; session=e.session; project=e.project; model=e.model
        rejected=e.modelLabelRejected
    }
}
struct MeasureRow:Sendable {
    // Every copy of a row, including an already open report, loses access
    // when consent ends. The ledger itself never receives this object.
    private final class Note:Sendable {
        let value:TurnEvidence
        let permit:TurnPermission
        init(_ value:TurnEvidence,_ permit:TurnPermission) {self.value=value;self.permit=permit}
    }
    private var note:Note?
    var analysisPermission:TurnPermission? {note?.permit}
    // Removing a note changes only the selected projection, never its raw
    // history, other snapshots or the ability to undo the exclusion.
    mutating func omitTurn() {note=nil}
    var turnEvidence:TurnEvidence? {
        guard let note,note.permit.active else {return nil}
        return note.value
    }
    static func sessionPrefix(_ tool:String,scope:String)->String {
        tool + ":" + String(scope.utf8.count) + ":" + scope + ":"
    }
    final class Labels:Sendable {
        let origin:Origin, model:String, sessionKey:String?
        init(_ e:Entry,_ catalog:DisplayNames) {
            origin=Origin(e,catalog)
            model=e.modelLabelRejected ? "—":(e.model ?? "—")
            sessionKey=e.session.isEmpty || e.session == "—" ? nil :
                MeasureRow.sessionPrefix(e.provider.rawValue,scope:e.scope) + e.session
        }
    }
    private let entry:Entry
    private let labels:Labels
    let archiveTime:Bool
    let primaryCall:Bool?
    let billingRoute:PreviewRoute?
    let subagent:Bool?
    let sessionRoot:String?
    let claudeSidechain:Bool, claudeInputUnverified:Bool
    var cumulative:Bool {entry.isCumulativeMeasurement || entry.isClineSummary}
    var pricingSpeed:String? {archiveTime ? nil:entry.pricingSpeed}
    var hourWrite:Int? {archiveTime ? nil:entry.hourWrite}
    var displayGroup:Origin?
    var origin:Origin {displayGroup ?? labels.origin}
    // Keep provenance out of the display, grouping and pricing key. Two tools
    // can name the same model without providing the same evidence for it.
    var model:String {labels.model}
    var modelIsSelection:Bool {
        (entry.provider == .grokBuild || entry.isClineSummary) && model != "—" && !model.isEmpty
    }
    var sessionKey:String? {labels.sessionKey}
    var id:String {entry.id}
    var date:Date {entry.date}
    var total:Int {entry.total}
    var read:Int {entry.cached ?? 0}
    var write:Int {entry.written ?? 0}
    var output:Int {entry.output ?? 0}
    var input:Int {total - read - write - output}
    var missing:MissingParts {
        var mask:MissingParts = []
        if entry.cached == nil {mask.insert(.read)}
        if entry.output == nil {mask.insert(.output)}
        if entry.written == nil {mask.insert(.write)}
        if claudeInputUnverified || entry.unclassifiedInput {mask.insert(.input)}
        return mask
    }
    init(_ row:Entry,_ catalog:DisplayNames,archiveTime:Bool=false) {
        self.init(row,labels:Labels(row,catalog),archiveTime:archiveTime,primaryCall:catalog.primaryCall(row),
                  agent:catalog.agentRole(row),billingRoute:catalog.billingRoute(row),claude:catalog.claudeEvidence(row))
    }
    fileprivate init(_ row:Entry,labels:Labels,archiveTime:Bool=false,primaryCall:Bool?,agent:(worker:Bool,root:String?)?,
                     billingRoute:PreviewRoute?,claude:(sidechain:Bool,inputUnverified:Bool),turn:TurnEvidence?=nil,permit:TurnPermission?=nil) {
        if !archiveTime,let turn,let permit {note=Note(turn,permit)} else {note=nil}
        self.primaryCall=archiveTime ? nil:primaryCall
        self.billingRoute=archiveTime ? nil:billingRoute
        self.subagent = !archiveTime && row.provider == .codex && !row.isCumulativeMeasurement && primaryCall==true ? agent?.worker:nil
        if self.subagent==true,let root=agent?.root {
            sessionRoot=Self.sessionPrefix(row.provider.rawValue,scope:row.scope)+root
        } else {sessionRoot=nil}
        claudeSidechain=claude.sidechain
        claudeInputUnverified=claude.inputUnverified
        self.archiveTime=archiveTime
        entry=row; self.labels=labels
    }
}

// Kilo database IDs and task timestamps cannot identify one another.
// A matching measurement is evidence of possible replay, never a join key.
struct OverlapDetail:Codable,Equatable {
    let dayUTC:Date, source:String
    var rows = 0, tokens = 0, matched = 0
    var uncertain:Int {rows - matched}

    private struct Measurement:Hashable {
        let date:Date, total:Int, output:Int?, cached:Int?, written:Int?
        var complete:Bool {output != nil && cached != nil && written != nil}
    }

    fileprivate static func summarize(_ roots:[String:Root],book:Ledger) throws -> [OverlapDetail] {
        var counts = [Measurement:Int]()
        for row in book.previewRows {
            let key = Measurement(date:row.date,total:row.total,output:row.output,cached:row.cached,written:row.written)
            if key.complete { counts[key,default:0] += 1 }
        }
        var details = [Date:OverlapDetail]()
        var seen = Set<String>()
        for path in roots.keys.sorted() {
            guard let root = roots[path] else {continue}
            for usage in root.withheld.values where seen.insert(usage.id).inserted {
                if seen.count % 1024 == 0 {try Task.checkCancellation()}
                let day = Date(timeIntervalSince1970:floor(usage.date.timeIntervalSince1970 / 86400) * 86400)
                var detail = details[day] ?? OverlapDetail(dayUTC:day,source:root.database ? "database" : "tasks")
                detail.rows += 1
                detail.tokens += usage.total
                let key = Measurement(date:usage.date,total:usage.total,output:usage.output,cached:usage.cached,written:usage.written)
                if let count = counts[key],count > 0 {
                    counts[key] = count - 1
                    detail.matched += 1
                }
                details[day] = detail
            }
        }
        return details.values.sorted {$0.dayUTC > $1.dayUTC}
    }
}

// Kept outside MeasureRow, the ledger, filter text and all exports. A new
// permission cannot make a title from an earlier scan visible again.
struct SessionNames {
    private let permit:TurnPermission?
    fileprivate let titles:[String:String]
    init(_ titles:[String:String]=[:],permit:TurnPermission?=nil) {
        self.titles=titles
        self.permit=permit
    }
    func name(_ key:String,tool:String,using current:TurnPermission)->String? {
        let prefix=MeasureRow.sessionPrefix(tool,scope:"—")
        guard current===permit,current.titles,current.active,key.hasPrefix(prefix) else {return nil}
        return titles[String(key.dropFirst(prefix.count))]
    }
}

struct Reading {
    var sessionNames=SessionNames()
    // A saved ledger can be surfaced by restore or an incomplete recheck.
    // Its write time is independent of the newest user activity.
    var restoredWrite: Date?
    // A revision identifies immutable display rows, independent of health.
    var revision = UUID()
    var appendedTo:UUID?
    var overlapDetails = [OverlapDetail]()
    let tool:String
    var rows = [MeasureRow]()
    var files = 0, skipped = 0, uncertain = 0, conflicts = 0, overlaps = 0, incomplete = 0
    var issues = [String]()
    var total = 0, today = 0
    var latest:Date?
    static let unsupportedHistoryIssue="unsupportedHistoryVersion"
    var unsupportedHistory:Bool {issues.contains(Self.unsupportedHistoryIssue)}
    var quota:CodexSessionQuota?
    var archiveWarnings:ClosedRange<Date>?
    var archiveDiagnostics=[PreviewArchiveDiagnostic]()
    var pendingFiles = 0, pendingRows = 0, pendingTokens = 0
    var pendingFrom:Date?, pendingThrough:Date?
    var recoveredRows = 0, recoveredTokens = 0
    var retainedRows = 0, retainedTokens = 0, retainedSessions = 0
    var recoveredAt:Date?
    var recoveryUnverified = false
    var events:Int { rows.count }
    var partial:Bool { !issues.isEmpty || skipped + uncertain + conflicts + overlaps + incomplete > 0 }
}

// Aggregates only. These rows belong to the ledger and must never be
// added again or treated as an unverified gap.
struct RetainedHistory:Equatable,Codable {
    var sessions=0, rows=0, tokens=0
    init(_ ledger:Ledger, visible:Set<String>) throws {
        var missing=Set<String>()
        for entry in ledger.previewRows {
            try Task.checkCancellation()
            guard entry.session != "—", !visible.contains(entry.session) else {continue}
            missing.insert(entry.session)
            rows+=1
            tokens+=entry.total
        }
        sessions=missing.count
    }
    func valid(count:Int)->Bool {
        sessions>=0 && sessions<=rows && rows<=count && tokens>=0 &&
        ((rows==0 && sessions==0 && tokens==0) || (rows>0 && sessions>0))
    }
}

struct Health:Equatable,Codable {
    // Only existing ledger digests. Compacted child pages store one timestamp
    // for the entire page. Keep this provenance even if a file is rotated.
    var archiveTimeKeys:Set<String>?
    var retained:RetainedHistory?
    var archiveWarnings:ClosedRange<Date>?
    var archiveDiagnostics:[PreviewArchiveDiagnostic]?
    var pendingFiles = 0, pendingRows = 0, pendingTokens = 0
    var files = 0, skipped = 0, uncertain = 0, overlaps = 0
    var issues = Set<String>()
    var gap:GapHistory?
    var overlapDetails:[OverlapDetail]?

    mutating func reconcile(_ current:PreviewPending?, prior:Health, ledger:Ledger, now:Date) throws {
        let old = prior.gap
        guard old != nil || prior.pendingRows > 0 || (current?.files ?? 0) > 0 else {return}
        pendingFiles = current?.files ?? 0
        pendingRows = current?.claims.count ?? 0
        pendingTokens = current?.tokens ?? 0
        var evidence = old ?? GapHistory()
        evidence.from = current?.from
        evidence.through = current?.through
        // A v0.137 index has only totals. If these disappeared before the
        // first verification, no change in ledger size can prove recovery.
        if old == nil && prior.pendingRows > 0 &&
            (prior.pendingRows != pendingRows || prior.pendingTokens != pendingTokens || prior.pendingFiles != pendingFiles) {
            evidence.missingEvidence = true
        }
        if let current {
            for proof in current.claims {
                guard evidence.known.count < GapHistory.limit else {
                    if !current.claims.isSubset(of:evidence.known) {evidence.missingEvidence = true}
                    break
                }
                evidence.known.insert(proof)
            }
        }
        var rows = 0, tokens = 0
        evidence.unverified = evidence.missingEvidence
        for proof in evidence.known {
            try Task.checkCancellation()
            if let amount = proof.recovered(in:ledger) {
                rows += 1
                tokens += amount
            } else if current?.claims.contains(proof) != true {
                // Rotation, exclusion and a changed measurement are not
                // recoveries. Keep the old proof in case it returns later.
                evidence.unverified = true
            }
        }
        if rows > evidence.rows {evidence.at = now}
        if rows == 0 {evidence.at = nil}
        evidence.rows = rows
        evidence.tokens = tokens
        gap = evidence
    }
}

private final class Root {
    var cline=ClineSessions()
    var scanner = FolderScanner()
    var health = Health()
    var withheld = [String:Usage]()
    var database = false, unidentified = false
}

// A separate cursor per input, but a single 0.136 ledger per tool. Never sum
// independent database and file totals, as records can exist in both stores.
final class Reader {
    private var turnPermit:TurnPermission?
    let provider:Provider, home:URL
    private var book = Ledger()
    private var roots = [String:Root]()
    private var catalog = DisplayNames()
    private let storage:URL?
    private var history:History?
    private var fingerprint:String?
    private var archiveProof:PreviewArchiveProof?
    private var resumeDeadline:TimeInterval?
    private(set) var resumeDue:TimeInterval?

    // Called on the same serial reader as read(), after publishing the frame.
    func checkpointIfDue(at time:TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let due = resumeDue, time >= due else {return}
        resumeDue = nil
        resumeDeadline = nil
        guard !Task.isCancelled, let history,let stamp = history.index?.fingerprint,
              let scanner = roots.values.first?.scanner, scanner.previewFingerprint == stamp else {return}
        do {
            if let resume = try scanner.previewResume(manifest:stamp,ledger:book,proof:&archiveProof) {
                try Task.checkCancellation()
                try history.checkpoint(resume,manifest:stamp,ledger:book)
            }
        } catch {
            // Display metadata and ledger are already durable. A future
            // change schedules a fresh attempt, never a stale cache retry.
        }
    }
    private var verified = false
    private var previousHealth = Health()
    private var visibleSessions:Set<String>?
    private(set) var bytesRead = 0
    var trackOpenLogs=false
    private(set) var activeLogs=[PreviewLogFile]()
    private var lastDay:Date?, lastZone:String?
    private var cached:Reading?
    private var sample:CodexSessionQuota?
    init(_ provider:Provider, home:URL, storage:URL? = nil) {
        self.provider = provider
        self.home = home
        self.storage = storage
    }

    private func openHistory() throws {
        guard let storage, history == nil else {return}
        let store = try History(base:storage,provider:provider)
        let labels = DisplayNames()
        book = try store.load(names:labels)
        catalog = labels
        turnPermit = nil
        history = store
        previousHealth = store.index?.health ?? store.priorGapHealth ?? Health()
        fingerprint = previousHealth.pendingRows > 0 && previousHealth.gap == nil ? nil : store.index?.fingerprint
        // Preserve the previous gap witnesses but re-evaluate scans with older coverage rules.
        if provider == .codex && store.index?.codexRules != HistoryIndex.currentCodexRules {fingerprint=nil}
        verified = false
    }

    func restore(now:Date) throws -> Reading {
        try openHistory()
        var saved = render(history?.index?.health ?? Health(),now:now)
        cached = saved
        saved.restoredWrite = book.updated
        return saved
    }

    func failed(_ error:Error,prior:Reading? = nil) -> Reading {
        history = nil
        archiveProof = nil
        resumeDue = nil
        resumeDeadline = nil
        roots.removeAll()
        activeLogs=[]
        visibleSessions=nil
        sample = nil
        fingerprint = nil
        verified = false
        let legacy = (error as? History.StoreIssue) == .legacyStore
        var value = cached ?? (legacy ? nil : prior) ?? Reading(tool:provider.rawValue)
        value.quota = nil
        value.sessionNames=SessionNames()
        if case LocalError.unsupportedVersion=error {
            value.issues=["unsupported",Reading.unsupportedHistoryIssue]
        } else {
            value.issues = legacy ? ["unsupported","legacyStore"] : ["storage"]
        }
        return value
    }


    // Presence only, no session contents or enumeration before the user's choice.
    static func discovered(at home:URL)->[Int] {
        Provider.quickConnections.indices.filter {i in
            let provider=Provider.quickConnections[i]
            let paths=directories(provider,home:home,presenceOnly:true)
            return paths.contains {FileManager.default.fileExists(atPath:home.appendingPathComponent($0).path)}
        }
    }
    private static let clineSessions = ".cline/data/sessions"
    private static let codexActive = ".codex/sessions"
    private static let codexArchive = ".codex/archived_sessions"
    static func directories(_ provider:Provider,home:URL,presenceOnly:Bool=false,
                            issue:(String)->Void = {_ in}) -> [String] {
        switch provider {
        case .codex:
            if presenceOnly { return [codexActive,codexArchive] }
            // Use a single scanner so parent/child sessions split across the
            // two directories still share their archive evidence and budget.
            var info = stat()
            if lstat(home.appendingPathComponent(codexActive).path,&info) != 0 {
                if errno != ENOENT {issue("inaccessible")}
                return [codexArchive]
            }
            return [codexActive]
        case .claude: return [".claude/projects"]
        case .grokBuild: return [".grok/agent-host-daemon"]
        case .gemini: return [".gemini/tmp"]
        case .opencode: return [".local/share/opencode", ".local/share/opencode/storage/message"]
        case .copilot: return [".copilot"]
        case .cline,.kilo:
            let base = provider == .kilo ? [".local/share/kilo"] : [".cline/data/tasks",clineSessions]
            guard let ext = provider.taskExtensionID else { return base }
            return base + ["Code","Code - Insiders","VSCodium"].map {
                "Library/Application Support/\($0)/User/globalStorage/\(ext)/tasks"
            }
        case .antigravity:
            let base = "Library/Application Support/orca/"
            var paths = ["antigravity","antigravity-cli","antigravity-ide","antigravity-acp"].map {
                ".gemini/\($0)/conversations"
            }
            paths.append(base+"antigravity-chat/antigravity-acp/conversations")
            let folder = home.appendingPathComponent(base+"agy-sessions")
            if presenceOnly {
                // The CodeBurn cache folder also exists on Macs without Antigravity.
                return paths+[base+"agy-sessions",".cache/codeburn/antigravity-statusline.jsonl",
                              ".cache/codeburn/antigravity.jsonl"]
            }
            let fd = open(folder.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
            if fd >= 0, let stream = fdopendir(fd) {
                defer {closedir(stream)}
                // Only real conversation folders consume a scanner slot.
                // Report exhaustion explicitly instead of hiding partial coverage.
                var remaining = 24_000
                while !Task.isCancelled {
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 {issue("inaccessible")}
                        break
                    }
                    let name = withUnsafeBytes(of:&entry.pointee.d_name) {
                        String(bytes:$0.prefix(Int(entry.pointee.d_namlen)),encoding:.utf8)
                    }
                    guard let name else {issue("inaccessible"); continue}
                    guard !name.hasPrefix("."), entry.pointee.d_type == DT_DIR || entry.pointee.d_type == DT_UNKNOWN else {continue}
                    let relative = name+"/conversations"
                    let child = openat(fd,relative,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
                    guard child >= 0 else {
                        if errno != ENOENT && errno != ENOTDIR {issue("inaccessible")}
                        continue
                    }
                    close(child)
                    guard remaining > 0 else {issue("capacity"); break}
                    remaining -= 1
                    paths.append(base+"agy-sessions/"+relative)
                }
            } else if fd >= 0 {close(fd);issue("inaccessible")}
            else if errno != ENOENT {issue("inaccessible")}
            return paths.sorted() + [".cache/codeburn"]
        default: return []
        }
    }

    func read(now:Date = Date(),force:Bool = false,analyzeTurns:Bool = false,
              permit:TurnPermission?=nil) throws -> (reading:Reading,changed:Bool) {
        try openHistory()
        let enabled=analyzeTurns && (provider == .codex || provider == .claude) && (permit?.active ?? true)
        if enabled != (turnPermit != nil) || (enabled && permit != nil && turnPermit !== permit) {
            turnPermit?.revoke()
            turnPermit=enabled ? (permit ?? TurnPermission()):nil
            catalog.setTurnCapture(enabled,titles:turnPermit?.titles==true) { [turnPermit] in turnPermit?.active == true }
            // Disk cursors only prove that the usage summary was read.
            // Never resume beyond the start of a turn without its context.
            roots.removeAll()
            visibleSessions=nil
            fingerprint=nil
            verified=false
        }
        bytesRead = 0
        if force { fingerprint = nil; sample = nil }
        var merged = false
        var nextBook = book
        let cal = calendar, day = cal.startOfDay(for:now)
        var changed = !verified || lastDay != day || lastZone != cal.timeZone.identifier
        let labelRevision = catalog.revision
        var inserted:[Entry]? = changed || force || cached == nil ? nil : []
        var h = Health()
        var checked = false, reused = false
        let paths = Self.directories(provider,home:home) { h.issues.insert($0) }
        let activeRoot=trackOpenLogs && (provider == .claude || (provider == .codex && paths.first == Self.codexActive)) ? paths.first:nil
        activeLogs=[]
        var present = false
        let removed = Set(roots.keys).subtracting(paths)
        if !removed.isEmpty {
            if provider == .codex {
                // Primary directory changed. Discard directory-bound cursors,
                // but keep the ledger so moving sessions never doubles totals.
                roots.removeAll()
                catalog.clearRoles()
                fingerprint = nil
                visibleSessions = nil
                sample = nil
            } else if provider == .antigravity {
                // agy-sessions directories rotate. Enumeration already flags
                // permission errors. Retire only their cursors, never ledger rows.
                for path in removed {roots.removeValue(forKey:path)}
            } else {h.issues.insert("inaccessible")}
        }
        for path in paths {
            try Task.checkCancellation()
            let url = home.appendingPathComponent(path)
            var info = stat()
            guard lstat(url.path,&info) == 0 else {
                if errno != ENOENT || roots[path] != nil { h.issues.insert("inaccessible") }
                continue
            }
            present = true
            let root = roots[path] ?? Root()
            roots[path] = root
            do {
                let archiveURL = home.appendingPathComponent(Self.codexArchive)
                let projectURL = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage")
                var archive:URL?
                if provider == .codex && path == Self.codexActive {
                    if lstat(archiveURL.path,&info) == 0 {archive = archiveURL}
                    else if errno != ENOENT {h.issues.insert("inaccessible")}
                }
                let index = provider == .grokBuild && FolderScanner.acceptsGrok(projectURL,projects:true) ? projectURL : nil
                if h.issues.isEmpty, let fingerprint, let saved = history?.index,
                   try FolderScanner.previewMatches(fingerprint,url:url,provider:provider,archive:archive,
                                                    quotaExpiry:saved.quotaExpiry,sample:&sample,bytes:&bytesRead,
                                                    recent:activeRoot==path ? {self.activeLogs=$0}:nil) {
                    // Only Codex and Claude have one complete, fingerprinted root.
                    h = saved.health
                    reused = true
                    continue
                }
                if let fingerprint, let saved = history?.index, let cache = saved.resume {
                    do {
                        try root.scanner.previewSeed(cache,proof:&archiveProof,manifest:fingerprint,ledger:nextBook,url:url,
                            provider:provider,archive:archive,quotaExpiry:saved.quotaExpiry,sample:&sample,bytes:&bytesRead)
                    } catch is CancellationError {throw CancellationError()}
                    catch {root.scanner = FolderScanner(); sample = nil}
                }
                fingerprint = nil
                if force {root.health.overlaps = 0; root.withheld.removeAll(); root.unidentified = false}
                var growthRetries = 0
                for pass in 0..<8 {
                    if provider == .codex {root.scanner.previewGuardianLedger(nextBook)}
                    let cli = provider == .cline && path == Self.clineSessions
                    let scan = try catalog.collecting {
                        if cli {return try root.cline.scan(url,force:force)}
                        return try root.scanner.scan(url,provider:provider,force:force && pass == 0,sessionQuotaAt:provider == .codex ? Date() : nil,
                            archiveStorage:archive,archiveIdentity:try archive.map {try FolderIdentity.read($0)},
                            projectStorage:index,projectIdentity:try index.map {try FolderIdentity.read($0)},
                            includeCompressed:provider == .codex)
                    }
                    bytesRead += scan.bytesRead
                    checked = checked || scan.coverageSkips != nil || scan.report != nil || scan.bytesRead > 0
                    if let quota = scan.sessionQuota,
                       force || quota.date.addingTimeInterval(300) >= (history?.index?.quotaExpiry ?? .distantPast) {
                        sample = sample?.merging(quota) ?? quota
                    }
                    if var report = scan.report {
                        if cli && nextBook.reconcileCline(&report) {inserted=nil; changed=true}
                        let prior = nextBook
                        let delta = try nextBook.mergeReporting(report,from:provider,origin:.folder).change
                        if provider == .claude,nextBook.reconcileClaudeInputs(report,names:catalog) {
                            inserted=nil;changed=true
                        }
                        if inserted != nil {
                            if delta.enriched == 0, delta.withdrawn == 0,
                               let rows = nextBook.previewInsertions(report,provider:provider,since:prior,expected:delta.added) {
                                inserted?.append(contentsOf:rows)
                            } else {inserted = nil}
                        }
                        merged = true
                        changed = changed || delta.changed
                        root.health.skipped = nextBook.healthCounts(provider).skipped
                        // A delta cannot retract an earlier overlap. Retain the
                        // strongest observed batch per root until a full recheck.
                        if provider == .kilo {
                            root.database = scan.databaseSource
                            if scan.databaseSource && !scan.partial {
                                root.withheld.removeAll()
                                root.unidentified = false
                                root.health.overlaps = 0
                            }
                            if let omitted = nextBook.previewKiloOmissions(report), root.withheld.count + omitted.count <= 250_000 {
                                for usage in omitted {root.withheld[usage.id] = usage}
                            } else {root.unidentified = true}
                        }
                        root.health.overlaps = max(root.health.overlaps,nextBook.databaseOverlapCount)
                    } else if let skipped = scan.coverageSkips { root.health.skipped = skipped }
                    root.health.files = scan.matched
                    root.health.uncertain = scan.unverifiedArchives
                    root.health.issues = Set(scan.issues.map(\.rawValue))
                    if scan.indexLimited {root.health.issues.insert("capacity")}
                    if scan.partial && root.health.issues.isEmpty {root.health.issues.insert("inaccessible")}
                    // A log can grow before even the first pread. The scanner
                    // discarded that file's entire batch and kept its old cursor.
                    // Retry discovery immediately, but never spin on a busy log
                    // or mask an independent access error in the same root.
                    if scan.issues.contains(.appending) {
                        guard growthRetries < 3, !scan.indexLimited, !scan.issues.contains(.inaccessible) else {break}
                        growthRetries += 1
                        continue
                    }
                    if scan.bytesRead == 0 || scan.indexLimited ||
                        !(scan.issues.contains(.capacity) || scan.issues.isSuperset(of:[.inaccessible,.ancestry])) {break}
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                root.scanner = FolderScanner()
                root.cline = ClineSessions()
                if provider == .codex {catalog.clearRoles()}
                if provider == .claude {catalog.clearClaudeEvidence()}
                h.issues.insert("inaccessible")
            }
            h.files += root.health.files
            h.skipped += root.health.skipped
            h.uncertain += root.health.uncertain
            h.overlaps += root.health.overlaps
            h.issues.formUnion(root.health.issues)
        }
        if provider == .kilo && h.overlaps > 0 {
            let details: [OverlapDetail]
            if checked || force || !verified || h.issues != previousHealth.issues {
                details = try OverlapDetail.summarize(roots,book:nextBook)
            } else { details = previousHealth.overlapDetails ?? [] }
            let known = details.reduce(0) {$0 + $1.rows}
            if !details.isEmpty {
                h.overlapDetails = details
                h.overlaps = roots.values.contains(where:{$0.unidentified}) ? max(known,h.overlaps) : known
            }
        }
        if !present || h.files == 0 {
            if provider == .codex {catalog.clearRoles()}
            if provider == .claude {catalog.clearClaudeEvidence()}
            sample = nil
            if nextBook.count > 0 { h.issues.insert("retained") }
            else if !present && h.issues.isEmpty { h.issues.insert("absent") }
        }
        if provider == .codex && !reused {
            h.archiveTimeKeys=previousHealth.archiveTimeKeys
            // An incomplete pass cannot establish that a previously pending
            // archive was recovered. Keep its evidence until a stable recheck.
            if !h.issues.contains("appending"),
                checked || !verified || force || h.files != previousHealth.files || h.issues != previousHealth.issues ||
                h.uncertain != previousHealth.uncertain {
                if present, h.issues.isDisjoint(with:["inaccessible","capacity","unfinished","excluded"]),
                   let visible=try roots.values.first?.scanner.previewCodexSessions() {
                    // On an ordinary append, already-visible sessions cannot
                    // change how much history is retained without a source.
                    if visible == visibleSessions, let inserted,
                       inserted.allSatisfy({visible.contains($0.session)}), let prior=previousHealth.retained {
                        h.retained=prior
                    } else {
                        h.retained=try RetainedHistory(nextBook,visible:visible)
                    }
                    visibleSessions=visible
                } else {visibleSessions=nil}
                if present, roots.count==1, let scanner=roots.values.first?.scanner {
                    if h.skipped > 0 || h.uncertain > 0 || !h.issues.isEmpty {
                        let review=scanner.previewArchiveReview(skipped:h.skipped,uncertain:h.uncertain)
                        h.archiveWarnings=review.span
                        if !review.details.isEmpty {h.archiveDiagnostics=review.details}
                    }
                    let keys=try scanner.previewSpawnKeys(in:nextBook)
                    if !keys.isEmpty {h.archiveTimeKeys=(h.archiveTimeKeys ?? []).union(keys)}
                }
                let pending = try present ? roots.values.first?.scanner.previewPending(in:nextBook) : nil
                try h.reconcile(pending,prior:previousHealth,ledger:nextBook,now:now)
            } else {
                if !h.issues.contains("appending") {
                    h.retained=previousHealth.retained
                    h.archiveWarnings=previousHealth.archiveWarnings
                    h.archiveDiagnostics=previousHealth.archiveDiagnostics
                }
                h.pendingFiles = previousHealth.pendingFiles
                h.pendingRows = previousHealth.pendingRows
                h.pendingTokens = previousHealth.pendingTokens
                h.gap = previousHealth.gap
            }
        }
        try Task.checkCancellation()
        if let history, merged || !verified || bytesRead > 0 || force || history.index?.health != h {
            var stamp = fingerprint
            if stamp == nil, provider == .codex || provider == .claude {
                stamp = roots.values.first?.scanner.previewFingerprint
            }
            if !present || !h.issues.isDisjoint(with:["capacity","inaccessible","unfinished","retained","appending"]) {stamp = nil}
            var resume:PreviewResume?
            if reused {resume = history.index?.resume}
            else if provider == .codex, verified, !force, stamp != nil {
                // Skip both image construction and its base64 JSON embedding.
                // A crash here leaves a current display index without a seed.
                let tick = ProcessInfo.processInfo.systemUptime
                let deadline = resumeDeadline ?? (tick + 120)
                resumeDeadline = deadline
                resumeDue = min(tick + 15,deadline)
            } else {
                resumeDue = nil
                if let stamp,let scanner = roots.values.first?.scanner {
                    resumeDeadline = nil
                    do {resume = try scanner.previewResume(manifest:stamp,ledger:nextBook,proof:&archiveProof)}
                    catch is CancellationError {throw CancellationError()}
                    catch {resume = nil}
                }
            }
            try history.commit(nextBook,merged:merged,names:catalog,health:h,fingerprint:stamp,
                               quotaExpiry:sample?.report?.fileDate?.addingTimeInterval(300),resume:resume)
        }
        if labelRevision != catalog.revision || catalog.callsChanged(in:book) {inserted = nil; changed = true}
        catalog.finishCalls()
        if h.archiveTimeKeys != previousHealth.archiveTimeKeys {inserted=nil;changed=true}
        changed = changed || h.archiveDiagnostics != previousHealth.archiveDiagnostics ||
            h.archiveWarnings != previousHealth.archiveWarnings || h.retained != previousHealth.retained ||
            h.overlapDetails != previousHealth.overlapDetails || h.gap != previousHealth.gap || h.pendingFiles != previousHealth.pendingFiles
        previousHealth = h
        book = nextBook
        verified = true
        if let path=activeRoot,present,!reused {
            activeLogs=roots[path]?.scanner.previewRecentLogs(in:home.appendingPathComponent(path)) ?? []
        }
        let titles = present && h.files>0 && !h.issues.contains("inaccessible") ?
            try catalog.sessionTitles(provider,home:home) : [:]
        try Task.checkCancellation()
        if titles != cached?.sessionNames.titles {changed=true}
        let issues = h.issues.sorted()
        if let old = cached, !changed, old.issues == issues, old.files == h.files, old.skipped == h.skipped,
           old.quota?.date == sample?.date, old.quota?.report?.windows == sample?.report?.windows,
           old.pendingTokens == h.pendingTokens, old.pendingRows == h.pendingRows, old.uncertain == h.uncertain, old.overlaps == h.overlaps, old.conflicts == book.conflictedCount {
            return (old,false)
        }
        var reading = render(h,now:now,inserted:inserted)
        reading.sessionNames=SessionNames(titles,permit:turnPermit)
        if history != nil && reading.unavailable {reading.restoredWrite=book.updated}
        cached = reading
        lastDay = day
        lastZone = cal.timeZone.identifier
        return (reading,true)
    }

    private func render(_ h:Health,now:Date,inserted:[Entry]? = nil) -> Reading {
        let cal = calendar, day = cal.startOfDay(for:now)
        let tomorrow = cal.date(byAdding:.day,value:1,to:day)!
        var r = Reading(tool:provider.rawValue)
        r.issues = h.issues.sorted()
        r.files = h.files
        r.retainedRows = h.retained?.rows ?? 0
        r.retainedTokens = h.retained?.tokens ?? 0
        r.retainedSessions = h.retained?.sessions ?? 0
        r.pendingFiles = h.pendingFiles
        r.pendingRows = h.pendingRows
        r.pendingTokens = h.pendingTokens
        r.pendingFrom = h.gap?.from
        r.pendingThrough = h.gap?.through
        r.recoveredRows = h.gap?.rows ?? 0
        r.recoveredTokens = h.gap?.tokens ?? 0
        r.recoveredAt = h.gap?.at
        r.recoveryUnverified = h.gap?.unverified == true
        r.uncertain = h.uncertain
        r.archiveWarnings = h.archiveWarnings
        r.archiveDiagnostics = h.archiveDiagnostics ?? []
        r.skipped = h.skipped
        r.overlaps = h.overlaps
        r.overlapDetails = h.overlapDetails ?? []
        r.conflicts = book.conflictedCount
        r.quota = sample
        // A reader has one provider. Do not share across source changes or
        // unbounded distinct labels. The cache lives only for this projection.
        var labels = [LabelKey:MeasureRow.Labels]()
        func include(_ entry:Entry) {
            let key=LabelKey(entry)
            let label:MeasureRow.Labels
            if let shared=labels[key] {label=shared}
            else {
                label=MeasureRow.Labels(entry,catalog)
                if labels.count<65536 {labels[key]=label}
            }
            let row=MeasureRow(entry,labels:label,archiveTime:h.archiveTimeKeys?.contains(entry.id)==true,
                               primaryCall:catalog.primaryCall(entry),agent:catalog.agentRole(entry),
                               billingRoute:catalog.billingRoute(entry),claude:catalog.claudeEvidence(entry),
                               turn:turnPermit == nil ? nil:catalog.turnEvidence(entry),permit:turnPermit)
            r.rows.append(row)
            r.total += row.total
            if row.date >= day && row.date < tomorrow { r.today += row.total }
            if !row.missing.intersection([.input,.read,.output]).isEmpty { r.incomplete += 1 }
            r.latest = max(r.latest ?? .distantPast,row.date)
        }
        if let inserted, let old = cached, old.events + inserted.count == book.count {
            r.rows = old.rows
            r.total = old.total
            r.today = old.today
            r.latest = old.latest
            r.incomplete = old.incomplete
            if inserted.isEmpty {r.revision = old.revision}
            else {
                r.appendedTo = old.revision
                r.rows.reserveCapacity(book.count)
                for entry in inserted {include(entry)}
            }
        } else {
            r.rows.reserveCapacity(book.count)
            for entry in book.previewRows {include(entry)}
        }
        return r
    }
}

extension Snapshot {
    // An unchanged ledger can have a different previous-period comparison.
    // Match QueryKey's minute granularity and share the immutable day buckets.
    func afterIdleCheck(at time:Date) -> Snapshot? {
        guard !calendar.isDate(captured,equalTo:time,toGranularity:.minute) ||
              futureRowCount(at:time) != futureRowCount else {return nil}
        return Snapshot(readings,now:time,previous:self)
    }
}

final class Feed {
    private let readers:[Reader]
    private let paused:Set<String>
    private var refreshed = false
    private var previous:Snapshot?

    private func pausedReading(_ reader:Reader) -> Reading? {
        guard paused.contains(reader.provider.rawValue) else {return nil}
        return Reading(tool:reader.provider.rawValue,issues:["paused"])
    }
    var bytesRead:Int { readers.reduce(0) { $0 + $1.bytesRead } }
    init(home:URL = FileManager.default.homeDirectoryForCurrentUser, storage:URL? = nil, paused:Set<String> = []) {
        self.paused = paused
        readers = Provider.quickConnections.map { Reader($0,home:home,storage:storage) }
    }

    func restore(now:Date = Date()) throws -> Snapshot? {
        var readings = [Reading]()
        for reader in readers {
            try Task.checkCancellation()
            if let reading = pausedReading(reader) { readings.append(reading); continue }
            do { readings.append(try reader.restore(now:now)) }
            catch { readings.append(reader.failed(error)) }
        }
        guard readings.contains(where:{$0.events > 0 || $0.pendingRows > 0}) else {return nil}
        previous = Snapshot(readings,now:now)
        return previous
    }

    func refresh(now:Date = Date(),force:Bool = false) throws -> Snapshot? {
        var readings = [Reading](), changed = false
        for reader in readers {
            try Task.checkCancellation()
            if let reading = pausedReading(reader) { readings.append(reading); continue }
            do {
                let result = try autoreleasepool { try reader.read(now:now,force:force) }
                reader.checkpointIfDue()
                readings.append(result.reading)
                changed = changed || result.changed
            } catch is CancellationError {throw CancellationError()}
            catch {
                // Do not stop other tools, publish uncommitted data or overwrite
                // an unreadable store. The next pass opens the same vault again.
                readings.append(reader.failed(error))
                changed = true
            }
        }
        let publish = changed || force || !refreshed
        refreshed = true
        if !publish {
            guard readings.contains(where:{!$0.unavailable}),
                  let next = previous?.afterIdleCheck(at:now) else {return nil}
            previous = next
            return next
        }
        previous = Snapshot(readings,now:now,previous:previous)
        return previous
    }
}
