import Foundation

public enum TaskSearch {
    /// Restrict only the session list. Family links and totals always refer
    /// to the original snapshot, including relatives outside the filter.
    public static func matches(in tasks: [SessionActivity], groups: ProjectGroups,
                               query: String, privacy: Bool) -> [SessionActivity] {
        guard !privacy else { return [] }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return tasks }
        return tasks.filter { task in
            if task.provider.rawValue.lowercased().contains(text) || task.id.lowercased().contains(text) || (task.project != "—" && task.project.lowercased().contains(text)) { return true }
            if task.ownSummary.containsModel(text) { return true }
            if task.turns.contains(where: { turn in
                turn.reviewLabels.contains { $0 != "—" && $0.lowercased().contains(text) }
            }) { return true }
            let label = task.project == "—" ? "未分配 Unassigned" : groups.displayName(task.project)
            return label != task.project && label.lowercased().contains(text)
        }
    }
}

extension SessionActivity {
    /// The distance between two distinct retained timestamps. No estimate for
    /// a single timestamp, and no extension to the current wall clock.
    public var recordedSpan: TimeInterval? {
        let seconds = last.timeIntervalSince(first)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }
}

extension SessionActivity {
    public enum ReviewMatch { case none, reviewOnly, reviewAndUsage }
    public func reviewMatch(query:String, privacy:Bool) -> ReviewMatch {
        guard !privacy else { return .none }
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard !term.isEmpty, turns.contains(where: { turn in
            turn.reviewLabels.contains { $0 != "—" && $0.lowercased().contains(term) }
        }) else { return .none }
        return ownSummary.containsModel(term) ? .reviewAndUsage : .reviewOnly
    }
}
