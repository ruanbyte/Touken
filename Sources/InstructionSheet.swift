import SwiftUI
import UniformTypeIdentifiers

@Observable final class InstructionInspection {
    struct Request:Identifiable {
        let id=UUID()
        let directory:URL
    }
    private(set) var request:Request?
    private(set) var review:InstructionReview?
    private(set) var failed=false
    @MainActor func select(_ directory:URL,model:Model) {
        // A folder picker can finish after the sheet was dismissed for privacy.
        guard model.ui.checkingInstructions,!model.privacy else {return}
        clear()
        request=Request(directory:directory)
    }
    func clear() {request=nil; review=nil; failed=false}
    @MainActor func read(_ selected:Request) async {
        guard request?.id==selected.id else {return}
        let job=Task.detached(priority:.userInitiated) {
            let url=selected.directory
            let scoped=url.startAccessingSecurityScopedResource()
            defer {if scoped {url.stopAccessingSecurityScopedResource()}}
            return try InstructionReview.scan(directory:url)
        }
        let result=await withTaskCancellationHandler(operation:{try? await job.value},onCancel:{job.cancel()})
        guard !Task.isCancelled,request?.id==selected.id else {return}
        failed=result==nil
        review=result
    }
}

struct InstructionButton:View {
    let model:Model
    var body:some View {
        Button(L("检查项目说明…","Instructions…")){model.ui.checkingInstructions=true}
            .controlSize(.small).accessibilityIdentifier("instructions.show")
            .help(L("选择文件夹，检查 Claude Code 项目说明的篇幅和引用","Choose a folder to check the length and references of Claude Code instructions"))
    }
}

struct InstructionSheet:View {
    let model:Model
    private var inspection:InstructionInspection {model.ui.instructionInspection}
    @Environment(\.dismiss) private var dismiss
    @State private var picking=false
    private var directory:URL? {inspection.request?.directory}
    private var busy:Bool {directory != nil && inspection.review==nil && !inspection.failed}
    private func safe(_ text:String)->String {
        String(text.unicodeScalars.map{CharacterSet.controlCharacters.contains($0) ? "�":String($0)}.joined())
    }

    var body:some View {
        if model.privacy {
            VStack(alignment:.trailing) {
                ContentUnavailableView(L("已隐藏项目名","Project names are hidden"),systemImage:"eye.slash",
                    description:Text(L("检查项目说明会显示文件夹路径和引用文件名。请先关闭「隐藏项目名」。","Turn off Hide project names to check project instructions. The review shows folder paths and referenced file names.")))
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
            }.padding(22).frame(width:480,height:250)
             .onExitCommand {dismiss()}
        } else {
            reviewPanel
        }
    }
    private var reviewPanel:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:12) {
                Image(systemName:"doc.text.magnifyingglass").font(.title2).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(L("检查项目说明","Project Instructions")).font(.system(size:18,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    Text(directory.map{safe($0.path)} ?? "Claude Code").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.previewDetail).help(directory.map{safe($0.path)} ?? "Claude Code")
                }
                Spacer()
                if directory != nil {
                    Button(L("更换文件夹…","Change Folder…")){picking=true}.accessibilityIdentifier("instructions.replace")
                }
            }
            Divider()
            if let review=inspection.review {
                if review.entries.isEmpty {
                    empty(L("没有找到项目说明","No project instructions found"),L("请确认选中了项目根目录。只检查 CLAUDE.md、.claude/CLAUDE.md 和 CLAUDE.local.md。","Choose the project root. Touken checks CLAUDE.md, .claude/CLAUDE.md, and CLAUDE.local.md only."))
                } else {results(review)}
            } else if inspection.failed {
                empty(L("无法读取这个文件夹","Can’t read this folder"),L("请检查文件夹是否仍在原处，或重新选择有读取权限的目录。","Check that the folder still exists or choose one you can read."))
            } else if busy {
                ProgressView(L("正在检查项目说明…","Reviewing project instructions…")).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                VStack(alignment:.leading,spacing:13) {
                    Text(L("选择项目根目录，检查以下文件的长度以及它们引用的内容。","Choose a project root to check the length of these files and the content they reference."))
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(["CLAUDE.md",".claude/CLAUDE.md","CLAUDE.local.md"],id:\.self) { name in
                            Label(name,systemImage:"doc.text").font(.body.monospaced())
                        }
                    }.padding(.vertical,3)
                    Text(L("仅读取所选目录内的说明和引用文件，不保存原文，不修改或上传文件。","Only instructions and references inside the selected folder are read. No text is saved and no files are changed or uploaded."))
                        .foregroundStyle(Color.previewDetail)
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                if let directory {
                    Button(L("重新检查","Check Again")){inspection.select(directory,model:model)}
                        .keyboardShortcut("r",modifiers:.command).disabled(busy)
                        .accessibilityIdentifier("instructions.refresh")
                    Spacer()
                    Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
                } else {
                    Spacer()
                    Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                    Button(L("选择文件夹…","Choose Folder…")){picking=true}.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("instructions.choose")
                }
            }
        }.padding(22).frame(width:610,height:directory==nil ? 360:485)
        .fileImporter(isPresented:$picking,allowedContentTypes:[.folder]) {result in
            if case let .success(folder)=result {inspection.select(folder,model:model)}
        }
        .task(id:inspection.request?.id) {
            if let current=inspection.request {await inspection.read(current)}
        }
        .onExitCommand {dismiss()}
        .onDisappear {inspection.clear()}
    }
    private func empty(_ title:String,_ message:String)->some View {
        VStack(spacing:8) {
            Text(title).font(.headline)
            Text(message).foregroundStyle(Color.previewDetail)
        }.multilineTextAlignment(.center).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func results(_ review:InstructionReview)->some View {
        let count=review.entries.filter{$0.expandedLines>200}.count
        return ScrollView {
            VStack(alignment:.leading,spacing:13) {
                HStack {
                    if review.uniqueFiles>0 {
                        Text(L("已读 \(review.uniqueLines.formatted()) 行","Read \(AppLanguage.count(review.uniqueLines.formatted(),"line"))")).font(.title2.weight(.semibold))
                        Text(L("\(review.uniqueFiles) 个文件，重复引用只计一次","\(AppLanguage.count(String(review.uniqueFiles),"file")), counting each reference once")).foregroundStyle(Color.previewDetail)
                    } else {Text(L("没有可读取的说明","No readable instructions")).font(.headline)}
                    Spacer()
                    if review.partial {Label(L("检查不完整","Incomplete review"),systemImage:"info.circle").foregroundStyle(Color.previewDetail)}
                }
                ForEach(review.entries,id:\.name) { item in
                    Divider()
                    evidence(item)
                }
                Divider()
                if count>0 {
                    Text(L("可以先精简重复规则，把偶尔用到的参考资料改为按需阅读。拆成多个文件再引用，仍会占用上下文。","Start by removing duplicate rules. Load occasional references on demand. Splitting content into linked files still uses context."))
                }
                Text(L("展开后超过 200 行会提示复查。各项单独计算，可能引用同一文件。行数不能代表实际加载量或费用。","Files over 200 lines after expansion are flagged for review. Counts are separate and may include shared references. Line counts don’t measure actual context or cost."))
                    .foregroundStyle(Color.previewDetail)
                if review.partial {
                    Text(L("未计入无法读取、超出目录或读取限制的文件。引用最多检查 4 层。","Unreadable files, files outside the folder, and files over the scan limits are excluded. References are followed up to four levels deep.")).foregroundStyle(Color.previewDetail)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8)
        }.monospacedDigit()
    }
    private func evidence(_ item:InstructionReview.Entry)->some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(item.name).font(.body.monospaced().weight(.semibold))
                Spacer()
                if item.lines<0 {Text(L("无法读取","Unreadable"))}
                else {
                    if item.expandedLines>200 {Text(L("建议复查","Review")).fontWeight(.medium)}
                    Text((item.skipped>0 ? L("至少 ","At least "):"")+item.expandedLines.formatted()+L(" 行"," lines")).font(.headline)
                }
            }
            if item.lines>=0 {
                let skipped=item.skipped>0 ? L(" · 跳过 \(item.skipped) 项引用"," · Skipped \(AppLanguage.count(String(item.skipped),"reference"))"):""
                Text(L("本文 \(item.lines.formatted()) 行 · 引用 \(item.imports) 个文件","\(AppLanguage.count(item.lines.formatted(),"line")) · \(item.imports) referenced files")+skipped).foregroundStyle(Color.previewDetail)
                if let largest=item.largest {
                    let label=safe(largest)
                    HStack(spacing:6) {
                        Text(L("最长引用","Longest reference")).fixedSize()
                        Text(label).lineLimit(1).truncationMode(.middle).help(label)
                        Text(L("\(item.largestLines.formatted()) 行",AppLanguage.count(item.largestLines.formatted(),"line"))).fixedSize()
                    }.foregroundStyle(Color.previewDetail)
                }
                if item.estimate>0 {
                    Text(L("已读部分超出 \((item.expandedLines-200).formatted()) 行，按每行 13 个 token 粗估约 \(item.estimate.formatted()) 个。","The files read so far exceed \((item.expandedLines-200).formatted()) lines. At 13 tokens per line, that’s roughly \(AppLanguage.tokens(item.estimate))."))
                        .font(.callout).foregroundStyle(Color.previewDetail)
                }
            }
        }
    }
}
