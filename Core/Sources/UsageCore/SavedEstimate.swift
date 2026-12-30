import Foundation

/// Read-only v1 estimate. Only allowlisted values ever leave the decoder.
/// Arithmetic consistency alone cannot authenticate the underlying usage.
public struct SavedEstimate: Sendable {
    public struct Component: Sendable {
        public let tokens: Int
        public let perMillion, amount: Decimal
    }
    public struct Line: Sendable {
        public let csvRow, records, tokens: Int
        public let effectiveUTC, untilUTC: Date
        public let amount: Decimal
        public let components: [String:Component]
    }
    public struct Gap: Sendable, Equatable {
        public let reason: String
        public let records, tokens: Int
    }
    public struct Side: Sendable {
        public let amount: Decimal?
        public let pricedRecords, pricedTokens, unpricedRecords, unpricedTokens: Int
        public let lines: [Line]
        public let gaps: [Gap]
    }
    public struct Comparison: Sendable {
        public let records, tokens: Int
        public let historicalAmount, currentAmount, difference: Decimal?
    }

    public let schema, reason, currency, normalizedSheetSHA256, period, scope: String
    public let estimateOnly, partial, excludesCacheReadsForDisplay: Bool
    public let startInclusiveUTC, endExclusiveUTC, repriceAtUTC: Date
    public let days, recordedDays, excludedDays, incompleteSources, records, totalTokens: Int
    public let displayedTokens: Int?
    public let historical, current: Side
    public let comparison: Comparison

    private static let limit = 8 * 1024 * 1024

    public static func read(_ url:URL) throws -> Self {
        try Self(data:SelectedFile.read(url,extension:"json",limit:limit))
    }

    public init(data:Data) throws {
        try Task.checkCancellation()
        guard data.count <= Self.limit else { throw LocalError.tooLarge }
        let reader = Reader()
        let root = try reader.parse(data)
        schema = try reader.text(root["schema"])
        reason = try reader.text(root["reason"])
        currency = try reader.text(root["currency"])
        normalizedSheetSHA256 = try reader.text(root["normalizedSheetSHA256"])
        period = try reader.text(root["period"])
        scope = try reader.text(root["scope"])
        estimateOnly = try reader.flag(root["estimateOnly"])
        partial = try reader.flag(root["partial"])
        excludesCacheReadsForDisplay = try reader.flag(root["excludesCacheReadsForDisplay"])
        guard schema == "token-counter.rate-estimate.v1", estimateOnly,
              RateReportReason(rawValue:reason) != nil, ["USD","CNY","EUR","GBP"].contains(currency),
              ["month","cycle","custom"].contains(period), ["allTools","oneTool"].contains(scope),
              normalizedSheetSHA256.utf8.count == 64, normalizedSheetSHA256.utf8.allSatisfy({
                  (48...57).contains($0) || (97...102).contains($0)
              }) else { throw LocalError.invalid }

        startInclusiveUTC = try reader.date(root["startInclusiveUTC"])
        endExclusiveUTC = try reader.date(root["endExclusiveUTC"])
        repriceAtUTC = try reader.date(root["repriceAtUTC"])
        days = try reader.count(root["days"],max:period == "custom" ? 100_000 : 32)
        recordedDays = try reader.count(root["recordedDays"],max:days)
        excludedDays = try reader.count(root["excludedDays"],max:days)
        incompleteSources = try reader.count(root["incompleteSources"],max:scope == "oneTool" ? 1 : Provider.allCases.count)
        records = try reader.count(root["records"],max:9_000_000)
        totalTokens = try reader.count(root["totalTokens"],max:records * ImportCounts.limit)
        displayedTokens = root["displayedTokens"] is NSNull ? nil : try reader.count(root["displayedTokens"],max:totalTokens)
        let span = endExclusiveUTC.timeIntervalSince(startInclusiveUTC)
        guard days > 0, span > 0, abs(span - Double(days) * 86400) <= 86400,
              recordedDays <= records, (records == 0) == (recordedDays == 0),
              partial == (recordedDays < days || excludedDays > 0 || incompleteSources > 0),
              records == 0 ? displayedTokens == nil : excludesCacheReadsForDisplay || displayedTokens == totalTokens
        else { throw LocalError.invalid }

        historical = try reader.side(root["historical"],records:records,tokens:totalTokens)
        current = try reader.side(root["current"],records:records,tokens:totalTokens)
        comparison = try reader.comparison(root["comparison"],historical,current)
        guard reader.remainingKeys == 0 else { throw LocalError.invalid }
        var knownRows = [Int:Line]()
        for line in historical.lines {
            guard line.effectiveUTC < endExclusiveUTC, line.untilUTC > startInclusiveUTC else { throw LocalError.invalid }
            knownRows[line.csvRow] = line
        }
        for line in current.lines {
            guard line.effectiveUTC <= repriceAtUTC, line.untilUTC > repriceAtUTC else { throw LocalError.invalid }
            if let other = knownRows[line.csvRow] {
                guard line.effectiveUTC == other.effectiveUTC, line.untilUTC == other.untilUTC,
                      line.components.mapValues(\.perMillion) == other.components.mapValues(\.perMillion)
                else { throw LocalError.invalid }
            }
        }
        if excludesCacheReadsForDisplay, let displayedTokens {
            for side in [historical,current] {
                let cached = side.lines.reduce(0) { $0 + ($1.components["read"]?.tokens ?? 0) }
                guard displayedTokens >= side.pricedTokens - cached, displayedTokens <= totalTokens - cached
                else { throw LocalError.invalid }
            }
        }
        try Task.checkCancellation()
    }

    public func verify(_ sheet:RateSheet) throws {
        try Task.checkCancellation()
        guard sheet.normalizedSHA256 == normalizedSheetSHA256, sheet.rows.first?.currency == currency
        else { throw LocalError.invalid }
        var providers = Set<Provider>()
        for line in historical.lines + current.lines {
            try Task.checkCancellation()
            let index = line.csvRow - 2
            guard sheet.rows.indices.contains(index) else { throw LocalError.invalid }
            let r = sheet.rows[index]
            providers.insert(r.provider)
            guard line.effectiveUTC == r.effective, line.untilUTC == r.until,
                  line.components["input"]?.perMillion == r.input, line.components["read"]?.perMillion == r.read,
                  line.components["write"]?.perMillion == r.write, line.components["output"]?.perMillion == r.output
            else { throw LocalError.invalid }
        }
        guard scope != "oneTool" || providers.count <= 1 else { throw LocalError.invalid }
    }
}

private extension SavedEstimate {
    final class Reader {
        typealias Object = [String:Any]
        let clock = ISO8601DateFormatter()
        let locale = Locale(identifier:"en_US_POSIX")
        var remainingKeys = 0

        func parse(_ data:Data) throws -> Object {
            // The exporter emits ASCII without escaped strings. Count keys
            // before Foundation merges duplicate keys, and bound nesting.
            var quoted = false, depth = 0, separators = 0
            for byte in data {
                switch byte {
                case 34: quoted.toggle()
                case 92: throw LocalError.invalid
                case 58 where !quoted: remainingKeys += 1
                case 44 where !quoted: separators += 1
                case 91,123: depth += 1
                case 93,125: depth -= 1
                default: continue
                }
                guard (0...8).contains(depth), remainingKeys <= 120_000, separators <= 120_000 else {
                    throw LocalError.invalid
                }
            }
            try Task.checkCancellation()
            guard depth == 0, !quoted, let document = try? JSONSerialization.jsonObject(with:data) else {
                throw LocalError.invalid
            }
            return try object(document,22)
        }

        func object(_ value:Any?, _ fields:Int) throws -> Object {
            guard let result = value as? Object, result.count == fields else { throw LocalError.invalid }
            remainingKeys -= fields
            return result
        }

        func text(_ value:Any?) throws -> String {
            guard let s = value as? String, s.utf8.count <= 64 else { throw LocalError.invalid }
            return s
        }

        func flag(_ value:Any?) throws -> Bool {
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw LocalError.invalid }
            return n.boolValue
        }

        func count(_ value:Any?, max:Int) throws -> Int {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  !["f","d"].contains(String(cString:n.objCType)), let result = Int(n.stringValue),
                  result >= 0, result <= max else { throw LocalError.invalid }
            return result
        }

        func date(_ value:Any?) throws -> Date {
            let s = try text(value)
            guard s.utf8.count == 20, let result = clock.date(from:s), clock.string(from:result) == s
            else { throw LocalError.invalid }
            return result
        }

        func decimal(_ value:Any?, signed:Bool = false, rate:Bool = false) throws -> Decimal {
            let s = try text(value)
            let digits = signed && s.hasPrefix("-") ? s.dropFirst() : s[...]
            let parts = digits.split(separator:".",omittingEmptySubsequences:false)
            guard (1...2).contains(parts.count), parts[0].count <= (rate ? 6 : 19),
                  parts.count == 1 || parts[1].count <= (rate ? 6 : 12),
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let d = Decimal(string:s,locale:locale) else { throw LocalError.invalid }
            return d
        }

        func line(_ raw:Any, records:Int, tokens:Int) throws -> Line {
            let item = try object(raw,7)
            let row = try count(item["csvRow"],max:2049)
            let start = try date(item["effectiveUTC"]), end = try date(item["untilUTC"])
            let n = try count(item["records"],max:records)
            let total = try count(item["tokens"],max:min(tokens,n * ImportCounts.limit))
            let amount = try decimal(item["amount"])
            let parts = try object(item["components"],5)
            var components = [String:Component](), used = 0, sum = Decimal.zero
            for key in ["input","read","write","output","blended"] {
                let part = try object(parts[key],3)
                let quantity = try count(part["tokens"],max:total-used)
                let price = try decimal(part["perMillion"],rate:true)
                let cost = try decimal(part["amount"])
                guard cost == Decimal(quantity) * price / 1_000_000 else { throw LocalError.invalid }
                components[key] = Component(tokens:quantity,perMillion:price,amount:cost)
                used += quantity
                sum += cost
            }
            guard n > 0, row >= 2, start < end, used == total, sum == amount,
                  components["blended"]?.perMillion == components["input"]?.perMillion else { throw LocalError.invalid }
            return Line(csvRow:row,records:n,tokens:total,effectiveUTC:start,untilUTC:end,amount:amount,components:components)
        }

        func side(_ raw:Any?, records:Int, tokens:Int) throws -> Side {
            let item = try object(raw,7)
            let priced = try count(item["pricedRecords"],max:records)
            let billed = try count(item["pricedTokens"],max:tokens)
            let skipped = try count(item["unpricedRecords"],max:records)
            let missing = try count(item["unpricedTokens"],max:tokens)
            guard priced == records-skipped, billed == tokens-missing,
                  let rows = item["lines"] as? [Any], rows.count <= 2048,
                  let holes = item["gaps"] as? [Any], holes.count <= 4 else { throw LocalError.invalid }
            var lines = [Line](), gaps = [Gap](), sum = Decimal.zero
            var left = priced, remaining = billed
            for rawLine in rows {
                try Task.checkCancellation()
                let next = try line(rawLine,records:left,tokens:remaining)
                guard next.csvRow > (lines.last?.csvRow ?? 1) else { throw LocalError.invalid }
                lines.append(next)
                left -= next.records
                remaining -= next.tokens
                sum += next.amount
            }
            guard left == 0, remaining == 0 else { throw LocalError.invalid }
            let amount = priced == 0 ? nil : try decimal(item["amount"])
            guard priced == 0 ? item["amount"] is NSNull : amount == sum else { throw LocalError.invalid }
            left = skipped
            remaining = missing
            for rawGap in holes {
                let hole = try object(rawGap,3)
                let reason = try text(hole["reason"])
                let n = try count(hole["records"],max:left)
                let t = try count(hole["tokens"],max:min(remaining,n * ImportCounts.limit))
                guard n > 0, RateComparison.Reason(rawValue:reason) != nil,
                      reason > (gaps.last?.reason ?? "") else { throw LocalError.invalid }
                gaps.append(Gap(reason:reason,records:n,tokens:t))
                left -= n
                remaining -= t
            }
            guard left == 0, remaining == 0 else { throw LocalError.invalid }
            return Side(amount:amount,pricedRecords:priced,pricedTokens:billed,unpricedRecords:skipped,
                        unpricedTokens:missing,lines:lines,gaps:gaps)
        }

        func comparison(_ raw:Any?, _ old:Side, _ new:Side) throws -> Comparison {
            let item = try object(raw,5)
            let n = try count(item["records"],max:min(old.pricedRecords,new.pricedRecords))
            let t = try count(item["tokens"],max:min(old.pricedTokens,new.pricedTokens,n * ImportCounts.limit))
            // Snapshots and missing identifiers are excluded on both sides.
            let fixed = old.gaps.filter { $0.reason == "snapshot" || $0.reason == "noLabel" }
            guard fixed == new.gaps.filter({ $0.reason == "snapshot" || $0.reason == "noLabel" }),
                  old.pricedRecords-n <= new.unpricedRecords-fixed.reduce(0,{ $0+$1.records }),
                  old.pricedTokens-t <= new.unpricedTokens-fixed.reduce(0,{ $0+$1.tokens })
            else { throw LocalError.invalid }
            if n == 0 {
                guard item["historicalAmount"] is NSNull, item["currentAmount"] is NSNull, item["difference"] is NSNull
                else { throw LocalError.invalid }
                return Comparison(records:0,tokens:0,historicalAmount:nil,currentAmount:nil,difference:nil)
            }
            let a = try decimal(item["historicalAmount"]), b = try decimal(item["currentAmount"])
            let delta = try decimal(item["difference"],signed:true)
            guard delta == b-a else { throw LocalError.invalid }
            for (side,cost) in [(old,a),(new,b)] {
                guard let subtotal = side.amount, cost <= subtotal, cost <= Decimal(t),
                      subtotal-cost <= Decimal(side.pricedTokens-t),
                      side.pricedTokens-t <= (side.pricedRecords-n) * ImportCounts.limit else { throw LocalError.invalid }
            }
            return Comparison(records:n,tokens:t,historicalAmount:a,currentAmount:b,difference:delta)
        }
    }
}
