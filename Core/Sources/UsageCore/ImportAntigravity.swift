import Foundation

private struct StatusLineSample {
    let at: Date
    let counts: ImportCounts
    let model: String

    init(_ line: ImportObject) throws {
        try line.checkMeasured()
        at = try ImportBatch.timestamp(line.required("at"))
        model = try line.required("model")
        guard let u = line.object("usage") else { throw ImportIssue.invalid }
        try u.checkMeasured()
        counts = try ImportCounts.disjoint(input: u.countValue("inputTokens"), output: u.countValue("outputTokens"),
            cached: u.countValue("cacheReadInputTokens"), written: u.countValue("cacheCreationInputTokens"), total: nil)
    }
}

extension ImportBatch {
    mutating func antigravity(_ text: String) {
        var stable: [String: StatusLineSample] = [:]
        var pending: [String: StatusLineSample] = [:]
        jsonLines(text) { batch, line in
            let raw = try line.required("conversationId")
            let id = UUID(uuidString:raw) == nil ? raw : raw.lowercased()
            let sample = try StatusLineSample(line)
            let last = stable[id]
            guard sample.at >= (last?.at ?? sample.at) else { throw ImportIssue.invalid }
            if last?.counts == sample.counts {
                batch.duplicates += 1
                if pending.removeValue(forKey: id) != nil { batch.skipped += 1 }
                return
            }
            // Never book a transient final snapshot: on the next file refresh
            // it may have vanished from the sequence of stable readings.
            guard let first = pending[id], first.counts == sample.counts, first.model == sample.model else {
                if pending.updateValue(sample, forKey: id) != nil { batch.skipped += 1 }
                return
            }
            guard sample.at > first.at else { throw ImportIssue.invalid }
            pending.removeValue(forKey: id)
            let change = try sample.counts.delta(from: last?.counts)
            batch.add(change, date: first.at, key: [id, String(sample.counts.total)],
                      session: id, model: sample.model, cumulative: sample.counts.range(for: change))
            stable[id] = sample
            batch.duplicates += 1
        }
        skipped += pending.count
    }
}
