import Foundation

/// Aggregates from the same local rows as the day view. Missing days have no
/// value. One missing cache count invalidates the net total and its rankings.
public struct WeekReport {
    public struct Day: Identifiable, Equatable, Sendable {
        public let id: Date
        public let count: Int
        public let shown: Int?
        public let excludedTools: [Provider]
        public let missingCache: [Provider]
        public var hasExclusions: Bool { !excludedTools.isEmpty }
        public enum Reading: Equatable, Sendable {
            case empty, unknown, subtotal(Int), recorded(Int)
        }
        public let reading: Reading
        public var barValue: Int? {
            if case .recorded(let value) = reading { return value }
            return nil
        }
    }

    public struct Peak<Key> {
        /// A tie has a known value but no single winner.
        public let key: Key?
        public let value: Int
    }

    public let days: [Day]
    public let fullDayChange: ChangePreview
    // Source health is not dated. Never guess which day lost records.
    public let incompleteSources: [Provider]
    public var canRank: Bool { incompleteSources.isEmpty && !hasExclusions && shown != nil }
    public let total, cached, shown: Int?
    public let missingCache: [Provider]
    public let project: Peak<String>?
    public let tool: Peak<Provider>?
    public let hour: Peak<Int>?

    public var recordedDays: Int { days.filter { $0.count > 0 }.count }
    public var hasExclusions: Bool { days.contains { !$0.excludedTools.isEmpty } }
    public var count: Int { days.reduce(0) { $0 + $1.count } }
}

private struct WeekSpan: Sendable {
    let starts: [Date]
    let end: Date

    init(ending day: Date, calendar: Calendar) {
        starts = (-6...0).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: day).map { calendar.startOfDay(for: $0) }
        }
        end = calendar.dateInterval(of: .day, for: day)?.end ?? day
    }

    func index(_ date: Date) -> Int? {
        guard date >= (starts.first ?? end), date < end else { return nil }
        return starts.lastIndex(where: { $0 <= date })
    }
}

private struct DaySum: Sendable {
    var missing = Set<Provider>()
    var count = 0
    var total = 0
    var cached: Int? = 0

    mutating func add(_ row: Entry) {
        count += 1
        total += row.total
        if let read = row.cached { cached? += read }
        else { cached = nil; missing.insert(row.provider) }
    }

    func shown(net: Bool) -> Int? {
        guard count > 0 else { return nil }
        return net ? cached.map { total - $0 } : total
    }

    func day(_ date: Date, net: Bool, excluded: [Provider], incomplete: Bool) -> WeekReport.Day {
        let value = shown(net: net)
        let reading: WeekReport.Day.Reading
        if let value {
            reading = incomplete || !excluded.isEmpty ? .subtotal(value) : .recorded(value)
        } else {
            reading = count == 0 ? .empty : .unknown
        }
        return WeekReport.Day(id:date, count:count, shown:value, excludedTools:excluded,
                              missingCache:Provider.allCases.filter(missing.contains), reading:reading)
    }
}

/// Seven local days, including the whole ending day just like WeekReport.
/// Contains no rows, project names, session IDs or account identifiers.
public struct PanelWeek: Sendable {
    private struct Bucket: Sendable {
        let excluded: [Provider]
        var all = DaySum()
        var tools = [Provider:DaySum]()
    }
    private let span: WeekSpan
    private let incomplete: Set<Provider>
    private var buckets: [Bucket]
    private var comparisons = [Provider?: (full:ChangePreview, net:ChangePreview)]()
    public var endingDay:Date? { buckets.isEmpty ? nil : span.starts.last }
    public func change(provider:Provider?, net:Bool) -> ChangePreview? {
        guard let item = comparisons[provider] else { return nil }
        return net ? item.net : item.full
    }

    mutating func finish(_ sampler:ChangeSampler) {
        guard buckets.count == 7 else { return }
        for tool in [nil] + Provider.allCases.map(Optional.some) {
            let excluded = buckets.suffix(2).contains { day in
                tool.map(day.excluded.contains) ?? !day.excluded.isEmpty
            }
            let partial = tool.map(incomplete.contains) ?? !incomplete.isEmpty
            comparisons[tool] = (sampler.result(provider:tool,net:false,incomplete:partial,excluded:excluded),
                                 sampler.result(provider:tool,net:true,incomplete:partial,excluded:excluded))
        }
    }

    init(book: Ledger, ending day: Date, calendar: Calendar) {
        span = WeekSpan(ending:day, calendar:calendar)
        incomplete = Set(book.sourceStates(provider:nil, rows:[]).filter(\.incomplete).map(\.id))
        buckets = span.starts.map { Bucket(excluded:book.dayExclusions(on:$0, zone:calendar.timeZone)) }
    }

    var utcDays: Set<Int> {
        guard let first = span.starts.first, first < span.end else { return [] }
        return Set(HistoryIndex.bucket(first)...HistoryIndex.bucket(span.end.addingTimeInterval(-1)))
    }

    mutating func add(_ row: Entry, sampling changes:inout ChangeSampler) {
        guard let i = span.index(row.date) else { return }
        changes.add(row)
        buckets[i].all.add(row)
        buckets[i].tools[row.provider, default:DaySum()].add(row)
    }

    public func days(provider: Provider?, net: Bool) -> [WeekReport.Day] {
        let partial = provider.map(incomplete.contains) ?? !incomplete.isEmpty
        return zip(span.starts, buckets).map { date, bucket in
            let sum = provider.map { bucket.tools[$0] ?? DaySum() } ?? bucket.all
            let excluded = bucket.excluded.filter { provider == nil || $0 == provider }
            return sum.day(date, net:net, excluded:excluded, incomplete:partial)
        }
    }

    fileprivate init(resident book: Ledger, ending day: Date, calendar: Calendar) {
        self.init(book:book, ending:day, calendar:calendar)
        if let history = book.history, utcDays.subtracting(history.loaded).contains(where: { history.ids[$0] != nil }) {
            buckets.removeAll()
            return
        }
        var changes = ChangeSampler(ending:day,throughNow:true,calendar:calendar)
        for row in book.facts.values { add(row,sampling:&changes) }
        finish(changes)
    }
}

extension Ledger {
    /// Use LocalVault.panelWeek for windowed history. An incomplete resident
    /// window cannot distinguish a cold day from a genuinely empty day.
    public func panelWeek(ending day: Date, calendar: Calendar = .current) -> PanelWeek {
        PanelWeek(resident:self, ending:day, calendar:calendar)
    }

    /// Read the ledger once. Keep day boundaries in calendar time so a short
    /// or long local day still includes exactly the same records as board(on:).
    public func weekReport(ending day: Date, provider: Provider? = nil, net: Bool = false,
                           calendar: Calendar = .current) -> WeekReport {
        let span = WeekSpan(ending:day, calendar:calendar)
        var sums = Array(repeating: DaySum(), count: span.starts.count)
        var projects = [String: Int]()
        var tools = [Provider: Int]()
        var hours = [Int: Int]()
        var missing = Set<Provider>()

        var changes = ChangeSampler(ending:day,throughNow:false,calendar:calendar)
        var previousTime:Date?, previousHour = 0
        for row in facts.values where provider == nil || row.provider == provider {
            guard let index = span.index(row.date) else { continue }
            sums[index].add(row)
            changes.add(row)
            if row.cached == nil { missing.insert(row.provider) }
            guard let value = row.shown(net: net) else { continue }
            projects[groups.resolve(row.project), default: 0] += value
            tools[row.provider, default: 0] += value
            if previousTime != row.date {
                previousTime = row.date
                previousHour = calendar.component(.hour, from:row.date)
            }
            hours[previousHour,default:0] += value
        }

        let incomplete = sourceStates(provider:provider, rows:[]).filter(\.incomplete).map(\.id)
        let days = zip(span.starts, sums).map { date, sum -> WeekReport.Day in
            let excluded = dayExclusions(on:date,provider:provider,zone:calendar.timeZone)
            return sum.day(date, net:net, excluded:excluded, incomplete:!incomplete.isEmpty)
        }
        let total = days.contains { $0.count > 0 } ? sums.reduce(0) { $0 + $1.total } : nil
        let cached = total != nil && missing.isEmpty ? sums.compactMap(\.cached).reduce(0, +) : nil
        let shown = net ? total.flatMap { value in cached.map { value - $0 } } : total

        func peak<Key>(_ values: [Key: Int]) -> WeekReport.Peak<Key>? {
            guard incomplete.isEmpty, let shown, shown > 0, let leader = values.max(by: { $0.value < $1.value }) else { return nil }
            let tied = values.contains { $0.key != leader.key && $0.value == leader.value }
            return WeekReport.Peak(key: tied ? nil : leader.key, value: leader.value)
        }

        let pair = changes.result(provider:provider,net:net,incomplete:!incomplete.isEmpty,
                                  excluded:days.suffix(2).contains(where:\.hasExclusions))
        return WeekReport(days: days, fullDayChange:pair, incompleteSources: incomplete, total: total, cached: cached, shown: shown,
                          missingCache: Provider.allCases.filter { missing.contains($0) },
                          project: peak(projects), tool: peak(tools), hour: peak(hours))
    }
}
