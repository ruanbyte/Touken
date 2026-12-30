import Foundation

public extension MonthlyBudget.Month {
    /// The statement sets a calendar range only. Neither its account nor its
    /// workspace establishes who paid for the local records in this range.
    func usageQuery(now:Date, zone:TimeZone, provider:Provider?) throws -> UsagePeriods.Query {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let today = calendar.dateComponents([.year,.month,.day],from:now)
        let parts = id.month.split(separator:"-",omittingEmptySubsequences:false)
        guard asOf == String(format:"%04d-%02d-%02d",today.year ?? 0,today.month ?? 0,today.day ?? 0),
              parts.count == 2, let year = Int(parts[0]), (1970...2099).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              id.month == String(format:"%04d-%02d",year,month),
              let first = calendar.date(from:DateComponents(year:year,month:month,day:1)),
              let interval = calendar.dateInterval(of:.month,for:first),
              interval.start <= now else { throw LocalError.invalid }
        let last = min(now,interval.end.addingTimeInterval(-1))
        return .init(through:calendar.startOfDay(for:last),customStart:interval.start,
                     renewalDay:1,provider:provider,zone:zone)
    }

    /// A manually copied token count has no units, decimal or grouping marks.
    static func referenceTokens(_ text:String) -> Int? {
        guard (1...15).contains(text.utf8.count),
              text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(text)
    }
}
