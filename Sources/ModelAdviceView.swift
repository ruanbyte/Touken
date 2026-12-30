import SwiftUI

struct ModelAdviceView:View {
    typealias Entry=ModelAdvice.Entry
    typealias Side=ModelAdvice.Side
    let model:Model, advice:ModelAdvice, currency:String?
    @Binding var choice:Int
    let inspect:(Entry,String)->Void
    @State private var showingCriteria=false

    private func title(_ row:Entry)->String {
        [model.name(row.project),clients[row.client],TurnSelection.Group.labels[row.task] ?? L("未分类","Unclassified")].joined(separator:" · ")
    }
    private func summary(_ item:Entry)->String {
        switch item.status {
        case "trial":
            return L("可试用 ","Try ")+item.candidate.model
        case "incomplete":return L("本期记录有缺口","Gaps in this period")
        case "small":return L("可比较的样本还不够","Not enough data yet")
        case "stale":return L("缺少近期的编辑记录","No recent edits to compare")
        case "price":
            return item.current.average==0 ? L("基准模型的每轮折算为零","The baseline model costs zero per turn"):L("缺少可用的模型价格","Missing model prices")
        case "volume":return L("输入规模不宜直接比较","Input sizes differ too much")
        case "cost":return L("费用差异未达到试用条件","Savings are too small")
        case "reliability":return L("备选模型更常出现重试或失败","More retries or failures")
        default:return L("暂时无法判断","No recommendation yet")
        }
    }
    private func reason(_ item:Entry)->String {
        switch item.status {
        case "trial":
            let reduction=(item.difference ?? 0).formatted(.percent.precision(.fractionLength(0...1)))
            return L("每轮 API 折算低 ","Estimated API savings per turn: ")+reduction+L("，其中也包含用量差异。下次先试一项类似任务，核对改动质量和重试情况。",". Some of that difference comes from usage. Try one similar task first and compare the edits and retries.")
        case "incomplete":return L("有记录被排除或未能读取。可以选择记录完整的时段再比较。","Some records were excluded or unreadable. Choose a period with complete data.")
        case "small":return L("每个模型至少需要 30 轮成功写入，分布在至少 3 个会话中。可扩大日期范围再看。","Each model needs at least 30 turns with successful writes across three or more sessions. Try a longer date range.")
        case "stale":return L("近 14 天内，两个模型都需要有同类任务的成功写入记录。","Both models need a successful write for this task type in the past 14 days.")
        case "price":
            return item.current.average==0 ? L("无法从零计算降幅，保留现有选择即可。","There’s no saving to calculate from zero. Keep your current choice."):L("在设置中补齐两个模型在所选时段的价表，再比较每轮 API 折算。","Add rates for both models for the selected period in Settings, then compare costs per turn.")
        case "volume":return L("输入量缺失或两边中位数相差超过一倍。可在「比较同类任务」限定输入范围。","Input counts are missing or one median is more than twice the other. Narrow the input range in Compare Similar Tasks.")
        case "cost":return L("只有备选模型每轮 API 折算至少低 40%，才会建议试用。","A recommendation requires at least 40% lower estimated API cost per turn.")
        case "reliability":
            return item.task=="fix" ? L("修复任务要求备选模型无重试且无工具失败的比例至少与基准模型持平。","For bug fixes, the share of turns with no retries or tool failures can’t drop at all."):L("备选模型无重试且无工具失败的比例低了 3 个百分点以上。","The alternative’s share of turns without retries or tool failures is more than 3 percentage points lower.")
        default:return L("请检查当前筛选和记录。","Check your filters and records.")
        }
    }
    var body:some View {
        let list=advice.entries
        if !list.isEmpty {
            let entry=list[min(choice,list.count-1)]
            HStack(spacing:14) {
                if list.count>1 {
                    Picker(L("项目与任务","Project and task"),selection:$choice) {
                        ForEach(list.indices,id:\.self) { i in
                            Text("\(i+1). "+title(list[i])+(!model.privacy && list[i].status=="trial" ? L(" · 可试用"," · Worth trying"):"")).tag(i)
                        }
                    }.labelsHidden().accessibilityLabel(L("项目与任务","Project and task")).accessibilityIdentifier("advice.pick")
                    if !model.privacy {
                        Text(L("\(list.filter{$0.status=="trial"}.count) / \(list.count) 组可试用","\(list.filter{$0.status=="trial"}.count) of \(list.count) groups worth trying"))
                            .monospacedDigit().foregroundStyle(Color.previewDetail).fixedSize()
                    }
                    Spacer(minLength:4)
                } else {
                    Text(title(entry)).lineLimit(1).truncationMode(.middle).help(title(entry))
                    Spacer()
                }
                criteria
            }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    // Hidden prices aren't missing rates. Keep independent
                    // sample warnings and omit price-based conclusions.
                    if !model.privacy || ["incomplete","small","stale"].contains(entry.status) {
                        Text(summary(entry)).font(.system(size:18,weight:.semibold))
                            .accessibilityAddTraits(.isHeader).textSelection(.enabled)
                        Text(reason(entry)).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                    }
                    Grid(alignment:.trailing,horizontalSpacing:15,verticalSpacing:10) {
                        GridRow {
                            Text(L("成功写入的轮次","Turns with successful writes")).foregroundStyle(Color.previewDetail).gridColumnAlignment(.leading)
                            column(advice.selectedModel == nil ? L("常用","Usual"):L("基准模型","Baseline"),entry.current)
                            column(L("备选","Alternative"),entry.candidate)
                        }
                        Divider()
                        if !model.privacy {
                            pair(entry,L("每轮 API 折算","Est. API cost per turn")) {money($0.average)}
                            pair(entry,L("已计价 / 总轮数","Priced / total turns")) {"\($0.priced) / \($0.turns)"}
                        }
                        pair(entry,L("会话数","Sessions")) {$0.sessions.formatted()}
                        pair(entry,L("无重试且无工具失败","No retries or tool failures")) {
                            L("\(percent($0))（\($0.clean) / \($0.turns)）","\(percent($0)) (\($0.clean) of \($0.turns))")
                        }
                        pair(entry,L("输入中位数（含缓存读取）","Median input incl. cache reads")) {
                            $0.context.map{$0.formatted(.number.precision(.fractionLength(0...1)))+" "+AppLanguage.tokenUnit($0==1 ? 1:0)} ?? "—"
                        }
                        pair(entry,L("最近一轮","Latest turn")) {localText($0.last,"yyyy/M/d HH:mm")}
                        GridRow {
                            Color.clear.frame(width:1,height:1)
                            inspectButton(entry,entry.current)
                            inspectButton(entry,entry.candidate)
                        }
                    }.monospacedDigit().padding(.top,3)
                    if entry.client == GuidedTool.claude.rawValue, entry.status=="trial",
                       !model.privacy,model.connected,!model.readingBlocked,!model.clearing,
                       !model.paused.contains(clients[entry.client]),model.rules.allSuspended==nil {
                        ModelDefaultLink(setup:ClaudeSetup.application,enabled:true,
                            suggestion:entry.candidate.model,project:model.name(entry.project),reviewModel:model)
                    }
                    skipped
                }.padding(.trailing,8).frame(maxWidth:.infinity,alignment:.leading)
            }.id(choice)
        } else {
            HStack {
                Text(advice.selectedModel.map{RankKind.modelLabel($0)} ?? L("按项目、工具和任务类型分组","Grouped by project, tool, and task type"))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.previewDetail)
                Spacer()
                criteria
            }
            Divider()
            ContentUnavailableView(L("没有可对照的模型","No models to compare"),systemImage:"square.split.2x1",
                description:Text(L("同一个项目和工具中，要有两个模型分别完成同类任务的写入记录。试试扩大日期范围，或在「比较同类任务」查看其他轮次。","Two models need successful writes for the same task type, project, and tool. Try a longer date range or explore other turns in Compare Similar Tasks.")))
            skipped
        }
    }
    @ViewBuilder private var skipped:some View {
        if advice.skipped>0 {
            Text(L("另有 \(advice.skipped) 轮因项目或模型归属、分支或时间问题未参与判断。","Excluded \(AppLanguage.count(String(advice.skipped),"turn")) with unclear project, model, branch, or time data."))
                .font(.callout).foregroundStyle(Color.previewDetail)
        }
    }
    private var criteria:some View {
        Button(L("判断依据","How it works")){showingCriteria.toggle()}
            .controlSize(.small).accessibilityIdentifier("advice.rules")
            .popover(isPresented:$showingCriteria) {
                VStack(alignment:.leading,spacing:10) {
                    Text(L("什么情况下建议试用？","When is a model worth trying?")).font(.headline)
                    if advice.selectedModel != nil {
                        Text(L("每组以此模型为基准，展示一款在同项目、同工具中处理过同类任务的备选模型。","Each group compares your selection with one alternative used for the same task type, project and tool."))
                    } else {
                        Text(L("按项目、工具和任务比较。写入轮数最多的模型列为常用，同数时先列每轮折算较高的模型。每组展示一款备选。","Each project, tool, and task group shows one alternative. Your usual model has the most turns with writes. A tie goes to the model with the higher cost per turn."))
                    }
                    Text(L("两个模型各有至少 30 轮成功写入、3 个会话，且近 14 天都用过。只比较可归属到单一模型的完整轮次。","Each model needs 30 turns with successful writes across at least three sessions and activity in the last 14 days. Only complete turns attributed to one model count."))
                    Text(L("每轮都有价格，输入中位数较大的一方不超过另一方的两倍。备选的每轮 API 折算至少低 40%。","Every turn needs pricing. Median input sizes must be within a factor of two, and the alternative must cost at least 40% less per turn at API rates."))
                    Text(L("无重试且无工具失败的轮次占比最多低 3 个百分点，修复任务不允许下降。不会自动更改默认模型。","The share of turns with no retries or tool failures can drop at most 3 percentage points, or zero for bug fixes. Touken never changes your default automatically."))
                }.fixedSize(horizontal:false,vertical:true).padding(18).frame(width:342)
            }
    }
    private func column(_ role:String,_ side:Side)->some View {
        VStack(alignment:.trailing,spacing:3) {
            Text(role).font(.callout).foregroundStyle(Color.previewDetail)
            Text(side.model).font(.headline).lineLimit(1).truncationMode(.middle).help(side.model)
        }.frame(maxWidth:.infinity,alignment:.trailing)
    }
    private func pair(_ entry:Entry,_ name:String,_ value:(Side)->String)->some View {
        GridRow {
            Text(name).foregroundStyle(Color.previewDetail)
            Text(value(entry.current))
            Text(value(entry.candidate))
        }.accessibilityElement(children:.combine)
    }
    private func inspectButton(_ entry:Entry,_ side:Side)->some View {
        Button(L("核对 \(side.turns) 轮","Review \(AppLanguage.count(String(side.turns),"turn"))")){inspect(entry,side.model)}
            .accessibilityLabel(L("核对 ","Review ")+side.model+L(" 的 \(side.turns) 轮记录"," (\(AppLanguage.count(String(side.turns),"turn")))"))
            .accessibilityIdentifier(side.model==entry.current.model ? "advice.current":"advice.candidate")
    }
    private func percent(_ side:Side)->String {
        (Double(side.clean)/Double(side.turns)).formatted(.percent.precision(.fractionLength(0...1)))
    }
    private func money(_ value:Double?)->String {
        guard let value,let currency else {return "—"}
        let amount=value>0 && value<0.000001 ? value.formatted(.number.notation(.scientific).precision(.significantDigits(3))):
            value.formatted(.number.precision(.fractionLength(0...6)))
        return currency+" "+amount
    }
}
