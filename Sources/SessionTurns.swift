import SwiftUI
import UsageCore

// Shared by the reader and every row captured for this authorization.
// A subsequent grant gets a fresh permit and cannot revive a frozen snapshot.
final class TurnPermission: @unchecked Sendable {
    static let key="usage.localTurnAnalysis.v1"
    static let titleKey="usage.localSessionTitles.v1"
    let titles:Bool
    init(titles:Bool=false) {self.titles=titles}
    private let lock=NSLock()
    private var allowed=true
    var active:Bool {lock.withLock{allowed}}
    func revoke() {lock.withLock{allowed=false}}
    static func supports(_ index:Int)->Bool {
        clients.indices.contains(index) && (clients[index]==Provider.codex.rawValue || clients[index]==Provider.claude.rawValue)
    }
}

struct SessionTitleToggle:View {
    let model:Model
    static var notice:String {
        L("读取 Codex 标题、子代理昵称和 Claude Code 标题。可能含私人信息，仅在本机显示，不保存或导出。",
          "Show Codex and Claude Code titles and Codex subagent names. They may contain private details and are never saved or exported.")
    }
    var body:some View {
        Toggle(L("显示会话标题","Show session titles"),
               isOn:Binding(get:{model.showsSessionTitles},set:{model.showSessionTitles($0)}))
            .toggleStyle(.switch).controlSize(.small)
            .disabled(model.clearing || model.readingBlocked || !model.analyzesTurns || (model.privacy && !model.showsSessionTitles))
            .help(Self.notice).accessibilityHint(Self.notice)
            .accessibilityIdentifier("sessions.titles")
    }
}

struct TurnChoice:View {
    @Binding var enabled:Bool
    var body:some View {
        Toggle(isOn:$enabled) {
            VStack(alignment:.leading,spacing:4) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text(L("在本机分析会话","Analyze sessions on this Mac")).font(ToukenType.body.weight(.medium))
                    Text(L("仅 Codex 和 Claude Code","Codex and Claude Code only"))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
                Text(L("识别任务和重试，估算 Codex 输出速度。默认显示会话标题，可在设置中关闭。不会保存或上传对话原文。","Detect tasks and retries and estimate Codex output speed. Titles appear by default. You can hide them in Settings. Chat text isn’t saved or uploaded."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }.fixedSize(horizontal:false,vertical:true).contentShape(Rectangle())
        }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("setup.turns")
            #if FIRST_RUN_TEST
            .background(ButtonProbe(name:"setup.turns"))
            #endif
    }
}

// Always group the visible records, never the unfiltered source. A count or
// label attached to one row can describe a much larger turn outside a filter.
struct TurnSelection {
    struct Key:Hashable {
        let session:String, ordinal:Int
    }
    struct Group:Identifiable {
        let id:Key, task:String, size:Int
        var rows=[Event]()
        var start=Date.distantFuture
        var retries=0, failures=0, reads=0, repeatedReads=0
        var hasPrimary=false, conflict=false
        private(set) var sequence:String?
        private(set) var sequenceMissing=false
        var steps:[ToolStep] {
            guard !sequenceMissing,let sequence,rows.allSatisfy({$0.row.turnEvidence != nil}) else {return []}
            return ToolStep.parse(sequence)
        }
        var operations:[String] {steps.map(\.label)}
        var flagged:Bool {failures+retries+repeatedReads > 0}
        var complete:Bool {hasPrimary && !conflict && rows.count==size}
        var timing:TurnTiming? {TurnTiming(self)}
        var label:String {Self.labels[task] ?? L("未分类","Unclassified")}
        static let labels=["fix":L("修复","Bug fix"),"feature":L("开发","Feature"),"review":L("审查","Review"),"refactor":L("重构","Refactoring"),"test":L("测试","Testing"),
                           "docs":L("文档","Documentation"),"research":L("调研","Research"),"other":L("未分类","Unclassified")]
        mutating func add(_ event:Event,_ evidence:TurnEvidence) {
            if task != evidence.task || size != evidence.turnSize || Self.labels[task]==nil {conflict=true}
            if !evidence.auxiliary {hasPrimary=true}
            if event.row.primaryCall==nil {sequenceMissing=true}
            if let steps=evidence.toolSequence {
                if sequence != nil || event.row.primaryCall != true {sequenceMissing=true}
                sequence=steps
            }
            if evidence.retries+evidence.failures+evidence.reads+evidence.repeatedReads>0 {
                if evidence.auxiliary || retries+failures+reads>0 || (evidence.repeatedReads>0 && evidence.repeatedReads>=evidence.reads) {
                    conflict=true
                }
                retries=evidence.retries
                failures=evidence.failures
                reads=evidence.reads
                repeatedReads=evidence.repeatedReads
            }
            start=min(start,event.row.date)
            rows.append(event)
        }
    }
    let groups:[Group]
    let unmatchedUsage:UsageSum
    var unmatched:Int {unmatchedUsage.count}
    // The projected labels are value copies. Consult the live permit on
    // their source rows even for a sheet already on screen during revoke.
    var authorized:Bool {!groups.isEmpty && groups.allSatisfy{$0.rows.allSatisfy{$0.row.turnEvidence != nil}}}
    var reviewTitle:String? {
        let marked=groups.filter(\.flagged)
        guard !marked.isEmpty,authorized else {return nil}
        var signals=[String]()
        if marked.contains(where:{$0.failures>0}) {signals.append(L("失败","Failures"))}
        if marked.contains(where:{$0.retries>0}) {signals.append(L("重试","Retries"))}
        if marked.contains(where:{$0.repeatedReads>0}) {signals.append(L("重复读取","Repeated reads"))}
        guard let last=signals.popLast() else {return nil}
        let labels=signals.isEmpty ? last:signals.joined(separator:L("、",", "))+(marked.count==1 ? L("和"," and "):L("或"," or "))+last
        return L("\(marked.count.formatted()) 轮有","\(AppLanguage.count(marked.count.formatted(),"turn")) with ")+labels+"…"
    }
    init(_ events:[Event],session:String?=nil,net:Bool=false) {
        var map=[Key:Group](),missing=UsageSum([],net:net)
        for event in events where session==nil || event.session==session {
            guard let session=event.session,let note=event.row.turnEvidence else {
                missing.add(event.amount(net:net))
                continue
            }
            let key=Key(session:session,ordinal:note.turn)
            map[key,default:Group(id:key,task:note.task,size:note.turnSize)].add(event,note)
        }
        groups=map.values.filter(\.complete).sorted {
            $0.start == $1.start ? $0.id.ordinal<$1.id.ordinal:$0.start<$1.start
        }
        for partial in map.values where !partial.complete {
            for row in partial.rows {missing.add(row.amount(net:net))}
        }
        unmatchedUsage=missing
    }
    // Re-number for each session, including after filtering. A fragment
    // must not disclose a task or counters that belonged to excluded rows.
    var ordinals:[Key:Int] {
        var result=[Key:Int](),counts=[String:Int]()
        for item in groups {
            counts[item.id.session,default:0]+=1
            result[item.id]=counts[item.id.session]
        }
        return result
    }
}

// A task duration need not have a reliable tool span. Neither is needed
// for a rate between consecutive measurements of the same response stream.
struct TurnTiming {
    let turnMs:Int?,toolWaitMs:Int?,activeRate:Double?
    let ordered:Bool
    init?(_ group:TurnSelection.Group) {
        guard group.complete,let first=group.rows.first?.row.turnEvidence else {return nil}
        let maxMs=604_800_000
        var duration=first.turnMs, wait=first.toolWaitMs
        var times=[Int?](repeating:nil,count:group.rows.count)
        var ordered=true,output:Int?=0
        for event in group.rows {
            let row=event.row
            guard clients[event.client]==Provider.codex.rawValue,!row.archiveTime,
                  let note=row.turnEvidence,!note.auxiliary else {return nil}
            if duration != note.turnMs {duration=nil}
            if wait != note.toolWaitMs {wait=nil}
            if let total=output,!row.missing.contains(.output),row.output>=0,row.output<=Int.max-total {
                output=total+row.output
            } else {output=nil}
            guard ordered,let n=note.checkpointIndex,(1...times.count).contains(n),times[n-1]==nil,
                  n==1 ? note.checkpointMs==nil:(2...maxMs).contains(note.checkpointMs ?? 0) else {
                ordered=false
                continue
            }
            times[n-1]=Int((row.date.timeIntervalSince1970*1000).rounded())
        }
        if ordered {
            for event in group.rows {
                guard let t=event.row.turnEvidence,let i=t.checkpointIndex else {return nil}
                if i>1 {
                    guard let end=times[i-1],let start=times[i-2],end-start==t.checkpointMs else {
                        ordered=false;break
                    }
                }
            }
        }
        self.ordered=ordered
        turnMs=duration.flatMap{(1...maxMs).contains($0) ? $0:nil}
        guard ordered || turnMs != nil else {return nil}
        if let ms=turnMs,let wait,(0...ms).contains(wait) {
            toolWaitMs=wait
            activeRate=wait==ms ? nil:output.map{Double($0)*1000/Double(ms-wait)}
        } else {toolWaitMs=nil;activeRate=nil}
    }
    func intervalRate(_ event:Event)->Double? {
        guard ordered,!event.row.missing.contains(.output),let ms=event.row.turnEvidence?.checkpointMs,ms>0 else {return nil}
        return Double(event.row.output)*1000/Double(ms)
    }
    static func seconds(_ ms:Int)->String {
        let minutes=ms/60000,remainder=ms%60000
        let prefix=minutes>0 ? minutes.formatted()+L(" 分"," min"):""
        if minutes>0 && remainder==0 {return prefix+L("钟","")}
        return prefix+(prefix.isEmpty ? "":" ")+(Double(remainder)/1000).formatted(.number.precision(.fractionLength(0...3)))+L(" 秒"," sec")
    }
    static func speed(_ rate:Double)->String {
        let value=rate>0 && rate<0.1 ? "<0.1":rate.formatted(.number.precision(.fractionLength(0...1)))
        return value+" "+AppLanguage.tokenUnit(value==1.formatted() ? 1:0)+L("/秒","/s")
    }
}

// These are the recorded tool invocations, in start order. A client can
// record an error or retry independently of any of the tool results.
struct ToolStep {
    enum Outcome:String {
        case success, failure, unknown
        var text:String {
            switch self {
            case .success:L("成功","Succeeded")
            case .failure:L("失败","Failed")
            case .unknown:L("结果未知","Unknown outcome")
            }
        }
    }
    let number:Int, name:String, outcome:Outcome
    var label:String {name+" · "+outcome.text}
    static func parse(_ sequence:String)->[Self] {
        let kind=["read":L("读取","Read"),"write":L("写入","Write"),"shell":L("终端命令","Shell"),"search":L("搜索","Search"),"web":L("网页","Web"),"agent":L("代理工具","Agent"),"other":L("其他工具","Other")]
        var result=[Self]()
        for item in sequence.split(separator:",",omittingEmptySubsequences:false) {
            let parts=item.split(separator:":",omittingEmptySubsequences:false).map(String.init)
            guard parts.count==2,let name=kind[parts[0]],let outcome=Outcome(rawValue:parts[1]) else {return []}
            result.append(Self(number:result.count+1,name:name,outcome:outcome))
        }
        return result
    }
}

extension TurnSelection.Group {
    var review:[String] {
        guard flagged,rows.allSatisfy({$0.row.turnEvidence != nil}) else {return []}
        let tools=steps
        let failed=tools.filter{$0.outcome == .failure}
        var notes=[String]()
        if let first=failed.first {
            notes.append(failed.count>1 ? L("共 \(failed.count) 步失败，首次在第 \(first.number) 步（\(first.name)）。","Failed steps: \(failed.count). First failure at step \(first.number) (\(first.name))."):L("第 \(first.number) 步（\(first.name)）失败。","Step \(first.number) (\(first.name)) failed."))
        }
        if failures>failed.count {
            notes.append(L("\(failures-failed.count) 次失败无法对应到具体步骤。","Failures without a matching step: \(failures-failed.count)."))
        }
        if let last=tools.last,(retries>0 || failures>0) {
            switch last.outcome {
            case .success:notes.append(L("最后一步（\(last.name)）成功，任务是否完成仍需核对。","The last step (\(last.name)) succeeded. Check whether the task is complete."))
            case .unknown:notes.append(L("最后一步（\(last.name)）的结果未知。","The outcome of the last step (\(last.name)) is unknown."))
            case .failure:if failed.count>1 {notes.append(L("最后一步（\(last.name)）也失败了。","The last step (\(last.name)) also failed."))}
            }
        }
        if repeatedReads>0 {
            notes.append(L("\(reads) 次读取中，\(repeatedReads) 次与之前的参数相同。","Of \(reads) reads, \(repeatedReads) repeated an earlier request with the same arguments."))
        }
        if retries>1 {
            notes.append(L("若同一报错反复出现，先检查输入和权限。","If the same error keeps coming up, check inputs and permissions first."))
        } else if retries==1 {
            notes.append(L("一次重试可能是正常恢复，可按时间回看原会话。","One retry may be a normal recovery. Check the session around that time."))
        } else if failures>0 {
            notes.append(L("请按时间回看原会话中的报错，再决定是否重试。","Review the error in the original session before retrying."))
        } else if repeatedReads>0 {
            notes.append(L("若文件没有改动，下次可以只读取需要的部分。","If the file hasn’t changed, try reading just the relevant section next time."))
        }
        return notes
    }
}

struct TurnSection:View {
    let model:Model, item:SessionGroup, rows:[Event], net:Bool
    var pricing:CostContext? = nil
    private enum Focus:String,Identifiable {
        case flagged,all
        var id:String {rawValue}
    }
    @State private var focus:Focus?
    var body:some View {
        if !model.analyzesTurns && model.ui.report != nil {
            Text(L("固定记录不含轮次。返回「会话分析」可开启本机分析。","Pinned records don’t include turns. Go back to Sessions to enable local analysis."))
        } else if !model.analyzesTurns {
            HStack(spacing:10) {
                Label(L("本机轮次分析已关闭","Turn analysis is off"),systemImage:"text.line.first.and.arrowtriangle.forward")
                Text(L("开启后默认显示标题","Includes session titles by default")).font(ToukenType.detail)
                Spacer(minLength:0)
                Button(L("开启会话分析","Enable Session Analysis")){model.setTurnAnalysis(true)}
                    .disabled(model.clearing)
                    .help(L("重新读取已连接的 Codex 和 Claude Code。可在「设置 → 数据管理」关闭。","Rescans connected Codex and Claude Code logs. Turn this off in Settings → Data Management."))
                    .accessibilityIdentifier("sessions.turns.enable")
            }
        } else {
            let selection=TurnSelection(rows,session:item.id,net:net)
            if !selection.groups.isEmpty {
                HStack {
                    let count=selection.groups.count.formatted()
                    Label(item.children.isEmpty ? L("\(count) 轮",AppLanguage.count(count,"turn")) :
                            L("主会话 \(count) 轮",AppLanguage.count(count,"turn")+" in main session"),systemImage:"text.line.first.and.arrowtriangle.forward")
                        .fontWeight(.medium).foregroundStyle(Color.previewInk)
                    if let title=selection.reviewTitle {
                        Button(title){focus = .flagged}
                            .buttonStyle(.link).fixedSize(horizontal:false,vertical:true)
                            .accessibilityIdentifier("sessions.turns.review")
                            .accessibilityHint(L("仅显示有这些记录的轮次，并展开第一轮","Show matching turns only and expand the first one"))
                    }
                    Spacer()
                    Button(L("查看轮次…","View Turns…")){focus = .all}
                        .buttonStyle(.link).fixedSize()
                        .accessibilityIdentifier("sessions.turns")
                }
                .sheet(item:$focus) { destination in
                    TurnList(model:model,selection:selection,session:item.id,client:item.client,net:net,
                             flaggedOnly:destination == .flagged,pricing:pricing)
                }
            } else {
                Text(model.waiting.contains(item.client) ? L("正在核对轮次…","Checking turns…") :
                    model.ui.report != nil ? L("这份固定记录不含完整轮次。","This pinned selection doesn’t include complete turns.") :
                    L("当前范围内没有完整轮次","No complete turns in this selection"))
                    .font(ToukenType.detail)
                    .help(L("请检查所选时段和筛选条件，或重新读取原始记录。","Check the dates and filters, or rescan the original logs."))
            }
        }
    }
}

struct TurnList:View {
    let model:Model,selection:TurnSelection,session:String,client:Int,net:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var flagged=false
    @State private var task=""
    @State private var open:TurnSelection.Key?
    private let initialTurn:TurnSelection.Key?
    private let pricing:CostContext?
    @Environment(\.showsUsageCosts) private var showsCosts
    init(model:Model,selection:TurnSelection,session:String,client:Int,net:Bool,flaggedOnly:Bool,
         initialTurn:TurnSelection.Key?=nil,pricing:CostContext?=nil) {
        self.pricing=pricing
        self.model=model
        self.selection=selection
        self.session=session
        self.client=client
        self.net=net
        _flagged=State(initialValue:flaggedOnly)
        self.initialTurn=initialTurn
        _open=State(initialValue:initialTurn ?? (flaggedOnly ? selection.groups.first(where:\.flagged)?.id:nil))
    }
    var body:some View {
        Group {
            if model.analyzesTurns && selection.authorized {
                content
            } else {
                Text(L("会话分析已关闭。","Session analysis is off.")).padding().onAppear {dismiss()}
            }
        }.onChange(of:model.ui.privacyEpoch){_,_ in dismiss()}
    }
    private var content:some View {
        let items=selection.groups.enumerated().filter { _,item in
            (!flagged || item.flagged) && (task.isEmpty || item.task==task)
        }
        let total=UsageSum(items.flatMap{$0.element.rows},net:net)
        let tasks=Set(selection.groups.map(\.task))
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(L("会话轮次","Session Turns")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let name=model.sessionName(session,client:client) {
                    Text(verbatim:name).lineLimit(2).help(name)
                }
                Text(clients[client]+" · "+sessionTag(session)).foregroundStyle(.secondary)
            }
            HStack(spacing:15) {
                Picker(L("任务","Task"),selection:$task) {
                    Text(L("全部任务","All tasks")).tag("")
                    ForEach(tasks.sorted(),id:\.self) { key in
                        Text(TurnSelection.Group.labels[key] ?? L("未分类","Unclassified")).tag(key)
                    }
                }.labelsHidden().accessibilityLabel(L("筛选任务类型","Filter by task type")).fixedSize()
                Toggle(L("仅看失败、重试或重复读取","Failures, retries, or repeated reads only"),isOn:$flagged)
                    .accessibilityIdentifier("turns.flagged")
                Spacer(minLength:4)
            }
            HStack {
                Text(L("已选 \(items.count.formatted()) / \(selection.groups.count.formatted()) 轮","\(items.count.formatted()) of \(selection.groups.count.formatted()) turns selected"))
                Spacer()
                Text((net ? L("所选轮次 · 不含缓存读取 · ","Selected turns · Excluding cache reads · "):L("所选轮次 ","Selected turns: "))+total.exact).fontWeight(.semibold)
            }.monospacedDigit()
            if selection.unmatched>0 {
                Text(L("另有 \(selection.unmatched.formatted()) 条记录（","Another \(AppLanguage.count(selection.unmatched.formatted(),"record")) (")+selection.unmatchedUsage.exact+L("）缺少完整轮次，已计入会话总量。",") included in the session total without a complete turn."))
                    .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            if items.isEmpty {
                ContentUnavailableView(L("没有符合条件的轮次","No matching turns"),systemImage:"line.3.horizontal.decrease.circle",description:Text(L("试试其他任务或取消筛选。","Try another task type or clear the filters.")))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:0) {
                            ForEach(items,id:\.element.id) { index,group in
                                turn(group,number:index+1).id(group.id)
                                Divider()
                            }
                        }
                    }
                    .onAppear {if let initialTurn {reader.scrollTo(initialTurn,anchor:.top)}}
                }
            }
            HStack {
                Text(L("任务根据关键词分类。重复读取可能是为了核对修改。","Tasks are classified by keyword. Repeated reads may be checks on recent changes."))
                    .font(.callout).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }.padding(22).frame(width:620,height:482)
    }
    private func turn(_ item:TurnSelection.Group,number:Int)->some View {
        let expanded=open==item.id
        let calls=item.rows.filter{$0.row.primaryCall==true}.count
        let known=item.rows.allSatisfy{$0.row.primaryCall != nil}
        return VStack(alignment:.leading,spacing:8) {
            Button {
                open=expanded ? nil:item.id
            } label:{
                HStack(spacing:12) {
                    Image(systemName:expanded ? "chevron.down":"chevron.right").frame(width:11)
                        .foregroundStyle(Color.previewDetail).accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:5) {
                        HStack {
                            Text(L("第 \(number) 轮 · ","Turn \(number) · ")+item.label).fontWeight(.semibold)
                            Text(localText(item.start,"M/d HH:mm:ss")).foregroundStyle(Color.previewDetail)
                        }
                        HStack(spacing:12) {
                            Text(known ? L("\(calls) 次主调用","\(calls) primary calls"):L("主调用次数未知","Primary call count unknown"))
                            if item.failures>0 {Label(L("失败 \(item.failures) 次","Failures: \(item.failures)"),systemImage:"exclamationmark.circle")}
                            if item.retries>0 {Text(L("重试 \(item.retries) 次","Retries: \(item.retries)"))}
                            if item.repeatedReads>0 {Text(L("重复读取 \(item.repeatedReads) 次","Repeated reads: \(item.repeatedReads)"))}
                        }.font(.callout).foregroundStyle(Color.previewDetail)
                    }
                    Spacer(minLength:0)
                    VStack(alignment:.trailing,spacing:3) {
                        Text(UsageSum(item.rows,net:net).exact).fontWeight(.medium).monospacedDigit()
                            .lineLimit(2).multilineTextAlignment(.trailing)
                        if showsCosts,!model.privacy,let pricing {
                            InlineCost(cost:pricing.value(item.rows))
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(expanded ? L("收起本轮记录","Hide turn records"):L("展开本轮记录","Show turn records"))
            if expanded {
                let timing=item.timing
                if item.flagged {
                    Text(item.review.joined(separator:""))
                        .font(.callout).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                        .padding(.leading,23).accessibilityIdentifier("turns.review")
                }
                if let timing,let ms=timing.turnMs {
                    HStack(spacing:12) {
                        Text(L("本轮用时 ","Turn duration: ")+TurnTiming.seconds(ms))
                        if let wait=timing.toolWaitMs {Text(L("工具等待 ","Tool wait: ")+TurnTiming.seconds(wait))}
                        if let rate=timing.activeRate {
                            Text(L("扣除等待后约 ","Excluding wait time: ≈")+TurnTiming.speed(rate)).fontWeight(.medium)
                        }
                    }.font(.callout).monospacedDigit().padding(.leading,23)
                        .accessibilityElement(children:.combine).accessibilityIdentifier("turns.speed")
                }
                let steps=item.operations
                if !steps.isEmpty {
                    DisclosureGroup(L("工具顺序 · \(steps.count) 次","Tool sequence · Calls: \(steps.count)")) {
                        ForEach(steps.indices,id:\.self) {i in
                            Text("\(i+1).  "+steps[i])
                                .monospacedDigit().frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.font(.callout).padding(.leading,23)
                }
                records(item,timing:timing)
            }
        }.padding(.vertical,11).padding(.horizontal,3)
    }
    private func records(_ item:TurnSelection.Group,timing:TurnTiming?)->some View {
        let rows=item.rows.sorted{$0.row.date<$1.row.date}
        let intervals=rows.contains{timing?.intervalRate($0) != nil}
        return VStack(alignment:.leading,spacing:9) {
            if intervals {
                Text(L("下表按相邻记录估算输出速度，包含工具等待时间。","Output speed is estimated between consecutive records and includes time spent waiting for tools."))
            }
            Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:7) {
                if intervals {
                    GridRow {
                        Text(L("时间","Time"))
                        Text(L("类型","Type"))
                        Text(L("模型","Model"))
                        Text(L("输出","Output")).gridColumnAlignment(.trailing)
                        Text(L("估算速度","Est. speed")).gridColumnAlignment(.trailing)
                        Text(net ? L("扣除缓存读取","Exclude cache reads"):L("总用量","Total usage")).gridColumnAlignment(.trailing)
                    }.fontWeight(.medium)
                }
                ForEach(rows) {event in
                    GridRow {
                        Text(localText(event.row.date,"HH:mm:ss"))
                        Text(event.row.primaryCall.map{$0 ? L("主调用","Primary call"):L("辅助记账","Supporting record")} ?? L("累计或未知","Cumulative or unknown"))
                        Text(RankKind.modelLabel(event.model)).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth:.infinity,alignment:.leading).layoutPriority(-1)
                        if intervals {
                            Text(event.row.missing.contains(.output) ? "—":event.row.output.formatted())
                            if let rate=timing?.intervalRate(event) {
                                Text(TurnTiming.speed(rate))
                            } else {
                                Text("—").accessibilityLabel(L("没有可用的间隔速度","No speed estimate available"))
                            }
                        }
                        Text(UsageSum([event],net:net).exact).frame(alignment:.trailing)
                    }
                }
            }.monospacedDigit()
        }.font(.callout).foregroundStyle(Color.previewDetail).padding(.leading,23)
    }
}
