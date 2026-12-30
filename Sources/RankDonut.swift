import SwiftUI

// Every slice has a full-size keyboard-accessible legend button, including
// values too small to target on the ring. The remainder opens the full list.
struct RankDonut: View {
    let model: Model
    let kind: RankKind
    let groups: [RankGroup]
    let remaining: Int
    let total: Int
    @Environment(\.showsUsageCosts) private var showsCosts
    @State private var hovered: Int?

    private struct Segment: Identifiable {
        let id: Int
        let key: String?
        let label: String
        let sources: ProjectSources?
        let color: Color
        let value: Int
        let start: Double
        let end: Double
        let chosen: Bool
        var cost:PreviewQuery.Cost? = nil
    }

    private var segments: [Segment] {
        let colors:[Color] = [.adaptive(0x3e64ae,0x82a7f0),.adaptive(0x438595,0x6bc2ce),
                              .adaptive(0xc16b84,0xef95af),.adaptive(0xbb8b39,0xeec37a)]
        var sum = 0
        var result = [Segment]()
        for (idx, g) in groups.enumerated() {
            let start = Double(sum) / Double(total)
            sum += g.totals.amount.value
            result.append(Segment(id: idx, key: g.id, label: kind.name(g.id,model:model), sources: kind == .project ? ProjectSources(g,kind:kind) : nil,
                                  color: colors[idx % colors.count], value: g.totals.amount.value,
                                  start: start, end: Double(sum) / Double(total), chosen: kind.selection(model.ui) == g.id,
                                  cost:showsCosts && !model.privacy ? g.totals.cost:nil))
        }
        if remaining > 0 {
            result.append(Segment(id: result.count, key: nil, label: kind == .model ? L("其他模型 (\(remaining))","Other models (\(remaining))") : L("其他 \(remaining) 项","Other (\(remaining))"), sources:nil, color: .secondary,
                                  value: total - sum, start: Double(sum) / Double(total), end: 1, chosen: false))
        }
        return result
    }

    var body: some View {
        let slices = segments
        GeometryReader { container in
            let diameter = min(118, container.size.width * 0.305)
            HStack(spacing: 8) {
                arc(slices: slices, diameter: diameter)
                    .frame(width: diameter, height: diameter)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    ForEach(slices) { slice in
                        legend(slice,compact:container.size.width < 417,wide:container.size.width >= 510)
                            .frame(height:slices.count>4 ? 34:40)
                    }
                }.frame(minWidth: 0, maxWidth: .infinity)
            }.frame(maxHeight: .infinity)
        }.frame(height:170)
    }

    @ViewBuilder private func arc(slices: [Segment], diameter: CGFloat) -> some View {
        if let focused = slices.first(where: { $0.id == hovered }) ?? slices.first(where: \.chosen) ?? slices.first {
            ZStack {
                ForEach(slices) { slice in
                    if slice.value > 0 {
                        let shape = RankArc(start: slice.start, end: slice.end, emphasized: slice.chosen || hovered == slice.id)
                        shape.fill(slice.color)
                            .contentShape(shape)
                            .onTapGesture { activate(slice) }
                            .onHover { setHover($0, slice.id) }
                            .help(description(slice))
                    }
                }
                let highlighted=hovered != nil || focused.chosen
                VStack(spacing: 1) {
                    Text(highlighted ? usagePercent(focused.value,total) : short(total))
                        .font(ToukenType.panelTitle)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
                    Text(highlighted ? L("占比","Share") : L("总用量","Total usage"))
                        .font(.system(size:11)).foregroundStyle(Color.previewDetail)
                }
                .frame(width:diameter*0.61)
                .allowsHitTesting(false)
            }
        }
    }

    private func description(_ slice: Segment) -> String {
        let info = [slice.key.map {kind.explanation($0)},slice.cost?.explanation]
            .compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
        let share = model.sourceIncomplete ? L("占已记录用量 ","Share of recorded usage: ") : ""
        return L("查看","View ")+kind.page.localizedTitle+"\n\(slice.label)\(slice.sources.map{" · "+$0.full} ?? "") · \(model.ui.basis) · \(AppLanguage.tokens(slice.value)) · \(share)\(usagePercent(slice.value, total))" + (info.isEmpty ? "" : " · "+info)
    }

    private func activate(_ slice: Segment) {
        if let key = slice.key {kind.inspect(key, model:model)}
        else {model.openUsage(kind.page)}
    }

    private func setHover(_ inside: Bool, _ id: Int) {
        if inside { hovered = id }
        else if id == hovered { hovered = nil }
    }

    @ViewBuilder private func legend(_ slice:Segment,compact:Bool,wide:Bool)->some View {
        let tip=description(slice)
        let values=compact ? AnyLayout(VStackLayout(alignment:.trailing,spacing:1)):AnyLayout(HStackLayout(spacing:6))
        let actions=HStack(spacing:4) {
            if let key=slice.key {
                let filter=slice.chosen ? L("取消筛选","Clear filter"):kind.filterTitle
                Button {kind.toggle(key,model:model)} label:{
                    Image(systemName:slice.chosen ? "checkmark.circle.fill":"line.3.horizontal.decrease.circle")
                        .foregroundStyle(slice.chosen ? model.ui.chartTint:Color.previewDetail)
                        .frame(width:20,height:28)
                }.buttonStyle(PreviewHover()).help(filter)
                    .accessibilityLabel(filter+" · "+slice.label)
                    .accessibilityAddTraits(slice.chosen ? .isSelected:[])
            } else {
                Color.clear.frame(width:20,height:1).accessibilityHidden(true)
            }
            Button {activate(slice)} label:{
                HStack(spacing:4) {
                    Circle().fill(slice.color).frame(width:8,height:8)
                    VStack(alignment:.leading,spacing:1) {
                        Text(slice.label).lineLimit(compact && slice.sources == nil && slice.cost == nil ? 2:1).truncationMode(.middle)
                        if !wide,let cost=slice.cost {
                            HStack(spacing:4) {
                                InlineCost(cost:cost).layoutPriority(1)
                                if let sources=slice.sources {
                                    Text(sources.compact).font(ToukenType.detail).foregroundStyle(Color.previewDetail).lineLimit(1)
                                }
                            }
                        } else if let sources=slice.sources {
                            ViewThatFits(in:.horizontal) {
                                Text(sources.full).fixedSize()
                                Text(sources.compact).lineLimit(1)
                            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                    }.multilineTextAlignment(.leading)
                }.frame(minWidth:0,maxWidth:.infinity,minHeight:30,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(PreviewHover(active:slice.chosen,tint:model.ui.tint)).help(tip)
                .accessibilityLabel(tip)
            if kind == .model, let key=slice.key, RankKind.isUnspecified(key) { ModelNameInfo() }
            Button {
                if let key=slice.key {kind.openRecords(key,model:model)}
                else {activate(slice)}
            } label:{
                values {
                    Text(short(slice.value)).fontWeight(.semibold)
                    if wide,let cost=slice.cost {InlineCost(cost:cost).frame(maxWidth:88,alignment:.trailing)}
                    Text(usagePercent(slice.value,total)).foregroundStyle(Color.previewDetail)
                        .frame(minWidth:48,alignment:.trailing)
                }.fixedSize().monospacedDigit()
            }.buttonStyle(PreviewHover())
                .help(slice.key==nil ? kind.page.localizedTitle:PreviewPage.activity.localizedTitle)
                .accessibilityLabel((slice.key==nil ? kind.page.localizedTitle:PreviewPage.activity.localizedTitle)+" · "+slice.label+" · "+AppLanguage.tokens(slice.value))
        }.font(ToukenType.action).onHover{setHover($0,slice.id)}
        if let key=slice.key {
            actions.rankActions(kind:kind,key:key,model:model,amount:slice.value)
        } else {actions}

    }
}

private struct RankArc: Shape {
    let start: Double
    let end: Double
    let emphasized: Bool

    func path(in rect: CGRect) -> Path {
        let d = min(rect.width, rect.height)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let a = Angle.degrees(start * 360 - 90), b = Angle.degrees(end * 360 - 90)
        let inset: CGFloat = emphasized ? 0.012 : 0
        var p = Path()
        p.addArc(center: center, radius: d * (0.46 + inset), startAngle: a, endAngle: b, clockwise: false)
        p.addArc(center: center, radius: d * (0.35 - inset), startAngle: b, endAngle: a, clockwise: true)
        p.closeSubpath()
        return p
    }
}
