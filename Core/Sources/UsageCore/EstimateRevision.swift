import Foundation

/// A report contains no tool or price labels. Keep the selected sheet in
/// memory only after verifying its digest and the referenced price rows.
public struct ReviewedEstimate: Sendable {
    public let report: SavedEstimate
    fileprivate let sheet: RateSheet?
    public var verified: Bool { sheet != nil }

    public init(_ report:SavedEstimate, sheet:RateSheet? = nil) throws {
        if let sheet { try report.verify(sheet) }
        self.report = report
        self.sheet = sheet
    }

    public static func read(_ url:URL) throws -> Self { try Self(SavedEstimate.read(url)) }
    public func checking(_ url:URL) throws -> Self { try Self(report,sheet:RateSheet.read(url)) }
}

public enum EstimateRevision: Sendable {
    public enum Block: Sendable {
        case currency, period, scope, usage, coverage, prices, sheet, tier, rows
    }
    public struct Change: Sendable {
        public let oldRow, newRow: Int
        public let category: String
        public let tokens: Int
        public let oldPrice, newPrice, delta: Decimal
    }
    case unavailable(Block)
    case matched(difference:Decimal, changes:[Change])

    private struct Key: Hashable {
        let tool: Provider
        let label: String
        let from, until: Date
        init(_ row:RateSheet.Rate) {
            tool = row.provider
            label = row.model
            from = row.effective
            until = row.until
        }
    }

    // Compare recorded subtotals only. The files cannot establish that the
    // same accounts or individual calls underlie equal aggregate quantities.
    public static func compare(_ left:ReviewedEstimate, _ right:ReviewedEstimate) throws -> Self {
        let a = left.report, b = right.report
        guard a.currency == b.currency else { return .unavailable(.currency) }
        guard a.period == b.period, a.startInclusiveUTC == b.startInclusiveUTC,
              a.endExclusiveUTC == b.endExclusiveUTC, a.days == b.days else { return .unavailable(.period) }
        guard a.scope == b.scope else { return .unavailable(.scope) }
        guard a.records == b.records, a.totalTokens == b.totalTokens else { return .unavailable(.usage) }
        guard a.recordedDays == b.recordedDays, a.incompleteSources == 0, b.incompleteSources == 0,
              a.excludedDays == 0, b.excludedDays == 0 else { return .unavailable(.coverage) }
        guard let old = a.historical.amount, let new = b.historical.amount,
              a.historical.unpricedRecords == 0, b.historical.unpricedRecords == 0 else {
            return .unavailable(.prices)
        }
        guard let original = left.sheet, let revised = right.sheet else { return .unavailable(.sheet) }
        guard original.rows.first?.channel == revised.rows.first?.channel,
              original.rows.first?.tier == revised.rows.first?.tier else { return .unavailable(.tier) }

        var lookup = [Key:SavedEstimate.Line]()
        for line in b.historical.lines {
            let key = Key(revised.rows[line.csvRow-2])
            guard lookup.updateValue(line,forKey:key) == nil else { return .unavailable(.rows) }
        }
        var changes = [Change]()
        for first in a.historical.lines {
            try Task.checkCancellation()
            let key = Key(original.rows[first.csvRow-2])
            guard let second = lookup.removeValue(forKey:key) else { return .unavailable(.rows) }
            guard first.records == second.records else { return .unavailable(.usage) }
            for name in ["input","read","write","output","blended"] {
                guard let before = first.components[name], let after = second.components[name],
                      before.tokens == after.tokens else { return .unavailable(.usage) }
                guard before.tokens > 0, before.perMillion != after.perMillion else { continue }
                changes.append(Change(oldRow:first.csvRow,newRow:second.csvRow,category:name,
                    tokens:before.tokens,oldPrice:before.perMillion,newPrice:after.perMillion,
                    delta:after.amount - before.amount))
            }
        }
        guard lookup.isEmpty, changes.reduce(Decimal.zero,{ $0 + $1.delta }) == new-old else {
            return .unavailable(.rows)
        }
        return .matched(difference:new-old,changes:changes)
    }
}
