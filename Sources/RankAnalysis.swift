import SwiftUI

struct PreviewAnalysis: View {
    let model: Model
    let rows: [Event]
    let isProject: Bool
    let range: PeriodRange
    let ranks: RankData
    var comparison:PeriodComparison? = nil
    var attribution: UsageAttribution? = nil
    var display: RankingDisplay { isProject ? model.ui.projectRanking : model.ui.modelRanking }
    @Environment(\.showsUsageCosts) private var showsCosts
    @State private var width:CGFloat = 724
    private var narrow:Bool {width < 860}
    private var costsVisible:Bool {showsCosts && !model.privacy}
    private var kind: RankKind { isProject ? .project : .model }
    private var list: RankList { isProject ? ranks.projects : ranks.models }
    private var selected: String? { kind.selection(model.ui) }
    private var heading: String {
        selected.map { kind.name($0, model: model) } ?? L("全部"+kind.title,"All "+kind.title.lowercased()+"s")
    }
    private var denominator: Int { list.denominator }

    var body: some View {
        VStack(alignment: .leading, spacing: ToukenLayout.section) {
            Divider()
            if let attribution, !display.inspection.table {
                AttributionChart(model: model, data: attribution, isProject: isProject,
                                 comparison: comparison, net: ranks.net, compact: narrow) {
                    tools
                    detailsButton
                }
            } else {
                table
                if ranks.totals.count > 0 {
                    selectionHeader
                    HStack(alignment: .top, spacing: 19) {
                        RankCard(model: model, list: isProject ? ranks.models : ranks.projects,
                                 kind: isProject ? .model : .project, net: ranks.net)
                        Divider()
                        RankCard(model: model, list: ranks.sources, kind: .tool, net: ranks.net)
                    }.fixedSize(horizontal:false,vertical:true)
                } else if selected != nil && !list.groups.isEmpty {
                    Text(L("所选"+kind.title,"The selected "+kind.title.lowercased())+L("在此时段没有记录。点按其他行切换筛选。"," has no records here. Select another row to change the filter.")).foregroundStyle(Color.previewDetail)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var selectionHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                selectionSummary.fixedSize()
                Spacer(minLength: 4)
                selectionActions
            }
            VStack(alignment: .leading, spacing: ToukenLayout.related) {
                selectionSummary
                selectionActions
            }
        }
        .padding(.horizontal, 4)
    }

    private var selectionSummary: some View {
        VStack(alignment: .leading, spacing: ToukenLayout.tight) {
            Text(heading).font(ToukenType.section)
                .lineLimit(1).truncationMode(.middle).help(heading)
            let info = selected.map { kind.explanation($0) } ?? ""
            Text(L("\(ranks.totals.count.formatted()) 条记录 · ","\(AppLanguage.count(ranks.totals.count.formatted(),"record")) · ") + (info.isEmpty ? range.caption : info))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            if let selected, let row=list.groups.first(where:{$0.id==selected}), !row.clients.isEmpty {
                Text(row.clients.sorted().map {clients[$0]}.joined(separator:" · "))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
        }
    }

    private var selectionActions: some View {
        HStack(spacing: 16) {
            if selected != nil {
                Button(L("在概览查看","Show in Overview")) { model.openUsage(.overview) }
                    .buttonStyle(.link)
            }
            detailLink(L("全部记录","All Records")) { model.openUsage(.activity) }
                .accessibilityIdentifier("ranking.activity")
            if let selected, kind.canOpenSessions(selected) {
                detailLink(L("查看会话","View Session")) { kind.openSessions(selected,model:model) }
                    .help(L("查看所选项目的会话，保留当前时段和其他筛选条件","Show sessions for this project with the current dates and filters"))
                    .accessibilityIdentifier("ranking.sessions")
            }
        }.fixedSize()
    }

    private func detailLink(_ title:String,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.right").font(ToukenType.detail).accessibilityHidden(true)
            }
        }.buttonStyle(.plain).foregroundStyle(model.ui.linkTint)
    }

    private var recordsWidth: CGFloat { narrow ? 76 : 88 }

    private var detailsButton: some View {
        Button(display.inspection.table ? L("图表","Chart") : L("精确明细","Details")) {
            display.inspection.table.toggle()
        }
        .buttonStyle(PreviewAction()).fixedSize()
        .accessibilityIdentifier("ranking.details")
    }

    @ViewBuilder private var tools: some View {
        if isProject || list.groups.contains(where: { $0.clients.contains(where: TurnPermission.supports) }) {
            if narrow {
                Menu {
                    inspections
                } label: {
                    HStack(spacing: 5) {
                        Text(isProject ? L("检查项目","Project checks") : L("模型对比","Model tools"))
                        Image(systemName: "chevron.down").imageScale(.small)
                    }
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(PreviewAction())
                    .fixedSize().accessibilityIdentifier("ranking.inspections")
            } else {
                inspections.buttonStyle(PreviewAction())
            }
        }
    }

    private func records(_ group: RankGroup) -> some View {
        let count=group.totals.count.formatted()
        let title = L("查看","View ")+kind.name(group.id,model:model)+L("的全部 \(count) 条记录"," · All "+AppLanguage.count(count,"record"))
        return Button {
            kind.openRecords(group.id, model: model)
        } label: {
            HStack(spacing: 4) {
                Text(group.totals.count.formatted()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.82)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold))
            }
            .font(ToukenType.action).foregroundStyle(model.ui.linkTint)
            .padding(.horizontal,5).frame(width:recordsWidth,height:34,alignment:.trailing)
        }
        .buttonStyle(PreviewHover()).help(title).accessibilityLabel(title)
    }

    // The sheets are presented by Overview so closing a menu cannot dismiss the inspection.
    @ViewBuilder private var inspections: some View {
        if isProject {
            Button(L("分支与提交…","Git Usage…")){model.ui.checkingGit=true}
                .controlSize(.small).fixedSize()
                .accessibilityIdentifier("git.show")
                .help(L("选择本机 Git 仓库，按分支和提交核对用量","Choose a local Git repository to review usage by branch and commit"))
            ExtensionButton(model:model)
            InstructionButton(model:model)
        } else {
            CohortButton(model:model)
        }
    }

    private var table: some View {
        @Bindable var display = self.display
        let order:UsageOrder = !costsVisible && display.order == .cost ? .total:display.order
        let expanded = display.expanded
        let subtitle = kind.caption(list, model: model, net: ranks.net, exact:true)
        let baseline = (isProject ? comparison?.baseline.projects : comparison?.baseline.models) ?? [:]
        let actual = order.resolved(list.groups,baseline:baseline,totals:\.totals,latest:\.latest)
        let sorted = actual.sorted(list.groups,baseline:baseline,totals:\.totals,latest:\.latest)
        let shown = expanded ? sorted : list.preview(limit:6,selected:selected,ordered:sorted)
        let breakdown = !narrow || display.showsBreakdown
        let costs:CostPlacement = !costsVisible || !list.groups.contains(where:{$0.totals.cost != nil})
            ? .hidden:breakdown && width<980 ? .stacked:.inline
        let hasWrites = list.groups.contains { $0.totals.written.value > 0 || $0.totals.written.known < $0.totals.count }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                let ranking=list.complete
                let title=L((selected != nil ? "全部":"") + kind.title + (ranking ? "排行":"明细"),
                            kind.title + (ranking ? " rankings":" details") + (selected == nil ? "":" · All"))
                let header=Text(title).font(ToukenType.section)
                    .fixedSize().accessibilityAddTraits(.isHeader)
                let scope=Text(subtitle).font(ToukenType.body).foregroundStyle(Color.previewDetail)
                    .monospacedDigit().truncationMode(.middle)
                    .help(subtitle + " · " + UsageBasis.title(ranks.net))
                    .accessibilityLabel(subtitle + L("，",", ") + UsageBasis.title(ranks.net))
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.firstTextBaseline) {header;scope}.fixedSize()
                    VStack(alignment:.leading,spacing:3) {header;scope.lineLimit(2)}
                }
                Spacer()
                tools
                if narrow && !shown.isEmpty {
                    Toggle(L("用量构成","Breakdown"),isOn:$display.showsBreakdown)
                        .toggleStyle(.button).controlSize(.small).fixedSize()
                        .help(L("展开或收起输入、缓存读取和输出列。按缓存读取排序时始终显示该列。","Show or hide input, cache reads and output. Cache reads stay visible when sorted by that column."))
                        .accessibilityIdentifier("ranking.breakdown")
                }
                UsageSortPicker(order:Binding(get:{order},set:{display.order=$0}))
                    .environment(\.showsUsageCosts,costsVisible)
                if attribution != nil { detailsButton }
            }
            if actual != order && !shown.isEmpty {
                Text(order.fallback(singular:kind.title)).font(ToukenType.body).foregroundStyle(Color.previewDetail).padding(.top, 8)
            }
            if shown.isEmpty {
                Text(model.ui.filter.active ? L("没有符合条件的记录，请调整筛选条件。","No matching records. Try different filters.") : L("此时段没有记录，试试其他时段。","No records here. Try a different date range."))
                    .foregroundStyle(Color.previewDetail).frame(maxWidth: .infinity, minHeight: 100)
            } else {
                HStack(spacing: 4) {
                    RankColumns(model: model, item: nil, kind: kind, dates: ranks.dates, period: ranks.period,
                                denominator: denominator, net: ranks.net, narrow: narrow,breakdown:breakdown,hasWrites:hasWrites,costs:costs,order:actual,baseline:nil)
                    Text(L("记录","Records")).font(ToukenType.body).foregroundStyle(Color.previewDetail)
                        .padding(.trailing,5).frame(width:recordsWidth,alignment:.trailing)
                }.padding(.top, 10)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { group in
                        Divider()
                        let active = group.id == selected
                        if !expanded && shown.count>6 && group.id==shown.last?.id,
                           let index=sorted.firstIndex(where:{$0.id==group.id}) {
                            Text(L("已选 · 第 \(index+1) 项，共 \(sorted.count) 项","Selected · \(index+1) of \(sorted.count)"))
                                .font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail).padding(.top,6)
                        }
                        HStack(spacing: 4) {
                            RankColumns(model: model, item: group, kind: kind, dates: ranks.dates, period: ranks.period,
                                        denominator: denominator, net: ranks.net, narrow: narrow,breakdown:breakdown,hasWrites:hasWrites,costs:costs,order:actual,baseline:baseline[group.id])
                            .background(active ? model.ui.chartTint.opacity(0.08):Color.clear,in:PreviewContour.row)
                            .rankActions(kind:kind,key:group.id,model:model,
                                         amount:group.totals.amount.known == 0 ? nil : group.totals.amount.value,
                                         lower:group.totals.amount.known < group.totals.count)
                            records(group)
                        }
                    }
                }
                if list.groups.count > 6 {
                    Divider()
                    Button {
                        display.expanded.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Text(expanded ? L("收起","Collapse") : L("查看全部 \(list.groups.count) 项","Show All (\(list.groups.count))"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(ToukenType.detail)
                        }
                    }
                    .buttonStyle(.plain).foregroundStyle(model.ui.linkTint)
                    .accessibilityIdentifier("ranking.expand")
                    .frame(maxWidth: .infinity).padding(.top, 12)
                }
            }
        }
        .padding(.bottom,16).overlay(alignment:.bottom){Divider()}
    }
}

private enum CostPlacement {case hidden,stacked,inline}

private struct RankColumns: View {
    let model: Model
    let item: RankGroup?
    let kind: RankKind
    let dates: [Date]
    let period: Int
    let denominator: Int
    let net: Bool
    let narrow: Bool
    let breakdown: Bool
    let hasWrites: Bool
    let costs:CostPlacement
    let order:UsageOrder,baseline:UsageSum?
    private var active: Bool { item.map { kind.selection(model.ui) == $0.id } ?? false }
    private var cacheWidth:CGFloat {AppLanguage.isChinese ? (narrow ? 64:72):86}
    private var label: String {
        guard let item else { return kind == .project ? L("项目","Project") : L("模型 / 工具","Model / Tool") }
        return kind.name(item.id, model: model)
    }
    private var note: String {
        guard let item else { return "" }
        if kind == .project { return RankKind.modelNames(item.models,model:model) }
        return item.clients.sorted().map { clients[$0] }.joined(separator: " · ")
    }

    var body: some View {
        let t = item?.totals
        let secondary = order != .total && order != .cache && order != .cost
        HStack(spacing: narrow ? 5 : 7) {
            identity.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Group {
                if let item {
                    if item.totals.complete && !item.totals.hasArchiveTime && item.spark.count < 3 {
                        let unit = period == 0 ? L("小时","hour") : period == 3 ? L("个时段","period") : L("天","day")
                        Text(item.spark.isEmpty ? "—" : L("仅 "+String(item.spark.count)+" "+unit,AppLanguage.count(String(item.spark.count),unit)))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .help(L("有记录的时段太少，暂不显示趋势。","Not enough active periods to show a trend."))
                    } else if item.totals.complete && !item.totals.hasArchiveTime {
                        RankSparkline(dates: dates, values: item.spark, tint: model.ui.chartTint, range: model.ui.report?.period ?? model.periodRange)
                            .frame(height: 30)
                    } else {
                        Text("—").help(L("缺少用量或原始时间，无法比较趋势","Usage or original timestamps are missing."))
                    }
                } else {
                    Text(L("趋势","Trend"))
                }
            }.frame(width: narrow ? 60 : 92)
            if breakdown {
                VStack(alignment:.trailing, spacing:2) {
                    if let t {
                        Text(t.inputWithWrite.formatted(count:t.count,condensed:true))
                        if hasWrites {
                            Text(L("写入 ","Writes ")+t.written.formatted(count:t.count,condensed:true))
                                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                    } else {
                        Text(PreviewPart.input.title)
                        Text(L(RankTotals.inputQualifier,"Excl. reads")).font(ToukenType.detail)
                    }
                }.frame(width:narrow ? 76:86,alignment:.trailing)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(inputDetail)
                    .help(inputDetail)
            }
            if breakdown {part(t?.output, title: L("输出","Output"))}
            if breakdown || order == .cache {
                VStack(alignment:.trailing, spacing:2) {
                    if let t { part(t.read, title:L("缓存读取","Cache reads")) }
                    else { sortButton(.cache).frame(width: cacheWidth,alignment:.trailing) }
                    if t == nil && net {Text(L("不计入","Excluded")).font(ToukenType.detail)}
                }.foregroundStyle(net || item == nil ? Color.previewDetail : Color.primary)
            }
            if denominator > 0 {
                Text(t.map { usagePercent($0.amount.value, denominator) } ?? L("占比","Share"))
                    .frame(width: narrow ? 63 : 80, alignment: .trailing)
                    .accessibilityLabel(t.map { L("用量占比 ","Usage share: ")+usagePercent($0.amount.value,denominator) } ?? L("用量占比","Usage share"))
            }
            VStack(alignment:.trailing,spacing:costs == .stacked ? 0:3) {
                let layout = costs == .inline ? AnyLayout(HStackLayout(spacing:7)):AnyLayout(VStackLayout(alignment:.trailing,spacing:0))
                layout {
                    if let t {
                        Button {if let item {kind.openRecords(item.id,model:model)}} label:{
                            Text(t.amount.formatted(count:t.count)).minimumScaleFactor(0.85)
                        }.buttonStyle(PreviewHover())
                            .help(UsageBasis.title(net)+" · "+t.amount.detail(count:t.count))
                            .accessibilityLabel(UsageBasis.title(net)+L("，",", ")+t.amount.detail(count:t.count))
                    } else { sortButton(.total) }
                    if costs != .hidden {costLabel}
                }
                if secondary {
                    Text(item.map{order.display($0.totals,$0.latest,baseline)} ?? order.localizedTitle+" ↓")
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail).help(order.note)
                }
            }
            .frame(width:(narrow ? 108:132)+(costs == .inline ? 100:0), alignment: .trailing)
            .fontWeight(.semibold)
        }
        .font(ToukenType.body).monospacedDigit().lineLimit(1)
        .foregroundStyle(item == nil ? Color.previewDetail : Color.primary)
        .padding(.horizontal, 6).frame(height: item == nil ? (costs == .stacked ? (secondary ? 63:47):41) : 57)
    }

    @ViewBuilder private var costLabel:some View {
        if let item {InlineCost(cost:item.totals.cost)}
        else {sortButton(.cost).accessibilityIdentifier("ranking.cost")}
    }

    private func sortButton(_ choice: UsageOrder) -> some View {
        Button {
            let display = kind == .project ? model.ui.projectRanking : model.ui.modelRanking
            display.order = choice
        } label: {
            HStack(spacing: 2) {
                Text(choice == .cost ? L("API 估价","Est. API cost"):choice.localizedTitle).minimumScaleFactor(0.88)
                if order == choice {
                    Image(systemName: "arrow.down").font(.system(size:10,weight:.semibold))
                }
            }
            .frame(height: 22)
            .foregroundStyle(order == choice ? model.ui.linkTint : Color.previewDetail)
        }
        .buttonStyle(PreviewHover()).help(choice.note)
        .accessibilityLabel(choice.note).accessibilityAddTraits(order == choice ? .isSelected : [])
    }

    private var inputDetail:String {
        guard let t = item?.totals else {return RankTotals.inputHelp}
        return RankTotals.inputTitle+" · "+t.inputWithWrite.detail(count:t.count)
            + L("\n非缓存输入 ","\nUncached input ")+t.input.detail(count:t.count)+L(" · 缓存写入 "," · Cache writes ")+t.written.detail(count:t.count)
    }

    private var identity: some View {
        return HStack(spacing: 7) {
            if let item {
                Button {kind.toggle(item.id,model:model)} label:{
                    Image(systemName:active ? "checkmark.circle.fill":"line.3.horizontal.decrease.circle")
                        .font(.system(size:14)).frame(width:22,height:32)
                        .foregroundStyle(active ? model.ui.chartTint:Color.previewDetail)
                }.buttonStyle(PreviewHover()).accessibilityAddTraits(active ? .isSelected:[])
                    .accessibilityLabel((active ? L("取消筛选","Clear filter"):kind.filterTitle)+" · "+label)
                    .help(active ? L("取消筛选","Clear filter"):kind.filterTitle)
            } else {
                Image(systemName:"line.3.horizontal.decrease.circle").frame(width:22)
            }
            if let item {
                let detail=[label,note,kind.explanation(item.id)].filter{!$0.isEmpty}.joined(separator:" · ")
                if kind.canInspect(item.id,in:model.ui) {
                    Button {kind.inspect(item.id,model:model)} label:{identityText}
                        .buttonStyle(PreviewHover()).help(detail)
                } else {
                    identityText.help(detail).accessibilityAddTraits(.isSelected)
                }
                if kind == .model && RankKind.isUnspecified(item.id) { ModelNameInfo() }
            } else {identityText}
        }
    }

    private var identityText:some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).truncationMode(.middle).fontWeight(.medium)
            if let item {
                ViewThatFits(in:.horizontal) {
                    Text(note).fixedSize()
                    if kind == .model && item.clients.count>1 {
                        Text(L("\(item.clients.count) 个工具",AppLanguage.count(String(item.clients.count),"tool")))
                    } else {
                        Text(note).truncationMode(.middle)
                    }
                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    .accessibilityLabel(note)
            }
        }
    }

    private func part(_ part: RankPart?, title: String) -> some View {
        let n = item?.totals.count ?? 0
        return Text(part?.formatted(count: n, condensed: true) ?? title)
            .frame(width: title == L("缓存读取","Cache reads") ? cacheWidth:(narrow ? 57:72), alignment: .trailing)
            .help(part.map { title + " · " + $0.detail(count: n) } ?? title)
            .accessibilityLabel(part.map { title + " · " + $0.detail(count: n) } ?? title)
    }
}

private struct RankSparkline: View {
    let dates: [Date]
    let values: [Int: Int]
    let tint: Color
    let range:PeriodRange
    @State private var hovered: Int?

    private var hint: String {
        guard let hovered, dates.indices.contains(hovered) else { return L("移到趋势线上查看精确用量","Hover over the trend line for exact usage") }
        let first=dates[hovered]
        let end=hovered+1<dates.count ? dates[hovered+1] : range.endExclusive
        let time:String
        switch range.trendUnit {
        case .hour: time=localText(first,"M/d HH:mm Z")
        case .day: time=usageDate(first,"yMd")
        default: time=usageDate(first,"yMd")+" – "+usageDate(end.addingTimeInterval(-1),"yMd")
        }
        return time + " · " + (values[hovered].map { AppLanguage.tokens($0) } ?? L("无记录","No records"))
    }
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let peak = max(1, values.values.max() ?? 0)
                let dx = (size.width - 6) / CGFloat(max(1, dates.count - 1))
                // Sparse histories have gaps, not zeroes. Individual bars mark
                // measured intervals without joining across missing samples.
                let sparse = values.count != dates.count
                var path = Path(), previous: CGPoint?
                for i in dates.indices {
                    guard let v = values[i] else { previous = nil; continue }
                    let p = CGPoint(x: 3 + CGFloat(i) * dx, y: size.height - 3 - CGFloat(v) / CGFloat(peak) * (size.height - 6))
                    if sparse {
                        let width=max(1,min(5,dx*0.65))
                        let rect=CGRect(x:p.x-width/2,y:p.y,width:width,height:max(1,size.height-2-p.y))
                        context.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(tint.opacity(hovered==i ? 1:0.76)))
                        continue
                    }
                    if let previous {
                        let x = (p.x + previous.x) / 2
                        path.addCurve(to: p, control1: CGPoint(x: x, y: previous.y), control2: CGPoint(x: x, y: p.y))
                    } else { path.move(to: p) }
                    if hovered == i || values[i + 1] == nil {
                        let dot: CGFloat = hovered == i ? 3 : 2
                        context.fill(Path(ellipseIn: CGRect(x: p.x - dot, y: p.y - dot, width: 2 * dot, height: 2 * dot)), with: .color(tint))
                    }
                    previous = p
                }
                context.stroke(path, with: .color(tint), lineWidth: 1.5)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    let progress = max(0, min(1, (p.x - 3) / max(1, geo.size.width - 6)))
                    hovered = Int((progress * CGFloat(max(0, dates.count - 1))).rounded())
                } else { hovered = nil }
            }.help(hint)
        }
    }
}
