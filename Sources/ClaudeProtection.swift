import SwiftUI

// Both installations share Claude's settings file. Refresh the other section
// after a confirmed edit so that undo always explains the current layer order.
struct ClaudeOptions:View {
    let enabled:Bool
    let quota:Bool
    var setup:ClaudeSetup?=ClaudeSetup.application
    var reviewModel:Model?
    @State private var quotaRevision=0
    @State private var protectionRevision=0
    var body:some View {
        ClaudeStatusDetail(enabled:enabled && quota,setup:setup,changed:{protectionRevision+=1})
            .id(quotaRevision)
        Divider()
        ClaudeProtectionDetail(enabled:enabled,setup:setup,changed:{quotaRevision+=1})
            .id(protectionRevision)
        Divider()
        if enabled || setup?.recorded(.defaults)==true {
            HStack {
                Text(L("项目默认模型","Default project model")).fontWeight(.semibold)
                Spacer()
                ModelDefaultLink(setup:setup,enabled:enabled,reviewModel:reviewModel)
            }
            Divider()
        }
        if enabled || setup?.recorded(.retention)==true {
            RetentionLink(setup:setup,enabled:enabled)
            Divider()
        }
    }
}

struct ClaudeRecovery:View {
    var setup:ClaudeSetup?=ClaudeSetup.application
    @State private var visible=false
    @State private var show=false
    private func check() {
        guard let setup else {return}
        visible=setup.recorded() || setup.recorded(.protection) || setup.recorded(.defaults) || setup.recorded(.retention)
    }
    var body:some View {
        // An empty Group has no child to receive onAppear.
        VStack(spacing:0) {
            if visible {
                Button(L("管理已接入的 Claude Code 设置…","Manage Claude Code Settings…")){show=true}.buttonStyle(.link)
                    .sheet(isPresented:$show,onDismiss:check) {
                        VStack(alignment:.leading,spacing:14) {
                            Text("Claude Code").font(.title2.bold())
                            Text(L("断开用量读取后，已写入的 Claude Code 设置仍然有效。可在这里逐项撤销。","Claude Code still uses these settings after you disconnect. You can undo each change here."))
                            ScrollView {
                                VStack(alignment:.leading,spacing:12) {
                                    ClaudeOptions(enabled:false,quota:false,setup:setup)
                                }
                            }.scrollBounceBehavior(.basedOnSize)
                            HStack {Spacer();Button(L("完成","Done")){show=false}.keyboardShortcut(.cancelAction)}
                        }.padding(22).frame(width:495,height:428)
                    }
            }
        }.frame(height:visible ? nil:0).onAppear(perform:check)
    }
}

private extension ClaudeSetup.State {
    var protectionNotice:String? {
        switch self {
        case .applied:return L("已写入设置。请在 Claude Code 中用 /hooks 核对，必要时新开会话。","Settings saved. Run /hooks in Claude Code to review them. Start a new session if needed.")
        case .allowed:return L("已放行一次。请在同一会话重试，Claude 仍会检查权限。","Allowed once. Try again in the same session. Claude will still check permissions.")
        case .restored:return L("已撤销保护，恢复了接入前的设置。","Protection removed. Your previous settings are back in place.")
        case .retained:return L("已撤销保护。请核对 ~/.token-preview/ 下以 protect-retained- 开头的目录，里面保留了无法核实的运行记录。","Protection removed. Check the protect-retained- folders in ~/.token-preview/ for activity records Touken couldn’t verify.")
        case .invalidCode:return L("放行码不匹配、已使用或已过期。请检查本次拦截提示。","The code is incorrect, expired, or already used. Check the message for this blocked call.")
        case .paused:return L("恢复本机读取后可接入保护。","Resume tracking on this Mac to enable protection.")
        case .configDir:return L("请使用默认配置目录 ~/.claude。","Use the default configuration folder, ~/.claude.")
        case .runtime:return L("需要官方签名的 Node.js 24.2 或更高版本。","Requires an officially signed build of Node.js 24.2 or later.")
        case .barrier:return L("请先撤销后接入的状态栏额度。","Remove the status line quota integration first. It was added after protection.")
        case .changed,.invalid:return L("设置或规则已变动，请重新预览。","Settings or rules have changed. Preview again.")
        case .custom:return L("已有其他状态栏。清空上下文上限可保留原设置。","You already have a status line. Leave the context limit blank to keep it.")
        case .busy:return L("设置正在使用，请稍后重试。","Settings are in use. Try again in a moment.")
        case .damaged:return L("无法核实保护脚本或状态。请尝试撤销后重新接入。","Couldn’t verify the protection script or its status. Remove protection and set it up again.")
        case .restricted:return L("现有设置不允许新增保护。请检查项目保护或管理员限制。","These settings don’t allow new protections. Check project rules or administrator restrictions.")
        case .invalidSettings:return L("无法解析现有 Claude 设置，请检查文件格式和重复字段。","Can’t read Claude settings. Check the file format and look for duplicate keys.")
        case .conflict:return L("现有配置和接入记录不一致。为保留后续编辑，已停止覆盖。","These settings no longer match the setup record. Touken left your changes intact.")
        case .unsafe,.unavailable:return L("无法安全完成操作。请检查设置权限、项目保护和本机备份。","Couldn’t finish safely. Check settings permissions, project protections, and local backups.")
        default:return nil
        }
    }
}

private enum ProtectionAction:String,Identifiable {
    case configure,undo,allow
    var id:String {rawValue}
}

struct ClaudeProtectionDetail:View {
    let enabled:Bool
    let setup:ClaudeSetup?
    var changed:()->Void = {}
    @State private var status=ClaudeSetup.Protection(.absent)
    @State private var result:ClaudeSetup.State?
    @State private var action:ProtectionAction?
    @State private var revision=0
    @State private var loaded=false

    var body:some View {
        let connected=status.state == .connected
        let installed=status.state != .absent
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(L("工具调用保护","Tool call protection")).fontWeight(.semibold)
                Spacer()
                if enabled || installed {
                    Button(installed ? L("预览撤销…","Preview Removal…"):L("设置保护…","Set Up Protection…")) {
                        action=installed ? .undo:.configure
                    }
                    .disabled(!loaded || setup == nil)
                    .accessibilityIdentifier("protect.configure")
                }
            }
            if connected {
                let cap=status.cap ?? 0
                Text(L("所有项目 · ","All projects · ")+(status.block == true ? L("自动拦截","Block automatically"):L("只提醒","Warn only")) +
                    (cap>0 ? L(" · 上下文上限 "," · Context limit ")+AppLanguage.tokens(cap):""))
                if status.block == true {
                    Button(L("放行一次…","Allow Once…")){action = .allow}.buttonStyle(.link)
                        .accessibilityIdentifier("protect.allow")
                }
                if status.barrier == true {Text(L("撤销保护前，请先撤销上方的状态栏额度。","Remove the status line quota integration above before removing protection."))}
                Text(L("由 Claude Code 运行。暂停读取或退出应用不会停用保护。","Claude Code runs these checks even when tracking is paused or Touken is closed."))
                    .foregroundStyle(.secondary)
            } else if let warning=status.state.protectionNotice {
                Text(warning)
            } else if result==nil {
                Text(enabled ? L("遇到重复失败或循环时，可让 Claude Code 在下次调用前提醒你。","Claude Code can warn you before retrying a failing tool call or repeating a loop."):L("恢复本机读取后可设置保护。","Resume tracking on this Mac to set up protection."))
                    .foregroundStyle(.secondary)
            }
            if let notice=result?.protectionNotice {Text(notice).accessibilityIdentifier("protect.result")}
        }.font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
        .task(id:revision) {
            guard let setup else {return}
            while !Task.isCancelled {
                if action==nil {
                    let reply=await setup.protect(.status,enabled:enabled)
                    guard !Task.isCancelled else {return}
                    if action==nil {
                        if loaded && status.state != reply.state {result=nil}
                        status=reply
                        loaded=true
                    }
                }
                do {try await Task.sleep(for:.seconds(30))} catch {return}
            }
        }
        .sheet(item:$action,onDismiss:{revision+=1}) { choice in
            if let setup {
                ProtectionSheet(action:choice,setup:setup,enabled:enabled) { state in
                    result=state
                    loaded=false
                    action=nil
                    if state != .allowed {changed()}
                }
            }
        }
    }
}

private struct ProtectionSheet:View {
    let action:ProtectionAction
    let setup:ClaudeSetup
    let enabled:Bool
    let finish:(ClaudeSetup.State)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var block=false
    @State private var limit=""
    @State private var code=""
    @State private var authorized=false
    @State private var plan:ClaudeSetup.Protection.Plan?
    @State private var failure:ClaudeSetup.State?
    @State private var busy=false

    private var cap:Int? {ClaudeSetup.Protection.limit(limit)}
    private var once:String {code.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            Text(action == .allow ? L("放行一次","Allow Once"):action == .undo ? L("撤销工具调用保护？","Remove tool call protection?"):L("Claude Code 工具调用保护","Claude Code tool call protection"))
                .font(.title2.bold())
            if action == .allow {
                Text(L("粘贴 Claude Code 提示中的 24 位放行码。有效期最长 5 分钟，只能在原会话中重试同一操作。","Paste the 24-character code from Claude Code. It’s valid for up to five minutes for one retry of the same action in the same session."))
                SecureField(L("放行码","One-time code"),text:$code).accessibilityIdentifier("protect.code")
                Text(L("放行后仍需通过 Claude Code 自身的权限检查。","Claude Code will still check permissions.")).foregroundStyle(.secondary)
            } else if let plan {
                preview(plan)
            } else if action == .configure {
                options
            } else if busy {Text(L("正在核对用户设置和备份…","Checking your settings and backup…"))}
            if let message=failure?.protectionNotice {
                Text(message).textSelection(.enabled).accessibilityIdentifier("protect.failure")
                if failure == .runtime {
                    Link(L("获取官方 Node.js","Download Node.js"),destination:URL(string:"https://nodejs.org/en/download")!)
                }
            }
            HStack {
                if plan != nil && action == .configure {
                    Button(L("上一步","Back")){plan=nil;authorized=false;failure=nil}
                }
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction).accessibilityIdentifier("protect.cancel")
                controls.buttonStyle(PreviewAction(primary:true))
            }.buttonStyle(PreviewAction()).padding(.top,4)
        }.disabled(busy).interactiveDismissDisabled(busy)
        .font(.system(size:13)).fixedSize(horizontal:false,vertical:true).padding(22).frame(width:464)
        .onAppear {if action == .undo && plan == nil && !busy {submit(.previewUndo)}}
    }

    private var options:some View {
        Group {
            Picker(L("遇到重复操作时","Repeated actions"),selection:$block) {
                Text(L("只提醒","Warn only")).tag(false)
                Text(L("自动拦截","Block automatically")).tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("protect.mode")
            Text(L("同一操作连续 3 次得到相同结果，或两三步操作原样循环 3 轮，Claude 再次尝试时会触发保护。正常轮询也可能触发。","Protection kicks in on the next attempt after three identical results in a row or three repeats of a two- or three-step loop. Normal polling can also trigger it."))
            HStack {
                Text(L("上下文上限","Context limit"))
                TextField(L("可选","Optional"),text:$limit).frame(width:118).accessibilityLabel(L("上下文用量上限","Context limit in tokens")).accessibilityIdentifier("protect.cap")
                Text(AppLanguage.tokenUnit(cap ?? 0))
            }
            if cap==nil {
                Text(L("请填 1 到 999999999 的整数，或留空。","Enter a whole number from 1 to 999,999,999 or leave this blank.")).foregroundStyle(.red)
            }
            Text(L("留空只检查重复操作。填写后将接入状态栏，在主代理调用工具前检查最近 2 分钟内的上下文读数，含输入、输出和缓存。","Leave blank to check only for repeats. Setting a limit adds a status line. Before the main agent calls a tool, Claude Code checks context readings from the last two minutes, including input, output, and cache tokens."))
                .foregroundStyle(.secondary)
            Text(L("需要官方签名的 Node.js 24.2+ 和支持命令钩子的 Claude Code。","Requires an officially signed build of Node.js 24.2 or later and a version of Claude Code that supports command hooks."))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func preview(_ item:ClaudeSetup.Protection.Plan)->some View {
        let applying = item.action == .apply
        Text((item.block ? L("自动拦截","Block automatically"):L("只提醒","Warn only"))+L(" · 所有项目"," · All projects")+(item.cap>0 ? L(" · 上下文上限 "," · Context limit ")+AppLanguage.tokens(item.cap):"")).fontWeight(.medium)
        Text("~/.claude/settings.json").font(.system(.callout,design:.monospaced)).textSelection(.enabled)
        if applying {
            Text((item.existing ? L("保留现有设置，增加","Keep your settings and add "):L("新建用户设置并增加","Create a settings file and add "))+L("工具调用前、成功后和失败后的本机检查。","local checks before each tool call and after it succeeds or fails.") +
                 (item.combined ? L("合并已有的额度状态栏。"," Combine this with the existing quota status line."):item.cap>0 ? L("新增上下文状态栏。"," Add a context status line."):""))
            Text(L("仅在本机比较工具调用和结果，保存用于匹配的摘要和计数，不保存原文。暂停用量读取或退出应用后仍由 Claude Code 运行。","Claude Code compares tool calls and results locally, keeping only fingerprints and counts. Checks continue even if you pause tracking or quit Touken."))
            if item.existing {Text(L("原设置可能含敏感信息。确认后先备份到 ~/.token-preview/protect-global/settings.backup，撤销成功后删除。","Settings may contain sensitive data. Touken will back them up to ~/.token-preview/protect-global/settings.backup and delete the backup when you remove protection."))}
            if item.block {
                Toggle(L("允许拒绝命中的工具调用，包括可能误判的正常轮询","Allow blocking of flagged calls, even if normal polling is flagged by mistake"),isOn:$authorized)
                    .toggleStyle(.checkbox).accessibilityIdentifier("protect.authorize")
            }
        } else {
            Text(item.existing ? L("恢复接入前的设置和文件权限。若设置被改过，将停止覆盖。","Restore the previous settings and file permissions unless the settings have changed."):L("移除接入时创建的设置文件。若文件已被修改，将停止操作。","Remove the settings file created during setup unless you’ve edited it."))
            Text(L("移除保护脚本和备份，保留无法核实的文件。","Remove the protection script and backup. Keep files Touken can’t verify.")+(item.quota ? L("保留先前的额度设置。"," Preserve your previous quota settings."):""))
        }
    }

    @ViewBuilder private var controls:some View {
        if action == .allow {
            Button(L("放行一次","Allow Once")){submit(.allowOnce(once))}
                .disabled(once.wholeMatch(of:#/[0-9a-f]{24}/#)==nil)
                .accessibilityIdentifier("protect.release")
        } else if let plan {
            let install=plan.action == .apply
            Button(install ? L("确认接入","Enable"):L("确认撤销","Remove")){submit(.commit(plan,authorizeBlock:authorized))}
                .disabled(install && (!enabled || (plan.block && !authorized)))
                .accessibilityIdentifier("protect.confirm")
        } else if action == .configure {
            Button(L("预览更改…","Preview Changes…")){if let cap {submit(.preview(block:block,cap:cap))}}
                .disabled(cap==nil || !enabled).accessibilityIdentifier("protect.preview")
        } else {
            Button(L("重新核对","Check Again")){submit(.previewUndo)}
        }
    }
    private func submit(_ request:ClaudeSetup.Request) {
        guard !busy else {return}
        busy=true
        failure=nil
        Task {
            let reply=await setup.protect(request,enabled:enabled)
            busy=false
            switch reply.state {
            case .preview:plan=reply.plan
            case .allowed,.applied,.restored,.retained:code="";finish(reply.state)
            default:
                plan=nil
                authorized=false
                failure=reply.state
            }
        }
    }
}
