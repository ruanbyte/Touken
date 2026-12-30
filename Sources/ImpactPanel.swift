import SwiftUI

// Key the loaded data as well as the task. A late response must never be
// relabelled as another project, period, or privacy epoch.
struct ImpactPanel:View {
    let model:Model, query:PreviewQuery, isProject:Bool
    private struct Request:Equatable {
        let key:QueryKey, focus:ImpactFocus, cutoff:Date
        let compares:Bool
        func canDisplay(_ previous:Request)->Bool {
            focus==previous.focus && compares==previous.compares && key.canDisplay(previous.key)
        }
    }
    @State private var panelHeight:CGFloat = 380
    @State private var loaded:(Request,PreviewQuery,ImpactData)?
    var body:some View {
        let focus = ImpactFocus.resolve(model:model,query:query,isProject:isProject)
        let comparison = query.attributionComparison(model)
        let request = Request(key:query.key,focus:focus,cutoff:query.captured,compares:comparison != nil)
        if !query.rows.isEmpty && query.key.epoch == model.ui.privacyEpoch {
            VStack(alignment:.leading,spacing:ToukenLayout.section) {
                Divider()
                if let (source,displayed,value) = loaded,request.canDisplay(source) {
                    ImpactContent(model:model,query:displayed,focus:focus,value:value,comparison:displayed.attributionComparison(model))
                        .id(focus)
                        .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                        #if IMPACT_AUDIT
                        .background(ImpactAudit58.marker(focus:focus,key:displayed.key,count:value.current.count,isProject:isProject))
                        #endif
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth:.infinity,minHeight:panelHeight)
                }
            }
            .task(id:request) {
                let snapshot = model.snapshot
                let worker = Task.detached(priority:.userInitiated) {
                    try ImpactData(query:query,focus:focus,comparison:comparison,snapshot:snapshot)
                }
                let result = await withTaskCancellationHandler {
                    await worker.result
                } onCancel: { worker.cancel() }
                if !Task.isCancelled,case .success(let data) = result { loaded = (request,query,data) }
            }
        }
    }
}

private struct ImpactContent:View {
    let model:Model, query:PreviewQuery, focus:ImpactFocus, value:ImpactData
    let comparison:PeriodComparison?
    @State private var narrow = false
    @State private var expanded = false
    @State private var moreSessions = false
    @State private var coverageOpen = false
    private var accent:Color { .adaptive(0x3878c9,0x84b6fc) }
    private var secondaryBar:Color { .adaptive(0x758399,0xa8b5c9) }
    private var kind:RankKind { focus.byModel ? .model : .project }
    private var subject:String {
        let names = [focus.project.map(model.name),focus.engine.map(RankKind.modelLabel)].compactMap{$0}
        if names.isEmpty { return focus.byModel ? L("全部项目","All projects") : L("全部模型","All models") }
        return names.joined(separator:" · ")
    }
    private var comparable:Bool { value.baseline != nil && value.measured.count > 0 }
    private var columnLayout:AnyLayout {
        narrow ? AnyLayout(VStackLayout(alignment:.leading,spacing:18)) :
                 AnyLayout(HStackLayout(alignment:.top,spacing:32))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:ToukenLayout.section) {
            header
            if value.current.count == 0 {
                Text(L("本期没有这项记录，无法计算变化。","No records for this selection in the current period."))
                    .foregroundStyle(Color.previewDetail)
            } else {
                metrics
                if (focus.project != nil && focus.engine != nil) || showsSessionList ||
                    (focus.byModel && value.drivers.count == 1 && !model.ui.projectRanking.inspection.table) {
                    columnLayout {
                        sessionChart
                        sessionRanking
                    }
                } else {
                    columnLayout {
                        drivers
                        VStack(alignment:.leading,spacing:14) {
                            sessionChart
                            sessionRanking
                        }
                    }
                }
                Divider()
                coverage
            }
        }
        .font(ToukenType.body).monospacedDigit()
        .onGeometryChange(for:Bool.self) { $0.size.width < 820 } action: { narrow = $0 }
    }

    private var header:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Text(comparable ? L("用量变化","Usage changes") : L("用量分析","Usage breakdown"))
                    .font(ToukenType.section).accessibilityAddTraits(.isHeader).fixedSize()
                Text(subject).font(ToukenType.panelTitle).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color.previewDetail).help(subject).accessibilityIdentifier("impact.scope")
                Spacer(minLength:0)
                if let c=comparison,comparable {
                    Text(c.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        .help(c.prior.caption+" → "+c.current.caption)
                }
            }
            if !comparable && !query.key.period.isAllTime && value.current.count > 0 {
                Text(comparison == nil ? (query.comparisonNotice(model) ?? L("没有可比的上期数据","No comparable period")) :
                        L("所选范围没有可比较的上期记录","No matching records to compare for this selection"))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            if value.timed && comparable {
                Text(PeriodComparison.TimedPair.label+" · "+value.measured.count.formatted()+" / "+value.current.count.formatted()+L(" 条本期记录"," current records"))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            } else if comparison?.recordedOnly == true || query.key.incomplete {
                Text(L("仅统计已读取的记录","Based on recorded usage")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
        }
    }

    private var metrics:some View {
        let current = comparable ? value.measured : value.current
        let old = comparable ? value.baseline : nil
        return columnLayout {
            metric(L("记录数","Records"),Double(current.count),old.map{Double($0.count)},id:"records")
            metric(L("每条平均用量","Avg tokens per record"),average(current),old.flatMap(average),id:"average")
        }
    }
    private func average(_ sum:UsageSum)->Double? {
        sum.complete ? Double(sum.total)/Double(sum.count) : nil
    }
    private func format(_ n:Double)->String {
        if n > 0 && n < 0.01 { return "<0.01" }
        return n.formatted(.number.precision(.fractionLength(0...2)))
    }
    private func change(_ now:Double,_ old:Double)->String {
        if now == old { return L("持平","No change") }
        let direction = now > old ? "↑ " : "↓ "
        let amount = direction + format(abs(now-old))
        guard old > 0 else {return amount}
        let pct = abs(now-old)/old*100
        let places = pct < 1 || (now < old && pct >= 99.95) ? 2:1
        let rate = pct < 0.01 ? "<0.01" : now > 0 && now < old && pct >= 99.995 ? ">99.99" :
            pct.formatted(.number.precision(.fractionLength(0...places)))
        return amount+" ("+rate+"%)"
    }
    private func metric(_ title:String,_ now:Double?,_ before:Double?,id:String)->some View {
        let text = now.map(format) ?? "—"
        let base = before.map { L("上期 ","Previous ")+format($0) }
        let delta = now.flatMap { n in before.map{change(n,$0)} }
        let full = [title,text,base,delta].compactMap{$0}.joined(separator:" · ")
        return VStack(alignment:.leading,spacing:7) {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                if before != nil {
                    Circle().fill(accent).frame(width:7,height:7).alignmentGuide(.firstTextBaseline){_ in 8}
                }
                Text(title).font(ToukenType.action)
                Spacer(minLength:2)
                if let base {
                    Circle().fill(secondaryBar).frame(width:7,height:7).alignmentGuide(.firstTextBaseline){_ in 8}
                    Text(base).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            }
            HStack(alignment:.firstTextBaseline,spacing:10) {
                Text(text).font(.system(size:22,weight:.semibold))
                if let delta { Text(delta).font(ToukenType.action).foregroundStyle(Color.previewDetail).lineLimit(1).minimumScaleFactor(0.85) }
                if now == nil { Text(L("用量明细不全","Incomplete usage")).foregroundStyle(Color.previewDetail) }
            }
            if let now,let before {
                let ceiling = max(1e-12,now,before)
                VStack(spacing:3) {
                    track(now/ceiling,accent)
                    track(before/ceiling,secondaryBar)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.ignore).accessibilityLabel(full)
            .accessibilityIdentifier("impact."+id)
    }
    private func track(_ fraction:Double,_ color:Color)->some View {
        GeometryReader { g in
            ZStack(alignment:.leading) {
                Capsule().fill(Color.primary.opacity(0.055))
                Capsule().fill(color).frame(width:g.size.width*max(0,min(1,fraction)))
            }
        }.frame(height:5).accessibilityHidden(true)
    }

    // Missing on one side is not a change from zero. Those rows get an
    // explicit period and amount, without a signed bar or a percentage.
    private var drivers:some View {
        let rows = value.drivers
        let signed = rows.contains { $0.delta != nil }
        let title = signed ? (focus.byModel ? L("模型用量变化","Change by model") : L("项目用量变化","Change by project")) : kind.usageTitle
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(title).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if rows.count > 5 {
                    Button(expanded ? L("收起","Show Less") : L("全部 \(rows.count) 项","Show All (\(rows.count))")) {
                        expanded.toggle()
                    }.buttonStyle(.link).accessibilityIdentifier("impact.more")
                }
            }.padding(.bottom,3)
            chartRows(rows,signed:signed,limit:expanded ? rows.count : 5,session:false)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func chartRows(_ rows:[AttributionChange],signed:Bool,limit:Int,session:Bool)->some View {
        let axis = AttributionAxis(rows)
        let peak = max(1,rows.compactMap { $0.now?.total }.max() ?? 0)
        return LazyVStack(spacing:0) {
            ForEach(Array(rows.prefix(limit).enumerated()),id:\.element.id) { i,row in
                let name = session ? sessionLabel(row.id) : kind.name(row.id,model:model)
                let title = session ? sessionTitle(row.id):nil
                let detail = row.description(label:[title,name].compactMap{$0}.joined(separator:" · "))
                Button {
                    if session {
                        model.viewSessionRecords(row.id,title:name,project:focus.project,engine:focus.engine)
                    } else {
                        model.openUsage(.activity,project:focus.byModel ? focus.project : row.id,
                                        engine:focus.byModel ? row.id : focus.engine)
                    }
                } label: {
                    HStack(spacing:10) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:title ?? name).font(ToukenType.action).lineLimit(1).truncationMode(title==nil ? .middle:.tail)
                            if session,let activity=value.sessionActivity[row.id] {
                                Text((activity.archive ? L("归档 ","Archived "):"")+usageStamp(activity.date,reference:query.captured,includeDay:true))
                                    .font(ToukenType.detail).lineLimit(1).foregroundStyle(Color.previewDetail)
                            }
                            if !session && signed && row.delta != nil {
                                Text(row.summary).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            }
                        }.frame(width:session ? 118 : 144,alignment:.leading)
                        if signed,let delta=row.delta {
                            signedBar(axis:axis,delta:delta)
                            VStack(alignment:.trailing,spacing:3) {
                                Text(PeriodComparison.signed(delta)).font(ToukenType.action)
                                if !session,let rate=row.rate {
                                    Text(rate).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                                }
                            }.frame(width:82,alignment:.trailing)
                        } else if row.now == nil || (signed && row.delta == nil) {
                            Spacer(minLength:0)
                            Text(row.now != nil && row.before == nil ? L("仅本期","Current only") : row.status).foregroundStyle(Color.previewDetail).font(ToukenType.detail)
                            Text(row.now?.display ?? row.before?.display ?? "—").font(ToukenType.action)
                        } else {
                            if comparable && row.before == nil { Text(L("仅本期","Current only")).font(ToukenType.detail).foregroundStyle(Color.previewDetail) }
                            if let now=row.now,now.known>0 {
                                track(Double(now.total)/Double(peak),accent)
                            } else {Spacer()}
                            Text(row.now?.display ?? "—").font(ToukenType.action)
                                .frame(width:82,alignment:.trailing)
                        }
                    }.frame(height:44).contentShape(Rectangle())
                }
                .buttonStyle(PreviewHover(readableWhenDisabled:true)).disabled(row.now == nil)
                .help(detail).accessibilityLabel(detail)
                .accessibilityHint(row.now == nil ? "" : L("查看对应记录","View matching records"))
                .accessibilityIdentifier("impact."+(session ? "session." : "driver.")+String(i))
            }
        }
    }
    private func signedBar(axis:AttributionAxis,delta:Int)->some View {
        GeometryReader { g in
            let point = g.size.width*axis.position(delta)
            let zero = g.size.width*axis.zero
            ZStack(alignment:.leading) {
                Rectangle().fill(Color.primary.opacity(0.32)).frame(width:1,height:28).offset(x:zero)
                RoundedRectangle(cornerRadius:2).fill(delta < 0 ? secondaryBar:accent)
                    .frame(width:abs(point-zero),height:9).offset(x:min(point,zero))
            }
        }.frame(height:28).accessibilityHidden(true)
    }

    private func sessionTitle(_ id:String)->String? {
        guard let activity=value.sessionActivity[id] else {return nil}
        return model.sessionName(id,client:activity.client) ?? clients[activity.client]
    }
    // Only the non-sensitive label can travel into a filter or an export.
    private func sessionLabel(_ id:String)->String {
        let tool = value.sessionActivity[id].map{ clients[$0.client]+" " } ?? ""
        return tool+sessionTag(id)
    }
    private var showsSessionList:Bool {
        let display = focus.byModel ? model.ui.projectRanking : model.ui.modelRanking
        let data = query.attribution
        return !display.inspection.table && data.showsSessions &&
            (focus.byModel || (data.projects.count == 1 && data.singleModelChart(data.changes(comparison))))
    }
    private var sessionChart:some View {
        let values = value.sessionValues
        let rows = value.sessions
        let n = rows.filter { $0.now != nil }.count
        let title = L("会话分布","Session distribution")+" · "+n.formatted()
        return VStack(alignment:.leading,spacing:8) {
            HStack(alignment:.firstTextBaseline) {
                Text(title).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("impact.sessions")
                Spacer()
                if let top=values.last,let median=value.median,median>0,values.count>1 {
                    let ratio = UsageFactor.text(Double(top),median)
                    Text(L("最高为中位数的 \(ratio) 倍","Peak \(ratio)× median"))
                        .font(ToukenType.action).foregroundStyle(Color.previewDetail)
                }
            }
            if let maximum=values.last,let median=value.median,values.count>1,maximum>0 {
                histogram(maximum:maximum,median:median)
            } else if n == 0 {
                Text(L("本期记录没有会话标识，已计入用量。","No session IDs in these records. Their usage is included."))
                    .foregroundStyle(Color.previewDetail)
            }
            if values.count < n {
                Text(L("分布仅含用量完整的会话","Distribution includes only sessions with complete usage"))
                    .foregroundStyle(Color.previewDetail).font(ToukenType.detail)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var sessionRanking:some View {
        let rows = value.sessions
        let signed = rows.contains { $0.delta != nil }
        if rows.contains(where:{$0.now != nil}) && (signed || !showsSessionList) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(signed ? L("会话用量变化","Change by session"):L("会话用量","Session usage"))
                        .font(ToukenType.panelTitle)
                    Spacer()
                    if rows.count>3 {
                        Button(moreSessions ? L("收起","Show Less") : L("查看全部","Show All")) {
                            moreSessions.toggle()
                        }.buttonStyle(.link).accessibilityIdentifier("impact.moreSessions")
                    }
                }
                chartRows(rows,signed:signed,limit:moreSessions ? rows.count:3,session:true)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    // Orders of magnitude keep an outlier from compressing the entire
    // population into the first column. Each column represents a count.
    private func histogram(maximum:Int,median:Double)->some View {
        let counts = value.bands
        let highest = Double(counts.max() ?? 1)
        let label = L("中位数 ","Median ")+format(median)
        let peak = L("最高 ","Peak ")+short(maximum)
        let explanation = L("按每个会话的 token 用量分组，柱高为会话数。","Sessions grouped by token usage. Bar height shows the number of sessions.")
        return VStack(spacing:8) {
            HStack(alignment:.bottom,spacing:8) {
                ForEach(counts.indices,id:\.self) { i in
                    let count = counts[i]
                    let range = ImpactData.bandLabels[i]
                    VStack(spacing:4) {
                        Text(count.formatted()).font(ToukenType.action)
                        UnevenRoundedRectangle(topLeadingRadius:3,topTrailingRadius:3)
                            .fill(accent).frame(height:count > 0 ? max(1,36*Double(count)/highest) : 0)
                        Text(range).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }.frame(maxWidth:.infinity).accessibilityElement(children:.ignore)
                        .accessibilityLabel(range+" tokens · "+L("\(count) 个会话",AppLanguage.count(count.formatted(),"session")))
                }
            }.help(explanation)
            HStack {
                Text(label)
                Spacer()
                if let row = value.sessions.first(where: { $0.now?.complete == true && $0.now?.total == maximum }) {
                    let name = sessionLabel(row.id)
                    let label = peak+" · "+(sessionTitle(row.id) ?? name)
                    Button(label) {
                        model.viewSessionRecords(row.id,title:name,project:focus.project,engine:focus.engine)
                    }.buttonStyle(.link).lineLimit(1).accessibilityIdentifier("impact.peak")
                        .help(L("查看最高用量会话的记录","View records for the highest-usage session"))
                }
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
        }
    }

    private var coverage:some View {
        let total = value.current.count
        let named = value.coverage.reduce(0){$0+$1.modelNameCount}
        let identified = value.coverage.reduce(0){$0+$1.identified}
        return VStack(alignment:.leading,spacing:12) {
            Button {coverageOpen.toggle()} label: {
                HStack(spacing:8) {
                    Image(systemName:coverageOpen ? "chevron.down" : "chevron.right").font(.caption)
                    Text(L("记录详情","Record details")).font(ToukenType.action)
                    Spacer(minLength:0)
                    completeness(L("有模型名","Model name"),named,total)
                    completeness(L("会话标识","Session ID"),identified,total)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("impact.coverage")
                .accessibilityValue(coverageOpen ? L("已展开","Expanded"):L("已收起","Collapsed"))
            if coverageOpen {
                ForEach(value.coverage) { t in
                    VStack(alignment:.leading,spacing:6) {
                        Button { model.selectTool(t.id) } label: {
                            Text(clients[t.id]+" · "+L("\(t.count.formatted()) 条记录",AppLanguage.count(t.count.formatted(),"record")))
                        }.buttonStyle(.link).accessibilityHint(L("切换工具筛选","Toggle tool filter"))
                        let missing=t.count-t.modelNameCount
                        Text([L("有模型名 \(t.modelNameCount.formatted())","Model name \(t.modelNameCount.formatted())"),
                              L("未注明模型 \(missing.formatted())","No model name \(missing.formatted())"),
                              L("有项目名 \(t.attributed.formatted())","Project name \(t.attributed.formatted())"),
                              L("有会话标识 \(t.identified.formatted())","Session ID \(t.identified.formatted())")].joined(separator:"   ·   "))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                    }
                }
            }
        }
    }
    private func completeness(_ title:String,_ count:Int,_ total:Int)->some View {
        HStack(spacing:8) {
            Text(title).foregroundStyle(Color.previewDetail)
            track(Double(count)/Double(total),accent).frame(width:narrow ? 54:96)
            Text(usagePercent(count,total))
        }.font(ToukenType.detail).padding(.leading,10)
            .help(title+" · "+count.formatted()+" / "+total.formatted())
    }
}
