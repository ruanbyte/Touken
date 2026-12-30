import Foundation

// Per-file append checkpoint. Only digests and the start time survive a scan.
struct PromptTurn {
    let session, key: String
    let start: Date
    var lastMessage: String?
    // Between two messages Claude can emit a chain of attachments. A reply
    // may name either the message or an attachment descending from it.
    var attachmentLinks = Set<String>()
    // A streamed message can have several UUIDs but a single usage ID.
    var replyID:String?
    var replyLinks = Set<String>()
}

extension ImportBatch {
    // Adapted from CodeBurn src/parser.ts getUserMessageText, isHumanQueuedPrompt
    // and turn grouping (MIT, © 2026 AgentSeal). Never retain the prompt itself.
    private mutating func advanceClaudeTurn(_ line: ImportObject) {
        let type = line.field("type")
        let queued = line.object("attachment")
        let prompt = type == "attachment" && queued?.field("type") == "queued_command" && queued?.field("commandMode") == "prompt"
        if type == "attachment",let kind = queued?.field("type"),kind != "queued_command" {
            guard line["isSidechain"] as? Bool != true, let turn = claudeTurn,
                  turn.attachmentLinks.count < 64,
                  let session = line.field("sessionId"),sessionAlias(session) == turn.session,
                  let parent = line.field("parentUuid"),let id = line.field("uuid"),
                  let date = try? Self.timestamp(line.required("timestamp")),date >= turn.start,
                  !excludes(date,cumulative:false,created:nil) else { return }
            let key = hash(["claude-line",parent])
            guard key == turn.lastMessage || turn.attachmentLinks.contains(key) else { return }
            let link = hash(["claude-line",id])
            claudeTurn?.attachmentLinks.insert(link)
            return
        }
        guard type == "user" || type == "assistant" || prompt else { return }
        guard line["isSidechain"] as? Bool != true else { return }
        let message = line.object("message")
        let content = prompt ? queued?["prompt"] : message?["content"]
        let blocks = content as? [ImportObject] ?? []
        let toolReturn = type == "user" && !blocks.isEmpty && blocks.allSatisfy { $0.field("type") == "tool_result" }
        if prompt {
            let text = (content as? String ?? blocks.first?.field("text") ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            guard queued?["isMeta"] as? Bool != true, (queued?.object("origin")?.field("kind") ?? "human") == "human",
                  !text.isEmpty, !text.hasPrefix("<ide_"), !text.hasPrefix("<system-reminder"),
                  text.range(of:#"^/[a-z][\w:.-]*(?:\s|$)"#, options:.regularExpression) == nil else { return }
        }
        let uuid = line.field("uuid").map { hash(["claude-line", $0]) }
        guard let session = line.field("sessionId") else { claudeTurn = nil; return }
        let owner = sessionAlias(session)
        if type == "assistant" || toolReturn {
            guard let turn = claudeTurn, turn.session == owner else { claudeTurn = nil; return }
            if let previous = turn.lastMessage, let parent = line.field("parentUuid") {
                let key = hash(["claude-line",parent])
                guard previous == key || turn.attachmentLinks.contains(key) ||
                        (toolReturn && turn.replyLinks.contains(key)) else { claudeTurn = nil; return }
            }
            if type == "assistant" {
                let id = message?.field("id").map { hash(["claude-reply",$0]) }
                if id == nil || turn.replyID != id {
                    claudeTurn?.replyID = id
                    claudeTurn?.replyLinks.removeAll()
                }
                if id != nil,let uuid,(claudeTurn?.replyLinks.count ?? 64) < 64 {
                    claudeTurn?.replyLinks.insert(uuid)
                }
            }
            claudeTurn?.attachmentLinks.removeAll()
            claudeTurn?.lastMessage = uuid
            return
        }
        claudeTurn = nil
        guard line["isMeta"] as? Bool != true, line["isCompactSummary"] as? Bool != true,
              (line.object("origin")?.field("kind") ?? "human") == "human",
              prompt || message?.field("role") == "user",
              let uuid, let date = try? Self.timestamp(line.required("timestamp")),
              !excludes(date, cumulative: false, created: nil),
              (content as? String)?.contains(where: { !$0.isWhitespace }) == true ||
              blocks.contains(where: { $0.field("type") == "text" && $0.field("text") != nil })
        else { return }
        claudeTurn = PromptTurn(session:owner, key:hash(["turn",session,uuid],bytes:32), start:date, lastMessage:uuid)
    }

    private mutating func linkPrompt(_ row: Usage?, to prompt:PromptTurn?, stop: String? = nil) {
        guard let row, let turn = prompt, turn.session == row.session, turn.start <= row.date else { return }
        func signal(_ kind:TurnSignal.Kind, _ date:Date) -> TurnSignal {
            TurnSignal(session:row.session, project:row.project, turn:turn.key, parent:nil, date:date, kind:kind)
        }
        signals.append(signal(.started,turn.start))
        signals.append(signal(.response(row.id),row.date))
        if stop == "end_turn" { signals.append(signal(.completed,row.date)) }
    }

    mutating func claude(_ text: String) {
        jsonLines(text) { batch, line in
            batch.advanceClaudeTurn(line)
            guard line.field("type") == "assistant" else { return }
            let main = line["isSidechain"] as? Bool != true
            let stop = line.object("message")?.field("stop_reason")
            defer { if main && stop == "end_turn" { batch.claudeTurn = nil } }
            guard let message = line.object("message"), message.field("role") == "assistant",
                  let u = message.object("usage") else { throw ImportIssue.invalid }
            try line.checkMeasured()
            try message.checkMeasured()
            try u.checkMeasured()
            let id = try message.required("id")
            let session = try line.required("sessionId")
            let date = try Self.timestamp(line.required("timestamp"))
            let project = line.field("cwd")
            do {
                // Claude can publish an input-only prefix, then finalize the
                // same message. Only pair records in this file, across appends.
                let model = message.field("model")
                let key = batch.hash(["stream",session,id,project ?? "",model ?? "",line.field("requestId") ?? ""])
                let prefix = batch.pendingClaude[key]
                let terminal = ["tool_use","end_turn","max_tokens","stop_sequence"].contains(stop ?? "")
                let output = try u.countValue("output_tokens")
                var confirmedDate:Date?
                if terminal, let prefix, date > prefix.date, let output, output > 0,
                   let input = try u.countValue("input_tokens"), let cached = prefix.cached, let written = prefix.written,
                   try u.countValue("cache_read_input_tokens") == cached,
                   try u.countValue("cache_creation_input_tokens") == written,
                   input + cached + written == prefix.total,
                   !batch.excludes(date,cumulative:false,created:nil) {
                    confirmedDate = prefix.date
                }
                let counts = try Self.claudeCounts(u,confirmedPrefix:confirmedDate != nil)
                let row = try batch.add(counts, date: confirmedDate ?? date, key: [id],
                              session: session, project: project, model: model, claudeCompletion:confirmedDate != nil)
                if stop == nil, let row, output == 0, prefix == nil, batch.pendingClaude.count < 64 {
                    batch.pendingClaude[key] = row
                } else if stop != nil {
                    batch.pendingClaude.removeValue(forKey:key)
                }
                if main { batch.linkPrompt(row, to:batch.claudeTurn, stop:stop) }
            } catch { batch.skip(.invalid) }

            // Adapted from CodeBurn src/parser.ts parseAdvisorCalls (MIT, © 2026 AgentSeal).
            // Ordinary iterations are in the main total. Only advisors are additional.
            guard let raw = u["iterations"], !(raw is NSNull) else { return }
            guard let iterations = raw as? [Any] else { throw ImportIssue.invalid }
            var ordinal = 0
            for item in iterations {
                guard let iteration = item as? ImportObject, let type = iteration.field("type") else {
                    batch.skip(.invalid)
                    continue
                }
                guard type == "advisor_message" else { continue }
                defer { ordinal += 1 } // A broken count must not shift later advisor IDs.
                do {
                    try iteration.checkMeasured()
                    let row = try batch.add(Self.claudeCounts(iteration), date: date, key: ["advisor", id, String(ordinal)],
                                  session: session, project: project, model: iteration.field("model"))
                    if main { batch.linkPrompt(row, to:batch.claudeTurn, stop:stop) }
                } catch { batch.skip(.invalid) }
            }
        }
    }

    private static func claudeCounts(_ u: ImportObject, confirmedPrefix:Bool = false) throws -> ImportCounts {
        var writes = try u.countValue("cache_creation_input_tokens")
        if let split = u.object("cache_creation") {
            let short = try split.countValue("ephemeral_5m_input_tokens")
            let long = try split.countValue("ephemeral_1h_input_tokens")
            let sum = (short ?? 0) + (long ?? 0)
            // Some final rows zero both duration buckets while repeating
            // the independently verified nonzero write total of the prefix.
            if let writes, sum > writes || (short != nil && long != nil && sum != writes && !(confirmedPrefix && sum == 0)) {
                throw ImportIssue.invalid
            }
            if writes == nil, short != nil, long != nil { writes = sum }
        }
        return try ImportCounts.disjoint(input: u.countValue("input_tokens"),
            output: u.countValue("output_tokens"), cached: u.countValue("cache_read_input_tokens"),
            written: writes, total: u.countValue("total_tokens"))
    }

    // Adapted from CodeBurn src/providers/gemini.ts parseSession (MIT, © 2026 AgentSeal).
    // A JSONL rewrite can land after the next prompt. Keep each call bound to
    // the prompt at first sight, even if tokens are absent or it was a prelude.
    private struct GeminiConversation {
        let session:String
        let project:String?
        var prompts:[PromptTurn] = []
        var current:Int = -1
        struct Call {
            let prompt:Int
            var pending:Bool
        }
        var calls:[String:Call] = [:]
        var missing:Int { calls.values.reduce(0) { $0 + ($1.pending ? 1 : 0) } }
    }

    mutating func gemini(_ text: String) {
        if let file = try? Self.decode(text), let session = file.field("sessionId"),
           let messages = file["messages"] as? [Any], (try? file.checkMeasured()) != nil {
            var chat = GeminiConversation(session:session,project:file.field("projectHash"))
            for message in messages {
                guard let message = message as? ImportObject else { chat.current = -1; skipped += 1; continue }
                do { try geminiMessage(message, chat:&chat) } catch { skipped += 1 }
            }
            skipped += chat.missing
        } else {
            var chat:GeminiConversation?
            jsonLines(text) { batch, line in
                if line["$set"] != nil { return }
                if line["startTime"] != nil {
                    batch.skipped += chat?.missing ?? 0
                    chat = nil
                    try line.checkMeasured()
                    chat = GeminiConversation(session:try line.required("sessionId"),project:line.field("projectHash"))
                    return
                }
                guard chat != nil else { throw ImportIssue.invalid }
                try batch.geminiMessage(line, chat:&chat!)
            }
            skipped += chat?.missing ?? 0
        }
    }

    private mutating func geminiMessage(_ message:ImportObject, chat:inout GeminiConversation) throws {
        let session = chat.session
        if message.field("type") == "user" {
            let parts = message["content"] as? [ImportObject] ?? []
            if !parts.isEmpty && parts.allSatisfy({ $0["functionResponse"] != nil }) { return }
            chat.current = -1
            guard let id = message.field("id"),
                  let date = try? Self.timestamp(message.required("timestamp")),
                  !excludes(date,cumulative:false,created:nil),
                  message.field("content") != nil || parts.contains(where: { $0.field("text") != nil }) else { return }
            chat.current = chat.prompts.count
            chat.prompts.append(PromptTurn(session:sessionAlias(session),key:hash(["turn",session,id],bytes:32),start:date))
            return
        }
        guard message.field("type") == "gemini" else { return }
        let id = try message.required("id")
        if chat.calls[id] == nil { chat.calls[id] = .init(prompt:chat.current,pending:true) }
        guard message["tokens"] != nil, !(message["tokens"] is NSNull) else { return }
        chat.calls[id]?.pending = false
        guard let u = message.object("tokens") else { throw ImportIssue.invalid }
        try message.checkMeasured()
        try u.checkMeasured()
        let input = try u.countValue("input")
        let cached = try u.countValue("cached")
        let output = try u.countValue("output")
        let thoughts = try u.countValue("thoughts") ?? 0
        let combined = output.map { $0 + thoughts }
        // Gemini UsageMetadata counts tool prompts separately from promptTokenCount.
        // Accept them only when the reported total corroborates the split.
        let tool = try u.countValue("tool") ?? 0
        let total = try u.countValue("total")
        let counts: ImportCounts
        if let input, let combined {
            let sum = input + tool + combined
            guard (cached ?? 0) <= input, (tool == 0 && total == nil) || total == sum else { throw ImportIssue.invalid }
            counts = try ImportCounts(sum, cached: cached, output: combined)
        } else if input == nil, output == nil, thoughts == 0, tool == 0, let total {
            counts = try ImportCounts(total, cached: cached)
        } else { throw ImportIssue.invalid }
        let row = try add(counts,date:Self.timestamp(message.required("timestamp")),key:[session,id],
                          session:session,project:chat.project,model:message.field("model"))
        if let owner = chat.calls[id]?.prompt, owner >= 0 { linkPrompt(row,to:chat.prompts[owner]) }
    }
}
