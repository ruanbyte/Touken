import SwiftUI

// PlotSeries owns the local calendar, including skipped and repeated hours.
// Reuse its boundaries, never its amounts: the overview intentionally ignores
// a time filter when it builds the chart. Only allocate cells with records.
struct SessionTimeline {
    typealias Values = [Int:UsageSum]
    let bins:[PlotBin]
    let hourly:Bool
    let rolling:Bool
    let monthly:Bool
    let axisLabels:[String]
    let unitTitle:String
    private(set) var columns:[RankTotals]
    private(set) var rows=[String?:Values]()
    private(set) var costs=[String?:[Int:PreviewQuery.Cost]]()
    private(set) var archived=UsageSum([],net:false)
    private(set) var ceiling=0
    private var index:Int

    init(_ plots:PlotSeries?) {
        hourly=plots?.period == 0
        rolling=plots?.rolling == true
        // Keep the same interval boundaries as Overview. Daily heat cells
        // collapse to subpixel targets in narrow year and long custom views.
        monthly=plots?.period == 3
        bins=plots?.bars ?? []
        unitTitle=hourly ? L("每小时用量","Hourly usage") : plots?.trendTitle ?? L("每日用量","Daily usage")
        axisLabels=bins.map(\.label)
        columns=Array(repeating:RankTotals(),count:bins.count)
        index=bins.count-1
    }

    mutating func record(_ event:Event,net:Bool,pricing:CostContext?=nil) {
        let amount=event.amount(net:net)
        if event.row.archiveTime {
            archived.add(amount)
            return
        }
        guard index>=0 else {return}
        // Events usually arrive newest first. Keep a cursor for a dense
        // hour, and locate another interval without formatting a timestamp.
        let date=event.row.date
        if !bins[index].interval.contains(date) {
            var lower=0, upper=bins.count
            while upper>lower {
                let mid=(upper+lower)/2
                if bins[mid].interval.upperBound<=date {lower=mid+1}
                else {upper=mid}
            }
            guard lower<bins.count,bins[lower].interval.contains(date) else {return}
            index=lower
        }
        let key=event.conversation
        rows[key,default:[:]][index,default:UsageSum([],net:net)].add(amount)
        columns[index].add(event.row,amount:amount,pricing:pricing)
        if let pricing {
            // Keep the selected cell scoped to both the session and the time bin.
            // Rows without an individual timestamp were already excluded above.
            var cost=costs[key]?[index]
            pricing.add(event.row,to:&cost)
            costs[key,default:[:]][index]=cost
        }
        ceiling=max(ceiling,rows[key]?[index]?.total ?? 0)
    }

    func selection(_ interval:Range<Date>?)->Int? {
        guard let interval else {return nil}
        return bins.firstIndex{$0.interval==interval}
    }

    func fraction(_ sum:UsageSum)->Double? {
        guard sum.known>0 else {return nil}
        return ceiling>0 ? Double(sum.total)/Double(ceiling):0
    }

    static func hit(_ x:CGFloat,width:CGFloat,count:Int)->Int? {
        guard width>0,count>0,x>=0,x<width else {return nil}
        return min(count-1,Int(x/width*CGFloat(count)))
    }
}

// Keep transient pointer changes local to the graph. In particular, moving
// across the axis must not sort the session list or rebuild turn evidence.
@Observable final class SessionTimelineCursor {
    var hover:Int?
    var keyboard:Int?
    func valid(in chart:SessionTimeline)->Int? {
        guard let current=hover ?? keyboard,chart.bins.indices.contains(current) else {return nil}
        return current
    }
}

struct SessionTimelineStrip:View {
    let model:Model,chart:SessionTimeline,cursor:SessionTimelineCursor
    // nil draws the shared time axis. An empty dictionary draws a silent row.
    let values:SessionTimeline.Values?
    var unassigned=false

    private var selected:Int? {chart.selection(model.ui.sessions.timeline)}
    private var inspected:Int? {cursor.valid(in:chart)}
    private var descriptionText:String {
        guard let i=inspected ?? selected else {
            return L("点选一列查看这个时段，再点一次取消。","Click a column to inspect it. Click again to clear.")
        }
        let sum=values.map{$0[i] ?? UsageSum([],net:false)} ?? UsageSum(totals:chart.columns[i])
        return chart.bins[i].title+" · "+sum.exact
    }

    var body:some View {
        let active=selected,preview=inspected
        let accent=unassigned ? Color.previewDetail:model.ui.chartTint
        let ink=model.ui.linkTint
        GeometryReader { proxy in
            Canvas { context,size in
                guard !chart.bins.isEmpty else {return}
                let pitch=size.width/CGFloat(chart.bins.count)
                let stride=max(1,Int(ceil((chart.hourly && !chart.rolling ? 25:47)/max(pitch,0.5))))
                var labelEnd = -CGFloat.infinity
                for i in chart.bins.indices {
                    let x=CGFloat(i)*pitch
                    let center=x+pitch/2
                    let rect=CGRect(x:x,y:0,width:pitch,height:size.height)
                    let chosen=i==active,pointed=i==preview
                    if chosen || pointed {
                        context.fill(Path(rect),with:.color(ink.opacity(chosen ? 0.16:0.08)))
                        if chosen {
                            let edge=CGRect(x:x,y:0,width:pitch,height:2)
                            if values==nil {context.fill(Path(edge),with:.color(ink))}
                        }
                    }
                    guard let values else {
                        if i.isMultiple(of:stride) {
                            let label=Text(verbatim:chart.axisLabels[i])
                                .font(ToukenType.detail.monospacedDigit())
                                .foregroundColor(chosen ? ink:.previewDetail)
                            let text=context.resolve(label)
                            let half=text.measure(in:size).width/2
                            let position=min(size.width-half,max(half,center))
                            if position-half >= labelEnd+3 {
                                labelEnd=position+half
                                context.draw(text,at:CGPoint(x:position,y:size.height/2))
                            }
                        }
                        continue
                    }
                    if i.isMultiple(of:stride) && i>0 {
                        let tick=CGRect(x:center.rounded(),y:6,width:1,height:size.height-12)
                        context.fill(Path(tick),with:.color(Color.primary.opacity(0.07)))
                    }
                    guard let sum=values[i] else {continue}
                    let color=accent.opacity(active == nil || chosen ? 1:0.48)
                    let bottom=size.height-8
                    let width=min(36,max(0.75,pitch*0.65))
                    let labelFits=pitch>=49
                    if let fraction=chart.fraction(sum),fraction>0 {
                        let height=max(2,(bottom-(labelFits ? 20:8))*fraction)
                        let bar=CGRect(x:center-width/2,y:bottom-height,width:width,height:height)
                        let radius=min(3,width/2,height/2)
                        context.fill(Path(roundedRect:bar,cornerRadius:radius),with:.color(color))
                    } else if sum.complete {
                        let dash=CGRect(x:center-width/2,y:bottom-1,width:width,height:1)
                        context.fill(Path(dash),with:.color(color))
                    }
                    if labelFits || !sum.complete {
                        let label=Text(verbatim:labelFits ? sum.display:"?")
                            .font(.system(size:11,weight:.medium).monospacedDigit())
                            .foregroundColor(Color.previewInk)
                        if pitch>=10 {
                            context.draw(label,at:CGPoint(x:center,y:11))
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(point)=phase {
                    cursor.hover=SessionTimeline.hit(point.x,width:proxy.size.width,count:chart.bins.count)
                } else {cursor.hover=nil}
            }
            .onTapGesture { point in
                guard let i=SessionTimeline.hit(point.x,width:proxy.size.width,count:chart.bins.count) else {return}
                cursor.keyboard=nil
                choose(i)
            }
        }.help(descriptionText)
    }

    func choose(_ i:Int) {
        guard chart.bins.indices.contains(i) else {return}
        model.ui.sessions.timeline = selected==i ? nil:chart.bins[i].interval
    }
}

// One keyboard target for the entire chart, including a full year. Each
// session's accessible reading follows the selected column.
struct SessionTimelineHeader:View {
    let model:Model,chart:SessionTimeline,cursor:SessionTimelineCursor
    let left,right:CGFloat
    let showsShare:Bool
    @FocusState private var focused:Bool
    private var selected:Int? {chart.selection(model.ui.sessions.timeline)}
    private var current:Int? {cursor.valid(in:chart) ?? selected}
    private var target:Int {current ?? chart.columns.firstIndex{$0.count>0} ?? 0}
    @Environment(\.showsUsageCosts) private var showsCosts
    private var title:String {chart.unitTitle}
    private func columnValue(_ i:Int)->String {
        let usage=UsageSum(totals:chart.columns[i]).exact
        guard showsCosts,!model.privacy,let cost=chart.columns[i].cost else {return usage}
        return usage+" · "+cost.explanation
    }
    private var helpText:String {
        L("点选一列或用左右键浏览，回车选中，再按一次取消。排序和导出仍按原范围。","Click a column or browse with the arrow keys. Return selects or clears it. Sorting and export keep the original scope.")
    }
    private func move(_ offset:Int) {
        let i=min(chart.bins.count-1,max(0,target+offset))
        cursor.hover=nil
        cursor.keyboard=i
    }
    private var axis:some View {
        let strip=SessionTimelineStrip(model:model,chart:chart,cursor:cursor,values:nil)
        return strip.frame(height:32).focusable().focused($focused)
            .onChange(of:focused) {
                cursor.keyboard=focused ? target:nil
            }
            .onKeyPress(keys:[.leftArrow,.rightArrow,.return,.space,.escape]) { key in
                guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else {return .ignored}
                switch key.key {
                case .leftArrow:move(-1)
                case .rightArrow:move(1)
                case .escape:
                    model.ui.sessions.timeline=nil
                    focused=false
                default:strip.choose(target)
                }
                return .handled
            }
            .accessibilityElement(children:.ignore)
            .accessibilityIdentifier("sessions.timeline")
            .accessibilityLabel(title)
            .accessibilityValue(chart.bins[target].title+" · "+columnValue(target))
            .accessibilityHint(helpText)
            .accessibilityAdjustableAction {move($0 == .increment ? 1:-1)}
            .accessibilityAction {strip.choose(target)}
    }
    var body:some View {
        HStack(spacing:10) {
            HStack(spacing:4) {
                if selected != nil {
                    Button {model.ui.sessions.timeline=nil} label:{Image(systemName:"xmark.circle.fill")}
                        .buttonStyle(.plain).accessibilityLabel(L("清除所选时段","Clear selected interval"))
                        .accessibilityIdentifier("sessions.timeline.clear")
                }
                if let i=selected ?? current {
                    let amount=UsageSum(totals:chart.columns[i])
                    Text(chart.bins[i].title).foregroundStyle(model.ui.linkTint).help(chart.bins[i].title)
                    Text(amount.count>0 ? amount.display:L("无记录","No records")).fontWeight(.semibold).fixedSize()
                } else {
                    Text(title).fontWeight(.medium)
                    if chart.ceiling>0 {Text("0–"+short(chart.ceiling)).foregroundStyle(Color.previewDetail)}
                }
            }.lineLimit(1).minimumScaleFactor(0.85).frame(width:left,alignment:.leading)
                .help(helpText)
            if !chart.bins.isEmpty {axis} else {Spacer(minLength:0)}
            let column=selected == nil ? L("用量","Usage"):L("所选时段","Selection")
            let priced=showsCosts && !model.privacy && chart.columns.contains{$0.cost != nil}
            Text(column + (priced ? L(" · API 估价"," · API cost"):"")+(showsShare ? L(" · 占比"," · Share"):""))
                .lineLimit(1).minimumScaleFactor(0.78)
                .foregroundStyle(Color.previewDetail).frame(width:right,alignment:.trailing)
        }
        .font(ToukenType.detail).background(Color.previewCanvas)
    }
}
