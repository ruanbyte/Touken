import SwiftUI
import UniformTypeIdentifiers

struct ModelDefaultRequest:Encodable,Sendable {
    enum Action:String,Encodable {case status, preview, apply, previewUndo="preview-undo", undo}
    enum Scope:String,Encodable {
        case local, project
        var file:String {self == .local ? ".claude/settings.local.json":".claude/settings.json"}
    }
    let action:Action, directory:String, scope:Scope
    var model:String?
    var confirm:String?

    func confirmed(by response:ModelDefaultResult)->Self? {
        guard (action == .preview && response.state == .preview && model != nil && response.after==model) ||
              (action == .previewUndo && response.state == .undoPreview && model == nil),
              response.scope==scope.rawValue,let key=response.confirm,key.wholeMatch(of:#/[a-f0-9]{64}/#) != nil else {return nil}
        return Self(action:action == .preview ? .apply:.undo,directory:directory,scope:scope,model:model,confirm:key)
    }
}

struct ModelDefaultResult:Decodable,Sendable {
    enum State:String,Decodable {
        case idle, preview, applied, undoPreview, undone, unchanged, changed, conflict, invalidSettings
        case unsafe, busy, damaged, invalid, runtime, unavailable, paused
    }
    let state:State
    var scope:String?, before:String?, after:String?, confirm:String?, appliedAt:String?, installedModel:String?
    var merge:Bool?, missing:Bool?, removeFile:Bool?, active:Bool?
    init(_ state:State) {self.state=state}

    var error:String? {
        switch state {
        case .changed:return L("设置或备份在预览后有变化。请重新读取并核对。","Settings or backups changed since the preview. Reload and check again.")
        case .conflict:
            if let installedModel {
                return L("检测到后续更改，已保留当前设置。要撤销，请先将文件中的 model 还原为 ","Your later edits were kept. To undo the change, first set model in the file back to ")+installedModel+L("，再重新读取并预览撤销。",", then reload and preview the undo.")
            }
            return L("项目与备份不一致，或本文件已启用项目保护。请先核对目录或撤销项目保护。","The backup belongs to a different project or this file is protected. Check the folder or turn off project protection first.")
        case .invalidSettings:return L("无法安全编辑这个文件。请检查 JSON 格式、重复字段和模型名称。","Can’t edit this file safely. Check the JSON syntax, duplicate keys, and model name.")
        case .unsafe:return L("无法安全访问此目录。请选择自己的项目根目录，检查文件权限及链接。","Can’t safely access this folder. Select your project root and check permissions and links.")
        case .busy:return L("设置正在使用，请稍后重新读取。","Settings are in use. Try reloading shortly.")
        case .damaged:return L("无法核实备份。请保留 ~/.token-preview/model-defaults 下的记录，手动核对设置。","Can’t verify the backup. Keep the files in ~/.token-preview/model-defaults and check your settings manually.")
        case .invalid:return L("请检查项目目录和模型标识，例如 sonnet。","Check the project folder and model ID, such as sonnet.")
        case .runtime:return L("需要官方签名的 Node.js 24.2 或更高版本。","Install the official signed build of Node.js 24.2 or later.")
        case .unavailable:return L("无法确认操作结果。请重新读取设置后再试。","Couldn’t confirm the result. Reload settings and try again.")
        case .paused:return L("已暂停读取，可撤销之前的更改。","Tracking paused. You can still undo earlier changes.")
        default:return nil
        }
    }
}

struct ModelDefaultLink:View {
    let setup:ClaudeSetup?
    let enabled:Bool
    var suggestion:String?
    var project:String?
    var reviewModel:Model?
    @State private var showing=false

    var body:some View {
        Button(suggestion != nil ? L("为项目设置默认模型…","Set Project Default…"):(enabled ? L("管理…","Manage…"):L("撤销更改…","Undo Changes…"))) {showing=true}
            .accessibilityLabel(suggestion != nil ? L("为 Claude Code 项目设置默认模型","Set the default Claude Code model for this project"):L("管理 Claude Code 项目默认模型","Manage this project’s default Claude Code model"))
            .accessibilityIdentifier("defaults.open")
            .sheet(isPresented:$showing) {
                ModelDefaultSheet(setup:setup,enabled:enabled,project:project,suggestion:suggestion,reviewModel:reviewModel)
            }
    }
}

struct ModelDefaultSheet:View {
    private typealias Request=ModelDefaultRequest
    let setup:ClaudeSetup?, enabled:Bool, project:String?
    let reviewModel:Model?
    @State private var showingReview=false
    @Environment(\.dismiss) private var dismiss
    @State private var selecting=false
    @State private var directory:String?
    @State private var scope=Request.Scope.local
    @State private var draft:String
    @State private var result:ModelDefaultResult?
    @State private var confirmed:Request?
    @State private var busy=false
    @State private var notice:(text:String,success:Bool)?
    @State private var revision=0

    init(setup:ClaudeSetup?,enabled:Bool,project:String?=nil,suggestion:String?=nil,reviewModel:Model?=nil) {
        self.setup=setup;self.enabled=enabled;self.project=project
        self.reviewModel=reviewModel
        _draft=State(initialValue:suggestion ?? "")
    }
    #if CANDIDATE_TEST
    init(test:ClaudeSetup,folder:URL,suggestion:String) {
        self.init(setup:test,enabled:true,suggestion:suggestion)
        _directory=State(initialValue:folder.path)
    }
    #endif

    private var model:String {draft.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var reviewing:Bool {confirmed != nil}
    private var restoring:Bool {confirmed?.action == .undo}
    private func read() {
        notice=nil;confirmed=nil;result=nil;revision+=1
    }
    private func perform(_ request:Request) async {
        busy=true
        defer {busy=false}
        guard let setup else {result = .init(.unavailable);return}
        let response=await setup.projectDefault(request,enabled:enabled)
        guard !Task.isCancelled else {return}
        if request.action == .preview && response.state == .invalid && result?.state == .idle {
            notice=(L("请填写模型标识或别名，不能有空格、路径或启动参数。","Enter a model ID or alias without spaces, paths, or arguments."),false)
            return
        }
        confirmed=request.confirmed(by:response)
        if (response.state == .preview || response.state == .undoPreview) && confirmed == nil {
            result = .init(.unavailable);return
        }
        if request.action == .apply && response.state == .applied || request.action == .undo && response.state == .undone {
            notice=(request.action == .apply ? L("已写入设置。请在新会话中用 /model 核对。","Settings saved. Use /model in a new session to check."):L("已撤销默认模型更改。","Default model change undone."),true)
            result=await setup.projectDefault(Request(action:.status,directory:request.directory,scope:request.scope),enabled:enabled)
        } else {result=response}
    }
    private func run(_ request:Request) {
        guard !busy else {return}
        busy=true;notice=nil
        Task {await perform(request)}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                Image(systemName:"folder.badge.gearshape").font(.system(size:26)).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:3) {
                    Text(reviewing ? (restoring ? L("撤销默认模型更改","Undo Default Model Change"):L("确认默认模型","Confirm Default Model")):L("项目默认模型","Project Default Model"))
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Claude Code").foregroundStyle(.secondary)
                }
                Spacer()
                if busy {ProgressView().controlSize(.small)}
            }
            Divider()
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(L("项目目录","Project folder")).font(.headline)
                    Spacer()
                    if !reviewing {
                        Button(directory == nil ? L("选择文件夹…","Choose Folder…"):L("更换…","Change…")){selecting=true}
                            .accessibilityIdentifier("defaults.folder")
                    }
                }
                if let directory {
                    ViewThatFits(in:.vertical) {
                        Text(verbatim:directory).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        ScrollView {Text(verbatim:directory).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
                            .frame(height:92)
                    }.frame(maxHeight:96,alignment:.top)
                    if !reviewing {
                        HStack(spacing:14) {
                            Text(L("设置范围","Scope"))
                            Picker(L("设置范围","Scope"),selection:$scope) {
                                Text(L("个人","Personal")).tag(Request.Scope.local)
                                Text(L("项目共享","Shared")).tag(Request.Scope.project)
                            }.labelsHidden().pickerStyle(.segmented).frame(width:192)
                                .onChange(of:scope) {read()}
                        }
                    }
                    Text(scope.file).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    Text(scope == .local ? L("个人设置优先于项目共享设置。提交前请确认 Git 已忽略此文件。","Personal settings override shared ones. Make sure Git ignores this file before you commit."):L("提交此文件会影响其他成员。个人设置可覆盖这里的模型。","Committing this file affects your team. Personal settings can override this model."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(project.map{L("请为「","Choose the root folder for “")+$0+L("」选择项目根目录。请核对路径，同名项目可能位于不同目录。","”. Check the path, since projects in different folders can share a name.")} ??
                         L("选择项目根目录，查看这个项目的设置或撤销之前的更改。","Choose the project root to review settings or undo a change."))
                        .foregroundStyle(.secondary)
                }
            }
            if let directory,let result {
                Divider()
                details(result)
                if let notice {Label(notice.text,systemImage:notice.success ? "checkmark.circle":"info.circle").foregroundStyle(.secondary)}
                Divider()
                buttons(directory,result)
            } else {
                HStack {Spacer();close}
            }
        }
        .disabled(busy).interactiveDismissDisabled(busy || reviewing)
        .fixedSize(horizontal:false,vertical:true).padding(24).frame(width:548)
        .fileImporter(isPresented:$selecting,allowedContentTypes:[.folder]) {selection in
            if let folder=try? selection.get() {directory=folder.path;scope = .local;read()}
        }
        .task(id:revision) {
            if let directory {await perform(Request(action:.status,directory:directory,scope:scope))}
        }
    }
    @ViewBuilder private func details(_ response:ModelDefaultResult)->some View {
        if let error=response.error {
            Label(error,systemImage:"exclamationmark.triangle")
        } else {
            VStack(alignment:.leading,spacing:10) {
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:10) {
                    GridRow {
                        Text(L("当前设置","Current settings"))
                        Text(response.before ?? (response.missing == true ? L("文件不存在","File doesn’t exist"):L("未指定模型","No model specified"))).textSelection(.enabled)
                    }
                    if reviewing {
                        GridRow {
                            Text(restoring ? L("撤销后","After undo"):L("更改后","After change"))
                            Text(response.after ?? L("未指定模型","No model specified")).fontWeight(.semibold).textSelection(.enabled)
                        }
                    } else if enabled && response.state != .applied {
                        GridRow {
                            Text(L("默认模型","Default model"))
                            TextField(L("模型标识或别名，如 sonnet","Model ID or alias, e.g. sonnet"),text:$draft)
                                .textFieldStyle(.roundedBorder).frame(maxWidth:.infinity)
                                .accessibilityIdentifier("defaults.model")
                                .onChange(of:draft) {notice=nil}
                        }
                    }
                }
                if reviewing {
                    Text(restoring ? (response.removeFile == true ? L("将移除上次新建的设置文件。","The settings file created last time will be removed."):
                        (response.merge == true ? L("只还原模型字段，保留你后来修改的其他设置。","Only the model field will be restored. Your other edits will be kept."):L("将恢复更改前的设置。","The previous settings will be restored."))):
                        (response.missing == true ? L("将新建设置文件，只写入 model 字段。","A new settings file will contain only the model field."):L("仅更改 model 字段。写入前会在本机备份整个设置文件，其中可能包含密钥。","Only the model field will change. Touken backs up the entire file locally first. It may contain secrets.")))
                        .foregroundStyle(.secondary)
                } else if response.state == .applied {
                    let applied=response.appliedAt.flatMap {timestamp($0)}
                    let date=applied.map{localText($0,"yyyy/M/d HH:mm")}
                    if enabled,let reviewModel,let applied,let directory,let current=response.before {
                        Button(L("查看更改效果…","Review Results…")){showingReview=true}
                            .accessibilityIdentifier("defaults.review")
                            .sheet(isPresented:$showingReview) {
                                ModelReviewSheet(model:reviewModel,appliedAt:applied,installedModel:current,folder:directory)
                            }
                    }
                    Text((date.map{L("更改于 ","Changed ")+$0} ?? L("已由 Touken 设置","Set by Touken"))+L("。换用其他模型前，请先撤销这次更改。",". Undo this change before choosing another model."))
                        .foregroundStyle(.secondary)
                } else if enabled {
                    Text(model==response.before ? L("文件已指定这个模型。","This model is already set."):L("请确认账号可用此模型。会话选择和环境变量可能覆盖默认值。","Make sure your account has access. Session settings or environment variables may override this choice."))
                        .foregroundStyle(.secondary)
                } else {Text(L("此文件没有可撤销的更改。","No changes to undo in this file.")).foregroundStyle(.secondary)}
            }
        }
    }
    private func timestamp(_ text:String)->Date? {
        let f=ISO8601DateFormatter()
        f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        return f.date(from:text)
    }
    private var close:some View {Button(L("完成","Done")){dismiss()}.keyboardShortcut(.cancelAction)}
    private func buttons(_ directory:String,_ response:ModelDefaultResult)->some View {
        HStack {
            if let confirmed {
                Button(L("返回","Back")){read()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button(restoring ? L("确认撤销","Undo Change"):(response.missing == true ? L("创建并应用","Create and Apply"):L("备份并应用","Back Up and Apply"))){run(confirmed)}
                    .buttonStyle(PreviewAction(primary:true)).accessibilityIdentifier("defaults.confirm")
                    .disabled(!enabled && !restoring)
            } else {
                Spacer()
                close
                if response.error != nil {
                    Button(L("重新读取","Rescan")){read()}
                } else if response.state == .applied {
                    Button(L("预览撤销…","Preview Undo…")){run(Request(action:.previewUndo,directory:directory,scope:scope))}
                        .accessibilityIdentifier("defaults.undo")
                } else if enabled {
                    Button(L("预览更改…","Preview Changes…")){run(Request(action:.preview,directory:directory,scope:scope,model:model))}
                        .disabled(model.isEmpty || model==response.before)
                        .accessibilityIdentifier("defaults.preview")
                }
            }
        }.buttonStyle(PreviewAction())
    }
}
