import Foundation

/// Codex usage by exact log label and local day. No session identifiers or
/// underlying records survive the query. Day details use the ordinary board.
public struct ModelPeriod: Sendable {
    public struct Day: Sendable {
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var parts = [UsagePurpose:ActivityUsage]()
    }
    public struct Label: Sendable {
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var parts = [UsagePurpose:ActivityUsage]()
        public fileprivate(set) var days = [Date:Day]()
        public fileprivate(set) var snapshots = 0

        fileprivate mutating func add(_ row:Entry, day:Date) {
            usage.add(row)
            parts[row.purpose,default:ActivityUsage()].add(row)
            days[day,default:Day()].usage.add(row)
            days[day]?.parts[row.purpose,default:ActivityUsage()].add(row)
            if row.series != nil { snapshots += 1 }
        }
    }

    public let start, last, end:Date
    public let partial:Bool
    public private(set) var byLabel = [String:Label]()
    /// Hints have no measured usage. Only dates of retained hints are included.
    public private(set) var reviewDays = [String:Set<Date>]()
    public private(set) var multipleScopes = false
    public private(set) var unassigned = false
    private let starts:[Date]
    private var dates = Set<Date>()
    public var recordedDays:Int { dates.count }
    private var firstScope:String?
    public var labels:[String] {
        byLabel.keys.sorted {
            let a = byLabel[$0]?.usage.total ?? 0, b = byLabel[$1]?.usage.total ?? 0
            return a == b ? $0 < $1 : a > b
        } + reviewDays.keys.filter { byLabel[$0] == nil }.sorted()
    }

    init(_ book:Ledger, ending day:Date, days:Int, calendar:Calendar) throws {
        guard days == 7 || days == 30, day.timeIntervalSince1970.isFinite,
              let interval = calendar.dateInterval(of:.day,for:day) else { throw LocalError.invalid }
        last = interval.start
        end = interval.end
        // Follow civil boundaries through DST and fractional UTC offsets.
        var boundaries = [interval.start]
        for _ in 1..<days {
            guard let previous = calendar.dateInterval(of:.day,for:boundaries.last!.addingTimeInterval(-1)),
                  previous.start < boundaries.last!, previous.end == boundaries.last else { throw LocalError.invalid }
            boundaries.append(previous.start)
        }
        starts = boundaries.reversed()
        start = starts[0]
        let h = book.health[.codex] ?? Health()
        partial = h.incomplete ||
            book.disputes.values.contains(.codex) || book.activityLimited ||
            boundaries.contains { !book.dayExclusions(on:$0,provider:.codex,zone:calendar.timeZone).isEmpty }
        if book.activity.hasReviews {
            for task in book.taskSummaries() where task.provider == .codex {
                for turn in task.turns {
                    for (name,stamp) in turn.reviews where name != "—" && stamp >= start && stamp < end {
                        reviewDays[name,default:[]].insert(calendar.startOfDay(for:stamp))
                    }
                }
            }
        }
    }

    var buckets:Set<Int> {
        Set(HistoryIndex.bucket(start)...HistoryIndex.bucket(end.addingTimeInterval(-1)))
    }

    mutating func add(_ row:Entry) {
        guard row.provider == .codex, row.date >= start, row.date < end,
              let stamp = starts.last(where:{ $0 <= row.date }) else { return }
        if firstScope == nil { firstScope = row.scope }
        if firstScope != row.scope { multipleScopes = true }
        if row.scope == "—" { unassigned = true }
        dates.insert(stamp)
        byLabel[row.model ?? "—",default:Label()].add(row,day:stamp)
    }

    mutating func addLoaded(_ book:Ledger) throws {
        for (i,row) in book.facts.values.enumerated() {
            if i.isMultiple(of:512) { try Task.checkCancellation() }
            add(row)
        }
    }
}

extension Ledger {
    public func modelPeriod(ending day:Date, days:Int, calendar:Calendar) throws -> ModelPeriod {
        var period = try ModelPeriod(self,ending:day,days:days,calendar:calendar)
        if let history, period.buckets.subtracting(history.loaded).contains(where:{ history.ids[$0] != nil }) {
            throw LocalError.invalid
        }
        try period.addLoaded(self)
        return period
    }
}
