import SwiftUI
import UniformTypeIdentifiers
import UsageCore

@Observable final class ExtensionInspection {
    struct Request:Identifiable,Sendable {
        let id=UUID()
        let directory:URL?
        let days:Int, until:Date, epoch:Int, rules:LocalRules
        var from:Date {until.addingTimeInterval(-Double(days)*86400)}
        var gap:Bool {
            rules.exclusions.contains {
                ($0.tool==nil || $0.tool==Provider.claude.rawValue) && $0.coverageStart<until && $0.end>from
            }
        }
    }
    #if CANDIDATE_TEST
    var home:URL?
    #else
    private let home:URL?=FileManager.default.homeDirectoryForCurrentUser
    #endif
    private(set) var request:Request?
    private(set) var review:ExtensionReview?
    private(set) var failed=false
    func clear() {request=nil;review=nil;failed=false}

    @MainActor static func blocked(_ model:Model)->String? {
        let tool=Provider.claude.rawValue
        if model.privacy {return L("目前已隐藏项目名称。关闭「隐藏项目名」后才能查看扩展名称和目录。","Turn off Hide Project Names to see extension names and folders.")}
        if model.readingBlocked || model.clearing {return L("目前无法读取本机数据。请先在「设置」中检查数据状态。","Local data is unavailable. Check its status in Settings.")}
        if model.rules.allSuspended != nil || model.paused.contains(tool) || model.rules.pausedSince[tool] != nil {
            return L("已暂停读取 Claude Code。请先在「设置」中恢复读取。","Resume Claude Code tracking in Settings first.")
        }
        guard model.connected,let reading=model.snapshot.readings.first(where:{$0.tool==tool}),
              !reading.paused && !reading.unavailable else {
            return L("未能读取 Claude Code 的本机会话。请先在「设置」中检查连接。","Can’t read local Claude Code sessions. Check the connection in Settings.")
        }
        return nil
    }
    @MainActor func begin(_ model:Model,directory:URL?,days:Int,now:Date=Date()) {
        clear()
        guard Self.blocked(model)==nil,model.analyzesTurns,[7,30,90].contains(days) else {return}
        request=Request(directory:directory,days:days,until:now,epoch:model.ui.privacyEpoch,rules:model.rules)
    }
    @MainActor private func current(_ selection:Request,_ model:Model)->Bool {
        guard request?.id==selection.id,!Task.isCancelled else {return false}
        guard Self.blocked(model)==nil,model.analyzesTurns,model.ui.privacyEpoch==selection.epoch,
              model.rules==selection.rules else {clear();return false}
        return true
    }
    @MainActor func read(_ selection:Request,model:Model) async {
        guard current(selection,model),let home else {return}
        let job=Task.detached(priority:.userInitiated) {
            let url=selection.directory
            let scoped=url?.startAccessingSecurityScopedResource()==true
            defer {if scoped {url?.stopAccessingSecurityScopedResource()}}
            return try ExtensionReview.scan(home:home,directory:url,from:selection.from,until:selection.until,
                                            coverageGap:selection.gap) {
                selection.rules.visible($0,Provider.claude.rawValue)
            }
        }
        let result=await withTaskCancellationHandler(operation:{try? await job.value},onCancel:{job.cancel()})
        guard current(selection,model) else {return}
        failed=result==nil
        review=result
    }
}

struct ExtensionButton:View {
    let model:Model
    var body:some View {
        Button(L("扩展使用…","Extensions…")){model.ui.checkingExtensions=true}
            .controlSize(.small).accessibilityIdentifier("extensions.show")
            .help(L("检查 Claude Code 的 MCP 服务、技能、命令和子代理","Review Claude Code MCP servers, skills, commands, and subagents"))
    }
}

struct ExtensionSheet:View {
    let model:Model
    let inspection:ExtensionInspection
    @Environment(\.dismiss) private var dismiss
    @State private var picking=false
    @State private var days=30
    @State private var unseenOnly=false
    @State private var enabling=false
    private var blocked:String? {ExtensionInspection.blocked(model)}
    private var title:String {
        guard let request=inspection.request else {return "Claude Code"}
        guard let path=request.directory?.path else {return L("个人配置 · 所有项目","Personal settings · All projects")}
        return L("项目配置 · ","Project settings · ")+path.unicodeScalars.map{CharacterSet.controlCharacters.contains($0) ? "�":String($0)}.joined()
    }
    private func start(_ directory:URL?) {
        unseenOnly=false
        inspection.begin(model,directory:directory,days:days)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                Image(systemName:"puzzlepiece.extension").font(.title2).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(L("扩展使用情况","Extension Usage")).font(.system(size:18,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    Text(blocked == nil ? title:"Claude Code").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.previewDetail).help(blocked == nil ? title:"Claude Code")
                }
                Spacer()
                if blocked==nil && model.analyzesTurns {
                    if inspection.request != nil {
                        Button(L("更换范围","Change Scope")){inspection.clear();unseenOnly=false}.fixedSize()
                    }
                    Picker(L("时间范围","Date range"),selection:$days) {
                        ForEach([7,30,90],id:\.self){n in Text(L("近 \(n) 天","Last \(AppLanguage.count(String(n),"day"))")).tag(n)}
                    }.labelsHidden().fixedSize()
                    .onChange(of:days) {_,_ in if let request=inspection.request {start(request.directory)}}
                }
            }
            Divider()
            if let blocked {
                Text(blocked).fixedSize(horizontal:false,vertical:true)
            } else if !model.analyzesTurns {
                Text(L("需要先开启本机会话分析","Turn on local session analysis first")).font(.headline)
                Text(L("开启后会重新读取已连接的 Codex 和 Claude Code 日志，在本机分析会话，不保存或上传对话原文。可在「设置 → 数据管理」关闭。","Touken will reread connected Codex and Claude Code logs on this Mac without saving or uploading conversation text. Turn it off in Settings → Data Management."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                Button(L("开启并重新读取","Enable and Rescan")){enabling=true;model.setTurnAnalysis(true)}
                    .accessibilityIdentifier("extensions.enable")
            } else if let request=inspection.request {
                if let review=inspection.review {results(review,request)}
                else if inspection.failed {
                    Text(L("无法读取配置或会话。请检查目录是否仍在原处，或更换检查范围。","Can’t read settings or sessions. Check that the folder still exists or choose a different scope."))
                } else {
                    ProgressView(L("正在核对调用记录…","Checking calls…")).frame(maxWidth:.infinity,minHeight:130)
                }
            } else {
                Text(L("检查 MCP 服务、技能、命令和子代理","Review MCP servers, skills, commands, and subagents")).font(.headline)
                Text(L("选择范围后才会读取本机会话。检查项目时，也会核对个人配置中的同名扩展。不会修改配置，关闭后清除结果。","Choose a scope to start reading local sessions. Project reviews also check for duplicate names in personal settings. No settings are changed. Closing this window clears the results."))
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:12) {
                    GridRow {
                        Button(L("检查个人配置","Review Personal Settings")){start(nil)}.accessibilityIdentifier("extensions.user").fixedSize()
                        Text(L("在所有项目中按个人配置的扩展名称查找调用。","Look for calls across all projects using extension names from your personal settings."))
                    }
                    GridRow {
                        Button(L("选择项目…","Choose Project…")){picking=true}.accessibilityIdentifier("extensions.project").fixedSize()
                        Text(L("只统计工作目录位于所选项目内的会话。","Only include sessions whose working directory is inside the selected project."))
                    }
                }.fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                if blocked==nil,let request=inspection.request,inspection.review != nil || inspection.failed {
                    Button(L("重新检查","Check Again")){start(request.directory)}.accessibilityIdentifier("extensions.refresh")
                }
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width:586)
        .fileImporter(isPresented:$picking,allowedContentTypes:[.folder]) {result in
            if case let .success(url)=result,model.ui.checkingExtensions {start(url)}
        }
        .task(id:inspection.request?.id) {
            if let request=inspection.request {await inspection.read(request,model:model)}
        }
        .onChange(of:model.ui.privacyEpoch) {_,_ in
            if enabling && model.analyzesTurns {enabling=false} else {inspection.clear();dismiss()}
        }
        .onChange(of:blocked) {_,reason in if reason != nil {inspection.clear()}}
        .onChange(of:model.rules) {_,_ in inspection.clear()}
        .onExitCommand {dismiss()}
        .onDisappear {inspection.clear()}
    }

    @ViewBuilder private func results(_ review:ExtensionReview,_ request:ExtensionInspection.Request)->some View {
        let quiet=review.entries.filter{$0.status=="unseen"}
        let rows=unseenOnly ? quiet:review.entries
        if review.entries.isEmpty {
            Text(review.partial ? L("未能确认扩展配置","Couldn’t verify extension settings"):L("没有找到可检查的扩展","No extensions found")).font(.headline)
            Text(request.directory==nil ? L("可更换范围，检查项目单独配置的扩展。","Choose a different scope to check project-specific extensions."):L("请确认选中的是项目根目录。个人扩展需要单独检查。","Choose the project root. Review personal extensions separately."))
                .foregroundStyle(Color.previewDetail)
        } else {
            HStack {
                Text(L("\(review.entries.count) 项扩展 · \(review.sessions) 个助手会话","\(AppLanguage.count(String(review.entries.count),"extension")) · \(AppLanguage.count(String(review.sessions),"session"))")).font(.headline).monospacedDigit()
                Spacer()
                if !quiet.isEmpty {
                    Toggle(L("只看本期未见调用的 \(quiet.count) 项","Show only extensions with no calls (\(quiet.count))"),isOn:$unseenOnly).toggleStyle(.checkbox)
                        .accessibilityIdentifier("extensions.unseen")
                }
            }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(rows.indices,id:\.self) {i in
                        if i>0 {Divider()}
                        row(rows[i])
                    }
                }
            }.frame(height:min(265,CGFloat(review.entries.count)*45))
        }
        if review.partial {
            Label(request.gap ? L("这段时间含已排除的记录，只显示可核实的调用。","Some records are excluded. Only verified calls are shown."):L("已跳过 \(review.skipped) 项无法核实的记录或配置，次数可能偏低。","Skipped \(review.skipped) unverified entries. Counts may be low."),
                  systemImage:"exclamationmark.triangle").foregroundStyle(Color.previewDetail)
        } else if !review.entries.isEmpty {
            Text(review.sessions<3 ? L("少于 3 个助手会话。未找到调用的扩展暂列为「证据不足」。","Fewer than three assistant sessions. Extensions with no calls are marked “Insufficient data.”"):L("只统计能识别的调用。未见调用的扩展，可能在其他时间或环境中使用。","Only identifiable calls count. Other extensions may have been used at another time or in a different environment."))
                .font(.callout).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func row(_ entry:ExtensionReview.Entry)->some View {
        let type=["mcp":"MCP","agent":L("子代理","Subagent"),"command":L("命令","Command"),"skill":L("技能","Skill")][entry.kind] ?? entry.kind
        let status=["unseen":L("本期未见调用","No calls this period"),"ambiguous":L("同名，无法区分","Duplicate name")][entry.status] ?? L("证据不足","Insufficient data")
        return HStack(spacing:12) {
            Text(type).foregroundStyle(Color.previewDetail).frame(width:48,alignment:.leading)
            Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
            if entry.scope=="local" {Text(L("仅自己","Personal")).font(.callout).foregroundStyle(Color.previewDetail)}
            Spacer(minLength:4)
            if entry.status=="used",let last=entry.last {
                Text(L("\(entry.calls) 次",AppLanguage.count(String(entry.calls),"call"))).monospacedDigit().fixedSize()
                Text(L("最近 ","Last used ")+localText(last,"M/d HH:mm")).foregroundStyle(Color.previewDetail).monospacedDigit().fixedSize()
                    .help(localText(last,"yyyy/M/d HH:mm:ss"))
            } else {Text(status).foregroundStyle(Color.previewDetail).fixedSize()}
        }.frame(height:44).accessibilityElement(children:.combine)
    }
}
