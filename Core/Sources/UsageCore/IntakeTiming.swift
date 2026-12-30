import Foundation

/// Local evidence about the first accepted measurement. The date of the
/// usage is never changed. No import timestamp or pause interval is stored.
public enum IntakeTiming:Int, CaseIterable, Codable, Sendable {
    case sameDay, later, backfill, uncertain, unknown
}

struct IntakeClassifier {
    let now, today:Date
    private var gaps:[Range<Date>] = []

    init(now:Date, today:Date, approved:[CollectionPolicy.Gap]) throws {
        self.now = now
        self.today = today
        guard approved.count <= 4096 else { throw LocalError.invalid }
        for gap in approved.sorted(by:{ $0.from < $1.from }) {
            guard gap.from <= gap.until else { throw LocalError.invalid }
            if gap.from == gap.until { continue }
            if let last = gaps.last, last.upperBound >= gap.from {
                gaps[gaps.count - 1] = last.lowerBound..<max(last.upperBound,gap.until)
            } else { gaps.append(gap.from..<gap.until) }
        }
    }

    func timing(_ row:Entry) -> IntakeTiming {
        if row.date > now { return .unknown }
        if let first = gaps.first, row.date >= first.lowerBound {
            // The cumulative counter may span either boundary. Only events
            // with individual timestamps can be classified as paused usage.
            if row.series != nil { return .uncertain }
            var low = 0, high = gaps.count
            while low+1 < high {
                let mid = (low+high)/2
                if gaps[mid].lowerBound <= row.date { low = mid } else { high = mid }
            }
            if gaps[low].contains(row.date) { return .backfill }
        }
        return row.date < today ? .later : .sameDay
    }
}
