import Foundation

// Only allocate a measured amount once. A record without a cache-read
// measurement is outside the known net total, including its output.
extension RankTotals {
    mutating func addToStack(_ row: MeasureRow, amount: Int?) {
        guard let amount else { return }
        add(row, amount: amount)
    }
    // Read is deducted exactly once. In net mode it has already been
    // removed from the displayed total and is omitted from the stack.
    var stackRemainder: Int {
        max(0, raw.value - read.value - inputWithWrite.value - output.value)
    }
}

// Keep value availability separate from record existence. A fully cached request
// is still an activity and remains a valid target when cache reads are excluded.
struct PlotCount {
    private(set) var total = 0
    private(set) var known = 0
    private(set) var count = 0
    var complete: Bool { count == known }
    var value: Int? { known > 0 ? total : nil }
    var exact: String {
        if count == 0 { return L("无记录","No records") }
        if known == 0 { return L("未提供缓存读取量","Cache reads unavailable") }
        if !complete { return L("至少 ","At least ") + AppLanguage.tokens(total) + L(" · 有明细 \(known)/\(count) 条"," · Details for \(known) of \(count)") }
        return AppLanguage.tokens(total)
    }
    mutating func add(_ value: Int?) {
        count += 1
        if let value { known += 1; total += value }
    }
}

// No observation and a measured zero have different denominators. Both
// windows use the same rule, including missing components in the open bin.
protocol RecordedBucket {
    var interval: Range<Date> { get }
    var amount: PlotCount { get }
    var fullInterval:Bool {get}
}
extension RecordedBucket {var fullInterval:Bool {true}}

struct RecordedAverage {
    let count: Int
    let value: Double?
    // A single sample is a valid measurement, but not a useful comparison line.
    var comparisonValue: Double? {count >= 2 ? value:nil}

    init(_ bins: [some RecordedBucket], through date: Date, sourceIncomplete: Bool) {
        var total = 0.0, measured = 0, gap = sourceIncomplete
        for bin in bins {
            if !bin.amount.complete { gap = true; continue }
            guard bin.fullInterval, bin.interval.upperBound <= date, let amount = bin.amount.value else { continue }
            total += Double(amount)
            measured += 1
        }
        count = measured
        value = gap || measured == 0 ? nil : total / Double(measured)
    }
}

struct PlotBin: RecordedBucket {
    let interval: Range<Date>
    let title: String
    let label: String
    let dayIndex: Int
    let hour: Int
    var amount = PlotCount()
    var cost: PreviewQuery.Cost?
    var parts = RankTotals()
    var mean: Double?
    var fullInterval = true
    var level = 0
    var id: Date { interval.lowerBound }
    func detail(_ asOf: Date) -> String {
        if interval.lowerBound > asOf { return L("尚未开始","Not started") }
        var text = amount.exact
        if amount.count > 0 && (amount.complete || amount.known == 0) { text += L(" · \(amount.count.formatted()) 条记录"," · \(AppLanguage.count(amount.count.formatted(),"record"))") }
        if interval.contains(asOf) { text += L(" · 截至 "," · As of ") + localText(asOf, "HH:mm") }
        if let mean { text += L(" · 7 日均值 \(Int(mean.rounded()).formatted())"," · 7-day average \(Int(mean.rounded()).formatted())") }
        return text
    }
}

struct PlotSession {
    let key: String
    let latest: Event
    var earliest:Date?
    var projects: Set<String> = []
    var models: Set<String> = []
    var amount = PlotCount()
    var cost: PreviewQuery.Cost?
}

// Ties never split between ranks. Collapse repeated thresholds and stretch the
// remaining nonempty bands over the same light-to-dark color range.
struct HeatBands {
    private let cutoffs: [Int]
    init(_ values: [Int]) {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard let greatest = sorted.last else { cutoffs = []; return }
        var cuts = [Int]()
        for n in 1...4 {
            let limit = sorted[(n * sorted.count + 4) / 5 - 1]
            if limit < greatest, limit != cuts.last { cuts.append(limit) }
        }
        cutoffs = cuts
    }
    func level(_ value: Int) -> Int {
        guard value > 0 else { return 0 }
        guard !cutoffs.isEmpty else { return 3 }
        let rank = cutoffs.firstIndex(where: {value <= $0}) ?? cutoffs.count
        return 1 + Int((4 * Double(rank) / Double(cutoffs.count)).rounded())
    }
}

// The companion should answer a different question from the primary trend.
// A month calendar represents the same daily bins, so it replaces the trend.
enum OverviewLayout {
    case hourlySessions, dailyHours, dailySessions, monthlyDays, dailyOnly, longSessions
    var ranksSessions:Bool {self == .hourlySessions || self == .dailySessions || self == .longSessions}
}
extension PeriodRange {
    var overviewLayout:OverviewLayout {
        switch plotPeriod {
        case 0:return .hourlySessions
        case 1:return .dailyHours
        case 2:return (isCustom || isAllTime) && days<14 ? .dailyOnly:.dailySessions
        default:return days>366 ? .longSessions:.monthlyDays
        }
    }
    // Use the actual span for both chart bins and ranking sparklines.
    var plotPeriod:Int {
        if isLast24Hours {return 0}
        return isCustom || isAllTime ? (days == 1 ? 0 : days <= 35 ? 2 : 3) : index
    }
    // Anchor to the observed instant rather than rounding to a civil hour.
    // A repeated or skipped local hour is still exactly 3600 elapsed seconds.
    var rollingHours:[Range<Date>] {
        guard isLast24Hours else {return []}
        return (0..<24).map { i in
            let lower=start.addingTimeInterval(Double(i)*3600)
            let upper=i==23 ? endExclusive:start.addingTimeInterval(Double(i+1)*3600)
            return lower..<upper
        }
    }
    var trendUnit:Calendar.Component {
        if plotPeriod==0 {return .hour}
        if plotPeriod != 3 {return .day}
        // Keep long histories readable without materializing every day.
        if days<=731 {return .month}
        return days<=2192 ? .quarter:.year
    }

    // Both the trend and the ranking sparkline must clip partial first and
    // last buckets at identical civil boundaries, including across DST.
    static func bucket(_ date:Date,unit:Calendar.Component,calendar c:Calendar)->DateInterval? {
        if unit != .quarter {return c.dateInterval(of:unit,for:date)}
        var parts=c.dateComponents([.year,.month],from:date)
        parts.month=((parts.month!-1)/3)*3+1
        guard let start=c.date(from:parts),let end=c.date(byAdding:.month,value:3,to:start) else {return nil}
        return DateInterval(start:start,end:end)
    }
}

struct PlotSeries {
    let layout:OverviewLayout
    let trendUnit:Calendar.Component
    let period: Int
    let asOf: Date
    let range:PeriodRange
    var rolling:Bool {range.isLast24Hours}
    let completedThrough:Date
    let net: Bool
    let bars: [PlotBin]
    let heat: [PlotBin]
    let sessions: [PlotSession]
    let commonSession: Event?
    let commonProject:String?
    let commonModel:String?
    var showsRankings:Bool {commonProject==nil || commonModel==nil}
    let custom: Bool
    let missingSessions: Int
    let incomplete: Bool
    let coverageNote: String?
    let hasArchiveTime:Bool
    let mondayOffset: Int
    let average: Double?
    let averageCount: Int
    let comparisonAverage:Double?
    var currentHourIndex:Int? {
        guard period == 0 else {return nil}
        return bars.firstIndex { $0.interval.contains(asOf) }
    }
    func sessionIntervalLabel(_ interval:Range<Date>)->String {
        if rolling, let bin=bars.first(where:{$0.interval==interval}) {return bin.title}
        if period==0 {return activityTimes(interval.lowerBound,interval.upperBound)}
        guard let bin=bars.first(where:{$0.interval==interval}) else {
            let last=interval.upperBound.addingTimeInterval(-1)
            return calendar.isDate(interval.lowerBound,inSameDayAs:last) ? usageDate(interval.lowerBound,"yMd") :
                usageDate(interval.lowerBound,"yMd")+" – "+usageDate(last,"yMd")
        }
        if trendUnit == .day {return usageDate(interval.lowerBound,"Md")}
        guard bin.fullInterval else {return bin.title}
        switch trendUnit {
        case .year:return localText(bin.id,"yyyy")
        case .quarter:return localText(bin.id,"yyyy")+" Q"+String((calendar.component(.month,from:bin.id)-1)/3+1)
        default:return usageDate(bin.id,"yMMM")
        }
    }
    var sessionHeading:String {
        incomplete ? L("会话用量","Session usage") : L("会话用量排行","Sessions by usage")
    }
    var basis: String { UsageBasis.title(net) }
    var trendTitle: String {
        if trendUnit == .year {return L("每年用量","Yearly usage")}
        if trendUnit == .quarter {return L("每季度用量","Quarterly usage")}
        return [L("分时用量","Usage by time"),L("每日用量","Daily usage"),L("每日用量","Daily usage"),L("每月用量","Monthly usage")][period] }
    var heatTitle: String { custom && period == 3 ? L("区间活跃分布","Activity by interval") : [sessionHeading,L("每小时用量","Hourly usage"),L("用量日历","Usage calendar"),L("全年活跃分布","Yearly activity")][period] }
    // A short custom interval has the same day bins in both charts. Keep the
    // precise, selectable bars and give them the full width of the window.
    var singleTrend: Bool { layout == .dailyOnly }
    var dailyLabels: Bool { period == 1 || singleTrend }

    enum WeeklyMeanMark: String {
        case points = "7 日均值"
        case line = "7 日均线"
        var localizedTitle:String {
            switch self {
            case .points:return L(rawValue,"7-day average")
            case .line:return L(rawValue,"7-day moving average")
            }
        }
    }
    var weeklyMeanMark: WeeklyMeanMark? {
        guard period == 2 else { return nil }
        var mark: WeeklyMeanMark?
        for i in bars.indices where bars[i].mean != nil {
            if i > 0 && bars[i-1].mean != nil { return .line }
            mark = .points
        }
        return mark
    }

    private let selectedWindow: Range<Date>?
    private let selectedHasRows: Bool

    func hasRecords(in interval: Range<Date>) -> Bool {
        // A preserved hour inside a day tile must be tested against the
        // actual events, even when the chart no longer has hourly bins.
        if selectedWindow == interval { return selectedHasRows }
        let bins = heat.isEmpty ? bars : heat
        return bins.contains { $0.amount.count > 0 && interval.lowerBound <= $0.id && $0.interval.upperBound <= interval.upperBound }
    }

    func canReselect(_ interval: Range<Date>) -> Bool {
        bars.contains { $0.interval == interval } || heat.contains { $0.interval == interval }
    }

    // The scale must fit the live interval. A comparative claim (or accent)
    // needs two finished intervals with known readings.
    private func comparablePeak(_ bins:[PlotBin])->PlotBin? {
        guard !incomplete else {return nil}
        var best:PlotBin?,count=0
        for bin in bins where bin.fullInterval && bin.interval.upperBound<=completedThrough && bin.amount.value != nil {
            count += 1
            if bin.amount.total > (best?.amount.total ?? 0) {best=bin}
        }
        return count>=2 ? best:nil
    }
    var barPeak:PlotBin? {comparablePeak(bars)}
    var trendNote: String { trendNote(compact: false) }
    func trendNote(compact: Bool) -> String {
        if let coverageNote { return coverageNote }
        let active = bars.filter { $0.amount.count > 0 }
        guard !active.isEmpty else { return L("暂无可比较的时段","No comparable periods") }
        if trendUnit == .year {return L("\(active.count) 年有记录","Years with records: \(active.count)")}
        if trendUnit == .quarter {return L("\(active.count) 个季度有记录","Quarters with records: \(active.count)")}
        if period == 3 { return L("\(active.count) 个月有记录","Months with records: \(active.count)") }
        if period == 2 && !singleTrend { return L("\(active.count) 天有记录","Days with records: \(active.count)") }
        if !active.contains(where:{$0.amount.total>0}) { return net ? L("用量为 0（\(basis)）","Zero usage (\(basis))") : L("用量为 0","Zero usage") }
        guard let peak=barPeak else {return ""}
        let value = short(peak.amount.total)
        let tied = active.filter { $0.fullInterval && $0.interval.upperBound<=completedThrough && $0.amount.total == peak.amount.total }.count
        if !dailyLabels {
            if tied > 1 { return L("已结束时段中，\(tied) 个时段并列最高 · \(value)","Peak across completed hours · \(tied) tied at \(value)") }
            if compact {
                let stamp = rolling ? peak.label : peak.label + ":00"
                return L("已结束时段峰值 \(stamp) · \(value)","Peak (full hours) \(stamp) · \(value)")
            }
            return L("已结束时段峰值 \(peak.title) · \(value)","Peak across completed hours · \(peak.title) · \(value)")
        }
        if tied > 1 { return L("完整日中，\(tied) 天并列最高 · 每天 \(value)","Peak across completed days · \(tied) tied at \(value)") }
        let summary = L("完整日峰值 \(peak.label) · \(value)",compact ? "Peak (full days) \(peak.label) · \(value)":"Peak across completed days · \(peak.label) · \(value)")
        guard !compact,active.count > 1 else { return summary }
        let share = usagePercent(peak.amount.total, active.reduce(0) { $0 + $1.amount.total })
        return summary + L(" · 占总量 \(share)"," · \(share) of total")
    }

    // Never call a zero or a partial observation the peak. The subtitle and
    // the grid share a peak value so that all ties are identified.
    var heatPeak: PlotBin? {comparablePeak(heat)}

    var heatNote: String {
        if heat.contains(where: { !$0.amount.complete }) { return L("斜线表示明细不全，不参与颜色分级","Stripes indicate incomplete details, excluded from the color scale") }
        if incomplete { return "" }
        guard let peak = heatPeak else {
            if heat.contains(where:{$0.amount.total>0}) {return ""}
            return heat.contains(where: { $0.amount.count > 0 }) ? L("有记录的时段用量均为 0","All recorded periods had zero usage") : ""
        }
        let tied = heat.filter { $0.fullInterval && $0.interval.upperBound<=asOf && $0.amount.total == peak.amount.total }.count
        let label = tied > 1 ? L("已结束时段中，\(tied) 个时段并列最高","Peak across completed intervals · \(tied) tied") : L("已结束时段峰值 \(peak.title)","Peak across completed intervals · \(peak.title)")
        return label + " · " + short(peak.amount.total)
    }

    init(rows: [Event], range: PeriodRange, asOf: Date, net: Bool, sourceIncomplete: Bool, cal: Calendar = calendar,
         sessionWindow:Range<Date>? = nil, sessionPricing:CostContext? = nil, pricing:CostContext? = nil) {
        self.asOf = asOf
        self.range = range
        // The rolling interval includes the event at the exact capture time.
        // Its open upper bound is the next representable instant.
        completedThrough = range.isLast24Hours ? Date(timeIntervalSinceReferenceDate:asOf.timeIntervalSinceReferenceDate.nextUp) : asOf
        self.net = net
        custom = range.isCustom || range.isAllTime
        trendUnit = range.trendUnit
        period = range.plotPeriod
        layout = range.overviewLayout
        mondayOffset = (cal.component(.weekday, from: range.start) + 5) % 7
        var primary = Self.bins(range, calendar: cal, unit: trendUnit)
        var secondary = period == 1 ? Self.bins(range, calendar: cal, unit: .hour) :
            layout == .monthlyDays ? Self.bins(range, calendar: cal, unit: .day) : []
        selectedWindow = sessionWindow
        // The selected session interval can be complete even if the full
        // timeline has a gap elsewhere.
        let sessionRates=sessionPricing ?? pricing
        var inWindow = false, archiveOnlyTime = false
        var first:Event?
        var oneProject=true,oneModel=true
        var keyed = [String:PlotSession]()
        var unkeyed = 0, a = primary.count - 1, b = secondary.count - 1
        // Snapshots are chronological newest first. A descending cursor avoids
        // re-grouping or re-computing date components on every input row.
        for event in rows {
            let t = event.row.date
            guard t <= asOf, range.bounds.contains(t) else { continue }
            archiveOnlyTime = archiveOnlyTime || event.row.archiveTime
            let value = event.amount(net: net)
            while a > 0 && t < primary[a].id { a -= 1 }
            primary[a].amount.add(value)
            primary[a].parts.addToStack(event.row, amount: value)
            // Price the raw call, including cache reads even in net display mode.
            pricing?.add(event.row,to:&primary[a].cost)
            if b >= 0 {
                while b > 0 && t < secondary[b].id { b -= 1 }
                secondary[b].amount.add(value)
            }
            let selected = sessionWindow?.contains(t) ?? true
            if selected {
                inWindow=true
                if let first {
                    if first.project != event.project {oneProject=false}
                    if first.model != event.model {oneModel=false}
                } else {first=event}
            }
            if layout.ranksSessions, selected {
                guard let key = event.conversation else { unkeyed += 1; continue }
                keyed[key,default:PlotSession(key: key, latest: event)].amount.add(value)
                sessionRates?.add(event.row,to:&keyed[key,default:PlotSession(key:key,latest:event)].cost)
                keyed[key]?.earliest=event.row.date
                keyed[key]?.projects.insert(event.project)
                keyed[key]?.models.insert(event.model)
            }
        }
        selectedHasRows = inWindow
        let recorded = primary.reduce(0) { $0 + $1.amount.count }
        let known = primary.reduce(0) { $0 + $1.amount.known }
        hasArchiveTime=archiveOnlyTime
        let gap = sourceIncomplete || known != recorded || archiveOnlyTime
        if known < recorded {
            coverageNote = L("已记录 \(recorded.formatted()) 条 · 可计算 \(known.formatted()) 条","\(recorded.formatted()) recorded · \(known.formatted()) with usable data")
        } else if sourceIncomplete {
            coverageNote = recorded == 0 ? L("暂无记录，请检查工具的读取状态","No records. Check your tool connections.") : L("\(recorded.formatted()) 条记录", AppLanguage.count(recorded.formatted(),"record"))
        } else if archiveOnlyTime {
            coverageNote=L("部分记录仅有归档时间，暂不比较峰值","Some timestamps are archival. Peak comparison unavailable.")
        } else {
            coverageNote = nil
        }
        incomplete = gap
        let mean = RecordedAverage(primary, through: completedThrough, sourceIncomplete: sourceIncomplete || archiveOnlyTime)
        averageCount = mean.count
        average = period == 2 || (custom && period == 3) ? nil : mean.value
        comparisonAverage = average == nil ? nil:mean.comparisonValue
        if period == 2 {
            secondary = primary
            if !gap {
                for i in primary.indices where i >= 6 && primary[i].interval.upperBound <= asOf {
                    let week = primary[(i-6)...i]
                    if week.allSatisfy({$0.fullInterval && $0.amount.count > 0}) {
                        primary[i].mean = week.reduce(0.0) { $0 + Double($1.amount.total) } / 7
                    }
                }
            }
        }
        let bands = HeatBands(secondary.compactMap { $0.amount.complete ? $0.amount.value : nil })
        for i in secondary.indices where secondary[i].amount.complete {
            secondary[i].level = bands.level(secondary[i].amount.total)
        }
        bars = primary
        heat = secondary
        // Uniqueness belongs to the selected events, even across tools, or
        // when some have no session ID. A facet can include unselected peers.
        commonProject = first.flatMap { oneProject && !["","-","—"].contains($0.project) ? $0.project:nil }
        commonModel = first.flatMap { oneModel && !["","-","—"].contains($0.model) ? $0.model:nil }
        commonSession = commonProject != nil && commonModel != nil ? first:nil
        sessions = keyed.values.sorted {
            if $0.amount.complete != $1.amount.complete { return $0.amount.complete }
            if $0.amount.complete && $0.amount.total != $1.amount.total { return $0.amount.total > $1.amount.total }
            if $0.latest.row.date != $1.latest.row.date { return $0.latest.row.date > $1.latest.row.date }
            return $0.key < $1.key
        }
        missingSessions = unkeyed
    }

    private static func bins(_ range: PeriodRange, calendar cal: Calendar, unit: Calendar.Component) -> [PlotBin] {
        var bins = [PlotBin]()
        let zone = cal.timeZone
        let days=usageDateFormatter("Md",calendar:cal)
        if range.isLast24Hours {
            let time=DateFormatter()
            time.locale=Locale(identifier:"en_US_POSIX")
            time.calendar=cal
            time.timeZone=zone
            time.dateFormat="HH:mm"
            let offset=DateFormatter()
            offset.locale=time.locale
            offset.timeZone=zone
            offset.dateFormat="Z"
            let first=cal.startOfDay(for:range.start)
            return range.rollingHours.map { interval in
                let a=interval.lowerBound,b=interval.upperBound
                let label=time.string(from:a)
                let sameDay=cal.isDate(a,inSameDayAs:b)
                let changed=zone.secondsFromGMT(for:a) != zone.secondsFromGMT(for:b)
                let start=days.string(from:a)+" "+label+(changed ? " "+offset.string(from:a):"")
                let end=(sameDay ? "":days.string(from:b)+" ")+time.string(from:b)+(changed ? " "+offset.string(from:b):"")
                let day=cal.dateComponents([.day],from:first,to:cal.startOfDay(for:a)).day ?? 0
                return PlotBin(interval:interval,title:start+"–"+end,label:label,dayIndex:day,hour:cal.component(.hour,from:a))
            }
        }
        var start = range.start
        let limit = range.endExclusive
        let lastInstant=Date(timeIntervalSinceReferenceDate:limit.timeIntervalSinceReferenceDate.nextDown)
        let spansYears = !cal.isDate(start,equalTo:lastInstant,toGranularity:.year)
        while start < limit, let bucket=PeriodRange.bucket(start,unit:unit,calendar:cal), bucket.end>start {
            let next=bucket.end
            let end = min(next,limit)
            let c = cal.dateComponents([.month,.day,.hour,.minute,.weekday],from:start)
            let md = days.string(from:start), hour = c.hour!
            let weekday = [L("日","Sun"),L("一","Mon"),L("二","Tue"),L("三","Wed"),L("四","Thu"),L("五","Fri"),L("六","Sat")][c.weekday!-1]
            // Pinned weeks can start partway through a local day. Advance
            // one row at each local midnight, including the first one.
            let index:Int
            if unit == .hour,let previous=bins.last {
                index=previous.dayIndex + (cal.isDate(previous.id,inSameDayAs:start) ? 0:1)
            } else {index=bins.count}
            var title = md + L(" 周"," ") + weekday, label = md
            if unit == .month || unit == .quarter || unit == .year {
                switch unit {
                case .year:label=localText(start,"yyyy")
                case .quarter:label=localText(start,"yy") + " Q" + String((c.month!-1)/3+1)
                default:label=spansYears ? localText(start,"yy/MM"):L("\(c.month!)月",localText(start,"MMM"))
                }
                title=usageDate(start,"yMMM")
                if range.isCustom || range.isAllTime {
                    title = usageDate(start,"yMd") + " – " + days.string(from:end.addingTimeInterval(-1))
                }
            } else if unit == .hour {
                // Describe the hour on its starting side of an offset change.
                // Otherwise a 01:00 rollover would be shown as 01:00–01:00.
                let last = cal.dateComponents([.hour,.minute],from:end.addingTimeInterval(-1))
                let endText = clock(last.hour! * 60 + last.minute! + 1)
                let repeated = [-3600.0,3600.0].contains { delta in
                    let other = start.addingTimeInterval(delta)
                    return cal.isDate(start,inSameDayAs:other) && cal.component(.hour,from:other) == hour
                }
                label = String(format:"%02d",hour)
                let shifted = zone.secondsFromGMT(for:start) != zone.secondsFromGMT(for:end)
                let zoneLabel = repeated || shifted ? " " + (zone.abbreviation(for:start) ?? zone.identifier) : ""
                title = md + " " + clock(hour * 60 + c.minute!) + "–" + endText + zoneLabel
            }
            var bin=PlotBin(interval:start..<end,title:title,label:label,dayIndex:index,hour:hour)
            bin.fullInterval = end == next && bucket.start == start
            bins.append(bin)
            start = end
        }
        return bins
    }
}
