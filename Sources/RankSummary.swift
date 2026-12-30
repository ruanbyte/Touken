import SwiftUI

extension RankPart {
    func formatted(count: Int, condensed: Bool = false) -> String {
        guard known > 0 else { return "—" }
        if condensed {return known < count ? shortLowerBound(value) : short(value)}
        return (known < count ? "≥" : "") + value.formatted()
    }
    func detail(count: Int) -> String {
        guard count > 0 else { return L("无记录","No records") }
        guard known > 0 else { return L("未提供这项数据","Not reported") }
        let exact = AppLanguage.tokens(value)
        return known < count ? L("至少 \(exact) · \(known)/\(count) 条有明细","At least \(exact) · Details for \(known) of \(count)") : exact
    }
}

extension RankTotals {
    static let inputQualifier = L("不含缓存读取","Excludes cache reads")
    static let inputTitle = L("输入（","Input (") + inputQualifier + L("）",")")
    static let inputHelp = L("输入包含缓存写入，缓存读取单独列出。","Input includes cache writes. Cache reads are listed separately.")
    func exactEquation(net:Bool)->String? {
        let parts=UsageCompositionStrip.segments(self,net:net)
        let sum=net ? netAmount:raw
        guard !parts.isEmpty,complete,amount.value==sum.value else {return nil}
        return parts.map{$0.value(self).value.formatted()}.joined(separator:" + ")+" = "+sum.value.formatted()
    }
    var netCoverageNote:String? {
        guard netAmount.known > 0, netAmount.known < count else {return nil}
        return L("不含缓存读取的合计只计入了 \(netAmount.known.formatted()) / \(count.formatted()) 条有明细的记录。≥ 表示已知下限，— 表示未提供。","The total excluding cache reads covers \(netAmount.known.formatted()) of \(count.formatted()) records with details. ≥ marks a lower bound. A dash means no data.")
    }
}

// Keep the observed prior value separate from permission to infer a change.
struct MetricComparison {
    let text:String
    let change:Bool
    static func delta(now:Int,before:Int)->String {
        guard now != before else {return L("持平","No change")}
        let magnitude=short(abs(now-before))
        guard let rate=AttributionChange.rate(now:now,before:before) else {
            return L("新增 ","New ")+magnitude
        }
        return (now>before ? "↑ ":"↓ ")+magnitude+" ("+rate+")"
    }
    init(_ key:KeyPath<RankTotals,RankPart>,current:RankTotals,verified:PeriodComparison?,recorded:PeriodComparison?) {
        guard let period=verified ?? recorded else {
            change=false; text=L("暂无对比","No comparison"); return
        }
        if let timed=period.timed {
            let a=timed.current[keyPath:key],b=timed.prior[keyPath:key]
            if a.known==timed.current.count,b.known==timed.prior.count {
                change=true; text=Self.delta(now:a.value,before:b.value)
            } else {change=false; text=L("明细不足","Insufficient detail")}
            return
        }
        let now=current[keyPath:key], before=period.totals[keyPath:key]
        if period.totals.count == 0 {
            change=false; text=L("上期无记录","No earlier records")
        } else if before.known == 0 {
            change=false; text=L("上期无明细","No earlier details")
        } else if verified != nil && current.count > 0 && now.known == current.count && before.known == period.totals.count {
            change=true
            text=Self.delta(now:now.value,before:before.value)
        } else {
            change=false
            text = verified == nil ? L("时段不可比","Periods differ") : L("明细不足","Insufficient detail")
        }
    }
}

struct PreviewSummary: View {
    let model: Model
    let rows: [Event]
    let ranks: RankData
    var selection = false
    var comparison: PeriodComparison? = nil
    var recorded:PeriodComparison? = nil
    var cost:PreviewQuery.Cost? = nil
    var costReady = true
    @State private var hovered:String?
    @FocusState private var focused:String?
    @State private var showChanges = false
    @State private var showCache = false
    @State private var showDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func title(at now:Date)->String {
        if !ranks.totals.complete && ranks.totals.amount.known > 0 { return L("已知用量","Known usage") }
        if model.ui.page == .overview || !selection {
            if model.sourceIncomplete {return L("已记录用量","Recorded usage")}
            if model.ui.filter.time != nil {return L("所选时段用量","Selected interval")}
            if selection {return L("所选用量","Selected usage")}
            let period=model.periodRange
            if model.ui.subscription != nil {return L("本周期用量","Billing period total")}
            if period.isLast24Hours {
                return model.offset==0 && calendar.isDate(period.lastDay,inSameDayAs:now)
                    ? L("近 24 小时用量","Last 24 hours") : L("24 小时用量","24-hour usage")
            }
            if period.isAllTime {return L("累计用量","All-time usage")}
            if period.days==1 {
                return calendar.isDate(period.start,inSameDayAs:now)
                    ? L("今日总用量","Today’s usage")
                    : usageDate(period.start,"MMMd")+L(" 总用量"," usage")
            }
            return L("本期总用量","Period total")
        }
        if model.sourceIncomplete { return L("已记录用量","Recorded usage") }
        let f = model.ui.filter
        if f.conditionCount == 1 {
            if let project=f.project {return model.name(project)+L(" 用量"," usage")}
            if let engine=f.model {return RankKind.model.name(engine,model:model)+L(" 用量"," usage")}
            if let client=f.client {return clients[client]+L(" 用量"," usage")}
            if f.session != nil {return L("会话用量","Session usage")}
            if f.time != nil {return L("所选时段用量","Usage in selection")}
        }
        if f.active {return L("筛选后用量","Filtered usage")}
        if model.ui.report != nil {return L("所选记录用量","Selected records")}
        if ranks.net {return L("用量（不含缓存读取）","Usage excluding cache reads")}
        return selection ? L("筛选后用量","Filtered usage") : L("总用量","Total usage")
    }

    var body: some View {
        let totals = ranks.totals
        let denominator = totals.recordedDenominator ?? 0
        GeometryReader { geo in
            let estimate = model.privacy ? nil:cost
            let compact = geo.size.width < (estimate == nil ? 815:900)
            let totalShare:CGFloat = estimate == nil ? (compact ? 0.31:0.295):(compact ? 0.375:0.34)
            HStack(spacing: 0) {
                Button {showChanges.toggle()} label: {
                    TimelineView(.everyMinute) {tick in
                        metric(title(at:tick.date),\.amount,compact:compact,action:L("查看用量明细和对比","View usage details and comparisons"))
                    }
                }
                .buttonStyle(.plain)
                .focused($focused,equals:"total")
                .frame(width:geo.size.width * totalShare)
                .accessibilityIdentifier("summary.compare")
                #if PERIOD_MATRIX_TEST
                .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PeriodMatrix53.frames["total"]=$0 }
                #endif
                .popover(isPresented:$showChanges) { totalDetails }
                .overlayPreferenceValue(PricePosition.self) { anchor in
                    if let estimate,let anchor,costReady {
                        GeometryReader { proxy in
                            let rect=proxy[anchor]
                            CostSummaryButton(cost:estimate)
                                .frame(width:rect.width,height:24)
                                .position(x:rect.midX,y:rect.midY)
                        }
                    }
                }
                separator
                component(.input,\.inputWithWrite,denominator,compact)
                separator
                component(.output,\.output,denominator,compact)
                separator
                component(.cache,\.read,denominator,compact)
            }
            .frame(height:geo.size.height)
        }
        .frame(height:109)
        .overlay(alignment:.bottom) {
            UsageCompositionStrip(totals:totals,net:ranks.net,height:4)
                .padding(.horizontal,1)
                #if PERIOD_MATRIX_TEST
                .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PeriodMatrix53.frames["strip"]=$0 }
                #endif
        }
        .popover(isPresented:$showCache) {CacheMixView(totals:totals,sourceIncomplete:model.sourceIncomplete)}
        .popover(isPresented:$showDetails) { breakdown(standalone:true) }
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("rank-summary")
    }

    private var separator:some View { Divider().frame(height:72) }

    private func component(_ series:PreviewPart,_ key:KeyPath<RankTotals,RankPart>,_ denominator:Int,_ compact:Bool)->some View {
        let cache = series == .cache
        return Button {
            if cache {showCache.toggle()} else {showDetails.toggle()}
        } label: {
            metric(series.title,key,denominator,series:series,compact:compact,
                   excluded:cache && ranks.net,action:cache ? L("查看缓存构成","View cache breakdown"):L("查看用量明细","View usage details"))
        }.buttonStyle(.plain)
            .focused($focused,equals:String(describing:series))
            .frame(minWidth:0,maxWidth:.infinity)
            .accessibilityIdentifier(cache ? "summary.cache":series == .input ? "summary.input":"summary.output")
            #if PERIOD_MATRIX_TEST
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PeriodMatrix53.frames[cache ? "cache":series == .input ? "input":"output"]=$0 }
            #endif
    }

    private var totalDetails:some View {
        let t=ranks.totals
        return ScrollView {
            VStack(alignment:.leading,spacing:0) {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Text(L("总用量","Total usage")).font(.headline)
                        Spacer()
                        Text(t.amount.detail(count:t.count)).fontWeight(.semibold)
                    }
                    Button(L("查看全部记录","View All Records")+" · "+L(t.count.formatted()+" 条记录",AppLanguage.count(t.count.formatted(),"record"))) {
                        showChanges=false;model.openUsage(.activity)
                    }.buttonStyle(.link).accessibilityIdentifier("summary.activity")
                    if let equation=t.exactEquation(net:ranks.net) {
                        Text(equation).font(ToukenType.body.weight(.medium)).textSelection(.enabled)
                            .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("summary.equation")
                        Text(UsageBasis.title(ranks.net)+" · "+RankTotals.inputHelp)
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                    }
                    if t.complete {
                        let mean=Double(t.amount.value)/Double(t.count)
                        let avg=mean>0 && mean<0.01 ? "<0.01" : mean.formatted(.number.precision(.fractionLength(0...(mean < 1 ? 2:0))))
                        UsageDetailLine(L("平均每条","Average per record"),value:avg+" "+AppLanguage.tokenUnit(mean == 1 ? 1:0))
                    }
                    if t.count>0 && t.raw.known==t.count {
                        UsageDetailLine(L("含缓存读取","Including cache reads"),value:AppLanguage.tokens(t.raw.value))
                    }
                    if comparison == nil,let recorded {
                        Divider()
                        Text(recorded.label+" · "+recorded.prior.caption).foregroundStyle(Color.previewDetail)
                        Text(recorded.totals.amount.detail(count:recorded.totals.count))
                        if let timed=recorded.timed {
                            Text(L("变化仅比较有实际时间的记录。仅有归档日期的用量仍计入合计。","Changes compare timestamped records only. Totals still include archive-only entries."))
                            Text(L("本期 ","Current ")+timed.current.amount.detail(count:timed.current.count))
                            Text(L("上期 ","Previous ")+timed.prior.amount.detail(count:timed.prior.count))
                        }
                    }
                }.padding(17)
                Divider()
                if let comparison {
                    ComparisonDetails(model:model,ranks:ranks,comparison:comparison)
                } else if model.sourceIncomplete {
                    RecordedBreakdown(model:model,ranks:ranks)
                } else {
                    breakdown(standalone:false)
                }
            }.font(ToukenType.body).monospacedDigit()
        }.frame(width:400,height:comparison != nil || model.sourceIncomplete ? 420 : recorded != nil ? 360 : 305)
            .scrollBounceBehavior(.basedOnSize)
    }

    private func breakdown(standalone:Bool) -> some View {
        let totals = ranks.totals
        return VStack(alignment:.leading,spacing:12) {
            if standalone {
                Text(model.sourceIncomplete ? L("已记录用量","Recorded usage"):L("用量明细","Usage Details")).font(.title3.bold())
                Text(L(totals.count.formatted()+" 条记录 · ",AppLanguage.count(totals.count.formatted(),"record")+" · ")+UsageBasis.title(ranks.net)).foregroundStyle(Color.previewDetail)
            }
            ForEach(PreviewPart.allCases) { series in
                let excluded = ranks.net && series == .cache
                HStack(spacing:7) {
                    Circle().fill(excluded ? Color.secondary.opacity(0.25):series.color)
                        .frame(width:8,height:8).accessibilityHidden(true)
                    if !excluded && totals.complete && totals.amount.value > 0 && series.value(totals).known == totals.count {
                        Text(usagePercent(series.value(totals).value,totals.amount.value)).foregroundStyle(Color.previewDetail)
                    }
                    UsageDetailLine(series.title+(excluded ? L("（未计入）"," (excluded)"):""),
                                    value:series.value(totals).formatted(count:totals.count))
                }
            }
            if let equation=totals.exactEquation(net:ranks.net) {
                Text(equation).font(ToukenType.body.weight(.medium))
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    .accessibilityIdentifier("summary.equation")
            }
            if standalone {
                Divider()
                UsageDetailLine(L("合计","Total"),value:totals.amount.known == 0 ? "—" : totals.amount.formatted(count:totals.count)+" "+AppLanguage.tokenUnit(totals.amount.value)).fontWeight(.semibold)
            }
            Text(RankTotals.inputHelp + L(""," ") + (totals.written.known == 0 ? L("未提供缓存写入量。","Cache writes weren’t reported.") : L("其中缓存写入 ","Including cache writes: ")+totals.written.detail(count:totals.count)+L("。",".")))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if ranks.net, let note=totals.netCoverageNote {
                Text(L("输出包含所有已知记录。","Output includes all known records. ")+note).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            } else if !totals.complete || totals.inputWithWrite.known < totals.count || totals.written.known < totals.count {
                Text(L("≥ 表示已知下限，— 表示未提供。","≥ marks a lower bound. A dash means no data.")).foregroundStyle(Color.previewDetail)
            }
            if standalone {
                Button(L("查看全部记录","View All Records")) {showDetails=false;model.openUsage(.activity)}.buttonStyle(.link)
            }
        }.font(ToukenType.body).monospacedDigit().padding(18).frame(width:standalone ? 360:400)
    }

    private func comparisonCaption(_ reference:PeriodComparison?,_ result:MetricComparison,prominent:Bool)->String {
        if prominent,model.periodRange.isAllTime,model.ui.report == nil {
            return L("自 ","Since ")+usageDate(model.periodRange.start,"yMMMd")
        }
        if reference?.timed != nil && result.change && prominent {
            return result.text+L(" · 有时间记录"," · timed only")
        }
        if reference?.recordedOnly == true && result.change && prominent {
            return result.text+L(" · 已记录"," · recorded")
        }
        guard let reference,prominent,result.change else {return result.text}
        if reference.current.elapsed {
            return result.text+(model.ui.filter.time==nil ? L(" 较前 24 小时"," vs prior 24h") : L(" 较 24 小时前"," vs 24h ago"))
        }
        let yesterday=reference.current.partial && !reference.prior.partial &&
            reference.current.days==1 && reference.prior.days==1 && reference.prior.end==reference.current.start
        return result.text + (yesterday ? L(" 较昨日全天"," vs yesterday"):L(" 较上期"," vs prior"))
    }

    private func metric(_ label: String, _ key: KeyPath<RankTotals,RankPart>, _ denominator: Int = 0,
                        series: PreviewPart? = nil, compact isCompact:Bool, excluded: Bool = false, action: String) -> some View {
        let prominent = series == nil
        let totals = ranks.totals
        let n = totals.count
        let part = totals[keyPath:key]
        let token=series.map{String(describing:$0)} ?? "total"
        let active=hovered==token || focused==token
        let reference=comparison ?? recorded
        let before=reference?.totals[keyPath:key]
        let result=MetricComparison(key,current:totals,verified:comparison,recorded:recorded)
        let unit = prominent ? AppLanguage.tokenUnit(part.value) : ""
        let scope = excluded ? L("未计入合计","Excluded from total") : !prominent && denominator > 0 && part.known == n ? L("占 ","Share ")+usagePercent(part.value,denominator) : ""
        var exact = label + (prominent && ranks.net ? L(" · 不含缓存读取"," · Excludes cache reads") : "") + " · " + part.detail(count: n)
        if !scope.isEmpty { exact += " · " + scope }
        if key == \.inputWithWrite {
            exact += "\n" + RankTotals.inputHelp + L("\n非缓存输入 ","\nUncached input ") + totals.input.detail(count:n) + L(" · 缓存写入 "," · Cache writes ") + totals.written.detail(count:n)
        }
        if let comparison=reference, let before {
            exact += "\n" + comparison.current.caption + "\n" + comparison.label + " · " + comparison.prior.caption + " · " + before.detail(count:comparison.totals.count)
            if comparison.sparseCaption != nil {exact += "\n" + comparison.recordedDays}
            if let timed=comparison.timed {
                exact += "\n"+L("仅比较有实际时间的记录","Timestamped records only")+" · "+timed.prior[keyPath:key].detail(count:timed.prior.count)+" → "+timed.current[keyPath:key].detail(count:timed.current.count)
            }
            if result.change {
                exact += " · " + result.text + L("（按已记录数据）"," (recorded data)")
            }
        }
        exact += "\n" + action
        let color: Color = excluded ? .previewDetail : .primary
        let value = part.formatted(count: n, condensed: true)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if let series, !excluded {
                    Circle().fill(series.color).frame(width:8,height:8)
                }
                ViewThatFits(in:.horizontal) {
                    Text(label+(excluded ? L("（未计入）"," (excluded)"):"")).fixedSize()
                    Text(excluded ? L("缓存（未计入）","Cache (excluded)") : label)
                        .lineLimit(1).minimumScaleFactor(0.86).truncationMode(.middle)
                }.font(.system(size:prominent ? 14:13, weight:prominent ? .semibold:.medium))
                Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold))
                    .fixedSize().accessibilityHidden(true)
            }.frame(height:19).foregroundStyle(active ? model.ui.linkTint : prominent ? Color.primary:Color.previewDetail)
            HStack(alignment:.firstTextBaseline,spacing:7) {
                ViewThatFits(in: .horizontal) {
                    figure(value,unit,size:ToukenType.amountSize(total:prominent,compact:isCompact),color:color)
                    figure(value,unit,size:prominent ? (isCompact ? 28:32):21,color:color)
                    if prominent {
                        VStack(alignment:.leading,spacing:0) {
                            figure(value,"",size:26,color:color)
                            Text(unit).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }.fixedSize()
                    }
                    figure(value,unit,size:19,color:color)
                }
                if prominent,!model.privacy,let cost,costReady {
                    Text(cost.inlinePrice).font(.system(size:13,weight:.medium)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                        .hidden().anchorPreference(key:PricePosition.self,value:.bounds){$0}
                }
            }.frame(height:42, alignment:.leading)
            Text(!prominent && (reference?.totals.count ?? 0)==0 && !scope.isEmpty ? scope:comparisonCaption(reference,result,prominent:prominent))
                .font(.system(size:isCompact ? 12:13)).lineLimit(1).minimumScaleFactor(0.79)
                .foregroundStyle(result.change ? Color.primary:Color.previewDetail).frame(height:17)
        }
        .padding(.leading,prominent ? 0:(isCompact ? 10:16))
        .padding(.trailing,isCompact ? 10:16)
        .frame(minWidth:0,maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
        .overlay {
            if focused==token {
                PreviewContour.row.strokeBorder(model.ui.linkTint,lineWidth:2).padding(.leading,prominent ? -5:2).padding(.vertical,2)
            }
        }
        .contentShape(Rectangle())
        .onHover {over in
            if over {hovered=token} else if hovered==token {hovered=nil}
        }
        .help(exact)
        .copyAmount(part.known == 0 ? nil : part.value, lower: part.known < n)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(exact)
    }

    private func figure(_ value: String, _ unit: String, size: CGFloat, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(reduced || model.ui.reduce ? .identity:.numericText())
                .animation(reduced || model.ui.reduce ? nil:ToukenMotion.page,value:value)
                .foregroundStyle(color)
            if !unit.isEmpty {
                Text(unit).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
        }.fixedSize(horizontal: true, vertical: false)
    }
}

struct ComparisonDetails: View {
    let model: Model
    let ranks: RankData
    let comparison: PeriodComparison

    var body: some View {
        let a = ranks.totals, b = comparison.totals
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(L("用量变化","Usage changes")).font(.headline)
                Spacer()
                Text(UsageBasis.title(ranks.net)).foregroundStyle(Color.previewDetail)
            }
            if comparison.recordedOnly {
                Text(L("变化按两期已读记录计算，未读记录可能影响结果。","Changes compare recorded usage. Missing records may affect the result."))
                    .foregroundStyle(Color.previewDetail)
            }
            period(L("本期","Current"), comparison.current, a)
            period(L("上期","Previous period"), comparison.prior, b)
            if comparison.recordedOnly,let pair=comparison.matched,pair.excluded>0,pair.current.complete,pair.prior.complete {
                VStack(alignment:.leading,spacing:4) {
                    Text(L("相同时段","Matched hours")+" · "+MetricComparison.delta(now:pair.current.amount.value,before:pair.prior.amount.value)).fontWeight(.medium)
                    Text(L("仅对有缺口的工具，在两期同时扣除受影响的小时。其他工具保持不变。","For affected tools only, hours with known gaps are omitted from both periods. Other tools are unchanged."))
                    Text(L("本期 ","Current ")+pair.current.amount.value.formatted()+" · "+L("上期 ","Previous ")+pair.prior.amount.value.formatted())
                }.foregroundStyle(Color.previewDetail)
            }
            if comparison.sparseCaption != nil {
                VStack(alignment:.leading,spacing:4) {
                    Text(comparison.recordedDays).fontWeight(.medium)
                    Text(L("只比较已记录的用量。没有记录的日子不代表用量为零。","Only recorded usage is compared. Days without records may still have usage."))
                        .foregroundStyle(Color.previewDetail)
                }
            }
            if a.complete && b.complete {
                let delta = a.amount.value - b.amount.value
                let change = comparison.change(a.amount.value,from:b.amount.value)
                HStack {
                    Text(L("变化","Change"))
                    Spacer()
                    if delta != 0 && b.amount.value > 0 { Text(change).foregroundStyle(Color.previewDetail) }
                    Text(delta == 0 ? L("持平","No change") : (delta > 0 ? "+" : "−") + AppLanguage.tokens(abs(delta)))
                        .fontWeight(.semibold)
                }
                Text(OverviewContext.summary(a,prior:b,net:ranks.net))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                section(.project,comparison.projects)
                section(.model,comparison.models)
                Text(L("每组最多列出 3 项。只有一期有记录时，显示该期用量。","Up to three per group. If only one period has records, its usage is shown."))
                    .foregroundStyle(Color.previewDetail)
            } else {
                Text(b.count == 0 ? L("上期没有符合条件的记录。","No matching records in the previous period.") : L("部分记录缺少明细，无法比较用量。","Missing details prevent a comparison."))
                    .foregroundStyle(Color.previewDetail)
            }
        }
        .font(ToukenType.detail).monospacedDigit()
        .fixedSize(horizontal:false,vertical:true)
        .padding(17).frame(width:390)
    }

    private func period(_ title:String, _ range:PeriodComparison.Window, _ totals:RankTotals) -> some View {
        HStack {
            Text(title)
            Text(range.caption).foregroundStyle(Color.previewDetail)
            Spacer()
            Text(totals.count == 0 ? L("无记录","No records") : totals.amount.formatted(count:totals.count,condensed:true))
                .fontWeight(.medium)
        }.help(totals.amount.detail(count:totals.count))
    }

    @ViewBuilder private func section(_ kind:RankKind,_ changes:[PeriodComparison.Change]) -> some View {
        if !changes.isEmpty {
            Divider()
            Text(L(kind.title+"变化","Changes by "+kind.title.lowercased())).fontWeight(.semibold)
            ForEach(changes) {item in
                let name = kind.name(item.id,model:model)
                let now = item.now.map{$0.formatted()} ?? L("无记录","No records")
                let prior = item.before.map{$0.formatted()} ?? L("无记录","No records")
                let detail = name + L(" · 本期 "," · Current ") + now + L(" · 上期 "," · Previous ") + prior
                HStack(spacing:8) {
                    kind.icon(item.id)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.label).fontWeight(.medium).fixedSize()
                }.help(detail)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(detail + " · " + item.label)
            }
        }
    }
}

// A deliberate drill-down, separate from full-coverage shares and comparisons.
struct RecordedBreakdown:View {
    let model:Model
    let ranks:RankData
    @ViewBuilder private func group(_ title:String,_ list:RankList,_ kind:RankKind) -> some View {
        let selected=kind.selection(model.ui)
        let items=list.groups.filter {selected == nil || $0.id == selected}
        let base=ranks.totals
        if !items.isEmpty {
            Divider()
            Text(title).fontWeight(.semibold)
            ForEach(items.prefix(4)) { item in
                HStack(spacing:10) {
                    Text(kind.name(item.id,model:model)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.totals.amount.formatted(count:item.totals.count,condensed:true))
                    if base.complete && base.amount.value > 0 {
                        Text(usagePercent(item.totals.amount.value,base.amount.value))
                            .frame(width:76,alignment:.trailing).foregroundStyle(Color.previewDetail)
                    }
                }
            }
            if items.count>4 {Text(L("另有 ","Plus ")+String(items.count-4)+L(" 项"," more")).foregroundStyle(Color.previewDetail)}
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(L("已记录用量 · ","Recorded usage · ")+(ranks.net ? L("不含缓存读取","Excludes cache reads"):L("总量","Total"))).font(.title3.bold())
            Text(L("部分记录未能读取，以下占比只涵盖已读取的 ","Some records couldn’t be read. Shares are based on the available ")+ranks.totals.count.formatted()+L(" 条记录。"," records."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if !ranks.totals.complete {Text(L("部分记录缺少明细，无法计算占比。","Missing details prevent a breakdown."))}
            group(L("项目","Project"),ranks.projects,.project)
            group(L("模型","Model"),ranks.models,.model)
        }.monospacedDigit().padding(18).frame(width:370)
    }
}
