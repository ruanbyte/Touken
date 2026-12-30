import Foundation

/// An in-memory what-if for one tool. No session is assigned by similarity,
/// project, or tool name. The caller owns the selections for this report only.
public struct SubscriptionSplit: Sendable {
    public enum Destination: String, Sendable { case a, b, api }
    public struct Session: Identifiable, Sendable {
        public let id, session: String
        fileprivate let scope: String
        public fileprivate(set) var usage = ActivityUsage()
        fileprivate var beforeA = ActivityUsage(), beforeB = ActivityUsage()
        fileprivate var inA = ActivityUsage(), inB = ActivityUsage()
    }
    public struct Totals: Sendable {
        public fileprivate(set) var a = ActivityUsage(), b = ActivityUsage(), api = ActivityUsage()
        public fileprivate(set) var unknown = ActivityUsage(), prior = ActivityUsage(), all = ActivityUsage()
        public fileprivate(set) var conflicts: Set<Destination> = []
    }

    public let startA, startB: Date
    public var start: Date { min(startA,startB) }
    public static let limit = 2048
    public private(set) var overLimit = false
    public private(set) var sessions: [Session] = []
    private var indices: [String:Int] = [:]
    private var all = ActivityUsage(), unassignable = ActivityUsage()

    private var candidate: PlanEstimate?

    init(startA: Date, startB: Date, pricing: PlanEstimate.Request?) throws {
        self.startA = startA
        self.startB = startB
        if let pricing {
            guard pricing.plan != .api else { throw LocalError.invalid }
            if pricing.choices.count <= Self.limit && pricing.choices.values.contains(pricing.plan) {
                candidate = try PlanEstimate(pricing,start:pricing.plan == .a ? startA : startB)
            }
        }
    }

    // Read only after aggregating both in-memory and cold rows. A late
    // conflict or overflow must invalidate the whole provisional price.
    var estimate: PlanEstimate? {
        guard let candidate, !overLimit else { return nil }
        let request = candidate.request
        guard request.choices.keys.allSatisfy({ indices[$0] != nil }) else { return nil }
        let totals = totals(request.choices)
        let target = request.plan == .a ? totals.a : totals.b
        guard !totals.conflicts.contains(request.plan), target.count > 0 else { return nil }
        return candidate
    }

    // UsagePeriods filters provider and the exclusive upper bound first.
    mutating func add(_ row: Entry, day: Date) {
        guard row.date >= start else { return }
        all.add(row)
        guard !overLimit else { return }
        guard row.session != "—", !row.session.isEmpty, row.series == nil else {
            unassignable.add(row)
            return
        }
        // Ledger scopes and session aliases are already local pseudonyms.
        let key = row.scope + "/" + row.session
        let i: Int
        if let index = indices[key] {
            i = index
        } else {
            guard sessions.count < Self.limit else {
                // Never present a nondeterministic first N as the full list.
                overLimit = true
                candidate = nil
                indices = [:]
                sessions = []
                return
            }
            i = sessions.count
            indices[key] = i
            sessions.append(Session(id:key,session:row.session,scope:row.scope))
        }
        sessions[i].usage.add(row)
        candidate?.add(row,sessionID:key,day:day)
        if row.date < startA { sessions[i].beforeA.add(row) } else { sessions[i].inA.add(row) }
        if row.date < startB { sessions[i].beforeB.add(row) } else { sessions[i].inB.add(row) }
    }

    public func totals(_ choices: [String:Destination]) -> Totals {
        var result = Totals()
        result.all = all
        result.unknown = overLimit ? all : unassignable
        var scopes: [Destination:String] = [:]
        for item in sessions {
            guard let plan = choices[item.id], plan != .api else { continue }
            if let prior = scopes[plan], prior != item.scope { result.conflicts.insert(plan) }
            scopes[plan] = item.scope
        }
        for item in sessions {
            guard let plan = choices[item.id], !result.conflicts.contains(plan) else {
                result.unknown.combine(item.usage)
                continue
            }
            switch plan {
            case .a:
                result.a.combine(item.inA)
                result.prior.combine(item.beforeA)
            case .b:
                result.b.combine(item.inB)
                result.prior.combine(item.beforeB)
            case .api:
                result.api.combine(item.usage)
            }
        }
        return result
    }
}
