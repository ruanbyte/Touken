import Foundation

public enum RateReportReason: String, CaseIterable, Sendable {
    case initial, missingRatesAdded, correctedRates
}

extension UsagePeriods {
    /// Separate from backup. Only fixed keys, numbers, UTC boundaries, currency
    /// and a sheet reference cross this boundary. Never serialize a ledger row.
    public func rateReport(reason: RateReportReason, net: Bool) throws -> Data {
        guard let prices, let rate = prices.request.sheet.rows.first else { throw LocalError.invalid }
        let request = prices.request
        let summary = self[request.period]
        let period: String
        switch request.period {
        case .month: period = "month"
        case .cycle: period = "cycle"
        case .custom: period = "custom"
        }
        let clock = ISO8601DateFormatter()
        clock.timeZone = TimeZone(secondsFromGMT:0)
        func money(_ value: Decimal?) -> Any {
            guard let value else { return NSNull() }
            return NSDecimalNumber(decimal:value).stringValue
        }
        func component(_ tokens: Int, _ price: Decimal) -> [String:Any] {
            ["tokens":tokens, "perMillion":money(price), "amount":money(Decimal(tokens) * price / 1_000_000)]
        }
        func estimate(_ value: RateComparison.Estimate) throws -> [String:Any] {
            var lines = [[String:Any]]()
            for (index, r) in request.sheet.rows.enumerated() {
                guard let line = value.lines[r] else { continue }
                try Task.checkCancellation()
                lines.append([
                    "csvRow":index+2, "effectiveUTC":clock.string(from:r.effective), "untilUTC":clock.string(from:r.until),
                    "records":line.count, "tokens":line.total, "amount":money(line.amount),
                    "components":[
                        "input":component(line.input,r.input), "read":component(line.read,r.read),
                        "write":component(line.write,r.write), "output":component(line.output,r.output),
                        "blended":component(line.blended,r.input)
                    ]
                ])
            }
            // Group unknown identifiers by reason, never by their raw value.
            var skipped = [String:ActivityUsage]()
            for (gap, usage) in value.gaps {
                skipped[gap.reason.rawValue,default:ActivityUsage()].combine(usage)
            }
            let gaps = skipped.sorted { $0.key < $1.key }.map { reason, usage -> [String:Any] in
                ["reason":reason, "records":usage.count, "tokens":usage.total ?? 0]
            }
            return ["amount":money(value.amount), "pricedRecords":value.priced.count,
                    "pricedTokens":value.priced.total ?? 0, "unpricedRecords":value.unpriced.count,
                    "unpricedTokens":value.unpriced.total ?? 0, "lines":lines, "gaps":gaps]
        }
        let comparison: [String:Any] = [
            "tokens":prices.common.total ?? 0, "records":prices.common.count,
            "historicalAmount":money(prices.commonHistorical), "currentAmount":money(prices.commonCurrent),
            "difference":money(prices.difference)
        ]
        let displayed: Any = summary.usage.shown(net:net).map { $0 as Any } ?? NSNull()
        let payload: [String:Any] = [
            "schema":"token-counter.rate-estimate.v1", "reason":reason.rawValue, "estimateOnly":true,
            "currency":rate.currency, "normalizedSheetSHA256":request.sheet.normalizedSHA256,
            "period":period, "startInclusiveUTC":clock.string(from:summary.start),
            "endExclusiveUTC":clock.string(from:end), "repriceAtUTC":clock.string(from:request.asOf),
            "scope":provider == nil ? "allTools" : "oneTool",
            "days":summary.dayCount, "recordedDays":summary.recordedDays, "excludedDays":summary.excludedDays,
            "incompleteSources":incompleteSources.count,
            "partial":!incompleteSources.isEmpty || summary.excludedDays > 0 || summary.dayCount > summary.recordedDays,
            "records":summary.usage.count, "totalTokens":summary.usage.total ?? 0,
            "excludesCacheReadsForDisplay":net, "displayedTokens":displayed,
            "historical":try estimate(prices.historical), "current":try estimate(prices.current),
            "comparison":comparison
        ]
        try Task.checkCancellation()
        return try JSONSerialization.data(withJSONObject:payload,options:[.sortedKeys,.prettyPrinted])
    }
}
