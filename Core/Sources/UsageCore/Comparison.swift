import Foundation

public struct ProjectChange: Identifiable {
    public let id: String
    public let current, previous: Int?
    // A missing side contributes no records to the local difference. The
    // corresponding display field stays nil. No actual zero is inferred.
    public var delta: Int { (current ?? 0) - (previous ?? 0) }
}

public struct DailyComparison {
    public enum Gap: Sendable { case empty, excluded, partial, coverage, cache, unequalDay, future }

    static func reason(excluded:Bool, sameLength:Bool, partial:Bool, future:Bool,
                       empty:Bool, sameScope:Bool, missingCache:Bool) -> Gap? {
        if excluded { return .excluded }
        if !sameLength { return .unequalDay }
        if partial { return .partial }
        if future { return .future }
        if empty { return .empty }
        if !sameScope { return .coverage }
        return missingCache ? .cache : nil
    }
    public let current, previous: Board
    public let dayBefore: Date
    public let cutoff: Date?
    public let gap: Gap?
    /// Optional single-tool filters only. Never substitute their totals
    /// for the user's original selection.
    public let comparableProviders: [Provider]
    public let changes: [ProjectChange]
    public let intake: IntakeBreakdown?
    public let findings: UsageFindings?
    public var delta: Int? {
        guard gap == nil, let a = current.shown, let b = previous.shown else { return nil }
        return a-b
    }
    public var cacheDelta: Int? {
        guard gap == nil, let a = current.cached, let b = previous.cached else { return nil }
        return a-b
    }
    public var increase: Int { changes.reduce(0) { $0 + max($1.delta,0) } }
    public var decrease: Int { changes.reduce(0) { $0 + min($1.delta,0) } }
}

extension Ledger {
    public func comparison(on day:Date,provider:Provider? = nil,net:Bool = false,now:Date = Date(),
                           calendar:Calendar = .current) -> DailyComparison {
        let today = calendar.isDate(day,inSameDayAs:now)
        let anchor = today ? now : day
        let prior = calendar.date(byAdding:.day,value:-1,to:anchor) ?? anchor
        // Do not silently compare a smaller number than the day headline when a
        // client clock is ahead. Keep the cutoff for the two detail columns.
        let full = board(on:anchor,provider:provider,net:net,calendar:calendar)
        let ahead = today ? Set(full.rows.prefix { $0.date > now }.map(\.provider)) : []
        let a = ahead.isEmpty ? full : board(on:anchor,provider:provider,net:net,calendar:calendar,through:now)
        let b = board(on:prior,provider:provider,net:net,calendar:calendar,through:today ? prior : nil)
        let sameLength = calendar.dateInterval(of:.day,for:anchor)?.duration == calendar.dateInterval(of:.day,for:prior)?.duration
        // Both boards already reflect the same local cutoff. Group their
        // scopes once, without re-querying history for each suggested tool.
        func coverage(_ board:Board, intake:inout IntakeBreakdown.Side) -> [Provider:Set<String>] {
            guard sameLength, !a.rows.isEmpty, !b.rows.isEmpty else { return [:] }
            return board.rows.reduce(into:[:]) { scopes,row in
                scopes[row.provider,default:[]].insert(row.scope)
                if let amount = row.shown(net:net) { intake.add(row,amount:amount) }
            }
        }
        var current = IntakeBreakdown.Side(), previous = IntakeBreakdown.Side()
        let currentScopes = coverage(a,intake:&current), priorScopes = coverage(b,intake:&previous)
        func available(_ board:Board, _ tool:Provider) -> Bool {
            guard !board.excludedTools.contains(tool),
                  let source = board.sources.first(where:{ $0.id == tool }) else { return false }
            return !source.incomplete && source.count > 0 && (!net || source.cached != nil)
        }
        let gap = DailyComparison.reason(
            excluded:!a.excludedTools.isEmpty || !b.excludedTools.isEmpty, sameLength:sameLength,
            partial:a.partial || b.partial, future:!ahead.isEmpty, empty:a.rows.isEmpty || b.rows.isEmpty,
            sameScope:currentScopes == priorScopes, missingCache:net && (a.net == nil || b.net == nil))
        let comparable = gap != nil && provider == nil && sameLength ? Provider.allCases.filter { tool in
            !ahead.contains(tool) && available(a,tool) && available(b,tool) && currentScopes[tool] == priorScopes[tool]
        } : []
        var rows = [ProjectChange]()
        if gap == nil {
            let lhs = Dictionary(uniqueKeysWithValues:a.projects.map { ($0.id,$0.shown) })
            let rhs = Dictionary(uniqueKeysWithValues:b.projects.map { ($0.id,$0.shown) })
            rows = Set(lhs.keys).union(rhs.keys).map { id in
                ProjectChange(id:id,current:lhs[id] ?? nil,previous:rhs[id] ?? nil)
            }.sorted {
                abs($0.delta) == abs($1.delta) ? $0.id < $1.id : abs($0.delta) > abs($1.delta)
            }
        }
        return DailyComparison(current:a,previous:b,dayBefore:prior,cutoff:today ? now : nil,
                               gap:gap,comparableProviders:comparable,changes:rows,
                               intake:gap == nil ? IntakeBreakdown(current:current,previous:previous) : nil,
                               findings:gap == nil ? UsageFindings(current:a,previous:b) : nil)
    }
}
