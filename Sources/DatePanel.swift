import SwiftUI

extension RecentRange {
    // Manual mode keeps the scan cutoff even after midnight. Never call
    // that date "Today" unless it still matches the local calendar.
    func displayTitle(through end:Date,at now:Date)->String {
        let c=calendar
        if c.isDate(end,inSameDayAs:now) {return localizedTitle}
        let format=c.isDate(end,equalTo:now,toGranularity:.year) ? "Md":"yMd"
        switch self {
        case .today:return usageDate(end,format)
        case .last24Hours:return L("24 小时 · ","24h · ")+usageDate(end,format)
        case .week:return L("7 天","7 days")
        case .month:return L("30 天","30 days")
        case .year:return localText(end,L("yyyy 年","yyyy"))
        case .lifetime:return localizedTitle
        }
    }
}

// Keep an unapplied selection local to the popover. Presets retain their
// rolling behavior, while two picked dates always form a frozen interval.
struct DateDraft {
    private enum Choice {
        case original, preset(RecentRange), custom(Date,Date)
    }
    private let model:Model
    private var choice=Choice.original
    private var navigation:Date?
    private(set) var choosingEnd=false
    init(_ model:Model) {self.model=model}

    // A scan may roll over to a new year or extend All Time while this
    // panel is open. Only an explicit custom selection owns fixed dates.
    var preset:RecentRange? {
        switch choice {
        case .original:return RecentRange.allCases.first{$0.matches(model)}
        case .preset(let item):return item
        case .custom:return nil
        }
    }
    var range:PeriodRange {
        switch choice {
        case .original:return model.periodRange
        case .preset(let item):
            let s=model.snapshot
            return PeriodRange(index:item.period,end:s.captured,oldestDay:s.oldestDay)
        case .custom(_,let end):return PeriodRange(index:2,end:end,customDays:count)
        }
    }
    var first:Date {
        if case .custom(let start,_)=choice {return start}
        return calendar.startOfDay(for:range.start)
    }
    var last:Date {
        if case .custom(_,let end)=choice {return end}
        return range.lastDay
    }
    var cursor:Date {navigation ?? last}
    var count:Int {(calendar.dateComponents([.day],from:first,to:last).day ?? 0)+1}
    var valid:Bool {first<=last}
    mutating func custom() {
        choice = .custom(first,last)
        choosingEnd=false
    }
    mutating func choose(_ item:RecentRange) {
        choice = .preset(item)
        navigation=nil
        choosingEnd=false
    }
    mutating func edit(_ value:Date,start:Bool) {
        let day=calendar.startOfDay(for:value)
        choice = start ? .custom(day,last):.custom(first,day)
        navigation=day
        choosingEnd=false
    }
    mutating func pick(_ date:Date,through today:Date) {
        let day=calendar.startOfDay(for:date)
        guard day<=today else {return}
        let anchor=choosingEnd ? first:day
        choice = .custom(min(anchor,day),max(anchor,day))
        navigation=day
        choosingEnd.toggle()
    }
    mutating func move(_ distance:Int,unit:Calendar.Component,through today:Date) {
        guard let next=calendar.date(byAdding:unit,value:distance,to:cursor),
              calendar.component(.era,from:next)==1 else {return}
        navigation=min(today,next)
    }
    func apply() {
        switch choice {
        case .original:return
        case .preset(let item):item.select(in:model)
        case .custom(let start,let end):
            if valid {model.showInterval(from:start,through:end)}
        }
    }
}

// ISO fields keep both endpoints stable while editing. Never let Calendar
// normalize an invalid day (e.g. February 30) into the following month.
struct CivilDateField:View {
    let label:String,id:String,through:Date
    @Binding var date:Date
    @Binding var inputs:[String:String]
    @FocusState private var focused:Bool

    static func parse(_ string:String,through:Date)->Date? {
        let fields=string.trimmingCharacters(in:.whitespacesAndNewlines)
            .split(omittingEmptySubsequences:false,whereSeparator:{ $0=="-" || $0=="/" })
        guard fields.count==3,fields[0].count==4,(1...2).contains(fields[1].count),(1...2).contains(fields[2].count),
              let year=Int(fields[0]),year>0,let month=Int(fields[1]),let day=Int(fields[2]) else {return nil}
        let c=calendar
        let parts=DateComponents(year:year,month:month,day:day)
        guard parts.isValidDate(in:c),let value=c.date(from:parts),value<=through else {return nil}
        return value
    }
    static var hint:String {L("请按 YYYY-MM-DD 输入有效日期，不能晚于最近读取日","Enter a valid YYYY-MM-DD date up to the last scan")}
    var body:some View {
        let invalid=inputs[id].map{Self.parse($0,through:through)==nil} ?? false
        let binding=Binding<String>(get:{inputs[id] ?? localText(date,"yyyy-MM-dd")},set:{ text in
            inputs[id]=text
            if let value=Self.parse(text,through:through) {date=value}
        })
        let shape=RoundedRectangle(cornerRadius:7,style:.continuous)
        return TextField("YYYY-MM-DD",text:binding)
            .textFieldStyle(.plain).font(ToukenType.body.monospacedDigit())
            .multilineTextAlignment(.center).frame(width:108,height:28)
            .background(shape.fill(Color.primary.opacity(0.035)))
            .overlay(shape.strokeBorder(invalid ? .red:focused ? Color.accentColor:Color.primary.opacity(0.14),lineWidth:focused ? 1.5:1))
            .focused($focused)
            .onChange(of:focused) {if !focused && !invalid {inputs[id]=nil}}
            .accessibilityLabel(label).accessibilityIdentifier(id)
            .accessibilityHint(Self.hint)
    }
}

struct IntervalEditor:View {
    let model:Model
    @Environment(\.dismiss) private var dismiss
    @State private var draft:DateDraft
    @FocusState private var focused:Bool
    @State private var hover:Date?
    @State private var inputs=[String:String]()
    private var validDates:Bool {inputs.values.allSatisfy{CivilDateField.parse($0,through:today) != nil}}
    private let cellWidth:CGFloat=42
    private let cellHeight:CGFloat=34
    private let blue=Color.adaptive(0x1264cd,0x1665cd)
    private let tint=Color.adaptive(0x105fc1,0x82bcff)
    private var today:Date {calendar.startOfDay(for:model.snapshot.captured)}
    private var month:DateInterval {calendar.dateInterval(of:.month,for:draft.cursor)!}
    private var noHistory:Bool {draft.preset == .lifetime && model.snapshot.isEmpty}

    init(model:Model) {
        self.model=model
        _draft=State(initialValue:DateDraft(model))
    }
    private func shortcut(_ item:RecentRange?,at now:Date)->some View {
        let active=draft.preset==item
        return Button {
            inputs.removeAll()
            if let item {draft.choose(item)}
            else {draft.custom();focused=true}
        } label:{
            HStack(spacing:8) {
                Text(item?.displayTitle(through:model.snapshot.captured,at:now) ?? L("自定义","Custom range"))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength:0)
                if active {
                    Image(systemName:"checkmark").font(.system(size:11,weight:.bold)).foregroundStyle(tint)
                }
            }.padding(.horizontal,11).frame(height:32)
        }.buttonStyle(PreviewHover(active:active))
            .accessibilityAddTraits(active ? .isSelected:[])
            .accessibilityIdentifier("interval."+(item.map{String(describing:$0)} ?? "custom"))
    }
    private func sidebar(at now:Date)->some View {
        VStack(spacing:3) {
            ForEach(RecentRange.allCases,id:\.self) {shortcut($0,at:now)}
            shortcut(nil,at:now)
            Spacer(minLength:10)
            Divider().padding(.horizontal,8)
            Button {
                model.ui.comparisonDraft=draft.range
                dismiss()
                model.ui.comparing=true
            } label:{
                HStack(spacing:6) {
                    Image(systemName:"rectangle.split.2x1")
                    Text(L("对比时段…","Compare periods…")).fixedSize()
                }.frame(maxWidth:.infinity,minHeight:34)
            }.buttonStyle(PreviewHover()).disabled(!draft.valid || !validDates)
                .accessibilityIdentifier("compare.open")
        }.font(ToukenType.action).frame(width:164).padding(10)
            .background(.primary.opacity(0.028))
    }
    private func moveButton(_ distance:Int,unit:Calendar.Component,title:String)->some View {
        let year=unit == .year
        let icon=(distance>0 ? "chevron.right":"chevron.left")+(year ? ".2":"")
        return Button {draft.move(distance,unit:unit,through:today)} label:{
            Image(systemName:icon).font(.system(size:12,weight:.semibold)).frame(width:30,height:30)
        }.buttonStyle(PreviewHover(pill:true))
            .disabled(distance>0 && calendar.isDate(today,equalTo:draft.cursor,toGranularity:unit))
            .help(title).accessibilityLabel(title)
    }
    private var heading:some View {
        HStack(spacing:2) {
            moveButton(-1,unit:.year,title:L("上一年","Previous year"))
            moveButton(-1,unit:.month,title:L("上个月","Previous month"))
            Text(usageDate(draft.cursor,"yMMMM")).font(ToukenType.panelTitle)
                .frame(maxWidth:.infinity).accessibilityAddTraits(.isHeader)
            moveButton(1,unit:.month,title:L("下个月","Next month"))
            moveButton(1,unit:.year,title:L("下一年","Next year"))
        }
    }
    private func dayCell(_ day:Date,isToday:Bool,first:Date,last:Date,cursorDay:Date)->some View {
        let active = !noHistory && day>=first && day<=last
        let start=active && day==first,end=active && day==last
        let endpoint=start || end
        let cursor=focused && cursorDay==day
        let label=usageDate(day,"yMMMMEEEEd")
        let status = start && end ? L("所选日期","Selected date"):start ? L("开始日期","Start date"):end ? L("结束日期","End date"): ""
        return Button {
            inputs.removeAll()
            draft.pick(day,through:today)
            focused=true
        } label:{
            ZStack {
                if active {
                    HStack(spacing:0) {
                        Rectangle().fill(start ? Color.clear:tint.opacity(0.16))
                        Rectangle().fill(end ? Color.clear:tint.opacity(0.16))
                    }.frame(height:28)
                }
                Circle().fill(endpoint ? blue:day==hover ? Color.primary.opacity(0.08):Color.clear)
                    .frame(width:30,height:30)
                Text(String(calendar.component(.day,from:day)))
                    .font(.system(size:13,weight:isToday || endpoint ? .semibold:.regular).monospacedDigit())
                    .foregroundStyle(endpoint ? Color.white:isToday ? tint:Color.previewInk)
                    .offset(y:isToday ? -1:0)
                if isToday {
                    Circle().fill(endpoint ? Color.white:tint).frame(width:3,height:3).offset(y:10)
                }
                if cursor {
                    Circle().strokeBorder(tint,lineWidth:1.5).frame(width:34,height:34)
                }
            }.frame(width:cellWidth,height:cellHeight).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(day>today)
            .onHover {over in
                if over && day<=today {hover=day}
                else if hover==day {hover=nil}
            }
            .accessibilityLabel((isToday ? L("今天，","Today, "):"")+label)
            .accessibilityValue(status)
            .accessibilityAddTraits(active ? .isSelected:[])
            .accessibilityHint(draft.choosingEnd ? L("选择结束日期","Select the end date"):L("选择开始日期","Select the start date"))
            .accessibilityIdentifier("interval.day."+localText(day,"yyyy-MM-dd"))
    }
    private func grid(at now:Date)->some View {
        let c=calendar, start=month.start
        let wallDay=c.startOfDay(for:now),first=draft.first,last=draft.last,cursor=draft.cursor
        let weekStart=Calendar.current.firstWeekday
        let offset=(c.component(.weekday,from:start)-weekStart+7)%7
        let days=c.range(of:.day,in:.month,for:start)!.count
        let weekday=AppLanguage.isChinese ? ["日","一","二","三","四","五","六"]:["Su","Mo","Tu","We","Th","Fr","Sa"]
        return VStack(spacing:0) {
            HStack(spacing:0) {
                ForEach(0..<7,id:\.self) { column in
                    Text(weekday[(column+weekStart-1)%7]).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        .frame(width:cellWidth,height:26)
                }
            }.accessibilityHidden(true)
            ForEach(0..<6,id:\.self) { row in
                HStack(spacing:0) {
                    ForEach(0..<7,id:\.self) { col in
                        let i=row*7+col-offset
                        if i>=0 && i<days,let day=c.date(byAdding:.day,value:i,to:start) {
                            dayCell(day,isToday:day==wallDay,first:first,last:last,cursorDay:cursor)
                        } else {Color.clear.frame(width:cellWidth,height:cellHeight)}
                    }
                }
            }
        }.focusable().focusEffectDisabled().focused($focused)
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("interval.calendar")
            .onKeyPress(keys:[.leftArrow,.rightArrow,.upArrow,.downArrow,.space,.return]) { key in
                switch key.key {
                case .leftArrow:draft.move(-1,unit:.day,through:today)
                case .rightArrow:draft.move(1,unit:.day,through:today)
                case .upArrow:draft.move(-7,unit:.day,through:today)
                case .downArrow:draft.move(7,unit:.day,through:today)
                default:inputs.removeAll();draft.pick(draft.cursor,through:today)
                }
                return .handled
            }
    }
    private func dateField(start:Bool)->some View {
        let label=start ? L("开始日期","Start date"):L("结束日期","End date")
        return CivilDateField(label:label,id:start ? "interval.start":"interval.end",through:today,
                              date:Binding(get:{start ? draft.first:draft.last},set:{draft.edit($0,start:start)}),
                              inputs:$inputs)
    }
    private var footer:some View {
        HStack(spacing:8) {
            if !validDates {
                Text(CivilDateField.hint).foregroundStyle(Color.red).fixedSize(horizontal:false,vertical:true)
            } else if !draft.valid {
                Text(L("结束日期不能早于开始日期","End date must be on or after start date")).foregroundStyle(Color.red)
            } else if noHistory {
                Text(L("尚无记录","No records"))
            } else if draft.range.isLast24Hours {
                Text(draft.range.caption).monospacedDigit().lineLimit(1)
            } else {
                Text(draft.range.caption)
                Text("·")
                Text(L("\(draft.count.formatted()) 天",AppLanguage.count(draft.count.formatted(),"day")))
                    .foregroundStyle(Color.previewDetail)
            }
            Spacer(minLength:2)
            Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                .buttonStyle(PreviewAction()).accessibilityIdentifier("interval.cancel")
            Button(L("应用","Apply")){
                draft.apply()
                dismiss()
            }.disabled(!draft.valid || !validDates).keyboardShortcut(.defaultAction)
                .buttonStyle(PreviewAction(primary:true)).accessibilityIdentifier("interval.apply")
        }.font(ToukenType.body).padding(.horizontal,16).frame(height:58)
    }
    var body:some View {
        TimelineView(.everyMinute) {tick in content(at:tick.date)}
    }
    private func content(at now:Date)->some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                sidebar(at:now)
                Divider()
                VStack(spacing:6) {
                    heading
                    grid(at:now)
                    HStack(spacing:10) {
                        dateField(start:true)
                        Image(systemName:"arrow.right").foregroundStyle(Color.previewDetail).accessibilityHidden(true)
                        dateField(start:false)
                    }
                    Text(draft.range.isLast24Hours ? L("按实际经过的 24 小时统计","24 hours ending at the time shown below") : draft.choosingEnd ? L("选择结束日期，或直接应用单日","Choose an end date or apply a single day"):L("点选起止日期，或直接输入","Select two days or enter dates above"))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }.padding(16)
            }.fixedSize(horizontal:false,vertical:true)
            Divider()
            footer
        }.frame(width:511)
    }
}
