import Foundation
import CryptoKit

/// A single channel, tier and currency. The application never infers a
/// replacement rate across models, providers or gaps in the archive.
public struct RateSheet: Sendable, Equatable {
    public static let header = "tool,model,channel,tier,currency,version,source,effective,until,input,read,write,output"
    private static let byteLimit = 524_288
    private static let rowLimit = 2_048

    public enum Issue: Error, Equatable, Sendable {
        case invalid(Int), overlap(Int), tooLarge
    }

    public struct Rate: Hashable, Sendable {
        public let provider: Provider
        public let model, channel, tier, currency, version, source: String
        public let effective, until: Date
        /// Prices per million tokens, for disjoint quantities.
        public let input, read, write, output: Decimal
    }

    private struct Key: Hashable, Sendable {
        let provider: Provider
        let model: String
    }

    /// Reference the original rows without copying any user-entered labels.
    /// Normalize a BOM, CRLF and a single terminal newline as the parser does.
    public let normalizedSHA256: String
    public let rows: [Rate]
    private let index: [Key:[Int]]

    public static func read(_ url: URL) throws -> Self {
        do {
            return try Self(data:SelectedFile.read(url,extension:"csv",limit:byteLimit))
        } catch LocalError.tooLarge {
            throw Issue.tooLarge
        }
    }

    public init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw Issue.tooLarge }
        guard var text = String(data:data,encoding:.utf8) else { throw Issue.invalid(1) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of:"\r\n",with:"\n")
        if text.last == "\n" { text.removeLast() }
        let lines = text.split(separator:"\n",maxSplits:Self.rowLimit + 1,omittingEmptySubsequences:false)
        guard lines.count <= Self.rowLimit + 1 else { throw Issue.tooLarge }
        guard lines.first == Substring(Self.header) else { throw Issue.invalid(1) }
        guard lines.count > 1 else { throw Issue.invalid(2) }

        let format = ISO8601DateFormatter()
        format.timeZone = TimeZone(secondsFromGMT:0)
        var rates: [Rate] = []
        var versions: [Key:Set<String>] = [:]
        var groups: [Key:[Int]] = [:]
        for i in 1..<lines.count {
            if i.isMultiple(of:128) { try Task.checkCancellation() }
            let rate = try Self.parse(lines[i],line:i+1,format:format)
            if let first = rates.first {
                guard first.currency == rate.currency, first.channel == rate.channel, first.tier == rate.tier
                else { throw Issue.invalid(i+1) }
            }
            let key = Key(provider:rate.provider,model:rate.model)
            guard versions[key,default:[]].insert(rate.version).inserted else { throw Issue.invalid(i+1) }
            groups[key,default:[]].append(rates.count)
            rates.append(rate)
        }

        // Keep source order for the preview and line numbers. Sort only the
        // index, so input order can never decide which price takes effect.
        let sorted = groups.mapValues { offsets in
            offsets.sorted { rates[$0].effective < rates[$1].effective }
        }
        var conflict: Int?
        for offsets in sorted.values {
            for (a,b) in zip(offsets,offsets.dropFirst()) where rates[a].until > rates[b].effective {
                conflict = min(conflict ?? Int.max,max(a,b)+2)
            }
        }
        if let conflict { throw Issue.overlap(conflict) }
        normalizedSHA256 = Ledger.hexKey(SHA256.hash(data:Data(text.utf8)))
        rows = rates
        index = sorted
    }

    public func rate(for provider:Provider, model:String, at date:Date) -> Rate? {
        guard let offsets = index[Key(provider:provider,model:model)] else { return nil }
        var lo = 0, hi = offsets.count
        while lo < hi {
            let mid = (lo+hi)/2
            if rows[offsets[mid]].effective <= date { lo = mid + 1 }
            else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let match = rows[offsets[lo-1]]
        return date < match.until ? match : nil
    }

    private static func label(_ text: String) -> Bool {
        (1...80).contains(text.utf8.count) && text.utf8.allSatisfy {
            switch $0 {
            case 48...57, 65...90, 97...122, 45, 46, 95: return true
            default: return false
            }
        }
    }

    private static func instant(_ text: String, format: ISO8601DateFormatter) -> Date? {
        guard text.utf8.count == 20, let year = Int(text.prefix(4)), (1970...2099).contains(year),
              let date = format.date(from:text), format.string(from:date) == text else { return nil }
        return date
    }

    private static func price(_ text: String) -> Decimal? {
        guard (1...13).contains(text.utf8.count) else { return nil }
        let parts = text.split(separator:".",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ part in
            (1...6).contains(part.utf8.count) && part.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        return Decimal(string:text,locale:Locale(identifier:"en_US_POSIX"))
    }

    private static func parse(_ raw:Substring, line:Int, format:ISO8601DateFormatter) throws -> Rate {
        let f = raw.split(separator:",",maxSplits:13,omittingEmptySubsequences:false).map(String.init)
        guard f.count == 13, let provider = Provider(rawValue:f[0]),
              [1,2,3,5,6].allSatisfy({ label(f[$0]) }), ["USD","EUR","GBP","CNY"].contains(f[4]),
              let effective = instant(f[7],format:format), let until = instant(f[8],format:format),
              effective < until, let input = price(f[9]), let read = price(f[10]),
              let write = price(f[11]), let output = price(f[12]) else { throw Issue.invalid(line) }
        return Rate(provider:provider,model:f[1],channel:f[2],tier:f[3],currency:f[4],
                    version:f[5],source:f[6],effective:effective,until:until,
                    input:input,read:read,write:write,output:output)
    }
}
