import Foundation

/// Two non-overlapping local windows, with the same counting basis and
/// selected provider. Only project labels, dates and counts leave the sampler.
public struct PeriodComparison: Sendable {
    public enum Kind: Hashable, Sendable { case week, month }
    public struct Query: Equatable, Sendable {
        public let kind: Kind
        public let through, now: Date
        public let zone: TimeZone
        public let provider: Provider?
        public let net: Bool
        public let project: String?

        public init(kind:Kind, through:Date, now:Date, zone:TimeZone,
                    provider:Provider?, net:Bool, project:String? = nil) {
            self.kind = kind
            self.through = through
            self.now = now
            self.zone = zone
            self.provider = provider
            self.net = net
            self.project = project
        }
    }

    public struct Side: Sendable, Equatable {
        public let start, last: Date
        public let cutoff: Date?
        public let recordedDays, dayCount: Int
        public let shown: Int?
    }
    public enum Gap: Sendable { case shortMonth, empty, excluded, partial, coverage, cache, unequalDay, future }
    public struct Change: Identifiable, Sendable, Equatable {
        public let id: String
        public let current, previous: Int?
        // No records for a project on one side is distinct from measured zero.
        public var delta:Int { (current ?? 0) - (previous ?? 0) }
    }
    public struct Detail: Identifiable, Sendable, Equatable {
        public let id: Date
        public let current: Bool
        public let shown: Int
    }

    public let current, previous: Side
    public let incompleteSources: [Provider]
    public let gap: Gap?
    public let changes: [Change]
    public let details: [Detail]
    /// Follows the selected project in detail mode, all projects otherwise.
    public let intake: IntakeBreakdown?
    public let increase, decrease: Int
    public var delta:Int? {
        guard gap == nil, let a = current.shown, let b = previous.shown else { return nil }
        return a-b
    }
}

struct PeriodSampler {
    typealias Report = PeriodComparison

    private struct Window {
        let start, last, end: Date
        let cutoff: Date?
        let dates: [Date]
        let excluded, clockChange: Bool
        var usage = ActivityUsage()
        var recorded = Set<Date>()
        var scopes = [Provider:Set<String>]()
        var projects = [String:Int]()
        var daily = [Date:Int]()
        var intake = IntakeBreakdown.Side()

        init(first:Date, last:Date, cutoff:Date?, calendar:Calendar, book:Ledger,
             provider:Provider?) throws {
            var cursor = first, days = [Date]()
            var blocked = false, shifted = false
            while cursor <= last {
                guard let day = calendar.dateInterval(of:.day,for:cursor),
                      day.start == cursor, day.end > cursor, days.count < 31 else { throw LocalError.invalid }
                days.append(cursor)
                if day.duration != 86400 { shifted = true }
                if !book.dayExclusions(on:cursor,provider:provider,zone:calendar.timeZone).isEmpty { blocked = true }
                cursor = day.end
            }
            guard days.last == last else { throw LocalError.invalid }
            self.start = first
            self.last = last
            self.end = cursor
            self.cutoff = cutoff
            self.dates = days
            self.excluded = blocked
            self.clockChange = shifted
        }

        var buckets:ClosedRange<Int> {
            HistoryIndex.bucket(start)...HistoryIndex.bucket(end.addingTimeInterval(-1))
        }

        mutating func add(_ row:Entry, project:String, query:Report.Query) {
            guard row.date >= start, row.date < end, cutoff.map({ row.date <= $0 }) ?? true else { return }
            var lo = 0, hi = dates.count
            while lo + 1 < hi {
                let mid = (lo + hi) / 2
                if dates[mid] <= row.date { lo = mid } else { hi = mid }
            }
            let date = dates[lo]
            recorded.insert(date)
            usage.add(row)
            scopes[row.provider,default:[]].insert(row.scope)
            if let amount = row.shown(net:query.net) {
                projects[project,default:0] += amount
                if query.project == nil || query.project == project { intake.add(row,amount:amount) }
                if query.project == project { daily[date,default:0] += amount }
            }
        }

        func side(net:Bool) -> Report.Side {
            .init(start:start,last:last,cutoff:cutoff,recordedDays:recorded.count,
                  dayCount:dates.count,shown:usage.shown(net:net))
        }
    }

    private let query:Report.Query
    private let groups:ProjectGroups
    private let incomplete:[Provider]
    private var current, previous: Window
    private var future:Bool
    private let shortMonth:Bool
    var buckets:Set<Int> { Set(current.buckets).union(previous.buckets) }

    init(book:Ledger, query:Report.Query) throws {
        try Task.checkCancellation()
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = query.zone
        let valid = -86400.0...253402300799.0
        guard query.through != .distantFuture, query.now != .distantFuture,
              valid.contains(query.through.timeIntervalSince1970), valid.contains(query.now.timeIntervalSince1970),
              let final = cal.dateInterval(of:.day,for:query.through) else { throw LocalError.invalid }
        let today = cal.isDate(query.through,inSameDayAs:query.now)
        let start, priorStart, priorLast:Date
        switch query.kind {
        case .week:
            guard let a = cal.date(byAdding:.day,value:-6,to:final.start),
                  let b = cal.date(byAdding:.day,value:-13,to:final.start),
                  let c = cal.date(byAdding:.day,value:-7,to:final.start) else { throw LocalError.invalid }
            start = cal.startOfDay(for:a)
            priorStart = cal.startOfDay(for:b)
            priorLast = cal.startOfDay(for:c)
            shortMonth = false
        case .month:
            guard let month = cal.dateInterval(of:.month,for:query.through),
                  let prior = cal.dateInterval(of:.month,for:month.start.addingTimeInterval(-1)),
                  let lengths = cal.range(of:.day,in:.month,for:prior.start) else { throw LocalError.invalid }
            let day = cal.component(.day,from:query.through)
            var parts = cal.dateComponents([.year,.month],from:prior.start)
            parts.day = min(day,lengths.count)
            guard let date = cal.date(from:parts), date >= prior.start, date < month.start else { throw LocalError.invalid }
            start = month.start
            priorStart = prior.start
            priorLast = cal.startOfDay(for:date)
            shortMonth = day > lengths.count
        }
        // If either window crosses a clock change, still show local subtotals
        // but suppress the comparison. Never include the unmatched tail of
        // the previous month in a month-to-date comparison.
        let priorCutoff:Date?
        if today && !shortMonth {
            guard let offset = cal.dateComponents([.day],from:final.start,to:priorLast).day,
                  let date = cal.date(byAdding:.day,value:offset,to:query.now),
                  cal.isDate(date,inSameDayAs:priorLast) else { throw LocalError.invalid }
            priorCutoff = date
        } else { priorCutoff = nil }
        self.query = query
        self.groups = book.groups
        self.incomplete = book.sourceStates(provider:query.provider,rows:[]).filter(\.incomplete).map(\.id)
        self.current = try Window(first:start,last:final.start,cutoff:today ? query.now : nil,
                                  calendar:cal,book:book,provider:query.provider)
        self.previous = try Window(first:priorStart,last:priorLast,cutoff:priorCutoff,
                                   calendar:cal,book:book,provider:query.provider)
        self.future = final.start > query.now
    }

    mutating func add(_ row:Entry) {
        guard query.provider == nil || row.provider == query.provider,
              row.date >= previous.start, row.date < current.end else { return }
        if row.date > query.now { future = true; return }
        let project = groups.resolve(row.project)
        if row.date >= current.start { current.add(row,project:project,query:query) }
        else { previous.add(row,project:project,query:query) }
    }

    mutating func addLoaded(_ book:Ledger) throws {
        for (index,row) in book.facts.values.enumerated() {
            if index.isMultiple(of:512) { try Task.checkCancellation() }
            add(row)
        }
    }

    private var gap:Report.Gap? {
        if shortMonth { return .shortMonth }
        if current.excluded || previous.excluded { return .excluded }
        if current.clockChange || previous.clockChange || current.dates.count != previous.dates.count { return .unequalDay }
        if !incomplete.isEmpty { return .partial }
        if future { return .future }
        if current.recorded.count != current.dates.count || previous.recorded.count != previous.dates.count { return .empty }
        if current.scopes != previous.scopes { return .coverage }
        if query.net && (current.usage.cached == nil || previous.usage.cached == nil) { return .cache }
        return nil
    }

    func result() throws -> Report {
        try Task.checkCancellation()
        let reason = gap
        var changes = [Report.Change](), details = [Report.Detail]()
        var increase = 0, decrease = 0
        if reason == nil {
            let keys = Set(current.projects.keys).union(previous.projects.keys)
            changes.reserveCapacity(keys.count)
            for (index,id) in keys.enumerated() {
                if index.isMultiple(of:512) { try Task.checkCancellation() }
                let row = Report.Change(id:id,current:current.projects[id],previous:previous.projects[id])
                changes.append(row)
                if row.delta > 0 { increase += row.delta } else { decrease += row.delta }
            }
            changes.sort {
                abs($0.delta) == abs($1.delta) ? $0.id < $1.id : abs($0.delta) > abs($1.delta)
            }
            details = current.daily.map { Report.Detail(id:$0.key,current:true,shown:$0.value) }
            details += previous.daily.map { Report.Detail(id:$0.key,current:false,shown:$0.value) }
            details.sort { $0.id > $1.id }
        }
        try Task.checkCancellation()
        return Report(current:current.side(net:query.net),previous:previous.side(net:query.net),
                      incompleteSources:incomplete,gap:reason,changes:changes,details:details,
                      intake:reason == nil ? IntakeBreakdown(current:current.intake,previous:previous.intake) : nil,
                      increase:increase,decrease:decrease)
    }
}

extension Ledger {
    public func periodComparison(_ query:PeriodComparison.Query) throws -> PeriodComparison {
        var sampler = try PeriodSampler(book:self,query:query)
        if let history, sampler.buckets.subtracting(history.loaded).contains(where:{ history.ids[$0] != nil }) {
            throw LocalError.invalid
        }
        try sampler.addLoaded(self)
        return try sampler.result()
    }
}
