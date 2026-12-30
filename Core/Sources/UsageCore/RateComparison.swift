import Foundation

/// One selected period, priced twice against the same immutable sheet.
/// No account, project or payment attribution is inferred from a rate.
public struct RateComparison: Sendable {
    public struct Request: Equatable, Sendable {
        public let sheet: RateSheet
        public let asOf: Date
        public let period: UsagePeriods.Kind
        public init(sheet: RateSheet, asOf: Date, period: UsagePeriods.Kind) {
            self.sheet = sheet
            self.asOf = asOf
            self.period = period
        }
    }

    public enum Reason: String, Sendable { case noLabel, snapshot, noRate, incomplete }
    public struct Gap: Hashable, Sendable {
        public let provider: Provider
        public let model: String?
        public let reason: Reason
    }

    /// A missing category is not a measured zero. Only a remainder whose
    /// possible components share one price may enter the blended column.
    public struct Line: Sendable {
        public let rate: RateSheet.Rate
        public fileprivate(set) var count = 0
        public fileprivate(set) var input = 0, read = 0, write = 0, output = 0, blended = 0
        public var total: Int { input + read + write + output + blended }
        public var amount: Decimal {
            let ordinary = Decimal(input + blended) * rate.input
            let cached = Decimal(read) * rate.read + Decimal(write) * rate.write
            return (ordinary + cached + Decimal(output) * rate.output) / 1_000_000
        }
        fileprivate mutating func add(_ row:Entry, remainder:Int) {
            count += 1
            read += row.cached ?? 0
            write += row.written ?? 0
            output += row.output ?? 0
            if row.cached == nil || row.written == nil || row.output == nil { blended += remainder }
            else { input += remainder }
        }
    }
    public struct Estimate: Sendable {
        public fileprivate(set) var priced = ActivityUsage(), unpriced = ActivityUsage()
        public fileprivate(set) var lines: [RateSheet.Rate:Line] = [:]
        public fileprivate(set) var gaps: [Gap:ActivityUsage] = [:]
        public var amount: Decimal? {
            guard priced.count > 0 else { return nil }
            return lines.values.reduce(Decimal.zero) { $0 + $1.amount }
        }
        fileprivate mutating func skip(_ row:Entry, _ reason:Reason) {
            let gap = Gap(provider:row.provider,model:row.model,reason:reason)
            gaps[gap,default:ActivityUsage()].add(row)
            unpriced.add(row)
        }
        fileprivate mutating func price(_ row:Entry, at rate:RateSheet.Rate?, remainder:Int) -> Bool {
            guard let rate else { skip(row,.noRate); return false }
            if remainder > 0 && ((row.cached == nil && rate.read != rate.input) ||
                                 (row.written == nil && rate.write != rate.input) ||
                                 (row.output == nil && rate.output != rate.input)) {
                skip(row,.incomplete)
                return false
            }
            priced.add(row)
            lines[rate,default:Line(rate:rate)].add(row,remainder:remainder)
            return true
        }
    }

    public let request: Request
    public let start: Date
    public private(set) var historical = Estimate(), current = Estimate()
    public private(set) var common = ActivityUsage()
    private var matchedThen: [RateSheet.Rate:Line] = [:]
    private var matchedNow: [RateSheet.Rate:Line] = [:]
    var commonHistorical: Decimal? {
        common.count > 0 ? matchedThen.values.reduce(Decimal.zero) { $0 + $1.amount } : nil
    }
    var commonCurrent: Decimal? {
        common.count > 0 ? matchedNow.values.reduce(Decimal.zero) { $0 + $1.amount } : nil
    }
    public var difference: Decimal? {
        guard let old = commonHistorical, let new = commonCurrent else { return nil }
        return new - old
    }

    init(_ request: Request, start:Date) throws {
        guard request.asOf.timeIntervalSince1970.isFinite else { throw LocalError.invalid }
        self.request = request
        self.start = start
    }

    // UsagePeriods already enforces tool and exclusive upper bound.
    @discardableResult
    mutating func add(_ row: Entry, historicalAmount: Bool = false) -> Decimal? {
        guard row.date >= start else { return nil }
        guard row.series == nil else {
            historical.skip(row,.snapshot)
            current.skip(row,.snapshot)
            return nil
        }
        guard let label = row.model, !row.modelLabelRejected else {
            historical.skip(row,.noLabel)
            current.skip(row,.noLabel)
            return nil
        }
        let remainder = row.total - (row.cached ?? 0) - (row.written ?? 0) - (row.output ?? 0)
        let old = request.sheet.rate(for:row.provider,model:label,at:row.date)
        let new = request.sheet.rate(for:row.provider,model:label,at:request.asOf)
        let past = historical.price(row,at:old,remainder:remainder)
        let future = current.price(row,at:new,remainder:remainder)
        if past, future, let old, let new {
            common.add(row)
            matchedThen[old,default:Line(rate:old)].add(row,remainder:remainder)
            matchedNow[new,default:Line(rate:new)].add(row,remainder:remainder)
        }
        // The subscription view needs daily subtotals. Reuse the same
        // coverage decision and component math without summing all lines.
        guard historicalAmount, past, let old else { return nil }
        var line = Line(rate:old)
        line.add(row,remainder:remainder)
        return line.amount
    }
}
