import Foundation

/// A bounded, transient list in source order. Session is part of the turn digest.
/// Exact archive copies collapse. Conflicting dates reach the ledger for review.
struct ImportTurnSignals {
    private struct Key: Hashable {
        let turn: String
        let kind: TurnSignal.Kind
        let date: Date
    }
    private var keys: [Key:Int] = [:]
    private var values: [TurnSignal] = []
    private(set) var hasResponses = false
    var limit = 100_000
    var issues: Set<ScanIssue> = []

    mutating func append(_ value: TurnSignal) {
        let key = Key(turn: value.turn, kind: value.kind, date: value.date)
        if let i = keys[key] {
            if values[i].session == value.session, values[i].project == value.project, values[i].parent == value.parent {
                if let date = value.noticeAt { values[i].noticeAt = min(values[i].noticeAt ?? date, date) }
                if let extra = value.output { values[i].output = extra.merging(values[i].output) }
            }
            return
        }
        guard values.count < limit else { issues.insert(.capacity); return }
        keys[key] = values.count
        values.append(value)
        if case .response = value.kind { hasResponses = true }
    }

    /// Check ownership again after resolving files, archives and inherited
    /// responses. Signals cannot assign an ancestor's response to a child.
    func confirmed(rows: [Usage], index: [String: Int], conflicts: Set<String>, provider:Provider = .codex) -> [TurnSignal] {
        guard hasResponses else { return values }
        var inherited = Set<String>()
        var knownProjects:[String:String] = [:]
        var owner: [String: String] = [:]
        for signal in values {
            guard case .response(let id) = signal.kind, !conflicts.contains(id), let i = index[id] else { continue }
            let row = rows[i]
            guard row.session == signal.session, provider.replayProject(row.project,signal.project) != nil else {
                inherited.insert(signal.turn)
                continue
            }
            guard row.date == signal.date else { continue }
            if provider.usesPromptTurns && signal.project == "—" && row.project != "—" {
                knownProjects[signal.turn] = row.project
            }
            if let prior = owner[id], prior != signal.turn {
                owner[id] = "" // Two incompatible turn claims do not establish either link.
            } else { owner[id] = signal.turn }
        }
        return values.compactMap { signal -> TurnSignal? in
            if case .response(let id) = signal.kind {
                guard let i = index[id], owner[id] == signal.turn, rows[i].date == signal.date else { return nil }
            } else if inherited.contains(signal.turn) { return nil }
            guard signal.project == "—", let project = knownProjects[signal.turn] else { return signal }
            return TurnSignal(session:signal.session,project:project,turn:signal.turn,parent:signal.parent,
                              date:signal.date,kind:signal.kind,noticeAt:signal.noticeAt,output:signal.output)
        }
    }
}
