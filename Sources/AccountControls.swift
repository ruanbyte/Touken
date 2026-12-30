import SwiftUI
import AppKit

struct AccountLoginButton:View {
    let center:AccountCenter
    let tool:SubscriptionTool
    private func title(_ state:OnlineState) -> String {
        if state.signingIn {return L("停止等待","Stop Waiting")}
        if state.error == .regionRestricted {return L("重新授权 Google","Reauthorize Google")}
        if state.grokQueryExpired {return L("重新登录 Grok","Sign In Again")}
        if tool == .codex {
            return state.loginMessage == nil ? L("使用 ChatGPT 登录 Codex","Sign In to Codex with ChatGPT"):L("使用 ChatGPT 重新登录 Codex","Sign In to Codex Again with ChatGPT")
        }
        let name=tool.isGoogle ? tool.title:tool == .grok ? "Grok":"GitHub"
        return (state.loginMessage == nil ? L("登录 ","Sign In to "):L("重试登录 ","Retry Sign-In to "))+name
    }
    var body:some View {
        let state=center.state(tool)
        let label=title(state)
        Button {
            if state.signingIn {center.cancelLogin(tool)}
            else {center.beginLogin(tool)}
        } label:{
            if tool == .codex && !state.signingIn {
                ViewThatFits(in:.horizontal) {
                    Text(label).fixedSize()
                    Text(state.loginMessage == nil ? L("用 ChatGPT 登录","Sign In with ChatGPT"):L("用 ChatGPT 重试","Retry with ChatGPT"))
                }
            } else {Text(label)}
        }.disabled(state.busy)
         .accessibilityLabel(label)
         .menuActionIdentifier("login."+tool.executable)
        #if FIRST_RUN_TEST
        .background(ButtonProbe(name:"login."+tool.executable))
        #endif
         .help(state.signingIn ? L("停止等待浏览器授权","Stop waiting for browser authorization"):tool == .codex ? L("在浏览器中登录 ChatGPT。Codex 会切换到该账户。","Sign in to ChatGPT in your browser. Codex will switch to that account."):L("打开官方登录页面。","Open the official sign-in page."))
    }
}

// Both entry points review the exact same captured offers. A new installation
// or a changed executable cannot inherit consent from this popover.
struct QuotaConfirmation:View {
    let model:Model
    let offers:[AccountOffer]
    let close:()->Void
    @State private var choices=SetupChoices()
    var body:some View {
        let selected=choices.selected(offers)
        VStack(alignment:.leading,spacing:12) {
            Text(L("联网查询剩余额度","Check quotas online")).font(.headline)
            Text(L("勾选要查询的工具。使用本机已有的登录信息，不会自动打开登录页。","Choose tools to check. Touken uses your current accounts without opening a browser. ")+model.refreshPolicy.onlineLabel+L("，可在「工具与账户」中停止查询。",". You can stop checks in Tools & Accounts."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            ForEach(offers) { offer in
                Toggle(isOn:Binding(get:{selected.contains(offer)},
                                    set:{choices.set(offer,enabled:$0,in:offers)})) {
                    Text(offer.tool.disclosure).fixedSize(horizontal:false,vertical:true)
                }.toggleStyle(.checkbox)
                    .accessibilityIdentifier("quota.offer."+offer.tool.executable)
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"quota.offer."+offer.tool.executable))
                    #endif
            }
            HStack {
                Spacer()
                Button(L("取消","Cancel"),action:close).keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
                Button(L("开启查询","Enable Checks")) {
                    close()
                    model.accounts.connectAvailable(selected)
                }.buttonStyle(PreviewAction(primary:true)).keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || model.accounts.requestsPaused)
                    .accessibilityIdentifier("quota.enable")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"quota.enable"))
                    #endif
            }
        }.padding(16).frame(width:370)
    }
}

extension OnlineState {
    var refreshTitle:String {
        if accountChanged {return L("检查原账户","Check Original Account")}
        if grokQueryExpired {return L("恢复额度","Restore Quota")}
        if needsLogin || grokLoginUnsupported {return L("检查登录状态","Check Sign-In")}
        return L("更新额度","Refresh Quota")
    }
    func guidance(for tool:SubscriptionTool)->String? {
        guard let problem=error else {return nil}
        if grokMigration {
            return L("Grok 2.x 使用独立登录。连接后将改用当前 Grok 账号查询额度。","Grok 2.x uses a separate sign-in. Connecting replaces your previous quota link with the current Grok account.")
        }
        switch problem {
        case .regionRestricted:return L("请查看 Google 账户所属的国家或地区。若已在终端登录，点「检查登录状态」。","Check your Google account’s country or region. If you’ve signed in through Terminal, click Check Sign-In.")
        case .grokShell:
            return L("当前模式不支持外部查询。请在 Grok 中输入 /usage 查看额度。","This mode can’t report quota to other apps. Run /usage inside Grok to check it.")
        case .unsupportedCLI where tool == .grok:
            return L("当前 Grok 无法返回额度。请更新 Grok CLI 后再检查，或在官网查看。","This Grok CLI can’t report quota. Update Grok and check again, or view usage online.")
        case .signedOut where tool == .grok:
            return L("登录 Grok 后会自动更新额度。已在终端登录？点「检查登录状态」。","Sign in to Grok to refresh your quota. Already signed in through Terminal? Click Check Sign-In.")
        case .unsupportedCLI,.missingWindowDuration:
            let name=tool.isGoogle ? L("Google 的 agy 命令行工具","Google’s agy CLI"):tool.title+" CLI"
            return L("请检查 "+name+" 和 Touken 是否有更新，再点「"+refreshTitle+"」。",
                     "Check for updates to "+name+" and Touken, then click "+refreshTitle+".")
        case .signedOut where tool.isGoogle:return L("首次登录需要 Google 授权。已有登录时，点「检查登录状态」即可，无需打开浏览器。","Authorize with Google the first time you sign in. If you’re already signed in, click Check Sign-In without opening a browser.")
        case .expired where tool == .grok:
            return L("先用官方 Grok CLI 续期。若未恢复，再重新登录。","Try renewing access with the Grok CLI. If that fails, sign in again.")
        case .grokRenewalFailed:
            return L("请检查网络后重试。仍未恢复时，可重新登录 Grok。","Check your connection and try again. If that fails, sign in to Grok again.")
        case .unavailable where tool == .grok:
            return L("暂时无法连接 Grok。请检查网络后重试。","Can’t reach Grok right now. Check your connection and try again.")
        case .expired,.signedOut,.noPlan:
            if tool == .codex {return L("请在浏览器中登录订阅所用的 ChatGPT 账户。Codex 会切换到该账户并更新额度。","In your browser, sign in to the ChatGPT account with your subscription. Codex will switch to that account and refresh your quota.")}
            return L("请在浏览器中登录订阅账户。登录后，","In your browser, sign in to the account with your subscription. ")+tool.title+L(" 会切换到这个账户，额度会自动更新。"," will switch to that account and refresh your quota.")
        case .changedAccount: return L("已暂停自动查询。切回原账户后点「检查原账户」。要改用新账户，请先停止查询，再重新开启。","Automatic checks paused. Switch back and click Check Original Account. To use the new account, stop checks and enable them again.")
        case .unsafeCLI where tool == .grok:
            return L("请选择有官方签名的 Grok 程序。启动脚本无法确认登录版本。","Select the officially signed Grok executable. Touken can’t verify the sign-in version through a wrapper script.")
        case .unsafeCLI:return L("无法确认程序来源或访问权限。已停止查询，请检查程序后重新连接。","Touken stopped checking because it couldn’t verify this tool’s source or permissions. Review the executable before reconnecting.")
        case .missingCLI:return L("安装或更新 \(tool.executable) 后，请点「重新检测」。","Install or update \(tool.executable), then click Detect Again.")
        case .offline:return L("检查网络连接后，点「更新额度」重试。","Check your connection and click Refresh Quota to try again.")
        case .noQuota where tool == .copilot:return L("此账户可能没有用量上限，或当前 Copilot CLI 没有提供剩余额度。","Your account may have unlimited usage, or Copilot CLI may not report the remaining quota.")
        case .unavailable where !tool.isGoogle:return L("请检查网络并更新命令行工具。若通过 npm 安装，请确认 Node.js 可用。","Check your connection and update the CLI. If you used npm to install it, make sure Node.js is available.")
        case .denied: return L("请检查命令行工具的登录状态和文件读取权限，然后重试。","Check your CLI sign-in and file permissions, then try again.")
        default:return nil
        }
    }

    func hiddenQuotaNotice(at now:Date)->String {
        if grokQueryExpired {return L("额度已隐藏。恢复后可开启显示。","Quota is hidden. You can show it after restoring access.")}
        if error == .expired || error == .signedOut || error == .noPlan {
            return L("额度已隐藏。需登录订阅账户才能获取读数。","Quota is hidden. Sign in to your subscription account to get a reading.")
        }
        if !validWindows(now).isEmpty {
            return L("额度已隐藏。打开「显示剩余额度」即可查看当前读数。","Quota is hidden. Turn on Show remaining quota to see the current reading.")
        }
        return L("额度已隐藏，当前没有可显示的读数。","Quota is hidden. No current reading is available.")
    }

    /// Local history is never proof of a login. Keep a grant separate from a verified reply.
    func settingsStatus(for tool:SubscriptionTool,at now:Date)->String {
        if signingIn || busy || rejectedSelection {return status(now)}
        if !enabled && optedOut {return L("已停止查询","Checks stopped")}
        if error == .missingCLI || (path == nil && !enabled && error == nil) {
            return L("未找到 \(tool.title) 命令行工具","\(tool.title) CLI not found")
        }
        if error != nil {return status(now)}
        if grokCheckPending {return status(now)}
        guard enabled else {return L("待设置","Not set up")}
        guard let reply=activeReply(at:now) else {return L("等待查询","Awaiting check")}
        if reply.windows.isEmpty {return L("账户未提供额度","No quota reported")}
        if validWindows(now).isEmpty {return L("额度读数已过期","Quota reading expired")}
        return verifiedAccount ? L("已连接","Connected"):L("账户未核实","Account unverified")
    }
}

extension RefreshPolicy {
    var resumeHint:String {
        let action=self == .manual
            ? L("恢复后，点「查找新工具」连接新安装的客户端。","After resuming, click Find Tools to connect newly installed apps.")
            : L("恢复后会自动连接新发现的官方客户端。","After you resume, Touken will automatically connect newly detected official apps.")
        return action+L("关闭自动连接不会停止已有的查询。"," Turning off auto-connect keeps existing connections.")
    }
}

// While requests are suspended, only expose actions that reduce authorization.
struct PausedAccountControls:View {
    let center:AccountCenter
    var body:some View {
        let enabled=SubscriptionTool.allCases.filter{center.state($0).enabled}
        VStack(alignment:.leading,spacing:10) {
            if !enabled.isEmpty {
                Text(L("恢复后仍允许查询额度的工具","Tools allowed to check quotas after resuming"))
                    .font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(enabled,id:\.self) {tool in
                    HStack {
                        Text(tool.title)
                        Spacer()
                        Button(L("恢复后不再查询","Keep Checks Off")){center.disconnect(tool)}
                            .accessibilityLabel(L("恢复后不再查询 "+tool.title,"Keep checks off for "+tool.title+" after resuming"))
                            .help(L("保留登录和本机用量设置，停止查询此工具的在线额度。","Stop online quota checks for this tool. Your sign-in and local tracking settings stay intact."))
                            .accessibilityIdentifier("account.stop."+tool.executable)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.stop."+tool.executable))
                            #endif
                    }
                }
            }
            if center.automaticConnections {
                Text(center.refreshPolicy.resumeHint)
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                Button(L("关闭自动连接","Turn Off Auto-Connect")){center.setAutomaticConnections(false)}
                    .accessibilityIdentifier("account.autoOff")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"account.autoOff"))
                    #endif
            } else {
                Text(L("自动连接已关闭","Auto-connect is off")).foregroundStyle(Color.previewDetail)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct AccountControls:View {
    @State private var advanced=false
    @State private var review:URL?
    let model:Model
    let tool:SubscriptionTool
    private var center:AccountCenter {model.accounts}
    // Only the explicit verification alert needs the resolved path in privacy mode.
    var cliDisplayPath:String {
        guard !model.privacy,let path=center.state(tool).path else {return tool.executable}
        return path.path
    }
    private func selectCLI() {
        let panel=NSOpenPanel()
        panel.title=L("选择可信的 ","Choose a trusted ")+tool.executable+L(" 命令行程序"," executable")
        panel.prompt=L("选择","Choose")
        panel.canChooseDirectories=false
        panel.allowsMultipleSelection=false
        panel.resolvesAliases=false
        panel.showsHiddenFiles=true
        panel.directoryURL=center.state(tool).path?.deletingLastPathComponent()
        panel.begin { result in
            if result == .OK,let url=panel.url {center.choose(tool,url:url)}
        }
    }
    var body:some View {
        TimelineView(.periodic(from:.now,by:1)) { _ in
            let now=MenuController.shared.clock()
            let s=center.state(tool)
            VStack(alignment:.leading,spacing:8) {
                HStack(alignment:.firstTextBaseline) {
                    Text(L("在线额度","Online quota")).font(ToukenType.action).fixedSize()
                    if !model.privacy,model.quota,let plan=s.activeReply(at:now)?.plan {
                        Text(plan).lineLimit(1).truncationMode(.middle).help(plan)
                        #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.plan."+tool.executable))
                        #endif
                    }
                    Spacer(minLength:3)
                    Text(center.requestsPaused ? L("已暂停查询","Checks paused"):s.settingsStatus(for:tool,at:now))
                        .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                        .layoutPriority(1)
                }
                if s.rejectedSelection {
                    Text(L("所选文件不可用，原设置未变。请选择可信的 ","That file couldn’t be used. Your settings haven’t changed. Choose a trusted copy of ")+tool.executable+L("，或重新检测。"," or click Detect Again."))
                    HStack {
                        Button(L("重新选择…","Choose Again…"),action:selectCLI)
                        Button(L("重新检测","Detect Again")){center.choose(tool,url:nil)}
                    }
                } else if center.requestsPaused {
                    Button(L("前往数据管理","Open Data Management")){model.ui.settingsTab=PreferencePane.data.rawValue}
                } else if s.signingIn {
                    Text(L("请在浏览器中完成登录。额度会自动更新。","Finish signing in through your browser. Your quota will refresh automatically.")).foregroundStyle(.secondary)
                } else if let note=s.loginMessage,s.offersSignIn,!s.busy {
                    Text(note)
                } else if s.accountChanged && s.identity == nil {
                    Text(L("无法确认原账户。请先停止查询，确认工具中的账户后再重新开启。","Touken couldn’t verify the original account. Stop checks, confirm the account in the tool, then enable checks again."))
                } else if s.enabled || s.path != nil,let help=s.guidance(for:tool) {
                    Text(help).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
                if s.enabled && !center.requestsPaused {
                    if s.error == .missingCLI || s.error == .unsafeCLI {
                        if let replacement=s.replacement {
                            Button(L("确认程序并重连…","Verify & Reconnect…")){review=replacement.resolvingSymlinksInPath()}
                        } else {
                            HStack {
                                Button(L("重新检测","Detect Again")){center.discover()}
                                Link(L("查看安装说明","Installation Guide"),destination:URL(string:tool.guide)!)
                            }
                        }
                    }
                    if s.grokLoginUnsupported || (tool == .grok && s.loginMessage != nil && !s.signingIn) {
                        Link(L("查看 Grok 官方用量","View Usage on Grok"),destination:URL(string:"https://grok.com/dashboard/usage")!)
                            .accessibilityIdentifier("account.grokUsage")
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.grokUsage"))
                            #endif
                    }
                    if s.offersSignIn && !s.grokQueryExpired {
                        if tool.isGoogle && s.error == .regionRestricted {
                            Link(L("查看 Google 地区资格说明","Google Region Requirements"),destination:URL(string:"https://antigravity.google/docs/faq/")!)
                            Link(L("查看 Google 账户所属地区","Check Your Google Account Region"),destination:URL(string:"https://policies.google.com/terms")!)
                            AccountLoginButton(center:center,tool:tool)
                        } else {
                            AccountLoginButton(center:center,tool:tool).buttonStyle(.borderedProminent)
                        }
                    }
                    let windows=model.quotaDetails(at:now,tool:tool)
                    if !model.quota {
                        Text(s.hiddenQuotaNotice(at:now)).foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                            .accessibilityIdentifier("account.hiddenQuota."+tool.executable)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.hiddenQuota."+tool.executable))
                            #endif
                    } else if !windows.isEmpty {
                        if !s.verifiedAccount {
                            Text(L("官方客户端未提供账户标识。以下额度仅供查看，不参与最低值比较、提醒或估算。","The official app didn’t report an account ID. This reading won’t count toward the lowest quota, alerts, or estimates."))
                                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        ForEach(QuotaEntry.ordered(windows)) {entry in
                            QuotaRow(entry:entry,now:now,ui:model.ui)
                        }
                    }
                    if let checked=s.checked {
                        Text(L("上次查询 ","Last checked ")+localText(checked,"M/d HH:mm")+(s.reply == nil ? "":" · "+model.quotaSource(tool.id)))
                            .foregroundStyle(Color.previewDetail).monospacedDigit()
                    }
                    if model.quota && s.menuReadingExpired(at:now) {
                        Text(L("读数已失效。可点「更新额度」重新查询。","This reading has expired. Click Refresh Quota to check again."))
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    HStack {
                        if s.grokMigration {
                            Button(L("连接 Grok 2.x","Connect Grok 2.x")){center.connectUnifiedGrok()}
                                .buttonStyle(.borderedProminent).disabled(s.busy || s.signingIn || s.accountChanged)
                                .accessibilityIdentifier("account.connectGrok2")
                                #if FIRST_RUN_TEST
                                .background(ButtonProbe(name:"account.connectGrok2"))
                                #endif
                        } else if s.grokQueryExpired && s.offersSignIn {
                            Button(s.refreshTitle){center.restoreGrokQuota()}
                                .buttonStyle(.borderedProminent)
                                .help(L("使用官方 Grok CLI 查询模型列表并尝试续期，不会打开登录页。","Ask the official Grok CLI to list models to renew access without opening a browser."))
                                .disabled(s.busy || s.signingIn)
                                .accessibilityIdentifier("account.refresh.grok")
                                #if FIRST_RUN_TEST
                                .background(ButtonProbe(name:"account.refresh.grok"))
                                #endif
                            AccountLoginButton(center:center,tool:tool)
                        } else if (!s.accountChanged || s.identity != nil) && s.error != .missingCLI && s.error != .unsafeCLI {
                            Button(s.refreshTitle){center.refresh(tool,checkOriginal:true)}
                                .help(tool.isGoogle ? L("使用本机 agy 检查并读取额度，不会打开浏览器。","Check quota with the local agy CLI without opening your browser."):L("立即检查最新额度。","Check the latest quota now."))
                                .disabled(s.busy || s.signingIn || (s.retry ?? .distantPast)>now)
                                .accessibilityIdentifier("account.refresh."+tool.executable)
                                #if FIRST_RUN_TEST
                                .background(ButtonProbe(name:"account.refresh."+tool.executable))
                                #endif
                        }
                        Button(L("停止查询","Stop Checking")){center.disconnect(tool)}
                            .help(L("停止查询 "+tool.title+" 的在线额度，保留工具登录和本机用量设置","Stop checking quota online for "+tool.title+". Stay signed in and keep your local tracking settings."))
                            .accessibilityHint(L("保留工具登录和本机用量设置","Keeps your sign-in and local tracking settings"))
                            .accessibilityIdentifier("account.stop."+tool.executable)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.stop."+tool.executable))
                            #endif
                        Spacer()
                        if let retry=s.retry,retry>now {
                            Text(L(localText(retry,"HH:mm:ss")+" 后可重试","Retry after "+localText(retry,"HH:mm:ss"))).foregroundStyle(Color.previewDetail).monospacedDigit()
                        } else if s.automatic && !s.grokQueryExpired && !s.grokLoginUnsupported && s.error != .rateLimited {
                            Text(s.schedule(model.refreshPolicy,at:now)).foregroundStyle(Color.previewDetail).monospacedDigit()
                        }
                    }
                } else if s.enabled {
                    Button(L("停止查询","Stop Checking")){center.disconnect(tool)}
                        .help(L("恢复读取后也不再查询此工具。保留工具登录和本机用量设置。","Keep checks off for this tool after resuming. Your sign-in and local tracking settings stay intact."))
                } else if s.path == nil && !s.rejectedSelection {
                    Text(tool == .antigravity ? L("请安装 Google 官方 agy 1.5.22 或更新版本。","Install Google’s agy CLI version 1.5.22 or later."):L("查询额度需要 ","To check your quota, install the ")+tool.executable+L(" 命令行工具。安装后点「重新检测」。"," CLI, then click Detect Again.")).foregroundStyle(Color.previewDetail)
                    HStack {
                        Button(L("重新检测","Detect Again")){center.choose(tool,url:nil)}
                            .accessibilityIdentifier("account.detect."+tool.executable)
                            #if FIRST_RUN_TEST
                            .background(ButtonProbe(name:"account.detect."+tool.executable))
                            #endif
                        Link(L("查看安装说明","Installation Guide"),destination:URL(string:tool.guide)!)
                    }
                } else if s.path != nil {
                    Text(tool.disclosure+L(""," ")+model.refreshPolicy.onlineLabel+L("。","."))
                        .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
                    HStack {
                        Button(L("开启在线查询","Enable Quota Checks")){
                            if s.requiresReview {review=s.path?.resolvingSymlinksInPath()}
                            else {center.connect(tool)}
                        }
                            .buttonStyle(.borderedProminent).disabled(center.requestsPaused || s.path == nil || (s.error == .unsafeCLI && !s.rejectedSelection))
                        if tool == .codex {
                            Text(L("仅显示官方查询结果，不使用本机会话中的额度。","Only the official response counts. Touken ignores quota data in local logs."))
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
                if center.automaticClients.contains(tool) && !s.enabled && !s.manual {
                    Toggle(L("发现可信的官方客户端时自动连接","Connect automatically when Touken finds a trusted official app"),isOn:Binding(
                        get:{!s.optedOut},set:{center.setAutoDiscovery(tool,enabled:$0)}
                    )).toggleStyle(.checkbox).disabled(center.requestsPaused)
                }
                if tool == .antigravity && s.error != .regionRestricted {
                    if s.reply != nil {
                        Text(L("这里显示的是 Antigravity 中的 Gemini 模型额度。桌面版额度请在 Gemini 官网查看。","These Gemini quotas apply to Antigravity. For the desktop app, check the Gemini website.")).foregroundStyle(.secondary)
                    }
                    Link(L("查看 Google 的额度与 CLI 说明","Google’s Quota and CLI Guide"),destination:URL(string:"https://antigravity.google/docs/cli/commands/usage/")!)
                }
                DisclosureGroup(L("命令行工具","Command-Line Tool"),isExpanded:$advanced) {
                    if tool == .grok {
                        Text(tool.disclosure)
                            .fixedSize(horizontal:false,vertical:true)
                    } else if tool == .antigravity {
                        Text(L("使用 Google 的 agy 命令行工具查询额度。","Touken uses Google’s agy CLI to check your quota."))
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    HStack(spacing:7) {
                        let location=cliDisplayPath
                        Text(s.manual ? L("已指定","Custom"):L("自动检测","Automatic")).foregroundStyle(.secondary)
                        Text(verbatim:(location as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).help(location)
                        Spacer(minLength:0)
                        if !s.enabled {
                            Button(L("选择程序…","Choose…"),action:selectCLI)
                            if s.path != nil {
                                Button(s.manual ? L("恢复自动","Use Default"):L("重新检测","Detect Again")){center.choose(tool,url:nil)}
                            }
                        }
                    }
                }.foregroundStyle(Color.previewDetail)
            }.controlSize(.small).font(ToukenType.detail).padding(12)
             .background(Color.primary.opacity(0.045),in:PreviewContour.row)
             .alert(L("确认命令行程序来源","Verify the command-line tool"),isPresented:Binding(get:{review != nil},set:{if !$0 {review=nil}}),presenting:review) {target in
                 Button(L("取消","Cancel"),role:.cancel){}
                 Button(L("确认并连接","Verify & Connect")) {
                     if s.enabled {center.repair(tool,confirmed:target)}
                     else if s.path?.resolvingSymlinksInPath()==target {center.connect(tool,confirmed:target)}
                 }
             } message:{target in
                 Text(tool.disclosure+L("\n仅在确认这是你安装的程序后继续。\n","\nContinue only if you installed this tool.\n")+target.path)
             }
        }
    }
}

extension SubscriptionTool {
    var disclosure:String {
        switch self {
        case .codex:return L("Codex 通过本机命令行工具向 OpenAI 查询订阅额度。","Codex CLI checks your subscription quota with OpenAI.")
        case .grok:return L("Grok 2.x 通过官方 CLI 查询账号和额度并续期。1.x 使用 auth.json 查询 xAI，可通过模型列表续期。Touken 不保存凭据，不自动打开登录页。","Grok 2.x handles account checks, quota and renewal through its CLI. Version 1 uses auth.json and may list models to renew access. Touken never saves credentials or opens sign-in automatically.")
        case .antigravity:return L("Antigravity 通过本机工具向 Google 查询各模型组的额度，不含 Gemini 桌面版。","Antigravity CLI checks quota by model group with Google. Gemini Desktop is separate.")
        case .copilot:return L("Copilot 通过本机命令行工具向 GitHub 查询额度，仅显示有用量上限的项目。","Copilot CLI checks your quota with GitHub for features with usage limits.")
        }
    }
    var guide:String {
        switch self {
        case .codex:return "https://developers.openai.com/codex/cli/"
        case .grok:return "https://docs.grok.com/build/overview"
        case .antigravity:return "https://antigravity.google/docs/cli/"
        case .copilot:return "https://docs.github.com/en/copilot/how-tos/copilot-cli/install-copilot-cli"
        }
    }
}

extension GuidedTool {
    var quotaNote:String {
        switch self {
        case .claude:return L("额度来自官方状态栏","Quota from the official status line")
        case .legacy:return L("额度请在原工具中查看","Check quota in the app")
        case .openCode,.kilo:return L("不改变上方授权","Keeps your authorization above")
        case .cline:return L("额度请在服务商处查看","Check quota with your provider")
        }
    }
    var guide:String {
        switch self {
        case .claude:return "https://code.claude.com/docs/en/quickstart"
        case .legacy:return "https://developers.google.com/gemini-code-assist/docs/deprecations/code-assist-individuals"
        case .openCode:return "https://opencode.ai/docs/"
        case .cline:return "https://docs.cline.bot/cline-cli/overview"
        case .kilo:return "https://kilo.ai/docs/getting-started/setup-authentication"
        }
    }
    var tip:String {
        switch self {
        case .claude:return L("读取已有记录无需登录。登录前会先检查 Claude 的登录状态。","No sign-in needed for existing records. Touken checks your Claude sign-in first.")
        case .legacy:return L("读取历史无需登录。如需切换账户，请在 Gemini CLI 中输入 /auth。","No sign-in needed for existing records. Enter /auth in Gemini CLI to switch accounts.")
        case .openCode:return L("在终端选择模型服务商，再按提示授权。","Choose a model provider in Terminal and follow the prompts to authorize it.")
        case .cline:return L("在终端选择「Bring your own provider」，按提示配置模型服务商。","In Terminal, choose “Bring your own provider” and follow the setup prompts.")
        case .kilo:return L("请在 Kilo 中确认登录状态。第三方模型服务商需在 Kilo 内配置。","Check your sign-in and set up third-party model providers in Kilo.")
        }
    }
    func terminalStatus(_ state:GuidedSignIn.State)->String {
        guard self == .cline || self == .legacy else {return state.label}
        switch state {
        case .waiting:return self == .cline ? L("请在终端中配置模型服务商。","Set up a model provider in Terminal."):L("请在 Gemini CLI 中操作，完成后退出。","Complete the steps in Gemini CLI, then quit the CLI.")
        case .finished:return L("终端操作已结束。","Terminal session ended.")
        case .failed:return L("操作未完成。请检查终端提示或重新检测工具。","Setup didn’t finish. Check Terminal for instructions or click Find Tools.")
        case .timeout:return L("等待超时。请查看终端中的操作结果。","Timed out. Check Terminal for the result.")
        case .cancelled:return L("已停止等待。重试前，请先结束终端里的操作。","Touken stopped waiting. Finish the current task in Terminal before trying again.")
        default:return state.label
        }
    }
}
struct GuidedControls:View {
    let model:Model
    let tool:GuidedTool
    @State private var pending:URL?
    @State private var checkOnly=false
    @State private var rejected=false
    private func choose() {
        let panel=NSOpenPanel()
        panel.title=L("选择可信的 ","Choose a trusted ")+tool.names.joined(separator:L(" 或 "," or "))+L(" 程序"," executable")
        panel.prompt=L("选择","Choose")
        panel.canChooseDirectories=false
        panel.allowsMultipleSelection=false
        panel.resolvesAliases=false
        panel.showsHiddenFiles=true
        panel.begin { result in
            guard result == .OK,let url=panel.url else {return}
            rejected = !ToolDiscovery.shared.select(tool,cli:url)
            if !rejected {model.guided.stopIfIdle(tool)}
        }
    }
    var body:some View {
        let id=tool.rawValue
        let found=ToolDiscovery.shared.contains(id)
        let path=ToolDiscovery.shared.guidedPaths[tool]
        let state=model.guided.displayedState(tool,cli:path)
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(tool == .cline ? L("模型服务商（可选）","Model provider (optional)"):L("工具登录（可选）","Sign-in (optional)")).fontWeight(.semibold)
                Spacer()
                if state == .waiting || state == .checking {
                    Button(L("停止等待","Stop Waiting")){model.guided.cancel(tool)}
                        .accessibilityIdentifier("connect.stop."+tool.names[0])
                } else {
                    Text(tool.quotaNote).foregroundStyle(.secondary)
                }
            }
            if let state {
                if state == .verified,let at=model.guided.verifiedAt[tool] {
                    Text(L("已登录 · 检查于 ","Signed in · Checked ")+localText(at,"M/d HH:mm")).fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(tool.terminalStatus(state)).fixedSize(horizontal:false,vertical:true)
                }
            }
            if state == .waiting || state == .checking {
                if state == .waiting {Text(L("停止等待不会终止终端里的操作。","If you stop waiting, the command will keep running in Terminal.")).foregroundStyle(.secondary)}
            } else if let path {
                if state != .verified {Text(tool.tip).fixedSize(horizontal:false,vertical:true)}
                HStack {
                    if state != .verified {
                        Button(tool == .legacy ? L("打开旧版 CLI","Open Legacy CLI"):tool == .cline ? L("在终端配置服务商","Set Up Provider in Terminal"):state == .cancelled || state == .failed ? L("重试登录","Retry Sign-In"):L("在终端登录","Sign In via Terminal")) {
                            checkOnly=false;pending=path.resolvingSymlinksInPath()
                        }.buttonStyle(.bordered).accessibilityIdentifier("connect.guided."+tool.names[0])
                    }
                    if tool.statusArguments != nil {
                        Button(state == .verified ? L("重新检查登录","Recheck Sign-In"):L("检查登录状态","Check Sign-In")) {
                            checkOnly=true;pending=path.resolvingSymlinksInPath()
                        }.accessibilityIdentifier("check.guided."+tool.names[0])
                    }
                }
                .alert(checkOnly ? L("检查 ","Check ")+clients[id]+L(" 的登录状态？"," sign-in?"):L("在终端中打开 ","Open ")+clients[id]+L("？","?"),isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),presenting:pending) {url in
                    Button(L("取消","Cancel"),role:.cancel){}
                    Button(checkOnly ? L("检查登录状态","Check Sign-In"):L("打开终端","Open Terminal")) {
                        model.guided.start(tool,cli:path,confirmed:url,checkOnly:checkOnly) { [weak model=model] in
                            guard let model,model.connected,!model.paused.contains(clients[id]) else {return}
                            model.recount(id)
                        }
                    }
                } message:{url in
                    let args=checkOnly ? tool.statusArguments ?? []:tool.arguments
                    let detail=checkOnly ? L("将在终端执行只读检查。即使检查失败，也不会发起登录。","This read-only check runs in Terminal. It won’t start a sign-in, even if it fails."):L("只在官方工具内完成授权。Touken 仅读取完成状态，不接收密码或密钥。","Authorize only in the official tool. Touken sees the result but never receives your password or keys.")
                    Text(L("请确认这是你安装的程序。","Confirm you installed this executable. ")+detail+"\n\n"+url.path+"\n"+([path.lastPathComponent]+args).joined(separator:" "))
                }
            } else {
                if tool == .cline {
                    Text(L("未检测到 Cline CLI。可在编辑器的 Cline 设置中选择模型服务商，读取已有任务和会话无需安装 CLI。","Cline CLI wasn’t found. Choose a model provider in your editor’s Cline settings. You don’t need the CLI to read existing tasks and sessions."))
                        .fixedSize(horizontal:false,vertical:true)
                } else if tool == .legacy {
                    Text(L("未检测到 Gemini CLI。读取已有会话无需安装。个人版服务已结束，请查看官方迁移说明。","Gemini CLI wasn’t found. You don’t need it to read existing sessions. Service for individual accounts has ended. See the migration guide."))
                        .fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(found ? L("如需登录，请在工具中操作。读取已有记录无需登录。","Sign in from the tool if needed. You can read existing records without signing in."):L("未发现 ","Couldn’t find the ")+tool.names[0]+L(" 命令行程序。安装后点击「查找新工具」。"," CLI. Install it, then click Find Tools."))
                        .fixedSize(horizontal:false,vertical:true)
                }
                Link(L("查看官方说明","Official Guide"),destination:URL(string:tool.guide)!)
            }
            if state != .waiting && state != .checking {
                if rejected {Text(L("程序名称或权限不匹配，请重新选择可信的 ","The executable name or permissions don’t match. Choose a trusted copy of ")+tool.names.joined(separator:L(" 或 "," or "))+L("。","."))}
                if ToolDiscovery.shared.selectedPaths[tool] != nil {
                    HStack {
                        Text(L("已手动选择，重启应用后失效","Custom path · Resets on relaunch")).foregroundStyle(.secondary)
                        Button(L("恢复自动检测","Detect Automatically")) {
                            ToolDiscovery.shared.select(tool,cli:nil)
                            model.guided.stopIfIdle(tool)
                            rejected=false
                        }
                    }
                } else if path == nil {
                    Button(L("手动选择命令行工具…","Choose a CLI…"),action:choose).buttonStyle(.link)
                }
            }
        }.controlSize(.small).font(.system(size:12)).padding(12)
            .background(Color.primary.opacity(0.045),in:PreviewContour.row)
    }
}
