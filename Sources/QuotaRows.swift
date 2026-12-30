import SwiftUI

/// Keep the visual order stable when percentages cross. The status item
/// continues to use the lowest current value from Model.allowances.
struct QuotaEntry:Identifiable {
    let value:AllowanceValue
    var id:String {value.key}

    static func percent(_ remaining:Double,threshold:Int)->String {
        let text=menuPercent(remaining)
        // An exact threshold and a slightly higher balance can round to the
        // same label. Keep the comparison used for alerts authoritative.
        if !isLow(remaining,threshold:threshold),text == menuPercent(limit(threshold)) {return ">"+text}
        return text
    }
    static func remainingText(_ remaining:Double,threshold:Int?=nil)->String {
        if remaining == 0 {return L("已用完","Used up")}
        let value=threshold.map{percent(remaining,threshold:$0)} ?? menuPercent(remaining)
        return L("剩 "+value,value+" left")
    }
    static func lowText(_ remaining:Double)->String {
        if remaining==0 {return remainingText(remaining)}
        let amount=menuPercent(remaining)
        return L("仅剩 "+amount,"Only "+amount+" left")
    }
    @MainActor var macThreshold:Int {
        QuotaAlerts.shared.macThreshold(value,defaultValue:MacMenuPreferences.shared.threshold)
    }
    @MainActor var label:String {
        Self.remainingText(value.remaining,threshold:value.verifiedAccount ? macThreshold:nil)
    }
    @MainActor var percentage:String {
        value.verifiedAccount ? Self.percent(value.remaining,threshold:macThreshold) : menuPercent(value.remaining)
    }
    @MainActor var status:String {low ? Self.lowText(value.remaining):label}
    @MainActor func readingLabel(at now:Date,action:String?=nil)->String {
        let account:String?=value.verifiedAccount ? nil:L("账户未核实","Account unverified")
        let reset=value.reset.map{menuResetTime($0,relativeTo:now)} ?? L("重置时间未知","Reset time unknown")
        let title=value.client == ProviderQuery.Provider.go.client ? L("OpenCode Go（单独授权）","OpenCode Go (separate account)"):quotaTitle(value.client)
        let components:[String?]=[title,value.period,account,status,reset,action]
        return components.compactMap{$0}.joined(separator:L("，",", "))
    }
    private static func limit(_ threshold:Int)->Double {
        // With notifications off, keep a visual cue without scheduling an alert.
        Double(threshold > 0 ? threshold : 10)/100
    }
    static func isLow(_ remaining:Double,threshold:Int)->Bool {
        // Decimal caps such as 1.1 with 0.99 used can land a few binary
        // rounding units above 10%. Do not round to the displayed percent.
        remaining <= limit(threshold)+2*Double.ulpOfOne
    }
    func isLow(threshold:Int)->Bool {
        value.verifiedAccount && Self.isLow(value.remaining,threshold:threshold)
    }
    @MainActor var low:Bool {isLow(threshold:macThreshold)}
    static let lowInk = Color(nsColor:NSColor(name:nil){ a in
        a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ? NSColor(srgbRed:1,green:0.68,blue:0.31,alpha:1)
            : NSColor(srgbRed:0.57,green:0.28,blue:0.03,alpha:1)
    })
    var concisePeriod:String {
        switch value.period {
        case "Weekly quota":return "Weekly"
        case "Monthly quota":return "Monthly"
        case "Daily quota":return "Daily"
        case "5-hour quota":return "5 hours"
        default:return value.period
        }
    }
    func countdown(at now:Date)->String {
        guard let reset=value.reset else {return L("重置时间未知","Reset time unknown")}
        let seconds=reset.timeIntervalSince(now)
        if seconds<=0 {return L("已到重置时间","Reset due")}
        if seconds<60 {return L("不足1分钟后重置","Resets in <1m")}
        let duration=menuRemaining(seconds)
        return L(duration.replacingOccurrences(of:" ",with:"")+"后重置",
                 "Resets in "+duration.replacingOccurrences(of:" min",with:"m"))
    }
    static func ordered(_ current:[AllowanceValue])->[QuotaEntry] {
        current.map(QuotaEntry.init).sorted {
            let a=$0.value,b=$1.value
            if a.client != b.client {return a.client < b.client}
            if a.minutes != b.minutes {return a.minutes < b.minutes}
            return a.period < b.period
        }
    }
}

struct QuotaGroup:Identifiable {
    let id:Int
    let periods:[QuotaEntry]
    static func grouped(_ entries:[QuotaEntry])->[Self] {
        let byTool=Dictionary(grouping:entries,by:{$0.value.client})
        return byTool.keys.sorted().map {Self(id:$0,periods:byTool[$0] ?? [])}
    }
}

struct QuotaWarning:View {
    let empty:Bool
    var body:some View {
        Image(systemName:empty ? "exclamationmark.octagon.fill":"exclamationmark.triangle.fill")
            .symbolRenderingMode(.monochrome).font(.system(size:11,weight:.semibold))
            .foregroundStyle(QuotaEntry.lowInk).accessibilityHidden(true)
    }
}

extension View {
    @ViewBuilder func quotaWarning(low:Bool,empty:Bool,x:CGFloat,y:CGFloat)->some View {
        if low {
            // Punch out only the underlying ring or logo. The gap and the
            // symbol's counter show the real translucent panel material.
            self.overlay(alignment:.topTrailing) {
                Circle().fill(.black).frame(width:16,height:16)
                    .blendMode(.destinationOut).offset(x:x,y:y)
            }.compositingGroup()
                .overlay(alignment:.topTrailing) {
                    QuotaWarning(empty:empty).frame(width:16,height:16).offset(x:x,y:y)
                }
        } else {self}
    }
}

struct QuotaRow:View {
    let entry:QuotaEntry
    let now:Date
    let ui:PreviewUI
    var narrow=false
    var showTool=false
    var separateReset=false
    var reserveExtraLine=false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    private var w:AllowanceValue {entry.value}
    private var accent:Color {entry.low ? QuotaEntry.lowInk:ui.chartTint}
    private var motion:Animation? {reduce || ui.reduce ? nil:ToukenMotion.disclosure}
    private var remaining:CGFloat {CGFloat(max(0,min(1,w.remaining)))}
    private var percent:some View {
        let text=L("剩余 "+entry.percentage,entry.percentage+" left")
        return Text(text).font(.system(size:narrow ? 13:15,weight:.semibold))
            .foregroundStyle(entry.low ? accent : Color.previewInk).fixedSize()
            .contentTransition(reduce || ui.reduce ? .identity:.numericText())
    }
    private var track:Color {Color.primary.opacity(contrast == .increased ? 0.25:0.12)}
    private var ring:some View {
        let diameter:CGFloat=narrow ? 32:40
        return ZStack {
            Circle().stroke(track,lineWidth:4)
            Circle().trim(from:0,to:remaining)
                .stroke(accent,style:StrokeStyle(lineWidth:4,lineCap:.round))
                .rotationEffect(.degrees(-90)).animation(motion,value:remaining)
            ToolMark(client:w.client,size:(narrow ? ToolSize.compact:ToolSize.row).rawValue)
        }.frame(width:diameter,height:diameter).padding(2)
            .quotaWarning(low:entry.low,empty:w.remaining==0,x:2,y:-2).accessibilityHidden(true)
    }
    @ViewBuilder private var info:some View {
        let name=quotaTitle(w.client)
        let reset=entry.countdown(at:now)
        VStack(alignment:.leading,spacing:4) {
            HStack(alignment:.firstTextBaseline,spacing:4) {
                if showTool {
                    Text(name).font(.system(size:narrow ? 13:14,weight:.semibold))
                        .lineLimit(2).minimumScaleFactor(0.88)
                }
                if !narrow || !showTool {
                    Text((showTool ? "· ":"")+w.period)
                        .font(.system(size:showTool ? 12:13,weight:.medium))
                        .foregroundStyle(showTool ? Color.previewDetail:.primary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:0)
                percent
            }
            if narrow {
                if separateReset {
                    if showTool {Text(entry.concisePeriod).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
                    Text(reset).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                } else {
                    Text((showTool ? entry.concisePeriod+" · ":"")+reset)
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            } else {
                HStack(spacing:5) {
                    Text(reset)
                    Spacer(minLength:0)
                    if let date=w.reset {
                        Text(usageStamp(date,reference:now,includeDay:true,includeYear:true)).fixedSize()
                    }
                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }

        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:narrow ? 8:12) {
                if ui.quotaRings {ring}
                else if showTool {
                    ToolMark(client:w.client,size:ToolSize.row.rawValue)
                        .quotaWarning(low:entry.low,empty:w.remaining==0,x:7,y:-7)
                } else if entry.low {QuotaWarning(empty:w.remaining==0)}
                info
            }
            if !ui.quotaRings {
                GeometryReader { bar in
                    Capsule().fill(track)
                    Capsule().fill(accent).frame(width:bar.size.width*remaining)
                        .animation(motion,value:remaining)
                }.frame(height:5).accessibilityHidden(true)
            }
        }.monospacedDigit().frame(maxWidth:.infinity,minHeight:reserveExtraLine ? 63:44,alignment:.leading)
         .fixedSize(horizontal:false,vertical:true)
         #if QUOTA_LAYOUT_TEST
         .background(QuotaProbe(key:entry.id))
         #endif
         .accessibilityElement(children:.ignore)
         .accessibilityIdentifier("quota.row."+w.key)
         .accessibilityLabel(entry.readingLabel(at:now))
    }
}

struct QuotaList:View {
    let entries:[QuotaEntry]
    let now:Date
    let ui:PreviewUI
    var narrow=false
    var actionLabel=L("查看额度详情","View quota details")
    let action:()->Void
    var groups:[QuotaGroup] {QuotaGroup.grouped(entries)}
    @State private var width:CGFloat=0
    // Pick one layout for all meters including when a legacy scroller takes
    // part of the column. A longer reset must not change the date format.
    static func wraps(_ entries:[QuotaEntry],at now:Date,width:CGFloat,rings:Bool)->Bool {
        let available=width-(rings ? 44:26)
        let font=NSFont.monospacedDigitSystemFont(ofSize:12,weight:.regular)
        return entries.contains {entry in
            let text=entry.concisePeriod+" · "+entry.countdown(at:now)
            return ceil((text as NSString).size(withAttributes:[.font:font]).width)>available
        }
    }
    private func button(_ entry:QuotaEntry,wrap:Bool)->some View {
        let value=entry.value
        let reset=value.reset.map{menuResetTime($0,relativeTo:now)} ?? L("重置时间未知","Reset time unknown")
        let title=quotaTitle(value.client)+" · "+value.period
        let help=title+" · "+entry.status+"\n"+reset
        return Button(action:action) {
            // With two accounts the native scroller's gutter must not, by
            // itself, force an extra line and keep that same scroller open.
            // Longer labels still grow naturally. Reserve room in long lists.
            QuotaRow(entry:entry,now:now,ui:ui,narrow:narrow,showTool:true,separateReset:wrap,
                     reserveExtraLine:narrow && width<179 && entries.count>2)
                .contentShape(Rectangle()).help(help).accessibilityHidden(true)
        }.buttonStyle(.plain).id("quota."+value.key)
            // Only the button speaks. Its row tooltip must not replace the
            // action in AXHelp or cause the balances to be announced twice.
            .accessibilityIdentifier("quota.row."+value.key)
            .accessibilityLabel(entry.readingLabel(at:now,action:actionLabel))
    }
    var body:some View {
        let tools=groups
        let split=narrow && Self.wraps(entries,at:now,width:width,rings:ui.quotaRings)
        VStack(alignment:.leading,spacing:narrow ? 7:9) {
            ForEach(tools) { group in
                if group.id != tools.first?.id {Divider()}
                VStack(spacing:narrow ? 8:12) {
                    ForEach(group.periods) {entry in button(entry,wrap:split)}
                }.accessibilityIdentifier("quota.group.\(group.id)")
            }
        }.fixedSize(horizontal:false,vertical:true)
         .onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) {width=$0}
    }
}

/// Fade only the clipped edges. A single scroll view remains responsible for
/// the wheel, keyboard focus, and VoiceOver scrolling.
struct ScrollEdgeCue:ViewModifier {
    @State private var clipped:Edge.Set = []
    func body(content:Content)->some View {
        content
            .scrollIndicatorsFlash(trigger:clipped.isEmpty)
            .onScrollGeometryChange(for:Edge.Set.self) { metrics in
                var edges:Edge.Set = []
                if metrics.visibleRect.minY > 1 {edges.insert(.top)}
                if metrics.contentSize.height - metrics.visibleRect.maxY > 1 {edges.insert(.bottom)}
                return edges
            } action:{_,edges in clipped=edges}
            .mask {
                VStack(spacing:0) {
                    if clipped.contains(.top) {
                        LinearGradient(colors:[.clear,.black],startPoint:.top,endPoint:.bottom).frame(height:14)
                    }
                    Color.black
                    if clipped.contains(.bottom) {
                        LinearGradient(colors:[.black,.clear],startPoint:.top,endPoint:.bottom).frame(height:20)
                    }
                }
            }
    }
}

/// Keep navigation and Settings pinned. The tools and their quotas share a
/// single wheel target so a tall quota card cannot obscure connected accounts.
struct SidebarScroll<Content:View>:View {
    @ViewBuilder let content:()->Content
    var body:some View {
        GeometryReader { frame in
            ScrollView {
                VStack(spacing:0) {content()}
                    .frame(maxWidth:.infinity,minHeight:frame.size.height,alignment:.top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(ScrollEdgeCue())
            .accessibilityLabel(L("工具与剩余额度","Tools and remaining quota"))
            .accessibilityIdentifier("quota.scroll")
        }
    }
}
