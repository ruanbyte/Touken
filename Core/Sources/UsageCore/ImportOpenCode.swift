// Adapted from CodeBurn (Copyright (c) 2026 AgentSeal, MIT, see LICENSE).
// src/providers/opencode-file-parser.ts and src/providers/session-message.ts.
import Foundation

extension Importer {
    /// Unlike a transcript, each file contains exactly one message. One index
    /// across all selected files reconciles both copies and conflicting IDs.
    static func openCodeMessages(_ inputs: [Data], policy: CollectionPolicy) throws -> ParseReport {
        var batch = ImportBatch(provider: .opencode, policy: policy)
        for data in inputs {
            try Task.checkCancellation()
            do {
                try autoreleasepool {
                    guard var text = String(data: data, encoding: .utf8) else { throw ImportIssue.invalid }
                    if text.first == "\u{feff}" { text.removeFirst() }
                    _ = try batch.opencode(text)
                }
            } catch { batch.skip(.invalid) }
        }
        if batch.recordCount == 0 && batch.skipped == 0 { return ParseReport() }
        return try batch.finish()
    }
}

extension ImportBatch {
    /// False means a recognized user message. Never look for siblings,
    /// session metadata, text, tools or part files to fill missing fields.
    mutating func opencode(_ text: String, expectedSession: String? = nil,
                           expectedMessage: String? = nil) throws -> Bool {
        let message = try Self.decode(text)
        return try openCodeMessage(message, expectedSession:expectedSession, expectedMessage:expectedMessage)
    }

    @discardableResult
    mutating func openCodeMessage(_ message: ImportObject, expectedSession: String? = nil,
                                  expectedMessage: String? = nil) throws -> Bool {
        let session = try message.required("sessionID")
        let id = try message.required("id")
        for value in [session, id] {
            guard value.utf8.count <= 128, value.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) ||
                    (48...57).contains($0) || $0 == 45 || $0 == 95
            }) else { throw ImportIssue.invalid }
        }
        if let expectedSession, !session.utf8.elementsEqual(expectedSession.utf8) { throw ImportIssue.invalid }
        if let expectedMessage, !id.utf8.elementsEqual(expectedMessage.utf8) { throw ImportIssue.invalid }
        let role = try message.required("role")
        guard let time = message.object("time") else { throw ImportIssue.invalid }
        let created = try time.integer("created")
        // CodeBurn parseTimestamp accepts Unix seconds and milliseconds.
        let seconds = TimeInterval(created) / (created < 1_000_000_000_000 ? 1 : 1000)
        let date = Date(timeIntervalSince1970: seconds)
        guard seconds >= 1_000_000_000, date <= Date().addingTimeInterval(300) else { throw ImportIssue.invalid }
        if role == "user" { return false }
        guard role == "assistant" || role == "model" else { throw ImportIssue.invalid }
        try message.checkMeasured()

        func object(_ parent: ImportObject, _ key: String) throws -> ImportObject {
            guard let value = parent[key], !(value is NSNull) else { return [:] }
            guard let fields = value as? ImportObject else { throw ImportIssue.invalid }
            try fields.checkMeasured()
            return fields
        }
        let tokens = try object(message, "tokens")
        let cache = try object(tokens, "cache")
        let usage = try object(message, "usage")
        // buildAssistantCall uses per-field nullish fallback. A normalized
        // zero must override a nonzero value in the raw usage block.
        let input = try tokens.countValue("input") ?? usage.countValue("input_tokens")
        let output = try tokens.countValue("output") ?? usage.countValue("output_tokens")
        let cached = try cache.countValue("read") ?? usage.countValue("cache_read_input_tokens")
        let written = try cache.countValue("write") ?? usage.countValue("cache_creation_input_tokens")
        let reasoning = try tokens.countValue("reasoning") ?? 0
        // src/models.ts billableOutputTokens counts reasoning separately for
        // OpenCode. Missing cache counters remain unknown, never inferred zero.
        let combined = output.map { $0 + reasoning }
        let total = try tokens.countValue("total") ?? usage.countValue("total_tokens")
        guard output != nil || reasoning == 0 else { throw ImportIssue.invalid }
        let counts = try ImportCounts.disjoint(input: input, output: combined, cached: cached,
                                               written: written, total: total)
        add(counts, date: date, key: provider == .kilo ? ["db", session, id] : [session, id], session: session,
            model: message.field("modelID") ?? message.field("model"))
        return true
    }
}
