import Foundation

/// Dates are inclusive calendar days. Only rows present when the change
/// was reviewed are affected. No rule is created for future imports.
public struct OwnershipQuery: Hashable, Sendable {
    public let provider:Provider
    public let start, end:Date
    public let zone:TimeZone
    public let session:String?
    public init(provider:Provider,start:Date,end:Date,zone:TimeZone,session:String? = nil) {
        self.provider = provider
        self.start = start
        self.end = end
        self.zone = zone
        self.session = session
    }
    public func bounds() throws -> Range<Date> {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = zone
        guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
              let first = cal.dateInterval(of:.day,for:start)?.start,
              let after = cal.dateInterval(of:.day,for:end)?.end, first < after,
              session == nil || (session != "—" && Ledger.aliasOK(session ?? "","S-"))
        else { throw LocalError.invalid }
        return first..<after
    }
}

public struct OwnershipReport: Sendable {
    public struct Group: Identifiable, Sendable {
        public var id:UsageOwner? { owner }
        public let owner:UsageOwner?
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var cumulative = 0
        fileprivate var ids = [String]()
        fileprivate var scopes = Set<String>()
    }
    public let query:OwnershipQuery
    public private(set) var all = ActivityUsage()
    public private(set) var sessions = [String]()
    public private(set) var groups = [Group]()
    public let partial:Bool
    // Only live reports keep this immutable index alive. A different tool
    // must rebuild the cross-date scope evidence even for the same ledger.
    final class Snapshot:Sendable {
        let provider:Provider
        let owners:[String:UsageOwner]
        let bindings:Bindings
        init(_ provider:Provider,_ owners:[String:UsageOwner],_ bindings:Bindings) {
            self.provider = provider
            self.owners = owners
            self.bindings = bindings
        }
    }
    let snapshot:Snapshot
    private var original:[String:UsageOwner] { snapshot.owners }
    // Compare evidence across the tool, even outside the requested dates.
    private struct Identity:Hashable {
        let account, workspace:String
        init(_ owner:UsageOwner) { account = owner.account; workspace = owner.workspace }
    }
    struct Bindings {
        private var scopes = [Identity:Set<String>]()
        mutating func record(_ owner:UsageOwner, scope:String) {
            if scope != "—" { scopes[Identity(owner),default:[]].insert(scope) }
        }
        func conflicts(_ owner:UsageOwner, with proposed:Set<String>) -> Bool {
            proposed.count > 1 || proposed.union(scopes[Identity(owner)] ?? []).count > 1
        }
    }

    public init(ledger:Ledger, query:OwnershipQuery, owners:[String:UsageOwner]) throws {
        guard !ledger.isWindow else { throw LocalError.notPermitted }
        try self.init(page:ledger,query:query,owners:owners,known:nil) { _,_ in }
    }

    // A paged reader supplies every assigned scope (including other dates)
    // plus just the missing days. Do not retain the page or full Entry values.
    init(page:Ledger, query:OwnershipQuery, owners:[String:UsageOwner], known:Snapshot?,
         visitMissing:(Range<Date>,(Entry)->Void) throws -> Void) throws {
        guard !page.demo else { throw LocalError.notPermitted }
        try Task.checkCancellation()
        let bounds = try query.bounds()
        self.query = query
        let p = query.provider
        partial = page.health[p]?.incomplete == true || page.disputes.values.contains(p) ||
            !page.excludedProjects.isEmpty || !page.blocked.isEmpty
        var available = Set<String>(), indexed = [UsageOwner?:Group]()
        var bindings = Bindings(), total = ActivityUsage()
        func add(_ row:Entry) {
            guard row.provider == p else { return }
            let owner = owners[row.id]
            if known == nil, let owner { bindings.record(owner,scope:row.scope) }
            guard bounds.contains(row.date) else { return }
            if row.session != "—" { available.insert(row.session) }
            guard query.session == nil || row.session == query.session else { return }
            total.add(row)
            indexed[owner,default:Group(owner:owner)].usage.add(row)
            if row.series != nil {
                // A snapshot can contain usage before the selected dates.
                indexed[owner]!.cumulative += 1
            } else {
                indexed[owner]!.ids.append(row.id)
                if row.scope != "—" { indexed[owner]!.scopes.insert(row.scope) }
            }
        }
        for (i,row) in page.facts.values.enumerated() {
            if i.isMultiple(of:512) { try Task.checkCancellation() }
            add(row)
        }
        try visitMissing(bounds,add)
        try Task.checkCancellation()
        snapshot = known ?? Snapshot(p,owners,bindings)
        all = total
        sessions = available.sorted()
        groups = indexed.values.sorted { lhs,rhs in
            guard let a = lhs.owner, let b = rhs.owner else { return lhs.owner == nil && rhs.owner != nil }
            return (a.account,a.workspace,a.payer.rawValue) < (b.account,b.workspace,b.payer.rawValue)
        }
    }

    public enum Issue:Error { case noChange, conflictingScopes }
    public func preview(from:UsageOwner?, to:UsageOwner?) throws -> OwnershipEdit {
        guard from != to, let group = groups.first(where:{ $0.owner == from }), !group.ids.isEmpty
        else { throw Issue.noChange }
        if let to, snapshot.bindings.conflicts(to,with:group.scopes) {
            throw Issue.conflictingScopes
        }
        var proposed = original
        for (i,id) in group.ids.enumerated() {
            if i.isMultiple(of:512) { try Task.checkCancellation() }
            proposed[id] = to
        }
        return OwnershipEdit(query:query,from:from,to:to,count:group.ids.count,
                             skipped:group.cumulative,prior:original,next:proposed)
    }
}

public struct OwnershipEdit:Sendable {
    public let query:OwnershipQuery
    public let from, to:UsageOwner?
    public let count, skipped:Int
    public let prior, next:[String:UsageOwner]
    public var reversed:Self {
        Self(query:query,from:to,to:from,count:count,skipped:skipped,prior:next,next:prior)
    }
}
