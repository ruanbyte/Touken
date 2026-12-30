import SwiftUI
import AppKit

private struct WindowFrame:NSViewRepresentable {
    final class Anchor:NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else {return}
            if window.toolbar == nil {
                window.toolbarStyle = .unifiedCompact
                window.toolbar = NSToolbar(identifier:"PreviewTitleBar")
                window.titlebarSeparatorStyle = .none
            }
            if window.frameAutosaveName.isEmpty {
                let name = "TokenPreviewOverview"
                window.setFrameUsingName(name)
                window.setFrameAutosaveName(name)
            }
            center.addObserver(self,selector:#selector(recover),name:NSApplication.didChangeScreenParametersNotification,object:nil)
            center.addObserver(self,selector:#selector(opened),name:NSWindow.didBecomeKeyNotification,object:window)
            center.addObserver(self,selector:#selector(closed),name:NSWindow.willCloseNotification,object:window)
            recover()
        }
        @objc private func opened() {MacMenuPreferences.shared.mainVisibility(true)}
        @objc private func closed() {
            DispatchQueue.main.async {
                if !NSApp.windows.contains(where:{$0.isVisible && $0.frameAutosaveName=="TokenPreviewOverview"}) {
                    MacMenuPreferences.shared.mainVisibility(false)
                }
            }
        }
        @objc private func recover() {
            guard let window,!window.styleMask.contains(.fullScreen),!window.isMiniaturized else {return}
            let frame = WindowPlacement.fit(window.frame,in:NSScreen.screens.map(\.visibleFrame),minimum:window.minSize)
            if frame != window.frame {window.setFrame(frame,display:true)}
        }
    }
    func makeNSView(context:Context) -> Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {}
}

struct Overview:View {
    @Bindable var model:Model
    @State private var shown:PreviewQuery?
    private var detail:Binding<Event?> {Binding(get:{ui.recordDetail},set:{ui.recordDetail=$0})}
    @State private var chartViewportFloor: CGFloat = 0
    @State private var viewport:CGSize = .zero
    // Give the scroll view its own lane in the existing trailing margin. The
    // clip view may lose a scrollbar's width on just one page, even with the
    // system preference set to overlay. Keep the document on the header grid.
    private var scrollerLane:CGFloat {
        NSScroller.scrollerWidth(for:.regular,scrollerStyle:.legacy)
    }
    @State private var rankingsHeight:CGFloat=196
    @State private var daySpace:OverviewSpace?
    @State private var inPlots=false
    @State private var position = ScrollPosition(idType:String.self,edge:.top)
    @FocusState private var searchFocus:Bool
    @State private var findRequested=false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var ui:PreviewUI {model.ui}
    var body:some View {
        HStack(spacing:0) {
            if model.sidebarVisible {
                let safe = ui.page != .detection && shown?.key.epoch == ui.privacyEpoch && shown?.key.reportID == ui.report?.id
                DashboardSidebar(model:model,result:safe ? shown:nil)
                    .transition(.move(edge:.leading).combined(with:.opacity))
            }
            if ui.page == .detection {
                DetectionDestination(model:model)
            } else {
                usage
            }
        }.background(Color.previewCanvas.ignoresSafeArea())
        .environment(\.toukenReduceMotion,ui.reduce)
        // Measure the minimum against the full content view, including the
        // transparent title bar, so its inset cannot push the footer offscreen.
        .frame(minWidth:1000,minHeight:593)
        .ignoresSafeArea(.container,edges:.top)
        .animation(ui.motion(reduced),value:model.sidebarVisible)
        .onChange(of:ui.privacyEpoch) {ui.recordDetail=nil;position.scrollTo(edge:.top);ExportJob.shared.cancel()}
        .onChange(of:ui.report?.id) {ui.recordDetail=nil}
        .onDisappear {ui.recordDetail=nil}
        .onChange(of:ui.filter) {resetActivityRange()}
        .onChange(of:model.search) {
            if ui.pendingReturn == nil {ui.markedRecord=nil}
        }
        .onChange(of:searchFocus) {ui.searchFocused = searchFocus}
        .sheet(item:detail){e in
            RecordSheet(model:model,event:e,pricing:shown?.key.pricingRevision == model.estimateRevision ? shown?.pricing?.table:nil)
        }
        .comparisonSheet(model)
        .sheet(isPresented:Binding(get:{ui.checkingGit},set:{ui.checkingGit=$0}),onDismiss:{ui.gitInspection.clear()}) {
            GitSheet(model:model,inspection:ui.gitInspection)
        }
        .sheet(isPresented:Binding(get:{ui.checkingExtensions},set:{ui.checkingExtensions=$0}),onDismiss:{ui.extensionInspection.clear()}) {
            ExtensionSheet(model:model,inspection:ui.extensionInspection)
        }
        .sheet(isPresented:Binding(get:{ui.checkingInstructions},set:{ui.checkingInstructions=$0}),onDismiss:{ui.instructionInspection.clear()}) {
            InstructionSheet(model:model)
        }
        .sheet(isPresented:$model.settings,onDismiss:{
            if ui.openDetectionLibrary {
                ui.openDetectionLibrary=false
                model.openDetection()
                if ui.page == .detection {model.detection.showLibrary=true}
            }
        }) {PreferencesView(model:model)}
        .onChange(of:ui.page) {_,p in
            if p != .overview {ui.pendingPlot=nil}
            if p != .project {ui.checkingInstructions=false;ui.checkingExtensions=false;ui.checkingGit=false}
            if p != .activity {ui.recordDetail=nil;findRequested=false;model.search = ""}
            clearInvalidReturn()
            if ui.pendingReturn == nil {position.scrollTo(edge:.top)}
        }
    }
    // Keep the dates, analysis tasks and empty state entirely outside detection.
    private var usage:some View {
        let key = QueryKey(model)
        let safe = shown?.key.epoch == key.epoch && shown?.key.reportID == key.reportID
        let ready = shown?.key == key
        let displayable = shown.map{key.canDisplay($0.key)} ?? false
        return VStack(spacing:0) {
            DashboardHeading(model:model,query:ready ? shown:nil,findRequested:$findRequested)
                .padding(.top,29)
            if ui.page.sidebarPage == .sessions {
                HStack(spacing:12) {
                    SessionPagePicker(model:model)
                    Spacer(minLength:4)
                }.frame(height:30).padding(.bottom,10)
            }
            if ui.page == .activity {
                HStack(spacing:12) {
                    if model.hasSessionBack {
                        Button {model.backToSessions()} label:{Label(L("返回会话列表","Back to Sessions"),systemImage:"chevron.left")}
                            .buttonStyle(.link).fixedSize().accessibilityIdentifier("records.backToSessions")
                    }
                    ActivitySearch(model:model,focus:$searchFocus,ready:displayable,count:shown?.rows.count ?? 0,
                                   matched:shown?.matches.count ?? 0)
                        // Find may navigate here before the field exists. Consume
                        // the request on the mounted field, never on a timer.
                        .task(id:findRequested) {
                            guard findRequested else {return}
                            await Task.yield()
                            guard ui.page == .activity, !Task.isCancelled else {return}
                            searchFocus=true
                            findRequested=false
                        }
                    ActivityFilters(model:model,result:displayable ? shown:nil)
                }.padding(.bottom,12)
            }
            if let q = shown,safe {
                let selectingTime = ui.page == .overview && q.key.scope.time != nil
                ScrollView {
                    contents(q,ready:displayable)
                        .environment(\.showsUsageCosts,displayable && !model.privacy && model.priceUpdates.enabled)
#if SWITCH_TIMING
                        .onChange(of:ready ? ui.page:nil,initial:true) {_,page in
                            if let page {SwitchTiming52.mark(page,2)}
                        }
#endif
                        .frame(width:viewport.width>0 ? viewport.width:nil,alignment:.leading)
                        .frame(minWidth:0,maxWidth:.infinity,alignment:.leading)
                        .frame(minHeight:selectingTime ? chartViewportFloor : nil,alignment:.top)
                }.scrollPosition($position)
                .padding(.trailing,-scrollerLane)
                .onGeometryChange(for:CGSize.self){$0.size} action:{viewport=$0}
                // Removing the rankings would otherwise remove the vertical
                // scrollbar, move every heat cell, and break a second click.
                // Reserve only the visible extent, never the entire old list.
                .onScrollGeometryChange(for:CGFloat.self) { g in
                    min(g.contentSize.height,g.containerSize.height+max(0,g.contentOffset.y)+1)
                } action: { _,floor in
                    if ui.page == .overview && q.key.scope.time == nil {chartViewportFloor=floor}
                }
                .onScrollGeometryChange(for:CGFloat.self) {max(0,$0.contentOffset.y + $0.contentInsets.top)} action:{ _,y in
                    if ui.pendingReturn == nil {ui.scroll=y}
                }
                // The session list and a project analysis can share the
                // same query. Restore the list even if its key didn't change.
                .task(id:ready ? ui.pendingReturn?.id : nil) {
                    guard ready,let saved=ui.pendingReturn,ui.page==saved.page else {return}
                    await Task.yield()
                    guard !Task.isCancelled,ui.pendingReturn?.id==saved.id,q.key==QueryKey(model) else {return}
                    if let id=saved.recordTarget(in:q.matches) {
                        position.scrollTo(id:id,anchor:.center)
                    } else {
                        ui.markedRecord=nil
                        position.scrollTo(y:saved.scroll)
                    }
                    searchFocus = saved.searchFocused && saved.page == .activity
                    // Deliver a single focus request after the restored plot is
                    // ready, even if the old query never mounted a chart.
                    if saved.page == .overview,let plot=saved.plotCursor,
                       (plot.heat ? q.plots.heat:q.plots.bars).contains(where:{$0.interval==plot.interval}) {
                        ui.pendingPlot=plot
                    }
                    ui.pendingReturn = nil
                }
                .onChange(of:model.search) {_,_ in
                    if ui.page == .activity && ui.pendingReturn == nil {position.scrollTo(edge:.top)}
                }
                .onChange(of:ui.activityOrder) {
                    if ui.page == .activity && ui.pendingReturn == nil {position.scrollTo(edge:.top);ui.markedRecord=nil}
                }
                .onChange(of:q.key.reportID,initial:true) {_,id in
                    if id != nil && ui.pendingReturn == nil {position.scrollTo(edge:.top)}
                }
                .scrollIndicators(.automatic)
                // PlotSeries deliberately ignores the time filter. Disabling this
                // scroll view on each selection would also discard keyboard focus.
                // Search stays editable while old rows are read-only.
                .disabled(!displayable && ui.page != .activity && (ui.page != .overview || q.key.period != key.period))
            } else {
                ProgressView(L("正在整理本机用量…","Loading usage from this Mac…")).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            HStack(spacing:9) {
                Color.clear.frame(width:16,height:16).overlay {
                    if !displayable {ProgressView().controlSize(.small)}
                    else if model.privacy {
                        Image(systemName:"eye.slash")
                            .help(model.privacyNotice+" ⇧⌘P")
                            .accessibilityLabel(model.privacyNotice)
                    }
                }
                Button {model.showDashboardSource()} label:{
                    Label {
                        if let label=model.dashboardRecordLabel {
                            Text(label).lineLimit(1)
                                .help(model.pendingVerification == nil ? L("查看各工具读取状态","See the status of each tool"):model.status)
                        } else {SyncStatus(model:model)}
                    } icon:{Image(systemName:"info.circle")}
                }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("dashboard.status")
                if displayable,let shown {
                    CoverageLink(model:model,query:shown)
                }
                if let date = ui.report?.captured {
                    Text(L("·  截至  ","·  As of  ")+localText(date,"M/d HH:mm:ss"))
                    if let r = ui.report, ui.reportChanged {
                        Button(L("记录有变化，重新载入","Records changed. Reload")){model.updateReport(r)}.buttonStyle(.link)
                    }
                } else if let checked = model.lastSuccessfulRead {
                    Text(L("·  最近更新 ","·  Updated ")+localText(checked,calendar.isDateInToday(checked) ? "HH:mm:ss":"M/d HH:mm:ss"))
                }
                if !model.rules.exclusions.isEmpty {
                    Button(L("已排除 "+String(model.rules.exclusionGroups.count)+" 个时段","Excluded periods: "+String(model.rules.exclusionGroups.count))){ui.settingsTab=PreferencePane.data.rawValue;model.settings=true}
                        .buttonStyle(.link).help(L("查看或取消排除","Review or restore excluded periods"))
                }
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail).padding(.vertical,10)
        }.padding(.horizontal,ToukenLayout.major).frame(maxWidth:.infinity,maxHeight:.infinity)
        .task(id:key) {
            let task = model.queryTask(key,reusing:shown)
            let updated = await withTaskCancellationHandler(operation:{try? await task.value},onCancel:{task.cancel()})
            guard !Task.isCancelled,key == QueryKey(model),let updated else {return}
            #if SWITCH_TIMING
            SwitchTiming52.mark(ui.page,1)
#endif
            let first = shown == nil && !ui.didEnter && !updated.rows.isEmpty
            if first {ui.didEnter = true}
            withAnimation(first && !reduced && !ui.reduce ? ToukenMotion.page:nil) {shown = updated}
        }
        .task(id:ReportCheck(model)) {
            guard let report=ui.report else {return}
            let frozen=model.snapshot
            let check=Task.detached(priority:.utility) {
                report.hasChanges(in:frozen)
            }
            let changed = await withTaskCancellationHandler(operation:{await check.value},onCancel:{check.cancel()})
            if !Task.isCancelled && ui.report?.id == report.id {ui.reportChanged = changed}
        }
        .onChange(of:key.period) {old,new in
            // A rolling window can lose a record without changing the selected
            // preset. Pinned reports keep their own rows across calendar changes.
            if ui.report==nil,let event=ui.recordDetail,!new.bounds.contains(event.row.date) {
                ui.recordDetail=nil
            }
            if !old.sameSelection(as:new) {resetActivityRange()}
        }
        .cohortSheet(model,query:ready ? shown:nil)
    }
    private func resetActivityRange() {
        clearInvalidReturn()
        if ui.page == .activity && ui.pendingReturn == nil {position.scrollTo(edge:.top)}
    }
    private func clearInvalidReturn() {
        if model.activeReturn == nil {ui.drillBack=nil}
        if let saved=ui.pendingReturn,saved.page != ui.page || saved.filter != ui.filter {ui.pendingReturn=nil}
        if ui.pendingReturn == nil {ui.markedRecord=nil}
    }
    @ViewBuilder private func contents(_ q:PreviewQuery,ready:Bool)->some View {
        VStack(alignment:.leading,spacing:14) {
            if let note=model.activeReturn?.analysisNote {
                Text(note).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    .frame(maxWidth:.infinity,alignment:.leading).accessibilityIdentifier("analysis.scopeChange")
            }
            // A selected empty bin is still a navigable chart. Keep the
            // same surface under the pointer instead of inserting a card above it.
            let browsingTime = ui.page == .overview && q.key.scope.time.map(q.key.period.bounds.overlaps) == true &&
                q.plots.bars.contains { $0.amount.count > 0 }
            if q.matches.isEmpty && !browsingTime {
                empty.disabled(!ready)
            } else if ui.page == .activity {
                ActivityList(model:model,result:q,selection:detail).disabled(!ready)
            } else {
                let emptyTime = browsingTime && q.rows.isEmpty
                if emptyTime {
                    VStack(spacing:8) {
                        Text(q.key.chartIncomplete ? L("所选时段暂无可核实的记录","No verified records for this period") : L("所选时段无记录","No records for this period")).font(.title3.weight(.semibold))
                        Text(L("选择图中的其他时段，或取消选择以查看整个日期范围。","Select another interval on the chart, or clear the selection to see the full date range."))
                            .foregroundStyle(Color.previewDetail)
                    }
                    .frame(maxWidth:.infinity).frame(height:109)
                    .overlay(alignment:.bottom) {Divider()}
                } else {
                    if ui.page != .sessions {
                        PreviewSummary(model:model,rows:q.rows,ranks:q.ranks,selection:q.key.scope.active || ui.report != nil,
                                       comparison:q.recordedComparison(model),recorded:q.comparison,
                                       cost:q.cost,costReady:ready).disabled(!ready)
                    }
                }
                switch ui.page {
                case .overview:
                    let next=OverviewSpace(range:q.key.period,sessions:q.plots.sessions.count,rankings:q.plots.showsRankings ? rankingsHeight:0)
                    let held=daySpace.flatMap{$0.range==next.range ? $0:nil}
                    let space=(q.key.scope.time != nil || inPlots) ? (held ?? next):next
                    PreviewPlots(model:model,series:q.plots,sessionScope:q.ranks.totals,
                                 height:space.plotHeight(viewport))
                        .padding(.bottom,space.nextGroupInset(viewport))
                        .onHover {inPlots=$0}
                        .onChange(of:next,initial:true) {_,value in
                            if held==nil || (!inPlots && q.key.scope.time==nil) {daySpace=value}
                        }
                        .onChange(of:inPlots) {_,_ in if q.key.scope.time==nil {daySpace=next}}
                    if !emptyTime && q.plots.showsRankings {
                        PreviewRankings(model:model,projects:q.projects,models:q.models,ranks:q.ranks,
                                        showProjects:q.plots.commonProject==nil,showModels:q.plots.commonModel==nil)
                            .onGeometryChange(for:CGFloat.self){$0.size.height.rounded(.up)} action:{height in
                                // A pinned hour can collapse one or both rankings. Never feed
                                // that temporary height back into the unfiltered hit map.
                                if q.key.scope.time==nil && ui.filter.time==nil {rankingsHeight=height}
                            }
                            .disabled(!ready)
                    }
                case .sessions:
                    SessionAnalysis(model:model,query:q,wide:viewport.width>=850).disabled(!ready)
                case .model,.project:
                    if !q.agentChoices.isEmpty {
                        AgentFilter(model:model,query:q).font(.callout).monospacedDigit().disabled(!ready)
                    }
                    PreviewAnalysis(model:model,rows:ui.page == .project ? q.projects:q.models,isProject:ui.page == .project,range:q.key.period,ranks:q.ranks,comparison:q.attributionComparison(model),attribution:q.attribution).disabled(!ready)
                    ImpactPanel(model:model,query:q,isProject:ui.page == .project).disabled(!ready)
                case .activity,.detection:EmptyView()
                }
            }
        }.padding(.bottom,8)
    }
    private var empty:some View {
        VStack(spacing:10) {
            Image(systemName:model.search.isEmpty ? "chart.bar.xaxis":"magnifyingglass").font(.system(size:32,weight:.medium)).foregroundStyle(Color.previewDetail).padding(.bottom,4).accessibilityHidden(true)
            ToolEmptyHint(model:model)
            if ui.page == .project {
                HStack {ExtensionButton(model:model);InstructionButton(model:model)}
            }
        }.frame(maxWidth:500).multilineTextAlignment(.center).padding(22)
            .frame(maxWidth:.infinity)
            .containerRelativeFrame(.vertical) { size,_ in max(190,size*0.78) }
            .previewCard()
    }
}

struct DetectionDestination:View {
    let model:Model
    @AccessibilityFocusState(for:.voiceOver) private var readingTitle:Bool
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                if model.connected && !model.sidebarVisible {
                    Button {model.sidebarVisible=true} label:{
                        Image(systemName:"sidebar.left").font(.system(size:16)).frame(width:30,height:32)
                    }.buttonStyle(PreviewHover(pill:true))
                        .help(L("展开侧栏","Show Sidebar")).accessibilityLabel(L("展开侧栏","Show Sidebar"))
                }
                Text(PreviewPage.detection.localizedTitle).font(ToukenType.page).fixedSize()
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($readingTitle)
                    .onAppear {if NSWorkspace.shared.isVoiceOverEnabled {readingTitle=true}}
                Spacer(minLength:4)
                if model.connected && !model.sidebarVisible {UpdateShortcut(updates:.shared)}
                if !model.connected || model.activeReturn?.origin.page == .activity {
                    Button(model.connected ? L("返回记录","Back to Records"):L("返回设置","Back to Setup")) {
                        model.leaveDetection()
                    }.buttonStyle(.link).accessibilityIdentifier("detection.back")
                }
                DetectionToolbar(model:model)
            }.frame(height:60)
                .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()).allowsWindowActivationEvents(true))
                .padding(.top,29)
            DetectionPage(model:model)
        }.padding(.horizontal,ToukenLayout.major)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .accessibilityIdentifier("detection.destination")
    }
}

private struct SessionPagePicker:View {
    let model:Model
    private var ui:PreviewUI {model.ui}
    private var selection:PreviewPage {
        ui.selectedPage.sidebarPage == .sessions ? ui.selectedPage : ui.page
    }
    var body:some View {
        Picker(L("会话视图","Session view"),selection:Binding(get:{selection},set:{page in
            ui.selectPage(page) {
                if model.activeReturn?.origin.page==page {model.returnToList()}
                else {model.openUsage(page)}
            }
        })) {
            Text(L("时间线","Timeline")).tag(PreviewPage.sessions)
            Text(PreviewPage.activity.localizedTitle).tag(PreviewPage.activity)
        }.pickerStyle(.segmented).labelsHidden().frame(width:218,alignment:.leading)
            .accessibilityIdentifier("sessions.view")
#if SWITCH_TIMING
            .onChange(of:selection,initial:true) {_,page in
                if page == .activity {SwitchTiming52.mark(page,0)}
            }
#endif
    }
}

struct ActivitySearch:View {
    @Bindable var model:Model
    let focus:FocusState<Bool>.Binding
    let ready:Bool
    let count:Int
    var matched:Int? = nil
    var body:some View {
        HStack(spacing:8) {
            Image(systemName:"magnifyingglass").foregroundStyle(Color.previewDetail)
            TextField(L("搜索工具、项目、模型或 #会话编号","Search tools, projects, models or #ID"),text:$model.search)
                .help(L("粘贴会话短编号（如 #A12BC），或组合条件（如「工具:Codex 模型:gpt」）。含空格的名称可用引号括起。","Paste a session tag like #A12BC or combine filters like tool:Codex model:gpt. Put names with spaces in quotes."))
                .accessibilityLabel(L("搜索全部记录","Search all records"))
                .textFieldStyle(.plain).focused(focus)
                .accessibilityIdentifier("activity.search")
                .onKeyPress(.escape) {
                    if model.search.isEmpty {focus.wrappedValue=false}
                    else {model.search=""}
                    return .handled
                }
            if !model.search.isEmpty {
                Button {
                    model.search = ""
                    focus.wrappedValue = true
                } label:{Image(systemName:"xmark.circle.fill")}
                    .buttonStyle(.plain).foregroundStyle(Color.previewDetail)
                    .accessibilityLabel(L("清空搜索","Clear search")).help(L("清空搜索","Clear search"))
                if let summary = ready ? model.searchSummary(matched:matched ?? count,count:count) : L("正在搜索…","Searching…") {
                    Text(summary).font(.callout).monospacedDigit().foregroundStyle(Color.previewDetail).fixedSize()
                }
            }
        }.padding(.horizontal,13).frame(height:37)
            .background(.primary.opacity(0.055),in:PreviewContour.row)
            .overlay {
                if focus.wrappedValue {
                    PreviewContour.row.strokeBorder(model.ui.chartTint.opacity(0.8),lineWidth:1.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct CoverageLink:View {
    let model:Model
    let query:PreviewQuery
    @State private var open=false
    @State private var detailsHeight:CGFloat=160

    private func fields(_ t:RankTotals) -> String {
        PreviewPart.allCases.compactMap { part -> String? in
            let known=part.value(t).known
            guard known < t.count else {return nil}
            return part.title+" "+known.formatted()+"/"+t.count.formatted()
        }.joined(separator:" · ")
    }

    @ViewBuilder private func section(_ title:String,_ notes:[(tool:Int,detail:String)],_ missing:String) -> some View {
        if !notes.isEmpty || !missing.isEmpty {
            Text(title).fontWeight(.semibold)
            if !missing.isEmpty {
                Text(L("有明细的记录　","Records with details  ")+missing)
            }
            ForEach(notes,id:\.tool) { item in
                Button {open=false;model.showAccount(item.tool)} label:{
                    Label(clients[item.tool],systemImage:"gearshape")
                }.buttonStyle(.link)
                Text(item.detail).foregroundStyle(Color.previewDetail)
            }
        }
    }

    var body:some View {
        let current=model.usageCoverageNotes
        let c=model.ui.page == .activity ? nil:query.comparison
        let prior=c.map{model.usageCoverageNotes(client:query.key.scope.coverageClient,bounds:$0.prior.bounds)} ?? []
        let a=fields(query.matchedTotals), b=c.map{fields($0.totals)} ?? ""
        let notice=model.ui.page == .activity ? nil:query.comparisonNotice(model)
        let excluded=model.ui.page == .activity && model.selectionHasExclusions
        if !current.isEmpty || !prior.isEmpty || !a.isEmpty || !b.isEmpty || notice != nil || excluded {
            let restricted = query.matches.isEmpty && model.readFailure != nil
            let label = !current.isEmpty ? (restricted ? L("查看读取限制","Review read limits"):L("仅含已读记录","Recorded only")) :
                !prior.isEmpty ? L("上期仅含已读记录","Prior period partially read") :
                !a.isEmpty || !b.isEmpty ? L("部分字段缺失","Missing details") :
                excluded ? L("已排除部分时段","Some intervals excluded") : L("对比说明","About comparison")
            Button {open.toggle()} label:{Label(label,systemImage:"info.circle").fixedSize()}
                .buttonStyle(.link).accessibilityIdentifier("usage.coverage")
                .popover(isPresented:$open) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:9) {
                            if excluded {
                                Text(L("已按你的规则排除部分时段。","Your exclusion rules apply to these dates."))
                                Button(L("查看排除规则","Review Exclusions")) {
                                    open=false;model.ui.settingsTab=PreferencePane.data.rawValue;model.settings=true
                                }.buttonStyle(.link)
                            }
                            if let notice {
                                Text(notice)
                                if c?.unequalGaps == true {
                                    Button(L("查看排除规则","Review Exclusions")) {
                                        open=false;model.ui.settingsTab=PreferencePane.data.rawValue;model.settings=true
                                    }.buttonStyle(.link)
                                }
                            }
                            section(L("本期 · ","Current · ")+(c?.current.caption ?? query.key.period.caption),current,a)
                            if let c {section(c.label+" · "+c.prior.caption,prior,b)}
                        }.frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                            .font(ToukenType.body).padding(16)
                            .onGeometryChange(for:CGFloat.self) {ceil($0.size.height)} action:{detailsHeight=$0}
                    }.frame(width:365,height:min(340,detailsHeight)).scrollBounceBehavior(.basedOnSize)
                }
        }
    }
}

struct DashboardHeading:View {
    let model:Model
    let query:PreviewQuery?
    @Binding var findRequested:Bool
    var updates:SoftwareUpdates = .shared
    @State private var calendarOpen = false
    @AccessibilityFocusState(for:.voiceOver) private var readingTitle:Bool
    var ui:PreviewUI {model.ui}
    private func dates(compact:Bool)->some View {
        TimelineView(.everyMinute) {tick in dates(compact:compact,at:tick.date)}
            .fixedSize()
    }
    private func dates(compact:Bool,at now:Date)->some View {
        let r = model.periodRange
        let empty=r.isAllTime && model.snapshot.isEmpty
        let caption=empty ? L("尚无记录","No records"):r.toolbarCaption(compact:compact)
        let name:String
        if r.isLast24Hours && r.rollingOffset==0 && !calendar.isDate(r.lastDay,inSameDayAs:now) {
            // The narrow toolbar omits the full interval. Preserve the date of
            // the last scan there, even when the Mac wakes on another day.
            name=compact ? RecentRange.last24Hours.displayTitle(through:r.lastDay,at:now):L("24 小时","24 hours")
        } else {
            name=r.isCustom ? L("\(r.days) 天",AppLanguage.count(String(r.days),"day")) : r.shortCaption
        }
        return HStack(spacing:4) {
            Button {model.movePeriod(-1)} label:{Image(systemName:"chevron.left").frame(width:29,height:29)}
                .disabled(r.isAllTime || (r.isLast24Hours ? r.start <= model.snapshot.oldestDate : model.offset+r.days > model.snapshot.oldestDay))
                .help(L("上一期","Previous period")).accessibilityLabel(L("上一期","Previous period"))
            Button {calendarOpen.toggle()} label:{
                HStack(spacing:8) {
                    if !r.isLast24Hours || !compact || r.rollingOffset>0 {
                        Text(caption).lineLimit(1).monospacedDigit()
                        Divider().frame(height:15)
                    }
                    Text(name)
                    Image(systemName:"chevron.down").font(.system(size:10)).foregroundStyle(Color.previewDetail)
                }.frame(height:31).contentShape(Rectangle())
            }
            .accessibilityLabel(L("选择日期或对比时段，","Choose dates or compare periods, ")+name+" · "+caption)
            .accessibilityIdentifier("range.menu")
            .help(L("选择日期范围或对比时段","Choose dates or compare periods"))
            .popover(isPresented:$calendarOpen) {IntervalEditor(model:model)}
            Button {model.movePeriod(1)} label:{Image(systemName:"chevron.right").frame(width:29,height:29)}
                .disabled(model.offset==0).help(L("下一期","Next period")).accessibilityLabel(L("下一期","Next period"))
            if model.offset>0 && ui.subscription == nil {
                Button {model.latestPeriod()} label:{
                    Image(systemName:"arrow.right.to.line").frame(width:28,height:29)
                }.accessibilityLabel(L("回到最新","Latest")).help(L("回到最新","Latest"))
            }
        }.font(ToukenType.action).fixedSize()
            .padding(.horizontal,4).frame(height:36).previewGlassGroup()
    }
    private func toolbar(width:CGFloat)->some View {
        let compact=width<820
        let shortBasis=compact && (model.periodRange.isCustom || ui.filter.time != nil ||
            model.hasSessionBack || (!AppLanguage.isChinese && model.periodRange.days>1))
        return HStack(spacing:10) {
            if !model.sidebarVisible {
                Button {model.sidebarVisible=true} label:{Image(systemName:"sidebar.left").font(.system(size:16)).frame(width:30,height:32)}
                    .buttonStyle(PreviewHover(pill:true)).help(L("展开侧栏","Show Sidebar")).accessibilityLabel(L("展开侧栏","Show Sidebar"))
            }
            if ui.page != .activity && model.hasSessionBack {
                Button {model.backToSessions()} label:{Image(systemName:"chevron.left").frame(width:24,height:28)}
                    .buttonStyle(PreviewHover(pill:true)).help(L("返回会话列表","Back to Sessions")).accessibilityLabel(L("返回会话列表","Back to Sessions"))
                    .accessibilityIdentifier("analysis.returnToSessions")
            }
            Text(ui.page.sidebarPage.localizedTitle).font(ToukenType.page).fixedSize()
            #if PERIOD_MATRIX_TEST
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PeriodMatrix53.frames["title"]=$0 }
            #endif
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($readingTitle)
                .onChange(of:ui.report != nil,initial:true) {
                    // Both the popover button and the report's Back link
                    // disappear. Give VoiceOver a destination in this window.
                    guard NSWorkspace.shared.isVoiceOverEnabled,
                          ui.report != nil || (ui.pendingReturn != nil && ui.pendingReturn?.searchFocused==false)
                    else {return}
                    readingTitle=true
                }
            if !contextualRow && ui.filter.active {FilterStrip(model:model)}
            Spacer(minLength:1)
            if ui.report==nil {
                dates(compact:compact)
            }
            HStack(spacing:10) { controls(compact:compact,shortBasis:shortBasis) }
            #if PERIOD_MATRIX_TEST
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { PeriodMatrix53.frames["actions"]=$0 }
            #endif
        }.frame(width:width,height:60)
            .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()).allowsWindowActivationEvents(true))
    }
    // A lone time chip fits next to the title. Selecting a time bin must not
    // displace the chart under the pointer or remove its keyboard focus.
    private var contextualRow:Bool {
        ui.report != nil || model.subscriptionLabel != nil ||
        (model.activeReturn != nil && !model.hasSessionBack) ||
        ui.filter.conditionCount > (ui.filter.time == nil ? 0:1) || model.needsTimeReturn
    }
    var body:some View {
        VStack(spacing:0) {
            // Use the actual proposal. A long cross-year caption can otherwise
            // enlarge the measured row itself and prevent the compact layout.
            GeometryReader { proxy in
                toolbar(width:proxy.size.width)
            }.frame(height:60)
            if contextualRow {context.padding(.bottom,6)}
        }
        .overlay(alignment:.topTrailing) {
            if let message=ExportJob.shared.completion {
                Label(message,systemImage:"checkmark.circle.fill")
                    .font(ToukenType.action).foregroundStyle(ui.linkTint).fixedSize()
                    .accessibilityIdentifier("export.success").offset(y:-15).allowsHitTesting(false)
            }
        }
    }
    private var context:some View {
        HStack(spacing:9) {
            if !model.hasSessionBack,let back=model.activeReturn {
                Button {model.returnToList()} label:{Label(back.label,systemImage:"chevron.left")}
                    .fixedSize().buttonStyle(.link).accessibilityIdentifier("analysis.returnToActivity")
            }
            if let report=ui.report {
                if model.activeReturn == nil {
                    Button {model.returnFromReport()} label:{Label(L("返回","Back to ")+report.previous.page.localizedTitle,systemImage:"chevron.left")}
                        .fixedSize().accessibilityIdentifier("report.return").buttonStyle(.link)
                }
                let count=report.rows.count.formatted()
                let time=usageStamp(report.captured,reference:Date(),includeDay:!calendar.isDateInToday(report.captured))
                let pinned=L("已固定 \(count) 条 · 截至 \(time)","\(AppLanguage.count(count,"pinned record")) · As of \(time)")
                ViewThatFits(in:.horizontal) {
                    Label(pinned,systemImage:"lock").fixedSize()
                    Label("\(count) · \(time)",systemImage:"lock").fixedSize()
                }
                    .accessibilityLabel(pinned).monospacedDigit().foregroundStyle(Color.previewDetail)
                    .help(L("截至 ","As of ")+time+L("。返回原页面后可更改日期。",". Go back to change the dates."))
                Text(report.title).lineLimit(1).truncationMode(.middle).help(report.title)
            } else {
                if let label=model.subscriptionLabel {
                    Button {model.stopFollowingSubscription()} label:{
                        Label(label,systemImage:"xmark.circle").lineLimit(1)
                    }.buttonStyle(.link).help(L("保留当前日期，停止跟随订阅周期","Keep these dates and stop following the billing cycle"))
                }
                if model.offset>0 && ui.subscription != nil {
                    Button(L("回到本期","Current cycle")){model.latestPeriod()}.buttonStyle(.link).fixedSize()
                }
            }
            if ui.filter.active {FilterStrip(model:model)}
            Spacer(minLength:0)
        }.font(ToukenType.body).frame(height:26)
    }
    @ViewBuilder private func controls(compact:Bool,shortBasis:Bool)->some View {
        UsageBasisMenu(ui:ui,compact:false,iconOnly:shortBasis)
        HStack(spacing:3) {
            Button {
                ui.cancelPendingPage()
                if ui.page != .activity {model.openUsage(.activity)}
                if ui.pendingReturn?.page == .activity {ui.pendingReturn?.searchFocused=true}
                findRequested=true
            } label:{Image(systemName:"magnifyingglass").frame(width:31,height:31)}
                .keyboardShortcut("f").help(L("搜索全部记录 (⌘F)","Search all records (⌘F)")).accessibilityLabel(L("搜索全部记录","Search all records"))
            ExportMenu(model:model,query:query,compact:compact)
            if !compact {
                Button {MenuController.shared.toggle()} label:{Image(systemName:"menubar.rectangle").frame(width:31,height:31)}
                    .help(L("菜单栏面板  ⇧⌘B","Menu bar panel  ⇧⌘B")).accessibilityLabel(L("菜单栏面板","Menu bar panel"))
            }
            if !model.sidebarVisible {
                UpdateShortcut(updates:updates)
                if !compact {PreviewAppearanceButton(ui:ui)}
            }
        }.padding(.horizontal,4).font(.system(size:16)).frame(height:36).previewGlassGroup()
    }
}

struct FilterStrip:View {
    let model:Model
    var ui:PreviewUI {model.ui}
    func chip(_ name:String,clear:@escaping ()->Void)->some View {
        Button(action:clear) {
            HStack(spacing:6) {Text(name).lineLimit(1).truncationMode(.middle);Image(systemName:"xmark").imageScale(.small)}
                .padding(.horizontal,8).frame(height:24)
                .background(.primary.opacity(0.065),in:Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).help(L("移除 ","Remove ")+name).accessibilityLabel(L("移除筛选条件，","Remove filter, ")+name)
    }
    var body:some View {
        let f = ui.filter
        HStack(spacing:6) {
            if let i = f.client {chip(clients[i]){ui.filter.client = nil}}
            if let agent=f.agent {chip(agent.localizedTitle){ui.filter.agent=nil}}
            if let p = f.project {chip(model.snapshot.names[p] == nil && p != "-" ? L("项目暂无记录","No records for this project") : model.name(p)){ui.filter.project = nil}}
            if let m = f.model {chip(RankKind.model.name(m,model:model)){ui.filter.model = nil}}
            if f.time != nil {
                chip(f.timeTitle){ui.filter.clearTime()}
                if model.needsTimeReturn {
                    Button(L("回到该时段","Return to period")){model.restoreSelectedTime()}.fixedSize()
                        .help(L("当前范围未完整覆盖所选时段，恢复原日期范围","Restore the original dates to see the full selection"))
                }
            }
            if f.session != nil {chip(model.sessionFilterLabel(f)){ui.filter.session=nil;ui.filter.sessionTitle=""}}
            if f.conditionCount > 1 {
                Button(L("清除筛选","Clear Filters")){ui.filter = SelectionScope()}.buttonStyle(.link).fixedSize()
            }
        }.font(ToukenType.detail)
    }
}

#if !CANDIDATE_TEST
@main @MainActor enum ToukenLauncher {
    static func main() {
        // Exercise dyld's hardened-runtime library validation in the actual
        // signed executable. Never open a user store or start networking here.
        if CommandLine.arguments.dropFirst().first == "--verify-launch" {
            #if TOUKEN_SPARKLE
            guard UpdateSource(info:Bundle.main.infoDictionary ?? [:]) != nil,
                  NSClassFromString("SPUUpdater") != nil else {exit(2)}
            #else
            guard Bundle.main.object(forInfoDictionaryKey:"SUFeedURL") == nil else {exit(2)}
            #endif
            guard LocalPricing.effective(custom:nil) != nil else {exit(3)}
            print("Touken launch verified")
            return
        }
        #if TOUKEN_ALERT_DEMO
        guard Bundle.main.bundleIdentifier=="local.interaction.tokenpreview.validation" else {exit(2)}
        if CommandLine.arguments.contains("--check-alert-demo") {
            AlertDemo.check()
            return
        }
        AlertDemo.main()
        #else
        PreviewApp.main()
        #endif
    }
}
#endif
// The updater can ask to defer a relaunch. Quit and install-on-quit can
// bypass that callback, so AppKit also checks the same live work at exit.
enum ExitProtection:Equatable {
    case writing, detection, authorization, editing
    var message:String {
        switch self {
        case .writing:return L("正在写入或导出数据，请在操作结束后再试。","Touken is saving or exporting data. Try again when it finishes.")
        case .detection:return L("本轮模型检测尚未完成。退出会清除草稿和本轮回答，无法恢复。","This model test is unfinished. Quitting will permanently discard the draft and replies from this test.")
        case .authorization:return L("登录或授权仍在进行。退出会中断操作，之后需要重新授权。","Sign-in or authorization is still in progress. If you quit, you’ll need to start again.")
        case .editing:return L("有操作尚未完成。退出可能会丢失未保存的更改。","You have unfinished work. If you quit, you may lose unsaved changes.")
        }
    }
}

extension Model {
    @MainActor var exitProtection:ExitProtection? {
        if clearing || ExportJob.shared.active || accounts.providers.changingCredentials {return .writing}
        if activeDetection?.session.hasUnfinishedWork == true {return .detection}
        if teamSchedule.phase.transitioning || accounts.providers.authorizing || accounts.states.values.contains(where: \.signingIn) ||
            guided.states.values.contains(where: {$0 == .waiting || $0 == .checking}) {return .authorization}
        if settingsLocked || NSApp?.windows.contains(where: { $0.attachedSheet?.attachedSheet != nil }) == true {return .editing}
        return nil
    }
    @MainActor var shouldDelayUpdate:Bool {
        exitProtection != nil || loading || ui.gitInspection.busy || NSApp?.modalWindow != nil
    }

    // AppKit rejects the updater's Quit AppleEvent while a sheet is attached.
    // Wait through SwiftUI's dismissal animation, and never discard an editor.
    @MainActor func waitForUpdateRestart()->Bool {
        guard !shouldDelayUpdate else {return true}
        if settings {
            leaveSettings(.close)
            return true
        }
        if showingUpdatePanel {
            showingUpdatePanel=false
            return true
        }
        return NSApp?.windows.contains(where: {$0.attachedSheet != nil}) == true
    }
}

@MainActor final class ToukenAppDelegate:NSObject,NSApplicationDelegate {
    weak var model:Model?

    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        terminationReply { reason in
            let alert=NSAlert()
            alert.messageText=reason == .writing ? L("请稍候","Please Wait"):L("仍要退出 Touken 吗？","Quit Touken anyway?")
            alert.informativeText=reason.message
            alert.addButton(withTitle:reason == .writing ? L("好","OK"):L("继续操作","Keep Working"))
            if reason != .writing {
                alert.addButton(withTitle:L("仍然退出","Quit Anyway")).hasDestructiveAction=true
            }
            sender.activate()
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    func terminationReply(confirm:(ExitProtection)->Bool)->NSApplication.TerminateReply {
        guard let reason=model?.exitProtection else {return .terminateNow}
        let approved=confirm(reason)
        // Modal dialogs run the event loop. Don't discard newly started work.
        guard reason != .writing, approved, model?.exitProtection == reason else {return .terminateCancel}
        return .terminateNow
    }
}

struct PreviewApp:App {
    @NSApplicationDelegateAdaptor(ToukenAppDelegate.self) private var appDelegate
    @State private var model:Model = {
        #if CANDIDATE_TEST && WINDOW_PROBE
        return WindowProbe.makeModel()
        #else
        let model = Model(preferences:.standard)
        model.prepareHistory(at:History.location)
        #if !CANDIDATE_TEST
        DetectionWorkspace.maintainHistory(for:model,nextTo:History.location)
        #endif
        if UserDefaults.standard.data(forKey:"windowLayout") == nil {model.period = 1}
        model.wantsInspector = false
        return model
        #endif
    }()
    var body:some Scene {
        // NSStatusItem isn't a SwiftUI scene. A lone Window scene would
        // terminate when closed. Use one stable value so reopen brings the
        // same dashboard forward without introducing a second reader.
        WindowGroup(ToukenBrand.name,id:"overview",for:String.self) { _ in
            Group {
                if model.readingBlocked {
                    ReadingRecovery(history:model.historyBlocked,legacy:model.legacyRestoreBlocked) {model.presentUpdates()}
                }
                else if model.connected { Overview(model:model) }
                else { Connect(model:model).frame(minWidth:640,minHeight:420,maxHeight:.infinity) }
            }.updatePanel(for:model,updates:SoftwareUpdates.shared)
                .environment(\.locale,AppLanguage.locale).preferredColorScheme(model.ui.scheme)
                .background(WindowFrame()).background(MenuHost(model:model))
                .alert(L("已撤销上次未完成的恢复","Incomplete restore undone"),isPresented:$model.historyRecovered) {
                    Button(L("好","OK"),role:.cancel) {}
                } message: {
                    Text(L("已还原到恢复前的本机用量记录。需要时可在「数据管理」中重新选择备份。","Your local usage is back to where it was before the restore. To try again, choose a backup in Data Management."))
                }
                .onChange(of:model.layout) { model.saveLayout() }
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in
                    model.priceUpdates.stop()
                    model.teamSchedule.stop()
                }
                .onAppear {
                    appDelegate.model=model
                    #if CANDIDATE_TEST && WINDOW_PROBE
                    WindowProbe.start(model)
                    #else
                    model.restore()
                    if model.connected {model.accounts.start()}
                    SoftwareUpdates.shared.start(hasShortcut:{ [weak model = model] in
                        model?.needsUpdatePanel == false && NSApp.windows.contains {
                            $0.isVisible && !$0.isMiniaturized && $0.frameAutosaveName=="TokenPreviewOverview"
                        }
                    }) { [weak model = model] in
                        model?.waitForUpdateRestart() ?? false
                    }
                    NSApp.activate()
                    #endif
                }
                #if !CANDIDATE_TEST || !WINDOW_PROBE
                .onChange(of:model.connected) {if model.connected {model.accounts.start()}}
                #endif
        } defaultValue: { "main" }
        .defaultSize(width:1216,height:822).windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after:.appInfo) {
                if SoftwareUpdates.shared.available {
                    Button(L("检查更新…","Check for Updates…")){
                        MenuController.shared.showMain { source in
                            if SoftwareUpdates.shared.updateVersion==nil {source.presentUpdates()}
                            SoftwareUpdates.shared.check()
                        }
                    }.disabled(MenuController.shared.navigationLocked(model) || !SoftwareUpdates.shared.canOpen)
                } else if !model.needsUpdatePanel {
                    Button(L("软件更新…","Software Update…")){MenuController.shared.showSettings(.updates)}
                        .disabled(MenuController.shared.navigationLocked(model))
                }
            }
            CommandGroup(after:.appSettings) {
                Menu(L("语言","Language")) {
                    Picker(L("语言","Language"),selection:Binding(get:{model.ui.language},set:{model.ui.language=$0})) {
                        ForEach(AppLanguage.allCases,id:\.self) {lang in Text(lang.label).tag(lang)}
                    }.pickerStyle(.inline)
                    Divider()
                    Text(L("退出并重新打开 Touken 后生效","Changes apply when you reopen Touken."))
                }.disabled(model.settingsLocked)
            }
            CommandGroup(replacing:.newItem) {
                Button(L("显示主窗口","Show Main Window")){MenuController.shared.showMain()}.keyboardShortcut("1",modifiers:.command)
            }
            CommandGroup(after:.toolbar) {
                Button(model.sidebarVisible ? L("收起侧栏","Hide Sidebar"):L("展开侧栏","Show Sidebar")) {model.sidebarVisible.toggle()}
                    .keyboardShortcut("s",modifiers:[.command,.option])
                    .disabled(!model.connected || model.settings)
                Button(model.ui.page == .detection ? L("返回上一页","Go Back") : model.activeReturn?.label ?? L("返回上一页","Go Back")) {
                    if model.ui.page == .detection {model.backInDetection()}
                    else if model.activeReturn != nil {model.returnToList()}
                    else if model.ui.report != nil {model.returnFromReport()}
                }.keyboardShortcut("[").disabled(model.settings || model.ui.recordDetail != nil ||
                    (model.ui.page != .detection && model.activeReturn == nil && model.ui.report == nil))
                Divider()
                Button(L("打开或收起菜单栏面板","Toggle Menu Bar Panel")){MenuController.shared.toggle()}.keyboardShortcut("b",modifiers:[.command,.shift])
                Button(model.ui.floatingQuota ? L("关闭悬浮额度栏","Hide Floating Quota Bar"):L("显示悬浮额度栏","Show Floating Quota Bar")){model.toggleFloatingQuota()}
                    .keyboardShortcut("e",modifiers:[.shift,.command])
                    .disabled(!model.canToggleFloatingQuota)
                Button(L("切换深浅色","Toggle Light or Dark Mode")) {
                    let dark=model.ui.scheme.map{$0 == .dark} ?? (NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua)
                    model.ui.appearance=dark ? 1:2
                }.keyboardShortcut("l",modifiers:[.command,.shift])
                Toggle(L("隐藏项目名和订阅，暂停预算提醒","Hide Project Names and Subscriptions, Pause Budget Alerts"),isOn:model.privacyControl)
                    .keyboardShortcut("p",modifiers:[.command,.shift])
                    .disabled(model.settingsLocked)
            }
            CommandGroup(replacing:.appSettings) {
                if model.needsUpdatePanel {
                    Button(L("软件更新…","Software Update…")) {
                        MenuController.shared.showMain { $0.presentUpdates() }
                    }.keyboardShortcut(",")
                } else {
                    Button(L("设置…","Settings…")){MenuController.shared.showMain(settings:true)}.keyboardShortcut(",")
                }
            }
        }
    }
}
