import Foundation

/// Three overlapping views of the same local records. A renewal day is
/// a calendar boundary only. It cannot establish subscription ownership.
public struct UsagePeriods: Sendable {
    public struct Query: Equatable, Sendable {
        public let through, customStart: Date
        public let renewalDay: Int
        public let renewalMonth: Int?
        public let pricing: RateComparison.Request?
        public let planPricing: PlanEstimate.Request?
        public let otherRenewalDay: Int?
        public let provider: Provider?
        public let zone: TimeZone
        public init(through: Date, customStart: Date, renewalDay: Int, provider: Provider?, zone: TimeZone,
                    renewalMonth: Int? = nil, otherRenewalDay: Int? = nil, pricing: RateComparison.Request? = nil,
                    planPricing: PlanEstimate.Request? = nil) {
            self.pricing = pricing
            self.planPricing = planPricing
            self.otherRenewalDay = otherRenewalDay
            self.through = through
            self.customStart = customStart
            self.renewalDay = renewalDay
            self.renewalMonth = renewalMonth
            self.provider = provider
            self.zone = zone
        }
    }

    public enum Kind: Int, CaseIterable, Sendable { case month, cycle, custom }
    public struct Day: Identifiable, Sendable {
        public let id: Date
        public let excluded: Bool
        public fileprivate(set) var usage = ActivityUsage()
    }
    public struct Summary: Sendable {
        public let start: Date
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var recordedDays = 0
        public fileprivate(set) var excludedDays = 0
        public fileprivate(set) var snapshots = 0
        public fileprivate(set) var dayCount = 0
        public fileprivate(set) var exampleCost: Double?
    }

    public private(set) var prices: RateComparison?
    /// Separate from whole-period reports and their exports.
    public var planEstimate: PlanEstimate? { split?.estimate }
    public private(set) var split: SubscriptionSplit?
    public private(set) var splitHasExclusions = false
    public let last: Date
    public let incompleteSources: [Provider]
    let provider: Provider?
    let end: Date
    private var days: [Day] = []  // newest first
    private var summaries: [Summary]
    public subscript(kind: Kind) -> Summary { summaries[kind.rawValue] }
    public func days(in kind: Kind) -> ArraySlice<Day> { days.prefix(self[kind].dayCount) }

    init(book: Ledger, query: Query) throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = query.zone
        let valid = -86400.0...Date().addingTimeInterval(86400).timeIntervalSince1970
        guard valid.contains(query.through.timeIntervalSince1970),
              valid.contains(query.customStart.timeIntervalSince1970),
              (1...31).contains(query.renewalDay),
              let final = cal.dateInterval(of:.day, for:query.through),
              let month = cal.dateInterval(of:.month, for:query.through) else { throw LocalError.invalid }
        let custom = cal.startOfDay(for:query.customStart)
        guard custom <= final.start else { throw LocalError.invalid }
        func cycleStart(_ day:Int, month:Int? = nil) throws -> Date {
            guard let boundary = ManualSubscription.boundary(day:day,month:month,on:final.start,
                                                             calendar:cal,upcoming:false) else { throw LocalError.invalid }
            return boundary
        }
        if query.renewalMonth != nil {
            guard query.provider != nil, query.otherRenewalDay == nil else { throw LocalError.invalid }
        }
        let cycle = try cycleStart(query.renewalDay,month:query.renewalMonth)
        if let other = query.otherRenewalDay {
            guard query.provider != nil else { throw LocalError.invalid }
            split = try SubscriptionSplit(startA:cycle,startB:cycleStart(other),pricing:query.planPricing)
        } else if query.planPricing != nil {
            throw LocalError.invalid
        }
        last = final.start
        end = final.end
        provider = query.provider
        let tools = query.provider.map { [$0] } ?? Provider.allCases
        let conflicts = Set(book.disputes.values)
        incompleteSources = tools.filter { tool in
            let h = book.health[tool] ?? Health()
            return h.incomplete || conflicts.contains(tool)
        }
        summaries = [month.start, cycle, custom].map { Summary(start:$0) }
        if let pricing = query.pricing {
            guard split == nil else { throw LocalError.invalid }
            prices = try RateComparison(pricing,start:summaries[pricing.period.rawValue].start)
        }
        let earliest = min(month.start, split?.start ?? cycle, custom)
        var cursor = end
        while cursor > earliest {
            if days.count.isMultiple(of:64) { try Task.checkCancellation() }
            guard let day = cal.dateInterval(of:.day, for:cursor.addingTimeInterval(-1)),
                  day.start < cursor, day.end == cursor, day.start >= earliest else { throw LocalError.invalid }
            cursor = day.start
            let excluded = !book.dayExclusions(on:cursor,provider:provider,zone:query.zone).isEmpty
            if excluded, let split, cursor >= split.start { splitHasExclusions = true }
            days.append(Day(id:cursor,excluded:excluded))
            for i in summaries.indices where cursor >= summaries[i].start {
                summaries[i].dayCount += 1
                if excluded { summaries[i].excludedDays += 1 }
            }
        }
    }

    var buckets: Set<Int> {
        guard let first = days.last else { return [] }
        return Set(HistoryIndex.bucket(first.id)...HistoryIndex.bucket(end.addingTimeInterval(-1)))
    }

    mutating func add(_ row: Entry) {
        guard provider == nil || provider == row.provider, row.date < end,
              let earliest = days.last?.id, row.date >= earliest else { return }
        prices?.add(row)
        var lo = 0, hi = days.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if days[mid].id > row.date { lo = mid + 1 } else { hi = mid }
        }
        split?.add(row,day:days[lo].id)
        let first = days[lo].usage.count == 0
        days[lo].usage.add(row)
        for i in summaries.indices where lo < summaries[i].dayCount {
            if first { summaries[i].recordedDays += 1 }
            if row.series != nil { summaries[i].snapshots += 1 }
            if summaries[i].usage.count == 0 { summaries[i].exampleCost = 0 }
            if let cost = row.cost { summaries[i].exampleCost? += cost }
            else { summaries[i].exampleCost = nil }
            summaries[i].usage.add(row)
        }
    }

    mutating func addLoaded(_ book: Ledger) throws {
        for (offset, row) in book.facts.values.enumerated() {
            if offset.isMultiple(of:512) { try Task.checkCancellation() }
            add(row)
        }
    }
}

extension Ledger {
    public func usagePeriods(_ query: UsagePeriods.Query) throws -> UsagePeriods {
        var result = try UsagePeriods(book:self,query:query)
        if let history, result.buckets.subtracting(history.loaded).contains(where:{ history.ids[$0] != nil }) {
            throw LocalError.invalid
        }
        try result.addLoaded(self)
        return result
    }
}
