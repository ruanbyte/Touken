import SwiftUI

extension View {
    // Keep Return on the visible Done button. AppKit still needs a separate
    // cancel action when none of the sheet's fields has keyboard focus.
    func dismissOnEscape(enabled:Bool=true, action:@escaping ()->Void) -> some View {
        background {
            if enabled {
                Button(L("关闭","Close"),action:action)
                    .keyboardShortcut(.cancelAction)
                    .hidden().frame(width:0,height:0)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
    }
}

enum SettingsDeparture:Hashable,Identifiable {
    case close, pane(PreferencePane)
    var id:Self {self}
}

extension Model {
    // The status item and the sheet have separate view trees. Both must
    // respect the same lock before changing panes or replacing the sheet.
    var settingsLocked:Bool {settingsBusy || !ui.pendingPhoneRules.isEmpty}
    var settingsBusy:Bool {ui.editingSubscription != nil || ui.managingRates || ui.editingSpending || ui.choosingExportProject || ui.managingPair || ui.teamClient != nil || clearing}

    // Only a deliberate action inside Settings can offer to discard drafts.
    // Notifications and other external routes continue to respect settingsLocked.
    func leaveSettings(_ destination:SettingsDeparture,discardChanges:Bool=false) {
        guard !settingsBusy else {return}
        if case .pane(let pane)=destination,ui.settingsTab==pane.rawValue {return}
        if !ui.pendingPhoneRules.isEmpty && !discardChanges {
            ui.settingsDeparture=destination
            return
        }
        ui.settingsDeparture=nil
        ui.pendingPhoneRules.removeAll()
        switch destination {
        case .close: settings=false
        case .pane(let pane): ui.settingsTab=pane.rawValue
        }
    }

    var needsUpdatePanel:Bool {readingBlocked || !connected}

    // The welcome and recovery screens never present account or tracking settings.
    @MainActor func presentUpdates() {
        guard !settingsLocked else {return}
        if needsUpdatePanel {
            showingUpdatePanel=true
        } else {
            ui.settingsTab=PreferencePane.updates.rawValue
            settings=true
        }
    }
}

extension PreviewUI {
    func resetAppearance() {
        appearance=0
        hue=167
        accentChoice = .standard
        reduce=false
        quotaRings=true
    }
    func resetMenuDisplayAndFavorites() {
        barStyle=4
        followConnectedMenuTools()
    }
}

struct PreferencesView:View {
    @Bindable var model:Model
    var repositoryURL:URL? = SoftwareUpdates.shared.repositoryURL
    private static let githubMark=Bundle.main.url(forResource:"github",withExtension:"svg",subdirectory:"marks")
        .flatMap{NSImage(contentsOf:$0)}
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var selection
    private var ui:PreviewUI {model.ui}
    private var pane:PreferencePane {PreferencePane(rawValue:ui.settingsTab) ?? .general}
    private var pendingChannels:String {
        PhoneChannel.available.filter{ui.pendingPhoneRules.contains($0)}.map(\.title).joined(separator:L("、",", "))
    }
    var body:some View {
        @Bindable var state=model.ui
        HStack(spacing:0) {
            sidebar.disabled(model.settingsBusy)
            detail.frame(width:PreferenceLayout.detail,height:PreferenceLayout.height)
        }
        .font(ToukenType.body)
        .frame(width:PreferenceLayout.width,height:PreferenceLayout.height)
        .background(Color.adaptive(0xf4f5f8,0x1a1c20))
        .preferredColorScheme(ui.scheme)
        .interactiveDismissDisabled(!ui.pendingPhoneRules.isEmpty)
        .dismissOnEscape(enabled:!model.settingsBusy && ui.settingsDeparture==nil) {model.leaveSettings(.close)}
        .alert(item:$state.settingsDeparture) {destination in
            Alert(title:Text(L("放弃未确认的手机提醒更改？","Discard changes to phone alerts?")),
                  message:Text(L("\(pendingChannels) 的提醒规则将保留原设置。","Your current alert rules for \(pendingChannels) will stay in effect.")),
                  primaryButton:.cancel(Text(L("继续编辑","Keep Editing"))),
                  secondaryButton:.destructive(Text(L("放弃更改","Discard Changes"))) {
                      model.leaveSettings(destination,discardChanges:true)
                  })
        }
        .onDisappear {
            ui.pendingPhoneRules.removeAll();ui.settingsDeparture=nil
            ui.editingSubscription=nil;ui.managingRates=false;ui.editingSpending=false;ui.showingSpending=false
        }
    }

    private var sidebar:some View {
        VStack(alignment:.leading,spacing:0) {
            Label(L("设置","Settings"),systemImage:"gearshape")
                .font(ToukenType.section).padding(.leading,11).padding(.top,17).padding(.bottom,19)
            VStack(spacing:3) {
                ForEach(PreferencePane.allCases) { item in
                    let active=item==pane
                    Button {model.leaveSettings(.pane(item))} label:{
                        HStack(spacing:9) {
                            Image(systemName:item.symbol).font(.system(size:15))
                                .foregroundStyle(active ? ui.chartTint:Color.previewDetail)
                                .frame(width:20)
                            Text(item.title).font(.system(size:14,weight:active ? .semibold:.medium))
                            Spacer(minLength:0)
                        }.padding(.horizontal,10).frame(height:36)
                         .background {
                             if active {PreviewSelection().matchedGeometryEffect(id:"pane",in:selection)}
                         }
                    }.buttonStyle(PreviewHover())
                        .accessibilityLabel(item.title).accessibilityAddTraits(active ? .isSelected:[])
                        .preferenceIdentifier("settings.pane.\(item.id)")
                }
            }.animation(ui.motion(reduce),value:pane)
            Spacer()
            HStack(spacing:0) {
                Mark(size:25).padding(.trailing,8)
                VStack(alignment:.leading,spacing:2) {
                    Text(ToukenBrand.name).font(ToukenType.body.weight(.semibold))
                    if let info=Bundle.main.infoDictionary, let label=UpdatePresentation.sidebarIdentity(info) {
                        ViewThatFits(in:.horizontal) {
                            Text(label).fixedSize()
                            Text(info["CFBundleShortVersionString"] as? String ?? label)
                                .lineLimit(1).minimumScaleFactor(0.9)
                        }.help(UpdatePresentation.identity(info))
                            .font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail)
                    }
                }
                if let repositoryURL,let mark=Self.githubMark {
                    Spacer(minLength:4)
                    let title=L("在 GitHub 上查看 Touken","View Touken on GitHub")
                    Link(destination:repositoryURL) {
                        Image(nsImage:mark).renderingMode(.template).resizable().scaledToFit()
                            .frame(width:18,height:18).foregroundStyle(Color.previewDetail)
                            .frame(width:30,height:30).contentShape(Rectangle())
                    }.buttonStyle(PreviewHover(pill:true))
                        .help(title).accessibilityLabel(title)
                        .probedAction("settings.github",flag:"TP_RAIL_UI")
                }
            }.padding(.leading,10).padding(.bottom,15)
        }
        .padding(.horizontal,9).frame(width:PreferenceLayout.sidebar-14)
        .foregroundStyle(Color.previewInk)
        .previewMaterial(sidebar:true)
        .background {PreviewWash().clipShape(PreviewContour.side)}
        .padding(7)
    }

    @ViewBuilder private var detail:some View {
        switch pane {
        case .accounts:
            if model.rules.allSuspended != nil {
                VStack(alignment:.leading,spacing:14) {
                    HStack {
                        Text(pane.title).font(.system(size:20,weight:.bold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(L("前往数据管理","Open Data Management")){ui.settingsTab=PreferencePane.data.rawValue}
                            .buttonStyle(PreviewAction())
                    }
                    VStack(alignment:.leading,spacing:6) {
                        Label(L("已暂停读取用量和查询额度","Usage and quota checks paused"),systemImage:"pause.circle")
                            .font(ToukenType.body.weight(.semibold))
                        Text(L("记录和登录状态已保留。恢复时可选择是否补录暂停期间的用量。","Your records and sign-ins are intact. When you resume, choose whether to include usage from the pause."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                        Divider()
                        PreferenceRow(L("隐藏项目名","Hide project names")) {
                            ProjectPrivacyToggle(model:model).toggleStyle(.switch).controlSize(.small)
                        }
                        Text(model.privacyNotice).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                    }.preferencesGroup(vertical:10)
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            PausedAccountControls(center:model.accounts)
                            ForEach(ProviderAccess.Service.allCases,id:\.self) { service in
                                let state=model.accounts.providers.state(service)
                                if state.connected || state.needsRemoval {
                                    ProviderControls(model:model,service:service)
                                }
                            }
                            ClaudeOptions(enabled:false,quota:false)
                        }
                    }.preferenceScrolling()
                    Divider()
                    HStack {
                        DisconnectAllButton(model:model)
                        Spacer()
                        done
                    }
                }.padding(22)
            } else {Records(model:model)}
        case .subscriptions:
            @Bindable var state=model.ui
            SubscriptionPreferences(model:model,editing:$state.editingSubscription)
        case .data:DataPreferences(model:model)
        case .general,.appearance,.menu,.notifications,.updates:
            VStack(alignment:.leading,spacing:16) {
                Text(pane.title).font(.system(size:20,weight:.bold))
                    .frame(height:30).accessibilityAddTraits(.isHeader)
                if pane == .general {
                    ScrollView { GeneralPreferences(ui:ui,prefs:.shared) }.preferenceScrolling()
                } else if pane == .appearance {
                    ScrollView { AppearancePreferences(ui:ui) }.preferenceScrolling()
                } else if pane == .menu {
                    MenuSettings(model:model)
                } else if pane == .notifications {
                    ScrollView { NotificationPreferences(model:model) }.preferenceScrolling()
                } else {
                    UpdatePreferences(updates:SoftwareUpdates.shared,linkTint:ui.linkTint)
                }
                VStack(spacing:12) {
                    Divider()
                    HStack(spacing:12) {
                        if pane == .appearance {
                            Button(L("恢复外观默认值","Reset Appearance")) {ui.resetAppearance()}
                                .buttonStyle(PreviewAction()).preferenceIdentifier("appearance.reset")
                        } else if pane == .menu {
                            Button(L("重置显示方式和常用工具","Reset Display and Favorites")) {ui.resetMenuDisplayAndFavorites()}
                                .buttonStyle(PreviewAction()).preferenceIdentifier("menu.reset")
                                .help(L("保留悬浮栏与提醒设置。","Keeps floating bar and alert settings."))
                        } else if pane == .notifications && !ui.pendingPhoneRules.isEmpty {
                            Text(L("待确认 · ","Pending changes · ")+pendingChannels)
                                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                        Spacer(minLength:0)
                        done
                    }
                }
            }.padding(22)
        }
    }
    private var done:some View {
        Button(L("完成","Done")){model.leaveSettings(.close)}
            .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true)).preferenceIdentifier("settings.done")
    }
}

// The installed channel can differ from the channel selected for future updates.
enum UpdatePresentation {
    static func sidebarIdentity(_ info:[String:Any])->String? {
        guard let version=(info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) else {return nil}
        return [version,info["TokenPreviewChannel"] as? String].compactMap{$0}.joined(separator:" · ")
    }

    static func identity(_ info:[String:Any])->String {
        let version=info["CFBundleShortVersionString"] as? String
        let build=info["CFBundleVersion"] as? String
        let channel=info["TokenPreviewChannel"] as? String
        let fields=[version.map{L("版本 ","Version ")+$0},build.map{L("构建号 ","Build ")+$0},channel].compactMap{$0}
        return fields.isEmpty ? L("未提供版本信息","Version information unavailable"):fields.joined(separator:" · ")
    }

    static func checkTitle(failed:Bool)->String {
        failed ? L("重试检查","Retry Check") : L("检查更新…","Check for Updates…")
    }

    static func checkStatus(receivedFeed:Bool,lastCheck:Date?)->String {
        guard let date=lastCheck else {
            return receivedFeed
                ? L("已获取更新列表，暂无上次检查时间。","Release list received. Last check time unavailable.")
                : L("尚未检查更新。点按「检查更新」获取版本列表。","No checks yet. Choose Check for Updates to fetch the release list.")
        }
        let stamp=L("上次检查 · ","Last checked · ")+date.formatted(date:.abbreviated,time:.shortened)
        return receivedFeed ? stamp:stamp+L(" · 尚未收到经验证的更新列表。"," · No verified release list received yet.")
    }
}

struct UpdatePanel:View {
    @Bindable var model:Model
    let updates:SoftwareUpdates
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(PreferencePane.updates.title).font(.system(size:20,weight:.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L("完成","Done")) {model.showingUpdatePanel=false}
                    .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
                    .preferenceIdentifier("updates.done")
            }
            UpdatePreferences(updates:updates,linkTint:model.ui.linkTint,compact:true)
        }
        .font(ToukenType.body).padding(16).frame(width:570,height:updates.available ? 410:updates.automatic ? 264:224)
        .background(Color.adaptive(0xf4f5f8,0x1a1c20))
        .preferredColorScheme(model.ui.scheme)
        .dismissOnEscape {model.showingUpdatePanel=false}
    }
}

extension View {
    @MainActor func updatePanel(for model:Model,updates:SoftwareUpdates)->some View {
        @Bindable var source=model
        return sheet(isPresented:$source.showingUpdatePanel) {
            UpdatePanel(model:model,updates:updates)
        }
    }
}

private struct UpdatePreferences:View {
    @Bindable var updates:SoftwareUpdates
    let linkTint:Color
    var compact=false
    private var inset:CGFloat {compact ? 10:14}
    private var locked:Bool {updates.locked}

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:compact ? 10:14) {
                version
                if updates.available {options}
            }.padding(.vertical,1)
        }.preferenceScrolling()
    }

    @ViewBuilder private var options:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L("更新渠道","Update channel")).font(ToukenType.body.weight(.semibold))
                Spacer()
                Picker(L("更新渠道","Update channel"),selection:$updates.channel) {
                    Text(L("正式版 Stable","Stable")).tag(UpdateChannel.stable)
                    Text(L("测试版 Beta","Beta")).tag(UpdateChannel.beta)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .accessibilityIdentifier("updates.channel")
            }
            Text(updates.channel == .beta
                 ? L("同时接收测试版和正式版。测试版可提前体验新功能，也可能不够稳定。","Get beta and stable releases. Try new features early, but expect occasional issues.")
                 : L("只接收正式版。从 Beta 切回时不会降级。","Get stable releases only. Switching back from Beta won’t downgrade Touken."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .fixedSize(horizontal:false,vertical:true)
        }.preferencesGroup(vertical:inset).disabled(locked)
        VStack(alignment:.leading,spacing:compact ? 8:12) {
            option(L("自动检查更新","Automatically check for updates"),isOn:$updates.automatic,id:"updates.automatic")
            Divider()
            option(L("自动下载并安装","Download and install automatically"),isOn:$updates.installsAutomatically,id:"updates.install")
                .disabled(!updates.automatic)
            Text(!updates.automatic ? L("开启自动检查后，可选择在退出时安装更新。","Turn on automatic checks to install updates when you quit.")
                 : updates.installsAutomatically ? L("后台下载更新，退出 Touken 时安装。","Download updates in the background and install them when you quit Touken.")
                 : L("每天检查一次，发现新版本时提醒你。","Check daily and notify me when an update is available."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .fixedSize(horizontal:false,vertical:true)
        }.preferencesGroup(vertical:inset).disabled(locked)
    }

    private func option(_ title:String,isOn:Binding<Bool>,id:String)->some View {
        Toggle(isOn:isOn) {
            Text(title).font(ToukenType.body.weight(.semibold)).frame(maxWidth:.infinity,alignment:.leading)
        }.toggleStyle(.switch).preferenceIdentifier(id)
    }

    private var version:some View {
        VStack(alignment:.leading,spacing:compact ? 8:12) {
            HStack(spacing:12) {
                Mark(size:compact ? 40:48).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(ToukenBrand.name).font(ToukenType.section)
                    Text(UpdatePresentation.identity(Bundle.main.infoDictionary ?? [:]))
                        .font(ToukenType.body).monospacedDigit().foregroundStyle(Color.previewDetail)
                        .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        .accessibilityIdentifier("updates.version")
                }
                Spacer()
                if updates.available {
                    Button {updates.check()} label:{
                        Text(updates.updateVersion != nil ? L("查看更新…","View Update…"):UpdatePresentation.checkTitle(failed:updates.failure != nil))
                            .foregroundStyle(Color.previewInk)
                    }
                        .buttonStyle(PreviewAction()).fixedSize().disabled(!updates.canOpen)
                        .preferenceIdentifier("updates.check")
                }
            }
            Divider()
            HStack {
                status.fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("updates.status")
                if let url=updates.releaseNotesURL {
                    Spacer()
                    Link(L("查看更新日志","What’s New"),destination:url).fixedSize()
                        .foregroundStyle(linkTint).accessibilityIdentifier("updates.notes")
                }
            }.font(ToukenType.detail)
            if !updates.available && updates.automatic {
                HStack(spacing:12) {
                    Text(updates.installsAutomatically
                         ? L("已保留自动检查和安装更新的偏好，仅在支持在线更新的版本中生效。","Touken saved your preference. Automatic checks and installs resume only if you switch to a version with online updates.")
                         : L("已保留自动检查更新的偏好，仅在支持在线更新的版本中生效。","Touken saved your preference. Automatic checks resume only if you switch to a version with online updates."))
                        .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button(L("撤销授权","Revoke Permission")) {updates.automatic=false}
                        .buttonStyle(PreviewAction()).fixedSize().disabled(locked)
                        .accessibilityLabel(L("撤销自动更新授权","Revoke permission for automatic updates"))
                        .preferenceIdentifier("updates.clearAutomatic")
                }
            }
        }.preferencesGroup(vertical:inset)
    }

    @ViewBuilder private var status:some View {
        if updates.waiting {
            Text(L("正在等待重启。请完成当前操作并关闭其他对话框。","Waiting to restart. Finish your work and close any open dialogs."))
        } else if let queued=updates.queuedVersion {
            Text(L("已下载 \(queued)，将在退出 Touken 时安装。","Version \(queued) is ready. It will install when you quit Touken."))
        } else if let version=updates.offeredVersion {
            Text(L("新版本 \(version) 可用。","Version \(version) is available."))
        } else if updates.busy {
            HStack {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(L("正在处理更新…","Processing update…"))
            }
        } else if let failure=updates.failure {
            Label(failure,systemImage:"exclamationmark.triangle").font(ToukenType.body)
        } else if !updates.available {
            Text(L("此版本尚未开放在线更新，手动和自动检查均已停用。","Online updates aren’t available in this build. Manual and automatic checks are off."))
                .foregroundStyle(Color.previewDetail)
        } else if let result=updates.checkResult {
            Text(result)
        } else {
            Text(UpdatePresentation.checkStatus(receivedFeed:updates.receivedFeed,lastCheck:updates.lastCheck))
                .monospacedDigit().foregroundStyle(Color.previewDetail)
        }
    }
}
