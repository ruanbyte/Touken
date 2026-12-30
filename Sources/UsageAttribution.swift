import Foundation

// Inspection is local to a chart, not a filter. Hold opaque keys, never
// display names, so a drill can return to the same row and privacy can reset it.
struct RankInspection {
    var table = false
    var project: String?
    var engine: String?
    var expanded = false
    var detailsExpanded = false

    mutating func inspect(project key: String) {
        project = key
        detailsExpanded = false
    }
}

// Unlike a facet, these rows always match *all* filters. Build intersections
// once in the query task. Never assign all of a multi-project session to its
// first project or infer a model from a neighbouring record.
struct UsageAttribution {
    struct Session: Identifiable {
        let id: String
        let client: Int
        var latest: Date
        var sum = UsageSum([], net: false)
        var cost:PreviewQuery.Cost?
        var archive = false
    }
    struct Distribution {
        var sessions: [Session] = []
        var missing = UsageSum([], net: false)
        var missingCost:PreviewQuery.Cost?

        // Sorted by usage. Keep the comparative scale independent from
        // project share, which can be below 1% for every session in a year.
        func relativeUsage(_ item: Session) -> Double {
            guard let peak = sessions.first?.sum.total, peak > 0 else { return 0 }
            return Double(item.sum.total) / Double(peak)
        }
    }
    struct Project: Identifiable {
        let id: String
        let totals: RankTotals
        let models: [String: UsageSum]
        let modelCosts: [String: PreviewQuery.Cost]
        let distribution: Distribution

        // A gap in another source does not invalidate a measured project mix.
        // A missing amount *inside* this project does invalidate that mix.
        var recordedDenominator: Int? { totals.recordedDenominator }
        func denominator(incomplete: Bool) -> Int? { incomplete ? nil : recordedDenominator }
        func topModel(incomplete: Bool = false) -> String? {
            guard denominator(incomplete: incomplete) != nil else { return nil }
            return models.keys.sorted {
                let x = models[$0]!.total, y = models[$1]!.total
                return x == y ? $0 < $1 : x > y
            }.first
        }
        func changes(_ comparison: PeriodComparison?) -> [AttributionChange] {
            AttributionChange.rows(models, comparison?.previousMix[id] ?? [:], byChange: false,
                timed:comparison?.timed.map { ($0.selected.mix[id] ?? [:],$0.reference.mix[id] ?? [:]) })
        }
    }

    let projects: [Project]
    let models: [RankGroup]
    let selectedModel: String?
    let showsSessions: Bool

    init(rows: [Event], ranks: RankData, scope: SelectionScope, pricing:CostContext?=nil) throws {
        let groups = ranks.models.groups.filter { scope.model == nil || scope.model == $0.id }
        models = groups
        selectedModel = scope.model
        // Switch to session distribution for one named model.
        let single = groups.count == 1 && Self.reported(groups[0].id)
        var mix = [String: [String: UsageSum]]()
        var mixCosts = [String:[String:PreviewQuery.Cost]]()
        var sessions = [String: [String: Session]]()
        var missing = [String: UsageSum]()
        var missingCosts = [String:PreviewQuery.Cost]()
        for row in rows {
            try Task.checkCancellation()
            let value = row.amount(net: ranks.net)
            mix[row.project, default: [:]][row.model, default: UsageSum([], net: ranks.net)].add(value)
            // These intersections can span multiple tools. Price the original
            // calls, never allocate a project estimate according to token share.
            if let pricing {
                pricing.add(row.row,to:&mixCosts[row.project,default:[:]][row.model])
            }
            guard single else { continue }
            if let id = row.conversation {
                let date = row.row.date
                var item = sessions[row.project]?[id] ?? Session(id: id, client: row.client, latest: date)
                item.sum.add(value)
                pricing?.add(row.row,to:&item.cost)
                item.latest = max(item.latest, date)
                item.archive = item.archive || row.row.archiveTime
                sessions[row.project, default: [:]][id] = item
            } else {
                missing[row.project, default: UsageSum([], net: ranks.net)].add(value)
                pricing?.add(row.row,to:&missingCosts[row.project])
            }
        }
        // Editor logs can identify a model without exposing any session IDs.
        showsSessions = single && !sessions.isEmpty
        projects = try ranks.projects.groups.compactMap { group in
            try Task.checkCancellation()
            guard let row = mix[group.id] else { return nil }
            var distribution = Distribution()
            if let items = sessions[group.id] {
                distribution.sessions = items.values.sorted { a, b in
                    if a.sum.complete != b.sum.complete { return a.sum.complete }
                    if a.sum.total != b.sum.total { return a.sum.total > b.sum.total }
                    if a.latest != b.latest { return a.latest > b.latest }
                    return a.id < b.id
                }
            }
            if let unassigned = missing[group.id] { distribution.missing = unassigned }
            distribution.missingCost=missingCosts[group.id]
            return Project(id: group.id, totals: group.totals, models: row, modelCosts:mixCosts[group.id] ?? [:], distribution: distribution)
        }
    }

    // All projects share one axis, including rows hidden under Show All.
    // Only the plotting range changes. The denominator remains the project.
    var sessionAxisMaximum: Int {
        let largest = projects.reduce(0.0) { maximum, project in
            guard let total = project.recordedDenominator,
                  let peak = project.distribution.sessions.first else { return maximum }
            return max(maximum, Double(peak.sum.total) * 100 / Double(total))
        }
        return [4, 8, 20, 40, 60, 80].first { Double($0) >= largest } ?? 100
    }

    static func reported(_ name: String) -> Bool {
        !name.isEmpty && name != "—"
    }

    func changes(_ comparison: PeriodComparison?) -> [AttributionChange] {
        // The ranking baseline intentionally ignores its own model filter.
        // Restore it before comparing to the scoped total at the top.
        let current = Dictionary(uniqueKeysWithValues: models.map { ($0.id, UsageSum(totals: $0.totals)) })
        if let comparison, let pair=comparison.timed {
            var fullPrior=[String:UsageSum]()
            for project in comparison.previousMix.values {
                for (id,amount) in project {
                    fullPrior[id,default:UsageSum([],net:false)].merge(amount)
                }
            }
            return AttributionChange.rows(current,fullPrior,byChange:true,timed:(pair.selected.models,pair.reference.models))
        }
        let before = (comparison?.baseline.models ?? [:]).filter { selectedModel == nil || $0.key == selectedModel }
        return AttributionChange.rows(current, before, byChange: true)
    }

    // A single model across many projects can still have offsetting changes.
    // Use scoped intersections because the baseline facet ignores its own key.
    func projectChanges(_ comparison: PeriodComparison?) -> [AttributionChange] {
        guard showsSessions, let engine = models.first?.id else { return [] }
        let current = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, UsageSum(totals: $0.totals)) })
        let before = comparison?.previousMix.compactMapValues { $0[engine] } ?? [:]
        return AttributionChange.rows(current, before, byChange: true, timed: comparison?.timed.map {
            ($0.selected.mix.compactMapValues { $0[engine] },$0.reference.mix.compactMapValues { $0[engine] })
        })
    }

    // The same slots, in the same order, are used across every project.
    // Keep unreported usage separate even when the legend has a long tail.
    enum Slot: Hashable {
        case model(String)
        case other
    }
    func legend(highlight: String? = nil) -> [Slot] {
        let named = models.map(\.id).filter { !$0.isEmpty && $0 != "—" }
        let unknown = models.map(\.id).filter { $0.isEmpty || $0 == "—" }
        var keys = Array(named.prefix(5))
        if let highlight, named.contains(highlight), !keys.contains(highlight) {
            keys[keys.count - 1] = highlight
        }
        var result = keys.map(Slot.model)
        if named.count > keys.count { result.append(.other) }
        return result + unknown.map(Slot.model)
    }
}

extension UsageAttribution.Project {
    func segments(_ slots: [UsageAttribution.Slot], incomplete: Bool = false) -> [Int] {
        guard let amount = denominator(incomplete: incomplete) else { return [] }
        var values = slots.map { item -> Int in
            if case .model(let id) = item { return models[id]?.total ?? 0 }
            return 0
        }
        if let i = slots.firstIndex(of: .other) { values[i] = amount - values.reduce(0, +) }
        return values
    }
}

struct AttributionChange: Identifiable {
    let id: String
    let now: UsageSum?
    let before: UsageSum?

    // The pair itself is optional, as are its two sides. Missing on
    // one side must never fall back to an archive-only full amount.
    var timed: (current:UsageSum?,previous:UsageSum?)? = nil
    var comparedNow:UsageSum? {if let timed {return timed.current};return now}
    var comparedBefore:UsageSum? {if let timed {return timed.previous};return before}

    var delta: Int? {
        guard let now=comparedNow, let before=comparedBefore, now.complete, before.complete else { return nil }
        return now.total - before.total
    }

    var rate: String? {
        guard let delta, let now=comparedNow, let before=comparedBefore, let magnitude = Self.rate(now: now.total, before: before.total) else { return nil }
        if magnitude.first == ">" || magnitude.first == "<" { return magnitude }
        return (delta > 0 ? "+" : "−") + magnitude
    }

    static func rate(now: Int, before: Int) -> String? {
        guard now != before, before > 0 else { return nil }
        let delta = now - before
        let ratio = Double(abs(delta)) / Double(before) * 100
        if ratio < 0.01 { return "<0.01%" }
        if delta < 0, now != 0, ratio >= 99.995 { return ">99.99%" }
        let digits = ratio >= 100 ? 0 : ratio < 1 || (delta < 0 && ratio >= 99.95) ? 2 : 1
        return ratio.formatted(.number.precision(.fractionLength(0...digits))) + "%"
    }

    static func rows(_ current: [String: UsageSum], _ prior: [String: UsageSum], byChange: Bool,
                     timed:([String:UsageSum],[String:UsageSum])? = nil) -> [Self] {
        Set(current.keys).union(prior.keys).map { id in
            Self(id:id, now:current[id], before:prior[id], timed:timed.map {($0.0[id],$0.1[id])})
        }.sorted { a, b in
            if byChange {
                let x = a.delta.map(abs) ?? -1, y = b.delta.map(abs) ?? -1
                if x != y { return x > y }
            }
            if (a.now == nil) != (b.now == nil) { return b.now == nil }
            let x = a.now?.total ?? a.before?.total ?? 0, y = b.now?.total ?? b.before?.total ?? 0
            return x == y ? a.id < b.id : x > y
        }
    }
}

// A common zero and a common scale on both sides, even when every change
// has the same sign. Empty sides keep a little room for the reference line.
struct AttributionAxis {
    let zero: Double
    private let span: Double
    init(_ rows: [AttributionChange]) {
        let values = rows.compactMap(\.delta)
        let decrease = Double(max(0, -(values.min() ?? 0)))
        let increase = Double(max(0, values.max() ?? 0))
        let left = max(decrease, increase / 5)
        span = max(1, left + max(increase, decrease / 5))
        zero = left == 0 ? 0.5 : left / span
    }
    func position(_ delta: Int) -> Double { zero + Double(delta) / span }
}
