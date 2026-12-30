"""Observe file growth, verified calls and optional turns in the private build only."""
import sys
from pathlib import Path

engine = Path(sys.argv[1]).resolve(strict=True)
if not engine.name.startswith("engine.") or engine.parent == Path(__file__).resolve().parent:
    raise SystemExit("Expected an isolated staging directory")

changes = {
    # Mac history already carries a canonical, size-checked ledger for each tool.
    # Share the native validation and reconciliation, without encoding a second
    # standalone backup (whose public 32 MiB format limit remains unchanged).
    "Backup.swift": [
        ("        let dates = [source.updated] + source.health.values.flatMap { [$0.earliest, $0.latest, $0.lastSuccess] }",
         """        try source.validateRestoreSource()
        return (source, Date(timeIntervalSince1970: Double(seconds)), version)
    }

    public func validateRestoreSource() throws {
        let source = self
        let dates = [source.updated] + source.health.values.flatMap { [$0.earliest, $0.latest, $0.lastSuccess] }"""),
        ("""        else { throw LocalError.invalid }
        return (source, Date(timeIntervalSince1970: Double(seconds)), version)
    }

    public func restoring(_ data: Data, policies:""",
         """        else { throw LocalError.invalid }
    }

    public func restoring(_ data: Data, policies:"""),
        ("        let (source, created, version) = try Self.unpack(data)",
         """        let (source, created, version) = try Self.unpack(data)
        let merge = try mergeHistory(source, policies: policies)
        return RestorePreview(ledger: merge.ledger, added: merge.added, skipped: merge.skipped,
                              conflicts: merge.conflicts, projectSkipped: merge.projectSkipped,
                              created: created, version: version)
    }

    public func restoringHistory(_ source: Ledger) throws -> (ledger: Ledger, added: Int, skipped: Int, conflicts: Int, projectSkipped: Int, unresolved: Int) {
        guard !demo, !source.demo else { throw LocalError.demo }
        guard !isWindow, !source.isWindow else { throw LocalError.notPermitted }
        try source.validateRestoreSource()
        return try mergeHistory(source, policies: [:], separateMarkers: true)
    }

    private func mergeHistory(_ source: Ledger, policies: [Provider: CollectionPolicy], separateMarkers: Bool = false) throws -> (ledger: Ledger, added: Int, skipped: Int, conflicts: Int, projectSkipped: Int, unresolved: Int) {"""),
        ("""        for (key, provider) in source.disputes {
            let policy = policies[provider] ?? CollectionPolicy()
            if blocked.contains(key) || policy.paused || !policy.gaps.isEmpty || issues[key] == provider {
                skipped += 1
            } else {
                conflicts += 1""",
         """        // The Mac archive counts measured rows only. Report standalone
        // dispute markers separately, while still flagging a collision with
        // a real local event. The underlying reconciliation stays the same.
        var unresolved = 0
        for (key, provider) in source.disputes {
            let marker = separateMarkers && facts[key] == nil
            if marker { unresolved += 1 }
            let policy = policies[provider] ?? CollectionPolicy()
            if blocked.contains(key) || policy.paused || !policy.gaps.isEmpty || issues[key] == provider {
                if !marker { skipped += 1 }
            } else {
                if !marker { conflicts += 1 }"""),
        ("        return RestorePreview(ledger: result, added: added, skipped: skipped, conflicts: conflicts, projectSkipped: projectSkipped, created: created, version: version)",
         "        return (result, added, skipped, conflicts, projectSkipped, unresolved)"),
    ],
    "ImportOpenCode.swift": [
        ('model: message.field("modelID") ?? message.field("model"))',
         '''model: message.field("modelID") ?? message.field("model"),
            billingEndpoints:(PreviewRoute.endpoint(message["providerID"]),PreviewRoute.endpoint(message.object("model")?["providerID"])))'''),
    ],
    "Importer.swift": [
        # Exact service-tier IDs reviewed in CodeBurn's pinned snapshot. Keep
        # these stable for vault reopens even when a rate later disappears.
        ("    static let knownModels: Set<String> = [",
         """    static let knownModels: Set<String> = [
        "claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5", "claude-opus-5-5",
        "gemini-2.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.1-flash-lite-preview",
        "gemini-3.1-pro-preview-customtools", "gemini-3.5-flash-lite", "gemini-3.6-flash",
        "gemini-3.7-flash", "gemini-3.8-flash", "gemini-4-argon", "gemini-4-carbon", "gemini-4-hydrogen",
        "gemini-4-neon", "gpt-4.1-2025-04-14", "gpt-4.1-mini-2025-04-14", "gpt-4.1-nano",
        "gpt-4.1-nano-2025-04-14", "gpt-4o-2024-05-13", "gpt-4o-2024-08-06", "gpt-4o-2024-11-20",
        "gpt-4o-mini-2024-07-18", "gpt-5-2025-08-07", "gpt-5-mini-2025-08-07", "gpt-5-nano-2025-08-07",
        "gpt-5.1-2025-11-13", "gpt-5.2-2025-12-11", "gpt-5.4-2026-03-05", "gpt-5.4-mini-2026-03-17",
        "gpt-5.4-nano", "gpt-5.4-nano-2026-03-17", "gpt-5.5-2026-04-23", "gpt-5.6-luna", "gpt-5.6-terra",
        "gpt-6-astra", "gpt-6-luna", "gpt-6-sol", "gpt-6.1-sol", "gpt-6.2-astra", "o3", "o3-2025-04-16",
        "grok-4.3", "grok-4.5", "grok-4.6", "grok-build-0.1",
        "o4-mini", "o4-mini-2025-04-16",
"""),
        ("                      parallelCodex: Bool = false) -> Usage? {",
         """                      parallelCodex: Bool = false, billingEndpoints:(String?,String?) = (nil,nil), billingModel:String? = nil,
                      pricing:PreviewPricing? = nil) -> Usage? {"""),
        ("                return final\n            }\n        }\n        let sameResponse",
         """                var completed=final
                completed.pricing=PreviewPricing.merge(prefix.pricing,final.pricing)
                return completed
            }
        }
        let sameResponse"""),
        ("        row.claudeCompletion = old.claudeCompletion || new.claudeCompletion",
         """        row.pricing = old.date == new.date ? PreviewPricing.merge(old.pricing,new.pricing) : old.pricing
        row.claudeCompletion = old.claudeCompletion || new.claudeCompletion"""),
        ("    var signals = ImportTurnSignals()", """    var signals = ImportTurnSignals()
    var previewTurns:TurnCursor?
    var previewRoles:CodexRoleFile?
    var previewClaude:ClaudeContextEvidence?"""),
        ("        row.responseLabel = responseLabel",
         """        DisplayNames.active?.observeCall(row, provider:provider, key:key, response:responseID != nil)
        DisplayNames.active?.observeRoute(row,provider:provider,model:billingModel ?? model,endpoints:billingEndpoints,completed:claudeCompletion)
        row.pricing = pricing
        row.responseLabel = responseLabel"""),
        ("        row.claudeCompletion = claudeCompletion",
         """        row.claudeCompletion = claudeCompletion
        let observedProvider=provider
        previewTurns?.link(row,provider:observedProvider,key:key)"""),
    ],
    "ImportConversations.swift": [
        ("let row = try batch.add(counts, date: confirmedDate ?? date,",
         "let row = batch.add(counts, date: confirmedDate ?? date,"),
        ("claudeCompletion:confirmedDate != nil)",
         "claudeCompletion:confirmedDate != nil,\n                              pricing:PreviewPricing.claude(u,written:counts.written))"),
        ("let row = try batch.add(Self.claudeCounts(iteration),",
         "let advisorCounts = try Self.claudeCounts(iteration)\n                    let row = batch.add(advisorCounts,"),
        ("            batch.advanceClaudeTurn(line)",
         """            let previousPrompt=batch.claudeTurn?.key
            batch.advanceClaudeTurn(line)
            let prompt=batch.claudeTurn
            batch.previewTurns?.claude(line,prompt:prompt,previous:previousPrompt,captureTitle:DisplayNames.active?.turnIndex?.capturesTitles==true)"""),
        ("                if stop == nil, let row, output == 0, prefix == nil, batch.pendingClaude.count < 64 {",
         """                batch.previewClaude?.observe(row,sidechain:line["isSidechain"],usage:u)
                if stop == nil, let row, output == 0, prefix == nil, batch.pendingClaude.count < 64 {"""),
        ('                                  session: session, project: project, model: iteration.field("model"))',
         """                                  session: session, project: project, model: iteration.field("model"),
                                  pricing:PreviewPricing.claude(iteration,written:advisorCounts.written))
                    let owner=batch.hash(["event",id])
                    batch.previewClaude?.observe(row,sidechain:line["isSidechain"],usage:iteration,advisorOwner:owner)"""),
    ],
    "ImportBatch.swift": [
        ("struct CodexHeader {", "struct CodexHeader {\n    let previewScoped:Bool"),
        ("        hasExplicitID = meta.field(\"id\") != nil",
         """        hasExplicitID = meta.field("id") != nil
        previewScoped = CodexRoleFile.validHeader(id,meta,line)"""),
    ],
    "ImportCodex.swift": [
        ("        explicitID = header.hasExplicitID",
         "        explicitID = header.hasExplicitID\n        previewScoped = header.previewScoped"),
        ("    var baselineMissing = false {\n        didSet { if baselineMissing { active = nil } }",
         """    // Per file, including incremental reads. A skipped line may have changed the tier.
    private let previewScoped:Bool
    private var previewTier:(at:Date,pricing:PreviewPricing)?
    private func ownsTier(_ p:ImportObject)->Bool {
        acceptsNotices && previewScoped && ["session_id","thread_id"].allSatisfy { key in
            p[key] == nil || p.field(key)?.utf8.elementsEqual(session.utf8) == true
        }
    }
    var baselineMissing = false {
        didSet { if baselineMissing { active = nil; previewTier = nil } }"""),
        ("        active?.output?.breakInputPair()",
         """        active?.output?.breakInputPair()
        if type == "event_msg", payload.field("type") == "thread_settings_applied" {
            previewTier=nil
            if ownsTier(payload),let settings=payload.object("thread_settings"),
               consistentScope(payload,within:line,settings),
               (try? line.checkMeasured()) != nil,(try? payload.checkMeasured()) != nil,
               (try? settings.checkMeasured()) != nil,
               let at=try? ImportBatch.timestamp(line.required("timestamp")),
               !batch.excludes(at,cumulative:false,created:nil),
               let pricing=PreviewPricing.codex(settings.field("service_tier")) {
                previewTier=(at,pricing)
            }
        }"""),
        ("                                   replayOwner: replayOwner),",
         """                                   replayOwner: replayOwner,
                                   pricing: consistent && ownsTier(payload) && replayOwner == nil
                                       ? previewTier.flatMap { $0.at <= date ? $0.pricing:nil }:nil),"""),
        ('''            let consistent = consistentScope(payload,within:line)
            if explicitID, replayOwner == nil''',
         '''            let consistent = consistentScope(payload,within:line)
            if batch.previewRoles != nil, replayOwner == nil, !batch.excludes(date,cumulative:false,created:nil) {
                let info=payload.object("info") ?? [:]
                let scoped=consistent && consistentScope(payload,within:info,info.object("last_token_usage") ?? [:],info.object("total_token_usage") ?? [:])
                batch.previewRoles?.observe(id,at:date,total:value.total,session:session,envelope:envelope,verifiedRoot:verifiedRoot,
                                            response:response,consistent:scoped,line:line,p:payload)
            }
            if explicitID, replayOwner == nil'''),
        ('''        if type == "response_item" || (type == "event_msg" && payload.field("type") == "item_completed") {''',
         '''        if batch.previewTurns != nil {
            let info=payload.object("info") ?? [:]
            let local = verifiedRoot == nil && spawnParent == nil && !titleSource && !reviewSource &&
                consistentScope(payload,within:line,info,info.object("last_token_usage") ?? [:],info.object("total_token_usage") ?? [:]) &&
                ["session_id","thread_id"].allSatisfy { key in
                    payload[key] == nil || payload.field(key)?.utf8.elementsEqual(session.utf8) == true
                }
            batch.previewTurns?.codex(line,payload,owned:local,baseline:!baselineMissing,mainThread:acceptsNotices)
        }
        if type == "response_item" || (type == "event_msg" && payload.field("type") == "item_completed") {'''),
    ],
    "FolderScanner.swift": [
        ("    private var previous = FolderState()",
         "    private var previous = FolderState()\n    private var previewPartial: [FolderFile]?"),
        # A plain Codex rollout has a resumable parser. Bound work per pass,
        # not the lifetime of that conversation. Never checkpoint inside a
        # record, or make a partial parent available to a fork.
        ("        guard size <= 256 * 1024 * 1024 else { throw LocalError.tooLarge }",
         """        guard size <= Self.bodySlice || (provider == .codex && !file.compressed) else {
            throw LocalError.tooLarge
        }"""),
        ("    private func prepare(_ file: FolderFile, _ provider: Provider, _ reader: FolderReader) throws -> Progress {",
         """    private static let bodySlice = 256 * 1024 * 1024
    private func prepare(_ file: FolderFile, _ provider: Provider, _ reader: FolderReader) throws -> Progress {"""),
        ("                let end = try reader.lines(fd, from: cursor.offset, to: size, compressed: file.compressed,",
         """                let stop = cursor.offset + min(Self.bodySlice, size - cursor.offset)
                let end = try reader.lines(fd, from: cursor.offset, to: stop, compressed: file.compressed,"""),
        ("                cursor.offset = end\n                cursor.claudeTurn = batch.claudeTurn",
         """                if stop < size && !cursor.stopped {
                    guard end > cursor.offset else {throw LocalError.tooLarge}
                    cursor.consumed = false
                }
                cursor.offset = end
                cursor.claudeTurn = batch.claudeTurn"""),
        ("                        if !end.verified { verified = false }",
         """                        if !end.consumed {
                            // Transient pass limit, not a permanent parser error.
                            retry = true
                            reader.issues.insert(.capacity)
                        }
                        if !end.verified { verified = false }"""),
        ("    var claudeTurn: PromptTurn?", """    var claudeTurn: PromptTurn?
    var capturedTurns:TurnCheckpoint?
    var capturedRoles:CodexRoleFile?
    var capturedClaude:ClaudeContextEvidence?"""),
        ("                        cursor.header = header",
         """                        cursor.header = header
                        if DisplayNames.active != nil {cursor.capturedRoles=CodexRoleFile(header,line)}"""),
        ("                guard copies.allSatisfy({ next[$0.path]?.header?.accepts(root: root) == true }) else {",
         """                guard copies.allSatisfy({ next[$0.path]?.header?.accepts(root: root) == true }) else {
                    for file in copies {next[file.path]?.capturedRoles?.verifiedParent=false}"""),
        ("                    cursor.indexed = family != nil",
         """                    cursor.indexed = family != nil
                    cursor.capturedRoles?.verifiedParent = root != nil"""),
        ("                cursor.claudeTurn = previous.claudeTurn",
         """                cursor.claudeTurn = previous.claudeTurn
                cursor.capturedTurns = previous.capturedTurns
                cursor.capturedRoles=previous.capturedRoles
                cursor.capturedClaude=previous.capturedClaude"""),
        ("                        cursor.rollout = nil",
         "                        cursor.rollout = nil\n                        cursor.capturedTurns = nil\n                        cursor.capturedRoles?.claims.removeAll()"),
        ("                var parallel = CodexParallelHistory()",
         """                batch.previewRoles=cursor.capturedRoles
                if provider == .claude, DisplayNames.active != nil {
                    batch.previewClaude=cursor.capturedClaude ?? ClaudeContextEvidence()
                }
                let turns=DisplayNames.active?.turnIndex
                if turns?.allowed()==true {batch.previewTurns=cursor.capturedTurns?.state ?? TurnCursor()}
                var parallel = CodexParallelHistory()"""),
        ("                    try autoreleasepool {\n                        do {\n                            guard let data else {",
         """                    try autoreleasepool {
                        if batch.previewTurns != nil && turns?.allowed() != true {batch.previewTurns=nil}
                        let before=batch.skipped
                        defer {
                            let skipped=batch.skipped != before
                            batch.previewTurns?.endLine(skipped:skipped)
                        }
                        do {
                            guard let data else {"""),
        ("                cursor.claudeTurn = batch.claudeTurn",
         """                cursor.claudeTurn = batch.claudeTurn
                cursor.capturedTurns = batch.previewTurns.map(TurnCheckpoint.init)
                cursor.capturedRoles=batch.previewRoles
                cursor.capturedClaude=batch.previewClaude"""),
        ("        previous = state\n        return FolderScan(report: report, sessionQuota:",
         """        previous = state
        previewPartial=previewPartialLogs(reader)
        if provider == .claude {
            DisplayNames.active?.updateClaudeEvidence(state.progress.compactMap { $0.capturedClaude })
        }
        if provider == .codex {
            DisplayNames.active?.updateRoles(state.progress.compactMap { cursor in
                guard var evidence=cursor.capturedRoles else {return nil}
                // Retain a contradictory header as an explicit unknown.
                // A cached worker loses proof if its ancestor disappears,
                // even when the worker file itself was never reopened.
                if cursor.stopped || (cursor.header?.spawnParent != nil && (!cursor.indexed || !evidence.verifiedParent)) {
                    evidence.origin = .unknown
                }
                return evidence
            })
        }
        if let index=DisplayNames.active?.turnIndex,index.allowed() {
            index.update(state.progress.compactMap { $0.capturedTurns })
        }
        return FolderScan(report: report, sessionQuota:"""),
    ],
    "Contract.swift": [
        ("    var parallelCodex = false","    var parallelCodex = false\n    var pricing:PreviewPricing?"),
        ("case ancestry, unfinished, invalid, conflict, capacity, inaccessible, excluded, missingCache, overlap",
         "case ancestry, unfinished, invalid, conflict, capacity, inaccessible, excluded, missingCache, overlap, appending"),
    ],
    "Ledger.swift": [
        ("    public internal(set) var cacheRefined = false",
         "    public internal(set) var cacheRefined = false\n    var pricing:PreviewPricing?"),
        ("            guard entry.valid else { throw LocalError.invalid }\n            if let prior = next[id] {",
         """            entry.pricing=usage.pricing
            guard entry.valid else { throw LocalError.invalid }
            if let prior = next[id] {"""),
        ("                    entry.cacheRefined = prior.cacheRefined",
         """                    entry.cacheRefined = prior.cacheRefined
                    entry.pricing = PreviewPricing.merge(prior.pricing,entry.pricing)"""),
        ("                enriched.intakeTiming = prior.intakeTiming",
         """                enriched.pricing = prior.date == entry.date ? PreviewPricing.merge(prior.pricing,entry.pricing) : prior.pricing
                enriched.intakeTiming = prior.intakeTiming"""),
        ("if prior != enriched { next[id] = enriched }",
         "if prior != enriched || prior.pricing != enriched.pricing { next[id] = enriched }"),
        ("else if let original = facts[row.id], row != original {",
         "else if let original = facts[row.id], row != original || row.pricing != original.pricing {"),
    ],
    "LocalVault.swift": [
        ("        let i: IntakeTiming?", "        let i: IntakeTiming?\n        let q: PreviewPricing?"),
        ("            r = row.cacheRefined ? true : nil",
         "            r = row.cacheRefined ? true : nil\n            q = row.pricing"),
        ("            return Entry(id: id, provider: p, scope: a, project: j, session: s, date: d,",
         "            var row = Entry(id: id, provider: p, scope: a, project: j, session: s, date: d,"),
        ("                  intakeTiming:i ?? .unknown,cacheRefined:r ?? false)",
         """                  intakeTiming:i ?? .unknown,cacheRefined:r ?? false)
            if let q,q.valid(for:row) {row.pricing=q}
            return row"""),
        ("prior.cacheRefined == row.cacheRefined { continue }",
         "prior.cacheRefined == row.cacheRefined, prior.pricing == row.pricing { continue }"),
    ],
    "FolderScannerIO.swift": [
        ("    private(set) var files: [FolderFile] = []",
         "    private(set) var files: [FolderFile] = []\n    private(set) var previewGrowing = PreviewRecentLogs()"),
        ("    func note(_ error: Error) {\n        switch error {",
         "    func note(_ error: Error) {\n        switch error {\n        case is PreviewFileGrowth: issues.insert(.appending)"),
        ("""            guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1,
                  FolderFile.Stamp(s) == file.stamp else { throw LocalError.invalid }""",
         """            guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1 else {
                throw LocalError.invalid
            }
            let current = FolderFile.Stamp(s)
            guard current != file.stamp else {return}
            // Never accept a changed prefix. Only a still-readable, growing log at
            // the original identity is eligible for a bounded retry by the caller.
            guard file.path.hasSuffix(".jsonl"), current.device == file.stamp.device,
                  current.inode == file.stamp.inode, current.size > file.stamp.size else {
                throw LocalError.invalid
            }
            let check = openat(root, file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard check >= 0 else { throw LocalError.notPermitted }
            defer { close(check) }
            var pathInfo = stat()
            guard fstat(check, &pathInfo) == 0, (pathInfo.st_mode & S_IFMT) == S_IFREG,
                  pathInfo.st_nlink == 1, pathInfo.st_dev == current.device,
                  pathInfo.st_ino == current.inode, pathInfo.st_size >= current.size else {
                throw LocalError.invalid
            }
            // This file may not yet have a committed cursor. Only preserve
            // the original discovery stamp for the event registration check.
            // Archive reads use a separate reader and never join this list.
            previewGrowing.consider(file)
            throw PreviewFileGrowth()"""),
    ]
}

staged = {}
for filename, replacements in changes.items():
    path = engine / filename
    if path.is_symlink() or path.stat().st_nlink != 1:
        raise SystemExit("Build input must be a private file")
    source = path.read_text()
    for marker, replacement in replacements:
        if source.count(marker) != 1:
            raise SystemExit(f"Expected exactly one {filename} anchor for {marker[:50]}")
        source = source.replace(marker, replacement)
    if filename == "FolderScannerIO.swift":
        source += "\nstruct PreviewFileGrowth: Error {}\n"
    staged[path] = source
for path, text in staged.items():
    path.write_text(text)
