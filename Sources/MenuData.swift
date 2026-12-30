import Foundation

extension AccountCenter {
    // Cached labels need a redraw when a reading disappears or returns.
    func quotaDisplayDeadline(_ current:[VerifiedAllowance],at now:Date)->Date? {
        guard !requestsPaused else {return nil}
        var next=current.lazy.map { reading in
            let value=reading.value
            let access=self.state(reading.key.issuer).grokExpiration
            return min(value.observed.addingTimeInterval(OnlineWindow.validity),
                       value.reset ?? .distantFuture,access ?? .distantFuture)
        }.min()
        // After a clock rollback a cached report can be newer than the clock.
        // Schedule only a redraw, using the usual checks at its observation time.
        for (tool,state) in states {
            guard let observed=state.reply?.observed,observed>now,observed<(next ?? .distantFuture) else {continue}
            if !VerifiedAllowance.current([.init(tool,state:state)],at:observed).isEmpty {next=observed}
        }
        return next
    }
}

extension OnlineState {
    // These labels explain omissions from the verified set. They cannot make a
    // response eligible, schedule a request, or infer a login failure.
    func menuReadingExpired(at now:Date)->Bool {
        guard !busy,let report=activeReply(at:now),!report.windows.isEmpty else {return false}
        return validWindows(now).isEmpty
    }
    func menuReadingProblem(at now:Date)->String? {
        guard !busy,!signingIn,error == nil,enabled,!optedOut,let reply else {return nil}
        if reply.observed>now {return L("读数时间异常","Invalid reading time")}
        if menuReadingExpired(at:now) {return L("额度读数已过期","Quota reading expired")}
        if !verifiedAccount {return L("账户未核实","Account unverified")}
        if !validWindows(now).isEmpty {return L("暂无可核实的读数","No verified reading available")}
        return nil
    }
}

func menuTime(_ date:Date, date includeDate:Bool = false,reference:Date = Date()) -> String {
    usageStamp(date,reference:reference,includeDay:includeDate)
}

private func menuDay(_ date:Date,relativeTo reference:Date)->String {
    let formatter=DateFormatter()
    formatter.locale=AppLanguage.locale
    formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date,equalTo:reference,toGranularity:.year) ? "Md":"yMd")
    return formatter.string(from:date)
}

func menuResetTime(_ date:Date,relativeTo now:Date) -> String {
    let today=calendar.isDate(date,inSameDayAs:now)
    let time=(today ? L("今天 ","today ") : "")+menuTime(date,date:!today,reference:now)
    return L(time+" 重置","Resets "+time)
}

func menuPercent(_ value: Double) -> String {
    if value > 0 && value < 0.0001 {return "<0.01%"}
    if value < 1 && value >= 0.99995 {return ">99.99%"}
    return value.formatted(.percent.precision(.fractionLength(0...2)))
}

func menuRemaining(_ time:TimeInterval) -> String {
    let whole = max(Int(time),0)
    if whole < 60 {return L("不足 1 分钟","Less than a minute")}
    if whole < 3600 {return L("\(whole/60) 分钟","\(whole/60) min")}
    if whole < 86400 {return L("\(whole/3600) 小时"+(whole%3600 < 60 ? "":" \(whole%3600/60) 分钟"),"\(whole/3600)h"+(whole%3600 < 60 ? "":" \(whole%3600/60)m"))}
    return L("\(whole/86400) 天"+(whole%86400 < 3600 ? "":" \(whole%86400/3600) 小时"),"\(whole/86400)d"+(whole%86400 < 3600 ? "":" \(whole%86400/3600)h"))
}

extension Model {
    // Local readers and connected quota providers both count. A discovered CLI
    // alone is not a connection, and an empty day never hides a connection.
    var menuTools:[Int] {
        let local=availableTools
        return snapshot.readings.indices.filter { i in
            guard !snapshot.readings[i].paused,!paused.contains(clients[i]) else {return false}
            if local.contains(i) {return true}
            if let tool=SubscriptionTool(rawValue:i) {
                let state=accounts.state(tool)
                return state.enabled && !state.optedOut
            }
            if let service=ProviderAccess.Service(client:i) {return accounts.providers.state(service).connected}
            return false
        }
    }
}

func menuSlots(_ model:Model,visible:[Int]?=nil)->[Int] {
    let available=visible ?? model.menuTools
    return model.ui.savedMenuSlots?.filter(available.contains) ?? available
}

extension PlotCount {
    var menuValue: String {
        guard let value else {return "—"}
        return complete ? short(value) : shortLowerBound(value)
    }
}

struct MenuBucket: Identifiable, RecordedBucket {
    var interval:Range<Date> { bounds }
    let bounds:Range<Date>
    let title:String
    let tick:String
    var amount = PlotCount()
    var parts = RankTotals()
    fileprivate(set) var preparedHelp=""
    var id:Date {bounds.lowerBound}
    // Chart intervals can change on a clock tick. Keep just one event key
    // from the chosen bar, never its transient start time or a copy of its rows.
    struct Anchor:Equatable {
        let date:Date, id:String
        // Snapshot orders events newest first, breaking ties by event ID.
        // Look up the selected event without scanning a year's worth of data.
        private static func first(in events:[Event],before:(Event)->Bool)->Event? {
            var lo=0,hi=events.count
            while lo<hi {
                let mid=(lo+hi)/2
                if before(events[mid]) {lo=mid+1} else {hi=mid}
            }
            return lo<events.count ? events[lo]:nil
        }
        init?(_ bar:MenuBucket,in events:[Event]) {
            guard let e=Self.first(in:events,before:{$0.row.date>=bar.bounds.upperBound}),
                  bar.bounds.contains(e.row.date) else {return nil}
            date=e.row.date
            id=e.id
        }
        func exists(in events:[Event])->Bool {
            let match=Self.first(in:events) { e in
                e.row.date>date || (e.row.date==date && e.id<id)
            }
            return match?.row.date==date && match?.id==id
        }
    }
    func detail(asOf:Date) -> String {
        var text = title + " · " + amount.exact
        if amount.count>0 {text += L(" · \(amount.count.formatted()) 条记录"," · \(AppLanguage.count(amount.count.formatted(),"record"))")}
        if asOf < bounds.upperBound {text += L(" · 截至 "," · As of ") + localText(asOf,"HH:mm:ss")}
        return text
    }
}

extension MenuBucket {
    func tooltip(asOf:Date,net:Bool)->String {
        let summary=detail(asOf:asOf)+" · "+UsageBasis.title(net)
        guard amount.known>0 else {return summary}
        var items=PreviewPart.included(net:net).map {part in
            part.title+" "+part.value(parts).formatted(count:parts.count)
        }
        if parts.stackRemainder>0 {items.append(L("未拆分 ","Unclassified ")+parts.stackRemainder.formatted())}
        return summary+"\n"+items.joined(separator:" · ")
    }
}

struct MenuSeries {
    let minuteInterval:Int?
    let label:String
    let intervalLabel:String
    var bars:[MenuBucket] = []
    // Snapshot rows arrive newest first. A descending cursor keeps the
    // allocation bounded to one aggregate per interval, not one per row.
    private var cursor:Int

    // A dense chart is one tab stop. Move between actionable intervals
    // without offering empty bars as record links.
    func target(_ id:Date?, moving delta:Int = 0) -> MenuBucket? {
        guard let id else {return bars.last(where:{$0.amount.count>0})}
        guard let i=bars.firstIndex(where:{$0.bounds.contains(id) && $0.amount.count>0}) else {return nil}
        if delta<0 {return bars[..<i].last(where:{$0.amount.count>0}) ?? bars[i]}
        if delta>0 {return bars[(i+1)...].first(where:{$0.amount.count>0}) ?? bars[i]}
        return bars[i]
    }

    func target(for anchor:MenuBucket.Anchor,in events:[Event])->MenuBucket? {
        guard anchor.exists(in:events) else {return nil}
        return target(anchor.date)
    }

    func expandLabel(to expanded:MenuSeries)->String {
        if minuteInterval==expanded.minuteInterval {return L("展开图表 · ","Expand chart · ")+intervalLabel}
        return L(label+" · 展开后"+expanded.label, "Expand chart · "+expanded.intervalLabel)
    }

    // Centre ticks over their buckets, reserving room for the label at both
    // edges. A clipped last tick is particularly misleading in a pinned menu.
    func ticks(width:CGFloat)->[(index:Int,x:CGFloat)] {
        guard width>=40,!bars.isEmpty else {return []}
        let dx=width/CGFloat(bars.count)
        let step=max(1,Int(ceil(50/max(1,dx))))
        var result=[(index:Int,x:CGFloat)]()
        for i in stride(from:0,to:bars.count,by:step) {
            let x=min(width-20,max(20,dx*(CGFloat(i)+0.5)))
            if let last=result.last, x-last.x<41 {continue}
            result.append((i,x))
        }
        return result
    }
    init(_ range:PeriodRange, asOf:Date, columns:Int, calendar c:Calendar=calendar) {
        let elapsed = max(0,asOf.timeIntervalSince(range.start))
        let minutes = [5,10,15,30,60,90,120].first {Int(elapsed / Double($0*60)) < columns} ?? 120
        minuteInterval = range.index == 0 ? minutes : nil
        label = [L("每 \(minutes) 分钟","Every \(minutes) min"),L("每日","Daily"),L("每日","Daily"),L("每月","Monthly")][range.index]
        intervalLabel = [L("每柱 \(minutes) 分钟","\(minutes) min per bar"),L("每柱 1 天","1 day per bar"),L("每柱 1 天","1 day per bar"),L("每柱 1 个月","1 month per bar")][range.index]
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale
        formatter.calendar = c
        formatter.timeZone = c.timeZone
        let tickFormatter=DateFormatter()
        tickFormatter.locale=formatter.locale
        tickFormatter.calendar=c
        tickFormatter.timeZone=c.timeZone
        if range.index==0 {tickFormatter.dateFormat="HH:mm"}
        else if range.index==3 {tickFormatter.dateFormat=L("M 月","MMM")}
        else {tickFormatter.setLocalizedDateFormatFromTemplate("Md")}
        formatter.setLocalizedDateFormatFromTemplate(range.index==0 ? "Md":range.index==3 ? "yMMM":"yMd")
        let usesDST = c.timeZone.secondsFromGMT(for:range.start) != c.timeZone.secondsFromGMT(for:range.endExclusive)
        var lo=range.start
        while lo<=asOf && lo<range.endExclusive {
            let hi: Date
            let text: String
            if range.index == 0 {
                hi=min(lo.addingTimeInterval(Double(minutes*60)),range.endExclusive)
                let left=formatter.string(from:lo)+" "+tickFormatter.string(from:lo)
                let right=hi==range.endExclusive ? "24:00" : tickFormatter.string(from:hi)
                let tz = usesDST ? " " + (c.timeZone.abbreviation(for:lo) ?? "") : ""
                text=left+"–"+right+tz
            } else {
                let unit:Calendar.Component = range.index==3 ? .month : .day
                guard let next=c.dateInterval(of:unit,for:lo)?.end, next>lo else {break}
                hi=min(next,range.endExclusive)
                text=formatter.string(from:lo)
            }
            bars.append(MenuBucket(bounds:lo..<hi,title:text,tick:tickFormatter.string(from:lo)))
            lo=hi
        }
        cursor=bars.count-1
    }
    // Format only once on the query worker. A pinned panel otherwise builds
    // all 288 tooltips again on every clock tick and pointer movement.
    mutating func prepareHelp(_ query:MenuQuery) {
        for i in bars.indices {
            bars[i].preparedHelp=bars[i].tooltip(asOf:query.capture,net:query.net)
        }
    }
    mutating func record(_ row:MeasureRow, _ amount:Int?) {
        let t=row.date
        while cursor>=0 && t<bars[cursor].bounds.lowerBound {cursor-=1}
        if cursor>=0 && bars[cursor].bounds.contains(t) {
            bars[cursor].amount.add(amount)
            bars[cursor].parts.addToStack(row,amount:amount)
        }
    }
}

struct MenuSession: Identifiable {
    var cost:PreviewQuery.Cost?
    let id:String
    let includeDate:Bool
    let reference:Date
    var amount=PlotCount()
    var projects=Set<String>()
    var models=Set<String>()
    var latest=[Event]()
    var earliest:Date?
    mutating func record(_ event:Event, _ value:Int?) {
        amount.add(value)
        projects.insert(event.project)
        models.insert(event.model)
        earliest=event.row.date
        if latest.count<3 {latest.append(event)}
    }
}

extension Model {
    // Hiding balances changes presentation only. Local tracking and online
    // checks each have their own opt-in, independent of the display toggle.
    var menuLocalOff:Bool {
        connected && (snapshot.readings.allSatisfy(\.paused) || paused.isSuperset(of:clients))
    }
    func pausedMenuTool(_ client:Int?)->Int? {
        // A resumed reader can still have its old paused snapshot until the
        // first scan finishes. Let that scan display its normal progress.
        guard rules.allSuspended==nil,let client,snapshot.readings.indices.contains(client),
              paused.contains(clients[client]) || (snapshot.readings[client].paused && !waiting.contains(client))
        else {return nil}
        return client
    }
    var menuChecksEnabled:Bool {
        SubscriptionTool.allCases.contains {
            let state=accounts.state($0)
            return state.enabled && !state.optedOut
        } || accounts.providers.enabled
    }
    var menuHiddenChecks:String? {
        guard !quota,menuChecksEnabled,!accounts.requestsPaused,rules.allSuspended == nil else {return nil}
        return refreshPolicy.onlineInterval == nil
            ? L("已隐藏额度 · 可手动联网查询","Quotas hidden · Manual checks enabled")
            : L("已隐藏额度，仍会联网查询","Quotas hidden · Online checks continue")
    }
    // Opting out at first launch leaves no gap. An interrupted reader or a
    // deliberately excluded period can only supply a partial estimate.
    func menuGap(_ client:Int?,in bounds:Range<Date>,at time:Date,includingReader:Bool=true)->Bool {
        guard !bounds.isEmpty else {return false}
        if !snapshot.usesCurrentZone || rules.allSuspended != nil || readingBlocked ||
           (includingReader && sourceIncomplete(client:client,bounds:bounds)) {return true}
        return snapshot.readings.indices.contains { i in
            if client == nil && isUsagePlaceholder(i) {return false}
            if let client,i != client {return false}
            let name=clients[i]
            if keptOnPause.contains(name) || rules.pausedSince[name] != nil {return true}
            let source=snapshot.readings[i]
            guard !source.absent,!source.paused else {return false}
            return waiting.contains(i) || sync.unverified.contains(name) || sync.late(name,at:time) ||
                rules.exclusions.contains { ($0.tool==nil || $0.tool==name) && $0.coverageStart<bounds.upperBound && $0.end>bounds.lowerBound }
        }
    }
    func showMenuPricing() {
        guard connected,!privacy,!readingBlocked else {return}
        ui.settingsTab=PreferencePane.subscriptions.rawValue
        ui.reviewingSubscription=nil
        ui.showingSpending=true
        settings=true
    }
}

struct MenuQuery:Equatable {
    let capture:Date
    let zone=calendar.timeZone.identifier
    let period:Int
    let client:Int?
    let net:Bool
    let privacyEpoch:Int
    var pricingRevision=0
    var incomplete=false
    var incompleteTools=Set<Int>()
    func sameScope(as other:Self)->Bool {
        zone==other.zone && client==other.client && net==other.net && period==other.period && privacyEpoch==other.privacyEpoch &&
            pricingRevision==other.pricingRevision && incomplete==other.incomplete && incompleteTools==other.incompleteTools &&
            calendar.isDate(capture,inSameDayAs:other.capture)
    }
}

struct MenuDataset {
    let query:MenuQuery
    let period:PeriodRange
    let events:[Event]
    let insights:MenuInsights
    var compact:MenuSeries
    var expanded:MenuSeries
    var fine:MenuSeries?
    var overall=PlotCount()
    var totals=RankTotals()
    var sessions=[MenuSession]()
    var sessionsCount=0, missingCount=0
    var perTool=[Int:PlotCount]()
    var toolCosts=[Int:PreviewQuery.Cost]()
    var measurableTools:[Int] {perTool.keys.filter{perTool[$0]?.value != nil}.sorted()}
    var missingCache:Bool {query.net && overall.count>0 && overall.known==0}
    private(set) var hiddenByExclusion=false

    func pickerHelp(_ model:Model,tool:Int,now:Date)->String {
        if let amount=perTool[tool] {return amount.exact}
        // The picker compares every tool, even when the panel is filtered.
        // A failed read on another tool must not suppress a genuine empty day.
        let gap=model.menuGap(tool,in:period.bounds,at:query.capture)
        return MenuReadStatus(model,client:tool,now:now,incomplete:gap).empty
    }

    func expandedSeries(fiveMinutes:Bool)->MenuSeries {
        (fiveMinutes ? fine:nil) ?? expanded
    }

    init?(snapshot:Snapshot,query q:MenuQuery,unfiltered:Snapshot?=nil,pricing:LocalPricing?=nil,
          incomplete:Bool=false,comparisonIncomplete:Bool=false,recordedOnly:Bool=false) {
        query=q
        period=PeriodRange(index:q.period,end:q.capture)
        compact=MenuSeries(period,asOf:q.capture,columns:24)
        expanded=MenuSeries(period,asOf:q.capture,columns:45)
        if q.period==0 && expanded.minuteInterval != 5 {
            fine=MenuSeries(period,asOf:q.capture,columns:320)
        }
        let bounds=period.bounds
        let slice=snapshot.slice(0,period.days)
        let skipFuture=slice.first.map{$0.row.date>q.capture} ?? false
        if !skipFuture && q.client==nil {events=slice}
        else {events=slice.filter { $0.row.date<=q.capture && (q.client==nil || q.client==$0.client) }}
        // The unfiltered snapshot is supplied only when exclusions are active.
        // Check actual events for this tool and time, never just overlapping dates.
        if events.isEmpty,let raw=unfiltered,raw.captured==q.capture {
            for day in 0..<period.days {
                if Task.isCancelled {return nil}
                if raw.slice(day,day+1).contains(where:{
                    (q.client==nil || q.client==$0.client) && $0.row.date<=q.capture && bounds.contains($0.row.date)
                }) {hiddenByExclusion=true;break}
            }
        }
        let rates=pricing.map{CostContext(table:$0,incomplete:incomplete)}
        func toolRates(_ id:Int)->CostContext? {
            pricing.map{CostContext(table:$0,incomplete:q.incompleteTools.contains(id))}
        }
        var seen=Set<String>(), slots=[String:Int]()
        for (index,e) in events.enumerated() {
            if index%512 == 0 && Task.isCancelled {return nil}
            let row=e.row, t=row.date
            guard bounds.contains(t) else {continue}
            let value=e.amount(net:q.net)
            overall.add(value)
            if q.client == nil {
                perTool[e.client,default:PlotCount()].add(value)
                toolRates(e.client)?.add(row,to:&toolCosts[e.client])
            }
            totals.add(row,amount:value)
            compact.record(row,value)
            expanded.record(row,value)
            fine?.record(row,value)
            guard let key=e.conversation else {missingCount+=1;continue}
            if seen.insert(key).inserted && sessions.count<10 {
                slots[key]=sessions.count
                sessions.append(MenuSession(id:key,includeDate:period.days>1,reference:q.capture))
            }
            if let position=slots[key] {
                sessions[position].record(e,value)
                rates?.add(row,to:&sessions[position].cost)
            }
        }
        guard !Task.isCancelled else {return nil}
        insights=MenuInsights(snapshot:snapshot,query:q,events:events,pricing:pricing,
                              incomplete:incomplete,comparisonIncomplete:comparisonIncomplete,recordedOnly:recordedOnly)
        sessionsCount=seen.count
        compact.prepareHelp(q)
        expanded.prepareHelp(q)
        fine?.prepareHelp(q)
        // The chooser compares every tool over the period currently shown.
        // Keep it independent of the selected tool and exclude future records.
        if q.client != nil {
            for (i,e) in slice.enumerated() where !skipFuture || e.row.date<=q.capture {
                if i%512 == 0 && Task.isCancelled {return nil}
                perTool[e.client,default:PlotCount()].add(e.amount(net:q.net))
                toolRates(e.client)?.add(e.row,to:&toolCosts[e.client])
            }
        }
    }
}

// Consistent across menu, dashboard, selected filters and activity details.
// No conversation text or raw session identifier is displayed or stored.
func sessionTag(_ key:String) -> String {
    let n=key.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    return String(format:"#%05X",Int(n & 0xfffff))
}
func activityTimes(_ start:Date?,_ end:Date,includeDate:Bool=false,reference:Date?=nil) -> String {
    let anchor=reference ?? end
    guard let start else {return usageStamp(end,reference:anchor,includeDay:includeDate)}
    let crossesDay = !calendar.isDate(start,inSameDayAs:end)
    let crossesYear = !calendar.isDate(start,equalTo:end,toGranularity:.year)
    let a=usageStamp(start,reference:anchor,includeDay:includeDate || crossesDay,includeYear:crossesYear)
    if !crossesDay,calendar.isDate(start,equalTo:end,toGranularity:.minute) {return a}
    let b=usageStamp(end,reference:crossesDay ? anchor:end,includeDay:crossesDay,includeYear:crossesYear)
    return a+"–"+b
}
func quotaAge(_ observed:Date,at now:Date) -> String {
    let age=Int(now.timeIntervalSince(observed))
    if age<60 {return L("刚刚","Just now")}
    if age<3600 {return L("\(age/60) 分钟前","\(age/60) min ago")}
    return menuTime(observed,date:true,reference:now)
}

func resetCountdown(_ reset:Date,_ now:Date) -> String {
    let seconds=reset.timeIntervalSince(now)
    guard seconds>0 else {return L("已到重置时间","Reset due")}
    if seconds<60 {return L("不到 1 分钟后重置","Resets in under a minute")}
    let minutes=Int(seconds/60), hours=minutes/60, days=hours/24
    let units:[String]
    if days>0 {units=[L("\(days) 天",AppLanguage.count(String(days),"day")),hours%24==0 ? "" : L("\(hours%24) 小时","\(hours%24)h")]}
    else if hours>0 {units=[L("\(hours) 小时","\(hours)h"),minutes%60==0 ? "" : L("\(minutes%60) 分钟","\(minutes%60) min")]}
    else {units=[L("\(minutes) 分钟","\(minutes) min")]}
    let duration=units.filter{!$0.isEmpty}.joined(separator:" ")
    return L(duration+"后重置","Resets in "+duration)
}

// A menu selection is independent of the main window. Never use another
// provider's last check to date a failed read or an unverified saved copy.
struct MenuReadStatus {
    let summary:String
    let details:[String]
    let empty:String
    private(set) var needsAttention=false
    private(set) var awaitingFirstRead=false
    private(set) var lastSuccess:Date?
    private(set) var failedTool:Int?
    init(_ model:Model, client:Int?, now:Date, incomplete:Bool=false) {
        let selected=client.map{[$0]} ?? model.availableTools.filter{!model.isUsagePlaceholder($0)}
        var lines=[String](), successes=[Date](), failures=[Reading]()
        let waiting=client.map{model.waiting.contains($0)} ?? model.waiting.contains{!model.isUsagePlaceholder($0)}
        let checking=model.snapshot.readings.enumerated().contains { i,r in
            (client == nil || client == i) && r.issues.contains("checking")
        }
        var delayed=false
        for i in selected where model.snapshot.readings.indices.contains(i) {
            let r=model.snapshot.readings[i], name=r.tool
            let checking=model.waiting.contains(i)
            let unverified=model.sync.unverified.contains(name)
            var line=name+" · "+(checking ? L("读取中","Scanning…"):r.sourceStateLabel(unverified:unverified))
            if unverified && !checking {
                line += r.unavailable || r.partial ? L(" · 历史待核实，请重新读取"," · Rescan to verify history"):L(" · 请重新读取"," · Rescan")
            }
            if let success=model.sync.successful[name] {
                successes.append(success)
                line += L(" · 上次成功 "," · Last successful scan ")+menuTime(success,date:true,reference:now)
            }
            if r.unavailable {
                if failedTool==nil && !r.paused && !r.absent {failedTool=i}
                failures.append(r)
                if let check=model.sync.checks[name] {line += L(" · 检查于 "," · Checked ")+menuTime(check,date:true,reference:now)}
            }
            if model.sync.late(name,at:now) {delayed=true}
            lines.append(line)
        }
        details=lines
        if waiting || checking {summary=L("读取中","Scanning…");empty=L("正在读取用量…","Reading usage…")}
        else if !failures.isEmpty {
            if selected.count==1 {summary=failures[0].stateLabel}
            else {summary=failures.allSatisfy(\.missingUsageDetails) ? L("部分用量缺少明细","Some usage details are missing"):L("部分读取失败","Some sources unavailable")}
            empty=summary
            needsAttention=true
        } else if selected.contains(where:{model.sync.unverified.contains(clients[$0])}) {
            summary=L("历史待核实","History needs verification")
            empty=L("历史待核实，请重新读取用量","Rescan to verify usage history")
            needsAttention=true
        } else if selected.isEmpty {
            if model.menuLocalOff {
                summary=L("本机统计未开启","Local tracking off")
                let active=model.menuChecksEnabled && !model.accounts.requestsPaused
                let connected=active && (!model.allowances(at:now,client:nil).isEmpty ||
                    ProviderAccess.Service.allCases.contains{model.accounts.providers.state($0).current(at:now) != nil})
                let online=connected ? L("已连接额度查询","Quota checks connected"):L("已开启额度查询","Quota checks enabled")
                empty=active ? online+" · "+summary : summary
            } else {
                summary=L("未发现记录","No records found")
                empty=summary
            }
            needsAttention=true
        } else {
            if delayed {summary=L("用量更新延迟","Usage update delayed")}
            else if successes.count==selected.count, let t=successes.min() {
                lastSuccess=t
                summary=L("用量 ","Updated ")+menuTime(t,date:!calendar.isDate(t,inSameDayAs:now),reference:now)
            } else {awaitingFirstRead=true; summary=L("本机用量待更新","Local usage needs refreshing")}
            if delayed {empty=L("用量更新延迟，请稍后再试","Update delayed. Try again shortly.")}
            else if incomplete {empty=L("部分记录未能核实","Some records couldn’t be verified");needsAttention=true}
            else {empty=L("这段时间没有用量记录","No usage recorded for this period")}
        }
    }
}

extension MenuQuery {
    func isToday(_ now:Date)->Bool {calendar.isDate(capture,inSameDayAs:now)}
    func usageHeading(at now:Date,omitRange:Bool=false)->String {
        let name=client.map{clients[$0]+" · "} ?? ""
        if period==0 && isToday(now) {return name+L("今日用量","Today’s usage")}
        return name+L("历史用量","Past usage")+(omitRange ? "":" · "+periodName(period,now:now))
    }
    func quotaHeading(at now:Date)->String {
        if client != nil || period != 0 || !isToday(now) {return L("当前额度 · 全部账户","Current quota · All accounts")}
        return L("额度","Quota")
    }
    func periodName(_ index:Int,now:Date)->String {
        if isToday(now) {return [L("今天","Today"),L("7 天","7 days"),L("30 天","30 days"),L("今年","This year")][index]}
        return [menuDay(capture,relativeTo:now),L("7 天","7 days"),L("30 天","30 days"),localText(capture,L("yyyy 年","yyyy"))][index]
    }
}
extension MenuSession {
    // A page's timestamp does not establish the ordering of its entries.
    var finalEvent:Event? {
        guard let first=latest.first,!first.row.archiveTime,
              latest.dropFirst().first?.row.date != first.row.date else {return nil}
        return first
    }
    var timeLabel:String {
        guard let last=latest.first else {return L("时间未知","Time unknown")}
        if last.row.archiveTime {
            return L("归档于 ","Archived ")+menuDay(last.row.date,relativeTo:reference)
        }
        return activityTimes(earliest,last.row.date,includeDate:includeDate,reference:reference)
    }
}
