import Foundation

/// One immutable statement snapshot. All money is in hundredths of the
/// selected currency. App usage estimates never enter this calculation.
public struct MonthlyBudget: Sendable {
    public struct Scope: Hashable, Sendable {
        public let service, account, workspace, currency: String
        fileprivate init(_ row: StatementCSV.Row) {
            service = row.service
            account = row.account
            workspace = row.workspace
            currency = row.currency
        }
    }
    public struct Key: Hashable, Sendable {
        public let scope: Scope
        public let month: String
    }
    public struct Pending: Sendable {
        public fileprivate(set) var count = 0
        public fileprivate(set) var charges = 0, refunds = 0, unknownPayer = 0
        fileprivate mutating func add(_ other:Self) {
            count += other.count
            charges += other.charges
            refunds += other.refunds
            unknownPayer += other.unknownPayer
        }
    }
    public struct Month: Identifiable, Sendable {
        public let id: Key
        public let asOf: String
        public fileprivate(set) var latest: String
        public fileprivate(set) var rows = 0
        public fileprivate(set) var api = 0, refunds = 0, subscription = 0
        public fileprivate(set) var company = 0, estimates = 0
        public fileprivate(set) var pending = 0, unknown = 0
        public fileprivate(set) var personalAPIRows = 0
        public fileprivate(set) var pendingAPI = 0
        public fileprivate(set) var outstanding = Pending()
        public fileprivate(set) var earlierOutstanding = Pending()
        public fileprivate(set) var priorRefunds = 0
        public fileprivate(set) var chargeRows = 0
        public var remainingCredit: Int { max(0,-spent) }
        public func remainingBudget(_ limit:Int) -> Int { max(0,limit - max(0,spent)) }
        public var spent: Int { api - refunds }
        fileprivate var completedAPI = 0
        fileprivate let days: Int
        fileprivate let elapsed: Int
        public enum Pause: Sendable { case historical, tooEarly, pending, earlierPending, unknownPayer, missing, refundsOnly }
        public var pause: Pause? {
            guard id.month == String(asOf.prefix(7)) else { return .historical }
            guard pendingAPI == 0 else { return .pending }
            guard earlierOutstanding.count == 0 else { return .earlierPending }
            guard unknown == 0 else { return .unknownPayer }
            if personalAPIRows > 0 && chargeRows == 0 { return .refundsOnly }
            guard elapsed >= 7 else { return .tooEarly }
            guard personalAPIRows > 0 else { return .missing }
            return nil
        }

        /// Project whole, completed local dates only. Do not project one-off
        /// refunds or reduce a forecast below the already-posted net amount.
        public func forecast(confirmedThroughYesterday: Bool) -> Int? {
            guard confirmedThroughYesterday, pause == nil else { return nil }
            let trend = (completedAPI * days + elapsed/2) / elapsed
            let remaining = days - elapsed - 1
            let postedPlusFuture = api + (completedAPI * remaining + elapsed/2) / elapsed
            return max(0,max(trend,postedPlusFuture) - refunds)
        }
    }
    public let months: [Month]
    public let duplicates: Int
    public let count: Int
    public let asOf: String
    public let firstDate, lastDate: String

    public func isCurrent(now:Date = Date(), zone:TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let date = calendar.dateComponents([.year,.month,.day],from:now)
        return asOf == String(format:"%04d-%02d-%02d",date.year ?? 0,date.month ?? 0,date.day ?? 0)
    }

    /// The nearest recorded earlier month, which may not be the previous calendar month.
    private let preceding: [Key:Int]
    public func earlier(than key:Key) -> Month? { preceding[key].map { months[$0] } }

    /// Resolve only current-month overages. Looking at the list never consumes
    /// an alert or combines currencies. The page handles one scope at a time.
    public func overBudgetIndices(_ limits:Limits, saved:BudgetPreferences) -> [Int] {
        months.indices.filter { i in
            let m = months[i]
            guard m.pause != .historical,
                  let cap = limits[m.id.scope] ?? saved[m.id.scope] else { return false }
            return m.spent > cap
        }
    }

    private struct Charge: Hashable {
        let scope: Scope
        let id: String
    }

    public init(_ statement: StatementCSV, now: Date = Date(), zone: TimeZone = .current) throws {
        if let line = statement.workspaceConflictLine { throw StatementCSV.Issue.workspaceSpelling(line) }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year,.month,.day],from:now)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let days = calendar.range(of:.day,in:.month,for:now)?.count,
              let first = statement.rows.map(\.date).min(), let last = statement.rows.map(\.date).max()
        else { throw LocalError.invalid }
        let today = String(format:"%04d-%02d-%02d",year,month,day)
        asOf = today
        firstDate = first
        lastDate = last
        count = statement.rows.count
        duplicates = statement.duplicates
        var groups: [Key:Month] = [:]
        var sources: [Charge:StatementCSV.Row] = [:]
        for row in statement.rows {
            guard row.date <= today else { throw StatementCSV.Issue.invalid(row.line) }
            sources[Charge(scope:Scope(row),id:row.id)] = row
        }
        for row in statement.rows {
            let key = Key(row:row)
            let scope = key.scope
            var group = groups[key] ?? Month(id:key,asOf:today,latest:row.date,days:days,elapsed:day-1)
            group.latest = max(row.date,group.latest)
            group.rows += 1
            let refund = row.kind == "refund"
            guard let origin = refund ? sources[Charge(scope:scope,id:row.refundOf)] : row else { throw LocalError.invalid }
            let source = origin.kind
            let amount = refund ? -row.cents : row.cents
            if row.payer == "unknown" { group.unknown += 1 }
            if row.status == "pending" {
                group.pending += 1
                if source == "api", row.payer != "company" {
                    group.outstanding.count += 1
                    if row.payer == "unknown" { group.outstanding.unknownPayer += 1 }
                    else {
                        group.pendingAPI += 1
                        if refund { group.outstanding.refunds += row.cents }
                        else { group.outstanding.charges += row.cents }
                    }
                }
            } else if source == "estimate" {
                group.estimates += amount
            } else if row.payer == "company" {
                group.company += amount
            } else if row.payer == "personal" {
                if source == "subscription" {
                    group.subscription += amount
                } else if source == "api" {
                    group.personalAPIRows += 1
                    if refund {
                        group.refunds += row.cents
                        if !origin.date.hasPrefix(key.month) { group.priorRefunds += row.cents }
                    } else {
                        group.chargeRows += 1
                        group.api += amount
                        if row.date < today { group.completedAPI += amount }
                    }
                }
            }
            groups[key] = group
        }
        var ordered = groups.values.sorted {
            let a = $0.id, b = $1.id
            if a.month != b.month { return a.month > b.month }
            let x = a.scope, y = b.scope
            return (x.service,x.account,x.workspace,x.currency) < (y.service,y.account,y.workspace,y.currency)
        }
        // Oldest to newest. Pending entries may still post in a later month.
        // They affect forecast confidence only, never the posted amount.
        var prior = [Key:Int](), latest = [Scope:Int](), open = [Scope:Pending]()
        for i in ordered.indices.reversed() {
            let key = ordered[i].id, scope = key.scope
            prior[key] = latest[scope]
            latest[scope] = i
            ordered[i].earlierOutstanding = open[scope] ?? Pending()
            open[scope,default:Pending()].add(ordered[i].outstanding)
        }
        months = ordered
        preceding = prior
    }

    public enum Warning: Hashable, Sendable { case actual, projected }
    public struct Limits: Sendable {
        var limits: [Scope:Int] = [:]
        var delivered: [Key:Set<Warning>] = [:]
        public init() {}
        public subscript(scope: Scope) -> Int? { limits[scope] }

        /// A change of amount does not create a second budget for this payer.
        public mutating func set(_ text: String?, for scope: Scope) throws {
            guard let text else { limits[scope] = nil; return }
            guard let value = StatementCSV.amount(text), value > 0 else { throw LocalError.invalid }
            limits[scope] = value
        }

        public func status(_ month: Month, confirmed: Bool) -> Warning? {
            guard let limit = limits[month.id.scope], month.personalAPIRows > 0 else { return nil }
            if month.spent > limit { return .actual }
            if let projection = month.forecast(confirmedThroughYesterday:confirmed), projection > limit { return .projected }
            return nil
        }

        /// A page-local notice. Never authorizes or schedules a system alert.
        public mutating func nextNotice(_ month: Month, confirmed: Bool) -> Warning? {
            guard month.pause != .historical, let warning = status(month,confirmed:confirmed),
                  delivered[month.id,default:[]].insert(warning).inserted else { return nil }
            return warning
        }
    }
}

extension MonthlyBudget.Key {
    public init(row:StatementCSV.Row) {
        self.init(scope:MonthlyBudget.Scope(row),month:String(row.date.prefix(7)))
    }
}
