import Foundation

/// Workspace-scoped activity is a reference, never an instruction to bill,
/// import rows into the ledger, or change an account's budget.
public struct OpenRouterReference: Sendable {
    public let activity: OpenRouterActivity
    /// Receipt time of an online response. Files have no verified fetch time.
    public let fetchedAt: Date?
    private let scope: MonthlyBudget.Key
    private let through: Date
    private static let utc = TimeZone(secondsFromGMT:0)!

    private static func workspace(_ month:MonthlyBudget.Month) throws -> UUID {
        let scope = month.id.scope
        guard scope.service.lowercased() == "openrouter",
              let workspace = UUID(uuidString:scope.workspace) else { throw OpenRouterActivity.Issue.unscoped }
        return workspace
    }

    public static func supportsOnline(_ month:MonthlyBudget.Month, now:Date) -> Bool {
        (try? workspace(month)) != nil &&
            (try? OpenRouterActivity.onlineWindow(month:month.id.month,now:now)) != nil
    }

    public static func online(_ data:Data, month:MonthlyBudget.Month, now:Date) throws -> Self {
        try Task.checkCancellation()
        let owner = try workspace(month)
        let window = try OpenRouterActivity.onlineWindow(month:month.id.month,now:now)
        let activity = try OpenRouterActivity.read(data,workspace:owner,month:month.id.month,
                                                   now:now,onlineWindow:window)
        return Self(activity:activity,fetchedAt:now,scope:month.id,through:window.upperBound)
    }

    public static func read(_ url: URL, month: MonthlyBudget.Month, now: Date) throws -> Self {
        let owner = try workspace(month)
        let data: Data
        do { data = try SelectedFile.read(url,extension:"json",limit:OpenRouterActivity.byteLimit) }
        catch LocalError.tooLarge { throw OpenRouterActivity.Issue.tooLarge }
        return try Self(activity: OpenRouterActivity.read(data,workspace:owner,month:month.id.month,now:now),
                        fetchedAt:nil,scope:month.id,through:Self.utcDay(now))
    }

    public static func utcDay(_ date:Date) -> Date {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = utc
        return cal.startOfDay(for:date)
    }

    public func isCurrent(_ month: MonthlyBudget.Month, now:Date) -> Bool {
        month.id == scope && Self.utcDay(now) == through
    }

    public func query(for month: MonthlyBudget.Month, now:Date, provider:Provider?) throws -> UsagePeriods.Query {
        guard isCurrent(month,now:now), let newest = activity.days.first?.id,
              let oldest = activity.days.last?.id else { throw LocalError.notPermitted }
        return .init(through:newest,customStart:oldest,renewalDay:1,provider:provider,zone:Self.utc)
    }

    public struct Comparison: Sendable {
        public let local: [Date:Int]
        public let partial: Bool
        public var total:Int? { local.isEmpty ? nil : local.values.reduce(0,+) }
    }

    /// Restrict local usage to days present in the reference, including explicit
    /// zero days. An absent day is not evidence of zero usage on either side.
    public func compare(_ periods:UsagePeriods, ledger:Ledger, zone:TimeZone) throws -> Comparison {
        let days = Dictionary(uniqueKeysWithValues:periods.days(in:.custom).map { ($0.id,$0.usage) })
        var local = [Date:Int]()
        var partial = !periods.incompleteSources.isEmpty
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        for day in activity.days {
            guard let usage = days[day.id] else { throw LocalError.invalid }
            local[day.id] = usage.total
            // Erase rules use civil dates on this Mac. A UTC day can overlap
            // two local dates, or even three across a short DST day.
            var cursor = day.id
            let end = cursor.addingTimeInterval(86_400)
            while cursor < end {
                if !ledger.dayExclusions(on:cursor,provider:periods.provider,zone:zone).isEmpty { partial = true }
                guard let next = calendar.dateInterval(of:.day,for:cursor)?.end,
                      next > cursor else { throw LocalError.invalid }
                cursor = next
            }
        }
        return Comparison(local:local,partial:partial || local.count < activity.days.count)
    }

}
