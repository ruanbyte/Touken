import SwiftUI
import AppKit

private extension Model {
    func inspectPlot(_ bin: PlotBin? = nil, fromHeat:Bool? = nil) {
        var previous = navigationOrigin
        if let bin,let fromHeat {previous.plotCursor=PlotCursor(heat:fromHeat,interval:bin.interval)}
        if let bin, ui.filter.time != bin.interval {
            selectTime(bin.interval, title: bin.title)
        }
        ui.drillBack = DrillReturn(origin:previous, drill:ui.filter,
                                   period:ui.report?.period ?? periodRange, report:ui.report?.id)
        ui.markedRecord = nil
        search = ""
        ui.page = .activity
    }
}

// Measure only the viewport and the natural height of the ranking rows.
// The plot never measures its own output, including with permanent scrollbars.
struct OverviewSpace:Equatable {
    let range:PeriodRange
    let sessions:Int
    let rankings:CGFloat
    static let heading:CGFloat=54, row:CGFloat=48
    static func right(_ width:CGFloat)->CGFloat {min(530,width*0.41)}
    static func gutter(_ width:CGFloat)->CGFloat {width>=800 ? 23:15}
    func plotHeight(_ viewport:CGSize)->CGFloat {
        // 109 pt summary, two 14 pt gaps, plot insets and bottom padding.
        let available=viewport.height-171
        let budget=available-rankings
        if !range.overviewLayout.ranksSessions {
            let maxHeight:CGFloat = range.overviewLayout == .dailyOnly ? 350:380
            let height=max(248,min(budget,maxHeight,viewport.width*0.4))
            // Reclaim the gap when the next heading and first row cannot fit.
            return rankings>0 && available-height<68 ? max(height,available):height
        }
        // Fit whole rows; when the next group must scroll, use available space
        // for sessions first, leaving its heading and first row together.
        let fit=Int(floor((budget-Self.heading)/Self.row))
        let cap=rankings==0 && range.plotPeriod==0 ? 14:viewport.width<800 ? 8:10
        let minimum=range.overviewLayout == .dailySessions && available>=294 ? 5:4
        let count=max(minimum,min(sessions,fit,cap))
        return Self.heading+Self.row*CGFloat(count)
    }
    func nextGroupInset(_ viewport:CGSize)->CGFloat {
        guard rankings>0 else {return 0}
        let remaining=viewport.height-163-plotHeight(viewport)
        // Do not leave a clipped one-line summary or a stranded title.
        return remaining>0 && remaining<min(rankings,76) ? remaining:0
    }
}

struct PreviewPlots: View {
    let model: Model
    let series: PlotSeries
    var sessionScope:RankTotals? = nil
    var height:CGFloat=246

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: OverviewSpace.gutter(width)) {
                TrendCard(data:series, model:model)
                if !series.singleTrend {
                    Rectangle().fill(.primary.opacity(0.1)).frame(width:1).padding(.vertical,7)
                    Group {
                        if series.layout.ranksSessions {
                            SessionCard(data:series, model:model,scope:sessionScope)
                        } else {
                            HeatCard(data:series, model:model)
                        }
                    }
                    .frame(width:series.layout == .monthlyDays ? width*0.48:OverviewSpace.right(width))
                }
            }
            .font(ToukenType.body)
            .monospacedDigit()
        }
        .frame(height:height)
        .padding(.top,6).padding(.bottom,20)
        .overlay(alignment:.bottom) { if series.showsRankings {Divider()} }
    }
}

private struct PlotHeading<Trailing: View>: View {
    let title: String
    let note: String
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(title).font(ToukenType.section)
                Spacer(minLength: 2)
                trailing().font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            .lineLimit(1)
            Text(note).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .lineLimit(2).help(note)
        }
    }
}

private struct PlotEmpty: View {
    let filtered: Bool
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "chart.bar.xaxis").font(.title2)
            Text(filtered ? L("没有符合条件的记录","No matching records") : L("这段时间无记录","No records for this period"))
        }
        .foregroundStyle(Color.previewDetail)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private let weeklyMeanInk = Color.primary.opacity(0.82)

// Give single-scope names their original drill, filter and copy actions.
// The filter strip already names any explicit selection.
private struct SharedScope:View {
    let data:PlotSeries,model:Model
    private func name(_ kind:RankKind,_ key:String)->some View {
        let label=kind.name(key,model:model)
        return Button {kind.inspect(key,model:model)} label:{
            Text(label).lineLimit(1).truncationMode(.middle).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label+" · "+kind.page.localizedTitle)
            .accessibilityLabel(kind.title+" · "+label)
            .rankActions(kind:kind,key:key,model:model,amount:nil)
    }
    var body:some View {
        let project=model.ui.filter.project==nil ? data.commonProject:nil
        let engine=model.ui.filter.model==nil ? data.commonModel:nil
        HStack(spacing:5) {
            if let project {name(.project,project)}
            if project != nil && engine != nil {Text("·")}
            if let engine {name(.model,engine)}
        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
    }
}

private struct TrendCard: View {
    let data: PlotSeries
    let model: Model
    @Environment(\.showsUsageCosts) private var showsUsageCosts
    @State private var showCost = false

    private var currency:String? {showsUsageCosts ? data.bars.first(where:{$0.cost != nil})?.cost?.currency:nil}
    private var costs:Bool {showCost && currency != nil}
    private var calendarMode:Bool {data.layout == .dailySessions && model.ui.overviewCalendar && !costs}
    private var title:String {
        guard costs else {return calendarMode ? data.heatTitle:data.trendTitle}
        switch data.trendUnit {
        case .hour:return L("分时估价","Hourly estimates")
        case .day:return L("每日估价","Daily estimates")
        case .month:return L("每月估价","Monthly estimates")
        case .quarter:return L("每季度估价","Quarterly estimates")
        default:return L("每年估价","Yearly estimates")
        }
    }
    private var unit:String {
        if costs {
            let basis=L("API 等值费用","Estimated API cost")+" · "+(currency ?? "")
            return data.bars.contains(where:{$0.cost?.summary.priced == 0}) ?
                basis+L(" · 横线表示未估价"," · Dashes indicate unpriced usage"):basis
        }
        switch data.layout {
        case .hourlySessions:return L("每小时总用量","Total tokens per hour")
        case .longSessions:
            return L("按所选日期汇总","Totals within the selected dates")
        case .monthlyDays:
            if data.custom && data.bars.contains(where:{!$0.fullInterval}) {
                return L("仅统计所选日期，首尾月份可能不完整","Only dates in range · Partial months included")
            }
            return L("每月总用量","Total tokens per month")
        default:return L("每天总用量","Total tokens per day")
        }
    }
    private var note: String {
        if let time = model.ui.filter.time {
            let match = data.bars.contains { $0.interval.overlaps(time) }
            guard match else { return L("所选时段不在图中","The selected interval is outside this chart") }
            if !data.hasRecords(in: time) { return L("图表保留当前日期范围","The chart keeps the current date range") }
            return data.canReselect(time) ? L("再次点按所选时段可取消","Click the selection again to clear it") : L("仅查看所选时段的记录","Show only records from the selected interval")
        }
        return costs ? unit:data.trendNote
    }

    @ViewBuilder private var marker: some View {
        if let time = model.ui.filter.time, data.bars.contains(where: { $0.interval.overlaps(time) }) {
            let recorded = data.hasRecords(in: time)
            if recorded {
                Button { model.inspectPlot() } label: {
                    HStack(spacing:3) { Text(L("查看记录","View Records")); Image(systemName:"chevron.right").imageScale(.small) }
                }.buttonStyle(.link).help(L("仅查看所选时段的记录","View records for this interval only"))
                .accessibilityIdentifier("plot.records")
            }
            if !recorded || !data.canReselect(time) {
                Button(L("取消选择","Clear Selection")) { model.selectTime(time, title: model.ui.filter.timeTitle) }
                    .buttonStyle(.link).accessibilityIdentifier("plot.clear")
            }
        } else if costs {
            if data.bars.contains(where:{$0.partialCost}) {
                Text(L("虚线为部分估价","Dashed outline = partial"))
                    .help(L("只显示已记录且有适用价格的部分。","Only recorded usage with applicable rates is included."))
            }
        } else if calendarMode {
            HeatLegend(model:model)
        } else if let mark = data.weeklyMeanMark {
            HStack(spacing: 5) {
                ZStack {
                    if mark == .line { Capsule().frame(width:18,height:1.5) }
                    Circle().frame(width:5,height:5)
                }
                .foregroundStyle(weeklyMeanInk).accessibilityHidden(true)
                Text(mark.localizedTitle)
            }
            .help(L("每个点表示截至当天连续 7 个有记录的完整日期的日均用量。相邻的点才连线。","Each point averages seven consecutive full days with records, ending on that day. Lines connect consecutive points only."))
        } else if data.averageCount == 1, data.average != nil {
            Text([L("已有 1 个完整小时","1 full hour"),L("已有 1 个完整日","1 full day"),"",L("已有 1 个完整月","1 full month")][data.period])
                .help(L("只有一个完整时段有记录，暂不显示均线。","Only one complete interval has records. The average line needs at least two."))
        } else if let mean = data.comparisonAverage {
            let unit = ["小时","天","天","月"][data.period]
            let englishUnit=["hour","day","day","month"][data.period]
            let duration=AppLanguage.count(String(data.averageCount),englishUnit)
            let title = [L("时均","Hourly avg"),L("日均","Daily average"),"",L("月均","Monthly avg")][data.period]
            HStack(spacing: 4) {
                Path { line in
                    line.move(to:CGPoint(x:0,y:1))
                    line.addLine(to:CGPoint(x:18,y:1))
                }.stroke(style:StrokeStyle(lineWidth:1,dash:[3,2])).frame(width:18,height:2)
                    .alignmentGuide(.firstTextBaseline){_ in 6}.accessibilityHidden(true)
                let label = title + " " + short(Int(mean.rounded()))
                let fullUnit = ["小时","日","日","月"][data.period]
                ViewThatFits(in:.horizontal) {
                    Text(label + L(" · 按 \(data.averageCount) 个有记录的完整"+fullUnit+"计算"," · Based on \(duration) with records")).fixedSize()
                    Text(label + L("（\(data.averageCount) "+unit+"）"," (\(duration))")).fixedSize()
                    Text(label).minimumScaleFactor(0.86)
                }
            }
            .help(L("只对已结束且有记录的时段取平均值，共 \(data.averageCount) 个时段，平均 \(Int(mean.rounded()).formatted()) tokens。","Average over \(data.averageCount) complete intervals with records: \(AppLanguage.tokens(Int(mean.rounded())))."))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:7) {
                    Text(title).font(ToukenType.section).layoutPriority(1)
                        .accessibilityValue(data.currentHourIndex == nil ? "":L("截至 ","As of ")+localText(data.asOf,"HH:mm:ss"))
                        .help(note + L("\n点按筛选，双击查看记录","\nClick to filter. Double-click for records.")).accessibilityHint(note)
                    if data.layout == .dailySessions {
                        let action=calendarMode ? L("显示每日柱状图","Show Daily Bars"):L("显示用量日历","Show Usage Calendar")
                        Button {
                            let next = !calendarMode
                            showCost = false
                            model.ui.overviewCalendar = next
                        } label:{
                            Image(systemName:calendarMode ? "chart.bar":"calendar").frame(width:23,height:21)
                        }.buttonStyle(PreviewHover()).foregroundStyle(model.ui.linkTint)
                         .accessibilityIdentifier("overview.switchCalendar").accessibilityLabel(action).help(action)
                         #if PLOT_INTERACTION_TEST
                         .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PlotInteraction147.capture("toggle",$0) }
                         #endif
                    }
                    Spacer(minLength:2)
                    marker.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }.lineLimit(1).frame(height:21)
                HStack {
                    let subtitle=model.ui.filter.time != nil && !costs ? note:
                        (calendarMode ? L("点按日期查看会话","Choose a date to see its sessions"):unit)
                    Text(subtitle).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        .lineLimit(1).help(subtitle)
                    Spacer(minLength:0)
                    if !data.layout.ranksSessions && (data.commonProject != nil || data.commonModel != nil) {
                        SharedScope(data:data,model:model)
                    }
                    if currency != nil {
                        Picker(L("趋势指标","Trend metric"),selection:$showCost) {
                            Text(L("Token","Tokens")).tag(false)
                            Text(L("估价","Cost")).tag(true)
                        }
                        .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize()
                        .accessibilityIdentifier("overview.trendMetric")
                        .help(L("切换趋势图的 Token 用量和 API 等值费用","Show token usage or estimated API cost on the trend chart"))
                    }
                }.frame(height:17)
            }
            if data.bars.contains(where: { $0.amount.count > 0 }) {
                PlotSurface(data:data,model:model,heat:calendarMode,costs:costs).id(calendarMode)
            } else {
                PlotEmpty(filtered: model.ui.filter.active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct HeatLegend:View {
    let model:Model
    var body:some View {
        HStack(spacing: 3) {
            Text(L("少","Less"))
            ForEach(1...5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2)
                    .fill(model.ui.chartTint.opacity(bandOpacity(level)))
                    .frame(width: 10, height: 10)
            }
            Text(L("多","More"))
        }
        .help(L("颜色表示本期用量从少到多。空心圈只标出已结束时段中的峰值，实心点表示零，斜线表示数据不完整，浅灰表示无记录，留白表示尚未开始。","The color scale runs from low to high usage. Rings mark peaks among completed intervals only. A dot means zero, stripes mean incomplete data, pale gray means no records, and blank space marks future dates."))
        .accessibilityLabel(L("用量从少到多。空心圈标出已结束时段峰值","Usage from low to high. Rings mark peaks among completed intervals."))
    }
}

private struct HeatCard: View {
    let data: PlotSeries
    let model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let days=data.heat.filter{$0.amount.count>0}.count
            let hint=data.layout == .dailyHours ? L("每行一天，每列一小时","Days by hour"):
                L("已记录 \(days) 天","\(AppLanguage.count(String(days),"day")) recorded")
            PlotHeading(title:data.heatTitle,note:hint) {
                HeatLegend(model:model)
            }
            if data.heat.contains(where: { $0.amount.count > 0 }) {
                PlotSurface(data: data, model: model, heat: true)
            } else {
                PlotEmpty(filtered: model.ui.filter.active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private func bandOpacity(_ level: Int) -> Double {
    [0.05, 0.19, 0.36, 0.56, 0.76, 1.0][level]
}

private struct SessionCard: View {
    let data: PlotSeries
    let model: Model
    let scope:RankTotals?
    @Environment(\.showsUsageCosts) private var showsUsageCosts

    var body: some View {
        let fallback = data.sessions.isEmpty && data.missingSessions > 0
        let shared=data.commonProject != nil || data.commonModel != nil
        let time=model.ui.filter.time
        let basis = model.sourceIncomplete ? L("占已记录用量","% of recorded usage") :
            (time == nil ? L("占本期","% of period"):L("占所选时段","% of interval"))
        let shareBasis=scope?.recordedDenominator != nil && !data.sessions.isEmpty ? basis:""
        // Missing attribution matters more than repeating the row format.
        let note = data.missingSessions>0 ?
            L("\(data.missingSessions) 条未关联会话",data.missingSessions==1 ? "1 unassigned record":"\(data.missingSessions) unassigned records") :
            (shared || data.sessions.isEmpty ? "":L("项目 · 会话编号","Project · Session ID"))
        let interval=time.map(data.sessionIntervalLabel)
        let title=interval.map{L($0+" 内的会话","Sessions · "+$0)} ?? data.sessionHeading
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:5) {
                    Text(fallback ? (data.period == 0 ? L("高用量时段","High usage"):L("未归属记录","Unassigned records")):title)
                        .font(ToukenType.section).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength:1)
                    if !data.sessions.isEmpty {
                        Button {
                            model.openUsage(.sessions)
                            model.ui.sessions=SessionListState(order:model.ui.sessionOrder)
                        } label:{
                            HStack(spacing:3) {
                                ViewThatFits(in:.horizontal) {
                                    Text(data.sessions.count==1 ? L("查看会话","View Session") : L("全部 \(data.sessions.count) 个会话","All "+AppLanguage.count(String(data.sessions.count),"session"))).fixedSize()
                                    Text(data.sessions.count==1 ? L("查看","View") : L("全部 \(data.sessions.count)","All \(data.sessions.count)")).fixedSize()
                                }
                                Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold))
                            }.font(ToukenType.action)
                        }.buttonStyle(.link).accessibilityIdentifier("overview.allSessions")
                         .help(L("保留当前时间和筛选，查看全部会话","View all sessions for this time and selection"))
                    }
                }.frame(height:22)
                HStack(spacing:5) {
                    if shared {SharedScope(data:data,model:model)}
                    if !note.isEmpty {
                        Text(note).lineLimit(1).minimumScaleFactor(0.88).layoutPriority(1).help(note)
                            .accessibilityLabel(note)
                    }
                    Spacer(minLength:2)
                    if !fallback && !shareBasis.isEmpty {Text(shareBasis).fixedSize()}
                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }.frame(height:OverviewSpace.heading,alignment:.top)
            if fallback && data.period != 0 {
                Button(L("核对这些记录","Review Records")){model.inspectPlot()}.buttonStyle(.link)
            } else if fallback {
                let hours = data.bars.filter { $0.amount.count > 0 && (model.ui.filter.time?.overlaps($0.interval) ?? true) }.sorted {
                    if $0.amount.complete != $1.amount.complete { return $0.amount.complete }
                    return $0.amount.total > $1.amount.total
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(hours, id: \.id) { hour in
                            row(title: hour.title, subtitle: L("\(hour.amount.count) 条记录",AppLanguage.count(String(hour.amount.count),"record")), amount: hour.amount,
                                cost:hour.cost,selected: model.ui.filter.time == hour.interval) {
                                model.selectTime(hour.interval, title: hour.title)
                            }
                        }
                    }
                }
            } else if !data.sessions.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(data.sessions, id: \.key) { item in
                            let e = item.latest
                            let project = item.projects.count == 1 ? RankKind.project.name(e.project,model:model) : L("\(item.projects.count) 个项目",AppLanguage.count(String(item.projects.count),"project"))
                            let modelName = item.models.count == 1 ? RankKind.modelLabel(e.model) : L("\(item.models.count) 个模型",AppLanguage.count(String(item.models.count),"model"))
                            let interval = activityTimes(item.earliest,e.row.date,includeDate:data.period != 0 || data.rolling,reference:data.asOf)
                            let subtitle = clients[e.client] + " · " + interval + L(" · \(item.amount.count) 条 · "," · \(AppLanguage.count(String(item.amount.count),"record")) · ") + modelName
                            let share = scope.flatMap { SessionShare(item.amount.complete ? item.amount.value:nil,of:$0) }
                            let tag=sessionTag(item.key)
                            let name=model.sessionName(item.key,client:e.client)
                            let count=L("\(item.amount.count) 条记录",AppLanguage.count(String(item.amount.count),"record"))
                            let hasProject=data.commonProject != nil
                            // Keep a date legible even with a narrow
                            // column. The help and accessibility text retain both endpoints.
                            let dated=data.period != 0 || data.rolling
                            let stamp=dated ? usageStamp(e.row.date,reference:data.asOf,includeDay:true):interval
                            let sharedDate=hasProject && dated
                            let clock=activityTimes(item.earliest,e.row.date)
                            let dateOnly=usageDate(e.row.date,calendar.isDate(e.row.date,equalTo:data.asOf,toGranularity:.year) ? "Md":"yMd")
                            let context=[sharedDate ? clock:(hasProject ? nil:stamp),data.commonModel == nil ? modelName:nil,count].compactMap{$0}.joined(separator:" · ")
                            let compact=sharedDate ? clock:(hasProject ? (data.commonModel == nil ? modelName:count):stamp)
                            let primary=name ?? (sharedDate ? dateOnly:(hasProject ? stamp:project))
                            let namedDetail=hasProject ? stamp+" · "+count:stamp+" · "+project
                            let description=[name,project+" "+tag,subtitle].compactMap{$0}.joined(separator:" · ")
                            row(title:primary,subtitle:name==nil ? context:namedDetail,compactDetail:name==nil ? compact:stamp,
                                amount:item.amount,cost:item.cost,share:share,client:e.client,full:description,
                                selected:model.ui.filter.session==item.key) {
                                model.selectSession(item.key,title:clients[e.client]+" "+tag+" · "+interval)
                            }
                            .contextMenu {
                                Button(L("复制会话短编号","Copy Session Tag")) {copyValue(tag)}
                                Button(L("查看全部记录","View All Records")) {
                                    model.viewSessionRecords(item.key,title:clients[e.client]+" "+tag+" · "+interval)
                                }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(trigger:data.sessions.count)
                .accessibilityIdentifier("overview.sessionRows")
            } else {
                PlotEmpty(filtered: model.ui.filter.active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(title: String, subtitle: String, compactTitle:String?=nil, compactDetail:String?=nil, amount: PlotCount, cost:PreviewQuery.Cost?, share:SessionShare? = nil, client:Int?=nil, full:String?=nil, selected: Bool, action: @escaping () -> Void) -> some View {
        let visible = showsUsageCosts ? cost:nil
        let shareText=share.map { L(" · 占当前总用量 "," · Share of total usage: ") + $0.label } ?? ""
        let detail = amount.exact + shareText + (visible.map{" · "+$0.explanation} ?? "")
        return Button(action: action) {
            HStack(spacing:9) {
                if let client {ToolMark(client:client).help(clients[client])}
                VStack(alignment: .leading, spacing: 3) {
                HStack(spacing:5) {
                    ViewThatFits(in:.horizontal) {
                        Text(title).fixedSize()
                        Text(compactTitle ?? title).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.88)
                    }
                    Spacer(minLength: 1)
                    if selected { Image(systemName: "checkmark").font(.caption) }
                    Text(amount.value.map { amount.complete ? short($0) : shortLowerBound($0) } ?? "—")
                        .fontWeight(.semibold).fixedSize()
                    if let visible {
                        InlineCost(cost:visible).fixedSize()
                    } else if let share {
                        Text(share.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .frame(minWidth:54,alignment:.trailing).fixedSize()
                    }
                }
                HStack(spacing:8) {
                    ViewThatFits(in:.horizontal) {
                        Text(subtitle).fixedSize()
                        Text(compactDetail ?? subtitle).lineLimit(1)
                    }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    Spacer(minLength:0)
                    if let share {
                        if visible != nil {
                            Text(share.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize()
                        }
                        GeometryReader {g in
                            Capsule().fill(.primary.opacity(0.08)).overlay(alignment:.leading) {
                                Capsule().fill(model.ui.chartTint).frame(width:g.size.width*share.ratio)
                            }
                        }.frame(width:visible == nil ? 75:54,height:4).accessibilityHidden(true)
                    }
                }
                }
            }
            .padding(.horizontal,4).frame(height:OverviewSpace.row)
            .background(Color.primary.opacity(selected ? 0.08 : 0), in:PreviewContour.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(PreviewHover())
        .accessibilityLabel((full ?? (title+" · "+subtitle)) + L("，",", ") + data.basis)
        .accessibilityValue(detail + (selected ? L("，已选中",", selected") : ""))
        .help((full ?? (title+" · "+subtitle)) + "\n" + data.basis + " · " + detail)
    }
}

extension PlotBin {
    fileprivate var partialCost:Bool {
        guard let cost,cost.summary.priced>0 else {return false}
        return cost.incomplete || cost.summary.unpriced>0
    }
    fileprivate func chartValue(costs:Bool)->Double? {
        guard costs else {return amount.value.map(Double.init)}
        guard let summary=cost?.summary,summary.priced>0 else {return nil}
        return summary.knownEquivalent
    }
    func barHeight(scale:CGFloat,costs:Bool=false) -> CGFloat {
        guard let value=chartValue(costs:costs),value>0 else {return 0}
        return max(1,CGFloat(value)*scale)
    }
}

// Share bar geometry with the hour marker and pointer hit testing. A repeated
// hour has two cells and a skipped hour has no hit target.
struct PlotLayout {
    // Includes the trailing gap. Keep the axis and pointer coordinates on
    // the same grid, including fractional ticks such as 26.25M.
    static let axisWidth:CGFloat=60
    static let tickGap:CGFloat=7
    func hourMarker(_ data:PlotSeries,scale:CGFloat,costs:Bool=false) -> CGPoint? {
        guard let index=data.currentHourIndex,rects.indices.contains(index) else {return nil}
        let rect=rects[index], bin=data.bars[index]
        let bar=bin.barHeight(scale:scale,costs:costs)
        let height=bar == 0 ? (bin.amount.count == 0 ? 10.0 : 16.0) : bar
        return CGPoint(x:rect.midX,y:max(rect.minY,rect.maxY-height))
    }

    let size: CGSize
    let rects: [CGRect]
    let plot: CGRect
    let columns: Int

    init(_ size: CGSize, bins: [PlotBin], data: PlotSeries, heat: Bool) {
        self.size = size
        if !heat {
            let p = CGRect(x: Self.axisWidth, y: 18, width: max(1,size.width-Self.axisWidth-3), height: max(1,size.height-43))
            let w = p.width / CGFloat(max(bins.count,1))
            rects = bins.indices.map { CGRect(x: p.minX + CGFloat($0)*w, y: p.minY, width: w, height: p.height) }
            plot = p
            columns = bins.count
            return
        }
        let week = data.period == 1, month = data.period == 2
        let ox: CGFloat = week ? 43 : month ? 0:32
        let oy: CGFloat = week ? 0 : 23
        let p = CGRect(x: ox, y: oy, width: max(1,size.width-ox), height: max(1,size.height-25))
        let weeks = max(1,(bins.count+data.mondayOffset+6)/7)
        let nx = week ? 24 : month ? 7 : weeks
        // A fixed week can cover eight local dates after a time-zone change.
        let ny = week ? max(1,data.bars.count) : month ? weeks : 7
        let w = p.width/CGFloat(nx), h = p.height/CGFloat(ny)
        plot = p
        columns = nx
        rects = bins.indices.map { i in
            let bin = bins[i]
            let offset = i + data.mondayOffset
            let x = week ? bin.hour : month ? offset%7 : offset/7
            let y = week ? bin.dayIndex : month ? offset/7 : offset%7
            var r = CGRect(x: ox+CGFloat(x)*w, y: oy+CGFloat(y)*h, width: w, height: h)
            if week {
                let repeats: (Int) -> Bool = { j in
                    bins.indices.contains(j) && bins[j].dayIndex == bin.dayIndex && bins[j].hour == bin.hour
                }
                if repeats(i-1) { r.origin.y += h/2; r.size.height = h/2 }
                if repeats(i+1) { r.size.height = h/2 }
            }
            return r
        }
    }

    func hit(_ point: CGPoint) -> Int? { rects.firstIndex(where: { $0.contains(point) }) }
}

private struct PlotSurface: View {
    let data: PlotSeries
    let model: Model
    let heat: Bool
    var costs = false
    @State private var hover: Int?
    @State private var cursor: Int?
    @FocusState private var focused: Bool
    @State private var keyboardCursor = false
    @State private var tappedForFocus = false

    private var bins: [PlotBin] { heat ? data.heat : data.bars }
    private var selected: Int? {
        guard let bounds = model.ui.filter.time else { return nil }
        return bins.firstIndex { $0.interval.overlaps(bounds) }
    }
    private var inspected: Int? {
        let raw = hover ?? (focused && keyboardCursor ? cursor : nil)
        if let raw, bins.indices.contains(raw) { return raw }
        return nil
    }
    // A future cell can explain why it is empty, but must never become
    // the starting point for keyboard or accessibility navigation.
    private func selectable(_ index: Int?) -> Int? {
        guard let index, bins.indices.contains(index), bins[index].id <= data.asOf else { return nil }
        return index
    }
    private var current: Int {
        if let target = selectable(hover) ?? selectable(cursor) ?? selectable(selected) { return target }
        return bins.firstIndex(where: { $0.amount.count != 0 }) ?? 0
    }
    private func step(_ direction: MoveCommandDirection) {
        cursor = current
        keyboardCursor = true
        hover = nil
        switch direction {
        case .left:   move(heat && data.period == 3 ? -7 : -1)
        case .right:  move(heat && data.period == 3 ? 7 : 1)
        case .up:     vertical(-1)
        case .down:   vertical(1)
        default: break
        }
    }
    private func vertical(_ increment: Int) {
        if heat && data.period == 1 {
            guard bins.indices.contains(current) else {return}
            let bin = bins[current]
            if let i = bins.firstIndex(where: { $0.dayIndex == bin.dayIndex + increment && $0.hour == bin.hour && $0.id <= data.asOf }) {
                cursor = i; hover = nil
            }
        } else { move(heat && data.period == 2 ? increment * 7 : increment) }
    }
    private func move(_ offset: Int) {
        let next = current + offset
        hover = nil
        if let target = selectable(next) { cursor = target }
    }
    private func pick(_ i: Int) {
        guard selectable(i) != nil else { return }
        let bin = bins[i]
        model.selectTime(bin.interval, title: bin.title)
        cursor = i
    }
    private func records(_ i: Int,returnFocus:Bool=false) {
        guard bins.indices.contains(i), bins[i].amount.count > 0 else { return }
        model.inspectPlot(bins[i],fromHeat:returnFocus ? heat:nil)
    }
    private func reading(_ b:PlotBin)->String {
        guard costs,b.amount.count>0,b.id<=data.asOf else {return b.detail(data.asOf)}
        let amount=b.cost?.explanation ?? L("暂无估价","Unpriced")
        return b.interval.contains(data.asOf) ? amount+L(" · 截至 "," · As of ")+localText(data.asOf,"HH:mm"):amount
    }
    private func breakdown(_ b: PlotBin) -> String {
        if costs {
            guard let cost=b.cost else {return ""}
            let s=cost.summary
            guard s.priced>0 else {return s.reasons.map{$0.1}.joined(separator:" · ")}
            let parts=[(L("普通输入","Input"),s.input),(L("缓存读取","Cache reads"),s.cacheRead),
                       (L("缓存写入","Cache writes"),s.cacheWrite),(L("输出","Output"),s.output)]
            return parts.filter{$0.1>0}.map{$0.0+" "+s.amount($0.1,currency:cost.currency)}.joined(separator:" · ")
        }
        guard (!heat || data.period==2), b.parts.count > 0 else {return ""}
        var values = PreviewPart.included(net:data.net).compactMap { part -> String? in
            let x = part.value(b.parts)
            return x.known == 0 ? nil : part.title + " " + x.formatted(count:b.parts.count,condensed:true)
        }
        if b.parts.stackRemainder > 0 {values.append(L("未拆分 ","Unclassified ") + short(b.parts.stackRemainder))}
        return values.joined(separator:" · ")
    }
    private var accessibleValue: String {
        guard bins.indices.contains(current) else { return L("无记录","No records") }
        let b = bins[current]
        let state = model.ui.filter.time == b.interval ? L("，已选中",", selected") : ""
        let detail=breakdown(b)
        return b.title + L("，",", ") + reading(b) + state + (detail.isEmpty ? "" : L("，",", ") + detail)
    }

    private func inspect(_ phase:HoverPhase,layout:PlotLayout) {
        switch phase {
        case .active(let point):
            hover=layout.hit(point)
            if let target = selectable(hover) { cursor = target }
        case .ended: hover=nil
        }
    }
    private var interactivePlot: some View {
        GeometryReader { proxy in
            let layout = PlotLayout(proxy.size, bins: bins, data: data, heat: heat)
            let dataBins = bins
            ZStack(alignment: .topLeading) {
                if heat {
                    HeatGrid(data: data, layout: layout, color: model.ui.chartTint,
                             time: model.ui.filter.time, inspected: inspected)
                } else {
                    TrendBars(data: data, layout: layout, color: model.ui.chartTint,
                              time: model.ui.filter.time, inspected: inspected,costs:costs)
                }
                if let i = inspected {
                    let area = layout.rects[i]
                    if focused && keyboardCursor && selectable(i) != nil {
                        // A keyboard focus cue belongs on the active bin, not the canvas.
                        RoundedRectangle(cornerRadius: heat ? 2 : 5)
                            .strokeBorder(Color.primary, lineWidth: 2)
                            .frame(width: area.width, height: area.height)
                            .position(x: area.midX, y: area.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    let x = area.midX < layout.size.width/2 ? layout.size.width : 0
                    let y = area.midY < layout.size.height/2 ? layout.size.height : 0
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dataBins[i].title + " · " + (costs ? L("API 等值费用","Estimated API cost"):data.basis))
                        Text(reading(dataBins[i])).fontWeight(.medium)
                        let detail=breakdown(dataBins[i])
                        if !detail.isEmpty {
                            Text(detail).foregroundStyle(Color.previewDetail)
                        }
                        if dataBins[i].amount.count > 0 {
                            Text(keyboardCursor ? L("← → 浏览 · 回车筛选 · ⌘回车查看记录","← → Browse · Return to filter · ⌘Return for records") : L("点按筛选 · 双击查看记录","Click to filter · Double-click for records"))
                                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        } else if keyboardCursor {
                            Text(L("← → 浏览 · 回车筛选空时段","← → Browse · Return to filter this empty interval"))
                                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                    }
                    .font(ToukenType.detail)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color(nsColor: .windowBackgroundColor), in:PreviewContour.row)
                    .overlay(PreviewContour.row.stroke(Color.primary.opacity(0.1)))
                    .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
                    .frame(maxWidth: max(1, layout.size.width - 4), maxHeight: .infinity,
                           alignment: y > 0 ? (x > 0 ? .bottomTrailing : .bottomLeading) : (x > 0 ? .topTrailing : .topLeading))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .frame(width: proxy.size.width,height: proxy.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in inspect(phase,layout:layout) }
            #if PLOT_INTERACTION_TEST
            .onAppear {
                if heat {PlotInteraction147.hover = {inspect($0,layout:layout)}}
            }
            #endif
            .onTapGesture { point in
                tappedForFocus = !focused
                keyboardCursor = false
                if let i = layout.hit(point) {
                    if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2,
                       bins[i].amount.count > 0 {
                        records(i)
                    } else { pick(i) }
                }
            }
        }
    }

    @ViewBuilder private var intervalReading:some View {
        let peak=costs ? nil:(heat ? data.heatPeak:data.barPeak)
        let index=inspected ?? selected ?? peak.flatMap { bin in bins.firstIndex{$0.id==bin.id} }
        HStack(spacing:6) {
            if let index,bins.indices.contains(index) {
                let bin=bins[index]
                let tied=bins.contains{$0.id != bin.id && $0.fullInterval && $0.interval.upperBound<=data.completedThrough && $0.amount.value==bin.amount.value}
                let prefix=inspected != nil || selected != nil ? "" : tied ? L("并列峰值 ","Tied peak "):L("峰值 ","Peak ")
                Text(prefix+bin.title).fontWeight(.medium)
                if costs,let cost=bin.cost {
                    Text(cost.inlinePrice).fontWeight(.semibold)
                    if cost.summary.priced>0 {
                        Text(L("覆盖 ","Coverage ")+cost.summary.coverageLabel).foregroundStyle(Color.previewDetail)
                    }
                } else if costs || bin.id>data.asOf || bin.amount.count==0 || !bin.amount.complete {
                    Text(reading(bin)).foregroundStyle(Color.previewDetail)
                } else {
                    Text(short(bin.amount.total)).fontWeight(.semibold)
                    if !heat || data.period==2 {
                        let input=bin.parts.inputWithWrite.formatted(count:bin.amount.count,condensed:true)
                        let output=bin.parts.output.formatted(count:bin.amount.count,condensed:true)
                        let split=L("输入 ","In ")+input+" · "+L("输出 ","Out ")+output
                        ViewThatFits(in:.horizontal) {
                            Text(split).fixedSize()
                            Color.clear.frame(width:0,height:0)
                        }.foregroundStyle(Color.previewDetail)
                    }
                }
            } else if costs && !bins.contains(where:{($0.cost?.summary.priced ?? 0)>0}) {
                Text(L("暂无估价，悬停查看原因","Unpriced · Hover for details"))
                    .foregroundStyle(Color.previewDetail)
            } else {
                Text(L("悬停或用方向键查看时段","Hover or use arrow keys to inspect"))
                    .foregroundStyle(Color.previewDetail)
            }
            Spacer(minLength:0)
        }.font(ToukenType.detail).lineLimit(1).minimumScaleFactor(0.87).frame(height:20)
    }

    private var plotLabel: String {
        if costs {return L("API 等值费用趋势","Estimated API cost over time")}
        let title = heat ? data.heatTitle : data.trendTitle
        let missing = data.coverageNote.map { L("，",", ") + $0 } ?? ""
        return title + L("，",", ") + data.basis + missing
    }

    var body: some View {
        VStack(spacing:6) {
            interactivePlot
#if PLOT_INTERACTION_TEST
                .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PlotInteraction147.capture(heat ? "heat":"bar",$0) }
#endif
            intervalReading
        }.focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of:model.ui.pendingPlot,initial:true) {
            guard let requested=model.ui.pendingPlot,requested.heat==heat else {return}
            model.ui.pendingPlot=nil
            guard model.ui.page == .overview,
                  let index=selectable(bins.firstIndex(where:{$0.interval==requested.interval})) else {return}
            hover=nil
            cursor=index
            keyboardCursor=true
            focused=true
        }
        .onChange(of: focused) {
            let restoring=keyboardCursor && !tappedForFocus
            keyboardCursor = focused && !tappedForFocus
            tappedForFocus = false
            if focused && !restoring { cursor = selectable(selected) ?? current }
            #if PLOT_INTERACTION_TEST
            if focused,let cursor=selectable(cursor) {PlotInteraction147.focus=PlotCursor(heat:heat,interval:bins[cursor].interval)}
            #endif
        }
        .onChange(of:data.range) {old,new in
            guard !old.sameSelection(as:new) else {return}
            cursor = nil; hover = nil
            if focused {cursor = current}
        }
        .onChange(of: model.ui.filter.time) {
            if let target = selectable(selected) { cursor = target }
        }
        // After returning from Activity the scroll view can consume the first
        // movement command. Route arrows through the same focused handler as Return.
        .onKeyPress(keys: [.return, .space, .leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
            if key.key != .return && key.key != .space {
                guard key.modifiers.isDisjoint(with:[.command,.control,.option,.shift]) else {return .ignored}
                switch key.key {
                case .leftArrow: step(.left)
                case .rightArrow: step(.right)
                case .upArrow: step(.up)
                case .downArrow: step(.down)
                default: return .ignored
                }
                return .handled
            }
            // Never apply the action to a different hour behind a future preview.
            if hover != nil && selectable(hover) == nil { return .handled }
            let target = current
            keyboardCursor = true
            cursor = target
            hover = nil
            if key.key == .return && key.modifiers.contains(.command) {
                records(target,returnFocus:true)
                return .handled
            }
            pick(target)
            return .handled
        }
        .onKeyPress(.escape) { focused = false; cursor = nil; hover = nil; return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plotLabel)
        .accessibilityValue(accessibleValue)
        .accessibilityHint(L("方向键查看时段，回车选择或取消，⌘ 回车查看记录","Use arrow keys to browse intervals. Press Return to select or clear, or Command-Return to view records."))
        .accessibilityAdjustableAction { direction in
            keyboardCursor = true
            move(direction == .increment ? 1 : -1)
        }
        .accessibilityAction { pick(current) }
        .accessibilityAction(named:L("查看记录","View Records")) { records(current,returnFocus:true) }
    }
}

private func plotText(_ label: String, color: Color = .previewDetail, bold: Bool = false) -> Text {
    Text(verbatim: label).font(.system(size: 12,weight: bold ? .semibold : .regular).monospacedDigit())
        .foregroundColor(color)
}

// Blend in the same sRGB space as the Canvas. Use the higher-contrast
// of black and white for each actual fill, including custom accent colors.
struct HeatInk {
    let luminance: Double
    var color: Color { luminance > 0.179 ? .black : .white }

    init(level: Int, tint: Color.Resolved, canvas: Color.Resolved) {
        let opacity = bandOpacity(level) * Double(tint.opacity)
        func channel(_ front: Float, _ back: Float) -> Double {
            let c = min(1, max(0, Double(front)*opacity + Double(back)*(1-opacity)))
            return c <= 0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4)
        }
        luminance = 0.2126*channel(tint.red,canvas.red)
                  + 0.7152*channel(tint.green,canvas.green)
                  + 0.0722*channel(tint.blue,canvas.blue)
    }
}

private struct HeatGrid: View {
    let data: PlotSeries
    let layout: PlotLayout
    let color: Color
    let time: Range<Date>?
    let inspected: Int?
    @Environment(\.self) private var environment

    var body: some View {
        let bins = data.heat
        let peak = data.heatPeak?.amount.total
        let week = data.period == 1, month = data.period == 2
        let tint = color.resolve(in: environment)
        let canvas = Color.previewCanvas.resolve(in: environment)
        let inks = (0...5).map { HeatInk(level: $0, tint: tint, canvas: canvas).color }
        Canvas { ctx, _ in
            let w = layout.plot.width / CGFloat(layout.columns)
            let gap = month ? 2.0 : w < 8 ? 0.65 : min(1.6,w*0.1)
            if week {
                for hour in [0,4,8,12,16,20,23] {
                    let x = layout.plot.minX + (CGFloat(hour)+0.5) * w
                    ctx.draw(plotText(String(format:"%02d",hour)), at: CGPoint(x:min(x,layout.plot.maxX-9),y:layout.plot.maxY+15))
                }
            } else if month {
                for (i,weekday) in [L("一","Mon"),L("二","Tue"),L("三","Wed"),L("四","Thu"),L("五","Fri"),L("六","Sat"),L("日","Sun")].enumerated() {
                    ctx.draw(plotText(weekday),at:CGPoint(x:(CGFloat(i)+0.5)*w,y:9))
                }
            }
            if !week && !month {
                let days=[L("一","Mon"),L("三","Wed"),L("五","Fri"),L("日","Sun")]
                for (index,day) in days.enumerated() {
                    let mid=layout.plot.minY+(CGFloat(index*2)+0.5)*layout.plot.height/7
                    ctx.draw(plotText(day),at:CGPoint(x:0,y:mid),anchor:.leading)
                }
            }
            var lastMonthX: CGFloat = -40
            for (i,bin) in bins.enumerated() {
                let cell = layout.rects[i]
                let r = cell.insetBy(dx: gap, dy: month ? 2 : 1.25)
                let radius = min(month ? 5 : 3, r.width * 0.3, r.height*0.3)
                let tile = Path(roundedRect:r,cornerRadius:radius)
                let value = bin.amount
                if week && (i == 0 || bins[i-1].dayIndex != bin.dayIndex) && data.bars.indices.contains(bin.dayIndex) {
                    let day = data.bars[bin.dayIndex].label
                    ctx.draw(plotText(day), at: CGPoint(x:0,y:cell.midY),anchor:.leading)
                }
                let future = bin.id > data.asOf
                if !future && value.count > 0 {
                    ctx.fill(tile, with: .color(color.opacity(bandOpacity(bin.level))))
                    if !value.complete {
                        var hatch = Path()
                        hatch.move(to: CGPoint(x:r.minX+1,y:r.maxY-2))
                        hatch.addLine(to: CGPoint(x:r.maxX-1,y:r.minY+2))
                        ctx.stroke(hatch,with:.color(.secondary.opacity(0.65)),lineWidth:1)
                    } else if value.total == 0 {
                        let y = month ? r.maxY-3.5 : r.midY
                        ctx.fill(Path(ellipseIn:CGRect(x:r.midX-1.5,y:y-1.5,width:3,height:3)),with:.color(.previewDetail))
                    } else if value.total == peak && bin.fullInterval && bin.interval.upperBound<=data.completedThrough {
                        let d = max(1,min(6, r.width - 1, r.height - 1))
                        let center = month ? CGPoint(x:r.maxX-5,y:r.maxY-5) : CGPoint(x:r.midX,y:r.midY)
                        let ring = CGRect(x:center.x-d/2,y:center.y-d/2,width:d,height:d)
                        ctx.stroke(Path(ellipseIn:ring),with:.color(inks[bin.level]),lineWidth:1.25)
                    }
                } else if !future {
                    ctx.fill(tile,with:.color(.primary.opacity(0.045)))
                }
                if month {
                    let day=calendar.component(.day,from:bin.id)
                    let label = i == 0 || day == 1 ? bin.label : String(day)
                    let ink = value.count > 0 ? inks[bin.level] : Color.primary
                    ctx.draw(plotText(label,color:ink), at:CGPoint(x:r.midX,y:r.midY))
                } else if !week && (i == 0 || calendar.component(.day,from:bin.id)==1) {
                    let monthName = L(String(calendar.component(.month,from:bin.id))+"月",localText(bin.interval.lowerBound,"MMM"))
                    let x = min(r.minX, max(0,layout.size.width - 32))
                    if x - lastMonthX >= 36 {
                        ctx.draw(plotText(monthName), at:CGPoint(x:x,y:9),anchor:.leading)
                        lastMonthX = x
                    }
                }
                if inspected == i || time?.overlaps(bin.interval) == true {
                    let edge = Path(roundedRect:r.insetBy(dx:-0.5,dy:-0.5),cornerRadius:radius+0.5)
                    ctx.stroke(edge,with:.color(color),lineWidth:inspected == i ? 2 : 1.25)
                }
            }
        }
    }
}

private struct TrendBars: View {
    let data: PlotSeries
    let layout: PlotLayout
    let color: Color
    let time: Range<Date>?
    let inspected: Int?
    let costs: Bool

    private func tickSize(peak:Double)->Double {
        if costs {
            // Keep sub-cent amounts visible. At zero there is no meaningful
            // scale, so draw the baseline only, with a zero or gap per bin.
            guard peak>0 else {return 1}
            let unit=pow(10.0,max(-300,floor(log10(peak/4))))
            return ceil(peak/4/unit)*unit
        }
        let order=pow(10.0,max(0,floor(log10(max(1,peak)/4))))
        // Keep the four token divisions integral.
        return max(1,ceil(ceil(peak/order)*order/4))
    }

    private func tickLabel(_ n:Double)->String {
        guard costs else {return short(Int(min(Double(Int.max/2),n)))}
        if n >= 100_000 || (n>0 && n<0.001) {return String(format:"%.2g",n)}
        return n.formatted(.number.grouping(.never).precision(.fractionLength(0...4)))
    }

    var body: some View {
        let bars = data.bars
        let peak = bars.compactMap { $0.chartValue(costs:costs) }.max() ?? 0
        let tick=tickSize(peak:peak)
        let top = CGFloat(tick*4)
        let plot = layout.plot
        let dy = plot.height/top
        let step = plot.width/CGFloat(max(1,bars.count))
        let labelWidth:CGFloat = data.rolling ? 47:data.period == 0 ? 26:data.period == 3 ? 52:40
        let labelStep = max(1,Int(ceil(labelWidth/step)))
        // If the axis cannot fit every date, thin it around the peak date.
        let comparable=costs ? nil:data.barPeak
        let anchor = data.period == 0 ? data.currentHourIndex : comparable.flatMap { best in bars.firstIndex { $0.id==best.id } }
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                if let hour=bars.firstIndex(where:{$0.interval.contains(data.asOf)}),layout.rects.indices.contains(hour) {
                    let x=layout.rects[hour].maxX
                    ctx.fill(Path(CGRect(x:x,y:plot.minY,width:max(0,plot.maxX-x),height:plot.height)),with:.color(.primary.opacity(0.032)))
                }
                for index in 0...4 where !costs || peak>0 || index==0 {
                    let y = plot.maxY - plot.height*CGFloat(index)/4
                    let label = tickLabel(tick*Double(index))
                    ctx.draw(plotText(label),at:CGPoint(x:plot.minX-PlotLayout.tickGap,y:y),anchor:.trailing)
                    ctx.fill(Path(CGRect(x:plot.minX,y:y,width:plot.width,height:1)),
                             with:.color(.primary.opacity(0.09)))
                }
                for (i,bin) in bars.enumerated() {
                    let r = layout.rects[i]
                    let selected = time?.overlaps(bin.interval) == true
                    if selected {
                        ctx.fill(Path(CGRect(x:r.minX+2,y:r.maxY+2,width:r.width-4,height:2)),with:.color(color))
                    }
                    let value = bin.amount
                    let focus = value.total == comparable?.amount.total && bin.fullInterval && bin.interval.upperBound<=data.completedThrough
                    if (i - (anchor ?? 0)) % labelStep == 0 {
                        let label = plotText(bin.label,color:focus || selected ? .primary : .previewDetail,bold:focus || selected)
                        let inset: CGFloat = labelWidth/2-1
                        let x = data.period == 0 && !data.rolling ? r.midX : min(r.midX,layout.size.width-inset)
                        ctx.draw(label,at:CGPoint(x:x,y:plot.maxY+18))
                    }
                    if (bin.chartValue(costs:costs) ?? 0) == 0 && bin.id <= data.asOf {
                        if value.count == 0 {
                            let placeholder = CGRect(x:r.midX-2.5,y:r.maxY-7,width:5,height:5)
                            ctx.stroke(Path(roundedRect:placeholder,cornerRadius:1),with:.color(.previewDetail.opacity(0.5)),lineWidth:1)
                        } else if costs {
                            let gap=bin.chartValue(costs:true)==nil
                            ctx.draw(plotText(gap ? "—":(bin.partialCost ? "0*":"0")),at:CGPoint(x:r.midX,y:r.maxY-8))
                        } else {
                            ctx.draw(plotText(value.complete ? "0" : "—"),at:CGPoint(x:r.midX,y:r.maxY-8))
                        }
                    }
                }
            }
            Canvas {context,_ in
                for (index,bin) in bars.enumerated() {
                    let h=bin.barHeight(scale:dy,costs:costs)
                    guard h>0 else {continue}
                    let area=layout.rects[index]
                    let width=max(2,min(data.period == 0 ? 28:48,area.width*(data.period == 0 ? 0.72:0.66)))
                    let frame=CGRect(x:area.midX-width/2,y:area.maxY-h,width:width,height:h)
                    let pinned=time?.overlaps(bin.interval)==true
                    let highlight=inspected.map{$0==index} ?? (time==nil ? (bin.fullInterval && bin.interval.upperBound<=data.completedThrough && comparable?.amount.total==bin.amount.total):pinned)
                    let opacity=highlight || pinned ? 1.0:inspected != nil || time != nil ? 0.32:0.62
                    let radius=min(6,width*0.28,h/2)
                    let shape=Path(roundedRect:frame,cornerRadius:radius,style:.continuous)
                    context.fill(shape,with:.color(color.opacity(opacity)))
                    if costs ? bin.partialCost : !bin.amount.complete {
                        context.stroke(shape,with:.color(.primary),style:StrokeStyle(lineWidth:1,dash:[2,2]))
                    }
                }
            }
            Canvas { ctx, _ in
                // Each actual hour gets one slot, even on 23- and 25-hour days.
                // Use the snapshot cutoff, never the wall clock for a pinned report.
                if let point=layout.hourMarker(data,scale:dy,costs:costs) {
                    let x=point.x
                    let label=ctx.resolve(plotText(L("截至 ","As of ")+localText(data.asOf,"HH:mm"),color:.previewDetail))
                    let w=label.measure(in:CGSize(width:180,height:22)).width
                    ctx.draw(label,at:CGPoint(x:min(plot.maxX-w/2,max(plot.minX+w/2,x)),y:plot.minY-11))
                    let mark=Path {path in
                        path.move(to:CGPoint(x:x,y:plot.minY))
                        path.addLine(to:point)
                    }
                    ctx.stroke(mark,with:.color(.previewDetail),style:StrokeStyle(lineWidth:1,dash:[2,3]))
                    ctx.fill(Path(ellipseIn:CGRect(x:x-2.5,y:plot.minY-2.5,width:5,height:5)),with:.color(.previewDetail))
                }
                // Token-only annotations must never be drawn against a money axis.
                guard !costs else {return}
                if let average = data.comparisonAverage {
                    let y = plot.maxY-CGFloat(average)*dy
                    var line = Path()
                    line.move(to:CGPoint(x:plot.minX,y:y))
                    line.addLine(to:CGPoint(x:plot.maxX,y:y))
                    ctx.stroke(line,with:.color(.secondary.opacity(0.75)),style:StrokeStyle(lineWidth:1,dash:[3,3]))
                }
                if let mark = data.weeklyMeanMark {
                    var line = Path()
                    var points = Path()
                    var connected = false
                    for (i,bin) in bars.enumerated() {
                        guard let value = bin.mean else { connected = false; continue }
                        let point = CGPoint(x:layout.rects[i].midX,y:plot.maxY-CGFloat(value)*dy)
                        if connected { line.addLine(to:point) } else { line.move(to:point) }
                        if mark == .points || !connected && (i+1==bars.count || bars[i+1].mean==nil) {
                            points.addEllipse(in:CGRect(x:point.x-2.5,y:point.y-2.5,width:5,height:5))
                        }
                        connected = true
                    }
                    if mark == .line {
                        ctx.stroke(line,with:.color(Color.previewCanvas.opacity(0.88)),lineWidth:3.5)
                        ctx.stroke(line,with:.color(weeklyMeanInk),lineWidth:1.5)
                    }
                    ctx.stroke(points,with:.color(.previewCanvas),lineWidth:2)
                    ctx.fill(points,with:.color(weeklyMeanInk))
                }
                if data.dailyLabels || data.period == 3 {
                    for (i,bin) in bars.enumerated() where bin.amount.total > 0 {
                        let value = bin.amount.total
                        let text = bin.amount.complete ? short(value) : shortLowerBound(value)
                        let label = ctx.resolve(plotText(text, color:.primary, bold:value == comparable?.amount.total && bin.fullInterval && bin.interval.upperBound<=data.completedThrough))
                        let size = label.measure(in: CGSize(width: 300,height: 40))
                        guard i == anchor || (step >= 58 && size.width + 12 < step) else { continue }
                        let x = min(layout.rects[i].midX, layout.size.width - size.width/2 - 2)
                        let y = plot.maxY - CGFloat(value)*dy - 12
                        if i != anchor,let mean=data.comparisonAverage,
                           abs(y - (plot.maxY-CGFloat(mean)*dy)) < 10 {continue}
                        let mask = CGRect(x:x-size.width/2-2, y:y-size.height/2, width:size.width+4,height:size.height)
                        ctx.fill(Path(roundedRect:mask,cornerRadius:3),with:.color(.previewCanvas))
                        ctx.draw(label,at:CGPoint(x:x,y:y))
                    }
                }
            }
        }
        .id(data.period)
    }
}
