import SwiftUI

struct RetentionRequest:Encodable,Sendable {
    typealias Action=ModelDefaultRequest.Action
    var action:Action
    var days:Int?
    var confirm:String?
    var acceptShorter=false
    private enum Keys:CodingKey {case action, days, confirm, acceptShorter}
    func encode(to encoder:Encoder)throws {
        var values=encoder.container(keyedBy:Keys.self)
        try values.encode(action,forKey:.action)
        // Null means a deliberate reset, while omission has no effect.
        if action == .preview || action == .apply {try values.encode(days,forKey:.days)}
        try values.encodeIfPresent(confirm,forKey:.confirm)
        if acceptShorter {try values.encode(true,forKey:.acceptShorter)}
    }
    static func parse(_ text:String)->Int? {
        guard text.wholeMatch(of:#/[1-9][0-9]{0,4}/#) != nil,let days=Int(text),days<=36500 else {return nil}
        return days
    }
}

struct RetentionResult:Decodable,Sendable {
    enum State:String,Decodable {
        case idle, preview, unchanged, shorter, invalid, applied, undoPreview, undone, changed, blocked
        case conflict, busy, unsafe, invalidSettings, damaged, runtime, paused, unavailable
    }
    let state:State
    var before:Int?, after:Int?, shortens:Bool?, confirm:String?, merge:Bool?, missing:Bool?, removeFile:Bool?
    init(_ state:State) {self.state=state}
    var preview:Bool {state == .preview || state == .undoPreview}
    func commitment(accepted:Bool)->RetentionRequest? {
        guard preview,let confirm,confirm.wholeMatch(of:#/[a-f0-9]{64}/#) != nil,
              let shortens,shortens == ((after ?? 30)<(before ?? 30)),shortens==accepted else {return nil}
        return RetentionRequest(action:state == .preview ? .apply:.undo,
            days:state == .preview ? after:nil,confirm:confirm,acceptShorter:accepted)
    }
    var error:String? {
        switch state {
        case .blocked:return L("状态栏额度或全局保护也在使用这份设置。请先撤销这些接入，更改保留期后再接入。","Status line quotas or global protection use the same settings file. Disconnect them before changing retention, then reconnect.")
        case .conflict:return L("保留期已在其他地方更改。为保留后续编辑，已停止覆盖。","Retention changed elsewhere. Your later edits have been kept.")
        case .changed:return L("设置在预览后有变化，请重新读取并核对。","Settings changed after the preview. Reload and review them again.")
        case .busy:return L("另一项设置操作尚未完成，请稍后重试。","Another settings change is in progress. Try again shortly.")
        case .unsafe:return L("无法安全访问设置。请检查配置目录、文件权限和链接。","Can’t safely access settings. Check the folder, file permissions, and links.")
        case .invalidSettings:return L("无法安全修改现有设置。请检查 JSON 和 cleanupPeriodDays 的值。","Can’t safely edit these settings. Check the JSON and cleanupPeriodDays value.")
        case .damaged:return L("无法核实备份。请保留 ~/.token-preview/retention 中的记录并检查设置。","Can’t verify the backup. Keep the files in ~/.token-preview/retention and check your settings.")
        case .invalid:return L("请检查保留天数和配置目录。","Check the number of days and the settings folder.")
        case .shorter:return L("缩短保留期可能删除记录，请重新预览并确认。","A shorter retention period may delete records. Preview and confirm the change again.")
        case .paused:return L("已暂停读取，只能撤销原来的更改。","Tracking is paused. You can only undo earlier changes.")
        case .runtime:return L("请使用官方签名的 Node.js 24.2 或更高版本。","Use the official signed build of Node.js 24.2 or later.")
        case .unavailable:return L("未能确认操作结果，请重新读取。","Couldn’t confirm the result. Reload to check.")
        default:return nil
        }
    }
}

struct RetentionLink:View {
    let setup:ClaudeSetup?, enabled:Bool
    @State private var show=false
    var body:some View {
        HStack {
            Text(L("会话保留期","Session Retention")).fontWeight(.semibold)
            Spacer()
            Button(enabled ? L("管理…","Manage…"):L("撤销更改…","Undo Changes…")){show=true}
                .accessibilityLabel(L("管理 Claude Code 本机会话保留期","Manage how long Claude Code keeps local sessions"))
                .accessibilityIdentifier("retention.open")
        }
        .sheet(isPresented:$show) {RetentionSheet(setup:setup,enabled:enabled)}
    }
}

struct RetentionSheet:View {
    let setup:ClaudeSetup?, enabled:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var reply=RetentionResult(.idle)
    @State private var busy=true
    @State private var accepted=false
    @State private var reset=false
    @State private var draft=""
    @State private var notice:String?
    private var days:Int? {RetentionRequest.parse(draft)}
    private var undo:Bool {reply.state == .undoPreview}
    private var filename:String {
        if let path=setup?.customDirectory,!path.isEmpty {return (path as NSString).appendingPathComponent("settings.json")}
        return "~/.claude/settings.json"
    }
    private func period(_ value:Int?)->String {value.map{L("\($0) 天",AppLanguage.count("\($0)","day"))} ?? L("默认（30 天）","Default (30 days)")}
    private func run(_ request:RetentionRequest) {
        guard !busy else {return}
        busy=true
        Task {await perform(request)}
    }
    private func perform(_ request:RetentionRequest) async {
        defer {busy=false}
        accepted=false;notice=nil
        guard let setup else {reply = .init(.unavailable);return}
        var response=await setup.retention(request,enabled:enabled)
        if (request.action == .apply && response.state == .applied) ||
           (request.action == .undo && response.state == .undone) {
            notice=request.action == .apply ? L("已保存用户设置。","User settings saved."):L("已恢复原来的保留期设置。","Previous retention period restored.")
            response=await setup.retention(.init(action:.status),enabled:enabled)
        }
        if response.state == .idle && (draft.isEmpty || notice != nil) {
            reset=false;draft=String(response.before ?? 30)
        }
        reply=response
    }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                Image(systemName:"clock.arrow.circlepath").font(.system(size:26)).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:4) {
                    Text(undo ? L("撤销保留期更改","Undo Retention Change"):(reply.preview ? L("确认保留期","Confirm Retention Period"):L("会话保留期","Session Retention")))
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(L("Claude Code · 本机用户设置","Claude Code · Local user settings")).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {ProgressView().controlSize(.small)}
            }
            Text(verbatim:filename).font(.system(.callout,design:.monospaced)).lineLimit(3)
                .truncationMode(.middle).help(filename).textSelection(.enabled)
            Divider()
            if let error=reply.error {
                Label(error,systemImage:"exclamationmark.triangle")
            } else if !busy || reply.preview || !draft.isEmpty {
                Grid(alignment:.leading,horizontalSpacing:22,verticalSpacing:12) {
                    GridRow {Text(L("当前设置","Current settings"));Text(period(reply.before)).fontWeight(.semibold)}
                    if reply.preview {
                        GridRow {Text(undo ? L("撤销后","After undo"):L("更改后","After change"));Text(period(reply.after)).fontWeight(.semibold)}
                    } else if enabled && reply.state != .applied {
                        GridRow {
                            Text(L("保留时长","Keep sessions for"))
                            HStack(spacing:8) {
                                TextField(L("天数","Days"),text:$draft).frame(width:80).textFieldStyle(.roundedBorder)
                                    .disabled(reset).accessibilityIdentifier("retention.days")
                                Text(L("天","days"))
                                if reply.before != nil {
                                    Toggle(L("恢复默认值","Restore Default"),isOn:$reset).toggleStyle(.checkbox).padding(.leading,10)
                                        .accessibilityIdentifier("retention.reset")
                                }
                            }
                        }
                    }
                }
                if reply.preview {
                    if reply.shortens==true {
                        Label(L("Claude Code 启动会话后可能在后台删除超期会话和其他本地文件。","When a session starts, Claude Code may delete expired sessions and other local files in the background."),systemImage:"exclamationmark.triangle.fill")
                            .fontWeight(.medium)
                        Toggle(L("我了解撤销只能恢复设置，无法找回已删除的文件","I understand that undoing this restores settings only. Deleted files can’t be recovered."),isOn:$accepted)
                            .toggleStyle(.checkbox).accessibilityIdentifier("retention.accept")
                    }
                    Text(undo ? (reply.removeFile==true ? L("将移除上次新建的设置文件。","The settings file created last time will be removed."):(reply.merge==true ?
                        L("只还原保留期，保留其他编辑。","Restore only the retention period and keep all other changes."):L("将恢复更改前的设置。","The previous settings will be restored."))):
                        (reply.missing==true ? L("将新建用户设置文件。","A new user settings file will be created."):L("会先在本机备份完整设置文件，其中可能含有密钥。","Touken will back up the full settings file on this Mac first. It may contain secrets.")))
                        .foregroundStyle(.secondary)
                } else if reply.state == .applied {
                    Text(L("可撤销到","Revert to ")+period(reply.after)+L("。如需重新设置，请先撤销这次更改。",". Undo this change before setting another period.")).foregroundStyle(.secondary)
                } else if !enabled {
                    Text(L("没有可撤销的保留期更改。","No retention changes to undo.")).foregroundStyle(.secondary)
                } else if !reset && days==nil {
                    Text(L("请输入 1 到 36500 之间的整数。","Enter a whole number from 1 to 36,500.")).foregroundStyle(.secondary)
                }
                if let notice {Label(notice,systemImage:"checkmark.circle")}
                Text(L("影响 Claude Code 的本地文件。项目或组织设置可能覆盖此值。Touken 的用量历史会保留。","Affects local Claude Code files. Project or organization policies may take precedence. Touken keeps your usage history."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if reply.preview {
                    Button(L("返回","Back")){run(.init(action:.status))}.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(undo ? L("确认撤销","Undo Change"):L("确认更改","Confirm Change")) {
                        if let request=reply.commitment(accepted:accepted) {run(request)}
                    }.disabled(reply.commitment(accepted:accepted)==nil || !enabled && !undo)
                        .buttonStyle(PreviewAction(primary:true)).accessibilityIdentifier("retention.commit")
                } else {
                    Spacer()
                    Button(L("完成","Done")){dismiss()}.keyboardShortcut(.cancelAction)
                    if reply.error != nil {
                        Button(L("重新读取","Rescan")){run(.init(action:.status))}
                    } else if reply.state == .applied {
                        Button(L("预览撤销…","Preview Undo…")){run(.init(action:.previewUndo))}
                            .accessibilityIdentifier("retention.undo")
                    } else if enabled {
                        Button(L("预览更改…","Preview Changes…")){run(.init(action:.preview,days:reset ? nil:days))}
                            .disabled(reset ? reply.before==nil:days==nil || days==reply.before)
                            .accessibilityIdentifier("retention.preview")
                    }
                }
            }.buttonStyle(PreviewAction())
        }
        .disabled(busy).interactiveDismissDisabled(busy || reply.preview)
        .fixedSize(horizontal:false,vertical:true).padding(24).frame(width:510)
        .task {await perform(.init(action:.status))}
    }
}
