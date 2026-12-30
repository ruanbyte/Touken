import SwiftUI
import AppKit
import UsageCore

extension View {
    func menuActionIdentifier(_ id:String)->some View {
        probedAction(id,flag:"TP_RAIL_UI")
        #if MENU_BAR_TEST
            .background(MenuActionProbe(id:id))
        #endif
    }
}

// Keep the normal menu path free of engine, history and clipboard initialization.
private struct DetectionMenuStatus:View {
    @ObservedObject var session:DetectionSession
    private var title:String {
        if session.report != nil {return L("查看本次检测结果","View Detection Results")}
        if session.busy {return L("查看检测进度","View Detection Progress")}
        if session.active {
            return L("继续模型检测 · 第 \(session.current+1) 题","Resume Model Detection · Prompt \(session.current+1)")
        }
        return PreviewPage.detection.localizedTitle
    }
    var body:some View {
        Image(systemName:PreviewPage.detection.icon).frame(width:30,height:30)
            .overlay(alignment:.topTrailing) {
                if session.active {
                    Circle().fill(.tint).frame(width:6,height:6).padding(2)
                }
            }
            .accessibilityLabel(title).help(title)
    }
}

struct MenuPanel: View {
    @Bindable var model:Model
    @Bindable var selection:MenuSelection
    let maxHeight:CGFloat
    let firstOpen:Bool
    private let panelWidth:CGFloat=376
    private let panelInset:CGFloat=19
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @State private var data:MenuDataset?
    @State private var disclosed=false
    @State private var expanded=false
    @State private var showingCost=false
    @State private var allSessions=false
    @State private var session:String?
    @State private var bodyHeight:CGFloat=338
    @Namespace private var segment
    @State private var ready=false
    @State private var hover:Date?
    @State private var chartCursor:MenuBucket.Anchor?
    @FocusState private var chartFocused:Bool
    private func inspected(_ series:MenuSeries,_ data:MenuDataset)->MenuBucket? {
        if chartFocused,let chartCursor {return series.target(for:chartCursor,in:data.events)}
        return hover.flatMap {series.target($0)}
    }
    private var navigationLocked:Bool {menu.navigationLocked(model)}
    private var paused:Bool { model.rules.allSuspended != nil }
    private var pausedTool:Int? {model.pausedMenuTool(selection.tool)}
    @Environment(\.previewSolid) private var solid
    @State private var showStatus=false
    @State private var scrollPosition=ScrollPosition()
    @State private var scrollOffset:CGFloat=0
    @State private var statusReturn:CGFloat=0
    @State private var fine=false
    @FocusState private var searchFocused:Bool

    private var menu:MenuController { .shared }
    private var tint:Color { model.ui.chartTint }
    private var paper:Color { Color.previewPaper }
    private var soft:Color { Color.primary.opacity(0.055) }
    private var motion:Animation? {reduce || model.ui.reduce ? nil:ToukenMotion.disclosure}
    private var tools:[Int] {model.menuTools}
    private var slots:[Int] {menuSlots(model,visible:tools)}
    private var extraSelection:Int? {selection.tool.flatMap{tools.contains($0) ? nil:$0}}
    private var needsSecondRow:Bool {
        slots.count + (tools.count>slots.count ? 1:0) + (extraSelection==nil ? 0:1)>5
    }
    private var query:MenuQuery {
        let time=model.snapshot.captured
        let span=PeriodRange(index:selection.period,end:time)
        return MenuQuery(capture:time,period:selection.period,client:selection.tool,
                         net:model.ui.net,privacyEpoch:model.ui.privacyEpoch,pricingRevision:model.estimateRevision,
                         incomplete:model.menuGap(selection.tool,in:span.bounds,at:time),
                         incompleteTools:model.privacy ? [] : Set(model.snapshot.readings.indices.filter {
                             model.menuGap($0,in:span.bounds,at:time)
                         }))
    }
    private var canDisplay:Bool {
        guard let old=data?.query else {return false}
        return old.sameScope(as:query) && !model.clearing && model.connected
    }
    private func resetDetails() {
        showingCost=false
        hover=nil
        statusReturn=0
        scrollPosition.scrollTo(edge:.top)
        session=nil
        allSessions=false
        disclosed=false
        fine=false
        selection.doneChoosing()
    }
    private func pick(_ tool:Int?) {
        withAnimation(motion){selection.tool=tool}
        resetDetails()
    }
    private func toggleStatus() {
        if !showStatus {statusReturn=scrollOffset}
        showStatus.toggle()
    }
    private func reveal(_ d:MenuDataset,bucket:MenuBucket?=nil,conversation:MenuSession?=nil,missingSessionsOnly:Bool=false,page:PreviewPage = .activity) {
        // A fading control may outlive the filter or an account change.
        guard !navigationLocked,canDisplay,d.query==data?.query else {return}
        let range = bucket?.bounds ?? d.period.bounds
        let client=conversation?.latest.first?.client ?? d.query.client
        let title = (client.map{clients[$0]} ?? L("全部工具","All tools")) + " · " + (bucket?.title ?? d.period.caption)
            + (conversation.map {L(" · 会话 "," · Session ")+sessionTag($0.id)} ?? "")
            + (missingSessionsOnly ? L(" · 缺少会话信息"," · No session info"):"")
        let events: [Event]
        if let conversation {events=d.events.filter{$0.conversation==conversation.id}}
        else if let bucket {events=d.events.filter{bucket.bounds.contains($0.row.date)}}
        else {events=d.events}
        menu.showMain { source in
            source.jump(rows:events,bounds:range,client:client,title:title,session:conversation?.id,captured:d.query.capture,
                        origin:d.period,sessionFilter:missingSessionsOnly ? .missing:.all)
            if page != .activity {source.ui.page=page}
        }
    }
    var body:some View {
        Group {
            if model.connected {
                contents
            } else {
                VStack(spacing:15) {
                    header
                    Image(systemName:"externaldrive").font(.title).foregroundStyle(.secondary)
                    Text(model.readingBlocked ? L("已停止读取，请在主窗口查看原因","Tracking stopped. Open the main window for details.") : model.loading ? L("正在读取本机用量…","Reading local usage…") : L("还没有设置用量来源","No usage sources set up")).font(.headline)
                    Button(L("打开主窗口","Open Main Window")){menu.showMain()}.buttonStyle(PreviewAction())
                }.padding(.bottom,24).padding(.horizontal,19)
            }
        }
        .frame(width:panelWidth)
        .monospacedDigit()
        .font(ToukenType.body)
        .buttonStyle(PreviewHover())
        .background {
            if solid {paper}
            else {PreviewWash().opacity(scheme == .dark ? 0.77:0.74)}
        }
        .preferredColorScheme(model.ui.scheme)
        .tint(model.ui.linkTint)
        .environment(\.toukenReduceMotion,reduce || model.ui.reduce)
        .task(id:query) {
            guard model.connected else {data=nil;return}
            let snap=model.snapshot, key=query
            let raw=model.rules.exclusions.isEmpty ? nil:model.unmodified
            let prices=model.privacy || !model.priceUpdates.enabled ? nil:model.priceUpdates.source
            let reference=MenuInsights.reference(key)
            let priorGap=reference.map{model.menuGap(key.client,in:$0,at:key.capture)} ?? true
            // Only a source read gap permits a qualified comparison. Keep
            // exclusion, paused, stale and permission safeguards independent.
            let recordedOnly=(key.incomplete || priorGap) && reference.map { bounds in
                !model.menuGap(key.client,in:bounds,at:key.capture,includingReader:false) &&
                !model.menuGap(key.client,in:PeriodRange(index:key.period,end:key.capture).bounds,at:key.capture,includingReader:false)
            } == true
            let job=Task.detached(priority:.userInitiated) {
                MenuDataset(snapshot:snap,query:key,unfiltered:raw,
                            pricing:prices?.table(),
                            incomplete:key.incomplete,comparisonIncomplete:priorGap,recordedOnly:recordedOnly)
            }
            let result=await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
            guard !Task.isCancelled,let result,query==key else {return}
            data=result
            if !ready {withAnimation(firstOpen ? motion:nil) {ready=true}}
        }
        .onChange(of:model.ui.privacyEpoch) {resetDetails()}
        .onChange(of:selection.tool) {resetDetails()}
        .onChange(of:slots) {selection.replacing=nil}
        .onChange(of:tools) {selection.replacing=nil}
        .onChange(of:tools.count>slots.count) {_,more in
            if !more {selection.doneChoosing()}
        }
        .onChange(of:selection.choosing) {statusReturn=0;scrollPosition.scrollTo(edge:.top)}
        .onChange(of:selection.period) {
            // Changing the comparison period must not dismiss the tool search.
            if !selection.choosing {resetDetails()}
        }
        .onChange(of:query) { previous,current in
            if !previous.sameScope(as:current) {hover=nil;chartCursor=nil}
        }
    }

    private var contents:some View {
        TimelineView(.periodic(from:.now,by:1)) { _ in
            let now=menu.clock()
            let windows=model.allowances(at:now,client:nil)
            VStack(spacing:0) {
                header.padding(.horizontal,panelInset)
                selector(now:now).padding(.horizontal,panelInset)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            if navigationLocked {
                                Label(model.clearing
                                    ? L("正在更新数据，暂时无法切换页面。","Updating data. Navigation is temporarily unavailable.")
                                    : L("请先完成主窗口中的操作，再切换页面。","Finish the current task in the main window to open another page."),
                                    systemImage:"lock")
                                    .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                                    .accessibilityIdentifier("menu.navigationLocked")
                            }
                            if showStatus {status(now:now).menuActionIdentifier("menu.statusDetails")}
                            if !query.isToday(now) && !paused && pausedTool==nil && !model.menuLocalOff {
                                HStack {
                                    Text(L("本机用量截至 ","Local usage as of ")+usageStamp(query.capture,reference:now,includeDay:true,includeYear:true))
                                    Spacer()
                                    Button(L("更新用量","Refresh Usage")){model.recount(selection.tool)}.foregroundStyle(model.ui.linkTint)
                                        .disabled(model.loading || model.clearing || model.rules.allSuspended != nil)
                                        .menuActionIdentifier("menu.refreshUsage")
                                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            }
                            if selection.choosing {chooser(now:now)}
                            else {
                                let entries=QuotaEntry.ordered(windows)
                                if canDisplay,let d=data {
                                    usage(d,compact:!expanded)
                                } else {
                                    Text(L("正在更新…","Refreshing…")).foregroundStyle(Color.previewDetail).frame(maxWidth:.infinity,minHeight:80)
                                }
                                if !entries.isEmpty {
                                    Divider()
                                    allowance(entries,windows:windows,now:now,proxy:proxy)
                                }
                                if let hidden=model.menuHiddenChecks {
                                    Text(hidden).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                                        .fixedSize(horizontal:false,vertical:true)
                                }
                                if canDisplay,let d=data,!d.events.isEmpty {
                                    Divider()
                                    recent(d)
                                }
                            }
                        }
                        .padding(.top,5).padding(.bottom,10)
                        // The system may insert a non-overlay scroller when the
                        // chart expands. Let it use the right margin, keeping
                        // the 338 pt content column and all actions stationary.
                        .frame(width:panelWidth-2*panelInset,alignment:.leading)
                        .padding(.leading,panelInset)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .onGeometryChange(for:CGFloat.self,of:{$0.size.height}) {height in
                            if selection.choosing || canDisplay {bodyHeight=ceil(height)}
                        }
                        .opacity(firstOpen && !ready && motion != nil ? 0.65:1)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .modifier(ScrollEdgeCue())
                    .frame(height:min(bodyHeight,max(24,maxHeight-148-(needsSecondRow ? 42:0))))
                    .scrollPosition($scrollPosition)
                    .onScrollGeometryChange(for:CGFloat.self,of:{max(0,$0.visibleRect.minY)}) {_,y in scrollOffset=y}
                    .onChange(of:showStatus) {_,open in
                        if open {scrollPosition.scrollTo(edge:.top)}
                        else {scrollPosition.scrollTo(y:statusReturn)}
                    }
                    .id("\(selection.period)-\(selection.tool ?? -1)-\(selection.choosing)")
                }
                Divider().padding(.horizontal,panelInset)
                footer(now:now).padding(.horizontal,panelInset)
            }
        }
    }
    private var header:some View {
        HStack(spacing:6) {
            Mark(size:25)
            Text(ToukenBrand.name).font(.system(size:15.5,weight:.bold)).fixedSize()
            Spacer()
            FloatingQuotaButton(model:model,showsTitle:false)
            if !model.readingBlocked {
                Button {menu.showDetection()} label:{
                    if let workspace=model.activeDetection {
                        DetectionMenuStatus(session:workspace.session)
                    } else {
                        Image(systemName:PreviewPage.detection.icon).frame(width:30,height:30)
                            .help(PreviewPage.detection.localizedTitle)
                            .accessibilityLabel(PreviewPage.detection.localizedTitle)
                    }
                }.menuActionIdentifier("menu.detection")
                    .disabled(navigationLocked || model.settings)
            }
            let pinTitle=selection.pinned ? L("取消固定面板","Unpin panel"):L("固定面板","Pin panel")
            Button {withAnimation(motion){menu.pin()}} label:{
                Image(systemName:selection.pinned ? "pin.fill":"pin")
                    .foregroundStyle(selection.pinned ? tint:Color.primary)
                    .frame(width:30,height:30)
                    .background {if selection.pinned {PreviewSelection(pill:true)}}
            }.help(selection.pinned ? pinTitle : L("固定面板，切换应用时保持打开","Keep this panel open when switching apps"))
                .accessibilityLabel(pinTitle).accessibilityAddTraits(selection.pinned ? .isSelected:[])
                .accessibilityIdentifier("menu.pin")
            if model.connected {
                Button {menu.showMain(settings:true)} label:{
                    Image(systemName:"gearshape").frame(width:30,height:30)
                }.help(L("设置","Settings")).accessibilityLabel(L("设置","Settings")).accessibilityIdentifier("menu.settings").disabled(navigationLocked)
            }
            let more=L("更多选项","More Options")
            Menu {
                Picker(L("外观","Appearance"),selection:Binding(get:{model.ui.appearance},set:{model.ui.appearance=$0})) {
                    Text(L("跟随系统","Automatic")).tag(0)
                    Text(L("浅色","Light")).tag(1)
                    Text(L("深色","Dark")).tag(2)
                }.pickerStyle(.inline).accessibilityIdentifier("menu.appearance")
                if !MacMenuPreferences.shared.dock {
                    Divider()
                    Button(L("退出 Touken","Quit Touken")){NSApp.terminate(nil)}
                }
            } label:{
                Image(systemName:"ellipsis.circle").frame(width:30,height:30)
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(more).accessibilityIdentifier("menu.options")
                .help(L("更多选项 · 外观","More Options · Appearance"))
        }.font(.system(size:15,weight:.medium)).buttonStyle(PreviewHover(pill:true)).frame(height:54)
    }
    @ViewBuilder private func selectedSegment(_ on:Bool)->some View {
        if on {PreviewSelection(pill:true).matchedGeometryEffect(id:"menu.tool",in:segment)}
    }
    private func choice(_ k:Int?) -> some View {
        let selected = selection.tool == k && !selection.choosing
        let text=k.map{clients[$0]} ?? L("全部工具","All tools")
        return Button {pick(k)} label:{
            Group {
                if let k {ToolMark(client:k,size:ToolSize.row.rawValue)}
                else {Text(L("全部","All")).fontWeight(selected ? .semibold:.medium)}
            }
            .frame(maxWidth:.infinity).frame(height:28)
            .background {selectedSegment(selected)}
        }
        .help(text).accessibilityLabel(text)
        .accessibilityAddTraits(selected ? .isSelected:[])
        .menuActionIdentifier("menu.tool.\(k ?? -1)")
    }
    private func selector(now:Date)->some View {
        VStack(spacing:5) {
            if needsSecondRow {
                HStack {
                    choice(nil).frame(width:56).padding(3).previewGlassGroup()
                    Spacer()
                    periodPicker(now)
                }.frame(height:37)
                shortcuts(includeAll:false)
            } else {
                HStack(spacing:10) {
                    if tools.isEmpty && selection.tool == nil {
                        Text(L("用量范围","Date range")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        Spacer()
                    } else {
                        shortcuts(includeAll:true)
                    }
                    periodPicker(now)
                }.frame(height:37)
            }
        }.padding(.bottom,8)
    }
    private func shortcuts(includeAll:Bool)->some View {
        HStack(spacing:1) {
            if includeAll {choice(nil)}
            ForEach(slots,id:\.self) {choice($0)}
            // Never silently broaden an existing filter after a disconnect.
            if let extraSelection {choice(extraSelection)}
            if tools.count>slots.count {
                let other=selection.tool.flatMap{slots.contains($0) || !tools.contains($0) ? nil:$0}
                Button {
                    if selection.choosing {selection.doneChoosing()}
                    else {selection.choosing=true; searchFocused=true}
                } label:{
                    HStack(spacing:3) {
                        if let other {ToolMark(client:other,size:ToolSize.row.rawValue)}
                        else {Text("+\(tools.count-slots.count)")}
                        Image(systemName:"chevron.down").font(.system(size:10,weight:.medium))
                    }.frame(maxWidth:.infinity).frame(height:28)
                        .background {selectedSegment(selection.choosing || other != nil)}
                }.help(L("更多工具","More tools")).accessibilityLabel(L("更多工具","More tools"))
                    .menuActionIdentifier("menu.moreTools")
            }
        }.padding(3).previewGlassGroup()
    }
    private func periodPicker(_ now:Date)->some View {
        Menu {
            Picker(L("用量范围","Date range"),selection:$selection.period) {
                ForEach(0..<4,id:\.self) {index in Text(query.periodName(index,now:now)).tag(index)}
            }.labelsHidden().pickerStyle(.inline)
        } label:{
            HStack(spacing:6) {
                Text(query.periodName(selection.period,now:now)).fontWeight(.medium)
                Image(systemName:"chevron.up.chevron.down").font(.system(size:11)).foregroundStyle(Color.previewDetail)
            }.frame(minWidth:query.isToday(now) ? 78:88,minHeight:34).contentShape(Capsule())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Color.previewInk).previewMaterial()
            .accessibilityLabel(L("用量范围","Date range")).accessibilityValue(query.periodName(selection.period,now:now))
            .accessibilityIdentifier("menu.period")
    }
    private func chooser(now:Date)->some View {
        VStack(spacing:6) {
            if let tool=selection.replacing {
                let presented=slots
                let removing=presented.contains(tool)
                HStack{
                    Button(L("‹ 返回","‹ Back")){selection.replacing=nil}
                    Spacer()
                    Text(clients[tool]).fontWeight(.semibold)
                    Spacer()
                }
                Text(removing ? L("选择一个工具替换此位置","Choose a tool for this slot"):L("选择需要替换的常用工具","Choose a favorite to replace")).foregroundStyle(Color.previewDetail)
                ForEach(tools.filter {presented.contains($0) != removing},id:\.self) {other in
                    Button {
                        let previous=removing ? tool:other
                        if let index=presented.firstIndex(of:previous) {
                            model.replaceMenuFavorite(at:index,from:previous,with:removing ? other:tool)
                        }
                        selection.doneChoosing()
                    } label:{
                        HStack{ToolMark(client:other,size:ToolSize.row.rawValue);Text(clients[other]);Spacer();Image(systemName:"chevron.right")}.frame(height:29)
                    }.menuActionIdentifier("menu.chooseFavorite.\(other)")
                }
            } else {
                HStack {
                    Text(L("全部工具","All tools")).fontWeight(.semibold)
                    Text("\(tools.count)").foregroundStyle(Color.previewDetail)
                    Spacer()
                    Text(query.periodName(query.period,now:now)+" · " + model.ui.basis).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    Button {selection.doneChoosing()} label:{Image(systemName:"xmark").frame(width:24,height:24)}
                        .accessibilityLabel(L("关闭工具选择器","Close tool picker"))
                }
                let word=selection.search.trimmingCharacters(in:.whitespacesAndNewlines)
                let matches=tools.filter{word.isEmpty || clients[$0].localizedCaseInsensitiveContains(word)}
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Color.previewDetail)
                    TextField(L("搜索工具","Find a tool"),text:$selection.search).textFieldStyle(.plain).focused($searchFocused)
                        .onAppear {searchFocused=true}
                        .onSubmit {if matches.count==1 {pick(matches[0])}}
                    if !selection.search.isEmpty {
                        Button {selection.search="";searchFocused=true} label:{
                            Image(systemName:"xmark.circle.fill").foregroundStyle(Color.previewDetail)
                                .frame(width:22,height:22)
                        }.accessibilityLabel(L("清空搜索","Clear search"))
                    }
                }.padding(.horizontal,8).frame(height:32).background(soft,in:RoundedRectangle(cornerRadius:8))
                ForEach(matches,id:\.self) {tool in toolRow(tool,now:now)}
                if matches.isEmpty {Text(L("没有匹配的工具","No matching tools")).padding().foregroundStyle(Color.previewDetail)}
                Button(L("管理常用工具…","Manage Favorites…")){menu.showSettings(.menu)}.padding(.vertical,4).disabled(navigationLocked)
            }
        }
    }
    private func toolRow(_ tool:Int,now:Date) -> some View {
        let selected=selection.tool==tool
        let pinned=slots.contains(tool)
        let label=pinned ? L("取消固定","Unpin"):L("固定到常用工具","Add to Favorites")
        let dataset=canDisplay ? data:nil
        let count=dataset?.perTool[tool]
        let cost=model.privacy ? nil:dataset?.toolCosts[tool]
        let help=(dataset?.pickerHelp(model,tool:tool,now:now) ?? L("正在更新…","Refreshing…"))+(cost.map{" · "+$0.explanation} ?? "")
        return HStack {
            Button {pick(tool)} label:{
                HStack(spacing:9) {
                    ToolMark(client:tool,size:ToolSize.row.rawValue)
                    Text(clients[tool]).lineLimit(1)
                    Spacer()
                    HStack(alignment:.firstTextBaseline,spacing:5) {
                        Text(count?.menuValue ?? "—").foregroundStyle(Color.previewDetail).fixedSize()
                        InlineCost(cost:cost)
                    }
                    if selected {Image(systemName:"checkmark")}
                }.padding(.horizontal,5).frame(height:28)
                .background {if selected {PreviewSelection(pill:false)}}
                .help(help)
            }.accessibilityLabel(clients[tool]).accessibilityValue(help)
                .accessibilityAddTraits(selected ? .isSelected:[])
            if !slots.isEmpty {
                Button {selection.replacing=tool} label:{
                    Image(systemName:"arrow.left.arrow.right").frame(width:24,height:26)
                }.help(L("更换常用工具","Replace Favorite"))
                    .accessibilityLabel(L("更换常用工具","Replace Favorite")+" · "+clients[tool])
                    .menuActionIdentifier("menu.favorite.\(tool)")
            }
            Button {model.setMenuFavorite(tool,pinned:!pinned)} label:{
                Image(systemName:pinned ? "pin.fill":"pin").frame(width:24,height:26)
            }.help(label).accessibilityLabel(label+" · "+clients[tool])
                .menuActionIdentifier("menu.toggleFavorite.\(tool)")
        }
    }

    private func lowestQuota(_ low:AllowanceValue,ties:Int,at now:Date,proxy:ScrollViewProxy)->some View {
        let entry=QuotaEntry(value:low)
        let title=quotaTitle(low.client)+" · "+low.period
        let reset=low.reset.map{menuResetTime($0,relativeTo:now)} ?? L("重置时间未知","Reset time unknown")
        let tied=ties>0 ? L("另有 \(ties) 项相同","\(ties) more at this level") : ""
        let hint=L("定位最低额度","Jump to lowest quota")
        return Button {
            withAnimation(motion){proxy.scrollTo("quota."+low.key,anchor:.center)}
        } label:{
            HStack(spacing:7) {
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:5) {
                        Text(L("最低","Lowest")).foregroundStyle(Color.previewDetail)
                        Text(title).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:0)
                        Text(entry.status).fontWeight(.semibold).fixedSize()
                            .foregroundStyle(entry.low ? QuotaEntry.lowInk:Color.primary)
                    }
                    HStack {
                        Text(reset)
                        Spacer(minLength:0)
                        if ties>0 {Text(tied)}
                    }.foregroundStyle(Color.previewDetail)
                }
                Image(systemName:"scope").foregroundStyle(model.ui.linkTint)
            }.font(ToukenType.detail).contentShape(Rectangle())
        }.accessibilityLabel([title,entry.status,reset,tied,hint].filter{!$0.isEmpty}.joined(separator:" · "))
            .accessibilityIdentifier("menu.lowestQuota").help(hint+" · "+title)
            #if QUOTA_LAYOUT_TEST
            .background(MenuPositionProbe(section:"lowest."+low.key))
            #endif
    }

    private func allowance(_ entries:[QuotaEntry],windows:[AllowanceValue],now:Date,proxy:ScrollViewProxy)->some View {
        VStack(spacing:8) {
            Button {withAnimation(motion){disclosed.toggle()}} label:{
                HStack {
                    Text(query.quotaHeading(at:now)).font(ToukenType.panelTitle)
                    Spacer(minLength:0)
                    if let observed=windows.map(\.observed).min() {
                        Text(quotaAge(observed,at:now)).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                    Image(systemName:disclosed ? "chevron.down":"chevron.right").foregroundStyle(.secondary)
                }.frame(height:21)
            }.accessibilityHint(disclosed ? L("收起额度详情","Hide quota details"):L("展开额度详情","Show quota details"))
                .menuActionIdentifier("menu.quotaDisclosure")
            // Match the status item's verified minimum without changing the list order.
            if windows.count>2,let low=windows.first {
                let ties=windows.dropFirst().prefix{$0.remaining==low.remaining}.count
                lowestQuota(low,ties:ties,at:now,proxy:proxy)
            }
            QuotaList(entries:entries,now:now,ui:model.ui,
                      actionLabel:disclosed ? L("收起额度详情","Hide quota details"):L("查看额度详情","View quota details")) {
                withAnimation(motion){disclosed.toggle()}
            }
                .padding(.vertical,5)
                .accessibilityIdentifier("menu.quota")
            if disclosed {
                ForEach(SubscriptionTool.allCases) { t in
                    if let w=entries.first(where:{$0.value.client==t.id})?.value {
                        HStack {
                            Text(t.title+" · "+model.quotaSource(t.id)+" · "+menuTime(w.observed,date:true,reference:now))
                            Spacer()
                        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                }
                QuotaScenarioView(model:model,now:now)
            }
        }
    }
    private func pausedAccount(_ tool:Int)->some View {
        Button(L("工具与账户","Tools & Accounts")){menu.showSettings(.accounts,account:tool)}
            .disabled(navigationLocked).menuActionIdentifier("menu.pausedAccount")
    }
    private func emptyUsage(_ d:MenuDataset,incomplete:Bool)->some View {
        let read=MenuReadStatus(model,client:d.query.client,now:menu.clock(),incomplete:incomplete)
        let excluded=d.hiddenByExclusion
        let title=paused ? L("已暂停读取用量和查询额度","Usage and quota checks paused") : model.menuLocalOff ? read.empty : excluded ? L("此时段的用量记录已被排除","Records for this period are excluded") : read.empty
        return VStack(spacing:7) {
            Text(title).fontWeight(.medium).multilineTextAlignment(.center)
            HStack(spacing:15) {
                if paused || excluded {
                    Button(paused ? L("前往数据管理","Open Data Management"):L("查看排除规则","Review Exclusions")) {
                        menu.showSettings(.data)
                    }.disabled(navigationLocked)
                } else if let pausedTool,!showStatus {
                    pausedAccount(pausedTool)
                }
                if !paused && !excluded && !model.menuLocalOff && !read.needsAttention && d.query.period==0 && model.waiting.isEmpty {
                    Button(L("查看近 7 天","Last 7 Days")){selection.period=1}
                        .menuActionIdentifier("menu.lastWeek")
                }
                if selection.tool != nil {
                    Button(L("查看全部工具","Show All Tools")){pick(nil)}
                        .menuActionIdentifier("menu.showAll")
                }
            }.buttonStyle(.link)
        }.frame(maxWidth:.infinity).padding(.vertical,14)
    }
    @ViewBuilder private func localUpdate(_ d:MenuDataset,at now:Date)->some View {
        let read=MenuReadStatus(model,client:d.query.client,now:now)
        if paused {
            Text(L("已暂停读取和查询","Usage and quota checks paused"))
        } else if model.menuLocalOff {
            Text(read.summary)
        } else if !d.query.isToday(now) {
            Text(L("本机 · 历史记录","Local · Past records"))
        } else if let last=read.lastSuccess {
            let time=menuTime(last,date:!calendar.isDate(last,inSameDayAs:now),reference:now)
            Text(L("本机 · "+time+" 更新","Local · Updated "+time))
                .help(L("最近一次成功读取 ","Last successful scan ")+menuTime(last,date:true,reference:now)+L("。选中多个工具时显示最早的成功时间。",". For multiple tools, this is the earliest successful scan."))
                .accessibilityLabel(L("本机用量更新于 ","Local usage updated ")+menuTime(last,date:true,reference:now))
        } else {
            Text(read.awaitingFirstRead ? read.summary:L("本机 · ","Local · ")+read.summary)
        }
    }
    private func compactChart(_ d:MenuDataset,expandedSeries series:MenuSeries)->some View {
        let compact=d.compact
        let focus=inspected(compact,d)
        let hint=compact.minuteInterval==series.minuteInterval
            ? series.intervalLabel+L("，展开查看用量明细",", expand for details")
            : L("当前\(compact.intervalLabel)，展开后\(series.intervalLabel)","\(compact.intervalLabel) now, \(series.intervalLabel) when expanded")
        return VStack(alignment:.trailing,spacing:0) {
            bars(compact,d,peak:peak(compact),compact:true)
            // Reserve the caption even before a bar is selected. Hover never
            // hides the activity link or changes either action's hit area.
            Button {
                hover=nil
                withAnimation(motion){expanded=true}
            } label:{
                HStack(spacing:4) {
                    if let focus {
                        let interval=compact.minuteInterval == nil ? focus.title:focus.tick+"–"+(focus.bounds.upperBound==d.period.endExclusive ? "24:00":menuTime(focus.bounds.upperBound,reference:d.query.capture))
                        Text(interval+" · "+focus.amount.menuValue).lineLimit(1).minimumScaleFactor(0.85)
                            .foregroundStyle(model.ui.linkTint)
                    } else {
                        Text(compact.intervalLabel).lineLimit(1).fixedSize()
                    }
                    Image(systemName:"chevron.down").font(.system(size:10,weight:.medium)).accessibilityHidden(true)
                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    .frame(maxWidth:.infinity,minHeight:20,alignment:.trailing).contentShape(Rectangle())
            }.menuActionIdentifier("menu.parts").help(hint)
                .accessibilityLabel(L("总量趋势 · ","Total usage trend · ")+compact.expandLabel(to:series)).accessibilityHint(hint)
        }.frame(minWidth:132,maxWidth:155)
    }
    private func usageTotal(_ d:MenuDataset,incomplete:Bool)->some View {
        let known=d.overall.known>0
        let amount=known ? short(d.overall.total) : "—"
        let exact=(incomplete ? L("已读合计 · ","Recorded total · ") : "")+d.overall.exact
        let unit=AppLanguage.tokenUnit(d.overall.complete && !incomplete ? d.overall.total:0)
        let number=Text(amount).font(.system(size:32,weight:.semibold))
            .contentTransition(motion == nil ? .identity:.numericText()).animation(motion,value:amount)
            .kerning(-0.8).lineLimit(1)
        let suffix=Text(unit).font(ToukenType.unit).foregroundStyle(Color.previewDetail).fixedSize()
        return Button {reveal(d,page:.overview)} label:{
            ViewThatFits(in:.horizontal) {
                HStack(alignment:.lastTextBaseline,spacing:5) {number;suffix}.fixedSize()
                VStack(alignment:.leading,spacing:1) {
                    number.minimumScaleFactor(0.88)
                    suffix
                }
            }
        }.accessibilityLabel(exact).accessibilityHint(L("在主窗口查看用量概览","Open Overview in the main window"))
            .help(exact+L(" · 查看用量概览"," · View Overview")).menuActionIdentifier("menu.total").buttonStyle(PreviewHover(readableWhenDisabled:true)).disabled(navigationLocked)
    }
    private func usage(_ d:MenuDataset,compact:Bool)->some View {
        let now=menu.clock()
        let heading=d.query.usageHeading(at:now)
        let incomplete=model.sourceIncomplete(client:d.query.client,bounds:d.period.bounds) || !d.overall.complete
        let series=d.expandedSeries(fiveMinutes:fine)
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                Button {reveal(d,page:.overview)} label:{
                    HStack(spacing:5) {
                        ViewThatFits(in:.horizontal) {
                            Text(heading).fixedSize()
                            // The period is already visible directly above.
                            Text(d.query.usageHeading(at:now,omitRange:true))
                                .lineLimit(1).truncationMode(.middle)
                        }.font(ToukenType.panelTitle).accessibilityLabel(heading)
                        if !navigationLocked && !d.events.isEmpty {Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(Color.previewDetail)}
                    }.frame(minHeight:25)
                }.accessibilityIdentifier("menu.overview").help(heading+L(" · 在主窗口查看用量概览"," · Open Overview in the main window")).buttonStyle(PreviewHover(readableWhenDisabled:true)).disabled(navigationLocked || d.events.isEmpty)
                Spacer(minLength:0)
                UsageBasisMenu(ui:model.ui,compact:true)
            }
            if d.events.isEmpty {
                if !paused && !model.menuLocalOff && d.query.isToday(now) && !MenuReadStatus(model,client:d.query.client,now:now).needsAttention {
                    localUpdate(d,at:now).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
                emptyUsage(d,incomplete:incomplete)
            } else {
                if d.missingCache {
                    HStack(spacing:6) {
                        Text(L("缺少缓存读取明细","Cache read counts unavailable"))
                            .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:0)
                        Button(L("改为含缓存读取","Include cache reads")){model.ui.net=false}
                            .buttonStyle(.link).fixedSize().menuActionIdentifier("menu.includeCache")
                            .accessibilityHint(L("同时应用于主窗口和菜单栏","Applies to the main window and menu bar"))
                            .help(UsageBasis.help)
                    }.padding(.vertical,7)
                } else {
                    HStack(spacing:6) {
                        usageTotal(d,incomplete:incomplete)
                        if compact {
                            Spacer(minLength:0)
                            compactChart(d,expandedSeries:series)
                        }
                    }
                    #if QUOTA_LAYOUT_TEST
                    .background(MenuPositionProbe(section:"usage"))
                    #endif
                }
                HStack(spacing:6) {
                    if incomplete && (!d.missingCache || d.query.incomplete) {
                        Button {toggleStatus()} label:{
                            HStack(spacing:4) {
                                Text(L("仅含已读记录","Recorded usage only"))
                                Image(systemName:showStatus ? "chevron.up":"chevron.down").font(.system(size:9))
                            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }.menuActionIdentifier("menu.partialUsage")
                            .accessibilityHint(showStatus ? L("收起原因","Hide details"):L("查看原因","View details"))
                    } else {
                        localUpdate(d,at:now).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer(minLength:0)
                    Button {reveal(d)} label:{
                        HStack(spacing:4) {
                            Text(L("查看全部记录","View All Records"))
                            Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
                        }.foregroundStyle(model.ui.linkTint).frame(height:24).fixedSize()
                    }.font(ToukenType.action).menuActionIdentifier("menu.activity")
                    #if QUOTA_LAYOUT_TEST
                    .background(MenuPositionProbe(section:"activityNavigation"))
                    #endif
                    .disabled(navigationLocked)
                }
                insightLine(d)
                if !compact && !d.missingCache {
                    expandedChart(series,d)
                        .transition(motion == nil ? .identity:.opacity.combined(with:.offset(y:-4)))
                    HStack(spacing:8) {
                        Button {
                            hover=nil
                            withAnimation(motion){expanded=false}
                        } label:{
                            HStack(spacing:4) {
                                Text(L("收起图表","Collapse chart"))
                                Image(systemName:"chevron.up").font(.system(size:10))
                            }.frame(height:24)
                        }.menuActionIdentifier("menu.parts")
                        Spacer(minLength:0)
                        if d.fine != nil {
                            Button(fine ? L("恢复默认间隔","Reset"):L("按 5 分钟查看","5 min")){hover=nil;fine.toggle()}.buttonStyle(.link)
                                .accessibilityLabel(fine ? L("恢复默认间隔","Reset chart interval"):L("按 5 分钟查看","Show 5-minute intervals"))
                        }
                    }.font(ToukenType.body)
                    parts(d)
                }
            }
        }
    }
    @ViewBuilder private func insightLine(_ d:MenuDataset)->some View {
        let stats=d.insights
        let comparison=d.query.isToday(menu.clock()) ? stats.change:nil
        if comparison != nil || stats.price != nil || expanded {
            HStack(spacing:6) {
                if let change=comparison {
                    Text(change).help(stats.comparisonHelp).accessibilityHint(stats.comparisonHelp)
                        .accessibilityIdentifier("menu.change")
                } else if expanded && d.query.isToday(menu.clock()) {
                    Text(L("暂无对比","No comparison")).help(stats.comparisonHelp).accessibilityHint(stats.comparisonHelp)
                }
                if !model.privacy && model.priceUpdates.enabled && (stats.price != nil || expanded) {
                    Spacer(minLength:0)
                    if let estimate=stats.estimate {
                        let summary=estimate.summary
                        let price=summary.menuTitle(currency:estimate.currency,incomplete:estimate.incomplete)
                        Button {showingCost.toggle()} label:{
                            HStack(spacing:4) {
                                Text(price).fontWeight(.medium).foregroundStyle(model.ui.linkTint)
                                Image(systemName:showingCost ? "chevron.up":"chevron.down").font(.system(size:9))
                            }.frame(minHeight:22).contentShape(Rectangle())
                        }.menuActionIdentifier("menu.cost").disabled(navigationLocked)
                            .accessibilityLabel(price+" · "+L("已记录用量覆盖率 ","Recorded tokens priced ")+summary.coverageLabel)
                             .help(stats.priceHelp)
                            .layoutPriority(1)
                    }
                    Button {
                        guard canDisplay,data?.query==d.query else {return}
                        menu.showMain {$0.showMenuPricing()}
                    } label:{
                        if stats.estimate==nil {Text(L("管理单价","Manage Rates"))}
                        else {Image(systemName:"slider.horizontal.3").frame(width:22,height:22).contentShape(Rectangle())}
                    }.help(L("在「支出与预算」管理单价","Manage rates in Spending & Budgets"))
                        .accessibilityLabel(L("管理单价","Manage Rates"))
                        .menuActionIdentifier("menu.pricing").disabled(navigationLocked)
                }
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .lineLimit(1).minimumScaleFactor(0.85)
            if showingCost,!model.privacy,let estimate=stats.estimate {
                CostDetails(summary:estimate.summary,currency:estimate.currency,incomplete:estimate.incomplete)
                    .padding(.vertical,6)
            }
        }
    }
    private func chartTitle(_ series:MenuSeries)->String {
        if let minutes=series.minuteInterval {
            if minutes==60 {return L("每小时用量","Hourly usage")}
            return L(series.label+"用量","Usage every \(minutes) min")
        }
        return L(series.label+"用量",series.label+" usage")
    }
    private func peak(_ series:MenuSeries)->Int {
        max(1,series.bars.map{$0.amount.total}.max() ?? 0)
    }
    private func expandedChart(_ series:MenuSeries,_ d:MenuDataset)->some View {
        let focus=inspected(series,d)
        let remainder=series.bars.contains{$0.parts.stackRemainder>0}
        let maxValue=peak(series)
        let mean=RecordedAverage(series.bars,through:d.query.capture,
                                 sourceIncomplete:model.sourceIncomplete(client:d.query.client,bounds:d.period.bounds))
        let average=mean.comparisonValue
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:4) {
                Text(chartTitle(series)).font(ToukenType.panelTitle)
                Spacer(minLength:1)
                if let focus {
                    Text(focus.title+" · "+focus.amount.menuValue)
                        .foregroundStyle(model.ui.linkTint).lineLimit(1).minimumScaleFactor(0.8).help(focus.detail(asOf:d.query.capture))
                } else if let average {
                    let unit=[L("段","interval"),L("天","day"),L("天","day"),L("个月","month")][d.query.period]
                    let sampleSize=L("（\(mean.count) \(unit)）"," (\(AppLanguage.count(mean.count.formatted(),unit)))")
                    let name=[L("均值","Avg"),L("日均","Daily avg"),L("日均","Daily avg"),L("月均","Monthly avg")][d.query.period]
                    Text(name+" "+short(Int(average.rounded()))+sampleSize)
                        .foregroundStyle(Color.previewDetail).lineLimit(1).minimumScaleFactor(0.88)
                        .help(L("仅计算已结束且有记录的时段，包含实际用量为零的记录。","Only complete periods with records count, including those with zero usage. ")+series.intervalLabel)
                } else {
                    Text(series.intervalLabel).foregroundStyle(Color.previewDetail)
                }
            }.frame(height:20)
            HStack(spacing:8) {
                ForEach(PreviewPart.included(net:d.query.net)) {part in
                    let value=focus.map{part.value($0.parts).formatted(count:$0.parts.count,condensed:true)}
                    chartLegend(part.title,color:part.color,value:value,stacked:remainder)
                        .help(part == .input ? RankTotals.inputHelp:part.title)
                }
                if remainder {
                    chartLegend(L("未拆分","Unclassified"),color:.secondary.opacity(0.68),value:focus.map{short($0.parts.stackRemainder)},stacked:true)
                        .help(L("已知用量中没有完整分项的部分","Usage without a full breakdown"))
                }
            }.frame(height:remainder ? 36:17,alignment:.top)
              .overlay(alignment:.bottomLeading) {
                  if remainder && focus==nil {
                      Text(L("灰色部分有用量，但没有完整的分项数据。","Gray indicates recorded usage with incomplete details.")).foregroundStyle(Color.previewDetail)
                  }
              }
            HStack(alignment:.top,spacing:6) {
                VStack(alignment:.trailing,spacing:0) {
                    Text(short(maxValue))
                    Spacer(minLength:0)
                    Text(maxValue>1 ? short(maxValue/2):"")
                    Spacer(minLength:0)
                    Text("0")
                }.frame(width:44,height:110,alignment:.trailing).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.bottom,22)
                if fine && d.fine != nil {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            plot(series,d,maxValue:maxValue,average:average)
                                .frame(width:CGFloat(series.bars.count)*12)
                        }.defaultScrollAnchor(.trailing).frame(height:146)
                        .onChange(of:focus?.id) {
                            if chartFocused,let focus {proxy.scrollTo(focus.id,anchor:.center)}
                        }
                    }
                } else {plot(series,d,maxValue:maxValue,average:average)}
            }.frame(height:fine && d.fine != nil ? 146:132,alignment:.top)
                .font(.system(size:11.5)).foregroundStyle(Color.previewDetail)
        }.padding(.top,5).font(ToukenType.detail)
    }
    @ViewBuilder private func chartLegend(_ name:String,color:Color,value:String?,stacked:Bool)->some View {
        if stacked {
            VStack(alignment:.leading,spacing:3) {
                legend(name,color:color,value:nil)
                if let value {Text(value).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)}
            }.frame(maxWidth:.infinity,alignment:.leading)
        } else {legend(name,color:color,value:value)}
    }
    private func legend(_ name:String,color:Color,value:String?)->some View {
        HStack(spacing:4) {
            Circle().fill(color).frame(width:8,height:8)
            Text(name).foregroundStyle(Color.previewDetail).fixedSize()
            if let value {Text(value).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)}
        }
    }
    private func plot(_ series:MenuSeries,_ d:MenuDataset,maxValue:Int,average:Double?)->some View {
        VStack(spacing:0) {
            bars(series,d,peak:maxValue,compact:false)
                .background {
                    Canvas {canvas,size in
                        for fraction in [0.0,0.5,1.0] {
                            let y=size.height*fraction
                            canvas.fill(Path(CGRect(x:0,y:y,width:size.width,height:0.7)),with:.color(.primary.opacity(0.11)))
                        }
                        if let average,average>0 {
                            let y=size.height*(1-average/Double(maxValue))
                            var p=Path()
                            p.move(to:CGPoint(x:0,y:y));p.addLine(to:CGPoint(x:size.width,y:y))
                            canvas.stroke(p,with:.color(.secondary.opacity(0.7)),style:StrokeStyle(lineWidth:1,dash:[4,3]))
                        }
                    }
                }
            GeometryReader {box in
                ForEach(series.ticks(width:box.size.width),id:\.index) { tick in
                    Text(series.bars[tick.index].tick).fixedSize()
                        .position(x:tick.x,y:12)
                }
            }.frame(height:22)
        }
    }
    private func bars(_ series:MenuSeries,_ d:MenuDataset,peak:Int,compact:Bool)->some View {
        let h:CGFloat=compact ? 29:96
        let included=PreviewPart.included(net:d.query.net)
        let focus=inspected(series,d)
        // A disappeared record requires an explicit new selection. Return and
        // VoiceOver must never activate the latest bar as a silent fallback.
        let target=chartFocused ? focus : (focus ?? series.target(nil))
        func move(_ delta:Int) {
            guard let next=series.target(target?.id,moving:delta) else {return}
            chartCursor=MenuBucket.Anchor(next,in:d.events)
            hover=nil
        }
        return HStack(alignment:.bottom,spacing:0) {
            ForEach(series.bars) {bar in
                let height=h*CGFloat(bar.amount.total)/CGFloat(peak)
                let help=bar.preparedHelp
                VStack(spacing:0) {
                    Spacer(minLength:0)
                    if bar.amount.count==0 {
                        Capsule().fill(Color.secondary.opacity(0.20)).frame(height:2)
                    } else if bar.amount.value == nil {
                        Rectangle().stroke(tint,style:StrokeStyle(lineWidth:1,dash:[2,2])).frame(height:6)
                    } else if bar.amount.total==0 {
                        Circle().stroke(tint,lineWidth:1).frame(width:3,height:3)
                    } else {
                        stack(bar,included,compact:compact,height:max(2,height))
                    }
                }.padding(.horizontal,compact ? 0.9:1.4)
                    .frame(maxWidth:.infinity).frame(height:h).contentShape(Rectangle())
                    .id(bar.id)
                    .onTapGesture { if bar.amount.count>0 {reveal(d,bucket:bar)} }
                    .opacity(focus==nil || focus?.id==bar.id ? 1:0.5)
                    .overlay {
                        if chartFocused && target?.id==bar.id {
                            RoundedRectangle(cornerRadius:3).strokeBorder(Color.primary,lineWidth:1.5)
                                .allowsHitTesting(false)
                        }
                    }
                    .onHover{over in
                        if over && bar.amount.count>0 {hover=bar.id}
                        else if hover==bar.id {hover=nil}
                    }
                    .help(help).accessibilityLabel(help)
                    .accessibilityHint(L("查看此时段的记录","View records for this interval"))
                    .accessibilityIdentifier("menu.bucket."+String(Int(bar.bounds.lowerBound.timeIntervalSince1970)))
                    #if NATIVE_UI_TEST
                    .onAppear {NativeUI.buckets[Int(bar.bounds.lowerBound.timeIntervalSince1970)] = {reveal(d,bucket:bar)}}
                    .onDisappear {NativeUI.buckets[Int(bar.bounds.lowerBound.timeIntervalSince1970)] = nil}
                    #endif
            }
        }.frame(height:h)
        .focusable(!d.events.isEmpty).focused($chartFocused)
        #if NATIVE_UI_TEST
        .onAppear {
            NativeUI.expandChart={ expanded=true; fine=true }
            NativeUI.focusChart={chartFocused=true}
        }
        #endif
        .onChange(of:chartFocused) {
            if !chartFocused {chartCursor=nil}
            else if chartCursor==nil,let initial=focus ?? series.target(nil) {
                chartCursor=MenuBucket.Anchor(initial,in:d.events)
            }
        }
        .onMoveCommand { direction in
            switch direction {
            case .left:move(-1)
            case .right:move(1)
            default:break
            }
        }
        .onKeyPress(keys:[.return,.space]) { _ in
            if let target {reveal(d,bucket:target)}
            return .handled
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(chartTitle(series))
        .accessibilityValue(target?.preparedHelp ?? L("所选记录已不可用，请用方向键重新选择","The selection is no longer available. Use the arrow keys to choose another interval."))
        .accessibilityHint(L("用左右方向键选择有记录的时段，回车查看记录","Use the left and right arrows to choose an interval. Press Return to view records."))
        .accessibilityIdentifier("menu.chart")
        .accessibilityAdjustableAction { direction in
            chartFocused=true
            move(direction == .increment ? 1:-1)
        }
        .accessibilityAction {if let target {reveal(d,bucket:target)}}
        .disabled(navigationLocked)
    }
    private func stack(_ bar:MenuBucket,_ included:[PreviewPart],compact:Bool,height:CGFloat)->some View {
        let scale=height/CGFloat(max(1,bar.amount.total))
        let shape=UnevenRoundedRectangle(topLeadingRadius:3,topTrailingRadius:3)
        return VStack(spacing:0) {
            if compact {
                Rectangle().fill(tint).frame(height:height)
            } else {
                Rectangle().fill(.secondary.opacity(0.68)).frame(height:CGFloat(bar.parts.stackRemainder)*scale)
                ForEach(included.reversed()){part in
                    Rectangle().fill(part.color).frame(height:CGFloat(part.value(bar.parts).value)*scale)
                }
            }
        }.overlay {
            if !compact {
                let values=[bar.parts.stackRemainder]+included.reversed().map{$0.value(bar.parts).value}
                CompositionDividers(sizes:values.map{CGFloat($0)*scale},axis:.vertical)
            }
        }.clipShape(shape)
            .overlay {if !bar.amount.complete {shape.strokeBorder(Color.primary,style:StrokeStyle(lineWidth:1,dash:[2,2]))}}
            .frame(maxWidth:compact ? 18:29)
            .animation(motion,value:height)
    }
    private func parts(_ d:MenuDataset)->some View {
        let totals=d.totals
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                ForEach(PreviewPart.included(net:d.query.net)) {part in
                    let value=part.value(totals)
                    VStack(alignment:.leading,spacing:3) {
                        legend(part.title,color:part.color,value:nil)
                        Text(value.formatted(count:totals.count,condensed:true)).fontWeight(.medium)
                    }.frame(maxWidth:.infinity,alignment:.leading).help(value.detail(count:totals.count))
                }
            }
            if totals.written.value>0 || totals.written.known != totals.count {
                Text(L("输入中，缓存写入 ","Cache writes ")+totals.written.formatted(count:totals.count,condensed:true)+L("，其余输入 "," · Other input ")+totals.input.formatted(count:totals.count,condensed:true))
                    .help(L("缓存写入 ","Cache writes ")+totals.written.detail(count:totals.count)+L("\n其余输入 ","\nOther input ")+totals.input.detail(count:totals.count))
                    .foregroundStyle(Color.previewDetail)
            }
        }.font(ToukenType.detail).padding(.vertical,4)
    }
    private func recentActivity(_ d:MenuDataset,title:String)->some View {
        Button {
            guard !navigationLocked,canDisplay,d.query==data?.query,d.insights.recentCount(at:menu.clock()) != nil else {return}
            menu.showMain {source in source.revealRecentUsage(d)}
        } label:{
            HStack(spacing:4) {
                Text(title).lineLimit(1).minimumScaleFactor(0.88)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
            }.frame(height:21)
        }.font(ToukenType.action).foregroundStyle(model.ui.linkTint)
            .accessibilityLabel(d.insights.recentLabel)
            .help(d.insights.recentLabel+L("。仅统计当天有明确调用时间和会话编号的记录。",". Only today’s records with a call time and session ID count."))
            .menuActionIdentifier("menu.recentUsage").disabled(navigationLocked)
    }
    private func recent(_ d:MenuDataset)->some View {
        VStack(spacing:5) {
            if d.sessionsCount > 0 {
                let now=menu.clock()
                let count=d.insights.recentCount(at:now)
                let brief=d.insights.shortRecentTitle(at:now)
                HStack(spacing:6) {
                    Text(L("最近会话","Recent sessions")).font(ToukenType.panelTitle).fixedSize()
                    Text(d.sessionsCount.formatted()).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize()
                    Spacer(minLength:0)
                    Button {reveal(d,page:.sessions)} label:{
                        HStack(spacing:4) {
                            Text(L("会话分析","Details")).fixedSize()
                            Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
                        }.font(ToukenType.action).foregroundStyle(model.ui.linkTint)
                    }.accessibilityIdentifier("menu.sessions").disabled(navigationLocked)
                }.frame(height:21)
                #if QUOTA_LAYOUT_TEST
                .background(MenuPositionProbe(section:"recent"))
                #endif
                if let count {
                    let title=brief ? L("近 15 分钟活跃 \(count.formatted()) 个","\(AppLanguage.count(count.formatted(),"active session")) · Last 15 min"):d.insights.recentLabel
                    recentActivity(d,title:title).frame(maxWidth:.infinity,alignment:.leading)
                }
                ForEach(d.sessions.prefix(allSessions ? d.sessions.count:3)) {entry in
                    if let last=entry.latest.first {sessionRow(entry,d,last)}
                }
                if d.sessions.count>3 {
                    Button(allSessions ? L("收起会话列表","Show fewer sessions"):L("再显示 \(d.sessions.count-3) 个会话","Show \(d.sessions.count-3) more")) {
                        withAnimation(motion){allSessions.toggle()}
                    }.font(ToukenType.detail).foregroundStyle(Color.previewDetail).frame(height:22)
                }
                if allSessions && d.sessionsCount > d.sessions.count {
                    Button(L("查看此时段的全部记录 ›","View all records for this period ›")){reveal(d)}.disabled(navigationLocked)
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            }
            if d.missingCount>0 {
                Button(L("\(d.missingCount) 条记录没有会话信息 · 查看记录","View \(AppLanguage.count(d.missingCount.formatted(),"record")) without a session ID")){reveal(d,missingSessionsOnly:true)}.disabled(navigationLocked)
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
        }
    }
    private func sessionRow(_ entry:MenuSession,_ d:MenuDataset,_ last:Event)->some View {
        let title=entry.projects.count>1 ? L("\(entry.projects.count) 个项目",AppLanguage.count(String(entry.projects.count),"project")):model.name(last.project)
        let modelName=entry.models.count>1 ? L("\(entry.models.count) 个模型",AppLanguage.count(String(entry.models.count),"model")):RankKind.model.name(last.model,model:model)
        let time=entry.timeLabel
        let subtitle=time+" · "+modelName
        let delta=entry.finalEvent?.amount(net:d.query.net).map{L("最近一条 ","Latest ")+short($0)} ?? L("\(entry.amount.count) 条记录",AppLanguage.count(String(entry.amount.count),"record"))
        let latestDescription=entry.finalEvent.map{L("最近一条记录 ","Latest record ")+UsageSum([$0],net:d.query.net).exact} ?? L("共 \(entry.amount.count) 条记录，无法确定先后顺序","\(AppLanguage.count(String(entry.amount.count),"record")) · Order unknown")
        let cost=model.privacy ? nil:entry.cost
        let isOpen=session==entry.id
        let name=model.liveSessionName(entry.id,client:last.client)
        let description=[name,title+" "+sessionTag(entry.id),subtitle].compactMap{$0}.joined(separator:" · ")
        return VStack(spacing:2) {
            HStack(spacing:4) {
                Button {reveal(d,conversation:entry)} label:{
                HStack(spacing:9) {
                    ToolMark(client:last.client,size:ToolSize.row.rawValue)
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:name ?? title).fontWeight(.medium).truncationMode(name==nil ? .middle:.tail)
                        ViewThatFits(in:.horizontal) {
                            HStack(spacing:4) {
                                Text(time).fixedSize()
                                Text("· "+modelName).truncationMode(.middle).frame(minWidth:42,idealWidth:42,alignment:.leading)
                            }
                            Text(time).minimumScaleFactor(0.85)
                        }.foregroundStyle(Color.previewDetail).font(ToukenType.detail).accessibilityElement(children:.ignore)
                            .accessibilityLabel(subtitle)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.trailing,spacing:2) {
                        HStack(alignment:.firstTextBaseline,spacing:5) {
                            Text((cost == nil ? L("本期 ","Period "):"")+entry.amount.menuValue)
                                .accessibilityLabel(L("本期合计 ","Period total ")+entry.amount.exact).fontWeight(.semibold)
                            InlineCost(cost:cost)
                        }
                        Text(delta).accessibilityLabel(latestDescription).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }.fixedSize()
                }.lineLimit(1).padding(.vertical,5)
                }.help(description+L("\n本期合计 ","\nPeriod total ")+entry.amount.exact+" · "+latestDescription+(cost.map{" · "+$0.explanation} ?? "")).buttonStyle(PreviewHover(readableWhenDisabled:true)).disabled(navigationLocked)
                Button {withAnimation(motion){session=isOpen ? nil:entry.id}} label:{
                    Image(systemName:"chevron.down").font(.system(size:11,weight:.medium))
                        .foregroundStyle(Color.previewDetail).rotationEffect(.degrees(isOpen ? 180:0))
                        .frame(width:24,height:30)
                }.accessibilityLabel((isOpen ? L("收起","Collapse"):L("展开","Expand"))+L("会话详情 "," session details for ")+(name ?? sessionTag(entry.id)))
                  .help(isOpen ? L("收起会话详情","Collapse session details"):L("查看最近三条记录","Show the last three records"))
            }
            if isOpen {
                VStack(alignment:.leading,spacing:7) {
                    if let name {
                        Text(verbatim:name).fontWeight(.medium).lineLimit(3).help(name)
                    }
                    Text(title+" · "+sessionTag(entry.id)).lineLimit(1).truncationMode(.middle)
                    Text(L("本期合计 ","Period total ")+entry.amount.exact)
                    ForEach(entry.latest) {e in
                        VStack(alignment:.leading,spacing:2) {
                            HStack {
                                Text(e.row.archiveTime ? L("归档时间 ","Archived ")+menuTime(e.row.date,date:true,reference:d.query.capture):menuTime(e.row.date,date:true,reference:d.query.capture)+localText(e.row.date,":ss"))
                                Spacer()
                                Text(e.amount(net:d.query.net).map{"+"+$0.formatted()} ?? "—")
                            }
                            Text(model.name(e.project)+" · "+RankKind.model.name(e.model,model:model))
                                .foregroundStyle(Color.previewDetail).lineLimit(2)
                        }
                    }
                    Button(L("查看会话记录 ›","View session records ›")){reveal(d,conversation:entry)}.disabled(navigationLocked)
                }.font(ToukenType.detail).padding(10).background(soft,in:RoundedRectangle(cornerRadius:ToukenLayout.groupRadius))
            }
        }
    }
    private func status(now:Date)->some View {
        VStack(alignment:.leading,spacing:6) {
            if paused {
                Text(L("已暂停读取用量和查询额度","Usage and quota checks paused"))
                Button(L("前往数据管理","Open Data Management")){menu.showSettings(.data)}.buttonStyle(.link).disabled(navigationLocked)
            } else {
                let read=MenuReadStatus(model,client:selection.tool,now:now)
                Text(L("本机用量","Local usage")).fontWeight(.semibold)
                if canDisplay,let data,!data.overall.complete {Text(data.overall.exact)}
                if read.details.isEmpty {Text(read.summary)}
                ForEach(read.details,id:\.self) {line in Text(line)}
                if let pausedTool {
                    pausedAccount(pausedTool)
                } else if !model.menuLocalOff {
                    Button(L("重新读取用量","Rescan Usage")){model.recount(selection.tool)}.disabled(model.loading || model.clearing)
                        .menuActionIdentifier("menu.rescanUsage")
                }
                if model.quota {
                    // Mirror every row in the nonactivating hover bubble for
                    // keyboard and VoiceOver users, including separate providers.
                    let online=FloatingReadings(model:model,now:now).items
                    let attention=SubscriptionTool.allCases.filter{
                        let state=model.accounts.state($0)
                        return state.showsGrokRecovery || state.menuReadingExpired(at:now)
                    }
                    if !online.isEmpty || !attention.isEmpty {Text(L("在线额度","Online quotas")).fontWeight(.semibold).padding(.top,4)}
                    ForEach(online) { item in
                        let checked=SubscriptionTool(rawValue:item.id).flatMap{model.accounts.state($0).checked}
                        let stamp=item.observed ?? checked
                        let prefix=item.observed==nil ? L("检查于 ","Checked "):L("更新于 ","Updated ")
                        let separate=ProviderAccess.Service(client:item.id) != nil
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.title+(stamp.map{" · "+prefix+menuTime($0,date:true,reference:now)} ?? "")).fontWeight(.medium)
                            if separate {
                                Text(L("单独授权，不参与最低额度","Separate account · Excluded from lowest quota")).foregroundStyle(Color.previewDetail)
                            }
                            ForEach(item.details.indices,id:\.self) {i in Text(item.details[i])}
                        }.fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
                    }
                    ForEach(attention) {tool in
                        let state=model.accounts.state(tool)
                        Button {menu.showSettings(.accounts,account:tool.id)} label:{
                            HStack(spacing:4) {
                                Text(tool.title+" · "+(state.showsGrokRecovery ? state.sidebarLabel(now):L("读数已过期","Reading expired")))
                                Spacer(minLength:0)
                                if !state.showsGrokRecovery {
                                    Text(state.schedule(model.refreshPolicy,at:now)).foregroundStyle(Color.previewDetail)
                                }
                                Image(systemName:"chevron.right").font(.system(size:10))
                            }.fixedSize(horizontal:false,vertical:true)
                        }.buttonStyle(PreviewHover(readableWhenDisabled:true)).disabled(navigationLocked)
                            .accessibilityHint(L("前往工具与账户","Open Tools & Accounts"))
                            .menuActionIdentifier("menu.expiredQuota."+tool.executable)
                    }
                }
            }
        }.font(ToukenType.detail).padding(9).frame(maxWidth:.infinity,alignment:.leading)
            .background(soft,in:RoundedRectangle(cornerRadius:ToukenLayout.groupRadius))
    }
    private func footer(now:Date)->some View {
        let read=MenuReadStatus(model,client:selection.tool,now:now)
        let label=showStatus ? L("收起状态","Hide status"):L("查看状态","Show status")
        let current=paused ? L("全部已暂停","All tracking paused") : model.clearing ? L("正在清除数据","Clearing data") : read.summary
        let editing=model.ui.editingSubscription != nil
        let open=model.ui.recordDetail != nil ? L("返回记录详情","Back to Record Details")
            : editing ? L("继续编辑订阅","Continue Editing Subscription")
            : navigationLocked ? L("返回设置","Back to Settings"):L("打开主窗口","Open Main Window")
        return HStack(spacing:5) {
            Button {toggleStatus()} label:{
                HStack(spacing:4) {
                    Image(systemName:showStatus ? "chevron.up.circle":"clock")
                    Text(label)
                    if !showStatus {Image(systemName:"chevron.down").font(.system(size:9,weight:.medium))}
                }.fixedSize().frame(height:28)
            }.help(showStatus ? L("收起状态详情","Hide status details"):L("查看用量和额度状态","View usage and quota status"))
                .accessibilityLabel(label+" · "+current)
                .accessibilityHint(showStatus ? L("收起状态详情","Hide status details"):L("展开状态详情","Show status details"))
                .menuActionIdentifier("menu.status")
                #if QUOTA_LAYOUT_TEST
                .background(MenuPositionProbe(section:"status."+label))
                #endif
            Spacer(minLength:3)
            Button {menu.showMain()} label:{
                HStack(spacing:4) {
                    ViewThatFits(in:.horizontal) {
                        Text(open).fixedSize()
                        Text(editing ? L("继续编辑","Continue Editing"):open)
                    }
                    Image(systemName:"arrow.up.forward.square")
                }.foregroundStyle(model.ui.linkTint)
            }.fontWeight(.medium).accessibilityLabel(open).menuActionIdentifier("menu.openMain")
                #if QUOTA_LAYOUT_TEST
                .background(MenuPositionProbe(section:"open."+open))
                #endif
        }.lineLimit(1).font(ToukenType.detail).foregroundStyle(Color.previewDetail).frame(height:48)
    }
}
