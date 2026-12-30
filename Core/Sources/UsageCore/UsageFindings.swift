import Foundation

/// Evidence for the same two windows as DailyComparison. Never sum different
/// observations as though they were separate causes of the change.
public struct UsageFindings: Sendable {
    public struct CacheDrop: Sendable {
        public let previous, current: Double
    }
    public struct HeavyInput: Sendable {
        public let project, session: String
        public let input, output, records: Int
    }
    public let doubled: Bool
    public let cacheDrop: CacheDrop?
    public let heavyInput: HeavyInput?

    private static func cacheShare(_ board: Board) -> Double? {
        // The denominator includes all input, even in the net display.
        guard let total = board.total, let output = board.outputTokens,
              let cached = board.cached, total - output >= 10_000 else { return nil }
        return Double(cached) / Double(total - output)
    }

    private struct Key: Hashable {
        let project, session: String
    }
    private struct Inputs {
        var input = 0, output = 0, records = 0
        var complete = true

        mutating func add(_ row:Entry, net:Bool) {
            guard let amount = row.shown(net:net), let generated = row.output else {
                complete = false
                return
            }
            input += amount - generated
            output += generated
            records += 1
        }
    }

    // Adapted from CodeBurn src/optimize.ts findContextBloatCandidates (MIT).
    // Use the selected token basis for this day's project/session slice,
    // without the original pricing weights. Ledger session aliases already
    // include the provider and scope. Never pool unlinked records.
    private static func largestInput(_ board: Board) -> HeavyInput? {
        guard let total = board.shown, total >= 75_000 else { return nil }
        var sessions = [Key:Inputs]()
        for row in board.rows where row.session != "—" {
            let key = Key(project:row.project,session:row.session)
            sessions[key,default:Inputs()].add(row,net:board.excluding)
        }
        var best: HeavyInput?
        var bestScore = 0
        for (key, values) in sessions {
            guard values.complete, values.input >= 75_000,
                  values.input / max(1,values.output) >= 25 else { continue }
            let score = values.input - 15 * values.output
            if let best, score < bestScore || (score == bestScore &&
                (key.project,key.session) >= (best.project,best.session)) { continue }
            bestScore = score
            best = HeavyInput(project:key.project,session:key.session,input:values.input,
                              output:values.output,records:values.records)
        }
        return best
    }

    init?(current:Board,previous:Board) {
        guard let a = current.shown, let b = previous.shown else { return nil }
        let sampled = current.rows.count >= 3 && previous.rows.count >= 3
        doubled = sampled && b > 0 && a - b >= max(b,10_000)
        if sampled, let old = Self.cacheShare(previous), let new = Self.cacheShare(current),
           old - new >= 0.20 - 1e-12 {
            cacheDrop = CacheDrop(previous:old,current:new)
        } else {
            cacheDrop = nil
        }
        heavyInput = Self.largestInput(current)
        if !doubled && cacheDrop == nil && heavyInput == nil { return nil }
    }
}

extension Board {
    /// Aggregate by local clock hour. A repeated hour on a fall-back day
    /// includes both occurrences. Gaps are distinct from measured zeros.
    public func hourlyUsage(calendar:Calendar) -> [Int?]? {
        guard !partial, excludedTools.isEmpty, shown != nil else { return nil }
        var hours = [Int?](repeating:nil,count:24)
        var interval:DateInterval?
        var hour = 0
        for row in rows {
            guard let value = row.shown(net:excluding) else { return nil }
            if interval == nil || row.date < interval!.start || row.date >= interval!.end {
                interval = calendar.dateInterval(of:.hour,for:row.date)
                hour = calendar.component(.hour,from:row.date)
            }
            hours[hour] = (hours[hour] ?? 0) + value
        }
        return hours
    }
}
