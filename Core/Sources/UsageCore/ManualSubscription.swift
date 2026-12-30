import Foundation

/// Local notes only. Never treated as payment evidence, quota or a verified account.
public struct ManualSubscription:Codable, Equatable, Sendable {
    public static let currencies = ["USD","CNY","EUR","HKD","JPY","GBP","TWD","CAD","AUD","SGD","KRW","INR","BRL","CHF","NZD"]
    public let currency:String
    public let cents:Int
    public let day:Int
    /// nil means monthly. Keep the user's original day across short months.
    public let month:Int?

    public init?(amount:String,currency:String,day:Int,month:Int? = nil) {
        guard let cents = StatementCSV.amount(amount.trimmingCharacters(in:.whitespaces)),
              Self.currencies.contains(currency),
              !["JPY","KRW"].contains(currency) || cents % 100 == 0 else { return nil }
        guard Self.valid(day:day,month:month) else { return nil }
        self.currency = currency
        self.cents = cents
        self.day = day
        self.month = month
    }

    public var amount:String {
        cents % 100 == 0 ? String(cents / 100) : String(cents / 100) + "." + String(format:"%02d",cents % 100)
    }

    static func valid(day:Int,month:Int?) -> Bool {
        guard (1...31).contains(day) else { return false }
        guard let month else { return true }
        return (1...12).contains(month) && day <= [31,29,31,30,31,30,31,31,30,31,30,31][month-1]
    }

    // Anchor at the start of each period so a short month never changes
    // the original renewal date. A renewal today belongs to the new cycle.
    static func boundary(day:Int,month:Int?,on date:Date,calendar:Calendar,upcoming:Bool) -> Date? {
        guard valid(day:day,month:month) else { return nil }
        let today = calendar.startOfDay(for:date)
        let unit:Calendar.Component = month == nil ? .month : .year
        guard var anchor = calendar.dateInterval(of:unit,for:today)?.start else { return nil }
        for _ in 0...1 {
            guard let base = calendar.date(byAdding:.month,value:(month ?? 1)-1,to:anchor),
                  let days = calendar.range(of:.day,in:.month,for:base) else { return nil }
            var parts = calendar.dateComponents([.year,.month],from:base)
            parts.day = min(day,days.count)
            guard let result = calendar.date(from:parts) else { return nil }
            let candidate = calendar.startOfDay(for:result)
            if upcoming ? candidate >= today : candidate <= today { return candidate }
            guard let next = calendar.date(byAdding:unit,value:upcoming ? 1 : -1,to:anchor) else { return nil }
            anchor = next
        }
        return nil
    }

    public func nextRenewal(from date:Date,zone:TimeZone) -> Date? {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        return Self.boundary(day:day,month:month,on:date,calendar:calendar,upcoming:true)
    }

    enum Keys:String,CodingKey { case cents,currency,day,month }
    public init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:Keys.self)
        let c = try values.decode(Int.self,forKey:.cents)
        guard (0...99_999_999_999).contains(c),
              let valid = try Self(amount:String(c/100)+"."+String(format:"%02d",c%100),
                                   currency:values.decode(String.self,forKey:.currency),
                                   day:values.decode(Int.self,forKey:.day),month:values.decodeIfPresent(Int.self,forKey:.month))
        else { throw LocalError.invalid }
        self = valid
    }
}
