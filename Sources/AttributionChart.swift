import SwiftUI

struct AttributionChart<Tools: View>: View {
    let model: Model
    let data: UsageAttribution
    let isProject: Bool
    let comparison: PeriodComparison?
    let net: Bool
    let compact: Bool
    @ViewBuilder let tools: () -> Tools
    @Environment(\.showsUsageCosts) private var showsCosts

    private var costsVisible:Bool {showsCosts && !model.privacy}
    private func described(_ text:String,_ cost:PreviewQuery.Cost?)->String {
        guard costsVisible,let cost else {return text}
        return text+L(" · 本期 "," · Current ")+cost.explanation
    }

    private var display: RankingDisplay { isProject ? model.ui.projectRanking : model.ui.modelRanking }
    private var inspection: RankInspection { display.inspection }

    var body: some View {
        let changes = data.changes(comparison)
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            if isProject {
                projects(sessions: data.showsSessions)
            } else if data.singleModelChart(changes) {
                // A prior-only model still explains the change. Only replace
                // the chart when *both* periods reduce to the same model.
                if data.projects.count == 1 {
                    projects(sessions: true)
                } else {
                    models(data.projectChanges(comparison), byProject: true)
                }
            } else {
                models(changes)
            }
        }
        .font(ToukenType.body).monospacedDigit()
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(ToukenType.section).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            tools()
        }.lineLimit(1)
    }

    private func more(_ count: Int, details: Bool = false) -> some View {
        let expanded = details ? inspection.detailsExpanded : inspection.expanded
        return Button {
            if details { display.inspection.detailsExpanded.toggle() }
            else { display.inspection.expanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(expanded ? L("收起","Collapse") : L("查看全部 \(count) 项","Show All (\(count))"))
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(ToukenType.detail)
            }
        }.buttonStyle(.plain).foregroundStyle(model.ui.linkTint)
            .accessibilityIdentifier(details ? "attribution.moreDetails" : "attribution.more")
            .frame(maxWidth: .infinity)
    }

    private func key(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(text).lineLimit(1).truncationMode(.middle)
        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail).help(text)
    }

    private func readout(_ title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1).truncationMode(.middle)
                .font(.system(size: 14, weight: active ? .semibold : .medium))
            if active {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(model.ui.linkTint).accessibilityHidden(true)
            }
        }
    }

    private func destination(project: String?, engine: String?, sessionCount: Int? = nil) -> some View {
        let projectName = project.map(model.name), modelName = engine.map(RankKind.modelLabel)
        let title = [projectName, modelName].compactMap { $0 }.joined(separator: " · ")
        let visible = sessionCount.map { count in
            let countText = L("\(count.formatted()) 个会话",AppLanguage.count(count.formatted(),"session"))
            return [project == model.ui.filter.project ? nil : projectName,
                    engine == model.ui.filter.model ? nil : modelName, countText]
                .compactMap { $0 }.joined(separator: " · ")
        } ?? title
        return HStack(spacing: 14) {
            Text(visible).font(ToukenType.panelTitle).lineLimit(1).truncationMode(.middle).help(title)
            Spacer(minLength: 0)
            if sessionCount != nil,model.analyzesTurns,!model.privacy,model.ui.report==nil,
               let project,data.projects.first(where:{$0.id==project})?.distribution.sessions.contains(where:{TurnPermission.supports($0.client)})==true {
                SessionTitleToggle(model:model)
            }
            if !isProject, let engine, project == nil {
                Button(L("关联项目","Related Projects")) {
                    // Carry a highlight, not a model filter, so all the
                    // other models remain in each project's denominator.
                    data.inspectProjects(for: engine, comparison: comparison, model: model)
                }.accessibilityIdentifier("attribution.projects")
            }
            if let engine, model.ui.filter.model != engine {
                Button(L("按模型筛选","Filter by Model")) { model.selectModel(engine) }
                    .accessibilityIdentifier("attribution.filter")
            }
            if project.map(RankKind.project.canOpenSessions) ?? true {
                Button(L("查看会话","Sessions")) { model.openUsage(.sessions, project: project, engine: engine) }
                    .help(L("查看会话 · ","Sessions · ") + title)
                    .accessibilityIdentifier("attribution.sessions")
            }
            Button(L("全部记录","All Records")) { model.openUsage(.activity, project: project, engine: engine) }
                .help(L("查看全部记录 · ","All Records · ") + title)
                .accessibilityIdentifier("attribution.records")
        }.font(ToukenType.action).buttonStyle(.link)
    }
}

// MARK: - Changes by model

private extension AttributionChart {
    var increase: Color { .adaptive(0x3878c9, 0x84b6fc) }
    var decrease: Color { .adaptive(0x758399, 0xa8b5c9) }

    @ViewBuilder func models(_ rows: [AttributionChange], byProject: Bool = false) -> some View {
        let comparing = rows.contains { $0.delta != nil }
        let selected = inspection.choice(rows, byProject: byProject)
        let amounts = Dictionary(uniqueKeysWithValues: byProject ? data.projects.map { ($0.id, $0.totals) } : data.models.map { ($0.id, $0.totals) })
        let axis = AttributionAxis(rows)
        let maximum = amounts.values.filter(\.complete).map(\.amount.value).max() ?? 0
        let visible = inspection.expanded ? rows : rows.preview(keeping: selected?.id)
        if byProject {
            header(comparing ? L("各项目用量变化","Change by project") : L("各项目用量","Usage by project"))
        } else {
            header(comparing ? L("各模型用量变化","Change by model") : L("各模型用量","Usage by model"))
        }
        HStack(spacing: 14) {
            if byProject, let only = data.models.first, model.ui.filter.model == nil {
                Text(RankKind.modelLabel(only.id)).font(ToukenType.action).lineLimit(1).truncationMode(.middle)
            }
            if comparing, let comparison {
                let scope = comparison.timed != nil ? PeriodComparison.TimedPair.label + " · " :
                    (comparison.recordedOnly ? L("已记录用量 · ","Recorded usage · ") : "")
                Text(scope + comparison.label + " · " + comparison.prior.overviewCaption)
                    .help(comparison.prior.caption + " / " + comparison.current.caption)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                key(L("减少","Decrease"), color: decrease)
                key(L("增加","Increase"), color: increase)
            } else {
                Text(reason).lineLimit(2)
                Spacer()
                ForEach(PreviewPart.included(net: net)) { part in key(part.title, color: part.color) }
            }
        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
        LazyVStack(spacing: 0) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { i, row in
                let totals = amounts[row.id]
                let label = byProject ? model.name(row.id) : RankKind.modelLabel(row.id)
                let info = described(byProject ? row.description(label: label) : row.description,totals?.cost)
                let active = row.id == selected?.id
                Button {
                    if byProject { display.inspection.project = row.id }
                    else { display.inspection.engine = row.id }
                } label: {
                    modelRow(row, label: label, active: active, totals: totals, axis: axis, comparing: comparing, maximum: maximum)
                }
                .buttonStyle(PreviewHover(active: active))
                .accessibilityIdentifier("attribution.model.\(i)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityLabel(info).help(info)
                .overlay(alignment: .leading) {
                    // Keep this button a sibling, not a nested action within the selection button.
                    if !byProject && RankKind.isUnspecified(row.id) {
                        // Mirror the two-line label stack so the icon follows
                        // its first line even when the detail font changes.
                        VStack(alignment:.leading,spacing:3) {
                            HStack(spacing: 4) {
                                readout(label, active: active).hidden().accessibilityHidden(true).allowsHitTesting(false)
                                ModelNameInfo().frame(height:17)
                            }
                            Text("0").font(ToukenType.detail).hidden().accessibilityHidden(true).allowsHitTesting(false)
                        }.padding(.leading, 7)
                    }
                }
            }
        }
        if rows.count > 6 { more(rows.count) }
        if let selected {
            Divider()
            if let totals = amounts[selected.id] {
                destination(project: byProject ? selected.id : nil, engine: byProject ? nil : selected.id)
                HStack(spacing: 16) {
                    ForEach(PreviewPart.allCases) { part in
                        let value = part.value(totals)
                        HStack(spacing: 6) {
                            key(part.title + (net && part == .cache ? L("（未计入）"," (excluded)") : ""), color: part.color)
                            Text(value.formatted(count: totals.count)).fontWeight(.semibold)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }.help((part == .input ? RankTotals.inputHelp : part.title) + " · " + value.detail(count: totals.count))
                    }
                }
                if !byProject && !UsageAttribution.reported(selected.id) {
                    Text(RankKind.model.explanation(selected.id)).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            } else {
                Text(selected.description(label: byProject ? model.name(selected.id) : RankKind.modelLabel(selected.id))).font(ToukenType.action).textSelection(.enabled)
            }
        }
    }

    var reason: String {
        if model.periodRange.isAllTime { return L("全部时间的已记录用量","Recorded usage across all time") }
        if model.ui.report != nil { return L("固定记录无上期对比。","Pinned records have no comparison period.") }
        if comparison?.totals.count == 0 { return L("上期无记录，显示本期用量。","No previous records. Showing current usage.") }
        if comparison == nil { return L("没有可核对的上期数据，显示本期用量。","No comparable period. Showing current usage.") }
        return L("两期没有可对比的用量明细。","No matching usage in both periods.")
    }

    func modelRow(_ row: AttributionChange, label: String, active: Bool, totals: RankTotals?, axis: AttributionAxis, comparing: Bool, maximum: Int) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                readout(label, active: active)
                if !comparing,let totals,totals.complete {
                    let n=totals.count.formatted()
                    Text(L(n+" 条记录",AppLanguage.count(n,"record"))).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                } else {
                    HStack(spacing:6) {
                        Text(row.summary).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        if comparing,costsVisible,let cost=totals?.cost {InlineCost(cost:cost)}
                    }
                }
            }.frame(width:costsVisible && comparing ? 272:212, alignment: .leading)
            if comparing {
                GeometryReader { geo in
                    let zero = geo.size.width * axis.zero
                    Rectangle().fill(Color.previewDetail.opacity(0.45)).frame(width: 1).offset(x: zero)
                    if let delta = row.delta, delta != 0 {
                        let edge = geo.size.width * axis.position(delta)
                        UnevenRoundedRectangle(topLeadingRadius: delta < 0 ? 4 : 0, bottomLeadingRadius: delta < 0 ? 4 : 0,
                                               bottomTrailingRadius: delta > 0 ? 4 : 0, topTrailingRadius: delta > 0 ? 4 : 0)
                            .fill(delta > 0 ? increase : decrease)
                            .frame(width: abs(edge - zero), height: 15)
                            .offset(x: min(edge, zero), y: (geo.size.height - 15) / 2)
                    }
                }.accessibilityHidden(true)
            } else if let totals, totals.complete, maximum > 0 {
                GeometryReader { geo in
                    let width = geo.size.width * Double(totals.amount.value) / Double(maximum)
                    UsageCompositionStrip(totals: totals, net: net, height: 15).frame(width: width)
                }.frame(height: 15)
            } else { Spacer() }
            VStack(alignment: .trailing, spacing: 2) {
                if let delta = row.delta {
                    Text(PeriodComparison.signed(delta)).font(ToukenType.panelTitle)
                    if let rate = row.rate { Text(rate).font(ToukenType.detail).foregroundStyle(Color.previewDetail) }
                } else {
                    HStack(spacing:6) {
                        Text((row.now ?? row.before)?.display ?? "—").font(ToukenType.panelTitle)
                        if !comparing,costsVisible,let cost=totals?.cost {InlineCost(cost:cost)}
                    }
                }
            }.frame(width:costsVisible && !comparing ? 188:124, alignment: .trailing)
        }.lineLimit(1).minimumScaleFactor(0.85).frame(height: compact ? 48 : 57).padding(.horizontal, 7)
    }
}

extension AttributionChange {
    var summary: String {
        if delta != nil { return (comparedBefore?.display ?? "—") + " → " + (comparedNow?.display ?? "—") }
        return status
    }
    var status: String {
        if timed != nil && (comparedNow == nil || comparedBefore == nil) {
            if now != nil && before != nil {return L("缺少可比时间","Missing timestamps")}
            if now != nil {return L("仅本期有记录","Current only")}
        }
        if now == nil { return L("仅上期有记录","Previous only") }
        if now?.complete != true || before?.complete == false { return L("明细不全","Incomplete data") }
        return L("本期已读","Current records")
    }
    var description: String {
        description(label: RankKind.modelLabel(id)) + (RankKind.isUnspecified(id) ? " · " + RankKind.unspecifiedDetail : "")
    }
    func description(label: String) -> String {
        let previous = before?.exact ?? L("无可核对记录","No comparable records")
        let current = now?.exact ?? L("无记录","No records")
        var parts = [label, L("上期 ","Previous ") + previous, L("本期 ","Current ") + current]
        if timed != nil {
            parts.append(PeriodComparison.TimedPair.label)
            parts.append((comparedBefore?.exact ?? "—")+" → "+(comparedNow?.exact ?? "—"))
        }
        if let delta {
            parts.append(L("增减 ","Change ") + (delta > 0 ? "+" : "") + delta.formatted())
            if let rate { parts.append(rate) }
        }
        return parts.joined(separator: " · ")
    }
}

private extension Array where Element: Identifiable, Element.ID == String {
    func preview(keeping id: String?) -> [Element] {
        var values = Array(prefix(6))
        if let id, !values.contains(where: { $0.id == id }), let selected = first(where: { $0.id == id }) {
            values.append(selected)
        }
        return values
    }
}

// MARK: - Model mix by project

extension UsageAttribution {
    @MainActor func inspectProjects(for engine: String, comparison: PeriodComparison?, model: Model) {
        let related = projects.filter { $0.models[engine] != nil }
        let focus = related.max { a, b in
            func magnitude(_ p: Project) -> Int {
                let item = p.changes(comparison).first { $0.id == engine }
                return item?.delta.map(abs) ?? -1
            }
            return magnitude(a) < magnitude(b)
        }
        model.ui.projectRanking.inspection = RankInspection(project: focus?.id, engine: engine)
        model.openUsage(.project)
    }
}

private extension AttributionChart {
    typealias Project = UsageAttribution.Project
    typealias Slot = UsageAttribution.Slot

    func slotColor(_ slot: Slot, in slots: [Slot]) -> Color {
        guard case .model(let id) = slot else { return .adaptive(0xa1a9b6, 0xa7afbd) }
        if id.isEmpty || id == "—" { return .adaptive(0x555b68, 0xd1d5db) }
        let palette: [Color] = [.adaptive(0x4585b2, 0x76b4de), .adaptive(0xc27832, 0xf1ac67),
                                .adaptive(0x438f82, 0x72c5b6), .adaptive(0x8d67b4, 0xbc99e0), .adaptive(0xc45e78, 0xfa9cb2)]
        return palette[slots.firstIndex(of: slot) ?? 0]
    }

    @ViewBuilder func projects(sessions: Bool) -> some View {
        let many = data.projects.count > 1
        let focus = inspection.choice(data.projects, byProject: true)
        let slots = data.legend(highlight: inspection.engine)
        let visible = inspection.expanded ? data.projects : data.projects.preview(keeping: focus?.id)
        let hasShares = visible.contains { $0.recordedDenominator != nil }
        let ceiling = sessions && hasShares ? data.sessionAxisMaximum : 100
        if many && !hasShares {
            header(L("各项目已记录用量","Recorded usage by project"))
        } else if sessions {
            header(many ? L("各项目会话分布","Session shares by project") : L("会话用量","Session usage"))
            if many, let only = data.models.first, model.ui.filter.model == nil {
                Text(RankKind.modelLabel(only.id)).font(ToukenType.action).lineLimit(1).truncationMode(.middle)
            }
        } else {
            header(many ? L("各项目的模型构成","Model mix by project") : L("项目内模型用量","Usage by model"))
        }
        if many {
            if !hasShares {
                Text(visible.allSatisfy { $0.totals.complete }
                     ? L("用量为零，无法计算占比。","Usage is zero. Shares are unavailable.")
                     : L("用量不全，无法计算占比。","Usage is incomplete. Shares are unavailable."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            } else if !sessions {
                HStack(spacing: 14) {
                    ForEach(slots, id: \.self) { slot in
                        switch slot {
                        case .model(let id):
                            HStack(spacing: 2) {
                                key(RankKind.modelLabel(id), color: slotColor(slot, in: slots))
                                if RankKind.isUnspecified(id) { ModelNameInfo() }
                            }
                        case .other: key(L("其他模型","Other models"), color: slotColor(slot, in: slots))
                        }
                    }
                }
            }
            HStack(spacing: 14) {
                Text(RankKind.project.title).frame(width:costsVisible ? 245:186, alignment: .leading)
                if sessions && hasShares {
                    GeometryReader { geo in
                        ForEach(0..<5, id: \.self) { tick in
                            Text("\(tick * ceiling / 4)%").fixedSize()
                                .position(x: 5 + (geo.size.width - 10) * CGFloat(tick) / 4, y: 9)
                        }
                    }.frame(height: 18)
                } else { Spacer() }
                Text(!hasShares ? L("记录数","Records") : sessions ? L("最大会话占比","Largest share") : L("占比最高","Top model"))
                    .frame(width: 146, alignment: .trailing)
            }.padding(.horizontal, 7).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            LazyVStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { i, project in
                    projectRow(project, index: i, slots: slots, sessions: sessions, hasShares: hasShares, ceiling: ceiling, active: focus?.id == project.id)
                }
            }
            if data.projects.count > 6 { more(data.projects.count) }
            Divider()
        }
        if let focus {
            if sessions {
                sessionDetails(focus)
            } else {
                mixDetails(focus, slots: slots)
            }
        }
    }

    func projectRow(_ project: Project, index: Int, slots: [Slot], sessions: Bool, hasShares: Bool, ceiling: Int, active: Bool) -> some View {
        let title = model.name(project.id)
        let sum = UsageSum(totals: project.totals)
        let top = project.topModel()
        let peak = project.distribution.sessions.first
        let amount = sessions ? peak?.sum : top.flatMap { project.models[$0] }
        let name = sessions ? peak.map { model.sessionName($0.id,client:$0.client) ?? ($0.archive ? clients[$0.client]:usageStamp($0.latest,reference:model.snapshot.captured,includeDay:true)) } : top.map(RankKind.modelLabel)
        let total = project.recordedDenominator
        let share = total.flatMap { n in amount.map { usagePercent($0.total, n) } }
        let info = [title, sum.exact, name, share,
                    hasShares ? nil : L("\(sum.count.formatted()) 条记录",AppLanguage.count(sum.count.formatted(),"record"))].compactMap { $0 }.joined(separator: " · ")
        return Button {
            display.inspection.inspect(project: project.id)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    readout(title, active: active)
                    let count = project.distribution.sessions.count.formatted()
                    HStack(spacing:6) {
                        Text(sum.display)
                        if costsVisible,let cost=project.totals.cost {InlineCost(cost:cost)}
                        if sessions {Text(L("\(count) 个会话",AppLanguage.count(count,"session")))}
                    }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }.frame(width:costsVisible ? 245:186, alignment: .leading)
                if !hasShares {
                    Spacer()
                } else if let total {
                    if sessions {
                        SessionDots(items: project.distribution.sessions, total: total, ceiling: ceiling, tint: model.ui.chartTint)
                    } else {
                        segments(project, slots: slots, total: total)
                    }
                } else {
                    Text(sum.complete ? L("用量为零","Zero usage") : L("用量不全，无法计算占比","Incomplete usage. Share unavailable."))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail).frame(maxWidth: .infinity)
                }
                VStack(alignment: .trailing, spacing: 2) {
                    if !hasShares {
                        Text(sum.count.formatted()).font(ToukenType.panelTitle)
                    } else if let share, let name {
                        Text(share).font(ToukenType.panelTitle)
                        Text(name).font(ToukenType.detail).truncationMode(.middle).foregroundStyle(Color.previewDetail)
                    } else if sessions && peak == nil {
                        Text(L("无会话编号","No session ID")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                }.frame(width: 146, alignment: .trailing)
            }.frame(height: compact ? 48 : 57).padding(.horizontal, 7).lineLimit(1)
        }.buttonStyle(PreviewHover(active: active))
            .accessibilityLabel(described(info,project.totals.cost)).help(described(info,project.totals.cost))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("attribution.project.\(index)")
    }

    func segments(_ project: Project, slots: [Slot], total: Int) -> some View {
        let values = project.segments(slots)
        return GeometryReader { geo in
            let widths = values.map { geo.size.width * CGFloat($0) / CGFloat(total) }
            HStack(spacing: 0) {
                ForEach(slots.indices, id: \.self) { i in
                    let item = slots[i]
                    let dim = inspection.engine.map { item != .model($0) && slots.contains(.model($0)) } ?? false
                    slotColor(item, in: slots).opacity(dim ? 0.5 : 1).frame(width: widths[i])
                }
            }.overlay { CompositionDividers(sizes: widths, axis: .horizontal) }
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }.frame(height: 17).accessibilityHidden(true)
    }

    @ViewBuilder func mixDetails(_ project: Project, slots: [Slot]) -> some View {
        let changes = project.changes(comparison)
        let choice = changes.first { $0.id == inspection.engine && $0.now != nil }
        let visible = inspection.detailsExpanded ? changes : changes.preview(keeping: choice?.id)
        destination(project: project.id, engine: choice?.id)
        if comparison?.timed != nil {
            Text(PeriodComparison.TimedPair.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
        }
        // Single-project detail cards are the legend. Skip an aggregated
        // "Other" segment that would not have its own matching card.
        if data.projects.count == 1, !slots.contains(.other),
           project.models.values.filter({ $0.total > 0 }).count > 1,
           let total = project.recordedDenominator {
            segments(project, slots: slots, total: total)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), alignment: .leading, spacing: 8) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { i, item in
                let active = choice?.id == item.id
                let slot: Slot = slots.contains(.model(item.id)) ? .model(item.id) : .other
                let cost = costsVisible ? project.modelCosts[item.id]:nil
                let info = described(item.description,cost)
                Button {
                    display.inspection.engine = active ? nil : item.id
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            key(RankKind.modelLabel(item.id), color: slotColor(slot, in: slots))
                            if active { Image(systemName: "checkmark").foregroundStyle(model.ui.linkTint) }
                        }
                        HStack(spacing: 8) {
                            Text(item.now?.display ?? "—").font(ToukenType.panelTitle)
                            if let cost {InlineCost(cost:cost)}
                            if let n = project.recordedDenominator, let now = item.now, project.models.count > 1 {
                                Text(usagePercent(now.total, n)).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            }
                        }
                        Text(item.delta.map(PeriodComparison.signed) ?? item.status)
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }.lineLimit(1).padding(.trailing, RankKind.isUnspecified(item.id) ? 22 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(compact ? 5 : 8)
                }
                .buttonStyle(PreviewHover(active: active, readableWhenDisabled: true)).disabled(item.now == nil)
                .accessibilityLabel(info).help(info)
                .accessibilityHint(L("突出该模型，项目占比不变。再次点按取消。","Highlight this model without changing project shares. Press again to clear."))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("attribution.part.\(i)")
                .overlay(alignment: .topTrailing) {
                    if RankKind.isUnspecified(item.id) { ModelNameInfo().padding(.top, compact ? 2 : 5) }
                }
            }
        }
        if changes.count > 6 { more(changes.count, details: true) }
        if let choice {
            Text(choice.description).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder func sessionDetails(_ project: Project) -> some View {
        let items = project.distribution.sessions
        let missing = project.distribution.missing
        let total = project.recordedDenominator
        let peak = items.first?.sum.total ?? 0
        let compare = total != nil && peak > 0 && items.count > 1
        destination(project: project.id, engine: data.projects.count == 1 ? data.models.first?.id : nil,
                    sessionCount: items.count)
        if missing.count > 0 {
            HStack(spacing:6) {
                Text(L("未归属会话 · ","No session ID · ") + missing.exact)
                if costsVisible,let cost=project.distribution.missingCost {InlineCost(cost:cost)}
            }.foregroundStyle(Color.previewDetail)
        }
        if compare {
            HStack(spacing: 9) {
                Text(L("会话 · 最后活动","Session · Last activity")).frame(width: 232, alignment: .leading)
                Text(L("用量对比","Relative usage")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("项目占比","Project %")).frame(width: 72, alignment: .trailing)
                Text(costsVisible ? L("用量与估价","Tokens & est. cost"):L("用量","Tokens"))
                    .frame(width:costsVisible ? 180:108, alignment: .trailing)
                Image(systemName: "chevron.right").hidden()
            }.padding(.horizontal, 7).font(ToukenType.detail).lineLimit(1).foregroundStyle(Color.previewDetail)
                .help(L("最长条代表用量最大的会话，百分比按项目总用量计算。","The longest bar represents the largest session. Percentages use total project usage."))
        }
        LazyVStack(spacing: 0) {
            let visible = inspection.detailsExpanded ? items : Array(items.prefix(6))
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                let when = usageStamp(item.latest, reference: model.snapshot.captured, includeDay: true)
                let time = item.archive ? L("含归档时间","Includes archive times") : when
                let title=model.sessionName(item.id,client:item.client)
                let name = clients[item.client] + " " + sessionTag(item.id) + " · " + time
                let share = total.flatMap { n in
                    items.count > 1 || missing.count > 0 ? usagePercent(item.sum.total, n) : nil
                }
                let info = [title, name, item.sum.exact, share.map { L("占项目 ", "Project share ") + $0 }]
                    .compactMap { $0 }.joined(separator: " · ")
                Button {
                    model.viewSessionRecords(item.id, title: name, project: project.id)
                } label: {
                    HStack(spacing: 9) {
                        HStack(spacing: 9) {
                            ToolMark(client: item.client, size: ToolSize.compact.rawValue).help(clients[item.client])
                            if let title {
                                VStack(alignment:.leading,spacing:1) {
                                    Text(verbatim:title).font(ToukenType.action)
                                    Text(clients[item.client]+" · "+time).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                                }.lineLimit(1)
                            } else {
                                Text(clients[item.client]).font(ToukenType.action).lineLimit(1)
                                Text(time).font(ToukenType.detail).foregroundStyle(Color.previewDetail).lineLimit(1)
                            }
                        }.frame(width: 232, alignment: .leading)
                        if compare {
                            GeometryReader { geo in
                                Capsule().fill(model.ui.chartTint).frame(width: geo.size.width * project.distribution.relativeUsage(item))
                            }.frame(height: 6)
                        } else { Spacer() }
                        if let share {
                            Text(share).frame(width: 72, alignment: .trailing)
                                .foregroundStyle(Color.previewDetail)
                        }
                        HStack(spacing:6) {
                            Text(item.sum.display).fontWeight(.semibold)
                            if costsVisible,let cost=item.cost {InlineCost(cost:cost)}
                        }.frame(width:costsVisible ? 180:108, alignment: .trailing)
                        Image(systemName: "chevron.right").font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }.padding(.horizontal, 7).frame(height: title != nil ? 46 : (compact && compare ? 34 : 38))
                }.buttonStyle(PreviewHover()).help(described(info,item.cost))
                    .accessibilityLabel(described(info,item.cost))
                    .accessibilityIdentifier("attribution.session.\(index)")
            }
        }
        if items.count > 6 { more(items.count, details: true) }
    }
}

private struct SessionDots: View {
    let items: [UsageAttribution.Session]
    let total: Int
    let ceiling: Int
    let tint: Color
    var body: some View {
        Canvas { context, size in
            // Endpoints use the common percentage axis above. Keep their
            // centres and the guides inset by the same radius.
            let width = max(0, size.width - 10)
            for i in 0...4 {
                let x = 5 + width * CGFloat(i) / 4
                context.fill(Path(CGRect(x: x, y: 2, width: 1, height: size.height - 4)), with: .color(.secondary.opacity(0.2)))
            }
            let middle = size.height / 2
            // The ledger is ordered by descending share. Stack neighbours
            // vertically; if a stack fills, shrink the entire group to fit.
            var stacks = [(x: CGFloat, count: Int)]()
            for item in items {
                let x = 5 + width * (CGFloat(item.sum.total) / CGFloat(total)) * (100 / CGFloat(ceiling))
                if let last = stacks.last, last.x - x < 10 {
                    stacks[stacks.count - 1].count += 1
                } else {
                    stacks.append((x, 1))
                }
            }
            for (i, stack) in stacks.enumerated() {
                let spacing = min(10, (size.height - 2) / CGFloat(stack.count))
                // At sub-pixel gaps use one density mark. The exact session
                // count remains beside the project and every item is listed.
                if spacing < 3 {
                    let mark = CGRect(x: stack.x - 3, y: 3, width: 6, height: size.height - 6)
                    context.fill(Path(roundedRect: mark, cornerRadius: 3), with: .color(i == 0 ? tint : .secondary))
                    continue
                }
                let diameter = spacing * 0.8
                for index in 0..<stack.count {
                    let y = middle + (CGFloat(index) - CGFloat(stack.count - 1) / 2) * spacing
                    let dot = CGRect(x: stack.x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: dot), with: .color(i == 0 && index == 0 ? tint : .secondary))
                }
            }
        }.accessibilityHidden(true)
    }
}
