// Adapted from CodeBurn, src/providers/vscode-cline-parser.ts and its
// cline, kilo-code and ibm-bob adapters (AgentSeal 2026, MIT, see LICENSE).
import Foundation

extension Provider {
    public var taskExtensionID: String? {
        switch self {
        case .cline: "saoudrizwan.claude-dev"
        case .kilo: "kilocode.kilo-code"
        case .ibmBob: "ibm.bob-code"
        default: nil
        }
    }

    public var usesClineTasks: Bool { taskExtensionID != nil }

    public static func validTaskID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    // Pure path checks. Never inspect an unselected parent or sibling to
    // infer which tool owns an otherwise identical ui_messages.json file.
    private func taskRoot(_ path: ArraySlice<String>) -> Bool {
        guard let ext = taskExtensionID else { return false }
        return path.suffix(2).elementsEqual([ext, "tasks"]) ||
            (self == .cline && path.suffix(3).elementsEqual([".cline", "data", "tasks"]))
    }

    public func acceptsTaskFolder(_ url: URL) -> Bool {
        let path = url.pathComponents[...]
        guard url.isFileURL, !path.contains(".."), !path.contains("."), !url.path.utf8.contains(0) else { return false }
        return taskRoot(path) || (taskRoot(path.dropLast()) && Self.validTaskID(url.lastPathComponent))
    }

    public func taskID(for url: URL) -> String? {
        let parts = url.pathComponents.dropLast()
        guard url.isFileURL, url.lastPathComponent == "ui_messages.json",
              !parts.contains(".."), !parts.contains("."), !url.path.utf8.contains(0),
              taskRoot(parts.dropLast()), let task = parts.last, Self.validTaskID(task) else { return nil }
        return task
    }
}

extension Importer {
    public static func selectedTask(_ url: URL, provider: Provider, remaining: Int) throws -> (id: String, data: Data) {
        guard let id = provider.taskID(for: url) else { throw LocalError.invalid }
        return (id, try SelectedFile.read(url, extension: "json", limit: min(remaining, 4 * 1024 * 1024)))
    }

    static func clineTasks(_ inputs: [Data], provider: Provider, policy: CollectionPolicy,
                           taskIDs: [String]) throws -> ParseReport {
        guard inputs.count == taskIDs.count, taskIDs.allSatisfy(Provider.validTaskID) else { throw ImportIssue.invalid }
        var batch = ImportBatch(provider: provider, policy: policy)
        for (bytes, id) in zip(inputs, taskIDs) {
            try Task.checkCancellation()
            do { _ = try autoreleasepool { try batch.clineTask(bytes, taskID: id) } }
            catch is CancellationError { throw CancellationError() }
            catch let error as LocalError { throw error }
            catch { batch.skip(.invalid) }
        }
        return try batch.finish()
    }
}

extension ImportBatch {
    /// CodeBurn createClineParser reads the task's first prompt and looks in
    /// api_conversation_history.json for metadata. Neither is needed for counts.
    mutating func clineTask(_ data: Data, taskID: String) throws -> Bool {
        guard provider.usesClineTasks, Provider.validTaskID(taskID) else { throw ImportIssue.invalid }
        guard data.count <= 4 * 1024 * 1024 else { throw LocalError.tooLarge }
        guard let messages = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw ImportIssue.invalid }
        var measured = false
        let latest = Date().addingTimeInterval(300)
        for (index, item) in messages.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            guard let entry = item as? ImportObject else { skip(.invalid); continue }
            guard entry.field("type") == "say", entry.field("say") == "api_req_started" else { continue }
            do {
                try entry.checkMeasured()
                let milliseconds = try entry.integer("ts")
                let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
                guard milliseconds >= 1_000_000_000_000, date <= latest else { throw ImportIssue.invalid }
                let request = try Self.decode(entry.required("text"))
                try request.checkMeasured()
                guard let input = try request.countValue("tokensIn"),
                      let output = try request.countValue("tokensOut") else { throw ImportIssue.invalid }
                let read = try request.countValue("cacheReads")
                let write = try request.countValue("cacheWrites")
                // Match upstream's no-call guard. A cache-only event is not a
                // confirmed zero and cannot establish complete coverage.
                if input == 0 && output == 0 {
                    if (read ?? 0) > 0 || (write ?? 0) > 0 { skip(.invalid) }
                    continue
                }
                // Preserve the reported subtotal. Missing cache components
                // remain nil and limit coverage for as long as the row exists.
                let total = input + output + (read ?? 0) + (write ?? 0)
                let counts = try ImportCounts(total, cached: read, written: write, output: output)
                // Array indexes change when a task is rewritten. A conflicting
                // same-millisecond pair is disputed rather than double charged.
                // Only a label on this measured request can identify its model.
                // Do not mine history text or apply a task-wide default.
                let label = provider == .cline || provider == .kilo ? request.field("model") : nil
                add(counts, date: date, key: [taskID, String(milliseconds)], session: taskID, model: label)
                measured = true
            } catch { skip(.invalid) }
        }
        return measured
    }
}
