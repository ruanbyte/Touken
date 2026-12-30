import Foundation

/// Display only. Do not feed rounded values back to the ledger or exports.
public enum TokenNotation {
    public enum Scale: String, CaseIterable, Sendable {
        case automatic, million, billion
    }

    /// A difference can disappear even if no individual number rounds to zero.
    /// Don't flag a genuine equality (e.g. the source recorded no cache reads).
    public static func hidesDifference(total: Int?, cached: Int?, locale: Locale, scale: Scale) -> Bool {
        guard let total, let cached, cached >= 0, total >= cached else { return false }
        let counts = Set([total, cached, total - cached])
        let labels = Set(counts.map { compact($0, locale: locale, scale: scale) })
        return labels.count < counts.count
    }

    public static func compact(_ value: Int, locale: Locale, scale:Scale = .automatic) -> String {
        if scale != .automatic {
            let divisor = scale == .million ? 1_000_000 : 1_000_000_000
            let suffix = scale == .million ? "M" : "B"
            // Extra decimals below one unit preserve the first significant
            // digits, even for a single token. Never round a nonzero count to zero.
            var places = 2, threshold = UInt(divisor)
            while value.magnitude < threshold && threshold > 100 {
                places += 1
                threshold /= 10
            }
            let number = Decimal(value) / Decimal(divisor)
            return number.formatted(.number.locale(locale).precision(.fractionLength(0...places))
                .rounded(rule:.toNearestOrAwayFromZero)) + suffix
        }
        let units = ["", "K", "M", "B", "T"]
        let magnitude = value.magnitude
        guard magnitude >= 1_000 else { return value.formatted(.number.locale(locale)) }
        // Round the integer remainder, so neither Int.min nor a large total
        // passes through floating-point conversion or a signed abs().
        var level = 1
        var divisor: UInt = 1_000
        while level < units.count - 1 && magnitude >= divisor * 1_000 - divisor / 200 {
            divisor *= 1_000
            level += 1
        }
        let step = divisor / 100
        let hundredths = (magnitude + step / 2) / step
        let rounded = Decimal(Int(hundredths)) / 100
        let number = value < 0 ? -rounded : rounded
        return number.formatted(.number.locale(locale).precision(.fractionLength(0...2))) + units[level]
    }
}
