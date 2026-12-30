import SwiftUI

struct ReadingRecovery:View {
    let history:Bool
    let legacy:Bool
    let showUpdates:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label(history ? L("本机历史需要检查","Check your local history") : L("无法读取暂停和排除规则","Can’t read pause and exclusion rules"),systemImage:"exclamationmark.triangle")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if history {
                Text(L("无法安全核对上次未完成的恢复，已停止读取用量、查询额度和导出。","Touken couldn’t verify an interrupted restore. Usage tracking, quota checks, and exports are on hold."))
                Text(legacy
                     ? L("旧版留下了另一份历史，无法确认哪些工具已完成恢复。请先备份整个历史目录，包括隐藏的 .restore- 文件夹，再逐个核对工具的记录。不要删除或覆盖任何一份。","A previous version left a second copy of your history. It’s unclear which tools were restored. Back up the entire history folder, including hidden .restore- folders, then review each tool’s records. Don’t delete or overwrite either copy.")
                     : L("请保留本机历史和备份，检查历史目录的访问权限后重新打开。请勿手动删除恢复中的文件。","Keep your local history and backups. Check the history folder’s permissions and reopen Touken. Don’t delete any files involved in the restore."))
                    .foregroundStyle(.secondary)
                Button(L("在访达中显示历史目录","Show History Folder in Finder")) {NSWorkspace.shared.activateFileViewerSelecting([History.location])}
            } else {
                Text(L("为避免重新计入已排除的记录，已停止读取用量、查询额度和导出。原有规则和本机历史均已保留。","Usage tracking, quota checks, and exports are on hold to keep excluded records out of your totals. Your rules and local history are intact."))
                Text(L("请先退出 Touken，从最近一次正常的偏好设置备份恢复本应用的设置，再重新打开。用量历史备份不包含这些规则。","Quit Touken, restore its settings from the last working backup of your preferences, then reopen it. Usage backups don’t include these rules."))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(PreferencePane.updates.title,action:showUpdates)
                    .buttonStyle(PreviewAction()).accessibilityIdentifier("recovery.updates")
                    #if FIRST_RUN_TEST
                    .background(ButtonProbe(name:"recovery.updates"))
                    #endif
                Spacer()
                Button(L("退出 Touken","Quit Touken")){NSApp.terminate(nil)}.keyboardShortcut(.defaultAction)
                    .buttonStyle(PreviewAction())
            }
        }
        .fixedSize(horizontal:false,vertical:true)
        .frame(maxWidth:460,alignment:.leading)
        .frame(minWidth:640,maxWidth:.infinity,minHeight:420,maxHeight:.infinity)
        .accessibilityIdentifier("rules.recovery")
    }
}

struct DataPreferences:View {
    @State private var devices=false
    @Bindable var model:Model
    @State private var group:LocalRules.Group?
    @State private var choosing=false
    @State private var confirmPause=false
    @State private var working=false
    private var rules:LocalRules {model.rules}
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(L("数据管理","Data Management")).font(.system(size:20,weight:.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                trackingControls
            }.frame(minHeight:30)
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    groupSection(L("读取与隐私","Tracking & Privacy"),id:"privacy") {
                        trackingDetails
                    }
                    groupSection(PreviewPage.detection.localizedTitle,id:"detection") {
                        section(L("模型指纹库","Model fingerprints"),
                                L("管理本机指纹库的下载、更新和移除。","Download, update, or remove the fingerprint library on this Mac.")) {
                            Button(L("管理指纹库…","Manage Library…")){
                                model.ui.openDetectionLibrary=true
                                model.settings=false
                            }.disabled(model.settingsLocked)
                                .accessibilityIdentifier("data.detectionLibrary")
                        } content:{EmptyView()}
                    }
                    groupSection(L("统计范围","Usage Scope"),id:"scope") {
                        projectGroups
                        Divider()
                        excludedPeriods
                    }
                    groupSection(L("备份与恢复","Backup & Restore"),id:"backup") {
                        HistoryBackupControls(model:model)
                    }
                    groupSection(L("设备和团队","Devices & Teams"),id:"devices") {
                        personalDevices
                        Divider()
                        teamSync
                    }
                }.padding(.vertical,2)
            }.preferenceScrolling()
            HStack {
                if working || model.clearing { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("完成","Done")){model.settings=false}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }.padding(22)
        .disabled(working || model.clearing)
        .alert(L("暂停读取用量和查询额度？","Pause tracking and quota checks?"),isPresented:$confirmPause) {
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("暂停全部","Pause All")){working=true;Task {await model.pauseEverything();working=false}}
        } message:{Text(L("暂停本机读取与在线查询，停止定时团队同步，保留历史和登录。恢复时可选择补录。跳过的用量可能仍在本机和备份中，不计入统计或导出。Claude Code 已接入的状态栏和工具调用保护仍会运行，可在「工具与账户」撤销。","Scheduled team sync stops. Touken keeps your history and sign-ins. When you resume, you can include usage from the pause. Skipped usage may remain on this Mac or in backups, but stays out of totals and exports. Claude Code’s status line and tool protection keep running. You can remove them in Tools & Accounts."))}
        .sheet(item:$group){value in ProjectEditor(model:model,draft:value)}
        .sheet(isPresented:$choosing){ExcludeDates(model:model)}
        .sheet(isPresented:$devices,onDismiss:{model.ui.managingPair=false}) {
            PairHub(model:model,setup:ClaudeSetup.application,close:{devices=false})
        }
        .onChange(of:model.ui.managingPair) {if !model.ui.managingPair {devices=false}}
        .sheet(item:Binding(get:{model.ui.teamClient},set:{model.ui.teamClient=$0})) {client in
            TeamView(tools:client.tools,run:client.run,stop:{client.stop()},close:{model.ui.teamClient=nil},
                     scheduler:model.teamSchedule,startSchedule:{code in
                         guard model.ui.teamClient===client else {return}
                         model.teamSchedule.start(client:client,confirm:code,model:model)
                     },currentTools:{model.pairTools})
                .onDisappear {client.stop()}
        }
        .onDisappear {devices=false;model.ui.managingPair=false;model.ui.teamClient=nil}
    }
    private func groupSection<Content:View>(_ title:String,id:String,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("data.group."+id)
            VStack(alignment:.leading,spacing:12) {content()}.preferencesGroup()
        }
    }

    @ViewBuilder private var trackingControls:some View {
        if rules.allSuspended != nil {
            Text(L("已暂停读取用量和查询额度","Tracking and checks paused")).foregroundStyle(Color.previewDetail)
            Menu(L("恢复读取和查询","Resume Tracking & Checks")) {
                Button(L("从现在开始，跳过暂停期间","Resume Now and Skip the Gap")){resume(false)}
                    .disabled(!rules.canSkipPause(at:Date()))
                Button(L("同时补录暂停期间的用量","Include Usage While Paused")){resume(true)}
            }.fixedSize().accessibilityIdentifier("data.resume")
        } else {
            Button(L("暂停读取和查询…","Pause Tracking & Checks…")){confirmPause=true}
                .accessibilityIdentifier("data.pause")
        }
    }

    @ViewBuilder private var trackingDetails:some View {
        if let paused=rules.allSuspended,rules.canSkipPause(at:Date()),let warning=rules.skipSyncWarning(paused) {
            Text(warning).font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
        }
        if rules.allSuspended != nil && !rules.canSkipPause(at:Date()) {
            Label(L("部分工具的暂停起点缺失或晚于当前时间，无法安全跳过暂停期间。请检查系统时间或恢复设置备份。选择补录会计入暂停期间的用量。","Some tools have missing or future pause times. Touken can’t safely skip the gap. Check the clock or restore a settings backup. If you include the gap, usage during the pause will count."),systemImage:"exclamationmark.triangle")
                .foregroundStyle(.primary).fixedSize(horizontal:false,vertical:true)
        }
        if rules.allSuspended != nil {
            Text(L("暂停期间保留历史和登录。Claude Code 已接入的状态栏和工具调用保护仍会运行，可在「工具与账户」撤销。","Your history and sign-ins are intact. Claude Code’s status line and tool protection stay active if enabled. Remove them in Tools & Accounts."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            Divider()
        }
        section(L("隐藏项目名","Hide project names"),model.privacyNotice) {
            ProjectPrivacyToggle(model:model).labelsHidden().toggleStyle(.switch)
                .accessibilityLabel(L("隐藏项目名","Hide project names"))
        } content: {EmptyView()}
        Divider()
        section(L("在本机分析会话","Analyze sessions on this Mac"),L("在本机识别 Codex 和 Claude Code 的任务类型、失败与重试，估算 Codex 输出速度。只在内存中分析，不保存或上传对话原文。","Identify tasks, failures, and retries in Codex and Claude Code, and estimate Codex output speed. Analysis runs in memory on this Mac. Touken never saves or uploads conversation text.")) {
            Toggle(L("分析会话","Analyze turns"),isOn:Binding(get:{model.analyzesTurns},set:{model.setTurnAnalysis($0)}))
                .labelsHidden().toggleStyle(.switch).disabled(model.clearing)
                .accessibilityLabel(L("在本机分析会话","Analyze turns on this Mac")).accessibilityIdentifier("settings.turns")
        } content: {
            Text(model.analyzesTurns ? L("关闭后不再分析，已导出的文件不受影响。","Turning this off stops analysis. Existing exports stay as they are."):L("开启后会重新读取已连接的工具。可在「会话分析」中查看每轮用量。","Turning this on rescans connected tools. See usage per turn in Sessions."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if model.analyzesTurns {
                SessionTitleToggle(model:model)
                Text(model.privacy ? L("隐藏项目名时也会隐藏会话标题。","Session titles are hidden along with project names.") : SessionTitleToggle.notice)
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private var projectGroups:some View {
        let hasProjects = !model.privacy && model.originalSnapshot.names.keys.contains(where:{$0 != "-"})
        return section(L("项目名称与分组","Project names and groups"),L("不同路径的同名项目会编号。合并只影响统计，不会改动文件夹。","Numbers distinguish same-named folders at different paths. Merging only affects reports.")) {
            if hasProjects {
                Button(L("重命名或合并…","Rename or Merge…")){group=LocalRules.Group(title:"",keys:[])}
            }
        } content: {
            if model.privacy {
                Text(L("关闭「隐藏项目名」后可以编辑项目分组。","Turn off Hide project names to edit groups.")).foregroundStyle(Color.previewDetail)
            } else {
                ForEach(rules.groups) { g in
                    HStack {
                        Label(g.title,systemImage:"folder").lineLimit(2).truncationMode(.middle).help(g.title)
                            .textSelection(.enabled).accessibilityLabel(g.title)
                        Spacer()
                        Text(L("\(g.keys.count) 个项目",AppLanguage.count(String(g.keys.count),"project"))).monospacedDigit().foregroundStyle(Color.previewDetail)
                        Button(L("编辑","Edit")){group=g}.accessibilityLabel(L("编辑 ","Edit ")+g.title)
                        Button(g.keys.count==1 ? L("恢复原名","Reset Name"):L("取消合并","Unmerge")){
                            model.updateRules{$0.groups.removeAll{$0.id==g.id}}
                        }.accessibilityLabel((g.keys.count==1 ? L("恢复原名 ","Reset name for "):L("取消合并 ","Unmerge "))+g.title)
                    }
                }
                if !hasProjects {
                    Text(L("暂无可编辑的项目。","No projects to edit yet.")).foregroundStyle(Color.previewDetail)
                }
            }
        }
    }

    private var excludedPeriods:some View {
        section(L("排除时段","Excluded periods"),L("统计、图表和导出会跳过这些时段。原始记录和本机摘要会保留，重新读取后仍然排除。","These periods stay out of totals, charts, and exports, even after a rescan. Original records and local summaries are kept.")) {
            Button(L("按日期排除…","Exclude Dates…")){choosing=true}
        } content: {
            ForEach(rules.exclusionGroups) { batch in
                if batch.items.count>1 {
                    HStack(alignment:.firstTextBaseline) {
                        DisclosureGroup {
                            ForEach(batch.items) {rule in exclusionRow(rule)}
                        } label: {Text(batch.pauseTitle).monospacedDigit()}
                        Button(L("取消整组排除","Remove Group Exclusion")){
                            model.updateRules{$0.exclusions.removeAll{$0.operation==batch.id}}
                        }.accessibilityLabel(L("取消整组排除 ","Remove exclusion for ")+batch.pauseTitle)
                    }
                } else if let rule=batch.items.first {exclusionRow(rule)}
            }
            if rules.exclusions.contains(where:{$0.seenAtStart != nil}) {
                Text(L("有些工具只记录到秒。暂停当秒尚未读取的记录也会排除。","Some tools record time to the nearest second. Unread entries from the second you paused will also be excluded."))
                    .font(ToukenType.detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private var personalDevices:some View {
        section(L("个人设备","Personal devices"),L("与另一台设备配对，核对两端用量并去重。每次同步前都由你确认。","Pair a device to compare usage and remove duplicates. You approve each sync.")) {
            Button(L("管理设备…","Manage Devices…")){
                guard !model.settingsLocked else {return}
                model.ui.managingPair=true
                devices=true
            }.accessibilityIdentifier("settings.pair")
        } content: {EmptyView()}
    }

    private var teamSync:some View {
        let schedule=model.teamSchedule,phase=schedule.phase
        return section(L("团队同步","Team Sync"),phase.title+" · "+phase.explanation) {
            Button(L("管理团队同步…","Manage Team Sync…")){
                guard !model.settingsLocked else {return}
                model.ui.teamClient=TeamClient(setup:ClaudeSetup.application,tools:model.pairTools)
            }.accessibilityIdentifier("settings.team")
        } content: {
            if schedule.active {
                let cadence=schedule.every==60 ? L("每小时","Hourly"):L("每天","Daily")
                Text(cadence+" · "+schedule.toolNames.joined(separator:L("、",", ")))
                    .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Text(L("最近送达 ","Last delivery · ")+schedule.deliveryText).monospacedDigit()
                    Spacer()
                    Button(L("停止定时同步","Stop Scheduled Sync")){schedule.stop()}.disabled(schedule.stopping)
                }
            } else if let message=schedule.message {
                Text(message).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private func exclusionRow(_ rule:LocalRules.Exclusion)->some View {
        let label=rule.displayPeriod
        return HStack {
            Text(label).monospacedDigit().fixedSize(horizontal:false,vertical:true)
            Spacer()
            Button(L("取消排除","Remove Exclusion")){model.updateRules{$0.exclusions.removeAll{$0.id==rule.id}}}
                .accessibilityLabel(L("取消排除 ","Remove exclusion for ")+label)
        }
    }
    func resume(_ include:Bool) {
        working=true
        Task {await model.resumeEverything(includeGap:include);working=false}
    }
    private func section<A:View,V:View>(_ title:String,_ note:String,@ViewBuilder action:()->A,@ViewBuilder content:()->V)->some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(title).font(ToukenType.body.weight(.semibold))
                Spacer()
                action()
            }
            Text(note).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            content()
        }
    }
}
extension LocalRules.Exclusion {
    // The editor takes inclusive dates, but the stored end is exclusive.
    // A pause is a precise instant, even if it happens to fall at midnight.
    var displayPeriod:String {
        let c=calendar
        guard seenAtStart==nil,start==c.startOfDay(for:start),end==c.startOfDay(for:end),
              let last=c.date(byAdding:.day,value:-1,to:end),last>=start else { return title }
        let days=PreferenceLayout.date(start)+(last==start ? "":L(" 至 "," to ")+PreferenceLayout.date(last))
        return (tool ?? L("全部工具","All Tools"))+" · "+days
    }
}

private struct ProjectEditor:View {
    let model:Model
    @State var draft:LocalRules.Group
    @State private var search=""
    @Environment(\.dismiss) private var dismiss
    private var title:String {draft.title.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var nameError:String? {
        if title.count>72 {return L("显示名称最多 72 个字符。","Use up to 72 characters for the display name.")}
        if title.contains("/") || title.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) {
            return L("名称中不能包含斜杠 / 或控制字符。","Names can’t contain slashes (/) or control characters.")
        }
        if model.rules.groups.contains(where:{$0.id != draft.id && $0.title==title}) {
            return L("已使用这个名称，请换一个。","That name is already in use. Choose another.")
        }
        return nil
    }
    var body:some View {
        let names=model.originalSnapshot.names
        let occupied=Set(model.rules.groups.filter{$0.id != draft.id}.flatMap(\.keys))
        let ids=names.keys.filter {key in
            key != "-" && !occupied.contains(key) && (search.isEmpty || names[key]!.localizedCaseInsensitiveContains(search))
        }.sorted{names[$0]! < names[$1]!}
        VStack(alignment:.leading,spacing:12) {
            Text(L("重命名或合并项目","Rename or merge projects")).font(.system(size:20,weight:.bold))
            Text(L("选一个项目可更改显示名称，选多个会合并统计。","Select one project to rename it, or several to combine their usage.")).foregroundStyle(Color.previewDetail)
            LabeledContent(L("显示名称","Display name")) {
                TextField(L("显示名称","Display name"),text:$draft.title).labelsHidden().textFieldStyle(.roundedBorder)
            }
            if let nameError {
                Label(nameError,systemImage:"exclamationmark.circle").font(ToukenType.body)
            }
            TextField(L("搜索项目","Search projects"),text:$search).textFieldStyle(.roundedBorder)
            Group {
                if ids.isEmpty {
                    Text(search.isEmpty ? L("没有可选的项目。已合并的项目可在原分组中编辑。","No projects available. Edit merged projects in their existing groups."):L("没有匹配的项目。","No matching projects."))
                        .foregroundStyle(.secondary).frame(maxWidth:.infinity)
                } else {
                    List(ids,id:\.self) { key in
                        Toggle(names[key]!,isOn:Binding(get:{draft.keys.contains(key)},set:{on in
                            if on {draft.keys.insert(key)} else {draft.keys.remove(key)}
                        }))
                    }
                }
            }.frame(height:245).clipShape(PreviewContour.row)
            HStack {
                Text(L("已选 \(draft.keys.count) 个项目","\(draft.keys.count) project\(draft.keys.count == 1 ? "" : "s") selected")).foregroundStyle(.secondary)
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("保存","Save")){
                    draft.title=title
                    model.updateRules { rules in
                        var replacement=draft
                        if let old=rules.groups.first(where:{$0.id==draft.id}),old.keys != draft.keys {
                            // A changed membership must not silently broaden an active filter.
                            replacement=LocalRules.Group(title:title,keys:draft.keys)
                        }
                        rules.groups.removeAll{$0.id==draft.id}
                        rules.groups.append(replacement)
                    }
                    dismiss()
                }.disabled(draft.keys.isEmpty || title.isEmpty || nameError != nil).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:492).opacity(model.privacy ? 0:1)
        .onChange(of:model.privacy){if model.privacy {dismiss()}}
    }
}
extension Model {
    @MainActor func exclusionImpact(for tool:String?)->String? {
        let affected=syncEligibleTools.filter {tool == nil || PairProgress.providers[$0]?.rawValue==tool}
        guard !affected.isEmpty else {return nil}
        let names=affected.compactMap{PairProgress.providers[$0]?.rawValue}.joined(separator:L("、",", "))
        var text=L("排除期间，\(names) 的所有日期都无法同步。取消排除后可恢复同步。","All dates for \(names) will be unavailable for sync until you remove the exclusion.")
        if affected.contains(where:teamSchedule.uses) {
            text+=L("当前团队定时同步也会停止。取消排除后，需在「团队同步」中重新开启。"," Your team schedule will stop. After removing the exclusion, restart the schedule in Team Sync.")
        }
        return text
    }
}

private struct ExcludeDates:View {
    let model:Model
    @Environment(\.dismiss) private var dismiss
    @State private var tool = -1
    @State private var start=Date()
    @State private var end=Date()
    var body:some View {
        let a=calendar.startOfDay(for:start), b=calendar.date(byAdding:.day,value:1,to:calendar.startOfDay(for:end))!
        let count=model.snapshot.readings.enumerated().reduce(0){n,p in
            n + ((tool<0 || p.offset==tool) ? p.element.rows.lazy.filter{$0.date>=a && $0.date<b}.count:0)
        }
        VStack(alignment:.leading,spacing:16) {
            Text(L("按日期排除用量","Exclude usage by date")).font(.system(size:20,weight:.bold))
            VStack(spacing:12) {
                LabeledContent(L("工具","Tool")) {
                    Picker(L("工具","Tool"),selection:$tool){
                        Text(L("全部工具","All Tools")).tag(-1)
                        ForEach(clients.indices,id:\.self){Text(clients[$0]).tag($0)}
                    }.labelsHidden().fixedSize()
                }
                DatePicker(L("开始日期","Start date"),selection:$start,in:...Date(),displayedComponents:.date)
                DatePicker(L("结束日期（含当天）","End date (inclusive)"),selection:$end,in:...Date(),displayedComponents:.date)
            }.preferencesGroup()
            Text(a<b ? L("将排除 \(count.formatted()) 条现有记录。今后补录的同一时段记录也会排除。可随时取消排除。","This excludes \(count.formatted()) existing record\(count == 1 ? "" : "s") and any later imports for the same dates. You can undo this at any time."):L("结束日期不能早于开始日期。","The end date can’t come before the start date."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if a<b,let warning=model.exclusionImpact(for:tool<0 ? nil:clients[tool]) {
                Label(warning,systemImage:"exclamationmark.triangle")
                    .fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("确认排除","Exclude")){model.updateRules{$0.exclude(tool<0 ? nil:clients[tool],from:a,until:b)};dismiss()}.disabled(a>=b)
            }
        }.padding(22).frame(width:420)
    }
}
