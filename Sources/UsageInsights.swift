import SwiftUI

extension ToolCoverage {
    var modelNameCount:Int {logged+selected}
}

struct UsageInsights:View {
    let model:Model,query:PreviewQuery
    @State private var expanded=false
    @State private var changesExpanded=false
    @State private var byModel=false
    private var tools:[ToolCoverage] { query.analytics.coverage }
    private var current:RankTotals {query.ranks.totals}
    private var complete:Bool { !query.key.incomplete && !model.sourceIncomplete }
    static func dailyUsage(prior:Double,current:Double)->String {
        func amount(_ mean:Double)->String {
            let value=mean>0 && mean<0.01 ? "<0.01":mean.formatted(.number.precision(.fractionLength(0...2)))
            return L(value+" tokens",AppLanguage.count(value,"token"))
        }
        return L("按日历天数折算，日均用量从 \(amount(prior)) 变为 \(amount(current))。","Average daily usage went from \(amount(prior)) to \(amount(current)).")
    }
    var body:some View {
        // Both analysis pages already compare the total in the metric strip.
        // Keep the supporting records and per-record comparison here.
        let sessions = model.ui.page == .sessions
        let analysis = model.ui.page == .model || model.ui.page == .project
        let comparison = query.recordedComparison(model)
        let display = model.ui.page == .model ? model.ui.modelRanking : model.ui.projectRanking
        // With both facets already selected, the session chart opens this
        // exact scope. Other drill links may cover only part of the current range.
        let duplicateSessions = analysis && !display.inspection.table && query.attribution.showsSessions
            && model.ui.filter.model != nil && model.ui.filter.project.map(RankKind.project.canOpenSessions) == true
        if current.count>0 {
            VStack(alignment:.leading,spacing:13) {
                Divider().padding(.bottom,5)
                HStack(spacing:8) {
                    Text(sectionTitle(comparison)).font(ToukenType.section).accessibilityAddTraits(.isHeader)
                    if sessions {
                        if let c=comparison,c.totals.complete,current.complete {
                            Text(c.change(current.amount.value,from:c.totals.amount.value))
                                .fontWeight(.semibold).foregroundStyle(model.ui.tint)
                                .help(c.label)
                        }
                        Spacer(minLength:0)
                    }
                    if query.key.reportID==nil && !model.periodRange.isAllTime {
                        Button(L("对比时段…","Compare Periods…")){model.ui.comparing=true}
                            .buttonStyle(.link).accessibilityIdentifier("compare.open")
                    }
                    if !sessions {Spacer()}
                    if model.ui.page != .sessions && !duplicateSessions {
                        Button {model.openUsage(.sessions)} label:{
                            HStack(spacing:4) {
                                Text(L("会话分析","Sessions"))
                                Image(systemName:"chevron.right").font(ToukenType.detail)
                            }
                        }.buttonStyle(.plain).foregroundStyle(model.ui.tint)
                    }
                }
                if let c=comparison, c.totals.complete, current.complete {
                    if sessions {
                        SessionComparison(comparison:c,current:current,tint:model.ui.chartTint,basis:model.ui.basis)
                    } else {
                        if c.sparseCaption != nil {
                            Text(c.recordedDays+L("。无记录不代表用量为零。",". Missing records don’t imply zero usage."))
                                .foregroundStyle(Color.previewDetail)
                        }
                        HStack(spacing:18) {
                            if !analysis {
                                let factor=PeriodComparison.largeMultiple(current.amount.value,from:c.totals.amount.value)
                                metric(factor == nil ? L("较"+c.label,"vs. "+c.label.lowercased()) : L("本期已记录用量","Recorded usage this period"),c.change(current.amount.value,from:c.totals.amount.value))
                            }
                            metric(L("记录数","Records"),c.totals.count.formatted()+" → "+current.count.formatted())
                            metric(L("每条平均用量","Avg per record"),average(c.totals)+" → "+average(current))
                        }.help(model.ui.basis+" · "+c.prior.caption+L(" 与 "," vs. ")+c.current.caption)
                        if let means=c.dailyMeans(current.amount.value), c.current.days != c.prior.days {
                            Text(Self.dailyUsage(prior:means.prior,current:means.current))
                                .foregroundStyle(Color.previewDetail)
                                .help(L("上期 \(c.prior.days) 天，本期 \(c.current.days) 天。只统计已读取的记录。","Previous: \(AppLanguage.count(String(c.prior.days),"day")). Current: \(AppLanguage.count(String(c.current.days),"day")). Only recorded usage is included."))
                        }
                    }
                    if !c.projects.isEmpty || !c.models.isEmpty {
                        DisclosureGroup(L("变化明细","Change Details"),isExpanded:$changesExpanded) {
                            VStack(alignment:.leading,spacing:8) {
                                Picker(L("查看方式","View"),selection:$byModel) {
                                    Text(L("按项目","By project")).tag(false)
                                    Text(L("按模型","By model")).tag(true)
                                }.pickerStyle(.segmented).labelsHidden().frame(width:180)
                                let changes=byModel ? c.models:c.projects
                                if changes.isEmpty {Text(L("没有可列出的变化。","No changes to show.")).foregroundStyle(Color.previewDetail)}
                                ForEach(changes) { row in
                                    let kind:RankKind=byModel ? .model:.project
                                    HStack {
                                        Text(kind.name(row.id,model:model)).lineLimit(1).truncationMode(.middle)
                                        if kind == .model && RankKind.isUnspecified(row.id) {ModelNameInfo()}
                                        Spacer()
                                        Text(row.label+" "+AppLanguage.tokenUnit(row.weight)).fixedSize().fontWeight(.medium)
                                    }.accessibilityElement(children:.contain)
                                }
                                Text(L("最多显示三项。缺失记录的时段用量未知。","Up to three changes. Usage is unknown for periods without records."))
                                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                            }.padding(.top,7)
                        }
                        if sessions ? changesExpanded : !changesExpanded {
                            if let row=c.projectMovement, !analysis || query.attribution.projects.count > 1 {
                                change(row,kind:.project)
                            } else if !analysis || query.attribution.models.count > 1 {
                                change(c.modelMovement,kind:.model)
                            }
                        }
                    }
                } else if !model.periodRange.isAllTime {
                    Text(comparisonStatus).foregroundStyle(Color.previewDetail)
                }
                if model.ui.page == .overview, !model.ui.filter.active, model.ui.report == nil,
                   let lead=query.ranks.projects.groups.first,lead.id != "-",query.ranks.projects.denominator>0 {
                    HStack {
                        Text(complete ? L("用量最高的项目","Top project") : L("已记录用量最高的项目","Top recorded project")).foregroundStyle(Color.previewDetail)
                        Text(model.name(lead.id)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(L("占 ","Share: ")+usagePercent(lead.totals.amount.value,query.ranks.projects.denominator)).fixedSize().foregroundStyle(Color.previewDetail)
                        Spacer()
                        Button(L("查看会话","View Session")) {model.openUsage(.sessions,project:lead.id)}.buttonStyle(.link)
                            .help(L("查看用量最高项目的会话，保留当前日期和统计方式","View sessions for the top project using the current dates and token settings"))
                    }
                }
                if current.complete, let outlier=query.analytics.outlier, let median=query.analytics.median {
                    HStack {
                        Text(complete ? L("用量最高的会话","Top session") : L("已记录用量最高的会话","Top recorded session")).foregroundStyle(Color.previewDetail)
                        let title=model.sessionName(outlier.id,client:outlier.client)
                        Text(verbatim:title ?? (clients[outlier.client]+" · "+outlier.interval)).fontWeight(.medium).lineLimit(1)
                            .help([title,clients[outlier.client],outlier.interval,sessionTag(outlier.id)].compactMap{$0}.joined(separator:" · "))
                        Spacer(minLength:0)
                        Text(short(outlier.totals.amount.value)+" "+AppLanguage.tokenUnit(outlier.totals.amount.value)).fontWeight(.medium)
                        if !sessions {
                            Text(L("约为中位数的 ","Compared with the median: ≈")+UsageFactor.text(Double(outlier.totals.amount.value),median)+L(" 倍","×")).foregroundStyle(Color.previewDetail)
                        }
                        Button(L("查看记录","View Records")){model.inspectSession(outlier)}.buttonStyle(.link)
                    }.help(L("当前范围内有 \(query.analytics.groups.count.formatted()) 个会话，用量中位数为 \(median.formatted()) tokens。","\(AppLanguage.count(query.analytics.groups.count.formatted(),"session")) in this range · Median: \(median.formatted()) \(AppLanguage.tokenUnit(median == 1 ? 1:0))."))
                }
                Divider()
                DisclosureGroup(isExpanded:$expanded) {
                    VStack(alignment:.leading,spacing:9) {
                        Text(L("百分比按各工具的记录数计算。","Percentages are based on each tool’s record count."))
                            .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                        coverageRow(nil)
                        ForEach(tools) { t in
                            Button {model.selectTool(t.id)} label: {coverageRow(t)}
                                .buttonStyle(PreviewHover(active:model.ui.filter.client == t.id,tint:model.ui.tint))
                                .accessibilityAddTraits(model.ui.filter.client == t.id ? .isSelected:[])
                                .accessibilityHint(model.ui.filter.client == t.id ? L("取消工具筛选","Clear tool filter"):L("按工具筛选","Filter by tool"))
                        }
                    }.padding(.top,10)
                } label: {
                    HStack {
                        Text(L("记录详情","Record Details")).fontWeight(.medium)
                        Text(modelSummary).foregroundStyle(Color.previewDetail)
                    }
                }
            }.padding(.bottom,14).font(ToukenType.body).monospacedDigit()
        }
    }
    private func sectionTitle(_ comparison:PeriodComparison?)->String {
        if model.periodRange.isAllTime {return L("用量明细","Usage details")}
        if model.ui.page == .sessions {
            return comparison?.recordedOnly == true ? L("已记录用量","Recorded usage"):L("用量对比","Usage comparison")
        }
        return comparison?.recordedOnly == true ? L("已记录用量变化","Changes in recorded usage"):L("用量变化","Usage changes")
    }
    private func metric(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(Color.previewDetail)
            Text(value).fontWeight(.semibold)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
    }
    private var comparisonStatus:String {
        if let notice=query.comparisonNotice(model) {return notice}
        if query.key.reportID != nil {return L("从菜单栏打开的记录没有上期对比。","Records opened from the menu bar have no previous period to compare.")}
        guard let comparison=query.recordedComparison(model) else {return L("没有可比较的上期数据。","No comparable data for the previous period.")}
        if comparison.totals.count==0 {return L(comparison.label+"没有符合条件的记录。","No matching records for "+comparison.label.lowercased()+".")}
        return L("部分记录缺少用量明细，无法比较。","Missing usage details prevent a comparison.")
    }
    private func average(_ value:RankTotals)->String {
        let mean=Double(value.amount.value)/Double(max(value.count,1))
        if mean>0 && mean<0.01 { return "<0.01" }
        return mean.formatted(.number.precision(.fractionLength(0...2)))
    }
    var modelSummary:String {
        let count=tools.reduce(0){$0+$1.count}
        let named=tools.reduce(0){$0+$1.modelNameCount}
        let detail=named.formatted()+L(" 条有模型名"," with a model name")
        guard count>named else {return detail}
        return detail+" · "+(count-named).formatted()+L(" 条未注明模型"," without")
    }
    private func coverageRow(_ tool:ToolCoverage?)->some View {
        HStack(spacing:7) {
            Text(tool.map{clients[$0.id]} ?? L("工具","Tool")).lineLimit(1)
            Spacer()
            Text(tool.map{$0.count.formatted()} ?? L("记录数","Records")).frame(width:82,alignment:.trailing)
            cell(tool,\.modelNameCount,L("有模型名","Model name"))
            cell(tool,\.attributed,L("有项目名","Project name"))
            cell(tool,\.identified,L("有会话 ID","Session ID"))
        }.padding(.vertical,4).padding(.horizontal,6).contentShape(Rectangle())
    }
    private func cell(_ tool:ToolCoverage?,_ key:KeyPath<ToolCoverage,Int>,_ title:String)->some View {
        Text(tool.map{usagePercent($0[keyPath:key],$0.count)} ?? title)
            .frame(width:90,alignment:.trailing)
            .help(tool.map{title+" · "+String($0[keyPath:key])+" / "+String($0.count)+L(" 条","")} ?? title)
            .accessibilityLabel(tool.map{title+" "+usagePercent($0[keyPath:key],$0.count)} ?? title)
    }
    @ViewBuilder private func change(_ row:PeriodComparison.Change?,kind:RankKind)->some View {
        if let row, let now=row.now, let before=row.before {
            HStack(spacing:10) {
                Text(L("可比"+kind.title+(now>before ? "中增加最多":"中减少最多"),kind.title+(now>before ? " with the biggest increase":" with the biggest drop")))
                    .foregroundStyle(Color.previewDetail)
                let name=kind.name(row.id,model:model)
                if !(model.ui.page == kind.page && kind.selection(model.ui) == row.id) {
                    Button(name) {
                        if kind == .project {model.openUsage(.project,project:row.id)}
                        else {model.openUsage(.model,engine:row.id)}
                    }.buttonStyle(.link).lineLimit(1).truncationMode(.middle).help(name)
                } else { Text(name).lineLimit(1).truncationMode(.middle) }
                if kind == .model && RankKind.isUnspecified(row.id) {ModelNameInfo()}
                Text(row.label+" "+AppLanguage.tokenUnit(row.weight)).fontWeight(.medium).fixedSize()
            }.help(L("只比较两期都有记录的","Only items with records in both periods are compared: ")+kind.title+L("。上期 ",". Previous: ")+before.formatted()+L("，本期 ",", current: ")+AppLanguage.tokens(now)+L("。","."))
        }
    }
}

private struct SessionComparison:View {
    let comparison:PeriodComparison,current:RankTotals,tint:Color,basis:String
    private var prior:RankTotals {comparison.totals}
    private var neutral:Color {Color.previewDetail.opacity(0.65)}
    var body:some View {
        Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:11) {
            GridRow {
                Text(L("对比"+comparison.label,"vs. "+comparison.label.lowercased())).gridCellColumns(2).gridCellAnchor(.leading)
                legend(L("上期","Previous"),neutral)
                legend(L("本期","Current"),tint)
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            row("Tokens",Double(prior.amount.value),Double(current.amount.value),
                prior.amount.value.formatted(),current.amount.value.formatted())
            row(L("记录数","Records"),Double(prior.count),Double(current.count),
                prior.count.formatted(),current.count.formatted())
            row(L("每条平均","Avg per record"),Double(prior.amount.value)/Double(prior.count),
                Double(current.amount.value)/Double(current.count))
            if comparison.current.days != comparison.prior.days,let means=comparison.dailyMeans(current.amount.value) {
                row(L("日均用量","Daily average"),means.prior,means.current)
            }
            if comparison.sparseCaption != nil {
                row(L("有记录的天数","Days recorded"),Double(comparison.priorRecordedDays)/Double(comparison.prior.days),
                    Double(comparison.currentRecordedDays)/Double(comparison.current.days),
                    "\(comparison.priorRecordedDays)/\(comparison.prior.days)","\(comparison.currentRecordedDays)/\(comparison.current.days)")
                    .help(L("无记录不代表用量为零。","Missing records don’t imply zero usage."))
            }
        }.help(basis+" · "+comparison.prior.caption+" → "+comparison.current.caption)
    }
    private func legend(_ text:String,_ color:Color)->some View {
        HStack(spacing:5) {Circle().fill(color).frame(width:7,height:7);Text(text)}
    }
    private func row(_ label:String,_ before:Double,_ now:Double,_ a:String?=nil,_ b:String?=nil)->some View {
        func amount(_ n:Double)->String {
            n>0 && n<0.01 ? "<0.01":n.formatted(.number.precision(.fractionLength(0...2)))
        }
        let old=a ?? amount(before),new=b ?? amount(now)
        let peak=max(before,now)
        return GridRow {
            Text(label).gridColumnAlignment(.leading)
            GeometryReader { geo in
                VStack(alignment:.leading,spacing:3) {
                    Capsule().fill(neutral).frame(width:peak>0 ? geo.size.width*(before/peak):0)
                    Capsule().fill(tint).frame(width:peak>0 ? geo.size.width*(now/peak):0)
                }
            }.frame(height:13)
            Text(old).foregroundStyle(Color.previewDetail)
            Text(new).fontWeight(.semibold)
        }.lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(label+L("，上期 ",", previous ")+old+L("，本期 ",", current ")+new)
    }
}

enum UsageFactor {
    static func text(_ now:Double,_ base:Double)->String {
        guard base>0 else {return "—"}
        let ratio=now/base
        if ratio>0 && ratio<0.01 {return "<0.01"}
        return ratio.formatted(.number.precision(.fractionLength(0...(ratio>=100 ? 0:2))))
    }
}

enum OverviewContext {
    private static func relative(_ current:Double,_ prior:Double)->String {
        if current == prior {return L("与上期持平","Unchanged from last period")}
        if current >= prior*2 {return L("是上期的 ","Relative to last period: ")+UsageFactor.text(current,prior)+L(" 倍","×")}
        let change=abs(current-prior)/prior
        let percent=change < 0.0001 ? L("不到 0.01%","under 0.01%") : menuPercent(change)
        return (current > prior ? L("增加 ","Up "):L("减少 ","Down "))+percent
    }
    static func summary(_ current:RankTotals,prior:RankTotals?,net:Bool)->String {
        var parts=[String]()
        if current.count>0,current.raw.known==current.count,current.read.known==current.count,current.raw.value>=current.read.value {
            parts.append(net ? L("含缓存读取共 ","Including cache reads: ")+short(current.raw.value) : L("不含缓存读取 ","Excluding cache reads: ")+short(current.raw.value-current.read.value))
        }
        if let prior, prior.complete,current.complete,prior.amount.value>0 {
            parts.append(L("记录数","Records: ")+relative(Double(current.count),Double(prior.count)))
            let a=Double(current.amount.value)/Double(current.count)
            let b=Double(prior.amount.value)/Double(prior.count)
            parts.append(L("平均每条用量","Avg per record: ")+relative(a,b))
        } else {parts.append(L(current.count.formatted()+" 条记录",AppLanguage.count(current.count.formatted(),"record")))}
        return parts.joined(separator:"   ·   ")
    }
}
