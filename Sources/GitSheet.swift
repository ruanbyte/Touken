import SwiftUI
import UniformTypeIdentifiers

@MainActor struct GitSheet:View {
    let model:Model
    let inspection:GitInspection
    @Environment(\.dismiss) private var dismiss
    @State private var repo:URL?
    @State private var worktrees:[URL]
    @State private var base:String
    @State private var pullRefs:Bool
    @State private var selected:Set<String>
    @State private var days:Int
    @State private var net:Bool
    @State private var picking=false
    @State private var adding=false
    @State private var selectionError:String?
    @State private var group=Group.branch
    @State private var expanded:Int?

    private enum Group:String,CaseIterable {
        case branch="分支",tree="工作树",commit="起始版本",output="提交结果"
        var localizedTitle:String {
            switch self {
            case .branch:return L(rawValue,"Branch")
            case .tree:return L(rawValue,"Worktree")
            case .commit:return L(rawValue,"Starting commit")
            case .output:return L(rawValue,"Commits")
            }
        }
        var hint:String {
            switch self {
            case .branch:return L("按用量记录中的分支统计。同一会话切换分支后，前后用量分开计算。","Usage is grouped by the branch recorded at the time. A session that changes branches counts toward each one separately.")
            case .tree:return L("按工作目录和分支统计。一个会话可能出现在多个分支中。","Grouped by working directory and branch. A session may span several branches.")
            case .commit:return L("这里显示用量发生时的版本。要看工具生成的提交，请选「提交结果」。","Shows the commit checked out when usage was recorded. Choose Commits to see what the tool committed.")
            case .output:return L("只核对本机提交记录。进入基准分支不代表已发布，缺少关联也可能是讨论或审查。","Based on local Git history. A merge doesn’t imply a release. Unlinked work may include discussions or reviews.")
            }
        }
    }

    init(model:Model,inspection:GitInspection,repo:URL?=nil,worktrees:[URL]=[],base:String="",
         pullRefs:Bool=false,tools:[String]?=nil,days:Int=30,net:Bool?=nil) {
        self.model=model
        self.inspection=inspection
        _repo=State(initialValue:repo)
        _worktrees=State(initialValue:worktrees)
        _base=State(initialValue:base)
        _pullRefs=State(initialValue:pullRefs)
        _selected=State(initialValue:Set(tools ?? GitInspection.available(model)))
        _days=State(initialValue:days)
        _net=State(initialValue:net ?? model.ui.net)
    }
    private var blocked:String? {GitInspection.blocked(model)}
    private var available:[String] {GitInspection.available(model)}
    private var tools:[String] {available.filter{selected.contains($0)}}
    private var ready:Bool {blocked==nil && model.analyzesTurns}
    private func label(_ tool:String)->String {tool=="codex" ? "Codex":"Claude Code"}
    private func path(_ url:URL)->String {
        url.path.unicodeScalars.map{CharacterSet.controlCharacters.contains($0) ? "�":String($0)}.joined()
    }
    private var subtitle:String {
        if !ready {return L("本机 Git 仓库","Local Git repository")}
        if inspection.review != nil || inspection.busy {
            let name=repo.map{path($0).split(separator:"/").last.map(String.init) ?? "/"} ?? ""
            return [name,tools.map(label).joined(separator:L("、",", ")),L("近 \(days) 天","Last \(AppLanguage.count(String(days),"day"))"),UsageBasis.title(net)].joined(separator:" · ")
        }
        return L("单独选择工具、时间范围和用量口径，不影响主窗口。","These tools, dates, and token settings apply only to this view.")
    }
    private func start() {
        guard ready,let repo,!tools.isEmpty,!inspection.busy else {return}
        selectionError=nil
        expanded=nil
        inspection.start(model,repo:repo,worktrees:worktrees,base:base.trimmingCharacters(in:.whitespacesAndNewlines),
                         pullRefs:pullRefs,tools:tools,days:days,net:net)
    }
    private func choose(_ urls:[URL]) {
        guard ready,!inspection.busy,let first=urls.first else {return}
        selectionError=nil
        inspection.clear()
        if !adding {
            if repo != first {worktrees.removeAll()}
            repo=first
            return
        }
        let new=urls.filter{$0 != repo && !worktrees.contains($0)}
        guard !new.isEmpty else {selectionError=L("所选目录已在核对范围内。","That folder is already included.");return}
        guard worktrees.count+new.count<=32 else {selectionError=L("最多添加 32 个附加工作树。请减少所选目录。","Choose up to 32 additional worktrees.");return}
        worktrees.append(contentsOf:new)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:12) {
                Image(systemName:"arrow.triangle.branch").font(.title2).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(L("分支与提交","Branches & Commits")).font(.system(size:18,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    Text(subtitle).foregroundStyle(Color.previewDetail).lineLimit(1).truncationMode(.middle).help(subtitle)
                }
                Spacer()
                if ready && inspection.review != nil {
                    Button(L("更改范围","Change Scope")){inspection.clear();group = .branch;expanded=nil}.fixedSize()
                        .accessibilityIdentifier("git.scope")
                }
            }
            Divider()
            content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            Divider()
            footer
        }
        .padding(22).frame(width:644,height:510)
        .fileImporter(isPresented:$picking,allowedContentTypes:[.folder],allowsMultipleSelection:adding) {result in
            if case let .success(urls)=result {choose(urls)}
        }
        .onChange(of:available) {_,sources in
            if !selected.isSubset(of:Set(sources)) {inspection.clear();selected.formIntersection(sources)}
        }
        .onChange(of:model.ui.privacyEpoch) {_,_ in inspection.clear()}
        .onChange(of:model.rules) {_,_ in inspection.clear()}
        .onChange(of:blocked) {_,reason in
            if reason != nil {inspection.clear();repo=nil;worktrees=[];base=""}
        }
        .onExitCommand {dismiss()}
        .onDisappear {inspection.clear()}
    }
    @ViewBuilder private var content:some View {
        if let blocked {
            Text(blocked).fixedSize(horizontal:false,vertical:true)
        } else if !model.analyzesTurns {
            VStack(alignment:.leading,spacing:12) {
                Text(L("需要先开启本机会话分析","Turn on local session analysis first")).font(.headline)
                Text(L("开启后会重新读取已连接的 Codex 和 Claude Code 日志，在本机分析会话，不保存或上传对话原文。可随时在「设置 → 数据管理」中关闭。","Touken will reread connected Codex and Claude Code logs on this Mac without saving or uploading conversation text. Turn it off anytime in Settings → Data Management."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                Button(L("开启并重新读取","Enable and Rescan")){model.setTurnAnalysis(true)}.accessibilityIdentifier("git.enable")
            }
        } else if inspection.busy {
            ProgressView(L("正在核对用量与本机提交记录…","Matching usage to local commits…")).frame(maxWidth:.infinity)
        } else if let review=inspection.review {
            results(review)
        } else {
            setup
        }
    }
    private var setup:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:15) {
                    GridRow {
                        Text(L("项目根目录","Project root"))
                        HStack {
                            if let repo {
                                Text(path(repo)).lineLimit(1).truncationMode(.middle).help(path(repo))
                            } else {
                                Text(L("选择包含 .git 文件夹的目录","Choose the folder that contains .git")).foregroundStyle(Color.previewDetail)
                            }
                            Spacer()
                            Button(repo==nil ? L("选择目录…","Choose Folder…"):L("更换目录…","Change Folder…")){adding=false;picking=true}
                                .fixedSize().accessibilityIdentifier("git.choose")
                        }
                    }
                    if let repo {
                        GridRow(alignment:.firstTextBaseline) {
                            Text(L("附加工作树","Additional worktrees"))
                            VStack(alignment:.leading,spacing:7) {
                                ForEach(worktrees,id:\.self) {url in
                                    HStack {
                                        Text(path(url)).lineLimit(1).truncationMode(.middle).help(path(url))
                                        Spacer()
                                        Button {worktrees.removeAll{$0==url};selectionError=nil} label:{Image(systemName:"minus.circle")}
                                            .buttonStyle(.plain).accessibilityLabel(L("移除 ","Remove ")+path(url))
                                    }
                                }
                                Button(L("添加工作树…","Add Worktree…")){adding=true;picking=true}
                                    .disabled(worktrees.count>=32).accessibilityIdentifier("git.worktree")
                                    .help(L("添加与 \(repo.lastPathComponent) 关联的其他工作目录","Add other working directories linked to \(repo.lastPathComponent)"))
                            }
                        }
                    }
                    GridRow {
                        Text(L("会话来源","Session sources"))
                        HStack(spacing:22) {
                            ForEach(available,id:\.self) {tool in
                                Toggle(label(tool),isOn:Binding(get:{selected.contains(tool)},set:{value in
                                    if value {selected.insert(tool)} else {selected.remove(tool)}
                                })).accessibilityIdentifier("git.tool."+tool)
                            }
                            if tools.isEmpty {Text(L("请至少选择一个工具","Choose at least one tool")).foregroundStyle(Color.previewDetail)}
                        }
                    }
                    GridRow {
                        Text(L("用量范围","Token count"))
                        VStack(alignment:.leading,spacing:10) {
                            Picker(L("时间范围","Date range"),selection:$days) {
                                ForEach([7,30,90],id:\.self){n in Text(L("近 \(n) 天","Last \(AppLanguage.count(String(n),"day"))")).tag(n)}
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                            Toggle(L("不含缓存读取","Exclude cache reads"),isOn:$net).help(L("缓存写入仍计入用量","Cache writes still count"))
                        }
                    }
                    GridRow {
                        Text(L("基准分支","Base branch"))
                        HStack(spacing:22) {
                            TextField(L("可选，例如 main","Optional, e.g. main"),text:$base).frame(width:226)
                                .accessibilityLabel(L("本地基准分支","Local base branch")).accessibilityIdentifier("git.base")
                            Toggle(L("核对本机 PR 引用","Match local PR refs"),isOn:$pullRefs)
                                .help(L("仅匹配本机已有的 PR 头提交，无法确认远端状态","Checks local PR head commits only. Remote status is unknown."))
                        }
                    }
                }.toggleStyle(.checkbox)
                Text(L("填写基准分支后，可查看哪些提交已进入该分支的本地历史。","Enter a base branch to see which commits appear in its local history."))
                    .foregroundStyle(Color.previewDetail)
                Divider()
                Text(L("只统计所选工具中工作目录与所选目录匹配的本机记录。检查会跳过排除时段，不联网，不修改仓库。关闭窗口后清除结果。","Only local records matching your tools and folders are included. Excluded periods are skipped. No network access or repository changes. Closing this window clears the results."))
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
            }.padding(.vertical,4).padding(.trailing,7)
        }
    }
    private var footer:some View {
        HStack {
            if ready && inspection.review != nil {
                Button(L("重新核对","Check Again")){start()}.keyboardShortcut("r",modifiers:.command).accessibilityIdentifier("git.refresh")
            } else if ready,let error=selectionError ?? inspection.error {
                Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(Color.previewDetail)
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            if ready && !inspection.busy && inspection.review==nil {
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction).fixedSize()
                Button(L("开始核对","Run Check")){start()}.keyboardShortcut(.defaultAction).fixedSize()
                    .disabled(repo==nil || tools.isEmpty).accessibilityIdentifier("git.start")
            } else {
                Button(inspection.busy ? L("取消","Cancel"):L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
            }
        }
    }
    private func rows(_ review:GitReview)->[GitReview.Row] {
        switch group {
        case .branch:return review.branches
        case .tree:return review.worktrees
        case .commit:return review.commits
        case .output:return review.outputs
        }
    }
    @ViewBuilder private func results(_ review:GitReview)->some View {
        VStack(alignment:.leading,spacing:10) {
            if review.count>0 {
                HStack(alignment:.firstTextBaseline,spacing:9) {
                    Text(review.total.map{AppLanguage.tokens($0)} ?? L("用量不明","Usage unknown")).font(.title2.weight(.semibold))
                    Text(L("\(review.count) 条用量记录","\(review.count) usage records")).foregroundStyle(Color.previewDetail)
                    Spacer()
                    if review.incomplete || review.partialHistory {Label(L("核对不完整","Incomplete scan"),systemImage:"exclamationmark.triangle").foregroundStyle(Color.previewDetail)}
                }
                Picker(L("分组","Group by"),selection:$group) {
                    ForEach(Group.allCases,id:\.self){choice in Text(choice.localizedTitle).tag(choice)}
                }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("git.group")
                Text(group.hint).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        let items=rows(review)
                        ForEach(items.indices,id:\.self) {index in
                            if index>0 {Divider()}
                            if group == .branch {branchItem(items[index],index:index)}
                            else {item(items[index])}
                        }
                    }.padding(.trailing,8)
                }.id(group)
                if review.sessionOnly>0 {
                    Text(L("\(review.sessionOnly) 条记录只有会话开始时的信息，已计入总量，分支未归属。","Records with session start data only: \(review.sessionOnly). Included in totals without a branch.")).foregroundStyle(Color.previewDetail)
                }
                if review.total==nil {Text(L("部分记录缺少缓存读取量，可改用「含缓存读取」核对。","Some records lack cache details. Try Include cache reads.")).foregroundStyle(Color.previewDetail)}
            } else {
                Text(L("没有匹配的用量记录","No matching usage")).font(.headline)
                Text(L("请检查时间和工作目录。目录不明、只在子目录工作或未记录 Git 信息时，可能无法匹配。","Check the dates and working directories. Sessions with missing paths, subfolder activity only, or no Git details may not match."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }
            if review.incomplete {Text(L("部分会话未能完整读取，统计可能偏低。","Some sessions couldn’t be read in full. Totals may be low.")).foregroundStyle(Color.previewDetail)}
            if review.partialHistory {Text(L("本机提交历史不完整，无法核实的合并状态保留为未知。","Local commit history is incomplete. Unverified merges are marked unknown.")).foregroundStyle(Color.previewDetail)}
        }.monospacedDigit()
    }
    private func localTime(_ value:String?)->String {
        guard let value,let date=try? Date(value,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:value.contains("."))) else {return "—"}
        return localText(date,"M/d HH:mm")
    }
    private func branchItem(_ row:GitReview.Row,index:Int)->some View {
        let open=expanded==index
        return VStack(alignment:.leading,spacing:0) {
            Button {
                expanded=open ? nil:index
            } label:{
                HStack(spacing:9) {
                    Image(systemName:open ? "chevron.down":"chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.previewDetail)
                        .frame(width:12).accessibilityHidden(true)
                    Text(title(row)).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(details(row)).font(.callout).foregroundStyle(Color.previewDetail)
                    Spacer()
                    Text(row.total.map{AppLanguage.tokens($0)} ?? "—").fixedSize()
                }.padding(.vertical,10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title(row)+(open ? L(" · 收起用量明细"," · Hide usage details"):L(" · 展开用量明细"," · Show usage details")))
            .accessibilityIdentifier("git.branch."+String(index))
            .accessibilityValue(open ? L("已展开","Expanded"):L("已收起","Collapsed"))
            if open {
                HStack(alignment:.top,spacing:18) {
                    part(L("非缓存输入","Uncached input"),row.input)
                    part(L("缓存读取","Cache reads"),row.cacheRead)
                    part(L("缓存写入","Cache writes"),row.cacheWrite)
                    part(L("输出","Output"),row.output)
                    Spacer(minLength:0)
                    VStack(alignment:.trailing,spacing:4) {
                        let first=localTime(row.first), last=localTime(row.last)
                        Text(first==last ? L("记录时间 · 本地","Recorded · Local time"):L("首末记录 · 本地时间","First and last records · Local time")).foregroundStyle(Color.previewDetail)
                        Text(first==last ? first:first+" – "+last)
                    }
                }.font(.callout).padding(.leading,21).padding(.bottom,11)
            }
        }
    }
    private func part(_ label:String,_ amount:Int?)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(Color.previewDetail)
            Text(amount?.formatted() ?? "—")
        }
    }
    private func title(_ row:GitReview.Row)->String {
        guard let name=row.name else {return group == .output ? L("未关联提交","No linked commit"):L("未归属","Unassigned")}
        switch group {
        case .branch:return name
        case .commit,.output:return String(name.prefix(12))
        case .tree:
            if name=="primary" {return L("主工作树","Main worktree")}
            if let i=Int(name),i>0,i<=worktrees.count {return path(worktrees[i-1])}
            return L("工作树 ","Worktree ")+name
        }
    }
    private func details(_ row:GitReview.Row)->String {
        var parts=[row.count.formatted()+L(" 条","")]
        if let sessions=row.sessions {
            if (row.withoutSession ?? 0)==0 {parts.append(sessions.formatted()+L(" 个会话"," sessions"))}
            else {parts.append((row.withoutSession ?? 0).formatted()+L(" 条会话不明"," with no session"))}
        }
        if let calls=row.calls {parts.append(calls.formatted()+L(" 次调用"," calls"))}
        switch row.state {
        case "unverified":parts.append(L("提交未核实","Commit unverified"))
        case "committed":parts.append(L("本机已提交","Committed locally"))
        case "merged":parts.append(L("已进入 ","Merged into ")+base)
        case "pending":parts.append(L("未进入 ","Not in ")+base)
        default:break
        }
        switch row.change {
        case "amended":parts.append(L("记录注明已修订","Marked as amended"))
        case "reverted":parts.append(L("记录注明已撤销","Marked as reverted"))
        case "unverified":parts.append(L("变更未核实","Changes unverified"))
        default:break
        }
        if let related=row.related {parts.append(String(related.prefix(12)))}
        if let numbers=row.pullHeads,!numbers.isEmpty {
            parts.append(L("本机 PR ","Local PR ")+numbers.prefix(4).map{"#"+String($0)}.joined(separator:L("、",", "))+(numbers.count>4 ? L(" 等"," and more"):""))
        }
        return parts.joined(separator:" · ")
    }
    private func item(_ row:GitReview.Row)->some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(title(row)).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .help(group == .tree ? title(row):row.name ?? title(row))
                Spacer()
                Text(row.total.map{AppLanguage.tokens($0)} ?? "—").fixedSize()
            }
            Text(details(row)).font(.callout).foregroundStyle(Color.previewDetail)
            if let branches=row.branches,row.name != nil {
                ForEach(branches.indices,id:\.self) {index in
                    let branch=branches[index]
                    HStack {
                        Text(branch.name ?? L("未归属","Unassigned")).lineLimit(1).truncationMode(.middle)
                        Text(details(branch)).foregroundStyle(Color.previewDetail)
                        Spacer()
                        Text(branch.total.map{AppLanguage.tokens($0)} ?? "—").fixedSize()
                    }.padding(.leading,16).font(.callout)
                }
            }
        }.padding(.vertical,8)
    }
}
