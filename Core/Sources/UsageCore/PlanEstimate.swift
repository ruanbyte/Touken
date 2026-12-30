import Foundation

/// A single user-assigned subscription cycle. Never retains a second copy
/// of the usage rows or a payment record.
public struct PlanEstimate: Sendable {
    public struct Request: Equatable, Sendable {
        public let sheet: RateSheet
        public let asOf: Date
        public let plan: SubscriptionSplit.Destination
        public let choices: [String:SubscriptionSplit.Destination]

        public init(sheet: RateSheet, asOf: Date, plan: SubscriptionSplit.Destination,
                    choices: [String:SubscriptionSplit.Destination]) {
            self.sheet = sheet
            self.asOf = asOf
            self.plan = plan
            self.choices = choices
        }
    }

    public let request: Request
    public private(set) var prices: RateComparison
    private var daily = [Date:Decimal]()
    private var sessions = Set<String>()
    public var activeDays: Int { daily.count }
    public var sessionCount: Int { sessions.count }

    init(_ request: Request, start: Date) throws {
        self.request = request
        prices = try RateComparison(.init(sheet:request.sheet,asOf:request.asOf,period:.cycle),start:start)
    }

    mutating func add(_ row: Entry, sessionID: String, day: Date) {
        guard row.date >= prices.start, request.choices[sessionID] == request.plan else { return }
        sessions.insert(sessionID)
        // An unpriced day counts as activity, but cannot advance the
        // break-even date. The rate breakdown keeps its exact coverage gaps.
        daily[day,default:0] += prices.add(row,historicalAmount:true) ?? 0
    }

    private func payment(_ cents:Int, _ currency:String) -> Decimal? {
        guard cents > 0, currency == request.sheet.rows.first?.currency else { return nil }
        return Decimal(cents) / 100
    }

    public func breakEvenDay(paidCents:Int, currency:String) -> Date? {
        guard let paid = payment(paidCents,currency) else { return nil }
        var running = Decimal.zero
        for (day,value) in daily.sorted(by: { $0.key < $1.key }) {
            running += value
            if running >= paid { return day }
        }
        return nil
    }

    /// Known historical subtotal only. Missing rates remain explicit gaps
    /// even when the current sheet would price those records.
    public func comparison(paidCents:Int, currency:String) -> (difference:Decimal,multiple:Decimal)? {
        guard let paid = payment(paidCents,currency), let historical = prices.historical.amount else { return nil }
        return (historical - paid, historical / paid)
    }
}
