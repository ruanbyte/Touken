import SwiftUI
import CoreImage.CIFilterBuiltins

struct PhoneRemovalRecovery: View {
    let connections:PhoneConnections
    var body:some View {
        let pending=connections.pendingRemovals
        if !pending.isEmpty {
            let names=pending.map(\.title).joined(separator:L("、",", "))
            HStack {
                Text(names+L(" 已停用，钥匙串凭据尚未移除。"," disabled. Credentials remain in Keychain."))
                    .fixedSize(horizontal:false,vertical:true)
                Button(L("重试移除","Retry Removal")){connections.retryRemovals()}
                    .fixedSize().accessibilityIdentifier("setup.retryPhoneRemoval")
                    .accessibilityLabel(L("重试移除凭据，","Retry removing credentials for ")+names)
            }.font(.callout)
        }
    }
}

struct PhoneConnectionView: View {
    let channel: PhoneChannel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var pasteFailed=false
    @State private var code = ""
    @State private var removing = false
    private var center: PhoneConnections { .shared }
    private var connected: Bool {center.reference(channel) != nil}
    private var state: PhoneConnections.State {center.state(channel)}

    private var instructions: String {
        switch channel {
        case .bark:
            return L("在 iPhone 安装 Bark，允许通知并复制公共服务的推送地址。测试只向 api.day.app 发送 Touken 名称和验证码，经 Apple 推送。普通消息的内容对服务方可见。","Allow Bark notifications on iPhone and copy its public push URL. The test sends only the Touken name and a code to api.day.app for delivery via Apple. Regular messages are visible to the provider.")
        case .wechat:
            return L("登录 Server酱 Turbo 并关注微信服务号，复制 SendKey。测试只向服务号发送 Touken 名称和验证码。免费版每日 5 条，测试占用额度。正文免费版保留 1 天，订阅版 3 天。","Sign in to ServerChan Turbo, follow its WeChat service account and copy the SendKey. Only the Touken name and a code go to that service account. Tests count toward the free plan’s 5 daily sends. Bodies are stored for 1 day on free plans and 3 days on paid plans.")
        case .telegram:
            return L("在 BotFather 用 /newbot 创建专用机器人并复制令牌。仅配对期间读取机器人更新以核对私聊。测试只发送 Touken 名称和验证码。消息会保留在 Telegram 聊天记录中。","Use /newbot in BotFather to create a dedicated bot and copy its token. Touken reads bot updates only during pairing to identify your private chat. Tests send only the Touken name and a code. Messages remain in Telegram history.")
        }
    }
    private var prompt: String {
        switch channel {
        case .bark: return L("Bark 示例命令或推送地址","Bark command or push URL")
        case .wechat: return "Server酱 Turbo SendKey"
        case .telegram: return L("专用机器人令牌","Dedicated bot token")
        }
    }

    @ViewBuilder private var setupLink: some View {
        switch channel {
        case .bark:
            Link(L("在 App Store 查看 Bark","View Bark in the App Store"),destination:URL(string:"https://apps.apple.com/app/id1403753865")!)
        case .wechat:
            Link(L("获取 Server酱 SendKey","Get a ServerChan SendKey"),destination:URL(string:"https://sct.ftqq.com/sendkey")!)
        case .telegram:
            Link(L("打开 BotFather","Open BotFather"),destination:URL(string:"https://t.me/BotFather")!)
        }
    }

    private var invalidBark:Bool {
        channel == .bark && !connected && !input.isEmpty && AlertTransport.barkDevice(in:input)==nil
    }

    private func test() {
        guard !invalidBark else {return}
        code = ""
        if center.test(channel,input:input.trimmingCharacters(in:.whitespacesAndNewlines)) {
            input = ""
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(channel.title)
                .font(ToukenType.body.weight(.semibold))
            if center.needsRemoval(channel) {
                if state.busy {ProgressView().controlSize(.small)}
                else {
                    Text(L("连接已停用。请移除本机钥匙串中的剩余凭据。","This connection is off. Remove the remaining Keychain item."))
                    Button(L("重试移除","Retry Removal")) {center.disconnect(channel)}
                }
            } else {
                Text(instructions)
                if state.waiting {
                    Text(L("请在 5 分钟内输入收到的 6 位验证码。","Enter the six-digit code you received within five minutes."))
                    SecureField(L("验证码","Confirmation code"),text:$code)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("phone.code")
                    HStack {
                        Button(L("重新测试","Restart Test")) {
                            center.cancel(channel)
                            code = ""
                        }
                        Spacer()
                        Button(L("确认收件","Confirm Receipt")) {
                            center.verify(channel,code:code)
                            code = ""
                        }.keyboardShortcut(.defaultAction).disabled(code.count != 6)
                    }
                } else if state.busy {
                    if let link = state.link {
                        TelegramPairLink(link:link)
                    } else {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(L("正在连接…","Connecting…"))
                        }
                    }
                } else if connected {
                    if center.inaccessible(channel) {
                        Text(L("此渠道已暂停。请重新测试或解除后再连接。","Paused. Retest or disconnect and set up again."))
                    } else {
                        Text(state.confirmed ? L("已确认收件。请返回管理提醒范围和开关。","Receipt confirmed. Go back to manage alerts and recipients.") :
                                L("已验证接收目标。若要更换，请先解除连接。","Verified recipient. Disconnect to change it."))
                    }
                    HStack {
                        Button(L("发送测试通知","Send Test Notification")) {test()}
                        Spacer()
                        Button(L("解除连接…","Disconnect…"),role:.destructive) {removing = true}
                    }
                } else {
                    setupLink
                    HStack {
                        SecureField(prompt,text:$input).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("phone.credential")
                            .onChange(of:input) {if !input.isEmpty {pasteFailed=false}}
                        if channel == .bark {
                            Button(L("粘贴","Paste")) {
                                guard let text=NSPasteboard.general.string(forType:.string),
                                      let key=AlertTransport.barkDevice(in:text) else {
                                    input="";pasteFailed=true;return
                                }
                                pasteFailed=false
                                input="https://api.day.app/"+key
                            }.accessibilityIdentifier("phone.bark.paste")
                        }
                    }
                    if channel == .bark {
                        let bad=invalidBark || pasteFailed
                        Text(bad
                             ? L("未识别。请复制 Bark 公共服务的使用示例（api.day.app）。","Copy a usage example for Bark’s public service (api.day.app).")
                             : input.isEmpty
                             ? L("在 Bark 的「使用示例」点「复制」，再点这里的「粘贴」。无需编辑。","Tap Copy under Usage Examples in Bark, then Paste here. No editing needed.")
                             : L("已识别 api.day.app 设备地址，不执行命令。","Recognized an api.day.app device address. No command will run."))
                            .font(ToukenType.detail).foregroundStyle(bad ? Color.red:Color.previewDetail)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    Text(L("确认收件后，凭据仅保存到这台 Mac 的钥匙串。需另选额度项目并开启提醒。","Credentials are saved only in this Mac’s Keychain after confirmation. Select quotas and turn on alerts separately."))
                        .foregroundStyle(Color.previewDetail)
                    Button(channel == .telegram ? L("开始配对并发送测试","Pair & Send Test"):L("发送测试通知","Send Test Notification")) {test()}
                        .disabled(invalidBark || input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || input.utf8.count > 4096)
                        .accessibilityIdentifier("phone.test")
                }
            }
            if let error = state.error {Text(error).foregroundStyle(.red)}
            Divider()
            HStack {
                Spacer()
                Button(state.busy || state.waiting || !connected ? L("取消","Cancel"):L("完成","Done")) {dismiss()}
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(ToukenType.body).fixedSize(horizontal:false,vertical:true).padding(20).frame(width:460)
        .alert(L("解除","Disconnect ")+channel.title+L(" 连接？","?"),isPresented:$removing) {
            Button(L("取消","Cancel"),role:.cancel) {}
            Button(L("解除并移除凭据","Disconnect & Remove"),role:.destructive) {center.disconnect(channel)}
        } message:{
            Text(L("停止此渠道，移除本机钥匙串中的对应凭据。其他渠道不受影响。已提交的消息无法撤回，仍可能送达。","Stop this channel and remove its Keychain credential. Other channels are unchanged. Messages already submitted can’t be recalled and may still arrive."))
        }
        .onDisappear {input = "";code = "";center.cancel(channel)}
    }
}

private struct TelegramPairLink: View {
    let link: URL
    var body: some View {
        HStack(spacing:16) {
            if let qr {
                Image(decorative:qr,scale:1).interpolation(.none).resizable()
                    .frame(width:116,height:116).padding(8).background(.white).accessibilityHidden(true)
            }
            VStack(alignment:.leading,spacing:8) {
                Text(L("扫码或打开私聊，点击「开始」。请勿分享此临时链接。","Scan or open the private chat, then tap Start. Keep this temporary link private."))
                Link(L("打开 Telegram 私聊","Open Telegram Chat"),destination:link)
            }
        }
    }

    // Render locally. The link contains only the short-lived pairing nonce.
    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage else {return nil}
        return CIContext().createCGImage(output,from:output.extent)
    }
}
