import SwiftUI
import UniformTypeIdentifiers
import UsageCore

// The selection is local UI state. Neither the name nor the path goes in
// the aggregate. Only the basename is visible, including to accessibility.
struct SelectedSnapshot:Identifiable {
    let id=UUID()
    let url:URL
    var name:String {url.lastPathComponent}
}

struct SnapshotPicker:View {
    @Binding var file:SelectedSnapshot?
    var setup:ClaudeSetup?=ClaudeSetup.application
    @State private var checking=false
    @State private var details:SnapshotDetails?
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                if let file {SnapshotName(file:file)}
                else {Text(L("本机用量快照（JSON）","Local usage snapshot (JSON)"))}
                Spacer()
                Button(file==nil ? L("选择文件…","Choose File…"):L("更换文件…","Change File…")){chooseFile()}
                    .fixedSize().accessibilityIdentifier("snapshot.choose")
            }
            if file != nil {
                Text(checking ? L("正在核对日期和来源…","Checking dates and sources…"):
                      details?.description ?? L("暂时无法核对，请检查快照或重新选择。","Can’t verify this snapshot. Check the file or choose another."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("snapshot.scope")
            }
        }.preferencesGroup()
        .task(id:file?.id) {
            details=nil
            guard let file else {return}
            checking=true
            let checked=await setup?.inspectSnapshot(file.url)
            guard !Task.isCancelled,self.file?.id==file.id else {return}
            details=checked;checking=false
        }
    }
    private func chooseFile() {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=false
        panel.canChooseFiles=true
        panel.allowsMultipleSelection=false
        panel.resolvesAliases=false
        panel.allowedContentTypes=[.json]
        panel.prompt=L("选择快照","Choose Snapshot")
        if panel.runModal() == .OK,let url=panel.url {file=SelectedSnapshot(url:url)}
    }
}

struct SnapshotName:View {
    let file:SelectedSnapshot
    var body:some View {
        Text(verbatim:file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            .accessibilityIdentifier("snapshot.name")
            .help(file.name)
    }
}

struct PairProgress {
    enum Phase:Equatable {case selecting,preparing,ready,sending,listening,synced,failed(String)}
    static let port=47382
    static let providers:[String:Provider]=["codex":.codex,"claude":.claude,"grok":.grokBuild,
        "antigravity":.antigravity,"gemini":.gemini,"kilo":.kilo,"copilot":.copilot,
        "opencode":.opencode,"cline":.cline]
    static func privateIP(_ value:String)->Bool {
        let parts=value.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count==4,parts.allSatisfy({part in
            guard let byte=UInt8(part) else {return false}
            return String(byte)==part
        }) else {return false}
        return parts[0]=="10" || (parts[0]=="172" && (16...31).contains(Int(parts[1]) ?? 0))
            || (parts[0]=="192" && parts[1]=="168")
    }
    var phase=Phase.selecting
    private(set) var preview:PairStep?
    private(set) var hosts=[String]()
    var host=""
    var address:String {host.trimmingCharacters(in:.whitespacesAndNewlines)}
    func canStart(_ role:String)->Bool {
        phase == .ready && Self.privateIP(address) &&
            (role=="client" || (role=="server" && hosts.contains(address)))
    }
    mutating func receive(_ step:PairStep,role:String) {
        guard step.role==nil || step.role==role else {phase = .failed("changed");return}
        switch step.state {
        case "ready":
            guard phase == .preparing,let total=step.total,total>=0,let count=step.count,count>0,
                  let uncertain=step.uncertain,(0...total).contains(uncertain) else {phase = .failed("invalid");return}
            preview=step
            if role=="server" {
                hosts=Array(Set((step.hosts ?? []).filter(Self.privateIP))).sorted()
                host=hosts.first ?? ""
            }
            phase = .ready
        case "listening" where phase == .sending && role=="server" && (step.port==nil || step.port==Self.port):
            phase = .listening
        case "synced" where phase == .listening || phase == .sending:
            phase = .synced
        default:phase = .failed(step.state)
        }
    }
}

struct PairTransferView:View {
    let role:String,tools:[String]
    let begin:@MainActor (PairSource)->AsyncStream<PairStep>
    let start:(String,Int)->Void
    let stop:()->Void
    let close:(Bool)->Void
    var currentTools:(@MainActor ()->[String])?=nil
    private struct Attempt {
        let id=UUID()
        let source:PairSource
    }
    @State private var useFile=false
    @State private var file:SelectedSnapshot?
    @State private var selected=Set<String>()
    @State private var progress=PairProgress()
    @State private var attempt:Attempt?
    @State private var closed=false
    private var server:Bool {role=="server"}
    private var scope:SyncToolScope {SyncToolScope(tools,current:currentTools?())}
    private var available:[String] {scope.tools}
    private var picked:[String] {available.filter{selected.contains($0)}}

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label(L("同步一次","Sync Once"),systemImage:"arrow.triangle.2.circlepath").font(.title2.bold())
                Spacer()
                Text(server ? L("本机为接收端","This Mac receives"):L("本机为发起端","This Mac initiates")).foregroundStyle(Color.previewDetail)
            }
            content.frame(maxWidth:.infinity,minHeight:230,alignment:.leading)
            HStack(spacing:12) {
                if progress.phase == .ready {
                    Button(L("重新选择","Change Selection")){reset()}.accessibilityIdentifier("transfer.back")
                }
                Spacer()
                Button(cancelLabel){finish(false)}.keyboardShortcut(.cancelAction)
                    .probedAction("transfer.cancel",flag:"TP_PAIR_TRANSFER_UI")
                switch progress.phase {
                case .selecting:
                    Button(L("核对用量","Review Usage")){prepare()}.buttonStyle(PreviewAction(primary:true)).keyboardShortcut(.defaultAction)
                        .disabled(useFile ? file==nil:picked.isEmpty).probedAction("transfer.prepare",flag:"TP_PAIR_TRANSFER_UI")
                case .ready:
                    Button(server ? L("开始接收","Start Receiving"):L("开始同步","Start Sync")) {
                        guard progress.canStart(role),let attempt,!closed else {return}
                        guard scope.allows(attempt.source) else {finish(false);return}
                        progress.phase = .sending
                        start(progress.address,PairProgress.port)
                    }.buttonStyle(PreviewAction()).disabled(!progress.canStart(role)).probedAction("transfer.start",flag:"TP_PAIR_TRANSFER_UI")
                case .failed(let error) where error != "changed":
                    Button(L("重新选择","Change Selection")){reset()}.buttonStyle(PreviewAction()).accessibilityIdentifier("transfer.retry")
                default:EmptyView()
                }
            }.frame(height:32)
        }
        .padding(22).frame(width:510)
        .interactiveDismissDisabled(attempt != nil)
        .onDisappear {if !closed {finish(false)}}
        .onChange(of:available) {
            guard scope.allows(attempt?.source) else {finish(false);return}
            selected.formIntersection(available)
        }
        .task(id:attempt?.id) { @MainActor [attempt] in
            guard let attempt,!Task.isCancelled,!closed,attempt.id==self.attempt?.id else {return}
            guard scope.allows(attempt.source) else {finish(false);return}
            for await step in begin(attempt.source) {
                guard !Task.isCancelled,!closed,attempt.id==self.attempt?.id else {return}
                progress.receive(step,role:role)
                switch progress.phase {
                case .synced:finish(true);return
                case .failed:endAttempt();return
                default:break
                }
            }
            guard !Task.isCancelled,!closed,attempt.id==self.attempt?.id else {return}
            progress.phase = .failed("failed")
            endAttempt()
        }
    }
    private var cancelLabel:String {
        switch progress.phase {
        case .listening,.sending:return L("停止同步","Stop Sync")
        case .failed:return L("关闭","Close")
        default:return L("取消","Cancel")
        }
    }
    private func prepare() {
        guard progress.phase == .selecting,!closed,attempt==nil,useFile ? file != nil:!picked.isEmpty else {return}
        let source:PairSource
        if useFile,let file {source = .file(file.url)}
        else {
            guard picked.count==selected.count else {return}
            source = .tools(picked)
        }
        progress.phase = .preparing
        attempt=Attempt(source:source)
    }
    private func endAttempt() {
        guard attempt != nil else {return}
        attempt=nil
        stop()
    }
    private func reset() {
        endAttempt()
        progress=PairProgress()
    }
    private func finish(_ success:Bool) {
        guard !closed else {return}
        closed=true
        endAttempt()
        close(success)
    }

    @ViewBuilder private var content:some View {
        switch progress.phase {
        case .selecting:selection
        case .preparing:
            ProgressView(L("正在本机核对用量…","Checking usage on this Mac…")).frame(maxWidth:.infinity)
        case .ready:
            if let step=progress.preview {review(step)}
        case .sending,.synced:
            ProgressView(server ? L("正在准备接收…","Getting ready to receive…"):L("正在与另一台设备同步…","Syncing with the other device…")).frame(maxWidth:.infinity)
        case .listening:
            VStack(alignment:.leading,spacing:12) {
                Text(L("正在等待另一台设备","Waiting for the other device")).font(.headline)
                Text(progress.address).font(.title.monospacedDigit()).textSelection(.enabled)
                Text(L("请在另一台设备输入此地址并开始同步。端口为 47382，接收一次或等待 3 分钟后自动停止。","Enter this address on your other device and start syncing. This Mac listens on port 47382 for one sync or up to three minutes."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }.preferencesGroup()
        case .failed(let error):
            VStack(alignment:.leading,spacing:8) {
                Label(L("未完成同步","Sync didn’t finish"),systemImage:"exclamationmark.triangle").font(.headline)
                Text(reason(error)).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }.preferencesGroup()
        }
    }
    private var selection:some View {
        VStack(alignment:.leading,spacing:12) {
            if useFile {
                Text(L("选择完整的本机累计快照（JSON）。筛选后的导出、团队报告和设备合计均不可用。","Select a complete, all-time JSON snapshot of local usage. Filtered exports, team reports, and combined device totals won’t work."))
                    .fixedSize(horizontal:false,vertical:true)
                SnapshotPicker(file:$file)
            } else if available.isEmpty {
                Text(L("暂无可选工具","No tools available")).font(.headline)
                Text(L("已暂停、有排除时段或未接入的工具不会列出。","Paused or disconnected tools and tools with excluded periods aren’t listed.")).foregroundStyle(Color.previewDetail)
            } else {
                HStack {
                    Text(L("选择本次读取的工具","Choose tools for this sync")).font(.headline)
                    Spacer()
                    Button(picked.count==available.count ? L("取消全选","Deselect All"):L("全选","Select All")) {
                        selected=picked.count==available.count ? []:Set(available)
                    }.buttonStyle(.link).probedAction("transfer.all",flag:"TP_PAIR_TRANSFER_UI")
                }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:3),spacing:11) {
                    ForEach(available,id:\.self) {id in
                        Toggle(PairProgress.providers[id]?.rawValue ?? id,isOn:Binding(
                            get:{selected.contains(id)},
                            set:{if $0 {selected.insert(id)} else {selected.remove(id)}}))
                            .toggleStyle(.checkbox).accessibilityIdentifier("transfer."+id)
                    }
                }.preferencesGroup()
                Text(L("将独立读取所选工具的完整本机用量日志，不受主窗口筛选限制。已暂停或有排除时段的工具不参与。","Touken reads all local usage logs for these tools, ignoring dashboard filters. Paused tools and tools with exclusions aren’t included."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }
            Text(L("先在本机核对，确认后才会同步。","Review your local usage first. Nothing syncs until you confirm.")).foregroundStyle(Color.previewDetail)
        }
    }
    private func review(_ step:PairStep)->some View {
        VStack(alignment:.leading,spacing:12) {
            if useFile,let file {
                VStack(alignment:.leading,spacing:4) {
                    SnapshotName(file:file)
                    Text(step.details?.description ?? L("日期和来源未知","Dates and sources unavailable"))
                        .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                }
            } else {
                Text(picked.compactMap{PairProgress.providers[$0]?.rawValue}.joined(separator:L("、",", ")))
                    .font(.headline).fixedSize(horizontal:false,vertical:true)
            }
            VStack(spacing:8) {
                LabeledContent(L("本机记录","On this Mac"),value:L("\((step.count ?? 0).formatted()) 条","\((step.count ?? 0).formatted()) record\((step.count ?? 0) == 1 ? "" : "s")"))
                LabeledContent(L("用量合计（含缓存读取）","Total usage including cache reads"),value:AppLanguage.tokens(step.total ?? 0))
                LabeledContent(L("其中无法去重","Unable to check for duplicates"),value:AppLanguage.tokens(step.uncertain ?? 0))
            }.monospacedDigit().preferencesGroup()
            if step.incomplete==true {
                Label(L("部分来源缺少记录，两端合计可能无法显示。","Some sources have missing records. A combined total may be unavailable."),systemImage:"exclamationmark.triangle")
            }
            if server {
                if progress.hosts.isEmpty {
                    Text(L("未找到本机私网地址。请连接可信私网后重新选择。","No private address found. Join a trusted private network, then try again."))
                } else {
                    Picker(L("本机地址","This Mac’s address"),selection:$progress.host) {
                        ForEach(progress.hosts,id:\.self){Text($0).tag($0)}
                    }.pickerStyle(.menu)
                }
            } else {
                LabeledContent(L("接收端地址","Receiver address")) {
                    TextField(L("私网 IPv4","Private IPv4 address"),text:$progress.host).textFieldStyle(.roundedBorder)
                        .frame(width:200).probedAction("transfer.host",flag:"TP_PAIR_TRANSFER_UI")
                }
                if !progress.address.isEmpty && !progress.canStart(role) {
                    Text(L("请输入接收端显示的私网 IPv4 地址。","Enter the private IPv4 address shown on the receiving device.")).foregroundStyle(Color.previewDetail)
                }
            }
            Text(L("仅在可信私网使用。双方交换用量汇总、活跃日期和去重核对值，不发送对话原文、项目、账号或路径。","Use a trusted private network. Devices exchange usage summaries, active dates, and fingerprints to identify duplicates. Conversation text, projects, accounts, and file paths stay private."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func reason(_ error:String)->String {
        switch error {
        case "runtime":return L("请确认已安装官方签名的 Node.js 24.2 或更高版本。","Make sure an officially signed build of Node.js 24.2 or later is installed.")
        case "changed":return L("配对已变化。请关闭后重新选择配对目录。","This pairing has changed. Close this window and select the pairing folder again.")
        case "invalid":return L("无法核对本机用量。请重新选择用量来源。","Couldn’t verify local usage. Select your usage sources again.")
        case "empty":return L("没有可同步的记录。请确认所选工具或快照中有可读取的用量。","Nothing to sync. Check that the selected tools or snapshot contain readable usage records.")
        case "expired":return L("本次等待已超时，请在两台设备都准备好后重新核对。","Timed out. Review usage again when both devices are ready.")
        case "older":return L("快照过旧或覆盖范围缩小。请使用与上次相同的工具范围和最新累计记录。","This snapshot is older or covers less data. Use the latest all-time records for the same tools as before.")
        case "unavailable":return L("无法读取同步所需的文件。请检查配对目录和用量来源的访问权限。","Can’t read the files needed to sync. Check permissions for the pairing folder and usage sources.")
        default:return L("确认两台 Mac 在同一可信私网中，接收端正在等待，地址和端口 47382 可用。请在「系统设置 → 隐私与安全性 → 本地网络」检查 Touken 的权限。","Check the private network, the receiver’s address and port 47382. Make sure the receiver is ready and Touken is allowed in System Settings → Privacy & Security → Local Network.")
        }
    }
}
