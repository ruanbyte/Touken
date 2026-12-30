import SwiftUI

// Unrecorded counterparts are deliberately absent. A recorded zero is a valid baseline.
struct GrowthBaseline {
    var projects = [String:UsageSum](), models = [String:UsageSum](), sessions = [String:UsageSum]()
    mutating func record(_ e:Event,scope:SelectionScope,net:Bool) {
        guard scope.timeSelection?.contains(e) != false,
              scope.client == nil || scope.client == e.client,
              scope.agent == nil || scope.agent == AgentRole(e),
              e.belongs(to:scope.session) else { return }
        let p = scope.project == nil || scope.project == e.project
        let m = scope.model == nil || scope.model == e.model
        // Facets ignore their own selection. An archived sibling can be
        // visible in that list even when the selected group is comparable.
        let value = e.row.archiveTime ? nil:e.amount(net:net)
        if m { projects[e.project,default:UsageSum([],net:net)].add(value) }
        if p { models[e.model,default:UsageSum([],net:net)].add(value) }
        if p && m, let key=scope.presenting(e).conversation { sessions[key,default:UsageSum([],net:net)].add(value) }
    }
}

// Use the entire filtered scope, including events with no session ID.
// Never scale by the first row, or show a share of an unknown total.
struct SessionShare {
    let amount:Int
    let total:Int
    var ratio:Double {Double(amount)/Double(total)}
    var label:String {usagePercent(amount,total)}

    static func available(in scope:RankTotals,incomplete:Bool)->Bool {
        !incomplete && scope.recordedDenominator != nil
    }
    init?(_ amount:Int?,of scope:RankTotals,incomplete:Bool = false) {
        guard Self.available(in:scope,incomplete:incomplete),
              let amount, (0...scope.amount.value).contains(amount) else {return nil}
        self.amount=amount
        total=scope.amount.value
    }
}

struct SessionGroup:Identifiable {
    let id:String,client:Int
    var earliest,latest:Date
    var archiveTime:Bool {totals.hasArchiveTime}
    var agent:AgentRole?
    var children=Set<String>()
    var projects=Set<String>(), models=Set<String>()
    var totals=RankTotals()
    mutating func record(_ e:Event,net:Bool,pricing:CostContext?=nil) {
        if let thread=e.session,thread != id {children.insert(thread)}
        let role=AgentRole(e)
        if totals.count==0 {agent=role}
        else if agent != role {agent=nil}
        earliest=min(earliest,e.row.date)
        latest=max(latest,e.row.date)
        projects.insert(e.project)
        models.insert(e.model)
        totals.add(e.row,amount:e.amount(net:net),pricing:pricing)
    }
    // The denominator must include records without session IDs, too.
    func share(of total:RankTotals,incomplete:Bool)->Double? {
        SessionShare(totals.complete ? totals.amount.value:nil,of:total,incomplete:incomplete)?.ratio
    }
    var interval:String {
        let crossesYear = !calendar.isDate(earliest,equalTo:latest,toGranularity:.year)
        let start=usageStamp(earliest,reference:latest,includeDay:true,includeYear:crossesYear)
        let end=usageStamp(latest,reference:earliest,includeDay:!calendar.isDate(earliest,inSameDayAs:latest),includeYear:crossesYear)
        let sameMinute=calendar.isDate(earliest,equalTo:latest,toGranularity:.minute)
        return (sameMinute ? start : start+" – "+end) + (archiveTime ? L(" · 含归档时间"," · Includes archive times"):"")
    }
}

struct ToolCoverage:Identifiable {
    let id:Int
    var count=0,attributed=0,logged=0,selected=0,identified=0
    mutating func record(_ event:Event) {
        count+=1
        if event.project != "-" {attributed+=1}
        if event.row.modelIsSelection {selected+=1}
        else if event.model != "—" && !event.model.isEmpty {logged+=1}
        if event.session != nil {identified+=1}
    }
}

struct SessionLedger {
    func ordered(_ order:UsageOrder,inputOnly:Bool,baseline:[String:UsageSum])->(UsageOrder,[SessionGroup]) {
        let visible=inputOnly ? groups.filter{inputFindings[$0.id] != nil}:groups
        let actual=order.resolved(visible,baseline:baseline,totals:\.totals,latest:\.latest)
        return (actual,actual.sorted(visible,baseline:baseline,totals:\.totals,latest:\.latest))
    }
    func canCompare(to base:[String:UsageSum])->Bool {
        !groups.isEmpty && UsageOrder.growth.resolved(groups,baseline:base,totals:\.totals,latest:\.latest) == .growth
    }
    let groups:[SessionGroup], coverage:[ToolCoverage]
    let pricing:CostContext?
    private(set) var missingCost:PreviewQuery.Cost?
    let timeline:SessionTimeline
    let context:SessionContext
    let inputFindings:[String:SessionContext.Finding]
    let inputRecordCount:Int
    var inputSelectionTitle:String {
        let n=inputFindings.count.formatted(),r=inputRecordCount.formatted()
        return L("高输入 \(n) 个会话 · \(r) 条记录","High input · \(AppLanguage.count(n,"session")) · \(AppLanguage.count(r,"record"))")
    }
    func inputRecords(in rows:[Event])->[Event] {
        guard !inputFindings.isEmpty else {return []}
        return rows.filter { row in row.conversation.map{inputFindings[$0] != nil} ?? false }
    }
    private(set) var missing=UsageSum([],net:false)
    let outlier:SessionGroup?
    let median:Double?
    init(_ rows:[Event],net:Bool,plots:PlotSeries?=nil,pricing:CostContext?=nil) throws {
        self.pricing=pricing
        var sessions=[String:SessionGroup](), tools=[Int:ToolCoverage]()
        var review=SessionContext.Builder()
        var chart=SessionTimeline(plots)
        for e in rows {
            try Task.checkCancellation()
            review.record(e)
            chart.record(e,net:net,pricing:pricing)
            tools[e.client,default:ToolCoverage(id:e.client)].record(e)
            guard let id=e.conversation else {
                missing.add(e.amount(net:net))
                pricing?.add(e.row,to:&missingCost)
                continue
            }
            sessions[id,default:SessionGroup(id:id,client:e.client,earliest:e.row.date,latest:e.row.date)].record(e,net:net,pricing:pricing)
        }
        timeline=chart
        context=review.finish()
        // Session keys include the provider and source scope, as in groups.
        inputFindings=Dictionary(uniqueKeysWithValues:context.findings.map{($0.session,$0)})
        inputRecordCount=context.findings.reduce(0){$0+(sessions[$1.session]?.totals.count ?? 0)}
        coverage=tools.values.sorted{$0.id<$1.id}
        groups=sessions.values.sorted {
            if $0.totals.complete != $1.totals.complete {return $0.totals.complete}
            if $0.totals.amount.value != $1.totals.amount.value {return $0.totals.amount.value > $1.totals.amount.value}
            return $0.id<$1.id
        }
        // A single unusually large session is worth reviewing. Avoid a noisy
        // warning for tiny samples, incomplete splits, or impossible baselines.
        if groups.count>=5, groups.allSatisfy({$0.totals.complete}), let peak=groups.first {
            let mid=groups.count/2, lo=groups[mid].totals.amount.value, hi=groups[(groups.count-1)/2].totals.amount.value
            let center=Double(lo)/2+Double(hi)/2
            median=center
            outlier=center>0 && Double(peak.totals.amount.value) >= 3*center && peak.totals.amount.value>=10_000 ? peak:nil
        } else {median=nil;outlier=nil}
    }
}

enum UsageOrder:String,CaseIterable {
    case total="用量", cost="API 等值费用", growth="较上期增量", perEvent="每条平均用量", cache="缓存读取", recent="最近活跃"
    var localizedTitle:String {
        switch self {
        case .total:return L(rawValue,"Usage")
        case .cost:return L(rawValue,"Estimated API cost")
        case .growth:return L(rawValue,"Change")
        case .perEvent:return L(rawValue,"Avg per record")
        case .cache:return L(rawValue,"Cache reads")
        case .recent:return L(rawValue,"Last active")
        }
    }
    var note:String {
        switch self {
        case .total:return L("按用量从高到低排列","Highest usage first")
        case .cost:return L("按已知 API 等值费用从高到低排列，无法估算的排在最后。","Highest known API estimate first. Unpriced items appear last.")
        case .growth:return L("按本期用量减去上期用量排序，无法比较的排在最后","Sort by change since the previous period. Items without a comparison appear last.")
        case .perEvent:return L("总用量除以记录数。一条记录可能包含多次请求。","Total usage divided by record count. Each record may include several requests.")
        case .cache:return L("按缓存读取量排序，即使已从用量中扣除","Sort by cache reads, even when excluded from totals")
        case .recent:return L("最近有记录的排在前面","Most recent activity first")
        }
    }
    func value(_ totals:RankTotals,_ latest:Date,_ baseline:UsageSum?) -> Double? {
        switch self {
        case .total:return totals.complete ? Double(totals.amount.value):nil
        case .cost:
            guard let summary=totals.cost?.summary,summary.priced>0 else {return nil}
            return summary.knownEquivalent
        case .growth:
            guard let baseline,baseline.complete,totals.complete,!totals.hasArchiveTime else {return nil}
            return Double(totals.amount.value-baseline.total)
        case .perEvent:return totals.complete ? Double(totals.amount.value)/Double(totals.count):nil
        case .cache:return totals.count>0 && totals.read.known == totals.count ? Double(totals.read.value):nil
        case .recent:return latest.timeIntervalSinceReferenceDate
        }
    }
    func display(_ totals:RankTotals,_ latest:Date,_ baseline:UsageSum?)->String {
        if self == .total {return totals.amount.formatted(count:totals.count,condensed:true)}
        if self == .cost {return totals.cost?.inlinePrice ?? "—"}
        if self == .cache {return totals.read.formatted(count:totals.count,condensed:true)}
        guard let n=value(totals,latest,baseline) else {return "—"}
        switch self {
        case .growth:return baseline.map{PeriodComparison.signed(totals.amount.value-$0.total)} ?? "—"
        case .recent:return usageStamp(latest,reference:Date(),includeDay:true)
        default:return n>0 && n<0.1 ? "<0.1" : n.formatted(.number.precision(.fractionLength(0...1)))
        }
    }
    // Keep the caller's preference, but never sort a whole list of missing
    // values by opaque identifiers. The column labels use the effective order.
    func resolved<T:Identifiable>(_ items:[T], baseline:[String:UsageSum],totals:KeyPath<T,RankTotals>,latest:KeyPath<T,Date>)->UsageOrder where T.ID == String {
        guard self != .total && self != .recent else {return self}
        return items.contains {value($0[keyPath:totals],$0[keyPath:latest],baseline[$0.id]) != nil} ? self : .total
    }
    func fallback(singular:String)->String {
        switch self {
        case .growth:return L("没有可与上期比较的\(singular)，已按用量排序。","No \(singular.lowercased()) can be compared with the previous period. Sorted by usage.")
        case .cost:return L("暂无可估算的 API 费用，已按用量排序。","No API estimates available. Sorted by usage.")
        case .cache:return L("缺少完整的缓存读取量，已按用量排序。","Cache read counts are incomplete. Sorted by usage.")
        default:return L("无法计算每条记录的平均用量，已按用量排序。","No per-record average available. Sorted by usage.")
        }
    }
    func sorted<T:Identifiable>(_ items:[T], baseline:[String:UsageSum],totals:KeyPath<T,RankTotals>,latest:KeyPath<T,Date>)->[T] where T.ID == String {
        if self == .total {return items}
        func score(_ item:T)->Double {
            value(item[keyPath:totals],item[keyPath:latest],baseline[item.id]) ?? -.infinity
        }
        return items.sorted {a,b in
            let x=score(a), y=score(b)
            return x == y ? a.id<b.id : x>y
        }
    }
}

struct UsageSortPicker:View {
    @Binding var order:UsageOrder
    @Environment(\.showsUsageCosts) private var showsCosts
    var body:some View {
        Picker(L("排序","Sort"),selection:$order) {
            ForEach(UsageOrder.allCases.filter{showsCosts || $0 != .cost},id:\.self) { item in Text(item.localizedTitle).tag(item) }
        }.pickerStyle(.menu).fixedSize().help(order.note).accessibilityLabel(L("排序方式","Sort by")).accessibilityHint(order.note)
    }
}

// A drill returns to the list that opened it. A menu snapshot has a separate
// outer destination, so returning to its own search never releases the snapshot.
final class DrillReturn {
    let origin:NavigationState
    let drill:SelectionScope
    let period:PeriodRange
    let report:UUID?
    let destination:PreviewPage
    init(origin:NavigationState,drill:SelectionScope,period:PeriodRange,report:UUID?,destination:PreviewPage = .activity) {
        self.origin=origin
        self.drill=drill
        self.period=period
        self.report=report
        self.destination=destination
    }
    var label:String {
        if origin.page == .overview {return L("返回用量概览","Back to Overview")}
        if origin.page == .project || origin.page == .model {return L("返回","Back to ")+origin.page.localizedTitle}
        if origin.page == .sessions {return L("返回会话列表","Back to Sessions")}
        if !origin.search.isEmpty {return L("返回搜索结果","Back to Search Results")}
        return report == nil ? L("返回全部记录","Back to All Records") : L("返回所选记录","Back to Selection")
    }
    var analysisNote:String? {
        guard origin.page == .activity, destination == .project || destination == .model || destination == .sessions else {return nil}
        var removed=[String]()
        if !origin.search.isEmpty {removed.append(L("搜索条件","search terms"))}
        if origin.filter.session != nil && drill.session == nil {removed.append(L("会话筛选","session filters"))}
        if origin.filter.timeSelection != drill.timeSelection {removed.append(L("临时时段","temporary dates"))}
        return removed.isEmpty ? nil : L("分析未沿用","Analysis excludes ")+removed.joined(separator:L("、",", "))+L("。",".")
    }
}

extension Model {
    var navigationOrigin:NavigationState {
        NavigationState(page:ui.page,filter:ui.filter,search:search,scroll:ui.scroll,searchFocused:ui.searchFocused,
                        endDay:anchor,period:period,customDays:customDays,rollingOffset:periodRange.rollingOffset,
                        subscriptionID:ui.report == nil ? ui.subscription?.id : nil,
                        recordID:ui.markedRecord,parent:activeReturn,activityOrder:ui.activityOrder,sessions:ui.sessions)
    }
    var activeReturn:DrillReturn? {
        // Editing the destination's filters never changes the list we came from.
        // A different page, report, or date range still ends the visit.
        guard let back=ui.drillBack, ui.page == back.destination,
              back.period.sameSelection(as:ui.report?.period ?? periodRange), ui.report?.id==back.report else {return nil}
        return back
    }
    // Keep the inspected column at the same position as live readings advance.
    // Explicit record filters in ui.filter keep their absolute timestamps.
    func refreshPlotSelection(from old:PeriodRange,to new:PeriodRange) {
        guard new.isLast24Hours,old.sameSelection(as:new) else {return}
        if let selection=ui.sessions.timeline,let index=old.rollingHours.firstIndex(of:selection) {
            ui.sessions.timeline=new.rollingHours[index]
        }
        if let plot=ui.pendingReturn?.plotCursor,let index=old.rollingHours.firstIndex(of:plot.interval) {
            ui.pendingReturn?.plotCursor=PlotCursor(heat:plot.heat,interval:new.rollingHours[index])
        }
    }
    func restoreNavigation(_ old:NavigationState,from previous:PeriodRange?=nil) {
        ui.pendingReturn=old
        ui.page=old.page
        ui.filter=old.filter
        if ui.report == nil,let saved=ui.suspendedSubscription,saved.id==old.subscriptionID {
            let current = !saved.followsToday || old.endDay==calendar.dateComponents([.year,.month,.day],from:snapshot.captured)
            let valid = localPreferences == nil || SubscriptionBook(localPreferences)[saved.client]?.schedule==saved.schedule
            ui.subscription = !privacy && saved.client==old.filter.client && current && valid ? saved : nil
        }
        search=old.search
        ui.activityOrder=old.activityOrder
        ui.sessions=old.sessions
        if let previous {refreshPlotSelection(from:previous,to:ui.report?.period ?? periodRange)}
        ui.scroll=old.scroll
        ui.markedRecord=old.recordID
        ui.drillBack=old.parent
        detailID=nil
    }
    func returnToList() {
        guard let back=activeReturn else {return}
        restoreNavigation(back.origin,from:back.period)
    }
    var hasSessionBack:Bool {activeReturn?.origin.page == .sessions}
    func backToSessions() {
        if hasSessionBack {returnToList()}
    }
    func inspectSession(_ item:SessionGroup) {
        var scope=ui.filter
        scope.session=item.id
        scope.sessionTitle=clients[item.client]+" "+sessionTag(item.id)+" · "+item.interval
        openUsage(.activity,scope:scope)
    }
    // A column is a local reading until the user opens records. Keep any
    // narrower filter brought over from Overview (including part of a day).
    func inspectSessionColumn(_ bin:PlotBin,item:SessionGroup?=nil) {
        let name=item.map{clients[$0.client]+" "+sessionTag($0.id)+" · "+$0.interval}
        openSessionInterval(bin.interval,title:bin.title,session:item?.id,sessionTitle:name)
    }
    private func openSessionInterval(_ bounds:Range<Date>,title:String,session:String?,sessionTitle:String?) {
        let overlap=ui.filter.time?.clamped(to:bounds) ?? bounds
        guard !overlap.isEmpty else {return}
        var scope=ui.filter
        if let session {
            scope.session=session
            scope.sessionTitle=sessionTitle ?? sessionTag(session)
        }
        let label=overlap==bounds ? title :
            PeriodComparison.Window(start:overlap.lowerBound,end:overlap.upperBound,partial:false).overviewCaption
        scope.timeSelection = .init(bounds:overlap,title:label,origin:ui.report?.period ?? periodRange,
                                    loggedOnly:session != nil || scope.timeSelection?.loggedOnly == true)
        openUsage(.activity,scope:scope)
    }
    // A session hour is temporary. Keep edits to the other filters made in
    // activity, and restore the user's time selection only if that hour remains.
    func analyze(_ key:String,by page:PreviewPage,recordID:String? = nil) {
        var origin = navigationOrigin
        if ui.page == .activity {origin.recordID=recordID}
        var filter=origin.filter
        if let back=origin.parent,back.origin.page == .sessions,back.drill.session != nil,
           back.drill.time != nil,back.drill.timeSelection==filter.timeSelection {
            filter.timeSelection=back.origin.filter.timeSelection
        }
        filter.session=nil
        filter.sessionTitle=""
        switch page {
        case .project: filter.project=key
        case .model: filter.model=key
        case .sessions:
            guard origin.page == .activity else {return}
            filter.session=key
            filter.sessionTitle=sessionTag(key)
            ui.sessions=SessionListState(order:ui.sessionOrder,expanded:key)
        default: return
        }
        ui.pendingReturn=nil
        ui.drillBack = (ui.page == .activity || ui.page == .sessions)
            ? DrillReturn(origin:origin,drill:filter,period:ui.report?.period ?? periodRange,report:ui.report?.id,destination:page)
            : nil
        ui.markedRecord=nil
        ui.filter=filter
        search=""
        ui.page=page
    }
    // Preserve the current time slice, report and scroll position. A
    // point in a ranking represents this scope, including any session.
    func openUsage(_ destination:PreviewPage,project:String?=nil,engine:String?=nil) {
        var scope=ui.filter
        if let project {scope.project=project}
        if let engine {scope.model=engine}
        openUsage(destination,scope:scope)
    }
    func viewSessionRecords(_ key:String,title:String,project:String?=nil,engine:String?=nil) {
        var scope=ui.filter
        if let project {scope.project=project}
        if let engine {scope.model=engine}
        scope.session=key
        scope.sessionTitle=title
        openUsage(.activity,scope:scope)
    }
    private func openUsage(_ destination:PreviewPage,scope:SelectionScope) {
        let origin=navigationOrigin
        guard origin.page != destination || origin.filter != scope || !origin.search.isEmpty else {return}
        // Links between the overview and an analysis can lead back to the
        // same selection. Reuse that visit instead of stacking duplicate pages.
        var prior=origin.parent
        while let visit=prior?.origin {
            if visit.page == destination && visit.filter == scope && visit.search.isEmpty {
                restoreNavigation(visit,from:prior?.period)
                return
            }
            prior=visit.parent
        }
        ui.drillBack=DrillReturn(origin:origin,drill:scope,period:ui.report?.period ?? periodRange,
                                report:ui.report?.id,destination:destination)
        ui.pendingReturn=nil
        ui.filter=scope
        ui.markedRecord=nil
        search=""
        ui.page=destination
    }
    func inspectProject(_ key:String) {
        openUsage(.project,project:key)
    }
}

struct AgentFilter:View {
    let model:Model,query:PreviewQuery
    @ViewBuilder var body:some View {
        if !query.agentChoices.isEmpty {
            HStack(spacing:6) {
                Text(L("代理归属","Agent")).foregroundStyle(Color.previewDetail).padding(.trailing,4)
                ForEach(query.agentChoices) {role in
                    let selected=query.key.scope.agent==role
                    let sum=query.agentSums[role] ?? UsageSum([],net:query.key.net)
                    Button {model.selectAgent(role)} label:{
                        HStack(spacing:5) {
                            if selected {Image(systemName:"checkmark").imageScale(.small)}
                            Text(role.localizedTitle)
                            Text(sum.display).fontWeight(.semibold)
                        }.padding(.horizontal,9).frame(minHeight:28)
                    }.buttonStyle(PreviewHover(active:selected,pill:true))
                        .background(.primary.opacity(selected ? 0:0.065),in:Capsule())
                        .accessibilityIdentifier("agent."+role.code)
                        .accessibilityLabel(role.localizedTitle).accessibilityValue(sum.exact)
                        .accessibilityAddTraits(selected ? .isSelected:[])
                        .help(role.explanation+"\n"+sum.exact)
                }
                Spacer(minLength:0)
            }
            if query.key.scope.agent == .unknown {
                Text(AgentRole.unknown.explanation).foregroundStyle(Color.previewDetail)
            }
        } else if model.ui.report==nil,let index=clients.firstIndex(of:"Codex"),
                  !model.paused.contains("Codex"),query.rows.contains(where:{$0.client==index && $0.row.primaryCall==nil && !$0.row.cumulative && !$0.row.archiveTime}) {
            HStack {
                Text(L("部分 Codex 记录无法区分主会话和子代理。","Some Codex records don’t distinguish main sessions from subagents.")).foregroundStyle(Color.previewDetail)
                Button(L("重新读取 Codex","Rescan Codex")){model.recount(index)}.buttonStyle(.link)
                    .disabled(model.loading || model.clearing)
            }
        }
    }
}

struct SessionAnalysis:View {
    let model:Model,query:PreviewQuery
    @Environment(\.showsUsageCosts) private var showsCosts
    private var costsVisible:Bool {showsCosts && !model.privacy}
    private var order:UsageOrder {model.ui.sessionOrder == .cost && !costsVisible ? .total:model.ui.sessionOrder}
    private var limit:Int {model.ui.sessionLimit}
    private var expanded:String? {model.ui.expandedSession}
    private var ledger:SessionLedger {query.analytics}
    private var inputOnly:Bool {model.ui.sessions.inputOnly}
    private var base:[String:UsageSum] {query.recordedComparison(model)?.baseline.sessions ?? [:]}
    private var chart:SessionTimeline {ledger.timeline}
    private var selected:Int? {chart.selection(model.ui.sessions.timeline)}
    private var selection:PlotBin? {selected.map{chart.bins[$0]}}
    private var shareScope:RankTotals {selected.map{chart.columns[$0]} ?? query.ranks.totals}
    private var left:CGFloat {wide ? 264:204}
    private var right:CGFloat {wide ? 176:147}
    // Use the existing scroll viewport so wide timelines do not lay out twice.
    var wide=false
    @State private var cursor=SessionTimelineCursor()
    @FocusState private var focusedRecord:String?
    private func counts(_ sessions:Int)->String {
        let n=sessions.formatted(),r=(inputOnly ? ledger.inputRecordCount:query.rows.count).formatted()
        let count=L("\(n) 个会话 · \(r) 条记录",AppLanguage.count(n,"session")+" · "+AppLanguage.count(r,"record"))
        if inputOnly || ledger.missing.count==0 {return count}
        let missing=ledger.missing.count.formatted()
        return count+L("（\(missing) 条未归属）"," (\(missing) unassigned)")
    }
    private var canNameSessions:Bool {
        model.analyzesTurns && !model.privacy && model.ui.report==nil &&
            ledger.coverage.contains(where:{TurnPermission.supports($0.id) && $0.identified>0})
    }
    private func header(_ count:Int)->some View {
        let heading=Text(counts(count)).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("sessions.counts")
        let controls=HStack(spacing:8) {
            if !ledger.groups.isEmpty || inputOnly {inputFilter.fixedSize()}
            if count>0 {
                UsageSortPicker(order:Binding(get:{order},set:{model.ui.sessionOrder=$0}))
                    .environment(\.showsUsageCosts,costsVisible)
            }
        }
        return ViewThatFits(in:.horizontal) {
            HStack(spacing:8) {
                heading
                Spacer(minLength:0)
                if canNameSessions {SessionTitleToggle(model:model)}
                controls.fixedSize()
            }
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:8) {
                    heading
                    Spacer(minLength:0)
                    if canNameSessions {SessionTitleToggle(model:model)}
                }
                controls.frame(maxWidth:.infinity,alignment:.trailing)
            }
        }
    }
    var body:some View {
        let previous=base
        let (actual,sorted)=ledger.ordered(order,inputOnly:inputOnly,baseline:previous)
        VStack(alignment:.leading,spacing:10) {
            Divider()
            header(sorted.count)
            if !query.agentChoices.isEmpty { AgentFilter(model:model,query:query) }
            if inputOnly {reviewNote}
            if actual != order && !sorted.isEmpty {Text(order.fallback(singular:L("会话","Session"))).foregroundStyle(Color.previewDetail)}
            if actual == .cost && selected != nil {
                Text(L("显示选中时段的费用，仍按原范围内的已知费用排序。","Showing the selected interval. Sorting uses estimated costs for the original period."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            if sorted.isEmpty && inputOnly {
                Button(L("查看全部会话","Show All Sessions")){toggleInput()}.buttonStyle(.link)
            } else {
                LazyVStack(alignment:.leading,spacing:0,pinnedViews:[.sectionHeaders]) {
                    Section {
                        ForEach(sorted.prefix(limit)) { item in
                            VStack(alignment:.leading,spacing:0) {
                                Divider()
                                sessionRow(item,previous[item.id],actual:actual)
                                if inputOnly && expanded != item.id, let finding=ledger.inputFindings[item.id] {
                                    SessionInputEvidence(finding:finding)
                                }
                                if expanded == item.id {details(item)}
                            }
                        }
                        if !inputOnly && ledger.missing.count>0 {
                            Divider()
                            unassigned
                        }
                    } header:{
                        SessionTimelineHeader(model:model,chart:chart,cursor:cursor,left:left,right:right,
                            showsShare:shareScope.recordedDenominator != nil)
                    }
                }
                if sorted.count>limit {
                    Button(L("再显示 \(min(30,sorted.count-limit)) 个会话","Show \(min(30,sorted.count-limit)) more")) {model.ui.sessionLimit+=30}
                        .buttonStyle(.link).frame(maxWidth:.infinity)
                }
            }
            VStack(alignment:.leading,spacing:4) {
                if !timelineNote.isEmpty {
                    Text(timelineNote).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                        .help(chart.archived.count > 0 ? timelineNote + " · " + chart.archived.exact : timelineNote)
                }
                if query.agentChoices.isEmpty { AgentFilter(model:model,query:query) }
            }.font(ToukenType.detail)
        }
        .font(ToukenType.body).monospacedDigit().padding(.bottom,10)
        .onChange(of:order){resetRows()}
        .onChange(of:model.ui.filter){resetRows(clearColumn:true)}
        .onChange(of:query.key.period){old,new in
            if !old.sameSelection(as:new) {resetRows(clearColumn:true)}
            else if model.ui.page == .sessions && model.ui.pendingReturn == nil {
                model.refreshPlotSelection(from:old,to:new)
            }
        }
        UsageInsights(model:model,query:query)
    }
    private var timelineNote:String {
        var notes=[String]()
        if !query.count.complete && !query.rows.isEmpty {
            notes.append(L("≥ 表示下限，— 表示用量未知","≥ marks a lower bound and — means unknown usage"))
        }
        if !inputOnly && chart.archived.count>0 {
            let n=chart.archived.count.formatted()
            notes.append(L("\(n) 条仅有归档时间，计入合计，未绘入时间线","\(AppLanguage.count(n,"record")) with archive times only, included in totals but omitted from the timeline"))
        }
        return notes.joined(separator:" · ")
    }
    private func toggleInput() {
        model.ui.sessions.inputOnly.toggle()
        resetRows()
    }
    private var inputFilter:some View {
        let count=ledger.context.matchingCount?.formatted()
        return Button(action:toggleInput) {
            HStack(spacing:5) {
                Image(systemName:inputOnly ? "checkmark.circle.fill":"line.3.horizontal.decrease.circle")
                Text(count.map{L("高输入会话 \($0) 个","High-input sessions (\($0))")} ?? L("高输入会话 · 无法判断","High input · Unknown")).fontWeight(inputOnly ? .semibold:.regular)
            }.padding(.horizontal,10).frame(minHeight:28)
        }.buttonStyle(PreviewHover(active:inputOnly,pill:true))
        .help(inputOnly ? L("查看全部会话","Show All Sessions"):L("只看加权输入较多、输出相对少的会话。上方用量不变。","Show sessions with high weighted input and relatively little output. The totals above stay the same."))
        .accessibilityLabel(count.map{L("高输入会话 \($0) 个","High input, "+AppLanguage.count($0,"session"))} ?? L("高输入会话，当前记录不足以判断","High input, not enough data to tell"))
        .accessibilityAddTraits(inputOnly ? .isSelected:[])
        .accessibilityIdentifier("sessions.context")
    }
    @State private var showCriteria=false
    private var reviewNote:some View {
        let review=ledger.context
        let checked=review.checked.formatted(), skipped=review.skipped.formatted()
        let scope=L("已检查 \(checked) 个会话","Checked \(AppLanguage.count(checked,"session"))") + (review.skipped>0 ? L("，跳过 \(skipped) 个",", skipped \(skipped)"):"")
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:10) {
                Text(scope)
                Button(showCriteria ? L("收起说明","Hide explanation"):L("如何判断？","How is this calculated?")){showCriteria.toggle()}.buttonStyle(.link)
                    .foregroundStyle(model.ui.linkTint)
                    .accessibilityIdentifier("sessions.criteria")
                if !review.findings.isEmpty {
                    Spacer(minLength:4)
                    Button(L("显示全部会话","Show All Sessions")){toggleInput()}
                        .buttonStyle(.link).foregroundStyle(model.ui.linkTint)
                        .accessibilityIdentifier("sessions.showAll")
                }
            }
            Text(ledger.inputSelectionTitle+L("。上方合计含本期 \(query.rows.count.formatted()) 条记录。导出默认使用筛选结果。",". Totals cover all \(AppLanguage.count(query.rows.count.formatted(),"record")) in range. Exports default to this selection."))
                .fixedSize(horizontal:false,vertical:true)
            if showCriteria {
                Text(L("加权输入 = 非缓存输入 + 缓存读取 × 0.1 + 缓存写入 × 1.25。未单列写入时，未拆分的输入按 1 倍计，结果为下限。","Weighted input = uncached input + cache reads × 0.1 + cache writes × 1.25. When writes aren’t listed separately, combined input counts at 1×, giving a lower bound."))
                Text(L("加权输入至少 75,000 tokens，且至少是输出的 25 倍。输出为零时只看输入量。","Weighted input must reach 75,000 tokens and at least 25× the output. With zero output, only the input threshold applies."))
                Text(L("同一项目和工具在 7 天内有多次会话时，若加权输入达到上一次的 2 倍，会标出变化。","For sessions in the same project and tool within seven days, Touken flags a doubling of weighted input since the previous session."))
                if review.skipped>0 {Text(L("跳过含已识别子代理、归档时间或累计记录的会话，以及明细不足的会话。","Sessions with known subagents, archive timestamps, cumulative records, or incomplete details are skipped."))}
            }
            if review.findings.isEmpty {
                Text(review.checked==0 ? L("当前记录不足以判断。","Not enough data to tell."):L("已检查的会话中，没有符合条件的会话。","None of the sessions checked meet these criteria."))
            } else if showCriteria {
                Text(L("审阅长文时输入多很常见。换任务时，可以新开会话，只带上目标、必要文件和报错。","High input is common when reviewing long documents. For a new task, start a fresh session with the goal, essential files, and any errors."))
            }
        }.foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }
    private func resetRows(clearColumn:Bool=false) {
        guard model.ui.page == .sessions,model.ui.pendingReturn == nil else {return}
        model.ui.sessionLimit=30
        model.ui.expandedSession=nil
        if clearColumn {
            model.ui.sessions.timeline=nil
            cursor.hover=nil
            cursor.keyboard=nil
        }
    }
    private func strip(_ key:String?)->some View {
        SessionTimelineStrip(model:model,chart:chart,cursor:cursor,values:chart.rows[key] ?? [:],unassigned:key==nil)
            .frame(height:54).accessibilityHidden(true)
    }
    private func reading(_ key:String?,total:UsageSum)->UsageSum {
        guard let selected else {return total}
        return chart.rows[key]?[selected] ?? UsageSum([],net:false)
    }
    private func estimate(_ key:String?,total:PreviewQuery.Cost?)->PreviewQuery.Cost? {
        guard costsVisible else {return nil}
        guard let selected else {return total}
        return chart.costs[key]?[selected]
    }
    private func amount(_ sum:UsageSum,cost:PreviewQuery.Cost?)->some View {
        let share=SessionShare(sum.complete ? sum.total:nil,of:shareScope)
        let tokens=Text(sum.display).fontWeight(.semibold)
        let percent=share.map{Text($0.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
        return ViewThatFits(in:.horizontal) {
            HStack(alignment:.firstTextBaseline,spacing:5) {
                tokens
                InlineCost(cost:cost)
                percent
            }.fixedSize()
            VStack(alignment:.trailing,spacing:1) {
                HStack(spacing:5) {tokens;percent}
                InlineCost(cost:cost)
            }
        }.lineLimit(1).minimumScaleFactor(0.85)
            .help(sum.exact+(share.map{L(" · 占已记录用量 "," · Share of recorded usage ")+$0.label} ?? ""))
    }
    private var unassigned:some View {
        let sum=reading(nil,total:ledger.missing)
        let cost=estimate(nil,total:ledger.missingCost)
        return HStack(spacing:10) {
            HStack(spacing:8) {
                Image(systemName:"questionmark.bubble").frame(width:18).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(L("未归属","Unassigned")).fontWeight(.medium)
                    Text(L("缺少会话编号","Missing session ID")).font(ToukenType.detail)
                }
            }.padding(.leading,23).frame(width:left,alignment:.leading).foregroundStyle(Color.previewDetail)
            strip(nil)
            Button {
                if let selection {model.inspectSessionColumn(selection)}
                else {model.openUsage(.activity)}
            } label:{
                VStack(alignment:.trailing,spacing:2) {
                    amount(sum,cost:cost)
                    Text(sum.count==0 ? L("无记录","No records"):L("\(sum.count.formatted()) 条 · 全部记录 ›","\(sum.count.formatted()) · All Records ›"))
                        .font(ToukenType.detail).foregroundStyle(sum.count==0 ? Color.previewDetail:model.ui.linkTint)
                }.frame(width:right,height:cost == nil ? 46:52,alignment:.trailing).contentShape(Rectangle())
            }.buttonStyle(PreviewHover()).disabled(sum.count==0)
                .accessibilityLabel([L("未归属","Unassigned"),sum.exact,cost?.explanation].compactMap{$0}.joined(separator:" · "))
                .accessibilityHint(L("查看包含未归属记录的全部记录","View all records including those without a session"))
                .accessibilityIdentifier("sessions.unassigned")
        }
    }
    private func sessionRow(_ item:SessionGroup,_ prior:UsageSum?,actual:UsageOrder) -> some View {
        let title=item.projects.count==1 ? model.name(item.projects.first ?? "-") : L("\(item.projects.count) 个项目",AppLanguage.count(String(item.projects.count),"project"))
        let engine=RankKind.modelNames(item.models,model:model)
        let tag=sessionTag(item.id)
        let name=model.sessionName(item.id,client:item.client)
        let role=item.agent.flatMap{$0 == .unknown ? nil:$0.localizedTitle} ?? clients[item.client]
        let source=item.children.isEmpty ? role:L("\(item.children.count) 个子代理",AppLanguage.count(item.children.count.formatted(),"subagent"))
        let sameDay=calendar.isDate(item.earliest,inSameDayAs:item.latest)
        let time=activityTimes(item.earliest,item.latest,includeDate:!chart.hourly || chart.rolling || !sameDay,reference:query.captured)
        let open=expanded == item.id
        let info=[name,title,source,engine,tag,time].compactMap{$0}.joined(separator:" · ")+(item.archiveTime ? L(" · 含归档时间"," · Includes archive times"):"")
        return HStack(spacing:10) {
            Button {
                model.ui.expandedSession = open ? nil:item.id
            } label:{
                HStack(spacing:7) {
                    Image(systemName:open ? "chevron.down":"chevron.right")
                        .font(.caption).frame(width:10).foregroundStyle(Color.previewDetail)
                    ToolMark(client:item.client,size:ToolSize.row.rawValue).help(clients[item.client])
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:name ?? (query.key.scope.project == nil ? title:engine))
                            .fontWeight(.semibold).truncationMode(name==nil ? .middle:.tail)
                            .lineLimit(name==nil ? 1:2).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        if name != nil && query.key.scope.project == nil {
                            Text(title).truncationMode(.middle).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                        HStack(spacing:4) {
                            if item.archiveTime {Image(systemName:"archivebox")}
                            ViewThatFits(in:.horizontal) {
                                Text(source+" · "+time).fixedSize()
                                Text(time).fixedSize()
                                if !sameDay {
                                    let older = !calendar.isDate(item.earliest,equalTo:query.captured,toGranularity:.year)
                                    let spansYears = !calendar.isDate(item.earliest,equalTo:item.latest,toGranularity:.year)
                                    Text(usageDate(item.earliest,older ? "yMd":"Md")+"–"+usageDate(item.latest,spansYears ? "yMd":"Md"))
                                } else {
                                    Text(time).minimumScaleFactor(0.85)
                                }
                            }
                        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                }.padding(.horizontal,3).padding(.vertical,name==nil ? 0:7).frame(width:left,alignment:.leading).frame(minHeight:48).contentShape(Rectangle())
            }.buttonStyle(PreviewHover(active:open)).lineLimit(1)
                .help(info).accessibilityLabel(info)
                .accessibilityValue(open ? L("已展开","Expanded"):L("已收起","Collapsed"))
                .accessibilityHint(open ? L("收起会话详情","Collapse session details"):L("展开会话详情","Show session details"))
                .accessibilityIdentifier("sessions.expand")
                .contextMenu {Button(L("复制会话短编号","Copy Session Tag")){copyValue(tag)}}
            strip(item.id)
            records(item,prior:prior,actual:actual,time:time)
        }
    }
    private func sortReading(_ item:SessionGroup,prior:UsageSum?,actual:UsageOrder)->String? {
        guard selected == nil else {return nil}
        let prefix:String
        switch actual {
        case .cache:prefix=L("读取 ","Reads ")
        case .growth:prefix=L("增减 ","Δ ")
        case .perEvent:prefix=L("平均 ","Avg ")
        case .total,.recent,.cost:return nil
        }
        return prefix+actual.display(item.totals,item.latest,prior)
    }
    private func records(_ item:SessionGroup,prior:UsageSum?,actual:UsageOrder,time:String)->some View {
        let total=UsageSum(totals:item.totals)
        let sum=reading(item.id,total:total)
        let count=L("\(sum.count.formatted()) 条记录",AppLanguage.count(sum.count.formatted(),"record"))
        // Filtering by an archival timestamp could return more records than
        // the column contains. In that case offer the full session explicitly.
        let all=item.archiveTime && selected != nil
        let label=all ? L("全部 \(total.count.formatted()) 条","All "+AppLanguage.count(total.count.formatted(),"record")):count
        let identifier=[model.sessionName(item.id,client:item.client),clients[item.client]+" "+sessionTag(item.id)].compactMap{$0}.joined(separator:" · ")
        let information=identifier+" · "+(selection?.title ?? time)+" · "+sum.exact
        let metric=sortReading(item,prior:prior,actual:actual)
        let cost=estimate(item.id,total:item.totals.cost)
        let description=[information,cost?.explanation,metric,label].compactMap{$0}.joined(separator:" · ")
        func openRecords() {
            guard all || sum.count>0 else {return}
            // The row can open by pointer, AXPress or keyboard. Capture its
            // stable session key before the view disappears in every case.
            model.ui.sessions.recordFocus=item.id
            if let selection,!all {model.inspectSessionColumn(selection,item:item)}
            else {model.inspectSession(item)}
            model.ui.sessions.recordFocus=nil
        }
        return Button(action:openRecords) {
            VStack(alignment:.trailing,spacing:2) {
                amount(sum,cost:cost)
                HStack(spacing:4) {
                    if let metric {
                        ViewThatFits(in:.horizontal) {
                            Text(metric+" ·").fixedSize().foregroundStyle(Color.previewDetail)
                            Color.clear.frame(width:0,height:0)
                        }
                    }
                    if sum.count==0 && !all {Text(L("无记录","No records")).foregroundStyle(Color.previewDetail)}
                    else {
                        Text(label).foregroundStyle(model.ui.linkTint).fixedSize()
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(model.ui.linkTint)
                    }
                }.font(ToukenType.detail).lineLimit(1)
            }.frame(width:right,height:cost == nil ? 46:52,alignment:.trailing).contentShape(Rectangle())
        }.buttonStyle(PreviewHover()).disabled(!all && sum.count==0)
            .focusable(all || sum.count>0)
            .focused($focusedRecord,equals:item.id)
            .onKeyPress(keys:[.space,.return]) { key in
                guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else {return .ignored}
                openRecords()
                return .handled
            }
            .task(id:model.ui.pendingReturn?.id) {
                // The previous one-session query can mount this same row
                // disabled while the full list reloads. Wait for the scroll
                // restoration to finish, including delayed LazyVStack rows.
                guard model.ui.pendingReturn==nil,model.ui.sessions.recordFocus==item.id else {return}
                await Task.yield()
                guard !Task.isCancelled,model.ui.page == .sessions,query.key==QueryKey(model) else {return}
                focusedRecord=item.id
                model.ui.sessions.recordFocus=nil
            }
            .help(description)
            .accessibilityLabel(description)
            .accessibilityHint(L("查看会话记录","View session records"))
            .accessibilityIdentifier("sessions.activity")
    }
    private func details(_ item:SessionGroup)->some View {
        let rows=query.rows.filter{$0.conversation==item.id}
        return VStack(alignment:.leading,spacing:13) {
            SessionComposition(t:item.totals,net:query.key.net,showCost:costsVisible,finding:ledger.inputFindings[item.id])
            Divider()
            SessionHours(rows:rows,session:item.id,net:query.key.net,model:model,
                         rollingBins:chart.rolling ? chart.bins:nil,pricing:costsVisible ? ledger.pricing:nil)
            if !item.children.isEmpty {
                SessionChildren(item:item,rows:rows,model:model,net:query.key.net)
            }
            if TurnPermission.supports(item.client) {
                TurnSection(model:model,item:item,rows:rows,net:query.key.net,pricing:costsVisible ? ledger.pricing:nil)
            }
            Divider()
            HStack(spacing:12) {
                contextLink(item.projects,kind:.project,icon:"folder")
                contextLink(item.models,kind:.model,icon:"cube")
                Spacer(minLength:0)
                Label(item.interval,systemImage:"clock").lineLimit(1).fixedSize()
                    .help(localText(item.earliest,"yyyy/M/d HH:mm:ss")+" – "+localText(item.latest,"yyyy/M/d HH:mm:ss"))
            }.font(ToukenType.detail)
        }.padding(14)
            .foregroundStyle(Color.previewDetail)
            .background(Color.primary.opacity(0.033),in:PreviewContour.row)
            .padding(.leading,18).padding(.vertical,6)
    }
    @ViewBuilder private func contextLink(_ ids:Set<String>,kind:RankKind,icon:String)->some View {
        if ids.count==1,let id=ids.first {
            let name=kind.name(id,model:model)
            Button {model.analyze(id,by:kind.page)} label:{
                Label(name,systemImage:icon).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain).foregroundStyle(model.ui.linkTint).help(name)
        } else if ids.count>1 {
            let count=ids.count.formatted()
            Menu {
                ForEach(ids.sorted(),id:\.self) { id in
                    Button(kind.name(id,model:model)){model.analyze(id,by:kind.page)}
                }
            } label:{
                Label(kind == .project ? L("\(count) 个项目",AppLanguage.count(count,"project")) :
                        L("\(count) 个模型",AppLanguage.count(count,"model")),systemImage:icon)
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}

private struct SessionComposition:View {
    let t:RankTotals,net:Bool,showCost:Bool,finding:SessionContext.Finding?
    private struct Part {
        let label:String,amount:RankPart,color:Color
        var excluded=false
    }
    private var parts:[Part] {
        [Part(label:L("非缓存输入","Uncached input"),amount:t.input,color:PreviewPart.input.color),
         Part(label:L("缓存写入","Cache writes"),amount:t.written,color:.adaptive(0xbb761e,0xf3b966)),
         Part(label:L("输出","Output"),amount:t.output,color:PreviewPart.output.color),
         Part(label:net ? L("缓存读取 · 不计入","Cache reads · excluded"):L("缓存读取","Cache reads"),
              amount:t.read,color:PreviewPart.cache.color,excluded:net)]
    }
    var body:some View {
        let values=parts
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:8) {
                Text(L("用量构成","Token mix")).font(ToukenType.panelTitle).foregroundStyle(Color.previewInk)
                if let finding {SessionInputEvidence(finding:finding)}
                Spacer(minLength:4)
                if showCost,let cost=t.cost {
                    Text(L("预估","Estimate")).font(ToukenType.detail)
                    CostSummaryButton(cost:cost).fixedSize()
                }
            }
            // Unreported components keep their share of the track neutral.
            let measured=values.filter{!$0.excluded}.reduce(0){$0+$1.amount.value}
            if t.complete,t.amount.value>0,measured<=t.amount.value {
                GeometryReader { geo in
                    let scale=geo.size.width/CGFloat(t.amount.value)
                    let sizes=values.map{$0.excluded ? CGFloat.zero:CGFloat($0.amount.value)*scale}
                    HStack(spacing:0) {
                        ForEach(values.indices,id:\.self) {i in values[i].color.frame(width:sizes[i])}
                    }.overlay {CompositionDividers(sizes:sizes,axis:.horizontal)}
                        .frame(width:geo.size.width,alignment:.leading)
                        .background(Color.secondary.opacity(0.2)).clipShape(Capsule())
                }.frame(height:9).accessibilityHidden(true)
                    .help(measured<t.amount.value ? L("灰色表示未拆分的用量","Gray indicates tokens without a breakdown"):UsageBasis.title(net))
            }
            HStack(alignment:.top,spacing:8) {
                ForEach(values.indices,id:\.self) { i in
                    let part=values[i]
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:5) {
                            if part.excluded {Image(systemName:"minus.circle").font(.caption)}
                            else {Circle().fill(part.color).frame(width:8,height:8)}
                            ViewThatFits(in:.horizontal) {
                                Text(part.label).fixedSize()
                                Text(part.excluded ? L("不计读取","Excluded reads"):part.label).lineLimit(1).minimumScaleFactor(0.8)
                            }.font(ToukenType.detail)
                        }
                        Text(part.amount.formatted(count:t.count)).font(ToukenType.panelTitle)
                            .foregroundStyle(part.excluded ? Color.previewDetail:Color.previewInk).lineLimit(1).minimumScaleFactor(0.78)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                        .help(part.label+" · "+part.amount.detail(count:t.count)).accessibilityElement(children:.combine)
                }
            }
        }
    }
}

private struct SessionChildren:View {
    let item:SessionGroup,rows:[Event],model:Model,net:Bool
    @State private var expanded=false
    @State private var limit=6
    var body:some View {
        let count=item.children.count.formatted()
        VStack(spacing:6) {
            Button {expanded.toggle()} label:{
                HStack {
                    Image(systemName:"point.3.connected.trianglepath.dotted")
                    Text(L("\(count) 个子代理",AppLanguage.count(count,"subagent"))).fontWeight(.medium)
                    Spacer()
                    Text(L("已计入总量","Included in total")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    Image(systemName:expanded ? "chevron.down":"chevron.right").font(.caption)
                }.frame(minHeight:24).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Color.previewInk)
                .accessibilityIdentifier("sessions.children")
                .accessibilityValue(expanded ? L("已展开","Expanded"):L("已收起","Collapsed"))
            if expanded {
                let groups=Dictionary(grouping:rows.filter{$0.session != item.id},by:{$0.session ?? ""})
                let sorted=groups.keys.sorted { a,b in
                    let left=groups[a]?.first?.row.date ?? .distantPast,right=groups[b]?.first?.row.date ?? .distantPast
                    return left==right ? a<b:left>right
                }
                ForEach(sorted.prefix(limit),id:\.self) { key in
                    if let entries=groups[key],let last=entries.first {
                        let sum=UsageSum(entries,net:net)
                        let time=usageStamp(last.row.date,reference:item.latest,includeDay:true)
                        let label=clients[item.client]+" "+sessionTag(key)+" · "+time
                        Button {model.viewSessionRecords(key,title:label)} label:{
                            HStack {
                                Image(systemName:"arrow.turn.down.right")
                                Text(verbatim:model.sessionName(key,client:item.client) ?? L("子代理","Subagent"))
                                    .foregroundStyle(Color.previewInk).lineLimit(1)
                                Text(time).font(ToukenType.detail)
                                Spacer()
                                Text(sum.display+" "+AppLanguage.tokenUnit(sum.total)).fontWeight(.medium)
                                Image(systemName:"chevron.right").font(.caption)
                            }.padding(.horizontal,6).frame(minHeight:27).contentShape(Rectangle())
                        }.buttonStyle(PreviewHover()).help(label+" · "+sum.exact)
                    }
                }
                if sorted.count>limit {Button(L("显示更多","Show More")){limit+=24}.buttonStyle(.link)}
            }
        }
    }
}

private struct SessionInputEvidence:View {
    let finding:SessionContext.Finding
    var body:some View {
        let input=finding.weightedInput.formatted(.number.precision(.fractionLength(0...2)))
        let floor=finding.lowerBound ? "≥":""
        let amount=L("加权输入 \(floor)\(input)","Weighted input: \(floor)\(input)")
        let ratio=finding.output>0 ? L("（\(finding.lowerBound ? L("至少","at least "):"")为输出的 \(multiple(finding.weightedInput/Double(finding.output))) 倍）"," (\(finding.lowerBound ? L("至少","at least "):"")\(multiple(finding.weightedInput/Double(finding.output)))× output)"):""
        let comparison=finding.growth.flatMap{$0>=2 ? L(" · 加权输入为同项目上次的 \(multiple($0)) 倍"," · \(multiple($0))× the weighted input of the previous session in this project"):nil} ?? ""
        let detail=amount+ratio+L(" · 输出 \(finding.output.formatted())"," · Output \(finding.output.formatted())")+comparison+(finding.lowerBound ? L(" · 缓存写入未拆分"," · Cache writes combined with input"):"")
        return HStack(spacing:5) {
            Image(systemName:"arrow.down.left")
            Text(L("加权输入 ","Weighted input ")+(finding.lowerBound ? shortLowerBound(Int(finding.weightedInput)):short(Int(finding.weightedInput))))
            if finding.output>0 {
                Text("· "+floor+multiple(finding.weightedInput/Double(finding.output))+L(" 倍输出","× output"))
            }
        }.font(ToukenType.detail).lineLimit(1).minimumScaleFactor(0.82)
            .padding(.horizontal,8).padding(.vertical,4)
            .foregroundStyle(Color.previewInk).background(PreviewPart.input.color.opacity(0.13),in:Capsule())
            .accessibilityElement(children:.ignore).accessibilityLabel(detail).help(detail)
    }
    private func multiple(_ value:Double)->String {
        value.formatted(.number.precision(.fractionLength(0...1)).rounded(rule:.down))
    }
}

// Build only for the expanded row. Absolute hour boundaries distinguish repeated DST hours.
struct SessionHours:View {
    let rows:[Event],session:String,net:Bool,model:Model
    var rollingBins:[PlotBin]? = nil
    var pricing:CostContext? = nil
    private var limit:Int {model.ui.sessions.hourLimit}
    struct Hour:Identifiable {
        let id:Date,end:Date
        var sum:UsageSum
        var intervalTitle:String? = nil
        var cost:PreviewQuery.Cost?
        mutating func add(_ event:Event,net:Bool,pricing:CostContext?) {
            sum.add(event.amount(net:net))
            pricing?.add(event.row,to:&cost)
        }
        var reading:String {
            let count=L(sum.count.formatted()+" 条",AppLanguage.count(sum.count.formatted(),"record"))
            let amount=sum.known>0 ? sum.display+" "+AppLanguage.tokenUnit(sum.total):L("用量未知","Usage unknown")
            return count+" · "+amount
        }
        func label(using c:Calendar=calendar,locale:Locale=AppLanguage.locale)->String {
            if let intervalTitle {return intervalTitle}
            let f=DateFormatter()
            f.locale=locale
            f.calendar=c; f.timeZone=c.timeZone
            // An hour can end at the same wall-clock time when clocks turn back.
            let changed=c.timeZone.secondsFromGMT(for:id) != c.timeZone.secondsFromGMT(for:end)
            f.dateFormat=changed ? "HH:mm Z":"HH:mm"
            let start=usageDateFormatter("Md",calendar:c,locale:locale).string(from:id)+" "+f.string(from:id)
            let finish=c.isDate(id,inSameDayAs:end) ? f.string(from:end):"24:00"
            return start+" – "+finish
        }
    }
    static func build(_ rows:[Event],session:String,net:Bool,chronological:Bool=false,rollingBins:[PlotBin]?=nil,pricing:CostContext?=nil)->[Hour] {
        let c=calendar
        var grouped=[Date:Hour]()
        for row in rows where row.conversation==session && !row.row.archiveTime {
            if let rollingBins {
                guard let bin=rollingBins.first(where:{$0.interval.contains(row.row.date)}) else {continue}
                grouped[bin.id,default:Hour(id:bin.id,end:bin.interval.upperBound,sum:UsageSum([],net:net),intervalTitle:bin.title)]
                    .add(row,net:net,pricing:pricing)
                continue
            }
            guard let bin=c.dateInterval(of:.hour,for:row.row.date) else {continue}
            grouped[bin.start,default:Hour(id:bin.start,end:bin.end,sum:UsageSum([],net:net))].add(row,net:net,pricing:pricing)
        }
        if chronological {return grouped.values.sorted{$0.id<$1.id}}
        return grouped.values.sorted { a,b in
            if a.sum.complete != b.sum.complete {return a.sum.complete}
            if (a.sum.known>0) != (b.sum.known>0) {return a.sum.known>0}
            return a.sum.total == b.sum.total ? a.id < b.id : a.sum.total > b.sum.total
        }
    }
    static func scalePeak(_ bins:[Hour])->Int? {
        guard bins.count>1,bins.allSatisfy(\.sum.complete),let peak=bins.map({$0.sum.total}).max(),peak>0 else {return nil}
        return peak
    }
    static func intervalCount(_ total:Int,limit:Int)->String {
        let count=L(total.formatted()+" 个时段",AppLanguage.count(total.formatted(),"interval"))
        return total<=limit ? count:limit.formatted()+L(" / "," of ")+count
    }
    var body:some View {
        let bins=Self.build(rows,session:session,net:net,chronological:true,rollingBins:rollingBins,pricing:pricing)
        if !bins.isEmpty {
            let peak=Self.scalePeak(bins)
            let hasCost=bins.contains(where:{$0.cost != nil})
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(L("每小时用量","Hourly usage")).fontWeight(.semibold).foregroundStyle(Color.previewInk)
                    Spacer()
                    Text(Self.intervalCount(bins.count,limit:limit))
                }
                ForEach(bins.prefix(limit)) { bin in
                    let title=bin.label()
                    let count=AppLanguage.count(bin.sum.count.formatted(),"record")
                    let reading=[bin.sum.exact,bin.cost?.explanation].compactMap{$0}.joined(separator:" · ")
                    Button {
                        model.inspectSessionHour(session,bin:bin,title:title)
                    } label:{
                        HStack {
                            Text(title).font(ToukenType.detail).fixedSize()
                            if let peak {
                                GeometryReader {geo in
                                    Capsule().fill(Color.secondary.opacity(0.12))
                                    Capsule().fill(model.ui.chartTint.opacity(bin.sum.total==peak ? 1:0.55))
                                        .frame(width:geo.size.width*CGFloat(bin.sum.total)/CGFloat(peak))
                                }.frame(height:8).accessibilityHidden(true)
                            } else {Spacer(minLength:0)}
                            Text(L("\(bin.sum.count.formatted()) 条",count)).font(ToukenType.detail)
                                .frame(minWidth:76,alignment:.trailing)
                            Text(bin.sum.display+" "+AppLanguage.tokenUnit(bin.sum.total)).fontWeight(.medium)
                                .foregroundStyle(Color.previewInk).frame(minWidth:92,alignment:.trailing)
                            if hasCost {
                                Group {
                                    if let cost=bin.cost {InlineCost(cost:cost)}
                                    else {Text("—")}
                                }.frame(minWidth:68,alignment:.trailing)
                            }
                            Image(systemName:"chevron.right").accessibilityHidden(true)
                        }.padding(.horizontal,6).frame(minHeight:29).contentShape(Rectangle())
                    }.buttonStyle(PreviewHover()).help(reading+L(" · 查看这一小时的记录"," · View records for this hour"))
                        .accessibilityLabel(title+" · "+L("\(bin.sum.count.formatted()) 条记录",count)+" · "+reading)
                        .accessibilityHint(L("查看这一小时的记录","View records for this hour"))
                }
            }
            if bins.count>6 {
                HStack {
                    if limit<bins.count {
                        let n=min(24,bins.count-limit)
                        Button(L("再显示 \(n) 个时段","Show \(n) more")){model.ui.sessions.hourLimit+=n}
                    }
                    if limit>6 {Button(L("收起时段","Show fewer intervals")){model.ui.sessions.hourLimit=6}}
                }.buttonStyle(.link)
            }
        }
    }
}

extension Model {
    func inspectSessionHour(_ id:String,bin:SessionHours.Hour,title:String) {
        openSessionInterval(bin.id..<bin.end,title:title,session:id,sessionTitle:nil)
    }
}
