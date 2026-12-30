import SwiftUI
import Darwin

// Claude Code's official status line is a session observation, not a verified
// account binding. Deliberately independent of OnlineWindow and alert routing.
struct ClaudeStatus:Decodable,Sendable {
    struct Limit:Decodable {
        let used_percentage:Double
        let resets_at:Int
    }
    struct Limits:Decodable {
        let five_hour:Limit?
        let seven_day:Limit?
        enum Keys:String,CodingKey {case five_hour,seven_day}
        init(from decoder:Decoder) throws {
            let c=try decoder.container(keyedBy:Keys.self)
            five_hour=try? c.decode(Limit.self,forKey:.five_hour)
            seven_day=try? c.decode(Limit.self,forKey:.seven_day)
        }
    }
    let schema:String
    let observedAt:Int
    let rate_limits:Limits

    struct Window:Identifiable {
        let id:String,remaining:Double,reset:Date
    }
    func valid(at now:Date)->[Window] {
        let age=now.timeIntervalSince1970-Double(observedAt)
        guard schema=="token-preview/claude-statusline/v1",age>=0,age<300 else {return []}
        let candidates:[(String,Limit?,Int)] = [
            (L("5 小时","5 hours"),rate_limits.five_hour,18000),(L("7 天","7 days"),rate_limits.seven_day,604800)]
        return candidates.compactMap { title,limit,duration in
            guard let limit,(0...100).contains(limit.used_percentage),
                  Double(limit.resets_at)>now.timeIntervalSince1970,
                  Double(limit.resets_at)-Double(observedAt)<=Double(duration) else {return nil}
            return Window(id:title,remaining:100-limit.used_percentage,
                          reset:Date(timeIntervalSince1970:Double(limit.resets_at)))
        }
    }
    #if CANDIDATE_TEST
    // Legacy parser fixture only. App reads require an intact installation.
    static func read(home:URL)->ClaudeStatus? {
        let path=home.appendingPathComponent(".token-preview/claude/usage.json")
        let fd=open(path.path,O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd>=0 else {return nil}
        defer {close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid==geteuid(),info.st_nlink==1,info.st_mode & 0o077==0,
              (1...4096).contains(info.st_size) else {return nil}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data=try? handle.read(upToCount:4097),data.count==info.st_size else {return nil}
        return try? JSONDecoder().decode(Self.self,from:data)
    }
    #endif
}

struct ClaudeStatusDetail:View {
    let enabled:Bool
    let setup:ClaudeSetup?
    let changed:()->Void
    @State private var sample:ClaudeStatus?
    @State private var status:ClaudeSetup.State = .absent
    @State private var result:ClaudeSetup.State?
    @State private var plan:ClaudeSetup.Plan?
    @State private var busy=false
    @State private var expanded=false
    @State private var revision=0

    init(enabled:Bool=true,setup:ClaudeSetup?=ClaudeSetup.application,changed:@escaping ()->Void = {}) {
        self.enabled=enabled
        self.setup=setup
        self.changed=changed
    }
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(L("状态栏额度","Status line quota")).fontWeight(.semibold)
                Spacer()
                if enabled || status != .absent {
                    Button(status == .absent ? L("预览接入…","Preview Setup…"):L("预览撤销…","Preview Removal…")) {perform(nil)}
                        .disabled(busy || setup == nil)
                        .accessibilityIdentifier("claude.preview")
                        .accessibilityHint(L("只读核对 Claude Code 用户设置，确认后才更改","Review Claude Code settings. Nothing changes until you confirm."))
                }
            }
            if busy {Text(L("正在核对 Claude Code 设置…","Checking Claude Code settings…")).foregroundStyle(.secondary)}
            if let message=(result ?? status).notice {
                Text(message).accessibilityIdentifier("claude.notice")
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                if (result ?? status) == .runtime {
                    Link(L("获取官方 Node.js","Download Node.js"),destination:URL(string:"https://nodejs.org/en/download")!)
                }
            }
            if enabled && status == .connected {
                readings
            } else if !enabled {
                Text(status == .absent ? L("开启本机读取和「显示剩余额度」后可接入。","Turn on local tracking and Show remaining quota to set this up."):L("已暂停显示。Claude Code 仍会运行状态栏，可单独撤销。","Quota hidden. Claude Code still runs the status line. You can remove it separately."))
                    .foregroundStyle(.secondary)
            } else if status == .absent && result == nil {
                Text(L("从 Claude Code 状态栏查看 5 小时和 7 天剩余额度。确认前仅预览。","See your remaining 5-hour and 7-day quotas from the Claude Code status line. Review changes before applying them."))
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup(L("额度来源与限制","Where quota data comes from"),isExpanded:$expanded) {
                VStack(alignment:.leading,spacing:6) {
                    Text(L("仅显示官方返回且近 5 分钟内更新、尚未重置的额度。多个会话共用最近一次读数，无法核实账户，不参与提醒或最低余额计算。","Only official readings from the last five minutes appear here. They expire at reset. All sessions share the latest reading. Touken can’t verify the account, so these figures don’t affect alerts or the lowest quota."))
                    Text(L("需要官方签名的 Node.js 24.2 或更高版本。仅支持默认用户配置。项目自有状态栏或管理员限制可能阻止更新。","Requires an officially signed build of Node.js 24.2 or later and the default settings folder. Project-specific status lines or admin restrictions may prevent updates."))
                    Link(L("查看 Claude Code 官方说明","Claude Code Documentation"),destination:URL(string:"https://code.claude.com/docs/en/statusline#rate-limit-usage")!)
                }.fixedSize(horizontal:false,vertical:true).padding(.top,4)
            }
        }.font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading)
        .sheet(item:$plan) { item in
            ClaudeConfirmation(plan:item,enabled:enabled,cancel:{plan=nil},confirm:{plan=nil;perform(item)})
        }
        .task(id:enabled) {
            guard let setup else {return}
            revision+=1
            sample=nil
            plan=nil
            result=nil
            while !Task.isCancelled {
                if !busy && plan==nil {
                    let previous=revision
                    let reply=await setup.status(enabled:enabled)
                    guard !Task.isCancelled else {return}
                    if revision==previous && !busy {
                        if reply.state != status {result=nil}
                        status=reply.state
                        sample=reply.sample
                    }
                }
                do {try await Task.sleep(for:.seconds(15))} catch {return}
            }
        }
    }

    private var readings:some View {
        TimelineView(.periodic(from:.now,by:1)) { context in
            let rows=sample?.valid(at:context.date) ?? []
            if rows.isEmpty {
                Text(L("已接入，等待额度。在受信任的 Claude Code 会话中收到回复后，部分订阅会提供读数。","Waiting for quota data. Some plans report quota after Claude replies in a trusted session."))
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else {
                Text(L("官方状态栏 · 账户未核实","Official status line · Account unverified")).fontWeight(.medium)
                ForEach(rows) { w in
                    HStack {
                        Text(w.id)
                        Text(w.remaining==0 ? L("已用完","Used up"):L("剩余 "+menuPercent(w.remaining/100),menuPercent(w.remaining/100)+" left"))
                            .fontWeight(.medium).monospacedDigit()
                        Spacer()
                        Text(L(localText(w.reset,"M/d HH:mm")+" 重置","Resets "+localText(w.reset,"M/d HH:mm"))).foregroundStyle(.secondary)
                    }.accessibilityElement(children:.combine)
                }
            }
        }
    }

    private func perform(_ operation:ClaudeSetup.Plan?) {
        guard let setup,!busy else {return}
        busy=true
        revision+=1
        let generation=revision
        result=nil
        Task {
            defer {busy=false}
            let reply:ClaudeSetup.Reply
            if let operation {reply=await setup.commit(operation,enabled:enabled)}
            else {reply=await setup.preview(enabled:enabled)}
            guard generation==revision else {return}
            if let preview=reply.plan {plan=preview;return}
            let current=await setup.status(enabled:enabled)
            guard generation==revision else {return}
            status=current.state
            sample=current.sample
            result=reply.state == .applied ? nil : reply.state
            if [.applied,.restored,.retained].contains(reply.state) {changed()}
        }
    }
}

private extension ClaudeSetup.State {
    var notice:String? {
        switch self {
        case .restored:return L("已恢复原设置并移除状态栏采集器。","Previous settings restored and status line collector removed.")
        case .retained:return L("已恢复原设置。无法核实的缓存已保留，请核对 ~/.token-preview/claude/usage.json。","Previous settings restored. Touken kept the cache it couldn’t verify. Check ~/.token-preview/claude/usage.json.")
        case .runtime:return L("未找到可核实的官方 Node.js 24.2 或更高版本。请安装后重试。","Couldn’t verify Node.js. Install an officially signed build of version 24.2 or later and try again.")
        case .configDir:return L("检测到自定义 Claude 配置目录。仅支持默认用户配置。","Claude uses a custom configuration folder. Only the default folder is supported.")
        case .custom:return L("已有自定义状态栏，已保留原设置。只支持接入空闲的状态栏或合并本工具的全局保护。","Your custom status line is unchanged. Setup requires an unused status line or Touken’s own global protection.")
        case .invalidSettings:return L("请检查 ~/.claude/settings.json 是否为有效 JSON 对象，且没有重复字段。","Check that ~/.claude/settings.json contains a valid JSON object with no duplicate keys.")
        case .restricted:return L("当前 Claude Code 设置禁用了用户状态栏。","Your Claude Code settings disable user status lines.")
        case .busy:return L("设置正在使用或上次操作中断。请稍后重试，若持续出现，请核对 ~/.token-preview/claude-settings.busy 和设置备份。","Settings are in use or the last change was interrupted. Try again later. If this persists, check ~/.token-preview/claude-settings.busy and your settings backup.")
        case .barrier:return L("请先撤销下方后接入的工具调用保护，再撤销状态栏额度。","Remove tool call protection below first. It was added after the status line.")
        case .damaged:return L("采集器或缓存异常，已隐藏读数。可以先撤销，再重新接入。","Touken hid the readings because the collector or cache failed a check. Remove the integration and set it up again.")
        case .conflict:return L("接入后设置或权限已变动，已停止覆盖。请保留后续更改，对照 ~/.token-preview/claude-setup/settings.backup 核对原设置。","Your settings or permissions have changed. Touken left your edits intact. Compare them with ~/.token-preview/claude-setup/settings.backup.")
        case .changed,.invalid:return L("预览已失效。请重新预览后确认。","This preview has expired. Review the changes again before confirming.")
        case .unsafe,.unavailable:return L("无法安全完成操作。请检查程序、用户设置和 ~/.token-preview 下的备份、权限及链接，再重新预览。","Couldn’t finish safely. Check the executable, user settings, backups, permissions, and links under ~/.token-preview, then preview again.")
        default:return nil
        }
    }
}

struct ClaudeConfirmation:View {
    let plan:ClaudeSetup.Plan
    let enabled:Bool
    let cancel:()->Void
    let confirm:()->Void
    private var install:Bool {plan.action == .apply}

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(install ? L("接入 Claude Code 状态栏额度？","Show quota from the Claude Code status line?"):L("撤销 Claude Code 状态栏额度？","Remove quota tracking from the Claude Code status line?")).font(.headline)
            Text("~/.claude/settings.json").font(.system(.body,design:.monospaced)).textSelection(.enabled)
            if install {
                Text(plan.combined ? L("合并本工具的上下文与额度状态栏。原有全局保护将继续接收会话编号及上下文输入、输出计数。","Combine Touken’s context and quota status lines. Global protection will still receive session IDs and context input and output counts."):
                     (plan.existing ? L("在用户设置中新增 statusLine 字段，保留其他设置。","Add statusLine to your user settings. Leave all other settings as they are."):L("创建用户设置文件并加入 statusLine 字段。","Create a user settings file with a statusLine entry.")))
                Text(L("适用于使用默认设置的所有受信任项目。Claude Code 会运行本机 Node.js 脚本，显示已用比例，可能隐藏部分底栏提示。暂停或退出 Touken 不会停用此脚本。","Applies to all trusted projects that use default settings. Claude Code runs a local Node.js script to show the percentage used. This may hide some footer tips. The script keeps running if you pause or quit Touken."))
                Text(L("仅在本机 ~/.token-preview/claude/usage.json 保存两种额度的比例、重置时间和接收时间。无法核实账户，仅供查看。","Touken saves only percentages, reset times, and timestamps for both quotas in ~/.token-preview/claude/usage.json. These readings are for reference because Touken can’t verify the account."))
                if plan.existing {
                    Text(L("原设置可能含私密信息，将完整备份到仅本人可读的 ~/.token-preview/claude-setup/settings.backup。撤销成功后删除备份。","Settings may contain private information. Touken will save a full backup at ~/.token-preview/claude-setup/settings.backup. Only you can read it. Removing the integration deletes this backup."))
                }
            } else {
                Text(plan.existing ? L("从备份恢复接入前的用户设置和文件权限。","Restore previous user settings and file permissions from the backup."):L("移除接入时新建的用户设置文件。","Remove the user settings file created during setup."))
                Text(L("停用状态栏额度，移除采集脚本、设置备份和可核实的额度缓存。若设置已变动则停止恢复，保留后续更改。","Disable quota tracking and remove the collector, backup, and verified quota cache. If your settings have changed, Touken will stop to preserve your edits."))
            }
            if plan.protection {Text(L("保留先前接入的全局保护。","Keep your existing global protection."))}
            HStack {
                Spacer()
                Button(L("取消","Cancel"),action:cancel).keyboardShortcut(.cancelAction).accessibilityIdentifier("claude.cancel")
                Button(install ? L("确认接入","Enable"):L("确认撤销","Remove"),action:confirm)
                    .disabled(install && !enabled).buttonStyle(PreviewAction(primary:true))
                    .accessibilityIdentifier("claude.confirm")
            }.buttonStyle(PreviewAction()).padding(.top,4)
        }.font(.system(size:13)).fixedSize(horizontal:false,vertical:true).padding(22).frame(width:458)
    }
}
