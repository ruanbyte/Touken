import SwiftUI

extension ProviderQuery.Provider {
    init?(client:Int) {
        switch GuidedTool(rawValue:client) {
        case .openCode:self = .go
        case .kilo:self = .kilo
        default:return nil
        }
    }
    var client:Int {self == .go ? GuidedTool.openCode.rawValue:GuidedTool.kilo.rawValue}
    var heading:String {self == .go ? L("OpenCode Go 额度","OpenCode Go quota"):L("Kilo 积分余额","Kilo credit balance")}
    var documentation:URL {
        URL(string:self == .go ? "https://opencode.ai/docs/console/go#usage":"https://kilo.ai/docs/gateway/oauth#read-profile-and-balance")!
    }
}

extension ProviderAccess.State {
    var hasProblem:Bool {review || vaultFailure || issue != nil || needsRemoval || expired(Date())}
    func status(_ now:Date)->String {
        if busy {return L("正在处理…","Working…")}
        if needsRemoval {return L("已停止查询，钥匙串凭据尚未移除","Checks stopped · Credentials still in Keychain")}
        if expired(now) {return L("授权已过期，请重新连接","Authorization expired. Reconnect to continue.")}
        if vaultFailure {return connected ? L("无法读取钥匙串，请手动重试","Can’t read Keychain. Try again."):L("未能保存到钥匙串，没有建立连接","Couldn’t save to Keychain. No connection was made.")}
        if let issue {
            switch issue {
            case .credential:return L("凭据类型或权限不符","Incorrect credential type or permissions")
            case .expired:return L("授权已失效，请重新连接","Authorization is no longer valid. Reconnect to continue.")
            case .denied:return L("没有查询权限，请核对账户和授权范围","Access denied. Check your account and permissions.")
            case .changed:return L("账户或授权范围已变更，已停止查询","Account or permissions changed. Checks stopped.")
            case .limited:return limited(at:now) ? L("查询次数受限，请稍后再试","Rate limited. Try again later."):L("可以重新查询","Ready to check again")
            case .stale:return L("官方读数已过期或时间异常","Reading expired or has an invalid timestamp")
            case .malformed:return L("无法核实官方读数","Couldn’t verify the provider’s reading")
            case .timeout:return L("查询超时","Check timed out")
            case .unavailable:return L("暂时无法连接服务商","Provider unavailable")
            case .cancelled:return L("查询已取消","Check canceled")
            }
        }
        if review {return L("请重新连接","Reconnect to continue")}
        guard connected else {return L("尚未连接","Not connected")}
        guard current(at:now) != nil else {return L("等待更新","Waiting for an update")}
        return L("已连接","Connected")
    }
    // Represent credits in the provider's own unit. Never round a nonzero
    // value to zero or recast the number as a subscription percentage.
    func creditText(at now:Date)->String? {
        guard let value=balance(at:now)?.credits else {return nil}
        if value==0 {return L("0 积分","0 credits")}
        let number=String(value)
        return (number.hasSuffix(".0") ? String(number.dropLast(2)):number)+L(" 积分",value == 1 ? " credit":" credits")
    }
    func summary(at now:Date,includingOtherPeriods:Bool=false)->String {
        if let value=creditText(at:now) {return value}
        let list=windows(at:now)
        guard let primary=Self.priorityWindow(in:list) else {
            return current(at:now)==nil ? status(now) : L("等待新窗口的官方读数","Waiting for the provider’s next reading")
        }
        let periods=includingOtherPeriods ? [primary]+list.filter{$0.period != primary.period} : [primary]
        return periods.map { window in
            window.label+(window.limited ? L(" · 已限流"," · Rate limited"):L(" 剩余 \(window.remaining)%"," · \(window.remaining)% left"))
        }.joined(separator:L("，",", "))
    }
}

struct ProviderReading:View {
    let service:ProviderAccess.Service
    let state:ProviderAccess.State
    let now:Date
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if let report=state.current(at:now) {
                let label:String = switch report.binding.kind {
                case "workspace-service":L("工作区服务账户","Workspace service account")
                case "workspace-member":L("工作区成员","Workspace member")
                case "organization":L("组织共享","Shared organization account")
                default:L("个人账户","Personal account")
                }
                if let value=state.creditText(at:now) {
                    Text(value).fontWeight(.semibold).monospacedDigit()
                } else if state.windows(at:now).isEmpty {
                    Text(L("等待新窗口的官方读数","Waiting for the provider’s next quota reading")).foregroundStyle(Color.previewDetail)
                } else {
                    ForEach(state.windows(at:now),id:\.period) { window in
                        HStack(spacing:6) {
                            Text(window.label)
                            Text(window.limited ? L("已限流 · 0%","Rate limited · 0%"):L("剩余 \(window.remaining)%","\(window.remaining)% left"))
                                .fontWeight(.medium).monospacedDigit()
                            Spacer(minLength:4)
                            Text(L(localText(window.reset,"M/d HH:mm")+" 重置","Resets "+localText(window.reset,"M/d HH:mm"))).foregroundStyle(Color.previewDetail)
                        }.accessibilityElement(children:.combine)
                    }
                }
                Text(label+" · "+L(localText(report.observed,"M/d HH:mm")+" 更新","Updated "+localText(report.observed,"M/d HH:mm"))).foregroundStyle(Color.previewDetail)
            } else {
                Text(state.status(now)).foregroundStyle(state.hasProblem ? Color.primary:Color.previewDetail)
            }
        }.font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
    }
}

struct ProviderSummaries:View {
    let model:Model
    let now:Date
    let selection:Int?
    let open:(Int)->Void
    var body:some View {
        let active=ProviderAccess.Service.allCases.filter {
            model.accounts.providers.state($0).connected && (selection==nil || $0.client==selection)
        }
        if !active.isEmpty {
            Text(L("单独授权的账户","Separately authorized accounts")).font(.system(size:11,weight:.medium)).foregroundStyle(Color.previewDetail)
        }
        ForEach(active,id:\.self) { service in
            let state=model.accounts.providers.state(service)
            let details=service.heading+" · "+state.summary(at:now,includingOtherPeriods:true)
                Button {open(service.client)} label:{
                    HStack {
                        ToolMark(client:service.client,size:ToolSize.compact.rawValue)
                        ViewThatFits(in:.horizontal) {
                            Text(service == .go ? "OpenCode Go":"Kilo").fixedSize()
                            Text(service == .go ? "Go":"Kilo")
                        }.fontWeight(.medium)
                        Spacer(minLength:4)
                        Text(state.summary(at:now)).monospacedDigit().foregroundStyle(Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                        Image(systemName:"chevron.right").foregroundStyle(Color.previewDetail)
                    }.font(.system(size:12)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .help(details+L("\n单独授权的账户，不参与最低额度。点按管理。","\nSeparate account. Excluded from lowest quota. Click to manage."))
                .accessibilityLabel(details+L(" · 管理单独授权"," · Manage authorization"))
        }
    }
}

struct ProviderControls:View {
    let model:Model
    let service:ProviderAccess.Service
    @State private var authorizing=false
    @State private var disconnecting=false
    private var center:ProviderAccess {model.accounts.providers}
    private var paused:Bool {model.accounts.requestsPaused || model.readingBlocked || model.clearing}
    var body:some View {
        let state=center.state(service)
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(service.heading).fontWeight(.semibold)
                Spacer(minLength:4)
                if state.busy {
                    ProgressView().controlSize(.small)
                    Button(L("取消","Cancel")){if state.connected {center.cancelRefresh(service)} else {center.disconnect(service)}}
                        .disabled(state.needsRemoval)
                } else if state.needsRemoval {
                    Button(L("重试移除","Retry Removal")){center.disconnect(service)}
                } else if state.connected {
                    TimelineView(.periodic(from:.now,by:1)) { tick in
                        if !state.review && !state.expired(tick.date) {
                            Button(L("更新","Refresh")){if !paused {center.refresh(service)}}.disabled(paused || state.limited(at:tick.date))
                        }
                    }.fixedSize()
                    Button(L("停止查询…","Stop Checking…")){disconnecting=true}
                        .accessibilityIdentifier("provider.disconnect."+service.rawValue)
                } else {
                    TimelineView(.periodic(from:.now,by:1)) {tick in
                        Button(L("连接…","Connect…")){authorizing=true}.disabled(paused || state.limited(at:tick.date))
                            .accessibilityIdentifier("provider.connect."+service.rawValue)
                    }.fixedSize()
                }
            }.controlSize(.small)
            if paused && !state.needsRemoval {
                Text(L("已暂停全部查询，可在「数据管理」恢复。","All checks are paused. Resume them in Data Management."))
            } else if state.connected && !model.quota && !state.hasProblem {
                Text(L("读数已隐藏。连接仍有效。","Readings are hidden. This account is still connected."))
            } else if state.connected || state.hasProblem || state.busy {
                TimelineView(.periodic(from:.now,by:1)) { tick in
                    ProviderReading(service:service,state:state,now:tick.date)
                }
            }
            if state.connected {
                Text(state.review || state.expired(Date()) ? L("请先停止查询，再使用新凭据连接。","Stop checking first, then reconnect with your new credentials."):
                     L("来自单独授权的账户，不与本机记录合并。","This account is authorized separately. Its usage stays separate from local records."))
                    .foregroundStyle(Color.previewDetail)
            } else if !state.needsRemoval {
                Text(service == .go ? L("使用 Go 密钥查看 5 小时、每周和账单月额度。其他服务商的用量请向对应服务商查询。","Use a Go key to see your 5-hour, weekly, and billing month quotas. For other providers, check directly with the provider."):
                     L("使用只读授权查看个人或组织的账面积分。积分可能包含待结算项。","Use read-only access to check your personal or organization’s credit balance. It may include pending charges."))
                    .foregroundStyle(Color.previewDetail)
                Link(service == .go ? L("如何查询 Go 额度","How to Check Go Quota"):L("查看 Kilo 授权说明","Kilo Authorization Guide"),destination:service.documentation)
            }
        }.font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
        .sheet(isPresented:$authorizing) {
            ProviderAuthorization(service:service,policy:model.refreshPolicy) { value in
                if !paused {center.connect(service,token:value)}
            }
        }
        .onChange(of:paused) {_,blocked in if blocked {authorizing=false}}
        .alert(L("停止查询"+service.heading+"？","Stop checking "+service.heading+"?"),isPresented:$disconnecting) {
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("停止并移除凭据","Stop & Remove Credential"),role:.destructive){center.disconnect(service)}
        } message:{Text(L("将删除 Touken 在本机钥匙串保存的这项凭据。服务商端的授权和本机用量不变。","Touken will delete this credential from Keychain on this Mac. Your provider authorization and local usage won’t change."))}
    }
}

struct ProviderAuthorization:View {
    let service:ProviderAccess.Service
    let policy:RefreshPolicy
    let connect:(String)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var value=""
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("连接","Connect ")+service.heading).font(.title2.bold())
            Text(service == .go ?
                 L("请使用专门为这次连接准备的 Go 密钥。应用仅向 opencode.ai 核对工作区、成员和额度，不发起模型调用。密钥本身可能有更多权限。","Use a dedicated Go key. Touken contacts only opencode.ai to verify your workspace, membership, and quota. It never calls a model, even if the key allows it."):
                 L("仅接受 Kilo 为此用途签发的 OAuth 访问令牌，权限须为 kilo-gateway:profile.read。只向 ai-gateway.kilo.ai 查询账户和积分。请勿粘贴登录密码或刷新令牌。","Use a Kilo OAuth access token issued for this purpose with only the kilo-gateway:profile.read scope. Touken checks your account and credits only with ai-gateway.kilo.ai. Never paste a password or refresh token."))
            Link(service == .go ? L("查看 OpenCode Go 说明","OpenCode Go Documentation"):L("查看 Kilo 只读授权说明","Kilo Read-Only Access Guide"),destination:service.documentation)
            SecureField(service == .go ? L("Go 密钥（oc_sk_ 开头）","Go key (starts with oc_sk_)"):L("只读访问令牌","Read-only access token"),text:$value)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("provider.secret")
            Text(L("核实成功后保存到这台 Mac 的钥匙串。","After verification, Touken saves this credential in Keychain on this Mac. ")+policy.onlineLabel+L("。授权过期后需重新连接，可随时停止查询并移除凭据。",". Reconnect when authorization expires. You can stop checking and remove the credential at any time."))
                .foregroundStyle(Color.previewDetail)
            HStack {
                Spacer()
                Button(L("取消","Cancel")){value="";dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("查询并保存","Verify & Save")) {
                    let submitted=value
                    value=""
                    dismiss()
                    connect(submitted)
                }.keyboardShortcut(.defaultAction).disabled(value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || value.utf8.count>16_384)
            }
        }.fixedSize(horizontal:false,vertical:true).padding(22).frame(width:438)
        .onDisappear {value=""}
    }
}
