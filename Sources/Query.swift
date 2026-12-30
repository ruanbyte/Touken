import Foundation

extension SearchTerm {
    func matches(_ value:String)->Bool {value.localizedCaseInsensitiveContains(text)}
    var displayedSession:String? {
        guard field == nil, text.utf8.count==6, text.first=="#",
              text.dropFirst().allSatisfy({$0.isASCII && $0.isHexDigit}) else {return nil}
        return text.uppercased()
    }
}

extension Model {
    // A free-text term may match a project or model in any tool. Only
    // explicit tool terms can rule out a reader when its rows are missing.
    var matchingUsageTools:[Int] {
        let scope=ui.filter
        let constraints=[scope.client,scope.roleClient,ui.report?.client].compactMap{$0}
        let tools=SearchTerm.parse(ui.page == .activity ? search:"").filter{$0.field==1}
        return clients.indices.filter { i in
            constraints.allSatisfy{$0==i} && tools.allSatisfy{$0.matches(clients[i])}
        }
    }
}

// A request describes the exact records, not which view happened to start it.
// A source tick with no ledger change doesn't invalidate an expensive year view.
struct QueryKey:Hashable {
    private(set) var versions:[UUID], cutoff:Date?, period:PeriodRange
    let scope:SelectionScope
    let compare:Bool, chartIncomplete:Bool, futureRows:Int
    // The same visible dates can mean a rolling custom range or days since renewal.
    let renewal:RenewalSchedule?
    let gaps:[PeriodComparison.Gap]
    // A diagnostic may change without a ledger revision or completeness flip.
    let missing:[Int:[ClosedRange<Date>]]
    let zone:String, reportID:UUID?, epoch:Int, incomplete:Bool
    let pricingRevision:Int?
    let costIncomplete:Bool, chartCostIncomplete:Bool
    let incompleteTools:Set<Int>
    private(set) var net:Bool
    private(set) var search:String
    private(set) var order:ActivityOrder
    // A report freezes its events, but a newly added namesake can change a
    // project's display name. Re-evaluate the search without rebuilding charts.
    private(set) var reportSearchVersions:[UUID]
    // Display only. A new reading or clock tick may arrive before the next
    // aggregates. Keep the last coherent frame while selection, permissions,
    // rates and coverage still match. Never use this for export or task commits.
    func canDisplay(_ previous:QueryKey)->Bool {
        guard versions.count==previous.versions.count,period.sameSelection(as:previous.period) else{return false}
        var candidate=previous
        candidate.versions=versions
        candidate.cutoff=cutoff
        candidate.period=period
        return candidate==self
    }
    func sharesAnalysis(with previous:QueryKey)->Bool {
        var candidate=previous
        candidate.search=search
        candidate.order=order
        candidate.reportSearchVersions=reportSearchVersions
        return candidate==self
    }
    func sharesCost(with previous:QueryKey)->Bool {
        // Hiding cache reads changes the displayed token totals, never the rates or billed buckets.
        var candidate=previous
        candidate.net=net
        return sharesAnalysis(with:candidate)
    }
    init(_ model:Model) {
        let ui = model.ui
        period = ui.report?.period ?? model.periodRange; scope = ui.filter; zone = calendar.timeZone.identifier
        search = ui.page == .activity ? model.search : ""
        order = ui.page == .activity ? ui.activityOrder : .latest
        reportID = ui.report?.id; epoch = ui.privacyEpoch; net = ui.net
        pricingRevision = model.privacy || !model.priceUpdates.enabled ? nil:model.estimateRevision
        versions = reportID == nil ? model.snapshot.readings.map(\.revision) : []
        reportSearchVersions = reportID != nil && !search.isEmpty ? model.snapshot.readings.map(\.revision) : []
        futureRows = reportID == nil && model.offset == 0 ? model.snapshot.futureRowCount : 0
        incomplete = model.sourceIncomplete
        costIncomplete = incomplete || model.menuGap(scope.coverageClient ?? ui.report?.client,
            in:model.usageBounds,at:model.snapshot.captured,includingReader:false)
        chartIncomplete = scope.time == nil ? incomplete :
            model.sourceIncomplete(client:scope.coverageClient ?? ui.report?.client,bounds:ui.report?.bounds ?? period.bounds)
        chartCostIncomplete = scope.time == nil ? costIncomplete : chartIncomplete ||
            model.menuGap(scope.coverageClient ?? ui.report?.client,in:ui.report?.bounds ?? period.bounds,
                          at:model.snapshot.captured,includingReader:false)
        incompleteTools = model.privacy ? [] : Set(model.snapshot.readings.indices.filter {
            model.menuGap($0,in:model.usageBounds,at:model.snapshot.captured)
        })
        // The timeline and records are different presentations of one scope.
        // Reuse its aggregates when switching, including after a search is cleared.
        compare = reportID == nil && !period.isAllTime
        renewal = compare ? ui.subscription?.schedule : nil
        var dated=[Int:[ClosedRange<Date>]]()
        if compare {
            for (i,r) in model.snapshot.readings.enumerated() where scope.coverageClient.map({$0==i}) != false {
                guard !r.paused,!r.absent else {continue}
                var spans=r.archiveDiagnostics.compactMap(\.span)
                if r.pendingRows>0,let a=r.pendingFrom,let b=r.pendingThrough,a<=b {spans.append(a...b)}
                if !spans.isEmpty {dated[i]=spans}
            }
        }
        missing=dated
        if reportID==nil,!model.rules.exclusions.isEmpty {
            let selected=ui.filter.coverageClient
            let tools=model.originalSnapshot.readings.enumerated().compactMap { i,r in
                r.events>0 && (selected==nil || i==selected) ? r.tool:nil
            }
            gaps=model.rules.exclusions.flatMap { rule in
                tools.compactMap { name -> PeriodComparison.Gap? in
                    guard rule.tool==nil || rule.tool==name else {return nil}
                    let start=rule.coverageStart
                    return PeriodComparison.Gap(tool:name,start:start,end:rule.end)
                }
            }
        } else {gaps=[]}
        // Refresh live timestamps, selected hours and rolling intervals even when usage is idle.
        let step:Calendar.Component = compare && model.offset == 0 ? .minute : .hour
        cutoff = reportID == nil ? calendar.dateInterval(of:step,for:model.snapshot.captured)?.start : nil
    }
}

struct PreviewQuery {
    struct Cost:Sendable {
        var summary:LocalPricing.Summary
        let currency:String
        let incomplete:Bool
    }
    let cost:Cost?
    let pricing:CostContext?
    let toolCosts:[Int:Cost]
    let key:QueryKey
    let agentSums:[AgentRole:UsageSum]
    var agentChoices:[AgentRole] {
        guard key.scope.agent != nil || agentSums[.main] != nil || agentSums[.subagent] != nil else {return []}
        return AgentRole.allCases.filter{agentSums[$0] != nil || $0==key.scope.agent}
    }
    let rows, projects, models, matches:[Event]
    let matchedTotals:RankTotals
    let sessionTagCollision:Bool
    let toolSums:[Int:UsageSum], ranks:RankData, plots:PlotSeries, count:UsageSum
    let comparison:PeriodComparison?
    let analytics:SessionLedger
    let attribution:UsageAttribution
    let captured:Date
    // Coverage may change independently of the immutable event revision.
    // Keep the raw tally for diagnostics, but only compare two covered windows.
    func comparisonNotice(_ model:Model)->String? {
        guard key.epoch==model.ui.privacyEpoch else {return nil}
        if comparison?.unequalGaps == true {return L("两期排除时段不同，暂不比较用量。","The exclusions differ between periods, so usage can’t be compared.")}
        if comparison?.timed != nil {
            return L("合计包含仅有归档日期的记录。四项变化只比较有实际时间的记录。","Totals include entries with only an archive date. The four changes compare only timestamped usage.")
        }
        if let c=comparison,c.archiveNotice != nil,c.totals.count==0 {
            return L("上期没有记录。合计包含仅有归档日期的记录。","No records in the previous period. Totals include entries with only an archive date.")
        }
        if let notice=comparison?.archiveNotice {return notice}
        if key.renewal != nil, comparison == nil, !rows.isEmpty {
            return L("上个订阅周期没有对应的完整时段，暂不比较用量。","The previous billing cycle has no matching full period.")
        }
        return nil
    }
    func visibleComparison(_ model:Model) -> PeriodComparison? {
        guard key.epoch==model.ui.privacyEpoch, !key.incomplete, !model.sourceIncomplete,
              let comparison, !comparison.unequalGaps, comparison.archiveNotice == nil else {return nil}
        let prior = comparison.prior
        guard !model.sourceIncomplete(client:key.scope.coverageClient,bounds:prior.bounds) else {return nil}
        return comparison
    }
    // Display only. Forecasting, limits and recommendations still require
    // verified coverage. A missing source cannot invalidate measured fields.
    func recordedComparison(_ model:Model)->PeriodComparison? {
        guard key.epoch==model.ui.privacyEpoch,key.compare,var result=comparison,
              !result.unequalGaps,result.archiveNotice==nil else {return nil}
        result.recordedOnly = visibleComparison(model)==nil
        return result
    }
    // Only the chart supports an explicit timestamped subset. Keep
    // unqualified growth, recommendations and forecasts on their own gates.
    func attributionComparison(_ model:Model)->PeriodComparison? {
        guard key.epoch==model.ui.privacyEpoch,key.compare,let c=comparison,!c.unequalGaps else {return nil}
        if c.timed != nil {return c}
        return recordedComparison(model)
    }
    // A long session often has thousands of rows with the same three searchable
    // fields. Match their display labels once per search, in the current privacy
    // context. Never retain names or search decisions between requests.
    private struct SearchFields:Hashable {
        let project:String, client:Int, model:String
    }
    private static func search(_ rows:[Event],key:QueryKey,names:[String:String],totals:RankTotals) throws ->
        (rows:[Event],totals:RankTotals,collision:Bool) {
        try Task.checkCancellation()
        let terms=SearchTerm.parse(key.search)
        guard !terms.isEmpty else {return (try key.order.arrange(rows,net:key.net),totals,false)}
        let tags=Set(terms.compactMap(\.displayedSession))
        let labels=terms.filter{$0.displayedSession==nil}
        var decisions=[SearchFields:Bool]()
        var sessions=[String:Bool](),firstSession:String?,collision=false
        var found=RankTotals()
        func acceptsLabels(_ e:Event)->Bool {
            if labels.isEmpty {return true}
            let key=SearchFields(project:e.project,client:e.client,model:e.model)
            if let matches=decisions[key] {return matches}
            let fields=[names[e.project] ?? L("未指定项目","Unassigned"),clients[e.client]]
            let models=RankKind.modelSearchLabels(e.model)
            let matches=labels.allSatisfy { term in
                if term.field == 2 {return models.contains(where:term.matches)}
                if let field=term.field {return term.matches(fields[field])}
                return fields.contains(where:term.matches) || models.contains(where:term.matches)
            }
            if decisions.count<4096 {decisions[key]=matches}
            return matches
        }
        let filtered=try rows.filter { e in
            try Task.checkCancellation()
            guard acceptsLabels(e) else {return false}
            if !tags.isEmpty {
                guard tags.count==1,let id=e.session else {return false}
                // Display tags aren't unique. Keep every matching session,
                // never include-or-exclude its neighbours by their model label.
                func matches(_ key:String)->Bool {
                    if let hit=sessions[key] {return hit}
                    let hit=tags.contains(sessionTag(key))
                    if sessions.count<4096 {sessions[key]=hit}
                    return hit
                }
                let owner:String
                if matches(id) {owner=id}
                else if let root=e.row.sessionRoot,matches(root) {owner=root}
                else {return false}
                if let firstSession {collision = collision || firstSession != owner}
                else {firstSession=owner}
            }
            found.add(e.row,amount:e.amount(net:key.net))
            return true
        }
        return (try key.order.arrange(filtered,net:key.net),found,collision)
    }
    private init(key:QueryKey,analysis previous:PreviewQuery,names:[String:String]) throws {
        self.key=key
        captured=previous.captured
        cost=previous.cost; pricing=previous.pricing; toolCosts=previous.toolCosts
        rows=previous.rows; projects=previous.projects; models=previous.models
        toolSums=previous.toolSums; ranks=previous.ranks; plots=previous.plots
        agentSums=previous.agentSums
        attribution=previous.attribution
        analytics=previous.analytics; comparison=previous.comparison
        // Always start with the full scoped rows: deleting a character or
        // changing a field prefix can bring back previously excluded results.
        (matches,matchedTotals,sessionTagCollision)=try Self.search(rows,key:key,names:names,totals:ranks.totals)
        count=UsageSum(totals:matchedTotals)
    }
    init(key:QueryKey,snapshot:Snapshot,offset:Int,report:FocusedReport?,names:[String:String],reusing previous:PreviewQuery?=nil,
         prices:EstimateSource?=nil) throws {
        if let previous,key.sharesAnalysis(with:previous.key) {
            self=try Self(key:key,analysis:previous,names:names)
            return
        }
        try Task.checkCancellation()
        self.key = key
        captured = report?.captured ?? snapshot.captured
        let range = key.period,scope = key.scope,net = key.net
        let source = report?.rows ?? (range.isLast24Hours ? snapshot.rollingRows(range):snapshot.slice(offset,offset+range.days))
        let all = source.first.map { $0.row.date > (report?.captured ?? snapshot.captured) } == true
            ? source.filter { $0.row.date <= (report?.captured ?? snapshot.captured) } : source
        var selected = scope
        func matching(_ f:SelectionScope) throws -> [Event] {
            if !f.active {return all}
            return try all.compactMap { e in
                try Task.checkCancellation()
                return f.contains(e) ? f.presenting(e):nil
            }
        }
        let result = try matching(scope)
        // Show available roles for the same dates, project, model and tool.
        // Counts ignore only the role selection, as with project/model facets.
        var byAgent=[AgentRole:UsageSum]()
        var agentScope=scope
        agentScope.agent=nil
        for row in scope.agent == nil ? result:all where scope.agent == nil || agentScope.contains(row) {
            try Task.checkCancellation()
            byAgent[AgentRole(row),default:UsageSum([],net:net)].add(row.amount(net:net))
        }
        agentSums=byAgent
        selected.project = nil
        let pr = scope.project == nil ? result : try matching(selected)
        selected = scope; selected.model = nil
        let mo = scope.model == nil ? result : try matching(selected)
        let chartRows = scope.time == nil ? result : try matching(scope.replacingTimeBounds(range.bounds))
        selected = scope; selected.client = nil
        let toolRows = scope.client == nil ? result : try matching(selected)
        let rates:CostContext?
        if let previous,key.sharesCost(with:previous.key) {
            rates=previous.pricing
        } else if key.pricingRevision != nil,let table=(prices ?? EstimateSource(custom:nil,history:.init(),quote:nil)).table() {
            var context=CostContext(table:table,incomplete:key.costIncomplete)
            // Facets can temporarily widen a selection. Index the union of all
            // possible events, so collisions cannot cross a filter boundary.
            if !scope.active {try context.prepare(all)}
            rates=context
        } else {rates=nil}
        pricing=rates
        var costs=[Int:Cost]()
        var sums = [Int:UsageSum]()
        for e in toolRows {
            try Task.checkCancellation()
            if let rates {
                rates.scoped(key.incompleteTools.contains(e.client)).add(e.row,to:&costs[e.client])
            }
            sums[e.client,default:UsageSum([],net:net)].add(e.amount(net:net))
        }
        toolCosts=costs
        toolSums = sums
        rows = result; projects = pr; models = mo
        try Task.checkCancellation()
        ranks = RankData.build(rows:result,projects:pr,models:mo,range:range,net:net,pricing:rates)
        // Only the grand total follows every filter. Facets and plots keep neighbours.
        cost=ranks.totals.cost
        (matches,matchedTotals,sessionTagCollision)=try Self.search(result,key:key,names:names,totals:ranks.totals)
        count = UsageSum(totals:matchedTotals)
        try Task.checkCancellation()
        plots = PlotSeries(rows:chartRows,range:range,asOf:captured,net:net,sourceIncomplete:key.chartIncomplete,sessionWindow:scope.time,sessionPricing:rates,
                           pricing:rates?.scoped(key.chartCostIncomplete))
        analytics = try SessionLedger(result,net:net,plots:plots,pricing:rates)
        try Task.checkCancellation()
        attribution = try UsageAttribution(rows:result,ranks:ranks,scope:scope,pricing:rates)
        comparison = key.compare && !result.isEmpty
            ? try PeriodComparison(key:key, snapshot:snapshot, ranks:ranks, rows:result) : nil
    }
}
enum RecentRange:String, CaseIterable {
    case today="今天", last24Hours="最近 24 小时", week="近 7 天", month="近 30 天", year="今年", lifetime="全部时间"
    var localizedTitle:String {
        switch self {
        case .today:return L(rawValue,"Today")
        case .last24Hours:return L(rawValue,"Last 24 hours")
        case .week:return L(rawValue,"Last 7 days")
        case .month:return L(rawValue,"Last 30 days")
        case .year:return L(rawValue,"This year")
        case .lifetime:return L(rawValue,"All Time")
        }
    }
    var period:Int {
        switch self {
        case .today:return 0
        case .last24Hours:return PeriodRange.last24HoursIndex
        case .week:return 1
        case .month:return 2
        case .year:return 3
        case .lifetime:return PeriodRange.allTimeIndex
        }
    }
    func matches(_ model:Model)->Bool {
        model.customDays == nil && model.period == period && model.offset == 0 && model.ui.subscription == nil
    }
    func select(in model:Model) {
        // Anchor to the last local capture, not to a date being browsed.
        model.range(period)
    }
}

extension Model {
    func changePeriod(_ i:Int, to day:Date) {
        let c = calendar, today = c.startOfDay(for:snapshot.captured)
        let end = i == 3 ? c.date(byAdding:.day,value:-1,to:c.dateInterval(of:.year,for:day)!.end)! : day
        range(i,max(0,c.dateComponents([.day],from:c.startOfDay(for:min(end,today)),to:today).day ?? 0))
    }
    @discardableResult
    func showInterval(from start:Date,through last:Date)->Bool {
        let c=calendar, today=c.startOfDay(for:snapshot.captured)
        let first=c.startOfDay(for:start), end=min(today,c.startOfDay(for:last))
        guard first<=end, let diff=c.dateComponents([.day],from:first,to:end).day,
              diff>=0,PeriodRange.validLength(diff+1,through:end),let off=c.dateComponents([.day],from:end,to:today).day else {return false}
        if ui.report != nil {returnFromReport();ui.pendingReturn=nil}
        range(2,off,customDays:diff+1)
        return true
    }
    func showAllTime() {range(PeriodRange.allTimeIndex)}
    func latestPeriod() {
        if let current=ui.subscription,showSubscription(current.schedule,client:current.client,on:snapshot.captured) {return}
        range(period,0,customDays:customDays)
    }
    func movePeriod(_ delta:Int) {
        let current = periodRange
        guard !current.isAllTime else {return}
        if let selection=ui.subscription,delta == -1 || delta == 1 {
            let target=delta == -1 ? current.start.addingTimeInterval(-1) : current.endExclusive
            showSubscription(selection.schedule,client:selection.client,on:target)
            return
        }
        if current.isLast24Hours {range(period,max(0,offset-delta))}
        else if period == 3 {changePeriod(3,to:calendar.date(byAdding:.year,value:delta,to:current.start)!)}
        else {range(period,max(0,offset-delta*current.days),customDays:current.customDays)}
    }
    var visibleNames:[String:String] {
        if !privacy {return snapshot.names}
        return Dictionary(uniqueKeysWithValues:snapshot.names.keys.map{($0,name($0))})
    }
    func queryTask(_ key:QueryKey,reusing previous:PreviewQuery?=nil) -> Task<PreviewQuery,Error> {
        let frozen = snapshot, d = offset, report = ui.report
        let names = key.search.isEmpty ? [:] : visibleNames
        let reusable = previous?.key.epoch == key.epoch ? previous : nil
        let prices = key.pricingRevision == nil || reusable.map({key.sharesCost(with:$0.key)}) == true
            ? nil:priceUpdates.source
        #if CANDIDATE_TEST
        let delay=testQueryDelay
        #endif
        return Task.detached(priority:.userInitiated) {
            #if CANDIDATE_TEST
            if let delay {try await Task.sleep(for:delay)}
            #endif
            return try PreviewQuery(key:key,snapshot:frozen,offset:d,report:report,names:names,reusing:reusable,prices:prices)
        }
    }
}
