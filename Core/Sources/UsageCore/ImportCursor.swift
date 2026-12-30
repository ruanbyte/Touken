import Foundation

extension ImportBatch {
    // Header and column checks adapted from CodeBurn src/cursor-import.ts (AgentSeal 2026, MIT).
    private static let cursorHeader = [
        "Date", "Cloud Agent ID", "Automation ID", "Kind", "Model", "Max Mode",
        "Input (w/ Cache Write)", "Input (w/o Cache Write)", "Cache Read",
        "Output Tokens", "Total Tokens", "Cost"
    ]

    private static func fields(_ line: Substring) throws -> [String] {
        enum State { case plain, quoted, afterQuote }
        var fields = [""]
        var state = State.plain
        for char in line {
            if char == "," && state != .quoted {
                guard fields.count < cursorHeader.count else { throw ImportIssue.invalid }
                fields.append("")
                state = .plain
            } else if char == "\"" {
                switch state {
                case .plain:
                    guard fields[fields.count - 1].isEmpty else { throw ImportIssue.invalid }
                    state = .quoted
                case .quoted: state = .afterQuote
                case .afterQuote:
                    fields[fields.count - 1].append(char)
                    state = .quoted
                }
            } else {
                guard state != .afterQuote else { throw ImportIssue.invalid }
                fields[fields.count - 1].append(char)
            }
        }
        guard state != .quoted, fields.count == cursorHeader.count else { throw ImportIssue.invalid }
        return fields
    }

    mutating func cursor(_ text: String) throws {
        let lines = Self.lines(text)
        guard let header = lines.first, try Self.fields(header).map({ $0.trimmingCharacters(in:.whitespaces) }) == Self.cursorHeader else { throw ImportIssue.invalid }
        for line in lines.dropFirst() {
            try Task.checkCancellation()
            do {
                let row = try Self.fields(line)
                guard row[0].hasSuffix("Z"), !row[4].isEmpty, !row[4].hasPrefix("grok-bot-"),
                      !row[3].lowercased().contains("estimat") else { throw ImportIssue.invalid }
                func counter(_ index: Int) throws -> Int? {
                    let field = row[index]
                    if field.isEmpty { return nil }
                    guard field.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(field),
                          value <= ImportCounts.limit else { throw ImportIssue.invalid }
                    return value
                }
                let counts = try ImportCounts.disjoint(input: counter(7), output: counter(9),
                    cached: counter(8), written: counter(6), total: counter(10))
                // Dashboard CSV has no response ID. Cost and plan labels may
                // change after billing, so they cannot identify a second call.
                let date = try Self.timestamp(row[0])
                add(counts, date: date, key: [String(date.timeIntervalSince1970), row[1], row[2], row[4], row[5]],
                    session: nil, model: row[4])
            } catch { skipped += 1 }
        }
    }
}

extension ImportBatch {
    // Adapted from CodeBurn parseComposerIdFromKey and parseBubbles, MIT © 2026 AgentSeal.
    // A request can span multiple bubbles. Replays use the immutable bubble ID,
    // never a timestamp, changing token counts, or the position in the export.
    mutating func cursorBubble(_ key:String, _ row:ImportObject,projects:CursorWorkspaces?) throws {
        let parts = key.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count == 3, parts[0] == "bubbleId",
              parts.dropFirst().allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) } }),
              let type = try row.countValue("type"), type == 1 || type == 2 else { throw ImportIssue.invalid }
        let session = String(parts[1]), bubble = String(parts[2])
        if let given = row.field("bubbleId"), given != bubble { throw ImportIssue.invalid }
        if let given = row.field("conversationId"), given != session { throw ImportIssue.invalid }
        guard let tokens = row.object("tokenCount") else {
            if type == 1 { return }
            throw ImportIssue.invalid
        }
        try row.checkMeasured()
        try tokens.checkMeasured()
        let input = try tokens.countValue("inputTokens")
        let output = try tokens.countValue("outputTokens")
        if type == 1, (input ?? 0) == 0, (output ?? 0) == 0 { return }
        guard let input, let output, input + output > 0 else { throw ImportIssue.invalid }
        let counts = try ImportCounts(input + output,cached:nil,output:output)
        try add(counts,date:Self.timestamp(row.required("createdAt")),key:["bubble",bubble],
                session:session,project:projects?.folder(for:session),model:row.object("modelInfo")?.field("modelName"))
    }
}

extension Importer {
    /// Parse overlapping dashboard exports together so a repeated event is
    /// reconciled before computing the preview's file total and ledger delta.
    public static func selectedCursorExports(_ urls:[URL],policy:CollectionPolicy) throws -> DatabaseImport {
        guard !policy.paused else { throw LocalError.notPermitted }
        guard (1...128).contains(urls.count) else { throw LocalError.tooLarge }
        var batch = ImportBatch(provider:.cursor,policy:policy)
        var remaining = 32 * 1024 * 1024
        for url in urls {
            try Task.checkCancellation()
            try autoreleasepool {
                let data = try SelectedFile.read(url,extension:"csv",limit:remaining)
                remaining -= data.count
                guard var text = String(data:data,encoding:.utf8) else { throw ImportIssue.invalid }
                if text.first == "\u{feff}" { text.removeFirst() }
                try batch.cursor(text)
            }
        }
        let report = try batch.finish()
        return DatabaseImport(report:report,summarySessions:0,summaryTotal:0,summaryNet:nil)
    }
}
