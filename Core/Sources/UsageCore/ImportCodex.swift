import Foundation
import CryptoKit

struct Rollout {
    let session: String
    let project: String?
    let verifiedRoot: String?
    let spawnParent: String?
    let envelope: String?
    // A spawned thread runs one turn at a time. A marker without a thread
    // is provisional until this file supplies its explicit response owner.
    private struct Binding {
        let turn: String
        let root: String
        var start: Date?
        var measuredAt: Date?
        func matches(_ other: Binding) -> Bool {
            turn.utf8.elementsEqual(other.turn.utf8) && root.utf8.elementsEqual(other.root.utf8)
        }
    }
    private var binding: Binding?
    // Only the next child start can use an interruption as evidence for
    // a self-rooted turn. Its responses still need an explicit owner.
    private var interruptedAt: Date?
    private var mayCopyRoot: Bool
    private let requiresOwner: Bool
    private let explicitID, titleSource, reviewSource: Bool
    private let acceptsNotices, acceptsOutputs: Bool
    private struct ActiveTurn {
        let id: String
        let start: Date
        let explicitRoot: Bool
        var noticeAt: Date?
        var output: OutputTracker?
        var pendingReviews = [String:Date]()
    }
    private var active: ActiveTurn?
    // Only this file can establish ownership. A late review may target a
    // previous round, even while a different round is actively generating.
    private var reviewTargets: [(key:String,start:Date)] = []
    private var purposes = PurposeTracker()
    var created: Date?
    var usedLegacy = false
    var responseMode = false
    var baseline: ImportCounts?
    var baselineDate: Date?
    var baselineMissing = false {
        didSet { if baselineMissing { active = nil } }
    }
    var lastPayload: SHA256.Digest?

    init(_ header: CodexHeader, verifiedRoot: String?, created: Date?) {
        session = header.id
        explicitID = header.hasExplicitID
        acceptsOutputs = header.acceptsOutputs && verifiedRoot == nil
        titleSource = header.titleSource
        reviewSource = header.reviewSource
        acceptsNotices = header.acceptsNotices && verifiedRoot == nil
        envelope = header.envelope
        project = header.project
        spawnParent = header.spawnParent
        self.verifiedRoot = verifiedRoot
        // A truncated or filtered copy may omit the parent's header.
        requiresOwner = header.inheritsContext && header.envelope != nil
        mayCopyRoot = requiresOwner &&
            verifiedRoot == header.spawnParent && header.envelope == verifiedRoot
        self.created = created
    }

    // In the observed fork_context format the *first* payload after the
    // spawn header is a copy of the verified root's header. Never switch
    // the active session or permit an arbitrary header in the body.
    mutating func acceptPreamble(_ item: ImportObject) -> Bool {
        defer { mayCopyRoot = false }
        guard mayCopyRoot, let copy = try? CodexHeader(item), copy.parent == nil,
              verifiedRoot?.utf8.elementsEqual(copy.id.utf8) == true else { return false }
        return true
    }

    // Root lifecycle markers may omit thread_id. In a fork only explicit
    // evidence of local ownership distinguishes activity from copied history.
    private func localTurn(_ payload: ImportObject) -> String? {
        guard let turn = payload.field("turn_id"), turn.utf8.count <= 256 else { return nil }
        if verifiedRoot != nil && payload["thread_id"] == nil { return nil }
        if payload["thread_id"] != nil {
            guard payload.field("thread_id")?.utf8.elementsEqual(session.utf8) == true else { return nil }
        }
        if payload["session_id"] != nil {
            guard let id = payload.field("session_id"),
                  id.utf8.elementsEqual(session.utf8) || envelope?.utf8.elementsEqual(id.utf8) == true else { return nil }
        }
        return turn
    }

    private func spawnBinding(_ payload: ImportObject) -> Binding? {
        guard envelope != nil, verifiedRoot != nil, let turn = payload.field("turn_id"),
              let root = payload.field("root_turn_id"),
              turn.utf8.count <= 256, root.utf8.count <= 256 else { return nil }
        return Binding(turn: turn, root: root)
    }

    private mutating func confirmSpawn(_ payload: ImportObject, at date: Date) -> Date? {
        interruptedAt = nil
        let previous = binding
        binding = nil
        guard var confirmed = spawnBinding(payload) else { return nil }
        var startToEmit: Date?
        if let previous, previous.matches(confirmed), let start = previous.start, start <= date {
            confirmed.start = start
            if previous.measuredAt == nil { startToEmit = start }
        }
        if confirmed.turn == confirmed.root {
            guard confirmed.start != nil, let scope = payload.field("session_id"),
                  envelope?.utf8.elementsEqual(scope.utf8) == true else { return nil }
        }
        confirmed.measuredAt = date
        binding = confirmed
        return startToEmit
    }

    private func counts(_ u: ImportObject) throws -> ImportCounts {
        try u.checkMeasured()
        let input = try u.countValue("input_tokens")
        let output = try u.countValue("output_tokens")
        let cached = try u.countValue("cached_input_tokens")
        let writes = try u.countValue("cache_write_input_tokens")
        let reasoning = try u.countValue("reasoning_output_tokens")
        let reported = try u.countValue("total_tokens")
        guard (reasoning ?? 0) <= (output ?? 0) else { throw ImportIssue.invalid }
        if let input, let output {
            let total = input + output
            guard reported == nil || reported == total else { throw ImportIssue.invalid }
            return try ImportCounts(total, cached: cached, written: writes, output: output)
        }
        guard let reported, input == nil, output == nil else { throw ImportIssue.invalid }
        return try ImportCounts(reported, cached: cached, written: writes)
    }

    // A wrapper or nested record may contradict the payload but cannot
    // supply IDs missing from it. This applies to turn links as well as purpose.
    private func consistentScope(_ p:ImportObject, within envelopes:ImportObject...) -> Bool {
        if let raw = p["root_turn_id"], !(raw is NSNull) {
            guard let root = p.field("root_turn_id"), root.utf8.count <= 256 else { return false }
            // Only an explicit ordinary root start proves the expected
            // root of this turn. Spawned threads may use a parent's root.
            if let current = active, current.explicitRoot,
               p.field("turn_id")?.utf8.elementsEqual(current.id.utf8) == true,
               !root.utf8.elementsEqual(current.id.utf8) { return false }
        }
        func agrees(_ envelope:ImportObject) -> Bool {
            for key in ["thread_id","session_id","turn_id","root_turn_id","response_id"] {
                guard let raw = envelope[key], !(raw is NSNull) else { continue }
                guard let expected = p.field(key),
                      (raw as? String)?.utf8.elementsEqual(expected.utf8) == true else { return false }
            }
            return true
        }
        if let raw = p["turn_attribution"], !(raw is NSNull) {
            guard let attribution = raw as? ImportObject, agrees(attribution) else { return false }
        }
        if let usage = p.object("usage"), !agrees(usage) { return false }
        return envelopes.allSatisfy(agrees)
    }

    // Only the event's own model (or legacy info.model) can name a log row.
    // A wrapper or measurement can contradict that label, never supply it.
    // Keep the measured counters even when no label survives.
    private func logModel(_ payload: ImportObject, legacy info: ImportObject? = nil,
                          line: ImportObject, measurement: ImportObject?) -> String? {
        guard let name = payload.field("model") ?? info?.field("model"),
              ImportBatch.knownModels.contains(name) else { return nil }
        func agrees(_ source: ImportObject?) -> Bool {
            guard let raw = source?["model"], !(raw is NSNull) else { return true }
            return (raw as? String)?.utf8.elementsEqual(name.utf8) == true
        }
        guard agrees(payload), agrees(info), agrees(line), agrees(measurement),
              agrees(payload.object("turn_attribution")) else { return nil }
        return name
    }

    private func proof(_ p:ImportObject) -> PurposeTracker.Proof? {
        guard explicitID, let thread = p.field("thread_id"), thread.utf8.elementsEqual(session.utf8),
              let scope = p.field("session_id"), let turn = localTurn(p),
              let response = p.field("response_id"), let u = p.object("usage"),
              [thread,scope,turn,response].allSatisfy({ $0.utf8.count <= 256 }),
              (try? p.checkMeasured()) != nil, (try? counts(u)) != nil else { return nil }
        let root = p.field("root_turn_id")
        let keys = ["input_tokens","cached_input_tokens","cache_write_input_tokens",
                    "output_tokens","reasoning_output_tokens","total_tokens"]
        let measured = keys.map { k in (u[k] as? NSNumber)?.stringValue ?? "-" }.joined(separator:"/")
        let binding = Ledger.key("purpose",thread,scope,turn,root ?? "")
        return .init(binding:binding,measurement:Ledger.key("usage",measured,p.field("model") ?? ""))
    }

    private mutating func compacted(_ line:ImportObject, _ p:ImportObject, batch:inout ImportBatch) {
        let latest = p.object("latest_token_usage_record")
        let direct = p.field("compaction_response_id")
        let nested = latest?.field("response_id")
        let matches = direct.map { id in nested?.utf8.elementsEqual(id.utf8) == true } ?? false
        let value = matches ? latest.flatMap { consistentScope($0,within:line,p) ? proof($0) : nil } : nil
        for response in [direct,matches ? nil : nested].compactMap({ $0 }) where response.utf8.count <= 256 {
            let id = batch.responseID(verifiedRoot ?? session,response)
            if let refinement = purposes.marker(id,value) {
                let key = PurposeUpdateKey(id:id, session:batch.sessionAlias(session))
                batch.refine(key,with:refinement)
            }
        }
    }

    private mutating func observeNotice(_ line: ImportObject, _ p: ImportObject, batch: ImportBatch) {
        guard let current = active, current.noticeAt == nil,
              p.field("type") == "message", p.field("role") == "user",
              let id = p.field("id"), id.utf8.count <= 256,
              let meta = p.object("internal_chat_message_metadata_passthrough"),
              localTurn(meta)?.utf8.elementsEqual(current.id.utf8) == true,
              meta["content_item_kinds"] as? [String] == ["multi_agent.subagent_notification"],
              let entries = meta["content_item_metadata"] as? [ImportObject], entries.count == 1,
              let origin = entries[0].object("provenance"),
              origin.field("type") == "tool", origin.field("namespace") == "multi_agent_v1",
              let stamp = line.field("timestamp"), let date = try? ImportBatch.timestamp(stamp),
              current.start <= date, !batch.excludes(date, cumulative:false, created:nil)
        else { return }
        // Reject contradictory owner hints. No message content or tool output
        // is consulted. Unknown shapes leave accounting and coverage intact.
        for object in [line,p,meta] {
            guard object["response_id"] == nil, (try? object.checkMeasured()) != nil else { return }
            for (key,expected) in [("thread_id",session),("session_id",session),
                                   ("turn_id",current.id),("root_turn_id",current.id)] where object[key] != nil {
                guard object.field(key)?.utf8.elementsEqual(expected.utf8) == true else { return }
            }
        }
        active?.noticeAt = date
    }

    private func confirmedNotice(_ payload: ImportObject, turn: String, date: Date) -> Date? {
        guard let active, let notice = active.noticeAt, notice <= date,
              turn.utf8.elementsEqual(active.id.utf8),
              payload.field("root_turn_id")?.utf8.elementsEqual(turn.utf8) == true,
              payload.field("session_id")?.utf8.elementsEqual(session.utf8) == true,
              payload.field("thread_id")?.utf8.elementsEqual(session.utf8) == true
        else { return nil }
        return notice
    }

    private mutating func confirmOwner(_ p:ImportObject, row:String, turn:String, at date:Date, batch:inout ImportBatch) {
        guard let current = active, current.start <= date, current.id.utf8.elementsEqual(turn.utf8),
              p.field("root_turn_id")?.utf8.elementsEqual(turn.utf8) == true,
              p.field("thread_id")?.utf8.elementsEqual(session.utf8) == true,
              p.field("session_id")?.utf8.elementsEqual(session.utf8) == true else { return }
        active?.output?.confirmOwner(row:row,at:date)
        let key = Ledger.key(turn)
        if reviewTargets.last?.key != key {
            reviewTargets.append((key,current.start))
            if reviewTargets.count > 3 { reviewTargets.removeFirst() }
        }
        for (model,stamp) in current.pendingReviews {
            batch.signal(.review(model),at:stamp,turn:turn,session:session,project:project,parent:nil)
        }
        if !current.pendingReviews.isEmpty { active?.pendingReviews.removeAll() }
    }

    private mutating func observeReview(_ line:ImportObject, _ p:ImportObject, batch:inout ImportBatch) {
        guard acceptsNotices, let info = p.object("guardian"),
              let turn = info.field("parent_turn_id"), turn.utf8.count <= 256,
              let response = p.field("response_id"), response.utf8.count <= 256,
              let model = info.field("model"), model.utf8.count <= 256,
              let usage = p.object("token_usage"), usage["total_tokens"] != nil,
              let amount = try? counts(usage), amount.output != nil,
              (try? usage.countValue("total_tokens")) == amount.total,
              let stamp = line.field("timestamp"), let date = try? ImportBatch.timestamp(stamp),
              !batch.excludes(date,cumulative:false,created:nil) else { return }
        if let error = info["incomplete_error"] {
            guard let flag = error as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                  !flag.boolValue else { return }
        }
        for object in [line,p,info,usage] {
            guard (try? object.checkMeasured()) != nil else { return }
            for (key,expected) in [("thread_id",session),("session_id",session),("turn_id",turn),
                                   ("root_turn_id",turn),("parent_turn_id",turn),("response_id",response)] where object[key] != nil {
                guard object.field(key)?.utf8.elementsEqual(expected.utf8) == true else { return }
            }
        }
        // The reviewer response and its usage may also exist elsewhere.
        // Discard both. Never add a fact or overwrite a main response label.
        let label = TurnSignal.reviewModels.contains(model) ? model : "—"
        let key = Ledger.key(turn)
        if reviewTargets.contains(where:{ $0.key == key && $0.start <= date }) {
            batch.signal(.review(label),at:date,turn:turn,session:session,project:project,parent:nil)
        } else if let current = active, current.id.utf8.elementsEqual(turn.utf8), current.start <= date {
            active?.pendingReviews[label] = max(current.pendingReviews[label] ?? date,date)
        }
    }

    mutating func process(_ line: ImportObject, batch: inout ImportBatch) throws {
        mayCopyRoot = false
        guard let type = line.field("type"), let payload = line.object("payload") else { throw ImportIssue.invalid }
        if type == "response_item" || (type == "event_msg" && payload.field("type") == "item_completed") {
            if type == "response_item", active != nil { observeNotice(line, payload, batch: batch) }
            if let id = active?.id, let start = active?.start {
                let owner = session
                active?.output?.observe(line,payload,session:owner,turn:id,start:start,batch:batch)
            }
            return
        }
        active?.output?.breakInputPair()
        if type == "turn_context", let current = active,
           !consistentScope(payload,within:line) || localTurn(payload)?.utf8.elementsEqual(current.id.utf8) != true {
            active = nil
        }
        if type == "turn_context" || payload.field("type") == "task_started" {
            lastPayload = nil
        }
        if type == "compacted" {
            guard let stamp = line.field("timestamp"), let date = try? ImportBatch.timestamp(stamp),
                  !batch.excludes(date,cumulative:false,created:nil) else { return }
            guard (try? line.checkMeasured()) != nil, (try? payload.checkMeasured()) != nil else {
                batch.skip(.invalid)
                return
            }
            compacted(line,payload,batch:&batch)
            return
        }
        if type == "token_usage_record" {
            try line.checkMeasured()
            try payload.checkMeasured()
            let date = try ImportBatch.timestamp(line.required("timestamp"))
            guard let usage = payload.object("usage") else { throw ImportIssue.invalid }
            let response = try payload.required("response_id")
            let value = try counts(usage)
            responseMode = true
            if reviewSource {
                guard let envelope, let owner = spawnBinding(payload), owner.turn != owner.root,
                      payload.field("session_id")?.utf8.elementsEqual(envelope.utf8) == true,
                      payload.field("thread_id")?.utf8.elementsEqual(session.utf8) == true,
                      response.utf8.count <= 256 else {
                    batch.skip(.ancestry)
                    return
                }
            }
            if requiresOwner && payload.field("thread_id") == nil {
                batch.skip(.ancestry)
                return
            }
            var replayOwner: String?
            if verifiedRoot != nil {
                if let owner = payload.field("thread_id") ?? payload.field("session_id") {
                    if !owner.utf8.elementsEqual(session.utf8) { replayOwner = owner }
                } else if payload["thread_id"] != nil || payload["session_id"] != nil {
                    throw ImportIssue.invalid
                }
            }
            var attribution: UsageAttribution?
            let id = batch.responseID(verifiedRoot ?? session,response)
            let consistent = consistentScope(payload,within:line)
            if explicitID, replayOwner == nil, response.utf8.count <= 256,
               !batch.excludes(date,cumulative:false,created:nil) {
                if consistent, let proof = proof(payload) {
                    attribution = purposes.usage(id,proof,title:titleSource,review:reviewSource)
                } else {
                    attribution = purposes.incompleteUsage(id)
                }
            }
            let label = logModel(payload, line: line, measurement: usage)
            // When only a witness names a model we cannot validate a later
            // copy against it without retaining the untrusted name. Only a
            // completely blank record is safe to enrich on replay.
            let declared = label == nil && [payload, line, usage, payload.object("turn_attribution")].contains {
                guard let value = $0?["model"] else { return false }
                return !(value is NSNull)
            }
            if let row = batch.add(value, date: date, key: ["response", verifiedRoot ?? session, response], responseID:id,
                                   session: session, project: project,
                                   model: label, responseLabel: declared ? .rejected : .eligible,
                                   attribution:attribution, inherited: verifiedRoot != nil,
                                   replayOwner: replayOwner),
               consistent, let turn = localTurn(payload) {
                if envelope != nil, let start = confirmSpawn(payload, at: date) {
                    batch.signal(.started, at: start, turn: turn, session: session, project: project, parent: spawnParent)
                }
                batch.signal(.response(row.id), at: date, turn: turn, session: session, project: project, parent: spawnParent,
                             noticeAt:confirmedNotice(payload,turn:turn,date:date))
                confirmOwner(payload,row:row.id,turn:turn,at:date,batch:&batch)
            }
            return
        }
        guard type == "event_msg" else { return }
        if payload.field("type") == "raw_response_completed" {
            observeReview(line,payload,batch:&batch)
            return
        }
        if payload.field("type") != "token_count" {
            let kind: TurnSignal.Kind
            switch payload.field("type") {
            case "task_started": kind = .started
            case "task_complete": kind = .completed
            case "turn_aborted": kind = .interrupted
            case "error": kind = .failed
            default: return
            }
            let previous = active
            active = nil
            guard consistentScope(payload,within:line) else {
                if kind == .started { binding = nil; interruptedAt = nil }
                return
            }
            guard let date = try? ImportBatch.timestamp(line.required("timestamp")) else { return }
            if let turn = localTurn(payload) {
                let root = payload.field("root_turn_id")
                if acceptsNotices, let root, !root.utf8.elementsEqual(turn.utf8) { return }
                if acceptsNotices, kind == .started, !batch.excludes(date,cumulative:false,created:nil) {
                    active = ActiveTurn(id:turn,start:date,explicitRoot:root != nil)
                    if acceptsOutputs, OutputTracker.boundary(line,payload,session:session,turn:turn) {
                        active?.output = OutputTracker()
                    }
                }
                var output:TurnOutput?
                if kind == .completed, let previous, previous.id.utf8.elementsEqual(turn.utf8),
                   let tracker = previous.output, OutputTracker.boundary(line,payload,session:session,turn:turn) {
                    output = tracker.confirmed(ending:date)
                }
                interruptedAt = nil
                binding = nil
                batch.signal(kind, at: date, turn: turn, session: session, project: project, parent: spawnParent, output:output)
            } else if payload["thread_id"] == nil, payload["session_id"] == nil {
                if case .started = kind {
                    // Even a legacy start without a root ends the previous opportunity.
                    let interruption = interruptedAt
                    interruptedAt = nil
                    binding = nil
                    guard var candidate = spawnBinding(payload) else { return }
                    if candidate.turn == candidate.root {
                        guard let interruption, interruption <= date else { return }
                    }
                    candidate.start = date
                    binding = candidate
                } else if let binding, let candidate = spawnBinding(payload), binding.matches(candidate) {
                    self.binding = nil
                    if let measured = binding.measuredAt, measured > date { return }
                    if case .interrupted = kind, let start = binding.start, start <= date, binding.root != binding.turn {
                        interruptedAt = date
                    }
                    guard binding.measuredAt != nil else { return }
                    batch.signal(kind, at: date, turn: binding.turn, session: session, project: project, parent: spawnParent)
                }
            }
            return
        }
        // Missing/null info is a rate-limit ping. A malformed counter cannot
        // bridge an unmeasured interval or vouch for a descendant.
        guard let raw = payload["info"], !(raw is NSNull) else { return }
        guard let info = raw as? ImportObject else { throw ImportIssue.invalid }
        for key in ["last_token_usage", "total_token_usage"] {
            if let value = info[key], !(value is NSNull), !(value is ImportObject) { throw ImportIssue.invalid }
        }
        if responseMode { batch.duplicates += 1; return }
        // A fork's legacy counters have no response identity.
        usedLegacy = true
        guard verifiedRoot == nil else { batch.skip(.ancestry); return }
        try line.checkMeasured()
        try payload.checkMeasured()
        try info.checkMeasured()
        let date = try ImportBatch.timestamp(line.required("timestamp"))
        // A log write timestamp does not establish when the counter began.
        // Once chronology contradicts session_meta, never claim that proof again.
        if let start = created, date < start { created = nil }
        let last = try info.object("last_token_usage").map(counts)
        let cumulative = try info.object("total_token_usage").flatMap { $0.isEmpty ? nil : try counts($0) }
        // A counter delta can span turns and models. Only a last-use
        // measurement can carry this event's label, even on the first snapshot.
        let model = last == nil ? nil : logModel(payload, legacy: info, line: line,
                                                 measurement: info.object("last_token_usage"))
        if let cumulative {
            lastPayload = nil
            if cumulative == baseline { batch.duplicates += 1; return }
            guard date >= (baselineDate ?? date), cumulative.total > (baseline?.total ?? 0) else {
                throw ImportIssue.invalid
            }
            // A gap destroys delta attribution. Resume only at a new measured
            // baseline, not by rolling the skipped work into a later day.
            let previous = baseline
            let gap = baselineMissing
            let value: ImportCounts
            if let last {
                let change = try cumulative.delta(from: previous)
                guard last.total <= change.total else { throw ImportIssue.invalid }
                for (part, bound) in [(last.cached, change.cached), (last.output, change.output),
                                      (last.written, change.written)] {
                    if let part, let bound, part > bound || (change.total == last.total && part != bound) {
                        throw ImportIssue.invalid
                    }
                }
                if last.total < change.total, !gap { batch.skipped += 1 }
                value = last
            } else {
                value = try cumulative.delta(from: previous)
            }
            baseline = cumulative
            baselineDate = date
            baselineMissing = false
            if last == nil && gap { batch.skipped += 1; return }
            batch.add(value, date: date, key: ["snapshot", session, String(cumulative.total)],
                      session: session, project: project, model: model, cumulative: cumulative.range(for: value), created: created)
        } else if let last {
            // Compare the entire event payload, never just the token counts.
            let fingerprint = SHA256.hash(data: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            if lastPayload == fingerprint { batch.duplicates += 1; return }
            lastPayload = fingerprint
            baselineMissing = true
            batch.add(last, date: date, key: ["event", session, String(date.timeIntervalSince1970)],
                      session: session, project: project, model: model)
        } else { throw ImportIssue.invalid }
    }
}

extension ImportBatch {
    mutating func codex(_ text: String) {
        var rollout: Rollout?
        for raw in Self.lines(text) where !raw.allSatisfy(\.isWhitespace) {
            do {
                let line = try Self.decode(String(raw))
                if line.field("type") == "session_meta" {
                    rollout = nil
                    guard let header = try? CodexHeader(line) else { skip(.invalid); break }
                    // A copied header in the same file cannot authenticate its owner.
                    if header.parent != nil { skip(.ancestry); break }
                    rollout = Rollout(header, verifiedRoot: nil, created: header.created)
                    continue
                }
                guard rollout != nil else { throw ImportIssue.invalid }
                try rollout?.process(line, batch: &self)
            } catch {
                rollout?.baselineMissing = true
                skipped += 1
            }
        }
    }
}
