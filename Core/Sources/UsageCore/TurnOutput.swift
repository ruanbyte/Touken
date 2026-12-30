import Foundation

// A pair proves that two related records occurred in a completed round.
// Neither endpoint is a token receipt. Never attach them to a usage row.
struct TurnOutput: Codable, Equatable, Sendable {
    struct Pair: Codable, Equatable, Sendable {
        let first, last: Date
    }
    var message, tool: Pair?
    // Each entry is two corroborating observations within one file, not
    // an input-to-response binding. Dates let erasure cover both endpoints.
    var inputs: [Pair]?
    static let inputLimit = 16
    // The receipt proves this session owns the round, never the output.
    // Recheck it after filtering and deduplication. The ledger already has
    // its own scoped reply links, so this temporary witness is not saved.
    struct Witness: Equatable, Sendable {
        let row: String
        let stamp: Date
    }
    var witness: Witness?
    private enum CodingKeys: CodingKey { case message, tool }
    var dates: [Date] {
        [message?.first,message?.last,tool?.first,tool?.last].compactMap { $0 }
    }
    var empty: Bool { message == nil && tool == nil && inputs == nil }

    func filtered(_ accept: (Date) -> Bool) -> Self? {
        func keep(_ pair: Pair?) -> Pair? {
            guard let pair, pair.first <= pair.last, accept(pair.first), accept(pair.last) else { return nil }
            return pair
        }
        if let witness, !accept(witness.stamp) { return nil }
        let retained = (inputs ?? []).compactMap(keep)
        let value = Self(message:keep(message),tool:keep(tool),
                         inputs:(2...Self.inputLimit).contains(retained.count) ? retained : nil,witness:witness)
        return value.empty ? nil : value
    }

    // Combine only complete, already verified pairs. Never join two files'
    // orphaned halves, even when both claim the same session and turn.
    func merging(_ other:Self?) -> Self {
        guard let other, other.witness == witness else { return self }
        // Replays may be partial. Never add observations across files.
        let most = (inputs?.count ?? 0) > (other.inputs?.count ?? 0) ? inputs : other.inputs
        return Self(message:message ?? other.message,tool:tool ?? other.tool,inputs:most,witness:witness)
    }
}

// Bounded, file-local matching. Item IDs and function call IDs have
// different namespaces. Prompt, message, tool name and result are unused.
struct OutputTracker {
    private struct Half {
        let delivery: Bool
        let date: Date
    }
    private var pending: [String:Half] = [:]
    private var observed = TurnOutput()
    private var inputHalf: (key:String, date:Date)?
    private var seenInputs = Set<String>()

    mutating func breakInputPair() { inputHalf = nil }

    // Local UserMessage and wire message IDs use different namespaces.
    // Require an adjacent pair with matching scope, distinct IDs and explicit
    // provenance. Never pair by time, infer typed text or read its contents.
    private mutating func input(_ line:ImportObject, _ p:ImportObject, session:String, turn:String,
                                start:Date, batch:ImportBatch) {
        let prior = inputHalf
        inputHalf = nil
        guard (observed.inputs?.count ?? 0) < TurnOutput.inputLimit else { return }
        let delivery = line.field("type") == "event_msg"
        let item:ImportObject
        if delivery {
            guard prior != nil, p.field("type") == "item_completed",
                  p.field("turn_id") == turn, p.field("thread_id") == session,
                  let value = p.object("item"), value.field("type") == "UserMessage",
                  Self.agrees(value,session:session,turn:turn) else { return }
            item = value
        } else {
            guard p.field("type") == "message", p.field("role") == "user",
                  let meta = p.object("internal_chat_message_metadata_passthrough"),
                  meta.field("turn_id") == turn, Self.agrees(meta,session:session,turn:turn),
                  meta["content_item_kinds"] as? [String] == ["user.text"],
                  let entries = meta["content_item_metadata"] as? [ImportObject], entries.count == 1,
                  let origin = entries[0].object("provenance"), origin.count == 1, origin.field("type") == "user"
            else { return }
            item = p
        }
        guard let id = item.field("id"), id.utf8.count <= 256,
              Self.agrees(p,session:session,turn:turn), Self.agrees(line,session:session,turn:turn),
              let stamp = line.field("timestamp"), let date = try? ImportBatch.timestamp(stamp),
              start <= date, !batch.excludes(date,cumulative:false,created:nil) else { return }
        let key = Ledger.key("input",id)
        guard !seenInputs.contains(key) else { return }
        if !delivery { inputHalf = (key,date); return }
        guard let prior, prior.key != key, prior.date <= date else { return }
        if item["client_id"] != nil {
            guard let client = item.field("client_id"), client.utf8.count <= 256,
                  seenInputs.insert(Ledger.key("client",client)).inserted else { return }
        }
        seenInputs.insert(prior.key)
        seenInputs.insert(key)
        if observed.inputs == nil { observed.inputs = [] }
        observed.inputs?.append(.init(first:prior.date,last:date))
    }
    mutating func confirmOwner(row:String, at date:Date) {
        observed.witness = TurnOutput.Witness(row:row,stamp:date)
    }

    private static func agrees(_ object:ImportObject, session:String, turn:String) -> Bool {
        guard object["response_id"] == nil, (try? object.checkMeasured()) != nil else { return false }
        for (key,value) in [("thread_id",session),("session_id",session),("turn_id",turn),("root_turn_id",turn)]
            where object[key] != nil {
            guard object.field(key)?.utf8.elementsEqual(value.utf8) == true else { return false }
        }
        return true
    }

    static func boundary(_ line:ImportObject, _ p:ImportObject, session:String, turn:String) -> Bool {
        guard p.field("root_turn_id")?.utf8.elementsEqual(turn.utf8) == true,
              agrees(line,session:session,turn:turn), agrees(p,session:session,turn:turn) else { return false }
        if p["turn_attribution"] != nil {
            guard let a = p.object("turn_attribution"), agrees(a,session:session,turn:turn),
                  a.field("turn_id") == turn, a.field("root_turn_id") == turn,
                  ["turn_trigger","parent_turn_id","initiating_agent_path"].allSatisfy({ a[$0] == nil || a[$0] is NSNull })
            else { return false }
        }
        return true
    }

    mutating func observe(_ line:ImportObject, _ p:ImportObject, session:String, turn:String,
                          start:Date, batch:ImportBatch) {
        let delivery = line.field("type") == "event_msg"
        input(line,p,session:session,turn:turn,start:start,batch:batch)
        let item: ImportObject
        let tool: Bool
        if delivery {
            guard observed.message == nil, p.field("type") == "item_completed",
                  p.field("thread_id") == session, p.field("turn_id") == turn,
                  let value = p.object("item"), value.field("type") == "AgentMessage",
                  value.field("phase") == "final_answer", Self.agrees(value,session:session,turn:turn) else { return }
            item = value
            tool = false
        } else {
            switch p.field("type") {
            case "message":
                guard observed.message == nil, p.field("role") == "assistant",
                      p.field("phase") == "final_answer" else { return }
                tool = false
            case "function_call", "function_call_output":
                guard observed.tool == nil else { return }
                tool = true
            default: return
            }
            guard let meta = p.object("internal_chat_message_metadata_passthrough"),
                  meta.field("turn_id") == turn, Self.agrees(meta,session:session,turn:turn) else { return }
            item = p
        }
        guard let id = item.field("id"), id.utf8.count <= 256,
              let identity = tool ? item.field("call_id") : id, identity.utf8.count <= 256,
              Self.agrees(p,session:session,turn:turn), Self.agrees(line,session:session,turn:turn),
              let stamp = line.field("timestamp"), let date = try? ImportBatch.timestamp(stamp),
              start <= date, !batch.excludes(date,cumulative:false,created:nil) else { return }
        let second = delivery || p.field("type") == "function_call_output"
        let key = Ledger.key(tool ? "call" : "message",identity)
        if let half = pending[key] {
            guard half.delivery != second else { return }
            let pair = TurnOutput.Pair(first:min(half.date,date),last:max(half.date,date))
            if tool { observed.tool = pair } else { observed.message = pair }
            pending.removeValue(forKey:key)
        } else if pending.count < 16 {
            pending[key] = Half(delivery:second,date:date)
        }
    }

    func confirmed(ending:Date) -> TurnOutput? {
        guard observed.witness != nil, !observed.empty else { return nil }
        return observed.filtered { $0 <= ending }
    }
}
