import Foundation

// Built on the menu query worker. A pinned menu can update the age of a
// snapshot without re-pricing its records or changing the rows a click opens.
struct MenuInsights {
    let change:String?, comparisonHelp:String
    let price:String?, compactPrice:String?, priceHelp:String
    let estimate:(summary:LocalPricing.Summary,currency:String,incomplete:Bool)?
    let recent:[Event]
    let recentBounds:Range<Date>
    private let captured:Date, sessionCount:Int
    private let reliable:Bool

    init(snapshot:Snapshot,query:MenuQuery,events:[Event],pricing:LocalPricing?,incomplete:Bool,
         comparisonIncomplete:Bool=false,recordedOnly:Bool=false) {
        captured=query.capture
        reliable = !incomplete && snapshot.captured==query.capture && snapshot.usesCurrentZone
        let span=PeriodRange(index:query.period,end:query.capture)
        func contains(_ e:Event)->Bool {
            (query.client==nil || e.client==query.client) && span.start<=e.row.date && e.row.date<=query.capture
        }
        let selected=events.allSatisfy(contains) ? events:events.filter(contains)
        let recentWindow=Self.activityBounds(ending:query.capture)
        recentBounds=recentWindow
        recent=selected.filter {
            recentWindow.contains($0.row.date) && Self.qualifies($0)
        }.sorted {a,b in a.row.date==b.row.date ? a.id<b.id:a.row.date>b.row.date}
        // A session key already includes the provider and the import scope.
        sessionCount=Set(recent.compactMap(\.conversation)).count
        let display=recordedOnly && (incomplete || comparisonIncomplete) && snapshot.captured==query.capture && snapshot.usesCurrentZone
        let result=Self.comparison(snapshot,query,selected,allowed:display || (reliable && !comparisonIncomplete))
        change=result.0.map{ display ? L("已记录 · ","Recorded · ")+$0:$0 }
        comparisonHelp=(display ? L("按两期已读记录对比。","Compares only recorded usage. "):"")+result.1

        guard let pricing,!selected.isEmpty else {
            estimate=nil;price=nil;compactPrice=nil
            priceHelp=pricing==nil ? L("在订阅设置中添加模型单价后，可查看 API 费用估算。","Add model rates in Subscriptions to see estimated API costs."):L("这段时间没有可估算费用的记录。","No records with pricing for this period.")
            return
        }
        let summary=pricing.value(selected)
        estimate=(summary,pricing.currency,!reliable)
        let partial = !reliable || summary.unpriced>0
        compactPrice=Self.compact(summary,currency:pricing.currency,incomplete:partial)
        let amount=pricing.currency+" "+spendAmount(summary.knownEquivalent)
        price=summary.priced==0 ? L("API 费用估算 —","Estimated API cost —"):(partial ? L("已知 API 费用估算 ","Partial estimate "):L("API 费用估算 ","Estimated API cost "))+amount
        var parts=[L("已估算 \(summary.priced.formatted())/\(selected.count.formatted()) 条","Priced \(summary.priced.formatted()) of \(AppLanguage.count(selected.count.formatted(),"record"))")]
        if !reliable {parts.append(L("仅计入已读取的记录","Includes only records Touken could read"))}
        for (count,label) in [(summary.missingRate,L("缺少适用的单价","No applicable rate")),(summary.missingModel,RankKind.unspecifiedLabel),
                              (summary.missingDetail,L("缺少用量明细","Missing usage details")),(summary.missingTime,L("仅有归档时间","Archive time only")),
                              (summary.missingCall,L("仅有累计用量","Cumulative usage only"))] where count>0 {
            parts.append(L("\(count.formatted()) 条"+label,label+" · "+AppLanguage.count(count.formatted(),"record")))
        }
        priceHelp=parts.joined(separator:" · ")+L("。按本机价表分别估算输入、缓存和输出，不随显示口径改变，不计入实付。",". Estimates use local input, cache and output rates, even when cache reads are hidden. They don’t count toward actual spending.")
    }

    static func qualifies(_ event:Event)->Bool {
        event.session != nil && !event.row.archiveTime && !event.row.cumulative && event.total>0
    }

    // The status item and a multi-day menu share today's live window. Keep
    // the inclusive scan instant when passing it to half-open report ranges.
    static func activityBounds(ending end:Date)->Range<Date> {
        let start=max(calendar.startOfDay(for:end),end.addingTimeInterval(-900))
        return start..<Date(timeIntervalSinceReferenceDate:end.timeIntervalSinceReferenceDate.nextUp)
    }
    static func activityLabel(_ bounds:Range<Date>,ending end:Date,count:Int)->String {
        let times=activityTimes(bounds.lowerBound,end)
        return L(times+" · \(count.formatted()) 个活跃会话",times+" · \(AppLanguage.count(count.formatted(),"active session"))")
    }
    var recentLabel:String {Self.activityLabel(recentBounds,ending:captured,count:sessionCount)}
    func shortRecentTitle(at now:Date)->Bool {
        recentCount(at:now) != nil && now.timeIntervalSince(captured)<60 && captured.timeIntervalSince(recentBounds.lowerBound)>=900
    }

    func recentCount(at now:Date)->Int? {
        guard reliable,sessionCount>0,now>=captured,now.timeIntervalSince(captured)<900,
              calendar.isDate(captured,inSameDayAs:now) else {return nil}
        return sessionCount
    }

    static func compactPrice(_ events:[Event],pricing:LocalPricing?,incomplete:Bool)->String? {
        guard let pricing else {return nil}
        return compact(pricing.value(events),currency:pricing.currency,incomplete:incomplete)
    }
    private static func compact(_ summary:LocalPricing.Summary,currency:String,incomplete:Bool)->String? {
        guard summary.priced>0 else {return nil}
        let partial=incomplete || summary.unpriced>0
        let value=summary.knownEquivalent
        // Never round a lower bound up, or a nonzero micro amount to zero.
        let style=FloatingPointFormatStyle<Double>.number.rounded(rule:partial ? .down:.toNearestOrAwayFromZero)
        let text:String
        if value>0 && value<0.01 || value>=1_000_000 {
            text=value.formatted(style.notation(.scientific).precision(.fractionLength(0...1)))
        } else {
            text=value.formatted(style.precision(.fractionLength(0...(value>=10 ? 1:2))))
        }
        return (partial ? "≥":"≈")+currency+" "+text
    }

    static func reference(_ query:MenuQuery)->Range<Date>? {prior(query)?.bounds}
    private static func prior(_ query:MenuQuery)->PeriodComparison.Window? {
        let now=query.capture,span=PeriodRange(index:query.period,end:now)
        // Share the calendar picker’s defaults, including the entire last
        // reference day and year-to-date handling across a leap day.
        return try? CompareDates(span,now:now).windows(at:now).reference
    }

    private static func comparison(_ snapshot:Snapshot,_ query:MenuQuery,_ selected:[Event],
                                   allowed:Bool)->(String?,String) {
        guard allowed else {return (nil,L("有时段的记录不完整，暂不比较。","Can’t compare periods with incomplete records."))}
        guard let prior=prior(query),prior.days>0 else {return (nil,L("无法确定上期。","Can’t determine the previous period."))}
        let cal=calendar,today=cal.startOfDay(for:query.capture)
        guard let last=cal.dateComponents([.day],from:prior.start,to:today).day else {return (nil,L("无法确定上期。","Can’t determine the previous period."))}
        var before=UsageSum([],net:query.net)
        let archived=selected.contains(where:{$0.row.archiveTime})
        // Count calendar days, excluding the midnight that starts the next
        // period. Read one day at a time even for the year-to-date preset.
        for day in (last-prior.days+1)...last {
            if Task.isCancelled {return (nil,"")}
            for e in snapshot.slice(day,day+1) where (query.client==nil || query.client==e.client) && prior.includes(e.row.date) {
                if e.row.archiveTime,let notice=PeriodComparison.archiveNotice(current:archived,prior:true) {return (nil,notice)}
                before.add(e.amount(net:query.net))
            }
        }
        if let notice=PeriodComparison.archiveNotice(current:archived,prior:false) {return (nil,notice)}
        let current=UsageSum(selected,net:query.net)
        guard current.count>0,before.count>0 else {return (nil,L("有时段没有记录，无法比较。","Both periods need usage records for a comparison."))}
        guard current.complete,before.complete else {return (nil,L("缺少缓存读取明细，无法比较净用量。","Net usage can’t be compared without cache read counts."))}
        let help=UsageBasis.title(query.net)+" · "+prior.caption+L(" 已记录 "," · ")+before.exact+L("，本期已记录 ",". This period · ")+current.exact+L("。",".")
        let base=before.total,now=current.total
        guard base>0 else {return (nil,L("上期用量为零，无法计算变化率。","Previous usage was zero, so there’s no percentage change. ")+help)}
        let label=query.period==0 ? L("昨日全天","yesterday’s total"):query.period==3 ? L("去年同期","last year"):L("上期","last period")
        guard let percent=AttributionChange.rate(now:now,before:base) else {return (L("与\(label)持平","Same as \(label)"),help)}
        if let factor=PeriodComparison.largeMultiple(now,from:base) {return (L("是\(label)的 \(factor)","\(factor) vs. \(label)"),help)}
        let change=(now>base ? "+":"−")+percent
        return (L("较\(label) \(change)","\(change) vs. \(label)"),help)
    }
}
