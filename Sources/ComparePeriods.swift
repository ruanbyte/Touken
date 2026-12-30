import Foundation

// Date pickers include both endpoints. The calculation below is half-open
// except at the live cutoff, which includes an event at exactly that instant.
struct CompareDates:Hashable {
    var start,last,reference,through:Date
    // Calendar dates include the entire reference day. Cutting that day
    // short at the scan time requires an explicit choice in the sheet.
    var align=false
    private(set) var chart:QueryKey?
    private var calendarYear:PeriodRange?
    private(set) var elapsedRange:PeriodRange?

    // Manual edits and the explicit Previous Period action use elapsed days.
    // Only the unchanged year preset follows last year's calendar date.
    var matchesYear:Bool {
        guard let year=calendarYear,year.start==start,year.lastDay==last else {return false}
        let c=calendar
        return c.date(byAdding:.year,value:-1,to:start)==reference &&
            c.date(byAdding:.year,value:-1,to:last)==through
    }

    init(_ span:PeriodRange,now:Date) {
        let c=calendar
        start=span.start
        last=min(span.lastDay,c.startOfDay(for:now))
        reference=start;through=start
        if span.isLast24Hours {
            // Keep the editable date picker independent of the moving
            // window. Switching to calendar dates explicitly opts out.
            start=c.startOfDay(for:span.start)
            preceding()
            elapsedRange=span
        } else if span.isAllTime {
            // There is no period before the first record. Show the most
            // recent week within the selected history as an editable reference.
            through=last
            reference=max(start,c.date(byAdding:.day,value:-6,to:last)!)
        } else if span.index==3,let a=c.date(byAdding:.year,value:-1,to:start),
                  let b=c.date(byAdding:.year,value:-1,to:last) {
            reference=a
            through=b
            calendarYear=span
        } else {preceding()}
    }
    mutating func preceding() {
        let c=calendar
        let a=c.startOfDay(for:start), b=c.startOfDay(for:last)
        guard let d=c.dateComponents([.day],from:a,to:b).day,d>=0,
              let end=c.date(byAdding:.day,value:-1,to:a),
              let first=c.date(byAdding:.day,value:-d,to:end) else {return}
        elapsedRange=nil
        calendarYear=nil
        reference=first;through=end
    }
    struct Invalid:Error {let message:String}
    typealias Window=PeriodComparison.Window
    func followingChart(_ key:QueryKey)->Self {
        var result=self
        result.chart=key
        return result
    }
    func windows(at now:Date)throws->(selected:Window,reference:Window) {
        let c=calendar
        if let chart {
            guard !chart.period.isAllTime else {
                throw Invalid(message:L("全部时间没有自动对比的上期，请手动选择对比日期。","All Time has no previous period. Choose comparison dates manually."))
            }
            guard let interval=chart.scope.time,!interval.isEmpty,interval.clamped(to:chart.period.bounds)==interval else {
                throw Invalid(message:L("图中时段超出当前日期范围。","The chart selection is outside the current dates."))
            }
            guard interval.lowerBound<=now else {
                throw Invalid(message:L("上次读取时，所选时段尚未开始。","The selected interval hadn’t started at the last scan."))
            }
            let hour=c.dateInterval(of:.hour,for:interval.lowerBound)==DateInterval(start:interval.lowerBound,end:interval.upperBound)
            guard chart.period.isLast24Hours || hour || [interval.lowerBound,interval.upperBound].allSatisfy({c.startOfDay(for:$0)==$0}) else {
                throw Invalid(message:L("只能沿用图中的整小时或完整日期范围。","Select a full chart hour or whole dates."))
            }
            guard let pair=PeriodComparison.windows(key:chart,asOf:now) else {
                throw Invalid(message:chart.renewal != nil ?
                    L("上个订阅周期没有唯一匹配的时段。","No unique matching interval exists in the previous billing cycle.") :
                    L("上期没有唯一对应的日期或小时，可能遇到闰日或夏令时切换。","No unique matching day or hour exists in the prior period, possibly due to a leap day or clock change."))
            }
            return (pair.current,pair.prior)
        }
        if let range=elapsedRange {
            // The common verified read time can precede the latest capture.
            // Shift the entire interval then, preserving its exact duration.
            let end=min(range.endExclusive,Date(timeIntervalSinceReferenceDate:now.timeIntervalSinceReferenceDate.nextUp))
            let pair=PeriodComparison.elapsedWindows(end.addingTimeInterval(-86400)..<end)
            return (pair.current,pair.prior)
        }
        return try calendarWindows(at:now)
    }

    // Shared by the date picker and dashboard. Explicit hours and rolling
    // intervals resolve independently before reaching this calendar path.
    func calendarWindows(at now:Date)throws->(selected:Window,reference:Window) {
        let c=calendar
        func window(_ a:Date,_ b:Date)throws->Window {
            let first=c.startOfDay(for:a), last=c.startOfDay(for:b)
            guard first<=last else {throw Invalid(message:L("开始日期不能晚于结束日期。","The start date can’t be after the end date."))}
            guard last<=now else {throw Invalid(message:L("结束日期不能晚于最近一次读取。","Choose an end date on or before the last scan."))}
            guard let hi=c.date(byAdding:.day,value:1,to:last),
                  hi>first, c.component(.era,from:first)==1
            else {throw Invalid(message:L("日期范围无效。","Choose a valid date range."))}
            return Window(start:first,end:min(hi,now),partial:hi>now)
        }
        let a=try window(start,last),b=try window(reference,through)
        guard a.partial && align else {return (a,b)}
        let clock=c.dateComponents([.hour,.minute,.second],from:now)
        let year=matchesYear
        let offset=year ? -1:c.dateComponents([.day],from:a.start,to:b.start).day
        guard let offset,let end=c.date(byAdding:year ? .year:.day,value:offset,to:now),
              c.dateComponents([.hour,.minute,.second],from:end)==clock,
              PeriodComparison.uniqueTime(now,clock),PeriodComparison.uniqueTime(end,clock)
        else {throw Invalid(message:L("夏令时切换使这个时刻不唯一或不存在，请选择完整日期。","The clock change makes this time ambiguous or invalid. Choose full days instead."))}
        guard b.includes(end) else {throw Invalid(message:L("对比时段较短，无法对齐进度。请延长日期或选择前一时段。","The comparison period is too short to match elapsed time. Extend it or choose the previous period."))}
        return (a,Window(start:b.start,end:end,partial:true))
    }
}

struct DateComparison {
    enum Dimension:Int,CaseIterable {case project,model,tool
        var kind:RankKind {
            switch self {case .project:return .project; case .model:return .model; case .tool:return .tool}
        }
    }
    struct Summary {
        let window:CompareDates.Window
        var amount=UsageSum([],net:false)
        var recordedDays=0,archive=false
        var calls:Int?=0
        var ratesAvailable=true
        var total:Int? {amount.complete ? amount.total:nil}
        var perDay:Double? {
            guard ratesAvailable,!window.elapsed,!window.partial,let total,
                  calendar.startOfDay(for:window.start)==window.start,
                  calendar.startOfDay(for:window.end)==window.end else {return nil}
            return Double(total)/Double(window.days)
        }
        var per100:Double? {
            guard ratesAvailable,let total,let calls,calls>0 else {return nil}
            return Double(total)*100/Double(calls)
        }
    }
    struct Contribution:Identifiable {
        let id:String
        let selected,reference:UsageSum?
        let delta:Int?
        // A contribution can reconcile the recorded totals even when one
        // side is missing. A change in usage requires both observations.
        var observedChange:Int? {selected != nil && reference != nil ? delta:nil}
        var coverage:String {
            if selected == nil {return L("仅对比期","Comparison only")}
            if reference == nil {return L("仅所选期","Selected only")}
            return "—"
        }
    }
    let selected,reference:Summary
    let change:Int?
    let recordedOnly:Bool
    let reason:String?
    let rows:[Dimension:[Contribution]]
    // Keep full totals and their (unavailable) deltas intact. Group changes
    // must reconcile to exactly the same timestamped subset as the headline.
    struct Timed {
        let selected,reference:Int
        let rows:[Dimension:[Contribution]]
        var change:Int {selected-reference}
    }
    let timed:Timed?
    private typealias Groups=[Dimension:[String:UsageSum]]

    init(snapshot:Snapshot,scope:SelectionScope,net:Bool,dates:CompareDates,gap:Bool,observed:Date?=nil,allowRecorded:Bool=false) throws {
        let windows=try dates.windows(at:min(observed ?? snapshot.captured,snapshot.captured))
        let c=calendar,today=c.startOfDay(for:snapshot.captured)
        func collect(_ window:CompareDates.Window,timedOnly:Bool=false)throws->(Summary,Groups) {
            var filter=scope.replacingTimeBounds(window.bounds)
            if dates.chart == nil {filter.clearTime()}
            let base=c.startOfDay(for:window.end)
            let first=c.dateComponents([.day],from:base,to:today).day! + (!window.partial && window.end==base ? 1:0)
            let end=c.dateComponents([.day],from:c.startOfDay(for:window.start),to:today).day!+1
            var summary=Summary(window:window),days=Set<Int>(),groups=Groups()
            let empty=UsageSum([],net:false)
            for e in snapshot.slice(first,end) {
                try Task.checkCancellation()
                if timedOnly && e.row.archiveTime {continue}
                guard window.includes(e.row.date),filter.contains(e) else {continue}
                let n=e.amount(net:net)
                days.insert(e.day)
                summary.amount.add(n)
                if e.row.archiveTime {summary.archive=true}
                if let call=e.row.primaryCall {
                    if call {summary.calls? += 1}
                } else {summary.calls=nil}
                groups[.project,default:[:]][e.project,default:empty].add(n)
                groups[.model,default:[:]][e.model,default:empty].add(n)
                groups[.tool,default:[:]][String(e.client),default:empty].add(n)
            }
            summary.recordedDays=days.count
            return (summary,groups)
        }
        var (a,current)=try collect(windows.selected), (b,prior)=try collect(windows.reference)
        let archiveNotice=PeriodComparison.archiveNotice(current:a.archive,prior:b.archive)
        if gap || archiveNotice != nil {a.ratesAvailable=false;b.ratesAvailable=false}
        selected=a;reference=b
        let blocked:String?
        recordedOnly=gap && allowRecorded
        if gap && !recordedOnly {blocked=L("部分来源读取不全或有排除时段，仅列出已读用量。","Some records are missing or excluded. Only recorded usage is shown.")}
        // A live selection can be compared with a finished reference.
        // A partial reference is valid only for explicitly matched intervals.
        else if b.window.partial && !(a.window.partial && (dates.align || dates.chart != nil)) {
            blocked=L("对比时段尚未结束，请改选已结束的对比日期。","The reference period is still in progress. Choose a reference period that has ended.")
        } else if a.amount.count==0 || b.amount.count==0 {blocked=L("有时段没有符合条件的记录，无法计算变化。","At least one period has no matches. There’s no change to calculate.")}
        else {blocked=nil}
        if let obstacle=blocked ?? archiveNotice {reason=obstacle}
        else if !a.amount.complete || !b.amount.complete {reason=L("缺少缓存读取明细，无法比较净用量。","Missing cache read counts prevent a comparison of net usage.")}
        else {reason=nil}
        change=reason==nil ? a.amount.total-b.amount.total:nil
        rows=try Self.contributions(current,prior,comparable:reason==nil)
        if archiveNotice != nil && blocked==nil {
            let (x,now)=a.archive ? try collect(a.window,timedOnly:true):(a,current)
            let (y,before)=b.archive ? try collect(b.window,timedOnly:true):(b,prior)
            if let selected=x.total,let reference=y.total {
                timed=Timed(selected:selected,reference:reference,rows:try Self.contributions(now,before,comparable:true))
            } else {timed=nil}
        } else {timed=nil}
    }
    private static func contributions(_ current:Groups,_ prior:Groups,comparable:Bool)throws->[Dimension:[Contribution]] {
        var output=[Dimension:[Contribution]]()
        for dim in Dimension.allCases {
            let now=current[dim] ?? [:], before=prior[dim] ?? [:]
            let keys=Set(now.keys).union(before.keys)
            var lines=[Contribution]()
            for id in keys {
                try Task.checkCancellation()
                let x=now[id],y=before[id]
                // A one-sided contribution explains the difference in recorded
                // totals, but a missing cell still displays as unobserved.
                let delta=comparable ? (x?.total ?? 0)-(y?.total ?? 0):nil
                lines.append(Contribution(id:id,selected:x,reference:y,delta:delta))
            }
            func weight(_ row:Contribution)->Int {
                row.delta.map(abs) ?? max(row.selected?.total ?? 0,row.reference?.total ?? 0)
            }
            output[dim]=lines.sorted {weight($0)==weight($1) ? $0.id<$1.id:weight($0)>weight($1)}
        }
        return output
    }
}

struct ComparisonRequest:Equatable {
    let dates:CompareDates, key:QueryKey, observed:Date, gap:Bool
    let allowRecorded:Bool
    init(_ model:Model,dates:CompareDates) {
        self.dates=dates
        let query=QueryKey(model),client=query.scope.coverageClient
        key=query
        let snapshot=model.snapshot
        // An earlier edit in the date pickers cannot certify the freshness of
        // a later chart selection. The chart reference always precedes it.
        let requestedThrough=dates.chart?.scope.time.map {
            Date(timeIntervalSinceReferenceDate:$0.upperBound.timeIntervalSinceReferenceDate.nextDown)
        } ?? dates.elapsedRange?.endExclusive ?? max(dates.last,dates.through)
        var at=snapshot.captured, stale=false
        for (i,r) in snapshot.readings.enumerated() where client==nil || i==client {
            // Installed tools without local usage have no comparable time window.
            if client == nil && model.isUsagePlaceholder(i) {continue}
            if model.waiting.contains(i) {stale=true}
            if r.events==0 && (r.absent || r.paused) && !model.keptOnPause.contains(r.tool) {continue}
            guard !model.sync.unverified.contains(r.tool),let success=model.sync.successful[r.tool],
                  !model.sync.late(r.tool,at:snapshot.captured),
                  success<=snapshot.captured || calendar.isDate(success,inSameDayAs:snapshot.captured)
            else {stale=true;continue}
            if calendar.isDate(success,inSameDayAs:snapshot.captured) {at=min(at,success)}
            else if requestedThrough>=calendar.startOfDay(for:success) {stale=true}
        }
        observed=at
        guard let pair=try? dates.windows(at:at) else {gap=true;allowRecorded=false;return}
        // Only a local coverage gap is eligible for a comparison of recorded
        // totals. Never relax time, freshness, or deliberate exclusion checks.
        let windows=[pair.selected,pair.reference]
        let blocked=stale || !snapshot.usesCurrentZone || windows.contains { win in
            query.gaps.contains { $0.start<win.bounds.upperBound && $0.end>win.start } ||
            model.rules.pausedSince.contains { tool,start in
                client.map{clients[$0]==tool} != false && start<win.bounds.upperBound
            }
        }
        let partial=windows.contains {model.sourceIncomplete(client:client,bounds:$0.bounds)}
        gap=blocked || partial
        allowRecorded=partial && !blocked
    }
}
