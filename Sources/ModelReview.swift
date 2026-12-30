import SwiftUI
import CryptoKit
import UsageCore

// Compare observed edits, without treating a change in API-equivalent cost
// as attributable to a setting or as a reduction in subscription payments.
struct ModelReview {
    typealias Sample=CohortAnalysis.Sample
    static let day:TimeInterval=86400
    static let client=GuidedTool.claude.rawValue
    static func key(_ path:String)->String {
        Data(SHA256.hash(data:Data(path.utf8))).base64EncodedString()
    }
    struct Side {
        let model:String,turns:Int,sessions:Int,clean:Int,priced:Int
        let average:Double?
        var rate:Double? {turns>0 ? Double(clean)/Double(turns):nil}
        init(_ name:String,_ rows:[Sample]) {
            model=name
            turns=rows.count
            sessions=Set(rows.map{$0.id.session}).count
            clean=rows.filter{$0.retries==0 && $0.failures==0}.count
            let costs=rows.compactMap(\.cost).sorted()
            priced=costs.count
            let total=costs.reduce(0,+)
            average=turns>0 && priced==turns && total.isFinite ? total/Double(turns):nil
        }
    }
    struct Entry {
        let task:String,before:Side,after:Side,status:String
        let delta:Double?,regression:Bool?
        init(task:String,before:Side,after:Side,age:TimeInterval,incomplete:Bool) {
            self.task=task;self.before=before;self.after=after
            if incomplete {status="incomplete"}
            else if age<3*ModelReview.day {status="pending"}
            else if min(before.turns,after.turns)<20 || min(before.sessions,after.sessions)<3 {status="small"}
            else {status="measured"}
            if status=="measured",let a=before.rate,let b=after.rate {
                regression=a-b>0.05+1e-12
                if let old=before.average,let new=after.average {
                    let value=abs(old-new)<=1e-12*max(old,new) ? 0:(old-new)*Double(after.turns)
                    delta=value.isFinite ? value:nil
                } else {delta=nil}
            } else {delta=nil;regression=nil}
        }
    }
    private let source:CohortAnalysis,age:TimeInterval,incomplete:Bool
    private let past:[String:[Sample]],recent:[String:[Sample]]
    var authorized:Bool {source.authorized}
    var currency:String? {source.currency}
    var projects:[String] {
        authorized ? Set(past.keys).union(recent.keys).sorted():[]
    }
    func models(_ project:String)->[String] {
        authorized ? Set((recent[project] ?? []).map(\.model)).sorted():[]
    }
    init(_ source:CohortAnalysis,appliedAt:Date,now:Date,incomplete:Bool=false) {
        self.source=source;self.incomplete=incomplete
        age=now.timeIntervalSince(appliedAt)
        let start=appliedAt.addingTimeInterval(-14*Self.day)
        let end=min(now,appliedAt.addingTimeInterval(30*Self.day))
        var before=[String:[Sample]](),after=[String:[Sample]]()
        let unknown:Set<String>=["","-","—","(unknown)","unknown","未知项目","未识别项目","无项目","未归类","未指定项目","No project","Unassigned","Unknown project"]
        for s in source.adviceSamples {
            if Task.isCancelled {break}
            guard s.client==Self.client,source.adviceModelKeys[s.model] != nil,
                  !unknown.contains(s.project.trimmingCharacters(in:.whitespacesAndNewlines)),
                  s.group.rows.allSatisfy({e in
                      e.client==Self.client && e.project==s.project && e.row.displayGroup==nil &&
                      e.model==s.model && e.row.subagent != true && !e.row.claudeSidechain
                  }) else {continue}
            // Include prompt and tool-result bounds when recorded, not just
            // the usage timestamp of the first call in a multi-call turn.
            var lo=s.start,hi=s.start
            for e in s.group.rows {
                lo=min(lo,e.row.date,e.row.turnEvidence?.earliest ?? e.row.date)
                hi=max(hi,e.row.date,e.row.turnEvidence?.latest ?? e.row.date)
            }
            if lo>=start && hi<appliedAt {before[s.project,default:[]].append(s)}
            if lo>=appliedAt && hi<=end {after[s.project,default:[]].append(s)}
        }
        past=before;recent=after
    }
    func entries(project:String,model:String)->[Entry] {
        guard authorized,!project.isEmpty,!model.isEmpty else {return []}
        let a=Dictionary(grouping:past[project] ?? [],by:\.task)
        let b=Dictionary(grouping:(recent[project] ?? []).filter{$0.model==model},by:\.task)
        return Set(a.keys).union(b.keys).sorted().map { task in
            let groups=Dictionary(grouping:a[task] ?? [],by:\.model)
            let primary=groups.keys.min {l,r in
                let x=groups[l]!.count,y=groups[r]!.count
                return x != y ? x>y:l.utf8.lexicographicallyPrecedes(r.utf8)
            }
            return Entry(task:task,before:Side(primary ?? "—",primary.flatMap{groups[$0]} ?? []),
                         after:Side(model,b[task] ?? []),age:age,incomplete:incomplete)
        }
    }
}

struct ModelReviewSheet:View {
    let model:Model,appliedAt:Date,installedModel:String,folder:String
    @Environment(\.dismiss) private var dismiss
    @State private var review:ModelReview?
    @State private var project=""
    @State private var observed=""
    private var blocked:String? {
        let tool=Provider.claude.rawValue
        if model.privacy {return L("已隐藏项目名。请先关闭「隐藏项目名」。","Turn off Hide Project Names first.")}
        if !model.analyzesTurns {return L("请先在「设置 → 数据管理」中开启本机会话分析。","Enable local session analysis in Settings → Data Management.")}
        if !model.connected || model.readingBlocked || model.clearing ||
            model.rules.allSuspended != nil || model.paused.contains(tool) || model.rules.pausedSince[tool] != nil {
            return L("请先连接并恢复读取 Claude Code。","Connect Claude Code and resume tracking first.")
        }
        if model.waiting.contains(ModelReview.client) {return L("正在重新读取 Claude Code 会话。","Reloading Claude Code sessions.")}
        return nil
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("默认模型更改前后","Before and After the Model Change")).font(.title2.bold())
            if let blocked {
                Text(blocked).foregroundStyle(.secondary)
                Spacer()
            } else if let review,review.authorized {
                Text(L("更改于 ","Changed ")+localText(appliedAt,"yyyy/M/d HH:mm")+L(" · 前 14 天与更改后最多 30 天 · 仅 Claude Code"," · 14 days before and up to 30 days after · Claude Code only"))
                    .font(.callout).foregroundStyle(.secondary)
                Text(verbatim:folder).lineLimit(1).truncationMode(.middle).help(folder)
                if review.projects.isEmpty {
                    ContentUnavailableView(L("没有可复核的写入记录","No writes to review"),systemImage:"chart.bar",description:Text(L("需要在这段时间内完成可识别任务的完整写入轮次。","This review needs complete turns with writes and an identifiable task type.")))
                } else {selection(review)}
            } else {ProgressView(L("正在检查写入轮次…","Reviewing turns with writes…")).frame(maxWidth:.infinity,maxHeight:.infinity)}
            Divider()
            HStack {
                Text(L("用量和任务难度也会影响差额。API 折算不代表实际付款或可归因的节省。","Usage and task difficulty also affect the difference. API estimates don’t prove actual spending or savings from the change."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width:636,height:530)
        .task(id:blocked) {
            review=nil;project="";observed=""
            guard blocked==nil else {return}
            let snapshot=model.snapshot,at=appliedAt,now=min(Date(),model.snapshot.captured)
            let start=at.addingTimeInterval(-14*ModelReview.day)
            let end=min(now,at.addingTimeInterval(30*ModelReview.day))
            guard end>=start else {dismiss();return}
            let missing=model.analysisGaps(in:start..<end.addingTimeInterval(0.001)).contains(ModelReview.client)
            let raw=model.localPreferences?.data(forKey:LocalPricing.preferenceKey)
            let job=Task.detached(priority:.userInitiated) {
                let events=snapshot.events.filter{$0.client==ModelReview.client && $0.row.date>=start && $0.row.date<=end}
                let data=CohortAnalysis(rows:events,net:false,pricing:raw.flatMap{try? LocalPricing(data:$0)})
                return ModelReview(data,appliedAt:at,now:now,incomplete:missing)
            }
            let result=await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
            guard !Task.isCancelled,blocked==nil,result.authorized else {return}
            review=result
        }
        .onChange(of:model.ui.privacyEpoch) {dismiss()}
        .onChange(of:model.rules) {dismiss()}
    }
    @ViewBuilder private func selection(_ review:ModelReview)->some View {
        let exact=ModelReview.key(folder)
        let options=review.projects.contains(exact) ? [exact]:review.projects
        let models=review.models(project)
        HStack(spacing:12) {
            Picker(L("历史项目","Past project"),selection:$project) {
                Text(L("请选择…","Choose…")).tag("")
                ForEach(options,id:\.self) { key in Text(model.name(key)).tag(key) }
            }.onChange(of:project){observed=""}
            Picker(L("更改后模型","New model"),selection:$observed) {
                Text(installedModel+L("（设置值）"," (configured)")).tag("")
                ForEach(models.filter{$0 != installedModel},id:\.self) { name in Text(name).tag(name) }
            }.disabled(project.isEmpty)
        }
        if project.isEmpty {
            Text(options.contains(exact) ? L("目录与历史记录完全匹配。选择项目后开始对照。","Exact folder match. Choose the project to compare."):L("未匹配到完整路径。请手动核对历史项目，避免混入同名目录。","No exact path match. Check the project to avoid mixing folders with the same name."))
                .foregroundStyle(.secondary)
            Spacer()
        } else {
            let target=observed.isEmpty ? installedModel:observed
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if project != exact {Text(L("项目由你手动指定，目录对应关系未核实。","You selected this project manually. The folder match is unverified.")).foregroundStyle(.secondary)}
                    if !models.contains(target) {Text(L("未找到 \(target) 的写入轮次。使用别名时，可选择日志中的实际模型。","No writes found for \(target). If that’s an alias, choose the actual model from the logs."))}
                    if !observed.isEmpty {Text(L("设置值为 \(installedModel)，按手动选择的 \(observed) 复核。","Configured as \(installedModel). Reviewing the model you selected, \(observed)."))}
                    ForEach(review.entries(project:project,model:target),id:\.task) { row in
                        result(row,review.currency)
                        Divider()
                    }
                }.padding(.trailing,8).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
    private func money(_ value:Double?,_ currency:String?)->String {
        guard let value,let currency else {return L("未知","Unknown")}
        let format:FloatingPointFormatStyle<Double> = value != 0 && abs(value)<0.000001 ?
            .number.notation(.scientific).precision(.significantDigits(3)):.number.precision(.fractionLength(0...6))
        return currency+" "+value.formatted(format)
    }
    private func rate(_ side:ModelReview.Side)->String {
        side.rate?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—"
    }
    private func result(_ row:ModelReview.Entry,_ currency:String?)->some View {
        VStack(alignment:.leading,spacing:9) {
            Text(TurnSelection.Group.labels[row.task] ?? row.task).font(.headline)
            Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:6) {
                GridRow {
                    Text(L("成功写入","Successful writes")).gridColumnAlignment(.leading)
                    Text(row.before.model).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(row.before.model).frame(maxWidth:.infinity,alignment:.trailing)
                    Text(row.after.model).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(row.after.model).frame(maxWidth:.infinity,alignment:.trailing)
                }
                GridRow {Text(L("写入轮次 / 会话","Turns with writes / sessions"));Text("\(row.before.turns) / \(row.before.sessions)");Text("\(row.after.turns) / \(row.after.sessions)")}
                GridRow {Text(L("每轮 API 折算","Est. API cost per turn"));Text(money(row.before.average,currency));Text(money(row.after.average,currency))}
                GridRow {Text(L("无重试且无工具失败","No retries or tool failures"));Text(rate(row.before));Text(rate(row.after))}
            }.monospacedDigit()
            switch row.status {
            case "incomplete":Text(L("这段时间的记录有缺口，暂不判断。","Gaps in the records prevent a comparison."))
            case "pending":Text(L("更改满 72 小时后再复核。","Check again 72 hours after the change."))
            case "small":Text(L("两边各需至少 20 轮写入，分布在至少 3 个会话。","Each period needs 20 turns with writes across at least three sessions."))
            default:
                if let d=row.delta {
                    Text(L("按更改后的 \(row.after.turns) 轮计算，API 折算","For the \(AppLanguage.count(String(row.after.turns),"turn")) since the change, the estimated API cost ")+(d==0 ? L("差额为零。","didn’t change."):(d>0 ? L("减少 ","fell by "):L("增加 ","rose by "))+money(abs(d),currency)+L("。",".")))
                } else {Text(L("有轮次缺少价格，暂时无法计算差额。","Some turns are missing prices. The cost difference is unknown."))}
                if row.regression==true {
                    Label(L("无重试且无工具失败的比例下降超过 5 个百分点。请核对结果，必要时撤销更改。","The share of turns without retries or tool failures fell by more than 5 percentage points. Review the results and consider undoing the change."),systemImage:"exclamationmark.triangle")
                }
            }
        }.fixedSize(horizontal:false,vertical:true)
    }
}
