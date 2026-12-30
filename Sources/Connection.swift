import SwiftUI

struct SyncStatus:View {
    let model:Model
    var body:some View {
        TimelineView(.periodic(from:.now,by:3)) { _ in
            // The scheduled timestamp may predate the latest completion.
            let slow = model.late(Date())
            Text(slow ? L("更新延迟","Update delayed") : model.status).lineLimit(1)
                .help(model.lastUpdate + " · " + (slow ? L("检查用时比平时长，点按查看详情","This check is taking longer than usual. Click for details.") : L("查看各工具读取状态","See the status of each tool")))
        }
    }
}

enum SetupCapability {
    static var localAction:String { L("仅统计本机用量","Local Usage Only") }
    static func name(_ i:Int)->String {
        if i == ToolDiscovery.geminiID {return L("Gemini 桌面版","Gemini Desktop")}
        if i == SubscriptionTool.copilot.id {return "GitHub Copilot CLI"}
        return i == GuidedTool.legacy.rawValue ? L("旧版 Gemini CLI","Gemini CLI (legacy)"):clients[i]
    }
    static func detail(_ i:Int)->String {
        if i == ToolDiscovery.geminiID {return L("官网查额度，不计入本机用量","Check quota online · No local usage")}
        if i == GuidedTool.legacy.rawValue {return L("仅旧版会话记录","Older sessions only")}
        if i == GuidedTool.cline.rawValue {return L("本机任务和 CLI 会话","Local tasks and CLI sessions")}
        if i == GuidedTool.claude.rawValue {return L("本机用量，可另接状态栏额度","Local usage · Quota via status line")}
        if i == GuidedTool.openCode.rawValue {return L("本机用量，可另查 Go 额度","Local usage · Optional Go quota")}
        if i == GuidedTool.kilo.rawValue {return L("本机用量，可另查积分余额","Local usage · Optional credit balance")}
        if let tool=SubscriptionTool(rawValue:i) {
            switch tool {
            case .copilot:return L("不含编辑器补全 · 额度查询（实验性）","Local usage excludes editor completions\nQuota checks are experimental")
            case .antigravity:return L("本机用量 · 模型组额度（实验性）","Local usage · Quota by model group is experimental")
            default:return L("本机用量和在线额度","Local usage and online quota")
            }
        }
        return L("仅本机用量","Local usage only")
    }
}

struct SupportedTools:View {
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(L("支持的工具","Supported Tools")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(L("安装工具后请回到这里。Touken 只统计保存在本机的用量记录。","Touken reads local usage records. Come back here after you install a tool."))
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            VStack(spacing:0) {
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(clients.indices,id:\.self) { i in
                            if i != clients.startIndex {Divider()}
                            row(i)
                        }
                    }
                }.frame(maxHeight:322)
                // The web link is separate from the local tools and always
                // stays visible, even when the list needs to scroll.
                Divider()
                row(ToolDiscovery.geminiID).font(ToukenType.detail).padding(.top,4)
            }
        }.padding(18).frame(width:AppLanguage.isChinese ? 490:555)
    }

    private func row(_ i:Int)->some View {
        let title=SetupCapability.name(i)
        let guide=SubscriptionTool(rawValue:i)?.guide ?? GuidedTool(rawValue:i)?.guide
        return HStack(spacing:8) {
            ToolMark(client:i,size:ToolSize.row.rawValue)
            Text(title).fontWeight(.medium).fixedSize()
            Spacer(minLength:0)
            Text(SetupCapability.detail(i)).foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
                .padding(.vertical,5)
            if i==ToolDiscovery.geminiID {
                Link(L("官网 ↗","Website ↗"),destination:ToolDiscovery.geminiUsageURL)
                    .fixedSize().accessibilityLabel(L("前往官网查看 Gemini 桌面版额度","Check Gemini Desktop quota on the web"))
            } else if let guide,let link=URL(string:guide) {
                Link(L("说明 ↗","Guide ↗"),destination:link).fixedSize().accessibilityLabel(title+L(" 官方说明"," documentation"))
            }
        }.frame(minHeight:33)
    }
}

private struct SupportedToolsButton:View {
    var showCount=false
    @State private var presented=false
    var body:some View {
        let label=showCount ? L("查看全部 \(clients.count) 个支持的工具","View All \(clients.count) Supported Tools"):L("支持的工具","Supported Tools")
        Button(label){presented.toggle()}.buttonStyle(.link).fixedSize()
            .popover(isPresented:$presented){SupportedTools()}
            .accessibilityIdentifier("setup.supported")
            #if FIRST_RUN_TEST
            .background(ButtonProbe(name:"setup.supported"))
            #endif
    }
}

// Discovery only lists candidates. The user selects each tool and exact path.
struct SetupChoices {
    private var chosen=[AccountOffer]()
    private(set) var changed=[SubscriptionTool]()
    func selected(_ offers:[AccountOffer])->[AccountOffer] {
        offers.filter(chosen.contains)
    }
    // Once an offer disappears, a later install at the same path still needs a new checkmark.
    @discardableResult mutating func revalidate(_ offers:[AccountOffer])->Bool {
        let removed=chosen.filter{!offers.contains($0)}
        guard !removed.isEmpty else {return true}
        chosen=selected(offers)
        changed.append(contentsOf:removed.map(\.tool))
        return false
    }
    mutating func set(_ offer:AccountOffer,enabled:Bool,in offers:[AccountOffer]) {
        let kept=selected(offers).filter{$0 != offer}
        chosen=kept + (enabled && offers.contains(offer) ? [offer]:[])
        changed.removeAll{$0 == offer.tool}
    }
}

/// The same limits apply when opting in at first launch or from Settings.
private struct AutomaticQuotaNotice:View {
    let policy:RefreshPolicy
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(L("Touken 使用以下官方客户端的登录状态，向对应服务商查询额度。授权也适用于以后安装的这些客户端。","Touken uses your existing sign-ins to check quotas with these providers. This permission also covers these official apps if you install them later."))
            LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)],spacing:4) {
                ForEach(SubscriptionTool.allCases,id:\.self) {tool in
                    Text(tool.title+" · "+tool.host).fontWeight(.medium)
                }
            }.foregroundStyle(Color.primary)
            Text(SubscriptionTool.grok.disclosure)
                #if FIRST_RUN_TEST
                .background(ButtonProbe(name:"setup.grokDisclosure"))
                #endif
            Text(policy.onlineLabel+L("。",". ")+(policy == .manual ? L("点「查找新工具」连接新安装的客户端。","Click Find Tools to connect new apps. "):"")
                 + L("可在「工具与账户」中逐项停止查询。","Stop individual checks in Tools & Accounts."))
                #if FIRST_RUN_TEST
                .background(ButtonProbe(name:"setup.automaticScope"))
                #endif
        }.font(ToukenType.body).foregroundStyle(Color.previewDetail)
            .fixedSize(horizontal:false,vertical:true)
    }
}

private struct SetupLinks:View {
    let model:Model
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            Button {model.openDetection()} label:{
                Label(PreviewPage.detection.localizedTitle,systemImage:PreviewPage.detection.icon)
            }.disabled(model.loading)
                .help(L("无需连接用量来源即可体验模型检测","Try Model Detection without connecting a usage source"))
                .accessibilityIdentifier("setup.detection")
            Button {model.presentUpdates()} label:{
                Label(PreferencePane.updates.title,systemImage:PreferencePane.updates.symbol)
            }.accessibilityIdentifier("setup.updates")
            #if FIRST_RUN_TEST
            .background(ButtonProbe(name:"setup.updates"))
            #endif
        }.buttonStyle(.link).fixedSize()
    }
}

private struct AutomaticSetup:View {
    let model:Model
    let found:[Int]
    let enabled:Set<String>
    let online:Int
    let edited:Bool
    let reset:()->Void
    let submit:(Model.SetupAuthorization)->Void
    @Binding var analyzeTurns:Bool
    let customize:()->Void
    @State private var reviewing=false
    private var detected:[Int] {found.filter{clients.indices.contains($0) && enabled.contains(clients[$0])}}
    private var scope:String {
        let now=detected.count, future=enabled.count-now
        if enabled.isEmpty {return L("未选择本机工具","No local tools selected")}
        let current=L("本机已选 \(now) 个","\(now) selected on this Mac")
        if future==0 {return current}
        return current+L(" · 安装后自动加入 \(future) 个"," · \(future) more on install")
    }
    private var quotaNote:String {
        if !edited {
            return L("本机统计无需联网。查询在线额度前，你可以先查看授权范围。","Local tracking works offline. You can review online quota permissions before connecting.")
        }
        if online==0 {
            return L("未选择在线额度查询。你可以稍后在「工具与账户」中开启。","Online quota checks are off. You can enable them later in Tools & Accounts.")
        }
        let count=AppLanguage.count(String(online),"online check")
        return L("已选 \(online) 项在线额度查询，需确认授权后才会联网。",count+" selected. Online checks require your approval.")
    }
    private var localTitle:String {
        if enabled.isEmpty {return L("未选择本机工具","No Local Tools Selected")}
        if edited && detected.isEmpty {return L("仅在安装后统计","Track on Install Only")}
        // The summary counts present and future tools. This action chooses offline access.
        return SetupCapability.localAction
    }
    var body:some View {
        Group {
            if reviewing {review} else {welcome}
        }.disabled(model.loading)
    }
    private var review:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L("使用现有登录查询额度","Check quotas with your existing sign-ins"))
                .font(ToukenType.page)
            AutomaticQuotaNotice(policy:model.refreshPolicy)
            Divider()
            HStack(spacing:12) {
                Spacer()
                Button(L("取消","Cancel")){reviewing=false}
                    .keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
                    .accessibilityIdentifier("setup.cancelAutomatic")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"setup.cancelAutomatic"))
                    #endif
                Button(L("授权并自动连接","Allow & Auto-Connect")){
                    guard !model.accounts.requestsPaused && model.paused.isEmpty else {return}
                    submit(.automatic)
                }.buttonStyle(PreviewAction(primary:true)).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("setup.confirmAutomatic")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"setup.confirmAutomatic"))
                    #endif
            }.fixedSize(horizontal:false,vertical:true)
        }
    }
    private var welcome:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                Mark(size:42)
                VStack(alignment:.leading,spacing:3) {
                    Text(L("先查看这台 Mac 的用量","Start with usage on this Mac")).font(ToukenType.page)
                    Text(L("用量摘要和项目名仅存本机。","Usage summaries and project names stay on this Mac."))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
                Spacer(minLength:0)
                SetupLinks(model:model)
            }
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(edited ? scope : detected.isEmpty ? L("尚未发现可统计用量的工具","No usage sources found yet") :
                         L("已发现 \(detected.count) 个工具","Found "+AppLanguage.count(String(detected.count),"tool")))
                        .font(ToukenType.panelTitle).monospacedDigit()
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.summary.\(detected.count).\(enabled.count-detected.count)"))
                        #endif
                    Spacer()
                    SupportedToolsButton(showCount:true)
                }
                if !detected.isEmpty {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:3),spacing:7) {
                        ForEach(detected,id:\.self) { i in
                            HStack(spacing:6) {
                                ToolMark(client:i,size:ToolSize.compact.rawValue).accessibilityHidden(true)
                                Text(SetupCapability.name(i))
                            }.font(ToukenType.body).help(SetupCapability.detail(i))
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"setup.detected."+String(i)))
                            #endif
                        }
                    }
                }
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    if edited {
                        Button(L("恢复默认","Restore Defaults"),action:reset).buttonStyle(.link)
                            .accessibilityIdentifier("setup.reset")
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"setup.reset"))
                            #endif
                    } else {
                        Text(L("默认全部统计。以后安装的受支持工具也会自动统计。","Tracking includes all supported tools, even those you install later."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer(minLength:0)
                    Button(L("逐项选择…","Customize…"),action:customize).buttonStyle(.link).fixedSize()
                        .accessibilityIdentifier("setup.custom")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.custom"))
                        #endif
                }
            }
            if clients.indices.contains(where:{TurnPermission.supports($0) && enabled.contains(clients[$0])}) {
                TurnChoice(enabled:$analyzeTurns)
            }
            Divider()
            Text(quotaNote)
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            HStack(spacing:12) {
                Spacer()
                if edited {
                    Button(online==0 ? L("选择在线额度…","Choose Online Checks…") : L("核对联网选择…","Review Online Checks…"),action:customize)
                        .buttonStyle(PreviewAction()).accessibilityIdentifier("setup.reviewChoices")
                } else {
                    Button(L("同时查询在线额度…","Also Check Quotas Online…")){reviewing=true}
                    .buttonStyle(PreviewAction())
                    .accessibilityIdentifier("setup.automatic")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"setup.automatic"))
                    #endif
                }
                Button {submit(.local)} label:{
                    // Inactive windows mute the native accent. Retain a readable local-only cue.
                    Label(localTitle,systemImage:"desktopcomputer")
                        .fontWeight(.semibold).labelStyle(.titleAndIcon)
                }
                    .buttonStyle(PreviewAction(primary:true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(enabled.isEmpty)
                    .accessibilityIdentifier("setup.local")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"setup.local"))
                    .background(ButtonProbe(name:"setup.local.title."+localTitle))
                    #endif
            }.fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct Connect:View {
    @State private var analyzeTurns=true
    @Bindable var model:Model
    var home:URL = FileManager.default.homeDirectoryForCurrentUser
    var sources:LiveSources? = nil
    @State private var local=[Int]()
    @State private var custom=false
    @State private var edited=false
    private func resetSelection() {
        excluded=[]; reselected=[]; choices=SetupChoices(); edited=false
    }
    // Welcome, Return and the detailed chooser all commit the same local draft.
    private func submit(_ authorization:Model.SetupAuthorization,quotaOnly:Bool=false) {
        switch authorization {
        case .automatic:
            guard !edited,model.paused.isEmpty,!model.accounts.requestsPaused else {return}
        case .local:
            guard !enabledLocal.isEmpty || model.paused.isSuperset(of:clients) else {return}
        case .selected(let selected):
            guard !selected.isEmpty, !model.accounts.requestsPaused else {return}
            // Check the entire draft before changing any local permissions or starting a query.
            let current=model.accounts.revalidateOffers(selected)
            guard choices.revalidate(current),choices.selected(current)==selected else {return}
        }
        model.startSetup(authorization,sources:sources,excludingLocal:quotaOnly ? Set(clients):excluded,
                         selectingLocal:quotaOnly ? []:reselected,analyzeTurns:!quotaOnly && analyzeTurns)
    }
    @State private var choices=SetupChoices()
    @State private var showSources=false
    @State private var excluded=Set<String>()
    @State private var reselected=Set<String>()
    private var enabledLocal:Set<String> {
        Set(clients).subtracting(model.paused).union(reselected)
            .subtracting(model.protectedPauses).subtracting(excluded)
    }
    private func localOptions(_ found:[Int])->some View {
        VStack(alignment:.leading,spacing:10) {
            Text(L("选择要读取本机用量的工具","Choose which tools to track on this Mac")).font(.headline)
            Text(L("勾选的工具安装后会自动统计用量。可随时在「工具与账户」里调整，在线额度单独设置。","Tracking starts when you install each selected tool. You can change this in Tools & Accounts. Online quota checks are separate."))
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(clients.indices,id:\.self) { i in
                HStack {
                    Toggle(SetupCapability.name(i),isOn:localChoice(i))
                        .toggleStyle(.checkbox).disabled(model.protectedPauses.contains(clients[i]))
                        .accessibilityIdentifier("setup.local."+String(i))
                    Spacer()
                    Text(model.protectedPauses.contains(clients[i]) ? L("已暂停","Paused"):found.contains(i) ? L("已发现","Detected"):L("未发现","Not found"))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(L("全选","Select All")){edited=true;excluded=[];reselected=model.paused.subtracting(model.protectedPauses)}
                Button(L("全不选","Deselect All")){edited=true;excluded=Set(clients);reselected=[]}
                Spacer()
                Button(L("完成","Done")){showSources=false}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }.buttonStyle(PreviewAction())
        }.padding(18).frame(width:350)
    }
    private func localChoice(_ i:Int)->Binding<Bool> {
        let tool=clients[i]
        return Binding(get:{enabledLocal.contains(tool)},set:{selected in
            guard !model.protectedPauses.contains(tool) else {return}
            edited=true
            if selected {
                excluded.remove(tool)
                if model.paused.contains(tool) {reselected.insert(tool)}
            } else {
                excluded.insert(tool)
                reselected.remove(tool)
            }
        })
    }
    private func toolList(_ found:[Int],_ offers:[AccountOffer],limit:Int)->some View {
        let visibleRows=min(found.count,limit)
        return VStack(spacing:3) {
            HStack(spacing:8) {
                Text(found.count>visibleRows ? L("找到 \(found.count) 个工具，向下滚动查看更多","\(found.count) tools found · Scroll for more"):L("找到 \(found.count) 个工具","\(found.count) tool\(found.count == 1 ? "" : "s") found"))
                    .frame(width:274,alignment:.leading)
                Text(L("读取本机用量","Local usage")).frame(width:106)
                Text(L("联网查额度","Online quota")).frame(width:106)
            }.font(.system(size:12,weight:.medium)).foregroundStyle(Color.previewDetail)
                .padding(.horizontal,12).frame(maxWidth:.infinity,alignment:.leading)
            ScrollView {
                VStack(spacing:0) {
                    ForEach(found,id:\.self) { i in
                        let offer=offers.first{$0.id==i}
                        let title=SetupCapability.name(i)
                        HStack(spacing:8) {
                            HStack(spacing:8) {
                                ToolMark(client:i,size:ToolSize.row.rawValue)
                                Text(title).fontWeight(.medium)
                                if let offer {Text(offer.tool.host).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
                            }.frame(width:274,alignment:.leading)
                            Group {
                                if !clients.indices.contains(i) { Text(L("不支持","Unsupported")) }
                                else if model.protectedPauses.contains(clients[i]) {Text(L("已暂停","Paused"))}
                                else {
                                    Toggle(L("读取 "+title+" 本机用量","Track "+title+" usage on this Mac"),isOn:localChoice(i))
                                        .labelsHidden().accessibilityIdentifier("setup.found.local."+String(i))
                                        #if FIRST_RUN_TEST
                                        .background(ButtonProbe(name:"setup.found.local."+String(i)))
                                        #endif
                                }
                            }.frame(width:106)
                            Group {
                                if let offer {
                                    Toggle(L("联网查询 "+title+" 剩余额度","Check quota online for "+title+""),isOn:Binding(
                                        get:{choices.selected(offers).contains(offer)},
                                        set:{edited=true;choices.set(offer,enabled:$0,in:offers)}
                                    )).labelsHidden().accessibilityIdentifier("setup.offer."+offer.tool.executable)
                                        #if FIRST_RUN_TEST
                                        .background(ButtonProbe(name:"setup.offer."+offer.tool.executable))
                                        #endif
                                } else if i == ToolDiscovery.geminiID {
                                    Link(L("在官网查看 ↗","View Online ↗"),destination:ToolDiscovery.geminiUsageURL)
                                } else if i == GuidedTool.claude.rawValue || ProviderQuery.Provider(client:i) != nil {
                                    Text(L("需单独连接","Connect later")).help(L("完成设置后，在「工具与账户」中连接。","Connect in Tools & Accounts after setup."))
                                } else {
                                    Text(SubscriptionTool(rawValue:i) == nil ? L("在工具中查看","Check in app"):L("暂不可用","Unavailable"))
                                        .help(SubscriptionTool(rawValue:i) == nil ? L("仅统计本机用量","Local Usage Only"):L("在「工具与账户」中查看连接方式","See Tools & Accounts for setup instructions"))
                                }
                            }.frame(width:106)
                        }.frame(maxWidth:.infinity,minHeight:31,alignment:.leading).help(SetupCapability.detail(i))
                        if i != found.last {Divider()}
                    }
                }.padding(.horizontal,12)
            }.toggleStyle(.checkbox).frame(height:CGFloat(visibleRows*32))
                .scrollBounceBehavior(.basedOnSize)
                .background(Color.previewPaper,in:PreviewContour.row)
                .overlay(PreviewContour.row.strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false))
        }
    }
    private func notice(_ selected:[AccountOffer])->String {
        if model.accounts.requestsPaused {return L("已暂停所有读取与查询。进入概览后，可在「数据管理」中恢复。","All tracking and quota checks are paused. Resume them in Data Management after setup.")}
        if selected.isEmpty {return L("当前不会联网查询额度。以后可在「工具与账户」中开启。","Online quota checks are off. You can enable them later in Tools & Accounts.")}
        let tools=selected.map(\.tool)
        let hosts=tools.filter{$0 != .grok}.map(\.host).joined(separator:"、")
        let frequency=model.refreshPolicy.onlineFrequency
        let providers=tools.map(\.host).formatted(.list(type:.and).locale(AppLanguage.locale))
        let query=L(hosts.isEmpty ? "":"通过本机工具向 "+hosts+" 查询额度。",
                    frequency.map{"Touken checks quotas with "+providers+" "+$0.lowercased()+". "} ?? "Check quotas with "+providers+" manually. ")
        let grok=tools.contains(.grok) ? SubscriptionTool.grok.disclosure+L(""," "):""
        return query+grok+L((frequency.map{$0+"更新一次"} ?? "后续需手动刷新")+"，可在「工具与账户」中停止查询。","Turn off checks in Tools & Accounts.")
    }
    private func localScope(_ found:[Int],enabled:Set<String>,online:Int)->some View {
        let other=clients.indices.filter{!found.contains($0) && !model.protectedPauses.contains(clients[$0])}
        let future=other.count{enabled.contains(clients[$0])}
        return HStack(spacing:10) {
            if !other.isEmpty {
                // Share the individual bindings so custom subsets show a mixed checkmark.
                Toggle(L("以后安装时自动读取（\(future)/\(other.count)）","Track new tools (\(future)/\(other.count))"),sources:other.map(localChoice),isOn:\.self)
                    .toggleStyle(.checkbox).accessibilityIdentifier("setup.future")
                    .help(L("仅调整尚未发现的本机工具。已发现并选中 \(enabled.count-future) 个，已暂停的工具和联网选择保持不变。","Only affects tools not found yet. \(enabled.count-future) detected tools are selected. Paused tools and online quota settings won’t change."))
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"setup.future"))
                    #endif
            }
            Spacer(minLength:0)
            Text(L("当前 \(enabled.count-future) · 以后 \(future) · 联网 \(online)","\(enabled.count-future) here · \(future) later · \(online) online"))
                .font(ToukenType.body.weight(.medium)).monospacedDigit().fixedSize()
                .accessibilityIdentifier("setup.scope")
                #if FIRST_RUN_TEST
                .background(ButtonProbe(name:"setup.scope.\(enabled.count).\(online)"))
                #endif
            Button(L("选择本机工具…","Choose Tools…")) {showSources=true}
                .popover(isPresented:$showSources){localOptions(found)}
        }.disabled(model.loading)
    }
    var body:some View {
        if model.ui.page == .detection {
            DetectionDestination(model:model)
                .background(Color.previewCanvas.ignoresSafeArea())
                .ignoresSafeArea(.container,edges:.top)
                .environment(\.toukenReduceMotion,model.ui.reduce)
        } else {
            setup
        }
    }
    @ViewBuilder private var setup:some View {
        let center=model.accounts
        let discovery=ToolDiscovery.shared
        let offers=center.requestsPaused ? []:center.offers
        let ids=offers.map(\.id)
        let installed=discovery.installed.union(local).subtracting(ids)
        let found=ids+installed.sorted() + (discovery.geminiDesktop ? [ToolDiscovery.geminiID]:[])
        let selected=choices.selected(offers)
        let enabled=enabledLocal
        let localCount=enabled.count
        let onlyDesktop=found == [ToolDiscovery.geminiID]
        let needsChoice=localCount==0 && selected.isEmpty && !model.paused.isSuperset(of:clients)
        VStack(spacing:8) {
            ClaudeRecovery()
            PhoneRemovalRecovery(connections:.shared)
            ForEach(ProviderQuery.Provider.allCases,id:\.self) { service in
                let state=center.providers.state(service)
                if state.needsRemoval && !state.busy {
                    HStack {
                        Text(service.heading+L("已停止查询，钥匙串凭据尚未移除。"," checks stopped. Credentials are still in Keychain."))
                        Button(L("重试移除","Retry Removal")){center.providers.disconnect(service)}
                    }.font(.callout)
                }
            }
            if let suspended=model.rules.allSuspended {
                pausedSetup(suspended)
            } else if !custom && model.paused.isEmpty && !center.requestsPaused {
                AutomaticSetup(model:model,found:found,enabled:enabled,online:selected.count,edited:edited,reset:resetSelection,submit:{submit($0)},analyzeTurns:$analyzeTurns){custom=true}
            } else {
                customized(found:found,offers:offers,selected:selected,enabled:enabled,onlyDesktop:onlyDesktop,needsChoice:needsChoice)
            }
        }.frame(width:544).padding(.horizontal,15).padding(.vertical,12).frame(maxWidth:.infinity,maxHeight:.infinity)
         .background(Color.previewCanvas)
         .onAppear(perform:discover)
         .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
             discover()
         }
    }
    private func discover() {
        guard !model.loading,model.rules.allSuspended == nil else {return}
        local=Reader.discovered(at:home)
        model.accounts.discover()
        choices.revalidate(model.accounts.offers)
    }
    // Disconnecting during a pause leaves the interval intact. Opening the
    // dashboard must not grant tracking, analyze turns or reconnect accounts.
    private func pausedSetup(_ suspended:Set<String>)->some View {
        let names=clients.indices.filter{suspended.contains(clients[$0])}.map(SetupCapability.name)
            .formatted(.list(type:.and).locale(AppLanguage.locale))
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                Mark(size:38)
                Text(L("用量读取和额度查询已暂停","Tracking and quota checks are paused")).font(ToukenType.page)
                Spacer(minLength:0)
                SetupLinks(model:model)
            }
            Text(L("打开概览不会恢复读取或查询。要解除暂停，请前往「数据管理」。已断开的在线额度需在「工具与账户」中重新授权。","Opening the overview keeps tracking and quota checks paused. Resume in Data Management. To check quotas again, reconnect in Tools & Accounts."))
                .fixedSize(horizontal:false,vertical:true)
                .preferenceIdentifier("setup.paused")
            Text(names.isEmpty
                 ? L("解除暂停后不会自动读取任何工具。若要统计本机用量，请在「工具与账户」中选择工具。","Resuming won’t start local tracking. Choose tools in Tools & Accounts to track usage on this Mac.")
                 : L("解除暂停后，Touken 会恢复读取 "+names+" 的本机用量。","Resuming will restart local tracking for "+names+"."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                SupportedToolsButton()
                Spacer()
                Button(L("打开用量概览","Open Overview")) {submit(.local)}
                    .buttonStyle(PreviewAction(primary:true)).keyboardShortcut(.defaultAction)
                    .preferenceIdentifier("setup.local")
            }
        }.disabled(model.loading)
    }
    private func customized(found:[Int],offers:[AccountOffer],selected:[AccountOffer],enabled:Set<String>,
                            onlyDesktop:Bool,needsChoice:Bool)->some View {
        let localCount=enabled.count
        return VStack(alignment:.leading,spacing:AppLanguage.isChinese ? 8:7) {
            HStack(spacing:12) {
                Mark(size:38)
                VStack(alignment:.leading,spacing:3) {
                    Text(L("设置 Touken","Set up Touken")).font(.system(size:21,weight:.bold))
                    if choices.changed.isEmpty {
                        Text(L("用量摘要和项目名只保存在这台 Mac 上，不保存对话正文。","Usage and project names stay on this Mac. Chat text isn’t saved."))
                            .foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                    } else {
                        let names=choices.changed.map(\.title).formatted(.list(type:.and).locale(AppLanguage.locale))
                        Text(L(names+" 已变更或移除。请重新勾选仍需联网查询的工具。","Your selection for "+names+" is no longer valid. Select again if available."))
                            .fixedSize(horizontal:false,vertical:true)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"setup.changedOffers"))
                            #endif
                    }
                }
                Spacer(minLength:0)
                SetupLinks(model:model)
            }
            if !found.isEmpty {
                // Keep consent text and actions fully visible. The tool list
                // can scroll, but its viewport should end on a complete row.
                ViewThatFits(in:.vertical) {
                    toolList(found,offers,limit:5)
                    if found.count>4 {toolList(found,offers,limit:4)}
                    if found.count>3 {toolList(found,offers,limit:3)}
                }.disabled(model.loading)
            } else if model.paused.count < clients.count {
                Text(L("暂未找到支持的工具。可以先检查这台 Mac 上是否有用量记录。","No supported tools found yet. You can still check for local records."))
                    .fixedSize(horizontal:false,vertical:true)
            }
            localScope(found,enabled:enabled,online:selected.count)
            let analyze=clients.indices.contains {TurnPermission.supports($0) && enabled.contains(clients[$0])}
            if analyze {TurnChoice(enabled:$analyzeTurns).disabled(model.loading)}
            Text(needsChoice ? (offers.isEmpty ? L("请至少选择一个本机工具。","Select at least one tool to track locally."):L("请至少选择一个本机工具，或勾选「联网查额度」。","Select Local usage or Online quota for at least one tool.")):notice(selected))
                .font(ToukenType.detail).foregroundStyle(needsChoice ? Color.primary:Color.previewDetail)
                .fixedSize(horizontal:false,vertical:true)
                #if FIRST_RUN_TEST
                .background(ButtonProbe(name:needsChoice ? "setup.required":"setup.notice"))
                #endif
            Divider()
            if model.loading {
                HStack { ProgressView().controlSize(.small); Text(L("正在准备概览…","Preparing your overview…")) }
            } else {
                HStack(spacing:8) {
                    if custom {
                        Button(L("返回","Back")){custom=false}.buttonStyle(.link)
                            .keyboardShortcut(.cancelAction)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"setup.back"))
                            #endif
                    }
                    SupportedToolsButton()
                    Spacer(minLength:0)
                    if !selected.isEmpty {
                        if localCount>0 {
                            Button(L("仅统计本机用量","Usage Only")) {submit(.local)}
                                .buttonStyle(PreviewAction())
                                .accessibilityIdentifier("setup.local")
                                #if FIRST_RUN_TEST
                                .background(ButtonProbe(name:"setup.local"))
                                #endif
                            Button(L("仅查询额度","Quota Only")) {
                                submit(.selected(selected),quotaOnly:true)
                            }.buttonStyle(PreviewAction())
                            .help(L("只查询勾选的在线额度，暂停所有本机用量读取。","Only check the selected quotas online. Pause all local usage tracking."))
                            .accessibilityIdentifier("setup.onlineOnly")
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"setup.onlineOnly"))
                            #endif
                        }
                        Button(localCount==0 ? L("仅查询额度","Quota Only"):L("按所选设置继续","Continue")) {
                            submit(.selected(selected))
                        }
                        .buttonStyle(PreviewAction(primary:true)).keyboardShortcut(choices.changed.isEmpty ? .defaultAction:nil)
                        .accessibilityIdentifier("setup.connect")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.connect"))
                        #endif
                    } else {
                        Button(localCount==0 && !needsChoice ? L("打开用量概览","Open Overview"):onlyDesktop ? L("检查其他工具的记录","Check Other Tools"):found.isEmpty ? L("检查本机记录","Check Local Records"):L("统计本机用量","Track Local Usage")) {
                            submit(.local)
                        }
                        .buttonStyle(PreviewAction(primary:true)).keyboardShortcut(choices.changed.isEmpty ? .defaultAction:nil)
                        .accessibilityIdentifier("setup.local")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.local"))
                        #endif
                        .disabled(needsChoice)
                    }
                }
            }
        }
    }
}

private extension Snapshot {
    // The selected source may have no logs yet, or may not be installed.
    var onlyTrackedTool:Int? {
        let active=readings.indices.filter{!readings[$0].paused}
        return active.count==1 ? active[0]:nil
    }
}

// An opt-in, an executable and a usable account are three different things.
// This summary is shown only when the unfiltered dashboard has no local usage.
struct SetupOutcome {
    let trackingOff:Bool
    let paused:Bool
    let verified:Int
    let attention:Int?
    let quotaStatus:String?
    let trackingTool:Int?

    init(_ model:Model,at now:Date) {
        let readings=model.snapshot.readings
        trackingOff = !readings.isEmpty && readings.allSatisfy {SourceHistory.inactive(model,$0)}
        paused = !readings.isEmpty && readings.allSatisfy(\.paused)
        let accounts=model.accounts
        let tools=SubscriptionTool.allCases.filter {accounts.state($0).enabled}
        let services=ProviderQuery.Provider.allCases.filter {accounts.providers.state($0).connected}
        trackingTool=tools.first?.id ?? services.first?.client
        var connected=0, problem:Int?, status:String?
        if !accounts.requestsPaused {
            for tool in tools {
                let state=accounts.state(tool)
                if state.verifiedAccount && !state.validWindows(now).isEmpty {
                    connected+=1
                } else if problem==nil {
                    problem=tool.id
                    status=tool.title+" · "+state.sidebarLabel(now)
                }
            }
            for service in services {
                let state=accounts.providers.state(service)
                if state.current(at:now) != nil {
                    connected+=1
                } else if problem==nil {
                    problem=service.client
                    status=service.heading+" · "+state.status(now)
                }
            }
        }
        verified=connected
        attention=problem
        if connected>0 {
            let summary=L("已连接 \(connected) 项额度","Connected to "+AppLanguage.count(String(connected),"quota source"))
            quotaStatus=summary+(status.map{" · "+$0} ?? "")
        } else if let status {quotaStatus=status}
        else if accounts.requestsPaused {quotaStatus=L("在线查询已暂停","Online checks are paused")}
        else if accounts.automaticConnections {
            if accounts.refreshPolicy == .manual && !accounts.automaticCandidates.isEmpty {
                quotaStatus=L("已发现新客户端。请在「工具与账户」点「查找新工具」连接。","New app found. Click Find Tools in Tools & Accounts to connect.")
            } else {
                quotaStatus=L("已允许自动连接，尚无可查询的官方客户端。","Auto-connect is on. No eligible apps found yet.")
            }
        } else {quotaStatus=nil}
    }
}

struct SetupResult:View {
    let model:Model
    private func hint(_ result:SetupOutcome,tool:Int?)->String {
        if result.paused {return L("可在「工具与账户」中逐项开启读取。","Turn on local tracking for individual tools in Tools & Accounts.")}
        if let tool,tool==GuidedTool.legacy.rawValue {return sourceHints[tool]}
        let name=tool.map(SetupCapability.name) ?? L("已开启读取的工具","a tool you track")
        if model.refreshPolicy == .manual {
            return L("在 "+name+" 中完成一次对话或任务后，前往「工具与账户」点「重新读取」。","After a conversation or task in "+name+", open Tools & Accounts and click Rescan.")
        }
        return L("在 "+name+" 中完成一次对话或任务后，用量会显示在这里。","Complete a conversation or task in "+name+" to see usage here.")
    }
    var body:some View {
        TimelineView(.periodic(from:.now,by:5)) { tick in
            let result=SetupOutcome(model,at:tick.date)
            let local=model.snapshot.onlyTrackedTool
            VStack(spacing:8) {
                Text(result.trackingOff ? L("本机统计未开启","Local tracking is off") :
                     result.paused ? L("本机用量读取已暂停","Local usage tracking is paused") :
                     L("还没有本机用量记录","No local usage yet"))
                    .font(ToukenType.panelTitle)
                if let status=result.quotaStatus {
                    Text(status).font(ToukenType.body).monospacedDigit()
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.result.\(result.verified)"))
                        #endif
                }
                Text(hint(result,tool:local))
                    .foregroundStyle(Color.previewDetail)
                HStack {
                    if result.paused {
                        Button(result.trackingOff ? L("开启本机统计…","Set Up Local Tracking…"):L("查看读取设置","Review Tracking Settings")) {
                            if let tool=result.trackingTool {model.showAccount(tool)}
                            else {model.ui.settingsTab=PreferencePane.accounts.rawValue;model.settings=true}
                        }.accessibilityIdentifier("setup.result.tracking")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.result.tracking"))
                        #endif
                    }
                    if !result.paused || result.attention != nil {
                        Button(L("查看工具与账户","View Tools & Accounts")){
                            if let tool=result.attention ?? local {model.showAccount(tool)}
                            else {model.ui.settingsTab=PreferencePane.accounts.rawValue;model.settings=true}
                        }.accessibilityIdentifier("setup.result.accounts")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"setup.result.accounts"))
                        #endif
                    }
                }.buttonStyle(PreviewAction())
            }.multilineTextAlignment(.center)
        }
    }
}

struct EmptySource:View {
    let model:Model
    let details:()->Void
    var body:some View {
        VStack(spacing:13) {
            if let client=model.client {
                ToolMark(client:client,size:32)
            } else {
                Image(systemName:"externaldrive").font(.largeTitle).foregroundStyle(azure)
            }
            Text((model.client.map{clients[$0]+" · "} ?? "") + model.status).font(.headline)
            Text(model.client.map{sourceHints[$0]} ?? L("尚未读到可统计的用量。","No usage to show yet."))
                .foregroundStyle(.secondary).frame(maxWidth:320).fixedSize(horizontal:false,vertical:true)
            Text(model.refreshPolicy.localLabel).font(.caption).foregroundStyle(.secondary)
            Button(L("查看工具与账户","Open Tools & Accounts"),action:details).buttonStyle(PreviewAction())
        }.multilineTextAlignment(.center).frame(maxWidth:.infinity,minHeight:220,maxHeight:.infinity)
    }
}

extension Reading {
    var clearHistoryWarning:String? {
        if unsupportedHistory {return Self.incompatibleHistoryNotice}
        guard paused else {return nil}
        return L("读取已暂停，未核实当前历史版本。如需保留记录，请取消并先备份原文件。","Tracking is paused, so Touken hasn’t verified the current history format. To keep these records, cancel and back up the original files first.")
    }
    var pendingNotice:String? {
        guard pendingRows > 0 else {return nil}
        return L("待确认，暂未计入　\(pendingRows.formatted()) 条","Pending review · "+AppLanguage.count(pendingRows.formatted(),"record")+" excluded")+" · "+AppLanguage.tokens(pendingTokens)
    }
    var retainedNotice:String? {
        guard retainedRows > 0 else {return nil}
        return L("已保留　\(retainedRows.formatted()) 条","Kept · "+AppLanguage.count(retainedRows.formatted(),"record"))+" · "+AppLanguage.tokens(retainedTokens)
    }
    var recoveryNotice:String? {
        guard recoveredRows > 0 else {return nil}
        return L("已补录　\(recoveredRows.formatted()) 条","Recovered · "+AppLanguage.count(recoveredRows.formatted(),"record"))+" · "+AppLanguage.tokens(recoveredTokens)
    }
}

// Compare a single tool across two explicit time ranges. This panel intentionally
// ignores search terms, projects and other filters applied to the dashboard.
struct SourceUsage {
    var period=UsageSum([],net:false), history=UsageSum([],net:false)
    var latest:Date?
    init(_ reading:Reading, index:Int, range:PeriodRange, through:Date, net:Bool) {
        guard !reading.paused else {return}
        for row in reading.rows where row.date <= through {
            let amount=Event(row:row,client:index,day:0,minute:0).amount(net:net)
            history.add(amount)
            if range.bounds.contains(row.date) {period.add(amount)}
            latest=max(latest ?? .distantPast,row.date)
        }
    }
}

// Exclusions filter rows, but the reader's retention and recovery counts still
// describe the original ledger. Pending records are outside both row counts.
struct SourceHistory {
    let saved:Int, counted:Int
    let hasRules:Bool, canClear:Bool, inactive:Bool
    let status:String
    static func inactive(_ model:Model,_ r:Reading)->Bool {
        r.paused && !model.protectedPauses.contains(r.tool)
    }
    init(_ model:Model,_ r:Reading) {
        let original=model.originalSnapshot.readings.first{$0.tool==r.tool} ?? r
        let saved=r.paused ? 0:original.events
        let counted=r.paused ? 0:r.events
        self.saved=saved
        self.counted=counted
        inactive=Self.inactive(model,r)
        hasRules=model.rules.exclusions.contains{$0.tool == nil || $0.tool == r.tool}
        canClear=model.rules.allSuspended == nil && !model.readingBlocked &&
            (r.paused ? model.keptOnPause.contains(r.tool)
                      : !r.unsupportedHistory && (saved>0 || r.pendingRows>0 || r.issues.contains("storage")))
        if inactive {
            status=L("未开启本机读取","Tracking off")
        } else if saved>0 && counted==0 && r.pendingRows==0 &&
            !r.issues.contains(where:{["storage","inaccessible","capacity","unsupported","checking"].contains($0)}) {
            status=L("已全部排除","All excluded")
        } else {status=r.paused ? r.stateLabel:original.sourceStateLabel(unverified:model.sync.unverified.contains(r.tool))}
    }
    var summary:String? {
        guard saved>counted else {return nil}
        let prefix=L("本机保存 \(saved.formatted()) 条，","\(saved.formatted()) saved · ")
        return prefix+(counted==0 ? L("已全部排除","All excluded"):L("已计入 \(counted.formatted()) 条，已排除 \((saved-counted).formatted()) 条","\(counted.formatted()) included · \((saved-counted).formatted()) excluded"))
    }
    var disclosureTitle:String {hasRules ? L("排除前的历史记录","History before exclusions"):L("已计入历史总量","Included in all-time usage")}
    var inclusionNote:String {hasRules ? L("仅未排除的用量计入历史合计。","All-time totals omit excluded usage."):L("用量已计入历史合计。","Included in all-time usage.")}
}

private struct SourceTotals:View, Equatable {
    let model:Model, reading:Reading, index:Int, range:PeriodRange, through:Date, net:Bool
    static func ==(a:Self,b:Self)->Bool {
        a.model === b.model && a.index == b.index && a.range == b.range && a.net == b.net &&
        a.reading.revision == b.reading.revision &&
        (a.through == b.through || (a.reading.latest ?? .distantFuture) <= min(a.through,b.through))
    }
    private var compactDates:String {
        if range.isLast24Hours {return range.toolbarCaption(compact:true)}
        if range.days==1 {return localText(range.start,"yyyy/M/d")}
        if calendar.isDate(range.start,equalTo:range.lastDay,toGranularity:.month) {
            return localText(range.start,"yyyy/M/d")+"–"+localText(range.lastDay,"d")
        }
        return range.toolbarCaption(compact:true)
    }
    private func metric(_ name:String,_ sum:UsageSum,full:String?=nil)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).foregroundStyle(Color.previewDetail)
            Text(sum.display)
                .font(.system(size:20,weight:.semibold)).monospacedDigit()
            Text(sum.count == 0 ? L("计入 0 条记录","No records included") : L("\(sum.count.formatted()) 条记录","\(sum.count.formatted()) record\(sum.count == 1 ? "" : "s")"))
                .foregroundStyle(Color.previewDetail)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .help([full,sum.exact].compactMap{$0}.joined(separator:" · ")).accessibilityElement(children:.ignore)
            .accessibilityLabel((full ?? name)+" · "+sum.exact+L(" · \(sum.count.formatted()) 条记录"," · \(sum.count.formatted()) record\(sum.count == 1 ? "" : "s")"))
    }
    var body:some View {
        let amounts=SourceUsage(reading,index:index,range:range,through:through,net:net)
        if let latest=amounts.latest {
            VStack(alignment:.leading,spacing:11) {
                HStack(spacing:16) {
                    metric(compactDates,amounts.period,full:range.caption)
                    Divider()
                    metric(L("全部历史","All time"),amounts.history)
                }.fixedSize(horizontal:false,vertical:true)
                Divider()
                HStack {
                    Text(L("最近使用","Last used")).foregroundStyle(Color.previewDetail)
                    Text(localText(latest,"yyyy/M/d HH:mm")).monospacedDigit()
                    Spacer()
                    Button(L("查看当天记录","View That Day")) {model.showLatestActivity(for:index)}
                        .buttonStyle(.link).accessibilityIdentifier("source.latest")
                        .help(L("查看 \(reading.tool) 最近一天的使用记录，并清除其他筛选","Show the last day you used \(reading.tool) and clear other filters"))
                }
            }.padding(13).background(Color.secondary.opacity(0.075),in:RoundedRectangle(cornerRadius:12))
        }
    }
}

struct ProjectPrivacyToggle:View {
    let model:Model
    var body:some View {
        Toggle(L("隐藏项目名","Hide project names"),isOn:model.privacyControl)
            .accessibilityHint(model.privacyNotice)
            .help(model.privacyNotice+L("主窗口、菜单、搜索和导出使用代称，原始记录和本机缓存保持不变。⇧⌘P"," Use aliases in the main window, menus, search, and exports. Original records and the local cache stay intact. ⇧⌘P"))
            .accessibilityIdentifier("accounts.privacy")
            #if FIRST_RUN_TEST
            .background(ButtonProbe(name:"accounts.privacy"))
            #endif
    }
}

struct DisconnectAllButton:View {
    let model:Model
    @State private var confirming=false
    private var paused:Bool {model.rules.allSuspended != nil}
    var body:some View {
        Button(L("断开全部…","Disconnect All…"),role:.destructive) {confirming=true}
            .buttonStyle(PreviewAction(destructive:true))
            .help(paused ? L("保持暂停，断开所有工具并返回初始设置","Disconnect all tools and return to setup without resuming")
                         : L("停止读取本机用量和查询在线额度，返回初始设置","Stop local tracking and online quota checks, then return to setup"))
            .preferenceIdentifier("accounts.disconnectAll")
            .disabled(model.clearing || !model.connected)
            .alert(L("断开所有工具并返回初始设置？","Disconnect all tools and return to setup?"),isPresented:$confirming) {
                Button(L("取消","Cancel"),role:.cancel) {}.keyboardShortcut(.defaultAction)
                Button(L("断开全部","Disconnect All"),role:.destructive) {model.disconnect()}
            } message:{
                let status=paused
                    ? L("本机读取与在线查询将保持暂停。","Tracking and quota checks will stay paused. ")
                    : L("停止本机读取与在线查询。","Touken will stop tracking usage and checking quotas. ")
                Text(status+L("关闭手机提醒并尝试移除手机渠道、Go 和 Kilo 的钥匙串凭据。若移除失败，可在初始设置中重试。保留历史，不退出工具账户。Claude Code 已接入的状态栏和工具调用保护仍会运行，可在工具详情或初始设置中撤销。","Touken will turn off phone alerts and try to remove phone, Go and Kilo credentials from Keychain. If removal fails, you can retry from setup. You’ll stay signed in and keep your history. Claude Code’s status line and tool protections will keep running until you remove them in setup or in the tool’s settings."))
            }
    }
}

struct Records:View {
    @Bindable var model:Model
    @State private var otherTools=false
    @State private var toClear:String?
    @State private var showAutomatic=false
    @State private var pendingOffers=[AccountOffer]()
    @State private var moreBelow=false
    @Environment(\.colorScheme) private var scheme
    private var warningInk:Color {scheme == .dark ? amber : Color(red:0.60,green:0.29,blue:0.04)}
    private func time(_ date:Date) -> String {localText(date,"yyyy/M/d HH:mm:ss")}

    var body:some View {
        let discovery=ToolDiscovery.shared
        let readings = model.snapshot.readings
        let original=model.originalSnapshot.readings
        let recorded=original.indices.filter{!original[$0].issues.contains("checking") && !original[$0].absent && !original[$0].paused}
        let fallback=recorded.first ?? discovery.installed.min() ?? model.accounts.offered.first?.id ?? (discovery.geminiDesktop ? ToolDiscovery.geminiID:0)
        let preferred=model.ui.filter.client ?? model.client ?? model.affectedTools.first ?? model.snapshot.onlyTrackedTool ?? fallback
        let last=model.ui.lastAccountTool.flatMap { readings.indices.contains($0) || $0 == ToolDiscovery.geminiID ? $0:nil }
        let index=model.ui.accountSelection ?? last ?? preferred
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                Text(PreferencePane.accounts.title).font(.system(size:20,weight:.bold)).accessibilityAddTraits(.isHeader)
                if model.loading || model.clearing {ProgressView().controlSize(.small)}
                Spacer()
                if !model.accounts.offered.isEmpty {
                    let approved=model.accounts.offers
                    Button(L("开启额度查询…","Check Quotas…")){pendingOffers=approved}
                        .popover(isPresented:Binding(get:{!pendingOffers.isEmpty},set:{if !$0 {pendingOffers=[]}})) {
                            QuotaConfirmation(model:model,offers:pendingOffers){pendingOffers=[]}
                        }
                        .help(L("选择要查询额度的工具。已断开的工具需单独开启。","Choose which quotas to check. Reconnect disconnected tools individually."))
                }
                Button(L("查找新工具","Find Tools")) {discovery.refresh();model.accounts.discover(userInitiated:true);if let tool=GuidedTool(rawValue:index) {model.guided.stopIfIdle(tool)}}
                    .help(L("重新查找已安装的应用和命令行工具，无需重启","Scan again for apps and command-line tools without restarting"))
                Button(L("重新读取全部工具","Rescan All")) {model.recount()}.disabled(model.paused.count == clients.count)
                    .help(L("重新读取所有未暂停的本机记录。要查询额度，请点「更新额度」。","Rescan local records for all active tools. To check a quota, click Refresh Quota."))
            }.buttonStyle(PreviewAction())
            QuotaAlertNotice(model:model,index:index)
            HStack(spacing:0) {
                ScrollView {
                    VStack(alignment:.leading,spacing:9) {
                        let unknown=original.indices.filter {original[$0].absent && !original[$0].paused}
                        let detected=unknown.filter { i in
                            if discovery.contains(i) {return true}
                            if let service=ProviderQuery.Provider(client:i) {
                                let state=model.accounts.providers.state(service)
                                return state.connected || state.needsRemoval || state.busy
                            }
                            guard let t=SubscriptionTool(rawValue:i) else {return false}
                            return model.accounts.state(t).enabled || (model.accounts.state(t).path != nil && t != .antigravity)
                        }
                        let desktop=ToolDiscovery.geminiID
                        let hasGemini=discovery.geminiDesktop
                        let hidden=unknown.filter{!detected.contains($0)} + (hasGemini ? []:[desktop])
                        sourceGroup(L("本机记录","On this Mac"),recorded,index)
                        sourceGroup(L("已发现","Detected"),detected + (hasGemini ? [desktop]:[]),index)
                        let stopped=readings.indices.filter {readings[$0].paused}
                        sourceGroup(L("已暂停读取","Paused"),stopped.filter {!SourceHistory.inactive(model,readings[$0])},index)
                        sourceGroup(L("未开启本机读取","Tracking off"),stopped.filter {SourceHistory.inactive(model,readings[$0])},index)
                        if hidden.count == clients.count+1 {
                            sourceGroup(L("支持的工具","Supported Tools"),hidden,index)
                        } else if !hidden.isEmpty {
                            DisclosureGroup(L("其他工具（\(hidden.count)）","Other Tools (\(hidden.count))"),isExpanded:$otherTools) {
                                sourceGroup("",hidden,index)
                            }.font(.system(size:12)).padding(.leading,5)
                             .onChange(of:hidden.contains(index),initial:true) { _,contains in
                                 if contains {otherTools=true}
                             }
                        }
                    }.padding(9)
                }.frame(width:180).scrollBounceBehavior(.basedOnSize)
                Divider()
                if index == ToolDiscovery.geminiID {
                    VStack(alignment:.leading,spacing:13) {
                        HStack(spacing:8) {
                            ToolMark(client:index,size:ToolSize.title.rawValue)
                            VStack(alignment:.leading,spacing:2) {
                                Text(L("Gemini 桌面版","Gemini Desktop")).font(.system(size:15,weight:.semibold))
                                Text(discovery.geminiDesktop ? L("已安装","Installed"):L("未检测到","Not detected"))
                                    .foregroundStyle(.secondary).font(.system(size:12))
                            }
                        }
                        ScrollView {
                            VStack(alignment:.leading,spacing:12) {
                                GeminiUsageLink()
                                Text(L("本机用量","Local usage")).fontWeight(.semibold)
                                Text(L("Touken 无法从 Gemini 桌面版读取每次对话的用量，因此不计入本机统计。","Gemini Desktop doesn’t report tokens per conversation, so Touken can’t include it in local usage."))
                                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.padding(15)
                } else if readings.indices.contains(index) {
                    let r=readings[index]
                    let ledger=SourceHistory(model,r)
                    ScrollViewReader { proxy in
                        VStack(alignment:.leading,spacing:13) {
                            controls(r,index,ledger) {proxy.scrollTo("source.usage",anchor:.top)}
                            ScrollView {
                                detail(r,index,ledger).frame(maxWidth:.infinity,alignment:.leading)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .scrollIndicatorsFlash(onAppear:true)
                            .onScrollGeometryChange(for:Bool.self) { metrics in
                                metrics.visibleRect.maxY+1 < metrics.contentSize.height
                            } action:{ _,overflow in moreBelow=overflow }
                            .overlay(alignment:.bottom) {
                                if moreBelow {
                                    LinearGradient(colors:[Color.previewPaper.opacity(0),.previewPaper],startPoint:.top,endPoint:.bottom)
                                        .frame(height:14).allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .accessibilityLabel(SetupCapability.name(index)+L(" 账户与本机用量"," account and local usage"))
                            .id(index)
                        }.padding(15)
                    }
                }
            }.frame(maxHeight:.infinity).background(Color.previewPaper)
                .clipShape(RoundedRectangle(cornerRadius:ToukenLayout.groupRadius))
                .overlay(RoundedRectangle(cornerRadius:ToukenLayout.groupRadius).strokeBorder(.primary.opacity(0.095)).allowsHitTesting(false))
            accountPreferences
            Divider()
            HStack {
                Button(model.accounts.automaticConnections ? L("自动连接已开启…","Auto-Connect On…"):L("设置自动连接…","Set Up Auto-Connect…")){showAutomatic=true}
                    .buttonStyle(PreviewAction()).preferenceIdentifier("accounts.autoConnect")
                    .popover(isPresented:$showAutomatic) {
                        VStack(alignment:.leading,spacing:12) {
                            let active=model.accounts.automaticConnections
                            Text(L("自动连接官方客户端","Automatically connect official apps")).font(.headline)
                            AutomaticQuotaNotice(policy:model.refreshPolicy)
                            Text(L("不改变本机读取设置。手动停止查询的工具不会自动重连。","Local tracking settings won’t change. Tools you’ve disconnected won’t reconnect automatically.")+(active ? L("关闭自动连接后，已连接的工具仍会继续查询。"," Turning this off won’t stop checks for connected tools."):""))
                                .font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
                            HStack {
                                Spacer()
                                Button(L("取消","Cancel")){showAutomatic=false}
                                    .keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
                                Button(active ? L("关闭自动连接","Turn Off Auto-Connect"):L("授权并自动连接","Allow & Connect")) {
                                    model.accounts.setAutomaticConnections(!active)
                                    showAutomatic=false
                                }.buttonStyle(PreviewAction(primary:true)).keyboardShortcut(.defaultAction)
                                    .disabled(!active && model.accounts.requestsPaused)
                            }
                        }.padding(16).frame(width:AppLanguage.isChinese ? 362:410)
                    }
                DisconnectAllButton(model:model)
                Spacer()
                Button(L("完成","Done")) {model.settings=false}
                    .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true)).preferenceIdentifier("accounts.done")
            }
        }.font(ToukenType.body).padding(22).frame(width:PreferenceLayout.detail,height:PreferenceLayout.height)
        .onAppear {
            discovery.refresh();model.accounts.discover()
        }
        .onDisappear {MacMenuPreferences.shared.dismissQuotaNotice()}
        .onChange(of:model.ui.accountSelection,initial:true) {_,choice in
            if readings.indices.contains(index) || index==ToolDiscovery.geminiID {model.ui.lastAccountTool=index}
            if choice != nil {model.ui.accountSelection=nil}
        }
        .disabled(model.clearing).interactiveDismissDisabled(model.clearing)
        .alert(L("清除「"+(toClear ?? "")+"」的本机历史？","Clear local history for "+(toClear ?? "")+"?"),
               isPresented:Binding(get:{toClear != nil},set:{if !$0 {toClear = nil}}),presenting:toClear) { tool in
            Button(L("取消","Cancel"),role:.cancel) {}
            Button(model.rules.pausedSince[tool] != nil ? L("移到废纸篓","Move to Trash"):L("移到废纸篓并暂停","Move to Trash & Pause"),role:.destructive) {
                Task {await model.changeSource(tool,resume:false)}
            }
        } message:{ tool in
            let warning=readings.first(where:{$0.tool==tool})?.clearHistoryWarning.map{$0+"\n\n"} ?? ""
            if model.rules.pausedSince[tool] != nil {
                Text(warning+L("此工具的用量摘要和项目名将移到废纸篓。原始记录、在线查询设置和暂停起点不变。恢复时只能从现有记录重新统计，可选择补录或跳过暂停期间。若跳过，暂停当秒的记录也可能被排除。","The tool’s usage summaries and project names will move to the Trash. Your logs, quota settings and original pause time won’t change. When you resume, Touken can only recover usage from remaining logs. You can include or skip the gap. Skipping may also exclude records from the second you paused."))
            } else {
                Text(warning+L("只移走此工具的用量摘要和项目名，并暂停本机读取。原始记录和在线查询设置不变。恢复读取时，只能从仍保留的原始记录重新统计。","This moves only this tool’s usage summaries and project names to the Trash and pauses local tracking. Original logs and quota settings won’t change. When you resume, Touken can only recover usage from logs you still have."))
            }
        }
        .alert(L("清除未完成","Couldn’t clear history"),isPresented:$model.clearError) {
            Button(L("好","OK"),role:.cancel) {}
        } message:{Text(L("无法安全地将本机历史移到废纸篓。请检查目录权限和内容。","Touken couldn’t safely move your local history to the Trash. Check the folder’s contents and permissions."))}
    }

    private var accountPreferences:some View {
        VStack(alignment:.leading,spacing:6) {
            VStack(alignment:.leading,spacing:2) {
                PreferenceRow(L("刷新频率","Refresh")) {
                    RefreshPicker(model:model)
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"settings.refreshPolicy"))
                        #endif
                }
                if model.quota,!model.accounts.requestsPaused,let hint=model.refreshPolicy.quotaVisibilityHint {
                    preferenceNote(hint).preferenceIdentifier("accounts.quotaIntervalNotice")
                } else {
                    preferenceNote(model.refreshPolicy.localLabel+L("，",". ")+model.refreshPolicy.onlineLabel+L("。","."))
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:2) {
                let title=L("显示剩余额度","Show remaining quota")
                PreferenceRow(title) {
                    Toggle(title,isOn:$model.quota).accessibilityHint(quotaVisibilityNotice)
                        .preferenceIdentifier("accounts.showQuota")
                }
                preferenceNote(quotaVisibilityNotice).preferenceIdentifier("accounts.quotaVisibilityNotice")
            }
            Divider()
            VStack(alignment:.leading,spacing:2) {
                PreferenceRow(L("隐藏项目名","Hide project names")) {
                    ProjectPrivacyToggle(model:model)
                }
                preferenceNote(model.privacyNotice).preferenceIdentifier("accounts.privacyNotice")
            }
        }.toggleStyle(.switch).controlSize(.small).preferencesGroup(vertical:10)
    }
    private func preferenceNote(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }

    private var quotaVisibilityNotice:String {
        if model.accounts.requestsPaused {
            return L("联网查询已暂停。显示额度不会恢复查询，隐藏额度会暂停提醒。","Online checks are paused. Showing quotas won’t resume checks. Hiding quotas pauses alerts.")
        }
        let alerts=model.quota ? L("隐藏额度会暂停额度提醒，","Hiding quotas pauses alerts. "):L("额度已隐藏，额度提醒已暂停，","Hidden. Alerts paused. ")
        let schedule=model.refreshPolicy == .manual
            ? L("仍可手动联网查询。","Manual online checks are still available. ")
            : L("不会停止联网查询。","Online checks continue. ")
        return alerts+schedule+L("如需关闭，请选中工具并点「停止查询」。","Use Stop Checking to disable them.")
    }

    @ViewBuilder private func sourceGroup(_ title:String,_ indices:[Int],_ index:Int)->some View {
        // A disconnect can empty the model while SwiftUI is still drawing
        // the previous group. Resolve each row before the lazy ForEach.
        let readings=model.snapshot.readings
        let rows=indices.compactMap { i -> (id:Int, reading:Reading?)? in
            if i == ToolDiscovery.geminiID {return (i,nil)}
            guard readings.indices.contains(i) else {return nil}
            return (i,readings[i])
        }
        if !rows.isEmpty {
            VStack(alignment:.leading,spacing:2) {
                if !title.isEmpty {
                    Text(title).font(.system(size:12,weight:.medium)).foregroundStyle(Color.previewDetail).padding(.horizontal,7).padding(.vertical,3)
                }
                ForEach(rows,id:\.id) {row in
                    let i=row.id, r=row.reading
                    let label=SetupCapability.name(i)
                    let localStatus=r.map{L("本机用量 · ","Local usage · ")+SourceHistory(model,$0).status} ?? L("在 Gemini 官网查看额度","Check quota on the Gemini website")
                    let provider=ProviderQuery.Provider(client:i).map{model.accounts.providers.state($0)}
                    let status=localStatus+(onlineStatus(i,at:Date()).map{"\n"+$0} ?? "")
                    Button {model.ui.lastAccountTool=i} label:{
                        HStack(spacing:8) {
                            ToolMark(client:i,size:ToolSize.compact.rawValue)
                            Text(label).fontWeight(i == index ? .semibold:.regular)
                                .lineLimit(2).multilineTextAlignment(.leading)
                                .fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:0)
                            if let t=SubscriptionTool(rawValue:i),model.accounts.state(t).enabled {
                                Image(systemName:model.accounts.state(t).error == nil ? "link":"exclamationmark.circle")
                                    .foregroundStyle(model.accounts.state(t).error == nil ? Color.secondary:warningInk)
                                    .accessibilityHidden(true)
                            } else if let provider,provider.connected || provider.needsRemoval {
                                Image(systemName:provider.hasProblem ? "exclamationmark.circle":"link")
                                    .foregroundStyle(provider.hasProblem ? warningInk:Color.secondary)
                                    .accessibilityHidden(true)
                            } else if let r,r.partial && !r.absent && !r.paused && !model.waiting.contains(i) {
                                Image(systemName:"exclamationmark.triangle").foregroundStyle(warningInk)
                            }
                        }.padding(.horizontal,6).frame(minHeight:32)
                            .background {if i == index {PreviewContour.row.fill(Color.primary.opacity(0.09))}}
                            .contentShape(Rectangle())
                    }.buttonStyle(PreviewHover()).help(status)
                    .accessibilityValue(status).accessibilityAddTraits(i == index ? .isSelected : [])
                }
            }
        }
    }

    private func onlineStatus(_ i:Int,at now:Date)->String? {
        let label=L("在线额度 · ","Online quota · ")
        if let tool=SubscriptionTool(rawValue:i) {
            let state=model.accounts.state(tool)
            return label+(model.accounts.requestsPaused ? L("已暂停查询","Checks paused"):state.settingsStatus(for:tool,at:now))
        }
        if let provider=ProviderQuery.Provider(client:i) {
            let state=model.accounts.providers.state(provider)
            if state.needsRemoval {return provider.heading+" · "+state.status(now)}
            if model.accounts.requestsPaused {return provider.heading+L(" · 已暂停查询"," · Checks paused")}
            return provider.heading+" · "+(state.connected || state.hasProblem || state.busy ? state.status(now):L("待设置","Not set up"))
        }
        return nil
    }

    private func controls(_ r:Reading,_ i:Int,_ ledger:SourceHistory,showUsage:@escaping ()->Void)->some View {
        let waiting=model.waiting.contains(i)
        let localStatus:String
        if waiting {localStatus=L("正在读取…","Reading…")}
        else if r.absent && !r.paused && ledger.saved==0 && ToolDiscovery.shared.contains(i) {localStatus=L("已安装 · 暂无记录","Installed · No records")}
        else {localStatus=ledger.status}
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                ToolMark(client:i,size:ToolSize.title.rawValue).accessibilityHidden(true)
                Text(SetupCapability.name(i)).font(ToukenType.panelTitle)
                if moreBelow && !r.paused && ledger.saved>0 {
                    Button(L("查看用量","View Usage"),action:showUsage).buttonStyle(.link).fixedSize()
                        .font(ToukenType.detail)
                        .accessibilityLabel(L("查看 "+r.tool+" 本机用量","View "+r.tool+" usage on this Mac"))
                        .accessibilityIdentifier("source.showUsage")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"source.showUsage"))
                        #endif
                }
                Spacer(minLength:3)
                localActions(r,i,ledger)
            }
            if let warning=model.teamSchedule.pauseWarning(r.tool) {
                Label(warning,systemImage:"pause.circle").font(ToukenType.detail)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if r.paused,model.rules.pausedSince[r.tool] != nil {
                TimelineView(.periodic(from:.now,by:5)) {tick in
                    if !model.rules.canSkipPause(r.tool,at:tick.date) {
                        Text(L("暂停时间晚于当前时间，请检查系统时间或选择补录。","The pause starts in the future. Check the clock or include usage while paused."))
                    } else if let warning=model.rules.skipSyncWarning([r.tool]) {
                        Text(warning)
                    }
                }.font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
            }
            TimelineView(.periodic(from:.now,by:5)) { tick in
                let local=Text(L("本机用量 · ","Local usage · ")+localStatus)
                if let status=onlineStatus(i,at:tick.date) {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:16) {local;Text(status)}.fixedSize()
                        VStack(alignment:.leading,spacing:4) {local;Text(status)}.fixedSize(horizontal:false,vertical:true)
                    }
                } else {local}
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .accessibilityIdentifier("accounts.sourceStatus")
                #if FIRST_RUN_TEST
                .background(ButtonProbe(name:"accounts.sourceStatus"))
                #endif
        }
    }

    @ViewBuilder private func localActions(_ r:Reading,_ i:Int,_ ledger:SourceHistory)->some View {
            if r.paused {
                if model.rules.allSuspended != nil {
                    Button(L("前往数据管理","Data Management")){model.ui.settingsTab=PreferencePane.data.rawValue}
                } else if model.rules.pausedSince[r.tool] != nil {
                    TimelineView(.periodic(from:.now,by:5)) {tick in
                        Menu(L("恢复读取","Resume")) {
                            Button(L("从现在开始，跳过暂停期间","Resume Now and Skip the Gap")){Task {await model.changeSource(r.tool,resume:true)}}
                                .disabled(!model.rules.canSkipPause(r.tool,at:tick.date))
                            Button(L("补录暂停期间的用量","Include Usage While Paused")){Task {await model.changeSource(r.tool,resume:true,includeGap:true)}}
                        }.fixedSize()
                    }
                } else {Button(ledger.inactive ? L("开启读取","Start Tracking"):L("恢复读取","Resume")) {Task {await model.changeSource(r.tool,resume:true)}}}
            } else {
                Button(L("重新读取","Rescan")) {model.recount(i)}
                    .help(L("只读取 "+r.tool+" 的本机记录，不查询在线额度","Rescan local "+r.tool+" records without checking quota online"))
                Button(L("暂停读取","Pause")) {Task {await model.pauseSource(i)}}
                    .help(L("暂停本机读取并隐藏用量，保留历史。已连接的在线额度继续更新。","Pause tracking and hide usage while keeping your history. Online quota checks continue."))
            }
            if ledger.canClear {
                Menu {
                    Button(L("清除此工具的本机历史…","Clear Local History…"),role:.destructive) {toClear=r.tool}
                } label:{Image(systemName:"ellipsis.circle")}
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("管理 "+r.tool+" 本机历史","Manage "+r.tool+" history on this Mac"))
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"source.manageHistory"))
                    #endif
            }
    }

    private func detail(_ r:Reading,_ i:Int,_ ledger:SourceHistory) -> some View {
        let hint=sourceHints[i]
        return VStack(alignment:.leading,spacing:10) {
            if i==4 && !ToolDiscovery.shared.antigravityVariants.isEmpty {
                Text(L("已发现 ","Detected ")+ToolDiscovery.shared.antigravityVariants.joined(separator:L("、",", "))).font(.system(size:12)).foregroundStyle(.secondary)
            }
            if let t=SubscriptionTool(rawValue:i) {
                AccountControls(model:model,tool:t)
            } else if i == GuidedTool.legacy.rawValue {
                GuidedControls(model:model,tool:.legacy)
                GeminiQuotaCommand()
                HStack {
                    Button(L("查看 Antigravity","View Antigravity")){model.ui.lastAccountTool=4;otherTools=true}
                    Button(L("查看 Gemini 桌面版","View Gemini Desktop")){model.ui.lastAccountTool=ToolDiscovery.geminiID;otherTools=true}
                }.buttonStyle(.link)
            } else if i == GuidedTool.claude.rawValue {
                ClaudeOptions(enabled:!r.paused && !model.readingBlocked,quota:model.quota,reviewModel:model)
                OptionalLogin(model:model,tool:.claude)
                Divider()
            } else if let service=ProviderQuery.Provider(client:i),let tool=GuidedTool(rawValue:i) {
                ProviderControls(model:model,service:service).id(service)
                OptionalLogin(model:model,tool:tool).id(tool)
                Divider()
            } else {
                if let tool=GuidedTool(rawValue:i) {GuidedControls(model:model,tool:tool)}
                if i == GuidedTool.cline.rawValue {
                    Text(L("自 2027 年 1 月 15 日起，ClinePass 和 Cline 积分停止使用。可改用其他模型服务商，本机历史不受影响。","ClinePass and Cline credits will be discontinued on January 15, 2027. You can switch providers without losing your local history."))
                        .fixedSize(horizontal:false,vertical:true)
                    Link(L("查看 Cline 账户服务变更","See What’s Changing for Cline Accounts"),destination:URL(string:"https://docs.cline.bot/joining-replit")!)
                }
            }
            VStack(alignment:.leading,spacing:3) {
                HStack {
                    Text(L("本机用量","Local usage")).fontWeight(.semibold)
                    if !r.paused && r.events > 0 {
                        Spacer()
                        Text((ledger.hasRules ? L("已应用排除规则 · ","Exclusions applied · "):L("仅按日期筛选 · ","Filtered by date only · "))+model.ui.basis).foregroundStyle(Color.previewDetail)
                    }
                }
                if i == SubscriptionTool.grok.rawValue {
                    Text(L("按编辑器所选模型估价，实际调用的模型可能不同。","Estimates use the model you chose. Grok may use another."))
                        .foregroundStyle(Color.previewDetail)
                        .accessibilityIdentifier("source.grokPricing")
                        #if FIRST_RUN_TEST
                        .background(ButtonProbe(name:"source.grokPricing"))
                        #endif
                }
            }.id("source.usage")
            if r.paused {
                if r.unsupportedHistory {
                    Text(Reading.incompatibleHistoryNotice).foregroundStyle(warningInk)
                } else if ledger.inactive {
                    Text(L("开启后，将从此工具现有的本机记录统计用量。","Start tracking to include existing logs from this tool."))
                } else if model.keptOnPause.contains(r.tool) {
                    Text(L("恢复读取后，将显示能读取且未排除的已保存用量。","Once tracking resumes, Touken shows any saved usage it can read, minus exclusions."))
                } else {
                    Text(L("恢复读取后，将从此工具的本机记录统计用量。","Resume tracking to read this tool’s local records."))
                }
                Text(hint).foregroundStyle(Color.previewDetail)
            } else if r.absent && ledger.saved==0 {
                if i != GuidedTool.legacy.rawValue {
                    Text(L("在 "+r.tool+" 中完成一次对话或任务后，再点「重新读取」。","Finish a conversation or task in "+r.tool+", then click Rescan."))
                }
                Text(hint).foregroundStyle(Color.previewDetail)
            } else {
                if model.waiting.contains(i) {
                    Text(L("更新中，暂时显示上次检查的结果。","Refreshing… Showing the last results for now.")).foregroundStyle(.secondary)
                }
                if let summary=ledger.summary {
                    HStack {
                        Text(summary).monospacedDigit()
                        Spacer()
                        Button(L("查看排除规则","View Exclusions")){model.ui.settingsTab=PreferencePane.data.rawValue}
                            .buttonStyle(.link).fixedSize().accessibilityIdentifier("source.exclusions")
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"source.exclusions"))
                            #endif
                    }
                }
                if r.issues.contains("legacyStore") {
                    Text(L("检测到旧格式历史文件，未导入或改动。请备份并移出 summaries-v1.json，再点「重新读取」。","An older history file was left untouched. Back up summaries-v1.json, move it out of this folder, then click Rescan.")).foregroundStyle(warningInk)
                } else if r.unsupportedHistory {
                    Text(Reading.incompatibleHistoryNotice).foregroundStyle(warningInk)
                } else if r.issues.contains("storage") {
                    Text(L("无法读取或保存本机历史。请检查可用空间和文件权限。","Can’t read or save local history. Check available disk space and file permissions.")).foregroundStyle(warningInk)
                } else if r.issues.contains("inaccessible") {
                    Text(L("暂时无法完整读取。请检查文件是否可用及读取权限。","Couldn’t read all records. Check that the files are available and you have permission to read them.")).foregroundStyle(warningInk)
                }
                SourceTotals(model:model,reading:r,index:i,range:model.periodRange,through:model.snapshot.captured,net:model.ui.net)
                    .equatable()
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"source.totals"))
                    #endif
                if ledger.saved == 0 && r.pendingRows == 0 && !r.partial {Text(L("找到了记录文件，但其中没有可统计的用量。","The log files contain no usable records."))}
                if model.sync.unverified.contains(r.tool) && !r.unsupportedHistory {
                    Text(L("这份历史尚未核实。点「重新读取」确认最新用量。","This history hasn’t been verified yet. Click Rescan to check for new usage.")).foregroundStyle(warningInk)
                } else if let success = model.sync.successful[r.tool] {
                    Text(L("上次检查成功　","Last successful check · ")+time(success)).foregroundStyle(.secondary).monospacedDigit()
                }
                if let recovered = model.sync.recovered[r.tool], !r.unavailable {
                    Text(L("已恢复读取　","Tracking resumed · ")+time(recovered)).foregroundStyle(.secondary)
                }
                if let pending = r.pendingNotice {
                    Text(pending).fontWeight(.semibold).monospacedDigit()
                        .accessibilityIdentifier("history.pending")
                }
                if !r.archiveDiagnostics.isEmpty {
                    DisclosureGroup {
                        VStack(alignment:.leading,spacing:8) {
                            ArchiveReview(reading:r,warningInk:warningInk)
                            warnings(r,ledger)
                        }.padding(.top,6)
                    } label:{
                        let count=r.archiveDiagnostics.count
                        Text(L("查看 \(count.formatted()) 个文件的读取详情","Review \(count.formatted()) file\(count == 1 ? "" : "s")"))
                            .foregroundStyle(warningInk)
                    }.accessibilityIdentifier("source.archiveReview")
                } else if r.missingUsageDetails && ledger.saved==0 && r.uncertain==0 {
                    Text(Reading.missingUsageExplanation)
                        .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                } else if r.uncertain > r.pendingFiles || r.issues.contains("invalid") {
                    DisclosureGroup {
                        VStack(alignment:.leading,spacing:6) {warnings(r,ledger)}.padding(.top,6)
                    } label:{
                        if let span = r.archiveWarnings {
                            Text(L("未计入记录涉及 ","Excluded records span ") + localText(span.lowerBound,"yyyy/M/d") + L(" 至 "," to ") + localText(span.upperBound,"yyyy/M/d")).foregroundStyle(warningInk)
                        } else {
                            Text(L("部分记录未计入，无法确定是否涉及所选日期","Some records were left out. They may fall within the selected dates.")).foregroundStyle(warningInk)
                        }
                    }
                } else {warnings(r,ledger)}
                if r.retainedNotice != nil || r.recoveryNotice != nil {
                    let kept=r.retainedRows > 0 ? L("保留 \(r.retainedRows.formatted()) 条","\(r.retainedRows.formatted()) kept"):nil
                    let recovered=r.recoveredRows > 0 ? L("补录 \(r.recoveredRows.formatted()) 条","\(r.recoveredRows.formatted()) recovered"):nil
                    DisclosureGroup {
                        VStack(alignment:.leading,spacing:8) {history(r,ledger)}.padding(.top,6)
                    } label:{
                        Text(ledger.disclosureTitle+L("　"," · ")+[kept,recovered].compactMap{$0}.joined(separator:" · "))
                    }
                }
                Divider()
                Text(hint).foregroundStyle(Color.previewDetail)
                if r.tool == "Grok Build" && r.events > 0 {
                    Text(L("计入 \(r.events) 条记录，\(r.rows.filter { $0.origin.key != "-" }.count) 条有项目名。","\(r.events) record\(r.events == 1 ? "" : "s") included · \(r.rows.filter { $0.origin.key != "-" }.count) with project names"))
                }
                if r.files>0 {Text(L("本机文件　\(r.files.formatted()) 个","Local files · \(r.files.formatted())")).foregroundStyle(.secondary)}
            }
        }.font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private func history(_ r:Reading,_ ledger:SourceHistory)->some View {
        if let retained = r.retainedNotice {
            VStack(alignment:.leading,spacing:3) {
                Text(retained).fontWeight(.semibold)
                Text(L("\(r.retainedSessions.formatted()) 个会话的原始日志当前不可见。","Original logs unavailable for \(r.retainedSessions.formatted()) session\(r.retainedSessions == 1 ? "" : "s"). ")+ledger.inclusionNote)
                    .foregroundStyle(.secondary)
            }.monospacedDigit().accessibilityElement(children:.combine).accessibilityIdentifier("history.retained")
        }
        if let recovered = r.recoveryNotice {
            VStack(alignment:.leading,spacing:3) {
                Text(recovered).fontWeight(.semibold)
                Text(ledger.inclusionNote + (r.recoveredAt.map {L("最近补录 "," Last recovered ")+time($0)} ?? ""))
                    .foregroundStyle(.secondary)
            }.monospacedDigit().accessibilityElement(children:.combine).accessibilityIdentifier("history.recovered")
        }
    }

    private func warnings(_ r:Reading,_ ledger:SourceHistory)->some View {
        Group {
            if r.issues.contains("retained") && r.retainedRows == 0 {Text(L("找不到原始记录，已保留本机历史。","Original logs unavailable. Touken kept the local history. ")+ledger.inclusionNote)}
            if r.pendingRows > 0 {
                if let first = r.pendingFrom, let last = r.pendingThrough {
                    Text(L("待核实记录范围  ","Pending review · ")+time(first)+L(" 至 "," to ")+time(last))
                }
                Text(L("\(r.pendingFiles) 个归档缺少原会话，暂时无法判断是否重复。找到原会话后会自动检查。","Missing original sessions for \(r.pendingFiles) archive\(r.pendingFiles == 1 ? "" : "s"). Touken will check for duplicates once it finds the originals."))
            }
            if r.recoveryUnverified {Text(L("部分历史记录无法逐条核对，补录用量尚未确认。","Some records couldn’t be verified individually. Recovered usage is still pending review."))}
            if r.archiveDiagnostics.isEmpty && r.uncertain > r.pendingFiles {Text(L("\(r.uncertain-r.pendingFiles) 个归档待核实，暂未计入。","\(r.uncertain-r.pendingFiles) archive\(r.uncertain-r.pendingFiles == 1 ? "" : "s") pending review and excluded for now."))}
            if r.issues.contains("appending") {
                Text(L("日志仍在写入，已保留核实过的记录。","Logs are still being written. Verified records are safe."))
            }
            if !r.unsupportedHistory && !r.issues.contains("legacyStore") && r.issues.contains(where:{!["absent","ancestry","invalid","storage","retained","inaccessible","appending","checking"].contains($0)}) {
                Text(r.issues.contains("capacity") ? L("部分文件或数据库超过安全读取上限。","Some files or databases exceed the safe read limit.") : L("部分记录暂时无法读取。请稍后点「重新读取」。","Some records are unavailable. Try Rescan later."))
            }
            if r.issues.contains("invalid") && !r.archiveDiagnostics.contains(where:{$0.reason == .review}) {
                Text(L("部分记录格式异常，修复源记录后可重新读取。无法核实的日期和用量未作推算。","Some records are malformed. Fix the originals and rescan. Touken leaves out dates and usage it can’t verify."))
            }
            if r.skipped + r.conflicts > 0 {
                Text(L("跳过或冲突的记录共 \(r.skipped + r.conflicts) 项。","Skipped or conflicting records · \(r.skipped + r.conflicts)"))
            }
            if !r.overlapDetails.isEmpty {
                Text(L("同一 UTC 日两处都有用量，缺少共同请求编号。以下记录未计入，可能少计。时间和分项都相同也只能说明可能重复。","Both sources show usage on the same UTC day with no shared request ID. These entries were left out, so the total may be low. Matching times and token counts alone can’t confirm duplicates."))
                ForEach(r.overlapDetails,id:\.dayUTC) { item in
                    let day = item.dayUTC.ISO8601Format(.iso8601.year().month().day())
                    let source = item.source == "tasks" ? L("任务日志","Task logs") : L("数据库","Database")
                    Text(L("\(day) · \(source)  \(item.rows) 条，\(AppLanguage.tokens(item.tokens))。疑似重复 \(item.matched) 条，证据不足 \(item.uncertain) 条。","\(day) · \(source) · \(AppLanguage.count(item.rows.formatted(),"record")) · \(AppLanguage.tokens(item.tokens)) · \(AppLanguage.count(item.matched.formatted(),"possible duplicate")) · \(item.uncertain) unverified"))
                }
            } else if r.overlaps > 0 {
                Text(L("为避免重复，曾略过至少 \(r.overlaps) 条","To avoid double counting, Touken skipped at least \(r.overlaps) record\(r.overlaps == 1 ? "" : "s") ") + (r.tool == "Kilo Code" ? L("同一 UTC 日跨来源记录，可能少计独立任务。","from different sources on the same UTC day. Separate tasks may be missing.") : L("与数据库同一会话的日志。","from logs for sessions already in the database.")))
            }
            if r.incomplete > 0 {Text(L("\(r.incomplete) 条记录缺少部分明细，未拆分的数量归入「其余用量」。","\(r.incomplete) record\(r.incomplete == 1 ? "" : "s") with incomplete details. Unclassified tokens appear under Other Usage."))}
        }.foregroundStyle(warningInk)
    }
}

/// A user-initiated link only. No browser session, login or network request on appearance.
// A missing CLI does not prevent local history or separately authorized
// readings. Keep the optional login secondary and cancellation reachable.
private struct OptionalLogin:View {
    let model:Model
    let tool:GuidedTool
    @State private var expanded=false
    var body:some View {
        let state=model.guided.states[tool]
        if state == .checking || state == .waiting {
            GuidedControls(model:model,tool:tool)
                .onAppear {expanded=true}
        } else {
            DisclosureGroup(L("命令行登录与设置","CLI Sign-In & Setup"),isExpanded:$expanded) {
                GuidedControls(model:model,tool:tool).padding(.top,5)
            }.font(.system(size:12))
        }
    }
}

private struct GeminiQuotaCommand:View {
    private let command="/stats model"
    @State private var copied=false
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            Text(L("如果账户仍支持 Gemini CLI，在已登录的会话中运行以下命令查看各模型的额度。","If you still have access to Gemini CLI, run this command after signing in to check each model’s quota."))
                .fixedSize(horizontal:false,vertical:true)
            HStack(spacing:10) {
                Text(command).monospaced().textSelection(.enabled)
                Button {
                    copyValue(command)
                    copied=true
                } label:{
                    Label(copied ? L("已复制","Copied"):L("复制命令","Copy Command"),systemImage:copied ? "checkmark":"doc.on.doc")
                }.controlSize(.small).buttonStyle(.bordered)
                    .accessibilityLabel(copied ? L("已复制 ","Copied ")+command:L("复制 ","Copy ")+command)
                    .accessibilityHint(L("只复制命令，不会自动运行","Copies the command without running it"))
                    .accessibilityIdentifier("gemini.copyQuotaCommand")
                    .help(L("复制到剪贴板，不会自动运行","Copy to the clipboard without running the command"))
                    .task(id:copied) {
                        guard copied else {return}
                        try? await Task.sleep(for:.seconds(2))
                        if !Task.isCancelled {copied=false}
                    }
                Spacer()
                Link(L("命令说明 ↗","Command Reference ↗"),destination:URL(string:"https://geminicli.com/docs/reference/commands#stats")!)
                    .accessibilityLabel(L("查看 Gemini CLI 命令说明","View the Gemini CLI command reference"))
            }
        }
    }
}

struct GeminiUsageLink:View {
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(L("剩余额度","Remaining quota")).fontWeight(.semibold)
            Text(L("请在官网查看 5 小时和每周剩余额度。Touken 不读取你的 Google 账户，也不会自动打开浏览器。","Check your 5-hour and weekly quotas on the Gemini website. Touken won’t access your Google account or open a browser automatically."))
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
            Link(destination:ToolDiscovery.geminiUsageURL) {
                Label(L("在 Gemini 官网查看额度","Check quota on the Gemini website"),systemImage:"arrow.up.right.square")
            }.accessibilityIdentifier("gemini.officialUsage")
            Text(L("请在官网确认登录账户。Antigravity 显示的额度不能代表 Gemini 桌面版的剩余额度。","Check which account you’re signed in to. Antigravity and Gemini Desktop have separate quotas."))
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
        }.font(.system(size:12)).padding(12).frame(maxWidth:.infinity,alignment:.leading)
         .background(Color.primary.opacity(0.045),in:PreviewContour.row)
    }
}

private struct ArchiveReview:View {
    let reading:Reading
    let warningInk:Color
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(L("仅计入已核实的用量，避免重复统计。编号已匿名处理。","Only verified usage is counted to avoid duplicates. File identifiers are anonymized."))
                .foregroundStyle(.secondary)
            if reading.archiveDiagnostics.contains(where:{$0.span == nil}) {
                Text(L("日期未知的文件可能影响所选时段，无法确定漏计了多少。","Files with unknown dates may affect this period. The amount missing is unknown."))
                    .foregroundStyle(warningInk)
            }
            ForEach(reading.archiveDiagnostics) { item in
                VStack(alignment:.leading,spacing:3) {
                    Text(item.reasonLabel)
                    Text("#"+item.id+" · "+item.dateLabel).monospacedDigit().foregroundStyle(.secondary)
                }.accessibilityElement(children:.combine)
            }
        }
    }
}
