import Foundation

/// The dashboard and popover need a difference, not two more resident Boards.
public struct ChangePreview: Sendable, Equatable {
    public let current, previous: Int?
    public let cutoff: Date?
    public let gap: DailyComparison.Gap?
    public var delta: Int? {
        guard gap == nil, let current, let previous else { return nil }
        return current - previous
    }
}

/// A streaming comparison for the last two buckets of a seven-day window.
/// Scope identifiers are used only during aggregation and are never published.
struct ChangeSampler: Sendable {
    private struct Side: Sendable {
        var total:Int?
        var net:Int? = 0
        var scopes = Set<String>()

        mutating func add(_ row:Entry) {
            total = (total ?? 0) + row.total
            if let cached = row.cached { net? += row.total - cached } else { net = nil }
            scopes.insert(row.scope)
        }

        func shown(_ excluding:Bool) -> Int? {
            total == nil || !excluding ? total : net
        }
    }

    private struct Pair: Sendable {
        var current = Side()
        var previous = Side()
        var future = false
    }

    private var pairs = [Provider:Pair]()
    private let start, yesterday:Date
    private let through, priorThrough: Date?
    private let sameLength:Bool

    init(ending day:Date, throughNow:Bool, calendar:Calendar) {
        let prior = calendar.date(byAdding:.day,value:-1,to:day) ?? day
        start = calendar.startOfDay(for:day)
        yesterday = calendar.startOfDay(for:prior)
        through = throughNow ? day : nil
        priorThrough = throughNow ? prior : nil
        sameLength = calendar.dateInterval(of:.day,for:day)?.duration == calendar.dateInterval(of:.day,for:prior)?.duration
    }

    mutating func add(_ row:Entry) {
        // Caller has restricted rows to the selected week.
        if row.date >= start {
            if let through, row.date > through { pairs[row.provider,default:Pair()].future = true }
            else { pairs[row.provider,default:Pair()].current.add(row) }
        } else if row.date >= yesterday && (priorThrough.map { row.date <= $0 } ?? true) {
            pairs[row.provider,default:Pair()].previous.add(row)
        }
    }

    func result(provider:Provider?, net:Bool, incomplete:Bool, excluded:Bool) -> ChangePreview {
        var current:Int?, prior:Int?
        var sameScope = true, future = false, missingA = false, missingB = false
        for (tool, pair) in pairs where provider == nil || provider == tool {
            if pair.current.scopes != pair.previous.scopes { sameScope = false }
            if pair.future { future = true }
            if let value = pair.current.shown(net) { current = (current ?? 0) + value }
            else if pair.current.total != nil { missingA = true }
            if let value = pair.previous.shown(net) { prior = (prior ?? 0) + value }
            else if pair.previous.total != nil { missingB = true }
        }
        let gap = DailyComparison.reason(excluded:excluded,sameLength:sameLength,partial:incomplete,
                                         future:future,empty:(current == nil && !missingA) || (prior == nil && !missingB),
                                         sameScope:sameScope,missingCache:missingA || missingB)
        return ChangePreview(current:missingA ? nil : current,previous:missingB ? nil : prior,cutoff:through,gap:gap)
    }
}
