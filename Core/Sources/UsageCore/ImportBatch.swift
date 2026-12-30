import Foundation

extension Importer {
    public static func parseBatch(_ inputs: [Data], provider: Provider,
                                  policy: CollectionPolicy = CollectionPolicy(), taskIDs: [String] = []) throws -> ParseReport {
        guard !policy.paused else { throw LocalError.notPermitted }
        guard !inputs.isEmpty else { throw ImportIssue.invalid }
        if provider.usesClineTasks {
            return try clineTasks(inputs, provider: provider, policy: policy, taskIDs: taskIDs)
        }
        guard taskIDs.isEmpty else { throw ImportIssue.invalid }
        if provider.usesPiSessions { return try piSessions(inputs, provider: provider, policy: policy, paths: []) }
        if inputs.count == 1 { return try parse(inputs[0], provider: provider, policy: policy) }
        if provider == .codex { return try codexFamily(inputs, policy: policy) }
        if provider == .opencode { return try openCodeMessages(inputs, policy: policy) }
        if provider.usesPromptTurns {
            var batch = ImportBatch(provider:provider,policy:policy)
            var disputed = Set<String>()
            for bytes in inputs {
                let file = try parse(bytes,provider:provider,policy:policy)
                batch.includePromptFile(file)
                disputed.formUnion(file.conflicts)
            }
            return try batch.finish(excluding:disputed)
        }
        var merged = ParseReport()
        for bytes in inputs {
            let report = try parse(bytes, provider: provider, policy: policy)
            merged.rows += report.rows
            merged.conflicts += report.conflicts
            merged.issues.formUnion(report.issues)
            merged.skipped += report.skipped
            merged.duplicates += report.duplicates
        }
        return merged
    }

    private static func codexFamily(_ inputs: [Data], policy: CollectionPolicy) throws -> ParseReport {
        var batch = ImportBatch(provider: .codex, policy: policy)
        var files: [String: [CodexFile]] = [:]
        for data in inputs {
            do {
                let file = try autoreleasepool { try CodexFile(data) }
                files[file.id, default: []].append(file)
            } catch { batch.skipped += 1 }
        }

        // Process copies of a thread together. Only verified ancestors unlock
        // descendants. Missing parents and cycles never enter the ready set.
        var roots: [String: String] = [:]
        let parents = Set(files.values.compactMap { $0.first?.parent })
        var chains: [String: Set<String>] = [:]
        for _ in 0..<32 where !files.isEmpty {
            let ready = files.compactMap { id, copies -> String? in
                let parent = copies.first?.parent
                guard copies.allSatisfy({ $0.parent == parent }) else { return nil }
                if let parent, roots[parent] == nil ||
                    chains[parent]?.isDisjoint(with: batch.disputedOwners) != true { return nil }
                return id
            }.sorted()
            if ready.isEmpty { break }
            for id in ready {
                guard let copies = files.removeValue(forKey: id) else { continue }
                let parent = copies.first?.parent
                let root = parent.flatMap { roots[$0] }
                batch.ancestors = parent.flatMap { chains[$0] } ?? []
                guard copies.allSatisfy({ $0.header.accepts(root: root) }) else {
                    batch.skip(.ancestry, count: copies.count)
                    continue
                }
                let created = copies.first?.header.created
                let consistent = copies.allSatisfy { $0.header.created == created }
                var verified = true
                for file in copies {
                    if !file.collect(into: &batch, root: root, created: consistent ? created : nil) { verified = false }
                }
                if verified && parents.contains(id) {
                    roots[id] = root ?? id
                    chains[id] = batch.ancestors.union([batch.sessionAlias(id)])
                }
            }
        }
        if !files.isEmpty { batch.skip(.ancestry, count: files.values.reduce(0) { $0 + $1.count }) }
        return try batch.finish()
    }
}

struct CodexHeader {
    let id: String
    let parent: String?
    let spawnParent: String?
    let envelope: String?
    let inheritsContext: Bool
    let archiveSubagent: Bool
    let hasExplicitID, titleSource, reviewSource: Bool
    let acceptsNotices, acceptsOutputs: Bool

    // Spawned threads may share a session_id with the root but own an
    // independent id. Verify the envelope against the resolved graph.
    func accepts(root: String?) -> Bool {
        guard let envelope else { return true }
        return root?.utf8.elementsEqual(envelope.utf8) == true
    }
    let project: String?
    let created: Date?

    init(_ line: ImportObject, compressed: Bool = false) throws {
        guard line.field("type") == "session_meta", let meta = line.object("payload"),
              let id = meta.field("id") ?? meta.field("session_id") else { throw ImportIssue.invalid }
        // A malformed parent marker must never turn inherited records into a
        // fresh root. Apply this check to single files and family scans alike.
        for key in ["id", "session_id"] where meta[key] != nil && !(meta[key] is NSNull) {
            guard meta.field(key) != nil else { throw ImportIssue.invalid }
        }
        let subagent = meta.object("source")?.object("subagent")
        let spawn = subagent?.object("thread_spawn")
        if let marker = subagent?["thread_spawn"], !(marker is NSNull),
           spawn?.field("parent_thread_id") == nil { throw ImportIssue.invalid }
        var parents: Set<String> = []
        for ref in [meta["forked_from_id"], meta["parent_thread_id"], spawn?["parent_thread_id"]] {
            guard let ref, !(ref is NSNull) else { continue }
            guard let value = ref as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ImportIssue.invalid }
            parents.insert(value)
        }
        guard parents.count <= 1 else { throw ImportIssue.invalid }
        // A permission reviewer is a separate accounting thread. It can be
        // reused, so never attach its whole history to a single task turn.
        let source = meta.object("source")
        let guardian = source?.count == 1 && (source?.field("internal") == "guardian" ||
            (subagent?.count == 1 && subagent?.field("other") == "guardian"))
        // Older archives have an explicit, distinct subagent identity and a
        // history ordinal, but no response IDs. Never treat these headers as
        // modern review evidence or accept them in a standalone import.
        if compressed, meta.field("thread_source") == "subagent",
           let owner = parents.first, owner != id, meta.field("id") != nil,
           let sid = meta.field("session_id"), sid == owner || sid == id,
           source?.count == 1, subagent?.count == 1,
           (guardian && subagent?.field("other") == "guardian") ||
           (spawn != nil && meta.field("parent_thread_id") == owner),
           let ordinal = try meta.countValue("subagent_history_start_ordinal"), ordinal > 0 {
            archiveSubagent = true
        } else { archiveSubagent = false }
        reviewSource = guardian && meta.field("thread_source") == "guardian_review"
        if (guardian && !archiveSubagent) || meta.field("thread_source") == "guardian_review" {
            guard reviewSource, let owner = meta.field("parent_thread_id"),
                  id.utf8.count <= 256, !id.utf8.elementsEqual(owner.utf8),
                  meta.field("session_id")?.utf8.elementsEqual(owner.utf8) == true,
                  ["forked_from_id","subagent_history_start_ordinal"].allSatisfy({ meta[$0] == nil || meta[$0] is NSNull })
            else { throw ImportIssue.invalid }
        }
        if let shared = meta.field("session_id"), !shared.utf8.elementsEqual(id.utf8) {
            guard spawn != nil || reviewSource || archiveSubagent, shared.utf8.count <= 256 else { throw ImportIssue.invalid }
            envelope = shared
        } else { envelope = nil }
        self.id = id
        hasExplicitID = meta.field("id") != nil
        titleSource = meta.field("thread_source") == "thread_title"
        // A copied parent input in a fork is indistinguishable from a local
        // input. Only the observed ordinary root format is eligible.
        acceptsNotices = hasExplicitID && parents.isEmpty && meta.object("source") == nil &&
            (meta["thread_source"] == nil || meta["thread_source"] is NSNull)
        acceptsOutputs = acceptsNotices && ["cli","vscode"].contains(meta.field("source") ?? "") &&
            (meta["subagent_history_start_ordinal"] == nil || meta["subagent_history_start_ordinal"] is NSNull)
        parent = parents.first
        spawnParent = spawn?.field("parent_thread_id")
        inheritsContext = spawnParent != nil && meta.field("forked_from_id") != nil
        project = meta.field("cwd")
        created = meta.field("timestamp").flatMap { try? ImportBatch.timestamp($0) }
    }
}

private struct CodexFile {
    let header: CodexHeader
    var id: String { header.id }
    var parent: String? { header.parent }
    // Borrow the existing caller-owned bytes while the parent graph is
    // assembled. Never retain a decoded copy or a table of all log lines.
    let body: Data

    init(_ data: Data) throws {
        guard String(data: data, encoding: .utf8) != nil else { throw ImportIssue.invalid }
        var remaining = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data
        guard let first = Self.line(&remaining),
              let item = try JSONSerialization.jsonObject(with: first) as? ImportObject
        else { throw ImportIssue.invalid }
        header = try CodexHeader(item)
        body = remaining
    }

    private static func line(_ remaining: inout Data) -> Data? {
        while !remaining.isEmpty {
            let lf = remaining.firstIndex(of: 10) ?? remaining.endIndex
            let segment = remaining[..<lf]
            remaining = lf == remaining.endIndex ? Data() : remaining[(lf + 1)...]
            if segment.isEmpty || (segment.count == 1 && segment.first == 13) { continue }
            return segment
        }
        return nil
    }

    /// Only complete response-based files can vouch for a fork. Valid root
    /// measurements are still useful on their own if the rest is damaged.
    func collect(into batch: inout ImportBatch, root: String?, created: Date?) -> Bool {
        var rollout = Rollout(header, verifiedRoot: root, created: created)
        let before = batch.skipped
        var remaining = body
        while let line = Self.line(&remaining) {
            let proceed = autoreleasepool {
                do {
                    guard let item = try JSONSerialization.jsonObject(with: line) as? ImportObject else {
                        throw ImportIssue.invalid
                    }
                    if item.field("type") == "session_meta" {
                        if rollout.acceptPreamble(item) { return true }
                        batch.skipped += 1
                        return false
                    }
                    try rollout.process(item, batch: &batch)
                } catch {
                    if String(decoding: line, as: UTF8.self).allSatisfy(\.isWhitespace) { return true }
                    rollout.baselineMissing = true
                    batch.skipped += 1
                }
                return true
            }
            if !proceed { break }
        }
        if !rollout.responseMode && !rollout.usedLegacy { batch.skipped += 1 }
        return rollout.responseMode && !rollout.usedLegacy && before == batch.skipped
    }
}
