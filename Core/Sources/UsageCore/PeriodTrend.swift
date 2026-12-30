import Foundation

public extension UsagePeriods {
    struct Trend: Sendable {
        static let pageSize = 90
        public struct Point: Identifiable, Sendable {
            public let id: Date
            public let excluded: Bool
            public let reading: WeekReport.Day.Reading

            /// Only complete readings can set the scale or join a line.
            public var value: Int? {
                if case .recorded(let amount) = reading { return amount }
                return nil
            }
        }

        public let points: [Point]
        public let page, pageCount: Int
        public let peak: Int?
        public let partial: Bool

        /// Include the end day, using the same calendar and date bounds as the report.
        public static func customStart(through: Date, days: Int, zone: TimeZone) -> Date? {
            let valid = -86400.0...Date().addingTimeInterval(86400).timeIntervalSince1970
            guard valid.contains(through.timeIntervalSince1970), days > 0 else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let earliest = calendar.startOfDay(for: Date(timeIntervalSince1970: valid.lowerBound))
            guard let span = calendar.dateComponents([.day], from: earliest, to: through).day,
                  days - 1 <= span,
                  let date = calendar.date(byAdding: .day, value: 1 - days, to: through) else { return nil }
            let start = calendar.startOfDay(for: date)
            return valid.contains(start.timeIntervalSince1970) ? start : nil
        }
    }

    /// Days in a report are newest first. Slice before reversing so a long
    /// custom range only materializes the requested page in display order.
    func trend(in kind: Kind, net: Bool, page requested: Int = 0) -> Trend {
        let range = days(in: kind)
        let size = Trend.pageSize
        let count = max(1, (range.count + size - 1) / size)
        let page = min(max(0, requested), count - 1)
        let partial = !incompleteSources.isEmpty
        let points = range.dropFirst(page * size).prefix(size).reversed().map { day in
            let reading: WeekReport.Day.Reading
            if let amount = day.usage.shown(net: net) {
                reading = partial || day.excluded ? .subtotal(amount) : .recorded(amount)
            } else {
                reading = day.usage.count == 0 ? .empty : .unknown
            }
            return Trend.Point(id: day.id, excluded: day.excluded, reading: reading)
        }
        return Trend(points: points, page: page, pageCount: count,
                     peak: points.compactMap(\.value).max(), partial: partial)
    }
}

// Adapted from CodeBurn HeatmapSection.swift contributionLevel and
// computeContributionStats (AgentSeal 2026, MIT). Use recorded tokens only.
public extension UsagePeriods {
    struct Habits:Sendable {
        public let activeDays,currentStreak,longestStreak:Int
        public let peak:Int?
        public let peakDay:Date?
        public let hasRecords,limited:Bool

        public func level(_ point:Trend.Point) -> Int? {
            guard let value = point.value, let peak else { return nil }
            guard value > 0, peak > 0 else { return 0 }
            let ratio = Double(value) / Double(peak)
            if ratio < 0.25 { return 1 }
            if ratio < 0.50 { return 2 }
            if ratio < 0.75 { return 3 }
            return 4
        }
    }

    /// A peak can lie outside the displayed page. Keep its page for the return trip.
    func page(containing date:Date,in kind:Kind) -> Int? {
        let range = days(in:kind)
        guard let index = range.firstIndex(where:{ $0.id == date }) else { return nil }
        return range.distance(from:range.startIndex,to:index) / Trend.pageSize
    }

    /// Summarize the selected period, including days outside the visible page.
    /// Activity depends on total processing even when the cache split is unknown.
    func habits(in kind:Kind,net:Bool) -> Habits {
        var active = 0, current = 0, longest = 0, run = 0
        var peak:Int?, date:Date?
        let partial = !incompleteSources.isEmpty
        for (offset,day) in days(in:kind).enumerated() {
            if (day.usage.total ?? 0) > 0 {
                active += 1
                run += 1
                longest = max(longest,run)
                if current == offset { current += 1 }
            } else { run = 0 }
            if !partial, !day.excluded, let value = day.usage.shown(net:net),
               value > (peak ?? -1) {
                peak = value
                date = value > 0 ? day.id : nil
            }
        }
        return Habits(activeDays:active,currentStreak:current,longestStreak:longest,
                      peak:peak,peakDay:date,hasRecords:self[kind].recordedDays > 0,
                      limited:partial || self[kind].excludedDays > 0)
    }
}
