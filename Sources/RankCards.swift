import AppKit
import SwiftUI

enum RankKind {
    case project, model, tool

    var title: String {
        switch self {
        case .project: return L("项目","Project")
        case .model: return L("模型","Model")
        case .tool: return L("工具","Tool")
        }
    }
    var usageTitle:String { L(title+"用量","Usage by "+title.lowercased()) }
    var filterTitle:String { L("按"+title+"筛选","Filter by "+title.lowercased()) }
    var page: PreviewPage { self == .project ? .project : .model }

    func name(_ id: String, model: Model) -> String {
        switch self {
        case .project:
            let name=model.name(id)
            // Older rows without a display name use one provider's name as
            // a prefix. It can be wrong after filtering a shared project.
            guard model.ui.page == .overview, !model.privacy,
                  clients.contains(where:{name == $0+" · "+id.suffix(5)}) else {return name}
            return L("项目 ","Project ")+id.suffix(5)
        case .model: return Self.modelLabel(id)
        case .tool:
            guard let i = Int(id), clients.indices.contains(i) else { return L("未知工具","Unknown tool") }
            return clients[i]
        }
    }

    static func isUnspecified(_ id:String) -> Bool { id.isEmpty || id == "—" }
    static var unspecifiedLabel:String { L("未注明模型","Model not specified") }
    static var unspecifiedDetail:String {
        L("记录中没有模型名称，无法确定使用了哪个模型。可计算的用量已计入总量。","The records don’t specify which model was used. All measurable usage is included in your total.")
    }

    static func modelLabel(_ id:String) -> String {
        isUnspecified(id) ? unspecifiedLabel : id
    }

    static func modelSearchLabels(_ id:String) -> [String] {
        if isUnspecified(id) {return ["Unknown model","模型未知","未知模型","未注明模型","Model not specified"]}
        return [id]
    }

    static func modelNames(_ models:Set<String>, model:Model) -> String {
        let sorted = models.sorted { a,b in
            if isUnspecified(a) != isUnspecified(b) {return !isUnspecified(a)}
            return a < b
        }
        let names = sorted.prefix(2).map { RankKind.model.name($0,model:model) }
        return names.joined(separator:L("、",", ")) + (sorted.count > 2 ? L(" 等"," and more") : "")
    }

    func selection(_ ui: PreviewUI) -> String? {
        switch self {
        case .project: return ui.filter.project
        case .model: return ui.filter.model
        case .tool: return ui.filter.client.map(String.init)
        }
    }

    func canInspect(_ id:String, in ui:PreviewUI) -> Bool {
        self != .tool && (ui.page != page || selection(ui) != id)
    }

    func toggle(_ id: String, model: Model) {
        switch self {
        case .project: model.selectProject(id)
        case .model: model.selectModel(id)
        case .tool: if let i = Int(id) { model.selectTool(i) }
        }
    }

    func explanation(_ id: String) -> String {
        if self != .model { return "" }
        if Self.isUnspecified(id) { return Self.unspecifiedDetail }
        return L("模型名称来自本机记录","Model name from local records")
    }

    @ViewBuilder func icon(_ item: RankGroup) -> some View {
        if self == .model, item.clients.count == 1, let client = item.clients.first, clients.indices.contains(client) {
            ToolMark(client:client,size:ToolSize.compact.rawValue)
        } else {
            icon(item.id)
        }
    }

    func openRecords(_ id: String, model: Model) {
        switch self {
        case .project: model.openUsage(.activity, project: id)
        case .model: model.openUsage(.activity, engine: id)
        case .tool: break // Tool rows filter the current scope in place.
        }
    }

    func canOpenSessions(_ id: String) -> Bool {
        self == .project && !id.isEmpty && id != "-"
    }

    func openSessions(_ id: String, model: Model) {
        guard canOpenSessions(id) else {return}
        model.openUsage(.sessions,project:id)
    }

    func inspect(_ id:String, model:Model) {
        switch self {
        case .project:model.openUsage(.project,project:id)
        case .model:model.openUsage(.model,engine:id)
        case .tool:toggle(id,model:model)
        }
    }

    @ViewBuilder func icon(_ id: String) -> some View {
        if self == .tool, let i = Int(id), clients.indices.contains(i) {
            ToolMark(client: i, size: ToolSize.row.rawValue)
        } else {
            Image(systemName: self == .project ? "folder" : "cube")
                .font(.system(size: 14)).frame(width: 17).foregroundStyle(Color.previewDetail)
        }
    }

    // The comparison list ignores its own filter. Name the wider scope when
    // the selected row and the list do not have the same denominator.
    func scope(_ list: RankList, model: Model) -> String {
        let count = L(list.groups.count.formatted()+" 个"+title,AppLanguage.count(list.groups.count.formatted(),title.lowercased()))
        let f=model.ui.filter
        if self == .tool {return count}
        let other = self == .project ? f.model.map(Self.modelLabel) : f.project.map(model.name)
        return [f.client.map { clients[$0] }, other, count].compactMap { $0 }.joined(separator:" · ")
    }

    func caption(_ list: RankList, model: Model, net: Bool, exact:Bool = false) -> String {
        let prefix = scope(list,model:model)
        guard list.count>0 else {return L("暂无记录","No records")}
        let value = list.amount.formatted(count:list.count,condensed:!exact)
        let coverage = list.complete ? "" : L(" · \(list.amount.known.formatted())/\(list.count.formatted()) 条可计算"," · \(list.amount.known.formatted()) of \(list.count.formatted()) usable")
        let total = list.amount.known>0 ? value + " " + AppLanguage.tokenUnit(list.amount.value) : (net ? L("缺少缓存读取量","Missing cache read count") : L("用量未知","Usage unknown"))
        if model.sourceIncomplete {
            return prefix + L(" · 仅已记录的用量 "," · Recorded usage only: ") + total + coverage
        }
        let separator = list.groups.count > 1 && list.amount.known > 0 ? L("合计 "," · ") : " · "
        return prefix + separator + total + coverage
    }
}

struct ModelNameInfo: View {
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 13))
                .foregroundStyle(Color.previewDetail)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(PreviewHover())
        .help(RankKind.unspecifiedDetail)
        .accessibilityLabel(RankKind.unspecifiedLabel)
        .accessibilityHint(RankKind.unspecifiedDetail)
        .accessibilityIdentifier("model.unspecified.info")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(RankKind.unspecifiedLabel).font(ToukenType.action)
                Text(RankKind.unspecifiedDetail).font(ToukenType.body).fixedSize(horizontal: false, vertical: true)
            }.lineLimit(nil).frame(width: 248, alignment: .leading).padding(14)
        }
    }
}

struct PreviewRankings: View {
    let model: Model
    let projects: [Event]
    let models: [Event]
    let ranks: RankData

    var showProjects=true
    var showModels=true
    @State private var width:CGFloat=720
    var body: some View {
        HStack(alignment:.top,spacing:OverviewSpace.gutter(width)) {
            if showProjects {RankCard(model:model,list:ranks.projects,kind:.project,net:ranks.net)}
            if showProjects && showModels {Divider().frame(width:1)}
            if showModels {
                RankCard(model:model,list:ranks.models,kind:.model,net:ranks.net)
                    .frame(width:showProjects ? OverviewSpace.right(width):nil)
            }
        }.onGeometryChange(for:CGFloat.self){$0.size.width} action:{width=$0}
    }
}

struct ProjectSources {
    let full:String
    let compact:String
    init(_ group:RankGroup,kind:RankKind) {
        let names=kind == .project ? group.clients.sorted().map{clients[$0]} : []
        full=names.joined(separator:L("、",", "))
        compact=names.count > 1 ? names[0]+" +"+String(names.count-1) : full
    }
}

// Size the rows together so totals align and every inline bar is readable.
struct RankBarColumns {
    static let gap: CGFloat = 6
    static let noteGap: CGFloat = 4
    static let minimumBar: CGFloat = 72
    static let titleFont = NSFont.monospacedDigitSystemFont(ofSize:13.5,weight:.medium)
    static let noteFont = NSFont.systemFont(ofSize:11)
    static let amountFont = NSFont.monospacedDigitSystemFont(ofSize:13.5,weight:.semibold)
    static let shareFont = NSFont.monospacedDigitSystemFont(ofSize:12.5,weight:.regular)

    struct Row: Identifiable {
        let item: RankGroup
        let name: String
        let sources: ProjectSources
        let amount: String
        let share: String?
        var id: String { item.id }

        init(_ item:RankGroup,kind:RankKind,model:Model,denominator:Int) {
            self.item=item
            name=kind.name(item.id,model:model)
            sources=ProjectSources(item,kind:kind)
            let totals=item.totals
            amount=totals.amount.formatted(count:totals.count,condensed:true)
            share=denominator > 0 ? usagePercent(totals.amount.value,denominator):nil
        }
    }

    let rows: [Row]
    let titleWidth, amountWidth, shareWidth, priceWidth: CGFloat

    init(_ groups:[RankGroup],kind:RankKind,model:Model,denominator:Int) {
        rows = groups.map { Row($0,kind:kind,model:model,denominator:denominator) }
        func width(_ value:String,_ font:NSFont) -> CGFloat {
            ceil((value as NSString).size(withAttributes:[.font:font]).width) + 1
        }
        titleWidth = 21 + (rows.map { row in
            let extra: CGFloat = kind == .model && RankKind.isUnspecified(row.item.id) ? 24 : 0
            return width(row.name,Self.titleFont) + extra + (row.sources.full.isEmpty ? 0 : Self.noteGap+width("· "+row.sources.full,Self.noteFont))
        }.max() ?? 0)
        let priceFont=NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium)
        priceWidth=rows.compactMap{$0.item.totals.cost?.inlinePrice}.map{width($0,priceFont)}.max() ?? 0
        amountWidth = rows.map { width($0.amount,Self.amountFont) }.max() ?? 0
        shareWidth = rows.compactMap(\.share).map { width($0,Self.shareFont) }.max() ?? 0
    }

    var inlineWidth: CGFloat {
        titleWidth + amountWidth + shareWidth + 3 * Self.gap + Self.minimumBar
    }

    func inlineBar(in width:CGFloat) -> Bool {
        shareWidth > 0 && width >= inlineWidth
    }

    func titleSpace(in width:CGFloat) -> CGFloat? {
        guard shareWidth > 0 else {return nil} // Leave room for the row's coverage note.
        return inlineBar(in:width) ? titleWidth : max(0,width - amountWidth - shareWidth - 2 * Self.gap)
    }

    func sources(_ row:Row,in width:CGFloat)->String {
        let space=(titleSpace(in:width) ?? width-amountWidth-Self.gap)-21
        let label=row.name as NSString
        let full=("· "+row.sources.full) as NSString
        let needed=ceil(label.size(withAttributes:[.font:Self.titleFont]).width)
            + ceil(full.size(withAttributes:[.font:Self.noteFont]).width)+Self.noteGap+2
        return needed<=space ? row.sources.full:row.sources.compact
    }
}

struct RankCard: View {
    let model: Model
    let list: RankList
    let kind: RankKind
    let net: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.showsUsageCosts) private var showsCosts
    @State private var expanded = false
    @State private var projectRing = false
    private var selected: String? { kind.selection(model.ui) }
    private var denominator: Int { list.denominator }
    private var ring: Bool {
        kind != .tool && (kind == .model ? model.ui.ring : projectRing) && list.groups.count > 1 && denominator > 0
    }
    private var otherCount: Int { max(0, list.groups.count - 4) }
    private var graphTitle: String { kind.usageTitle }
    private var motion:Animation? { model.ui.reduce || reduceMotion ? nil:.easeOut(duration:0.22) }
    private var subtitle:String {kind.caption(list,model:model,net:net)}
    private var needsScope:Bool {selected != nil || (model.ui.page != .overview && (!list.complete || model.sourceIncomplete))}

    private var header: some View {
        HStack(spacing:6) {
            Text(graphTitle).font(ToukenType.section)
                .fixedSize().accessibilityAddTraits(.isHeader)
                .help(subtitle+" · "+UsageBasis.title(net)+" · "+list.amount.detail(count:list.count))
                .accessibilityLabel(graphTitle+L("，",", ")+subtitle+L("，",", ")+UsageBasis.title(net))
            if otherCount>0 && !needsScope {
                let count=list.groups.count.formatted()
                ViewThatFits(in:.horizontal) {
                    if kind != .tool && denominator>0 && !ring {
                        Text(L("前 4 项，共 \(count) 项","Top 4 of \(count)")).fixedSize()
                    }
                    Text(L("\(count) 项",AppLanguage.count(count,"item"))).fixedSize()
                    Color.clear.frame(width:0,height:0)
                }.font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail)
            }
            Spacer(minLength:0)
            if kind != .tool {
                if list.groups.count>1 {
                    Button {
                        withAnimation(motion) {
                            if kind == .model {model.ui.ring.toggle()} else {projectRing.toggle()}
                        }
                    } label: {
                        Image(systemName:ring ? "chart.bar.xaxis":"chart.pie")
                            .font(.system(size:15)).foregroundStyle(Color.previewDetail).frame(width:29,height:28)
                    }
                    .buttonStyle(PreviewHover())
                    .disabled(denominator==0)
                    .help(denominator > 0 ? (ring ? L("切换为条形图","Switch to Bar Chart"):L("切换为环形图","Switch to Donut Chart")) : !list.complete && list.count > 0 ? L("缺少缓存读取量，切换到「含缓存读取」可查看占比。","Cache reads are missing. Switch to Include cache reads to see usage shares.") : L("暂无用量，无法绘制环形图","No usage to plot"))
                    .accessibilityLabel(graphTitle+(ring ? L("，切换为条形图",", switch to bar chart"):L("，切换为环形图",", switch to donut chart")))
                    .accessibilityIdentifier(kind == .model ? "model-view":"project-view")
                    Divider().frame(height:14)
                }
                Button { model.openUsage(kind.page) } label: {
                    HStack(spacing:4) {
                        Text(kind.page.localizedTitle)
                        Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold))
                    }.padding(.horizontal,4).frame(height:28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(model.ui.linkTint)
                .font(ToukenType.action).fixedSize()
                .accessibilityLabel(kind.page.localizedTitle).help(kind.page.localizedTitle)
                .accessibilityIdentifier(kind == .project ? "ranking.projects":"ranking.models")
            }
        }.frame(height:28)
    }

    var body: some View {
        let groups=ring && kind == .model ? list.modelDonutGroups(selected:selected) : list.preview(limit:expanded && kind == .tool ? list.groups.count:4,selected:selected)
        let single=kind != .tool && model.ui.page == .overview && list.groups.count==1 && list.complete
        let pinned=groups.count>4 && !(kind == .tool && expanded) ? groups.last:nil
        let top=pinned == nil ? groups:Array(groups.prefix(4))
        VStack(alignment:.leading,spacing:0) {
            if single,let group=top.first {
                header
                singleItem(group)
            } else {
                header
                if needsScope {
                    Text(model.ui.page == .overview ? kind.scope(list,model:model) : subtitle).font(ToukenType.detail).foregroundStyle(Color.previewDetail).lineLimit(1)
                        .truncationMode(.middle).help(subtitle).frame(height:18)
                }
                if groups.isEmpty {
                    Text(model.ui.filter.active ? L("没有符合筛选条件的记录","No matching records"):L("此时段无记录","No records for this period"))
                        .frame(maxWidth:.infinity,minHeight:92).foregroundStyle(Color.previewDetail)
                } else if ring {
                    RankDonut(model:model,kind:kind,groups:top,remaining:otherCount,total:denominator)
                        .transition(.opacity)
                } else {
                    let columns = RankBarColumns(top,kind:kind,model:model,denominator:denominator)
                    VStack(spacing:0) {
                        ForEach(columns.rows) { row in rankRow(row,columns:columns) }
                        if kind == .tool && otherCount > 0 && (expanded || list.groups.count>groups.count) {
                            let remaining=list.groups.count-groups.count
                            Button(expanded ? L("收起","Collapse"):L("显示其余 \(remaining) 个工具","More tools (\(remaining))")) {expanded.toggle()}
                                .buttonStyle(.link).padding(.horizontal,8)
                        }
                    }.padding(.top,needsScope ? 1:8)
                }
                if let pinned {
                    Divider()
                    let extra=RankBarColumns([pinned],kind:kind,model:model,denominator:denominator)
                    HStack(spacing:4) {
                        Text(L("已选","Selected")).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize()
                        if let row=extra.rows.first {rankRow(row,columns:extra)}
                    }
                }
            }
        }
        .frame(minWidth:0,maxWidth:.infinity,alignment:.topLeading)
    }

    // With no peers there is nothing to rank. Keep all actions, including
    // the exact amount, but spend no space on a full-width 100% bar.
    private func singleItem(_ item:RankGroup)->some View {
        let row=RankBarColumns.Row(item,kind:kind,model:model,denominator:denominator)
        let amount=item.totals.amount.value
        return HStack(spacing:6) {
            Button {kind.inspect(item.id,model:model)} label:{
                HStack(spacing:5) {
                    kind.icon(item)
                    VStack(alignment:.leading,spacing:2) {
                        Text(row.name).font(ToukenType.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if !row.sources.full.isEmpty {
                            Text(row.sources.full).font(ToukenType.detail).foregroundStyle(Color.previewDetail).lineLimit(1)
                        }
                    }
                    Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(Color.previewDetail)
                }.frame(maxWidth:.infinity,minHeight:38,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(PreviewHover())
                .help(row.name+" · "+kind.page.localizedTitle+" "+row.sources.full+" "+kind.explanation(item.id))
                .accessibilityLabel(row.name+" · "+kind.page.localizedTitle+" "+row.sources.full)
            if kind == .model && RankKind.isUnspecified(item.id) { ModelNameInfo() }
            Button(short(amount)) {kind.openRecords(item.id,model:model)}
                .font(ToukenType.body.weight(.semibold)).monospacedDigit().buttonStyle(PreviewHover()).fixedSize()
                .help(AppLanguage.tokens(amount)+" · "+PreviewPage.activity.localizedTitle)
                .accessibilityLabel(AppLanguage.tokens(amount)+" · "+PreviewPage.activity.localizedTitle)
            if showsCosts && !model.privacy,let cost=item.totals.cost {
                InlineCost(cost:cost).frame(maxWidth:92,alignment:.trailing)
            }
            rankFilter(item)
        }.frame(height:56,alignment:.top)
         .rankActions(kind:kind,key:item.id,model:model,amount:amount)
    }

    private func rankFilter(_ item:RankGroup)->some View {
        let active=selected==item.id
        let title=(active ? L("取消筛选","Clear filter"):kind.filterTitle)+" · "+kind.name(item.id,model:model)
        return Button {kind.toggle(item.id,model:model)} label:{
            Image(systemName:active ? "checkmark.circle.fill":"line.3.horizontal.decrease.circle")
                .font(.system(size:15)).foregroundStyle(active ? model.ui.chartTint:Color.previewDetail)
                .frame(width:25,height:30).contentShape(Rectangle())
        }.buttonStyle(PreviewHover()).help(title).accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected:[])
    }

    private func rankRow(_ row:RankBarColumns.Row,columns:RankBarColumns)->some View {
        let item=row.item
        let totals=item.totals
        let active=selected == item.id
        let name=row.name
        let fraction=list.barFraction(totals)
        let scaleNote = fraction != nil && row.share == nil ? L("条形长度按已记录用量对比，最长一项为基准","Bars compare recorded amounts against the largest measured amount") : ""
        let tooltip=[name,row.sources.full,UsageBasis.title(net),totals.amount.detail(count:totals.count),L("\(totals.count.formatted()) 条记录",AppLanguage.count(totals.count.formatted(),"record")),
                     row.share ?? scaleNote,kind.explanation(item.id)].filter{!$0.isEmpty}.joined(separator:" · ")
        let filterLabel=active ? L("取消筛选","Clear filter"):kind.filterTitle
        let height:CGFloat=40
        let cost=showsCosts && !model.privacy ? totals.cost:nil
        return HStack(spacing:3) {
            rankFilter(item)
            GeometryReader { geometry in
                    let width=geometry.size.width
                    // Reserve the same lane on every row. On narrow cards the estimate
                    // shares the bar's line, preserving model names and token shares.
                    let costWidth=columns.priceWidth
                    let reduced=width-costWidth-RankBarColumns.gap
                    let beside=cost != nil && (columns.titleSpace(in:reduced) ?? 0) >= columns.titleWidth
                    let mainWidth=beside ? reduced:width
                    let inline=(cost == nil || beside) && columns.inlineBar(in:mainWidth)
                    VStack(spacing:cost != nil && !beside ? 0:5) {
                        HStack(spacing:RankBarColumns.gap) {
                            HStack(spacing:2) {
                                Button {kind.inspect(item.id,model:model)} label:{
                                    HStack(spacing:RankBarColumns.noteGap) {
                                        kind.icon(item).accessibilityHidden(true)
                                        Text(row.name).font(Font(RankBarColumns.titleFont))
                                            .lineLimit(1).minimumScaleFactor(0.90)
                                            .truncationMode(kind == .model ? .tail : .middle)
                                        if !row.sources.full.isEmpty {
                                            Text("· "+columns.sources(row,in:mainWidth))
                                                .font(Font(RankBarColumns.noteFont)).foregroundStyle(Color.previewDetail)
                                                .fixedSize()
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }.buttonStyle(PreviewHover())
                                    .help((kind == .tool ? filterLabel : kind.page.localizedTitle)+" · "+tooltip)
                                    .accessibilityLabel(tooltip).accessibilityAddTraits(active ? .isSelected:[])
                                if kind == .model && RankKind.isUnspecified(item.id) { ModelNameInfo() }
                            }
                            .frame(width:columns.titleSpace(in:mainWidth),alignment:.leading)
                            .frame(maxWidth:row.share == nil ? .infinity : nil,alignment:.leading)
                            if inline,let fraction {bar(CGFloat(fraction))}
                            Button {
                                if kind == .tool {kind.toggle(item.id,model:model)}
                                else {kind.openRecords(item.id,model:model)}
                            } label: {
                                Text(row.amount).font(Font(RankBarColumns.amountFont)).lineLimit(1)
                                    .frame(width:columns.amountWidth,height:23,alignment:.trailing).contentShape(Rectangle())
                            }.buttonStyle(PreviewHover()).fixedSize()
                                .help((kind == .tool ? filterLabel:PreviewPage.activity.localizedTitle)+" · "+tooltip)
                                .accessibilityLabel((kind == .tool ? filterLabel:PreviewPage.activity.localizedTitle)+" · "+name+" · "+totals.amount.detail(count:totals.count))
                            if beside {
                                InlineCost(cost:cost).frame(width:costWidth,alignment:.leading)
                            }
                            if let share=row.share {
                                Text(share).font(Font(RankBarColumns.shareFont)).foregroundStyle(Color.previewDetail)
                                    .lineLimit(1).frame(width:columns.shareWidth,alignment:.trailing)
                            } else if totals.amount.known < totals.count {
                                Text(totals.amount.known==0 ? L("缺少用量明细","Missing usage details") : L("\(totals.amount.known)/\(totals.count) 条可计算","\(totals.amount.known) of \(totals.count) usable"))
                                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail).lineLimit(1)
                            }
                        }
                        if let cost,!beside {
                            HStack(spacing:RankBarColumns.gap) {
                                if let fraction {bar(CGFloat(fraction))} else {Spacer(minLength:0)}
                                InlineCost(cost:cost).frame(width:costWidth,alignment:.trailing)
                            }.frame(height:15)
                        } else if !inline,let fraction {bar(CGFloat(fraction))}
                    }.frame(width:width,height:height)
                }.frame(height:height).padding(.trailing,4)
            .rankActions(kind:kind,key:item.id,model:model,amount:totals.amount.known == 0 ? nil:totals.amount.value,lower:totals.amount.known < totals.count)
        }
    }

    private func bar(_ fraction:CGFloat) -> some View {
        GeometryReader { g in
            Capsule().fill(Color.primary.opacity(0.065))
                .overlay(alignment:.leading) {
                    Capsule().fill(model.ui.chartTint.opacity(0.92))
                        .frame(width:max(0,g.size.width*fraction))
                        .animation(motion,value:fraction)
                }
        }.frame(height:6).accessibilityHidden(true)
    }
}

extension View {
    @MainActor func rankActions(kind:RankKind,key:String,model:Model,amount:Int?,lower:Bool=false)->some View {
        let label=kind.selection(model.ui)==key ? L("取消筛选","Clear filter"):kind.filterTitle
        let copy=amount.map{(lower ? "≥":"")+String($0)}
        let actions = Group {
            Button(label) {kind.toggle(key,model:model)}
            if kind != .tool {
                if kind.canInspect(key,in:model.ui) {
                    Button(kind.page.localizedTitle) {kind.inspect(key,model:model)}
                }
                Button(L("查看全部记录","View All Records")) {kind.openRecords(key, model:model)}
            }
            if kind.canOpenSessions(key) {
                Button(L("查看会话","View Session")) {kind.openSessions(key,model:model)}
            }
        }
        return self.contextMenu {
            actions
            if let copy {
                Divider()
                Button(L("复制 ","Copy ")+copy) {copyValue(copy)}
            }
        }
        .accessibilityActions {
            actions
            if let copy {Button(L("复制用量","Copy Usage")) {copyValue(copy)}}
        }
    }
}
