import SwiftUI

extension Model {
    // Query totals ignore just the client filter. Files, installed apps and
    // accounts are not usage. A measured zero is still a usable result.
    func measurableTools(_ sums:[Int:UsageSum])->[Int] {
        availableTools.filter { (sums[$0]?.known ?? 0)>0 }
    }
    func showAccount(_ id:Int) {
        ui.accountSelection=id
        ui.settingsTab=PreferencePane.accounts.rawValue
        settings=true
    }
}

extension OnlineState {
    func sidebarLabel(_ now:Date)->String {
        if signingIn {return L("授权中","Authorizing")}
        if error == .regionRestricted {return L("地区不可用","Unavailable here")}
        if grokMigration {return L("需重新连接","Reconnect")}
        if error == .changedAccount {return L("账户已变更","Account changed")}
        if grokLoginUnsupported {return L("查看用量","View usage")}
        if grokCheckPending {return L("待检查额度","Check quota")}
        if grokQueryExpired {return L("需恢复额度","Restore quota")}
        if needsLogin {return L("需登录","Sign in")}
        if !validWindows(now).isEmpty {return verifiedAccount ? L("仅额度","Quota only"):L("账户未核实","Unverified")}
        if busy {return L("查询中","Checking")}
        if error == .noQuota || reply?.windows.isEmpty == true {return L("未提供额度","No quota data")}
        return error == nil ? L("待更新","Pending"):L("查询失败","Check failed")
    }
}

extension Model {
    @MainActor func openDetection() {
        ui.cancelPendingPage()
        guard !readingBlocked, !settingsLocked, ui.page != .detection else {return}
        if let session=activeDetection?.session,!session.active {
            session.source="";session.target=""
        }
        detailID=nil
        if connected {
            // Reuse the same return path as a drill-down, including search focus,
            // filters, pinned snapshots and scroll position.
            openUsage(.detection)
        } else {
            ui.page = .detection
        }
    }

    @MainActor func openDetection(from event:Event) {
        let name=event.model
        guard connected, !readingBlocked, !settingsLocked, ui.page == .activity,
              clients.indices.contains(event.client), !RankKind.isUnspecified(name) else {return}
        // Capture this exact row before leaving the search or pinned report.
        // No prompt, conversation, project or account data leaves this page.
        ui.markedRecord=event.id
        openDetection()
        if ui.page == .detection {
            detection.prepare(source:clients[event.client],target:name)
        }
    }

    @MainActor func backInDetection() {
        guard ui.page == .detection else {return}
        if let work=activeDetection,work.history {
            if work.comparison != nil {work.comparison=nil}
            else if work.selected != nil {work.selected=nil}
            else {work.backToSession()}
        } else {leaveDetection()}
    }

    @MainActor func leaveDetection() {
        guard ui.page == .detection else {return}
        if connected,activeReturn != nil {returnToList()}
        else {ui.page = .overview}
    }
}

struct UpdateShortcut:View {
    let updates:SoftwareUpdates
    var body:some View {
        if let version=updates.updateVersion {
            let title=L("更新 Touken 至 ","Update Touken to ")+version
            Button {updates.check()} label:{
                Image(systemName:"arrow.down.circle.fill")
                    .font(.system(size:19,weight:.medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width:30,height:30).contentShape(Rectangle())
            }.buttonStyle(PreviewHover(pill:true))
             .help(title).accessibilityLabel(title)
             .preferenceIdentifier("sidebar.update")
             .disabled(!updates.canOpen)
        }
    }
}

struct DashboardSidebar:View {
    let model:Model
    let result:PreviewQuery?
    var updates:SoftwareUpdates = .shared
    var ui:PreviewUI {model.ui}
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var compact = false
    @State private var minimum = false
    @State private var sortByCost=false
    private var toolCosts:[Int:PreviewQuery.Cost] {
        guard !model.privacy,let result,QueryKey(model).canDisplay(result.key) else {return [:]}
        return result.toolCosts
    }
    private func toolList(_ costs:[Int:PreviewQuery.Cost])->[Int] {
        let tools=model.measurableTools(result?.toolSums ?? [:])
        guard sortByCost,!costs.isEmpty else {return tools}
        func amount(_ index:Int)->Double {
            guard let cost=costs[index],cost.summary.priced>0 else {return -.infinity}
            return cost.summary.knownEquivalent
        }
        return tools.sorted {amount($0)>amount($1)}
    }
    private func open(_ page:PreviewPage) {
        ui.selectPage(page) {
            if page == .detection {model.openDetection();return}
            if ui.page == .detection,model.activeReturn?.origin.page==page {
                model.leaveDetection()
                return
            }
            model.detailID = nil
            ui.page = page
        }
    }
    private func item<Icon:View>(_ title:String, active:Bool = false, amount:UsageSum? = nil, cost:PreviewQuery.Cost? = nil,
                                 icon:Icon, action:@escaping ()->Void)->some View {
        let filterAction=active ? L("取消工具筛选","Clear tool filter"):L("按此工具筛选","Filter by tool")
        let usage=amount.map { " · "+$0.exact+" · "+filterAction } ?? ""
        let detail=cost.map{" · "+$0.explanation} ?? ""
        return Button(action:action) {
            HStack(spacing:8) {
                icon.frame(width:20)
                if let amount,let cost {
                    VStack(alignment:.leading,spacing:1) {
                        HStack {
                            Text(title).font(ToukenType.body.weight(active ? .semibold:.medium)).lineLimit(1)
                            Spacer(minLength:2)
                            if active {Image(systemName:"checkmark").font(.system(size:11,weight:.bold)).foregroundStyle(ui.chartTint)}
                        }
                        HStack(alignment:.firstTextBaseline,spacing:6) {
                            Text(amount.display).font(ToukenType.detail.weight(.medium)).monospacedDigit().fixedSize()
                            InlineCost(cost:cost)
                        }
                    }
                } else {
                    ViewThatFits(in:.horizontal) {
                        Text(title).fixedSize()
                        Text(["GitHub Copilot":"Copilot","Claude Code":"Claude","Grok Build":"Grok"][title] ?? title)
                            .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.92)
                    }.font(ToukenType.body.weight(active ? .semibold:.medium))
                        .accessibilityLabel(title)
                        .frame(maxWidth:.infinity,alignment:.leading)
                    if active && amount != nil {
                        Image(systemName:"checkmark").font(.system(size:11,weight:.bold)).foregroundStyle(ui.chartTint)
                            .transition(.scale.combined(with:.opacity))
                    }
                    if let amount {
                        Text(amount.display).font(ToukenType.body.weight(active ? .semibold:.medium)).monospacedDigit()
                            .foregroundStyle(active ? Color.previewInk:.previewDetail).fixedSize()
                    }
                }
            }.padding(.horizontal,10).frame(height:cost != nil ? (compact ? 39:43):minimum ? 30:compact ? 33:36)
             .background {
                 if active && amount==nil {
                     PreviewSelection()
                 }
             }
        }.buttonStyle(PreviewHover())
            .help(title+usage+detail)
            .accessibilityHint(amount == nil ? "" : filterAction)
            .accessibilityAddTraits(active ? .isSelected:[])
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Mark(size:26)
                Text(ToukenBrand.name).font(.system(size:15,weight:.bold)).fixedSize()
                Spacer(minLength:2)
                Button {model.sidebarVisible=false} label:{
                    Image(systemName:"sidebar.left").font(.system(size:16)).frame(width:30,height:30)
                        .foregroundStyle(Color.previewDetail)
                }.buttonStyle(PreviewHover(pill:true)).help(L("收起侧栏  ⌥⌘S","Hide Sidebar  ⌥⌘S")).accessibilityLabel(L("收起侧栏","Hide Sidebar"))
            }.padding(.leading,9).padding(.trailing,3).frame(height:38).padding(.top,34)
             .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
            VStack(spacing:minimum ? 1:3) {
                ForEach(PreviewPage.sidebarPages,id:\.self) { page in
                    let current=ui.selectedPage.sidebarPage==page
                    item(page.localizedTitle,active:current,icon:Image(systemName:page.icon)
                        .font(.system(size:15,weight:current ? .semibold:.regular))
                        .foregroundStyle(current ? ui.chartTint:Color.previewDetail)) {open(page)}
                        .accessibilityIdentifier("sidebar.page."+page.rawValue)
                }
            }.padding(.top,minimum ? 4:10).padding(.bottom,minimum ? 8:compact ? 12:16)

#if SWITCH_TIMING
             .onChange(of:ui.selectedPage,initial:true) {_,page in
                 if page != .activity {SwitchTiming52.mark(page,0)}
             }
#endif
            ScrollViewReader { proxy in
            SidebarScroll {
                let costs=toolCosts
                let local=toolList(costs)
                if !local.isEmpty {
                    VStack(spacing:1) {
                        HStack {
                            Text(L("按工具筛选","Filter by tool")).fixedSize().accessibilityAddTraits(.isHeader)
                            if local.count>1,costs.values.contains(where:{$0.summary.priced>0}) {
                                Button {sortByCost.toggle()} label:{
                                    Image(systemName:"arrow.up.arrow.down").foregroundStyle(sortByCost ? ui.chartTint:Color.previewDetail)
                                        .frame(width:18,height:18)
                                }.buttonStyle(.plain).help(sortByCost ? L("恢复工具顺序","Restore tool order"):UsageOrder.cost.note)
                                    .accessibilityLabel(L("按费用排序","Sort by cost")).accessibilityAddTraits(sortByCost ? .isSelected:[])
                                    .accessibilityIdentifier("sidebar.toolCostSort")
                            }
                            Spacer(minLength:4)
                            let range=result?.key.period ?? model.periodRange
                            let scope=result?.key.scope ?? ui.filter
                            Text(scope.toolCaption(period:range,fixed:ui.report != nil)).lineLimit(2).multilineTextAlignment(.trailing)
                                .help(UsageBasis.title(result?.key.net ?? ui.net)+L("，保留其他筛选条件，搜索只影响全部记录。",". Other filters stay in place. Search only affects All Records."))
                        }.font(ToukenType.detail.weight(.medium)).foregroundStyle(Color.previewDetail)
                         .padding(.horizontal,10).padding(.top,compact ? 3:8).padding(.bottom,4)
                        ForEach(local,id:\.self) { i in
                            if let amount=result?.toolSums[i] {
                                item(clients[i],active:ui.filter.client == i,amount:amount,cost:costs[i],icon:ToolMark(client:i)) {model.selectTool(i)}
                                    .accessibilityIdentifier("sidebar.tool.\(i)")
                                    .animation(ui.motion(reduced),value:ui.filter.client == i)
                            }
                        }
                    }
                }
                if model.quota {
                    SidebarQuota(model:model,compact:compact) { id in
                        proxy.scrollTo("quota."+id,anchor:.center)
                    }.padding(.top,local.isEmpty ? 0:compact ? 9:15)
                }
            }
            }
            HStack(spacing:8) {
                Button {model.settings=true} label:{
                    HStack(spacing:8) {
                        Image(systemName:"gearshape").font(.system(size:16)).frame(width:20)
                        Text(L("设置","Settings")).font(.system(size:14))
                        Spacer()
                    }.padding(.horizontal,10).frame(height:34)
                }.buttonStyle(PreviewHover()).accessibilityLabel(L("设置","Settings"))
                UpdateShortcut(updates:updates)
                PreviewAppearanceButton(ui:ui)
            }.frame(height:48).padding(.trailing,4)
        }.padding(.horizontal,10).padding(.bottom,5).frame(width:PreviewContour.width)
            .foregroundStyle(Color.previewInk)
            .previewMaterial(sidebar:true)
            .background {PreviewWash().clipShape(PreviewContour.side)}
            .padding(PreviewContour.inset)
            .onGeometryChange(for:Bool.self){$0.size.height < 650} action:{minimum=$0}
            .onGeometryChange(for:Bool.self){$0.size.height < 780} action:{compact=$0}
    }
}
struct SidebarQuota:View {
    let model:Model
    var compact = false
    var locate:((String)->Void)? = nil
    @State private var detail = false
    private func header(observed:Date,now:Date)->some View {
        let hint=L("查看各工具的额度和重置时间","View quotas and reset times by tool")
        return Button {detail=true} label:{
            HStack(spacing:5) {
                Text(L("额度","Quota")).accessibilityAddTraits(.isHeader)
                Spacer(minLength:4)
                Text(quotaAge(observed,at:now)).font(ToukenType.detail)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.medium)).accessibilityHidden(true)
            }.font(ToukenType.detail.weight(.medium)).foregroundStyle(Color.previewDetail)
             .frame(minHeight:22).contentShape(Rectangle())
        }.buttonStyle(PreviewHover()).help(hint).accessibilityHint(hint)
            .probedAction("sidebar.quota",flag:"TP_RAIL_UI")
    }
    private func lowest(_ low:AllowanceValue)->some View {
        let name=quotaTitle(low.client)
        let compactName=["Grok Build":"Grok","GitHub Copilot":"Copilot"][name] ?? name
        let entry=QuotaEntry(value:low)
        let label=name+" · "+low.period+" "+entry.label
        return Button {
            if let locate {locate(low.key)} else {detail=true}
        } label:{
            HStack(spacing:4) {
                Text(L("最低","Lowest")).foregroundStyle(Color.previewDetail)
                Text(compactName+" "+low.period).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Text(entry.label).fontWeight(.semibold).foregroundStyle(entry.low ? QuotaEntry.lowInk:Color.primary).fixedSize()
            }.font(ToukenType.detail).monospacedDigit().contentShape(Rectangle())
        }.buttonStyle(PreviewHover())
         .accessibilityLabel(L("定位最低额度，","Jump to lowest quota, ")+label)
         .help(label+L(" · 点击定位"," · Click to locate"))
    }
    var body:some View {
        TimelineView(.periodic(from:.now,by:1)) { _ in
            let now = MenuController.shared.clock()
            let items = model.allowances(at:now,client:nil)
            let entries=QuotaEntry.ordered(items)
            if let observed=items.map(\.observed).min() {
                VStack(alignment:.leading,spacing:compact ? 8:11) {
                    header(observed:observed,now:now)
                    if entries.count>2,let low=items.first {lowest(low)}
                    QuotaList(entries:entries,now:now,ui:model.ui,narrow:true){detail=true}
                }.padding(.horizontal,10).padding(.bottom,compact ? 4:11)
            }
            let grok=model.accounts.state(.grok)
            if model.quota,!model.accounts.requestsPaused,grok.showsGrokRecovery {
                Button {model.showAccount(SubscriptionTool.grok.id)} label:{
                    HStack(spacing:6){
                        ToolMark(client:SubscriptionTool.grok.id,size:ToolSize.compact.rawValue)
                        Text("Grok")
                        Spacer(minLength:0)
                        Text(grok.busy ? L("查询中","Checking"):grok.sidebarLabel(now))
                        Image(systemName:"chevron.right").accessibilityHidden(true)
                    }.font(ToukenType.detail).contentShape(Rectangle())
                }.buttonStyle(PreviewHover()).padding(.horizontal,10)
                    .help(L("查看 Grok 额度设置","Open Grok quota settings"))
                    .accessibilityIdentifier("sidebar.grokRecovery")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"sidebar.grokRecovery"))
                    #endif
            }
            Color.clear.frame(height:0).onChange(of:items.isEmpty) {_,empty in
                if empty {detail=false}
            }
        }.popover(isPresented:$detail,arrowEdge:.trailing) {
            TimelineView(.periodic(from:.now,by:1)) { _ in
                let now = MenuController.shared.clock()
                let maxHeight = max(280, min(625, (NSScreen.main?.visibleFrame.height ?? 720)-95))
                ViewThatFits(in:.vertical) {
                    limitsDetail(now).fixedSize(horizontal:false, vertical:true)
                    ScrollView {limitsDetail(now)}.frame(height:maxHeight)
                }.frame(width:330).frame(maxHeight:maxHeight)
            }
        }
    }

    private func limitsDetail(_ now:Date) -> some View {
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:6) {
                Text(L("剩余额度与重置时间","Quotas and Reset Times")).font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength:0)
                FloatingQuotaButton(model:model,showsTitle:true).fixedSize()
            }
            let windows=model.allowances(at:now,client:nil)
            ForEach(QuotaGroup.grouped(QuotaEntry.ordered(windows))) { group in
                if let tool=SubscriptionTool(rawValue:group.id),let sample=group.periods.first?.value {
                    let state=model.accounts.state(tool)
                    HStack {
                        ToolMark(client:tool.id,size:ToolSize.compact.rawValue)
                        Text(tool.title).fontWeight(.medium)
                        Spacer()
                        Button(L("刷新","Refresh")){model.accounts.refresh(tool)}
                            .controlSize(.small).disabled(state.busy || (state.retry ?? .distantPast)>now)
                    }
                    Text(model.quotaSource(tool.id)+" · "+menuTime(sample.observed,date:true,reference:now))
                        .font(ToukenType.detail).foregroundStyle(.secondary)
                }
                ForEach(group.periods) {entry in
                    QuotaRow(entry:entry,now:now,ui:model.ui)
                }
            }
            QuotaScenarioView(model:model,now:now)
        }.padding(20)
    }
}

extension PreviewQuery {
    // During search, the field already gives the matched and scoped counts.
    var activityListTitle:String {
        key.search.isEmpty ? L(matches.count.formatted()+" 条记录",AppLanguage.count(matches.count.formatted(),"record")):L("匹配记录用量","Usage for matching records")
    }
}

struct ActivityList:View {
    let model:Model
    let result:PreviewQuery
    @Binding var selection:Event?
    private func orderButton(time:Bool)->some View {
        let current=result.key.order
        let active=current.byTime==time
        let next=current.toggling(time:time)
        let title=time ? L("时间","Time"):L("用量 (tokens)","Usage (tokens)")
        return Button {model.ui.activityOrder=next} label:{
            HStack(spacing:4) {
                Text(title)
                Image(systemName:active ? (current.ascending ? "arrow.up":"arrow.down"):"arrow.up.arrow.down")
                    .font(.system(size:10,weight:active ? .semibold:.regular))
                    .foregroundStyle(active ? Color.previewInk:.previewDetail)
            }.frame(height:25).contentShape(Rectangle())
        }.buttonStyle(.plain).help(next.description)
            .accessibilityLabel(title).accessibilityValue(active ? current.description:L("未排序","Unsorted"))
            .accessibilityHint(next.description)
            .accessibilityIdentifier(time ? "activity.order.time":"activity.order.amount")
    }
    private func columns(_ event:Event?) -> some View {
        let project=event.map{model.name($0.project)} ?? L("项目","Project")
        let engine=event.map{RankKind.model.name($0.model,model:model)} ?? L("模型","Model")
        return HStack(spacing:10) {
            Group {
                if let row=event?.row {
                    Text(usageStamp(row.date,reference:model.snapshot.captured,includeDay:true)+(row.archiveTime ? "":localText(row.date,":ss")) + (row.archiveTime ? L(" 归档"," · Archived"):""))
                        .help(row.archiveTime ? L("仅有归档时间，无法确定请求的准确时间。","Only the archive time is available. The exact request time is unknown."):localText(row.date,"yyyy/M/d HH:mm:ss"))
                } else { orderButton(time:true) }
            }.frame(width:138,alignment:.leading).foregroundStyle(Color.previewDetail)
            HStack(spacing:6) {
                if let event {
                    ToolMark(client:event.client,size:ToolSize.compact.rawValue)
                    Text(event.row.subagent == true ? L("Codex 子代理","Codex subagent"):clients[event.client])
                } else {Text(L("工具","Tool"))}
            }.frame(width:122,alignment:.leading)
            Text(project).frame(maxWidth:.infinity,alignment:.leading).help(project)
            let unspecified=event.map{RankKind.isUnspecified($0.model)} ?? false
            Text(engine).minimumScaleFactor(unspecified ? 0.80:1)
                .help(unspecified ? RankKind.unspecifiedDetail:engine)
                .foregroundStyle(Color.previewDetail).frame(minWidth:118,maxWidth:.infinity,alignment:.leading)
            Group {
                if let event {
                    Text(event.amount(net:result.key.net)?.formatted() ?? "—").fontWeight(.medium)
                } else {orderButton(time:false)}
            }.frame(width:118,alignment:.trailing)
            Image(systemName:"chevron.right").foregroundStyle(.tertiary).opacity(event == nil ? 0:1).accessibilityHidden(true)
        }.lineLimit(1).truncationMode(.middle).padding(.horizontal,14)
    }

    var body:some View {
        let rows = result.matches
        LazyVStack(alignment:.leading,spacing:0,pinnedViews:[.sectionHeaders]) {
            Section {
                ForEach(rows) { row in
                    VStack(spacing:0) {
                        Button {
                            // The previous frame may still be visible while
                            // the next rolling window is being calculated.
                            guard result.key == QueryKey(model) else {return}
                            selection = row
                        } label:{
                            columns(row).frame(height:39).contentShape(Rectangle())
                        }.buttonStyle(PreviewHover(active:model.ui.markedRecord==row.id,tint:model.ui.tint))
                            .accessibilityAddTraits(model.ui.markedRecord==row.id ? .isSelected:[])
                            .copyAmount(row.amount(net:result.key.net))
                        Divider()
                    }.id(row.id)
                }
            } header:{
                VStack(spacing:0) {
                    HStack {
                        Text(result.activityListTitle).fontWeight(.medium)
                        Spacer()
                        Text(L("合计 ","Total ")+result.count.exact).fontWeight(.medium)
                    }.padding(.horizontal,14).padding(.top,12).padding(.bottom,8)
                    if result.sessionTagCollision {
                        Text(L("多个会话共用这个短编号，请按工具和时间区分。","Several sessions share this tag. Check the tool and time to tell them apart."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14)
                            .accessibilityIdentifier("activity.sessionTagCollision")
                    }
                    columns(nil).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        .frame(height:30)
                    Divider()
                }.background(Color.previewCanvas)
            }
        }.scrollTargetLayout().monospacedDigit()
    }
}

struct RecordSheet:View {
    let model:Model
    let event:Event
    var pricing:LocalPricing?=nil
    var estimate:PreviewQuery.Cost? {
        // Price the row on screen even if a refresh has since reused this ID.
        guard !model.privacy,model.priceUpdates.enabled,let pricing else {return nil}
        return .init(summary:pricing.value([event]),currency:pricing.currency,incomplete:false)
    }
    @Environment(\.dismiss) private var dismiss
    private var net:Bool {model.ui.net}
    private var stamp:String {
        let row=event.row
        return localText(row.date,row.archiveTime ? "yyyy/M/d HH:mm":"yyyy/M/d HH:mm:ss")
            + (row.archiveTime ? L(" 归档"," · Archived"):"")
    }

    var body:some View {
        let r=event.row
        let totals=CacheComposition([event]).totals
        let title=event.session.flatMap{model.sessionName($0,client:event.client)}
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:10) {
                ToolMark(client:event.client,size:ToolSize.title.rawValue)
                VStack(alignment:.leading,spacing:3) {
                    Text(r.subagent==nil ? clients[event.client]:AgentRole(event).localizedTitle).font(ToukenType.section)
                    Text(stamp).font(.callout).foregroundStyle(Color.previewDetail)
                }
                Spacer()
                if let key=event.session {
                    Text(L("会话","Session")).font(.callout).foregroundStyle(Color.previewDetail)
                    Text(sessionTag(key)).font(.callout.monospaced()).foregroundStyle(Color.previewDetail)
                        .textSelection(.enabled).help(L("复制短编号后可在「全部记录」中搜索","Copy this tag to search in All Records"))
                }
            }
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    VStack(alignment:.leading,spacing:10) {
                        HStack(alignment:.firstTextBaseline) {
                            Text(UsageBasis.title(net)).font(.headline)
                            Spacer()
                            Text(UsageBasis.title(!net)+"  "+(event.amount(net:!net)?.formatted() ?? "—"))
                                .font(.callout).foregroundStyle(Color.previewDetail).textSelection(.enabled)
                        }
                        if let value=event.amount(net:net) {
                            HStack(alignment:.firstTextBaseline,spacing:6) {
                                Text(value.formatted()).font(.system(size:29,weight:.semibold))
                                    .lineLimit(1).minimumScaleFactor(0.78).textSelection(.enabled)
                                Text("tokens").foregroundStyle(Color.previewDetail)
                                if let estimate {
                                    Spacer(minLength:4)
                                    InlineCost(cost:estimate).accessibilityIdentifier("record.estimate")
                                }
                            }
                            UsageCompositionStrip(totals:totals,net:net,height:8)
                        } else {
                            Text(L("缺少缓存读取量，无法计算。","Cache read counts are missing.")).foregroundStyle(Color.previewDetail)
                        }
                        Divider()
                        part(.input,totals)
                        HStack(spacing:18) {
                            Text(L("非缓存输入  ","Uncached input  ")+totals.input.formatted(count:1))
                            Text(L("缓存写入  ","Cache writes  ")+totals.written.formatted(count:1))
                        }.foregroundStyle(Color.previewDetail).font(.callout).padding(.leading,16).textSelection(.enabled)
                        part(.cache,totals)
                        part(.output,totals)
                        if !r.missing.isEmpty {note(L("「—」表示工具没有提供这项明细。","A dash means the tool didn’t report this value."))}
                    }.preferencesGroup()
                    VStack(alignment:.leading,spacing:11) {
                        if let title {
                            UsageDetailLine(L("会话标题","Session title"),value:title)
                                .accessibilityIdentifier("record.sessionTitle")
                        }
                        UsageDetailLine(L("项目","Project"),value:model.name(event.project))
                        UsageDetailLine(L("模型","Model"),value:RankKind.modelLabel(r.model))
                        if !RankKind.isUnspecified(r.model) {
                            Button(L("用这个模型做新检测…","Start a new test with this model…")){
                                dismiss()
                                model.openDetection(from:event)
                            }.buttonStyle(.link).disabled(model.settingsLocked)
                                .accessibilityIdentifier("record.detection")
                                .help(L("仅带入工具和模型名称，无法追溯这次回答。","Only the tool and model names carry over. This can’t identify the model behind a past reply."))
                        }
                        if RankKind.isUnspecified(r.model) {note(RankKind.unspecifiedDetail)}
                        if r.archiveTime {note(L("原始记录缺少请求时间，已按归档时间统计。","The request time is missing. The archive time is used instead."))}
                        if let report=model.ui.report {note(L("分析范围限于菜单栏固定的 \(report.rows.count.formatted()) 条记录。","Scope limited to the selection pinned from the menu bar (\(AppLanguage.count(report.rows.count.formatted(),"record")))."))}
                    }.preferencesGroup()
                }.padding(.vertical,1)
            }.scrollBounceBehavior(.basedOnSize)
            HStack(spacing:10) {
                Button(event.project=="-" ? L("分析未指定项目","Explore Unassigned Usage"):L("项目分析","Projects")) {dismiss();model.analyze(event,by:.project)}
                    .accessibilityIdentifier("record.project")
                Button(RankKind.isUnspecified(event.model) ? L("查看未注明模型的用量","View Unspecified Usage"):L("模型分析","Models")) {dismiss();model.analyze(event,by:.model)}
                    .accessibilityIdentifier("record.model")
                if let key=event.session {
                    Button(L("查看会话","View Session")){dismiss();model.analyze(key,by:.sessions,recordID:event.id)}
                        .accessibilityIdentifier("record.session")
                        .help(L("在当前范围内查看这个会话的用量和每小时明细","See usage and hourly details for this session in the current date range"))
                }
                Spacer(minLength:0)
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
            }.buttonStyle(PreviewAction())
        }.monospacedDigit().padding(22).frame(width:486,height:title != nil ? 549:493)
            .background(Color.adaptive(0xf4f5f8,0x1a1c20))
            .navigationTitle(L("记录详情","Record Details"))
            .dismissOnEscape { dismiss() }
    }
    private func note(_ message:String)->some View {
        Text(message).foregroundStyle(Color.previewDetail).font(.callout).fixedSize(horizontal:false,vertical:true)
    }
    private func part(_ key:PreviewPart,_ totals:RankTotals)->some View {
        let excluded=key == .cache && net
        return HStack(spacing:8) {
            Circle().fill(excluded ? Color.secondary.opacity(0.45):key.color)
                .frame(width:8,height:8).accessibilityHidden(true)
            UsageDetailLine(key.title+(excluded ? L("（未计入）"," (excluded)"):""),value:key.value(totals).formatted(count:1))
        }
    }
}

extension Model {
    func analyze(_ event:Event,by page:PreviewPage) {
        switch page {
        case .project: analyze(event.project,by:page,recordID:event.id)
        case .model: analyze(event.model,by:page,recordID:event.id)
        default: return
        }
    }

    func lastRecordedDay(_ i:Int) -> Date? {
        guard snapshot.readings.indices.contains(i) else {return nil}
        let r = snapshot.readings[i]
        guard !r.paused, !r.rows.isEmpty else {return nil}
        if let date = r.latest, date <= snapshot.captured {return date}
        return r.rows.lazy.map(\.date).filter { [end=snapshot.captured] in $0 <= end }.max()
    }

    func showLatestActivity(for i:Int) {
        guard let day = lastRecordedDay(i) else {return}
        settings = false
        ui.report = nil
        ui.pendingReturn = nil
        search = ""
        ui.filter = SelectionScope(client:i)
        changePeriod(0,to:day)
        ui.page = .activity
        ui.scroll = 0
    }
}

struct UsageReadFailure {
    let client:Int
    let partialSearch:Bool
    let missingDetails:Bool
    var title:String {
        if partialSearch {return L("已读取的记录中没有匹配项","No matches in the records we could read")}
        if missingDetails {return L("未获取到 ","No usage details for ")+clients[client]+L(" 的用量明细","")}
        return L("无法读取 ","Can’t read local records for ")+clients[client]+L(" 的本机记录","")
    }
    func detail(_ state:String)->String {
        if partialSearch {return clients[client]+" "+state+L("，搜索结果可能不完整。",". Search results may be incomplete.")}
        if missingDetails {return Reading.missingUsageExplanation}
        return state+L("，暂时无法确认这段时间的用量。",". Usage for this period is unknown.")
    }
}

extension Model {
    // The sidebar and typed tool constraints narrow the same set of readers.
    // Never use the last visited settings pane as a recovery target.
    var readFailure:UsageReadFailure? {
        guard ui.report == nil else { return nil }
        let text=ui.page == .activity ? search:""
        let tools=matchingUsageTools
        guard let failed=tools.first(where:{ i in
            guard snapshot.readings.indices.contains(i) else {return false}
            let r = snapshot.readings[i]
            return !r.paused && !r.absent && r.unavailable && !r.issues.contains("checking")
        }) else {return nil}
        return UsageReadFailure(client:failed,partialSearch:!text.isEmpty && tools.count>1,
                                missingDetails:snapshot.readings[failed].missingUsageDetails)
    }
    var failedUsageSource:Int? {readFailure?.client}
    func searchSummary(matched:Int,count:Int)->String? {
        if readFailure != nil {
            guard matched>0 else {return nil}
            return L("已读取 \(count.formatted()) 条，匹配 \(matched.formatted()) 条","Read \(AppLanguage.count(count.formatted(),"record")). Matches: \(matched.formatted())")
        }
        return L("找到 ","Matches: ")+matched.formatted()+L(" 条，共 "," of ")+count.formatted()+L(" 条","")
    }

    // Only used by an empty result. Check actual hidden events, never infer from a date overlap.
    var hasExcludedActivity:Bool {
        guard ui.report == nil,!rules.exclusions.isEmpty,search.isEmpty else {return false}
        let span=periodRange,filters=ui.filter,raw=originalSnapshot
        let group=rules.groups.first{$0.id==filters.project}
        let candidates=span.isLast24Hours ? raw.rollingRows(span):raw.slice(offset,offset+span.days)
        return candidates.contains { row in
            guard row.row.date<=raw.captured,span.bounds.contains(row.row.date) else {return false}
            var selection=filters
            if let group {
                guard group.keys.contains(row.project) else {return false}
                selection.project=nil
            }
            return selection.contains(row) && !rules.visible(row.row.date,clients[row.client],id:row.row.id)
        }
    }
    func leaveReport(for tool:Int) {
        guard let r=ui.report,let original=r.client,original != tool else {return}
        // The old day may span two local dates after a time-zone change.
        let end=Date(timeIntervalSinceReferenceDate:r.period.endExclusive.timeIntervalSinceReferenceDate.nextDown)
        let order=ui.activityOrder
        guard showInterval(from:r.period.start,through:end) else {return}
        // This is a new search outside the report, not a return to its caller.
        ui.drillBack=nil;ui.pendingReturn=nil;ui.markedRecord=nil;ui.activityOrder=order
        ui.page = .activity;ui.filter=SelectionScope(client:tool)
        let local=periodRange
        if r.bounds != local.bounds {
            let bounds=r.bounds.clamped(to:local.bounds)
            let title=PeriodComparison.Window(start:bounds.lowerBound,end:bounds.upperBound,partial:false).overviewCaption
            ui.filter.toggleTime(bounds,title:title,origin:local)
        }
        search="";detailID=nil;ui.scroll=0
    }
}
struct ToolEmptyHint:View {
    let model:Model
    // A pinned list has its own scope. For live records the sidebar, agent
    // role and explicit tool terms must agree on one source.
    var trackingIssue:(client:Int,title:String)? {
        guard model.ui.report == nil,model.rules.allSuspended == nil else {return nil}
        let tools=model.matchingUsageTools
        guard tools.count==1,let i=tools.first,model.snapshot.readings.indices.contains(i),
              model.paused.contains(clients[i]),model.snapshot.readings[i].paused else {return nil}
        let title=SourceHistory.inactive(model,model.snapshot.readings[i])
            ? L("尚未开启 "+clients[i]+" 的本机读取","Local tracking is off for "+clients[i])
            : clients[i]+L(" 已暂停读取"," tracking is paused")
        return (i,title)
    }
    private var accounts:some View {
        Button(L("查看工具与账户","View Tools & Accounts")){model.ui.settingsTab=PreferencePane.accounts.rawValue;model.settings = true}
    }
    var body:some View {
        let filter=model.ui.filter
        if model.loading {
            Text(L("正在检查本机记录","Checking local records")).font(.headline)
        } else if let id=filter.client,let source=model.ui.report?.client,id != source {
            Text(clients[id]+L(" 不在固定记录范围内"," is outside the pinned selection")).font(.headline)
            Text(L("固定记录仅包含 ","Pinned records only cover ")+clients[source]+L("。离开后将按原报告时段查看 ",". Leave this view to see the original dates for ")+clients[id]+L("，清空搜索和其他筛选。"," and clear the search and other filters."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            Button(L("离开固定记录，查看 ","Leave pinned view and show ")+clients[id]){model.leaveReport(for:id)}
            Button(L("移除工具筛选","Remove Tool Filter")){model.ui.filter.client=nil}
        } else if model.rules.allSuspended != nil {
            Text(L("本机读取和在线额度已暂停","Usage tracking and quota checks are paused")).font(.headline)
            Button(L("前往数据管理","Open Data Management")){model.ui.settingsTab=PreferencePane.data.rawValue;model.settings=true}
        } else if let issue=trackingIssue {
            Text(issue.title).font(.headline)
            Button(L("查看读取设置","Review Tracking Settings")){model.showAccount(issue.client)}
                .accessibilityIdentifier("usage.readSettings")
            if !model.search.isEmpty {Button(L("清空搜索","Clear search")){model.search=""}}
        } else if let failure=model.readFailure,filter.coverageClient != nil || !filter.active || !model.search.isEmpty {
            Text(failure.title).font(.headline)
            Text(failure.detail(model.snapshot.readings[failure.client].stateLabel))
                .foregroundStyle(Color.previewDetail)
            Button(L("查看读取设置","Review Tracking Settings")){model.showAccount(failure.client)}
                .accessibilityIdentifier("usage.readSettings")
            if !model.search.isEmpty {Button(L("清空搜索","Clear search")){model.search=""}}
        } else if model.hasExcludedActivity {
            Text(L("符合条件的记录已被排除","Matching records are excluded")).font(.headline)
            Text(L("原始记录仍保留，取消排除后可重新查看。","Your original records are intact. Remove the exclusion to see them again.")).foregroundStyle(Color.previewDetail)
            Button(L("查看排除规则","Review Exclusions")){model.ui.settingsTab=PreferencePane.data.rawValue;model.settings=true}
        } else if !model.search.isEmpty {
            Text(L("没有找到匹配的记录","No matching records")).font(.headline)
            Text(filter.active ? L("试试其他关键词，或移除部分筛选条件。","Try different keywords or remove some filters."):L("试试工具名、项目名或模型名。","Try a tool, project, or model name."))
                .foregroundStyle(Color.previewDetail)
            Button(L("清空搜索","Clear search")){model.search = ""}
        } else if model.needsTimeReturn {
            Text(L("所选时段超出了当前日期范围","The selected period is outside this date range")).font(.headline)
            Button(L("移除时段筛选","Clear Time Filter")){model.ui.filter.clearTime()}
        } else if filter.conditionCount>1 {
            Text(L("没有同时符合这些条件的记录","No records match all these filters")).font(.headline)
            Text(L("可以移除上方的单个条件，或清除全部筛选。","Remove a filter above or clear them all.")).foregroundStyle(Color.previewDetail)
            Button(L("清除筛选","Clear Filters")){model.ui.filter=SelectionScope()}
        } else if let agent=filter.agent {
            Text(L("此范围没有「","No records for ")+agent.localizedTitle+L("」记录"," in this range")).font(.headline)
            Text(agent.explanation).foregroundStyle(Color.previewDetail)
            Button(L("移除代理筛选","Remove Agent Filter")){model.ui.filter.agent=nil}
        } else if let project=filter.project {
            Text(model.name(project)+L(" 没有符合条件的记录"," has no matching records")).font(.headline)
                .lineLimit(2).truncationMode(.middle)
            Button(L("移除项目筛选","Remove Project Filter")){model.ui.filter.project = nil}
        } else if let engine=filter.model {
            Text(RankKind.modelLabel(engine)+L(" 没有符合条件的记录"," has no matching records")).font(.headline)
                .lineLimit(2).truncationMode(.middle)
            Button(L("移除模型筛选","Remove Model Filter")){model.ui.filter.model = nil}
        } else if filter.session != nil {
            Text(L("此会话没有符合条件的记录","No matching records in this session")).font(.headline)
            Button(L("移除会话筛选","Remove Session Filter")){model.ui.filter.session = nil;model.ui.filter.sessionTitle = ""}
        } else if filter.time != nil {
            Text(L("所选时段没有符合条件的记录","No matches in this period")).font(.headline)
            Button(L("移除时段筛选","Clear Time Filter")){model.ui.filter.clearTime()}
        } else if let i=filter.client,model.ui.report == nil,
                let last=model.lastRecordedDay(i) {
            let r = model.snapshot.readings[i]
            let bounds=model.periodRange.bounds
            let inRange = r.rows.contains {bounds.contains($0.date) && $0.date <= model.snapshot.captured}
            let label=clients[i]
            Text(label+(inRange ? L(" 在此时段有记录，其他筛选条件未匹配"," has activity in this period, but none matches the other filters"):L(" 在所选日期内没有记录"," has no records on these dates"))).font(.headline)
            Text(L("全部历史 \(r.events.formatted()) 条 · 最近活动 ","\(AppLanguage.count(r.events.formatted(),"record")) in total · Last active ")+localText(last,"yyyy/M/d HH:mm"))
                .foregroundStyle(Color.previewDetail)
            if inRange {
                Button(L("仅查看 ","Show only ")+label+L(" 在此时段的活动"," activity in this period")) {
                    model.search = ""
                    model.ui.filter = SelectionScope(client:i)
                }
            } else {
                Button(L("查看 ","View ")+localText(last,"M/d")+L(" 的活动"," activity")) {model.showLatestActivity(for:i)}
                    .help(L("切换到最近有记录的一天，仅保留 ","Go to the last active day and filter by ")+label+L(" 筛选"," only"))
            }
        } else if filter.client != nil {
            Text(L("此工具在这段时间没有记录","No activity for this tool in this period")).font(.headline)
            Button(L("移除工具筛选","Remove Tool Filter")){model.ui.filter.client = nil}
        } else if model.ui.report != nil {
            Text(L("从菜单栏打开的范围内没有记录","No records in the range opened from the menu bar")).font(.headline)
        } else if model.snapshot.readings.allSatisfy({$0.paused || $0.events == 0}) {
            SetupResult(model:model)
        } else {
            Text(L("这段时间没有记录","No records for these dates")).font(.headline)
            if model.sourceIncomplete {accounts}
            else if model.offset>0 {Button(L("回到最新","Latest")){model.latestPeriod()}}
            else if let last=model.availableTools.compactMap({model.lastRecordedDay($0)}).max() {
                Button(L("查看最近有记录的一天","Show Last Active Day")){model.changePeriod(0,to:last)}
            }
        }
    }
}
