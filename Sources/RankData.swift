import Foundation

// Keep aggregation off the main actor. A row may have a reliable total without
// a reliable split. Never add a missing zero placeholder to a known amount.
struct RankPart {
    private(set) var value = 0
    private(set) var known = 0

    mutating func add(_ amount: Int?) {
        guard let amount, amount >= 0 else { return }
        value += amount
        known += 1
    }
}

struct RankTotals {
    var cost:PreviewQuery.Cost?
    private(set) var count = 0
    private(set) var hasArchiveTime = false
    private(set) var amount = RankPart()
    private(set) var raw = RankPart()
    // Keep both totals even when showing all tokens. Subtracting the known
    // reads from the raw total would treat every missing read as zero.
    private(set) var netAmount = RankPart()
    private(set) var input = RankPart()
    // Cache writes belong to input on the four-card overview. The combined
    // amount can still be exact when only the write split is unavailable.
    private(set) var inputWithWrite = RankPart()
    private(set) var read = RankPart()
    private(set) var written = RankPart()
    private(set) var output = RankPart()

    var complete: Bool { count > 0 && amount.known == count }

    var recordedDenominator: Int? { complete && amount.value > 0 ? amount.value : nil }

    mutating func add(_ row: MeasureRow, amount value: Int?, pricing:CostContext?=nil) {
        pricing?.add(row,to:&cost)
        count += 1
        hasArchiveTime = hasArchiveTime || row.archiveTime
        amount.add(value)
        raw.add(row.total)
        if row.missing.isEmpty { input.add(row.input) }
        if row.missing.isDisjoint(with: [.input, .read, .output]) {
            inputWithWrite.add(row.total - row.read - row.output)
        }
        if !row.missing.contains(.read), row.read >= 0, row.read <= row.total {
            read.add(row.read)
            netAmount.add(row.total - row.read)
        }
        if !row.missing.contains(.write) { written.add(row.write) }
        if !row.missing.contains(.output) { output.add(row.output) }
    }
}

struct RankGroup: Identifiable {
    let id: String
    var totals = RankTotals()
    var clients = Set<Int>()
    var models = Set<String>()
    var latest = Date.distantPast
    // Absent keys represent gaps. A measured zero remains an explicit point.
    var spark = [Int: Int]()
}

struct RankList {
    let groups: [RankGroup]
    let amount: RankPart
    let count: Int
    private let largestMeasured: Int

    var complete: Bool { count > 0 && amount.known == count }

    // A complete set of fields cannot establish coverage of an unread source.
    var denominator: Int { complete ? amount.value : 0 }
    func denominator(sourceIncomplete:Bool) -> Int { sourceIncomplete ? 0 : denominator }

    // Unknown rows are never assigned zero or a percentage. Keep a visual
    // comparison of measured amounts on a single scale when a total is missing.
    func barFraction(_ totals: RankTotals) -> Double? {
        let scale = complete ? denominator : largestMeasured
        guard totals.amount.known > 0, scale > 0 else { return nil }
        return Double(totals.amount.value) / Double(scale)
    }

    init(_ groups: [RankGroup]) {
        var sum = RankPart(), count = 0, largest = 0
        for item in groups {
            sum.merge(item.totals.amount)
            largest = max(largest,item.totals.amount.value)
            count += item.totals.count
        }
        largestMeasured = largest
        self.amount = sum
        self.count = count
        self.groups = groups.sorted { lhs, rhs in
            let a = lhs.totals, b = rhs.totals
            if a.complete != b.complete { return a.complete }
            if a.complete && a.amount.value != b.amount.value { return a.amount.value > b.amount.value }
            return lhs.id < rhs.id
        }
    }

    // Keep unnamed records visible and out of the combined "Other models" slice.
    func modelDonutGroups(selected: String?) -> [RankGroup] {
        var top = Array(groups.prefix(4))
        if top.count == 4, !top.contains(where: { RankKind.isUnspecified($0.id) }),
           let unnamed = groups.dropFirst(4).first(where: { RankKind.isUnspecified($0.id) }) {
            top[3] = unnamed
        }
        return preview(limit: 4, selected: selected, ordered: top)
    }

    // Never lose the selected comparison when it falls below the visible rows.
    func preview(limit: Int, selected: String?, ordered:[RankGroup]? = nil) -> [RankGroup] {
        var items = Array((ordered ?? groups).prefix(limit))
        if let selected, !items.isEmpty, !items.contains(where: { $0.id == selected }),
           let choice = groups.first(where: { $0.id == selected }) {
            items.append(choice)
        }
        return items
    }
}

private extension RankPart {
    mutating func merge(_ other: RankPart) {
        known += other.known
        value += other.value
    }
}

struct RankData {
    let totals: RankTotals
    let projects: RankList
    let models: RankList
    let sources: RankList
    let dates: [Date]
    let net: Bool
    let period: Int
    let custom: Bool

    static func build(rows: [Event], projects: [Event], models: [Event], range: PeriodRange, net: Bool, pricing:CostContext?=nil) -> RankData {
        // Use elapsed hours in a day and calendar dates for longer periods.
        // Do not assume 24 local hours, 30-day months, or 365-day years.
        let cal = calendar
        let step=range.trendUnit
        var dates = range.rollingHours.map(\.lowerBound), t = range.start
        while !range.isLast24Hours && t < range.endExclusive {
            dates.append(t)
            // Custom ranges can start mid-month. The next column starts
            // on the first of the following month, not the same day next month.
            let boundary = PeriodRange.bucket(t,unit:step,calendar:cal)?.end
            guard let next = boundary, next > t else { break }
            t = next
        }

        func grouped(_ events: [Event], project: Bool) -> RankList {
            var groups = [RankGroup](), slots = [String: Int]()
            var bucket = dates.count - 1
            for e in events {
                let id = project ? e.project : e.model
                let idx = slots[id, default: groups.count]
                if idx == groups.count {
                    slots[id] = idx
                    groups.append(RankGroup(id: id))
                }
                let value = e.amount(net: net)
                groups[idx].totals.add(e.row, amount: value, pricing:pricing)
                groups[idx].latest = max(groups[idx].latest, e.row.date)
                if project { groups[idx].models.insert(e.model) }
                // A missing net amount cannot contribute to a project's displayed total.
                if !project || value != nil { groups[idx].clients.insert(e.client) }
                guard let value, !dates.isEmpty, e.row.date >= range.start, e.row.date < range.endExclusive else { continue }
                // Snapshot rows are newest first. Also handle unsorted test inputs.
                while bucket > 0 && dates[bucket] > e.row.date { bucket -= 1 }
                while bucket + 1 < dates.count && dates[bucket + 1] <= e.row.date { bucket += 1 }
                groups[idx].spark[bucket, default: 0] += value
            }
            return RankList(groups)
        }

        var totals = RankTotals()
        var sources = [Int: RankGroup]()
        for e in rows {
            let value = e.amount(net: net)
            totals.add(e.row, amount: value, pricing:pricing)
            sources[e.client, default: RankGroup(id: String(e.client))].totals.add(e.row, amount: value, pricing:pricing)
        }
        return RankData(totals: totals,
                        projects: grouped(projects, project: true),
                        models: grouped(models, project: false),
                        sources: RankList(Array(sources.values)), dates: dates, net: net, period: range.plotPeriod, custom: range.isCustom || range.isAllTime)
    }
}
