import SwiftUI

struct CohortButton:View {
    let model:Model
    var body:some View {
        Button(L("模型建议","Model Advice")){model.ui.advisingModels=true;model.ui.comparingTasks=true}
            .controlSize(.small)
            .accessibilityIdentifier("advice.show")
            .help(L("按项目和任务对照模型的每轮费用与重试记录","Compare per-turn costs and retries by project and task"))
        Button(L("比较同类任务","Compare Similar Tasks")){model.ui.advisingModels=false;model.ui.comparingTasks=true}
            .controlSize(.small)
            .accessibilityIdentifier("cohort.show")
            .help(L("保留时段、项目和工具等筛选，比较两个模型的完整轮次","Compare complete turns from two models with the same date, project, and tool filters"))
    }
}

// The ranking unmounts when consent changes. Keep the presenter above it
// and wait for a new, current model facet before taking a frozen sample.
extension View {
    func cohortSheet(_ model:Model,query:PreviewQuery?)->some View {
        @Bindable var ui=model.ui
        return self.sheet(isPresented:$ui.comparingTasks) {CohortPanel(model:model,query:query)}
            .onChange(of:ui.report?.id) {ui.comparingTasks=false}
            .onChange(of:ui.page) {_,page in if page != .model {ui.comparingTasks=false}}
    }
}

extension PreviewQuery {
    // Widen only the model dimension, within the projects represented by the
    // selected model. Never mutate the filter on the underlying dashboard.
    var relatedModelRows:[Event] {
        guard key.scope.model != nil else {return rows}
        let projects=Set(rows.map(\.project))
        return models.filter{projects.contains($0.project)}
    }
}

private struct CohortPanel:View {
    let model:Model,query:PreviewQuery?
    @Environment(\.dismiss) private var dismiss
    @State private var prepared:Prepared?
    @State private var enabling=false
    @State private var includeRelated=false
    private var baselineUnavailable:Bool {
        guard let id=model.ui.filter.model else {return false}
        guard UsageAttribution.reported(id) else {return true}
        // Model names can be shared across tools. Only supported sources
        // can supply turns, even if the user grants consent later.
        guard let group=query?.ranks.models.groups.first(where:{$0.id==id}) else {return true}
        return !group.clients.contains(where:TurnPermission.supports)
    }
    private var needsModelChoice:Bool {
        model.ui.advisingModels && model.ui.filter.model != nil && (!includeRelated || baselineUnavailable)
    }
    private struct Prepared {
        let data:CohortAnalysis,rows:[Event],caption:String
        let preferred:String?, incomplete:Bool,epoch:Int
        let advice:ModelAdvice?
    }
    private var waiting:Bool {
        model.waiting.contains(where:TurnPermission.supports)
    }
    private func caption(_ key:QueryKey)->String {
        let f=key.scope
        let parts:[String?]=[key.period.caption, f.time == nil ? nil:f.timeTitle,
            f.client.map{clients[$0]}, f.agent?.localizedTitle, f.project.map(model.name),
            f.session == nil ? nil:L("所选会话","Selected session"),model.ui.advisingModels && !includeRelated ? f.model.map(RankKind.modelLabel):nil,
            includeRelated ? L("同项目 · 仅本次比较","Same projects · This comparison only"):nil,
            model.ui.advisingModels ? UsageBasis.title(false):UsageBasis.title(key.net)]
        return parts.compactMap{$0}.joined(separator:" · ")
    }
    var body:some View {
        Group {
            if needsModelChoice,let id=model.ui.filter.model,baselineUnavailable {
                unavailableBaseline(id)
            } else if !model.analyzesTurns {
                invitation
            } else if needsModelChoice {
                VStack(alignment:.leading,spacing:14) {
                    Text(L("模型建议","Model Advice")).font(ToukenType.section)
                    if let selected=model.ui.filter.model {
                        Text(RankKind.modelLabel(selected))
                            .font(.headline).lineLimit(2).truncationMode(.middle).help(RankKind.modelLabel(selected))
                    }
                    Text(L("以此模型为基准，只比较同项目、同工具下的同类任务。时段和其他筛选保持不变。关闭后仍只显示原模型。","Compare this model with alternatives for the same task, project and tool. Dates and other filters stay in place. Closing this view keeps your original selection."))
                        .fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Spacer()
                        Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                        Button(L("与同项目其他模型比较","Compare Models in These Projects")) {includeRelated=true}
                            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("advice.includeRelated")
                    }
                }.padding(22).frame(width:450)
            } else if let p=prepared {
                if p.epoch==model.ui.privacyEpoch && p.data.authorized {
                    CohortStudy(model:model,data:p.data,rows:p.rows,caption:p.caption,
                                preferred:p.preferred,incomplete:p.incomplete,advice:p.advice)
                } else {
                    Text(L("读取范围已更改。","The sources you’re tracking have changed.")).onAppear {dismiss()}
                }
            } else {
                VStack(spacing:18) {
                    ProgressView(waiting ? L("正在重新读取会话…","Reloading sessions…"):L("正在核对轮次…","Checking turns…"))
                    Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                }.frame(width:420,height:200)
            }
        }
        .task(id:model.analyzesTurns && !waiting && !needsModelChoice ? query?.key:nil) {
            guard model.analyzesTurns,!waiting,!needsModelChoice,prepared==nil,let q=query,q.key==QueryKey(model) else {return}
            // An epoch change closes an existing sheet. A new sheet opened
            // while private must also exclude prices from samples, rankings
            // and recommendations, not just the formatted currency labels.
            let raw=model.privacy ? nil:model.localPreferences?.data(forKey:LocalPricing.preferenceKey)
            let epoch=q.key.epoch, preferred=q.key.scope.model
            let title=caption(q.key), incomplete=q.key.incomplete
            let advising=model.ui.advisingModels
            let rows=advising ? q.relatedModelRows:q.models,net=advising ? false:q.key.net
            let window=model.ui.report?.bounds ?? q.key.period.bounds
            let bounds=q.key.scope.time?.clamped(to:window) ?? window
            let missing=advising ? model.analysisGaps(in:bounds):[]
            let task=Task.detached(priority:.userInitiated) { [rows,net] in
                let data=CohortAnalysis(rows:rows,net:net,pricing:raw.flatMap{try? LocalPricing(data:$0)})
                return (data,advising ? ModelAdvice(data,incompleteClients:missing,selectedModel:preferred):nil)
            }
            let (data,advice)=await withTaskCancellationHandler(operation:{await task.value},onCancel:{task.cancel()})
            guard !Task.isCancelled,model.analyzesTurns,q.key==QueryKey(model) else {return}
            prepared=Prepared(data:data,rows:rows,caption:title,preferred:preferred,incomplete:incomplete,epoch:epoch,advice:advice)
        }
        .onChange(of:model.ui.privacyEpoch) {_,_ in
            if enabling && model.analyzesTurns {enabling=false} else {dismiss()}
        }
        .onChange(of:model.analyzesTurns) {_,enabled in if !enabled {dismiss()} }
    }
    // Offer the same explicit filter removal as the model page before consent.
    private func unavailableBaseline(_ id:String)->some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("模型建议","Model Advice")).font(ToukenType.section)
            Text(RankKind.modelLabel(id)).font(.headline).lineLimit(2).truncationMode(.middle)
                .help(RankKind.model.explanation(id))
            Text(RankKind.isUnspecified(id)
                 ? L("记录中没有模型名称，无法用这些记录作比较基准。","These records don’t name a model, so they can’t serve as a baseline.")
                 : L("当前筛选范围内没有可比较的会话轮次。","No comparable turns are available with this filter."))
                .fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("advice.keepFilter")
                Button(L("移除模型筛选","Remove Model Filter")){
                    dismiss()
                    model.ui.filter.model=nil
                }.accessibilityIdentifier("advice.removeFilter")
            }
        }.padding(22).frame(width:450)
    }
    private var invitation:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(model.ui.advisingModels ? L("模型建议","Model Advice"):L("比较同类任务","Compare Similar Tasks")).font(.title2.bold())
            Text(model.ui.advisingModels ? L("在同一个项目里，比较不同模型处理同类任务的费用和重试情况。","Compare costs and retries for similar tasks in the same project."):L("选两个模型，比较它们在修复、重构等任务中的每轮用量和重试比例。","Choose two models to compare token usage and retry rates on tasks like bug fixes and refactoring."))
            Text(L("需要在本机分析已连接的 Codex 和 Claude Code 会话。开启后会重新读取日志，不保存或上传对话原文。可随时在「设置 → 数据管理」关闭。","Touken needs to analyze connected Codex and Claude Code sessions on this Mac. It will reread the logs without saving or uploading conversation text. You can turn this off in Settings → Data Management."))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("开启并重新读取","Enable and Rescan")) {
                    enabling=true
                    model.setTurnAnalysis(true)
                }.disabled(model.readingBlocked || model.clearing).accessibilityIdentifier("advice.allowTurns")
            }
        }.fixedSize(horizontal:false,vertical:true).padding(24).frame(width:432)
    }
}

struct CohortFilter:Hashable {
    var a:String,b:String,task=""
    var edits=false,metric=CohortAnalysis.Metric.output
    var from="",through=""
    init(models:[String],preferred:String?) {
        let first=preferred.flatMap{models.contains($0) ? $0:nil} ?? models.first ?? ""
        a=first
        b=models.first{$0 != first} ?? ""
    }
    private func tokens(_ s:String)->Int? {
        guard !s.isEmpty,s.utf8.allSatisfy({(48...57).contains($0)}),let n=Int(s),n<=9_007_199_254_740_991 else {return nil}
        return n
    }
    var error:String? {
        if !from.isEmpty && tokens(from)==nil || !through.isEmpty && tokens(through)==nil {
            return L("请输入非负整数，留空表示不限。","Enter a whole number of zero or more, or leave blank for no limit.")
        }
        if let low=tokens(from),let high=tokens(through),low>high {return L("上限不能小于下限。","The maximum can’t be lower than the minimum.")}
        return nil
    }
    var limited:Bool {!from.isEmpty || !through.isEmpty}
    func result(_ data:CohortAnalysis)->CohortAnalysis.Comparison? {
        guard error==nil else {return nil}
        return data.compare(a,b,task:task.isEmpty ? nil:task,edits:edits,metric:metric,
                            minimum:tokens(from),maximum:tokens(through))
    }
}

struct CohortStudy:View {
    typealias Side=CohortAnalysis.Side
    typealias Observation=CohortAnalysis.Sample
    let model:Model,data:CohortAnalysis,rows:[Event],caption:String,incomplete:Bool
    let advice:ModelAdvice?
    @State private var advisedSide:Side?
    @State private var adviceChoice=0
    @Environment(\.dismiss) private var dismiss
    @State private var filter:CohortFilter
    @State private var showingBand=false
    @State private var showExclusions=false
    @State private var inspect:String?
    @State private var selected:Observation?
    @State private var finished:Result?
    private struct Result {
        let filter:CohortFilter,value:CohortAnalysis.Comparison
    }
    init(model:Model,data:CohortAnalysis,rows:[Event],caption:String,preferred:String?,incomplete:Bool,advice:ModelAdvice?=nil) {
        self.advice=advice
        self.model=model; self.data=data; self.rows=rows; self.caption=caption; self.incomplete=incomplete
        _filter=State(initialValue:CohortFilter(models:data.models,preferred:preferred))
    }
    private var pair:CohortAnalysis.Comparison? {finished?.filter==filter ? finished?.value:nil}
    private var showsPrices:Bool {!model.privacy && data.currency != nil}
    private var footer:String {
        if model.privacy {return L("隐藏项目名时不显示 API 费用估算。","Hiding project names also hides API cost estimates.")}
        return advice==nil ? L("按本机关键词分类。未观察到重试，不能证明任务一次完成。","Tasks are classified locally by keyword. Missing retries don’t prove a task succeeded on the first try."):L("API 折算不等于实付。未记录重试或工具失败，也不能证明任务一次完成。","API estimates may differ from your bill. A turn with no recorded retries or tool errors may still have needed more work.")
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:10) {
                if inspect != nil || advisedSide != nil {
                    Button {inspect=nil;advisedSide=nil} label:{Image(systemName:"chevron.left").frame(width:17,height:18)}
                        .buttonStyle(.glass).accessibilityLabel(advice==nil ? L("返回比较","Back to Comparison"):L("返回模型建议","Back to Recommendations"))
                }
                Text(inspect != nil || advisedSide != nil ? L("核对样本","Review Sample"):(advice==nil ? L("比较同类任务","Compare Similar Tasks"):L("模型建议","Model Advice")))
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(caption).font(.callout).foregroundStyle(Color.previewDetail).lineLimit(1)
                    .truncationMode(.middle).help(caption)
            }
            if let advisedSide {
                samples(advisedSide)
            } else if let advice {
                ModelAdviceView(model:model,advice:advice,currency:data.currency,choice:$adviceChoice) {entry,name in
                    advisedSide=Side(name,advice.samples(for:entry,model:name))
                }
            } else if let inspect,let pair {
                samples(inspect==pair.left.model ? pair.left:pair.right)
            } else if data.models.count<2 {
                insufficient
            } else {
                controls
                Divider()
                if let message=filter.error {
                    ContentUnavailableView(L("用量范围有误","Check your usage range"),systemImage:"number",description:Text(message))
                } else if let pair {
                    comparison(pair)
                } else {
                    ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            Divider()
            HStack(spacing:16) {
                Text(footer)
                    .font(.callout).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }
        .padding(22).frame(width:716,height:556)
        .task(id:filter) {
            guard advice==nil,data.models.count>=2,filter.error==nil else {return}
            let f=filter
            if f.limited {try? await Task.sleep(for:.milliseconds(155))}
            guard !Task.isCancelled else {return}
            let job=Task.detached(priority:.userInitiated) { [data] in f.result(data) }
            let result=await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
            if !Task.isCancelled,let result,filter==f,data.authorized {finished=Result(filter:f,value:result)}
        }
        .sheet(item:$selected) {item in
            TurnList(model:model,selection:TurnSelection(rows,session:item.id.session,net:data.net),
                     session:item.id.session,client:item.client,net:data.net,flaggedOnly:false,initialTurn:item.id)
        }
    }
    private var insufficient:some View {
        VStack(spacing:14) {
            Spacer()
            Image(systemName:"rectangle.split.2x1").font(.largeTitle).foregroundStyle(.secondary)
            Text(data.models.isEmpty ? L("没有可比较的轮次","No comparable turns"):L("只有一个模型有可用样本","Only one model has usable data")).font(.title3.bold())
            Text(L("需要两个模型各自单独处理的完整轮次。试试扩大日期范围，或减少筛选条件。","Each model needs complete turns it handled on its own. Try a longer date range or fewer filters."))
                .foregroundStyle(Color.previewDetail)
            reasons(data.excluded,unassigned:data.unassigned,cost:data.mixedCost,priced:data.mixedPricedTurns)
            Spacer()
        }.frame(maxWidth:.infinity)
    }
    private var controls:some View {
        VStack(spacing:11) {
            HStack(spacing:10) {
                modelPicker(L("模型 A","Model A"),left:true)
                Button {
                    let previous=filter.a
                    filter.a=filter.b
                    filter.b=previous
                } label:{Image(systemName:"arrow.left.arrow.right").frame(width:22,height:20)}
                    .buttonStyle(.borderless).accessibilityLabel(L("交换两个模型","Swap models")).help(L("交换两个模型","Swap models"))
                modelPicker(L("模型 B","Model B"),left:false)
                Picker(L("任务类型","Task type"),selection:$filter.task) {
                    Text(L("全部任务","All tasks")).tag("")
                    ForEach(data.tasks,id:\.self) {task in Text(TurnSelection.Group.labels[task] ?? L("未分类","Unclassified")).tag(task)}
                }.frame(width:168).accessibilityIdentifier("cohort.task")
            }
            HStack(spacing:8) {
                Toggle(L("只看成功写入的轮次","Only turns with a successful write"),isOn:$filter.edits)
                    .help(L("只纳入工具记录明确显示写入成功的轮次。","Include only turns where a tool confirmed a successful write.")).accessibilityIdentifier("cohort.edits")
                Spacer()
                if showingBand || filter.limited {
                    Picker(L("每轮用量","Tokens per turn"),selection:$filter.metric) {
                        Text(L("输出","Output")).tag(CohortAnalysis.Metric.output)
                        Text(L("普通输入","Uncached input")).tag(CohortAnalysis.Metric.input)
                        Text(L("输入与缓存读取","Input and cache reads")).tag(CohortAnalysis.Metric.context)
                    }.labelsHidden().accessibilityLabel(L("用量口径","Count")).frame(width:142)
                    TextField(L("下限","Min"),text:$filter.from).frame(width:76).accessibilityLabel(L("最少用量（tokens）","Minimum tokens"))
                    Text("–").foregroundStyle(.secondary)
                    TextField(L("上限","Max"),text:$filter.through).frame(width:76).accessibilityLabel(L("最多用量（tokens）","Maximum tokens"))
                    Text(L("Token","Tokens")).foregroundStyle(.secondary)
                    Button {filter.from="";filter.through="";showingBand=false} label:{Image(systemName:"xmark.circle.fill")}
                        .buttonStyle(.plain).accessibilityLabel(L("移除用量限制","Remove token limits"))
                } else {
                    Button(L("限定每轮用量…","Set Token Range…")){showingBand=true}.buttonStyle(.link).accessibilityIdentifier("cohort.band")
                }
            }
        }
    }
    private func modelPicker(_ title:String,left:Bool)->some View {
        let value=Binding<String>(get:{left ? filter.a:filter.b},set:{ next in
            // Picking the opposite side swaps it, so two identical columns are impossible.
            if left {
                if next==filter.b {filter.b=filter.a}
                filter.a=next
            } else {
                if next==filter.a {filter.a=filter.b}
                filter.b=next
            }
        })
        return Picker(title,selection:value) {
            ForEach(data.models,id:\.self) {name in Text(RankKind.modelLabel(name)).tag(name)}
        }.frame(maxWidth:.infinity).help(value.wrappedValue)
    }

    private func comparison(_ result:CohortAnalysis.Comparison)->some View {
        let a=result.left,b=result.right
        return ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if incomplete {Text(L("部分来源读取不完整，以下仅比较能核实的轮次。","Some sources are incomplete. Only verified turns are included.")).foregroundStyle(Color.previewDetail)}
                HStack(spacing:12) {
                    population(a)
                    population(b)
                }
                reasons(result.excluded,unassigned:result.unassigned,cost:result.mixedCost,priced:result.mixedPricedTurns)
                if a.turns>0 || b.turns>0 {
                    if a.turns==0 || b.turns==0 {
                        Text(L("只有一侧符合条件。可放宽任务或用量范围。","Only one model matches. Try more task types or a wider token range.")).foregroundStyle(Color.previewDetail)
                    }
                    Grid(alignment:.trailing,horizontalSpacing:16,verticalSpacing:10) {
                        GridRow {
                            Text(L("每轮统计","Per turn")).gridColumnAlignment(.leading)
                            Text(a.model).lineLimit(1).truncationMode(.middle).help(a.model)
                            Text(b.model).lineLimit(1).truncationMode(.middle).help(b.model)
                        }.font(.headline)
                        Divider()
                        stat(L("用量中位数","Median tokens"),number(a.tokens?.median),number(b.tokens?.median))
                        stat(L("用量 P90","P90 tokens"),number(a.tokens?.p90),number(b.tokens?.p90))
                        stat(L("平均用量","Mean tokens"),number(a.tokens?.mean),number(b.tokens?.mean))
                        if showsPrices {
                            Divider()
                            stat(L("可折算的轮次","Turns with pricing"),priced(a),priced(b))
                            stat(L("API 折算中位数","Median API cost"),money(a.cost?.median),money(b.cost?.median))
                            stat(L("API 折算 P90","P90 API cost"),money(a.cost?.p90),money(b.cost?.p90))
                            stat(L("平均 API 折算","Mean API cost"),money(a.cost?.mean),money(b.cost?.mean))
                        }
                        Divider()
                        stat(L("发生重试的轮次","Turns with retries"),retry(a),retry(b))
                        stat(L("未观察到重试","No retries observed"),percent(a.noRetryRate),percent(b.noRetryRate))
                        stat(L("累计重试次数","Total retries"),count(a,a.retries),count(b,b.retries))
                        stat(L("累计失败次数","Total failures"),count(a,a.failures),count(b,b.failures))
                    }.monospacedDigit()
                    if !model.privacy && data.currency==nil {
                        Text(L("没有可用的本机价表。可在设置中添加价格，再比较每轮 API 折算费用。","No prices available. Add rates in Settings to compare estimated API costs per turn."))
                            .font(.callout).foregroundStyle(Color.previewDetail)
                    } else if showsPrices,a.cost != nil || b.cost != nil {
                        DisclosureGroup(L("折算费用分布","Estimated cost distribution")) {
                            histogram(a,b)
                        }
                    }
                    DisclosureGroup(L("输入、输出与缓存","Input, output, and cache")) {
                        Grid(alignment:.trailing,horizontalSpacing:16,verticalSpacing:10) {
                            GridRow {
                                Text(L("中位数 / P90","Median / P90")).gridColumnAlignment(.leading)
                                Text(a.model).lineLimit(1)
                                Text(b.model).lineLimit(1)
                            }.font(.headline)
                            stat(L("普通输入","Uncached input"),interval(a.input),interval(b.input))
                            stat(L("输出","Output"),interval(a.output),interval(b.output))
                            stat(L("普通输入与缓存读取","Uncached input and cache reads"),interval(a.context),interval(b.context))
                        }.padding(.top,8)
                    }
                    Text(L("用量以 Token 计。P90 是第 90 百分位。折算只统计有完整价格的轮次，与实际账单分开。","Usage is measured in tokens. P90 is the 90th percentile. Cost estimates include only turns with complete pricing and are separate from your actual bill."))
                        .font(.callout).foregroundStyle(Color.previewDetail)
                } else {
                    ContentUnavailableView(L("没有符合条件的轮次","No matching turns"),systemImage:"line.3.horizontal.decrease.circle",
                        description:Text(L("试试其他任务，或移除每轮用量限制。","Choose another task type or clear the token limits.")))
                }
            }.padding(.trailing,8).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func stat(_ label:String,_ left:String,_ right:String)->some View {
        GridRow {
            Text(label).foregroundStyle(Color.previewDetail).frame(width:178,alignment:.leading)
            Text(left).frame(maxWidth:.infinity,alignment:.trailing)
            Text(right).frame(maxWidth:.infinity,alignment:.trailing)
        }.accessibilityElement(children:.combine)
    }
    private func population(_ side:Side)->some View {
        Button {inspect=side.model} label:{
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(side.model).lineLimit(1).truncationMode(.middle).help(side.model).foregroundStyle(Color.previewDetail)
                    Text(L("\(side.turns.formatted()) 轮 · \(side.sessions.formatted()) 个会话","\(AppLanguage.count(side.turns.formatted(),"turn")) · \(AppLanguage.count(side.sessions.formatted(),"session"))")).font(.headline).monospacedDigit()
                }
                Spacer()
                if side.turns>0 {
                    HStack(spacing:3) {
                        Text(L("核对样本","Review Sample"))
                        Image(systemName:"chevron.right").imageScale(.small)
                    }.font(.callout).foregroundStyle(model.ui.linkTint)
                }
            }.padding(.horizontal,13).padding(.vertical,11).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(side.turns==0).background(.primary.opacity(0.046),in:RoundedRectangle(cornerRadius:12))
            .accessibilityIdentifier(side.model==filter.a ? "cohort.sampleA":"cohort.sampleB")
    }
    private func histogram(_ a:Side,_ b:Side)->some View {
        let x=a.histogram, y=b.histogram
        let peak=max(1,max(x.counts.max() ?? 0,y.counts.max() ?? 0))
        return VStack(alignment:.leading,spacing:8) {
            ForEach([a,b],id:\.model) {side in
                let h=side.histogram
                if side.cost != nil {
                    Text(side.model).lineLimit(1).font(.headline)
                    HStack(alignment:.bottom,spacing:5) {
                        ForEach(h.counts.indices,id:\.self) {i in
                            let n=h.counts[i]
                            let start=i==0 ? 0:h.edges[i-1]
                            let end=i<h.edges.count ? h.edges[i]:nil
                            let label=end.map{money(start)+L(" 至 "," to ")+money($0)+L("（不含上限）"," (exclusive)")} ?? money(start)+L(" 及以上"," or more")
                            VStack(spacing:3) {
                                Text(n.formatted()).monospacedDigit()
                                Rectangle().fill(model.ui.chartTint).frame(height:48*CGFloat(n)/CGFloat(peak))
                                Text((end==nil ? "≥":"")+decimal(start)).lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(Color.previewDetail)
                            }.frame(maxWidth:.infinity).help(label)
                                .accessibilityElement(children:.ignore).accessibilityLabel(label+L("，\(n) 轮",", \(AppLanguage.count(String(n),"turn"))"))
                        }
                    }.font(.caption)
                }
            }
            Text(L("每个模型单独分档。下方是每档起价（\(data.currency ?? "")），上方是轮数。最后一档包含所有更高费用。","Each model has its own scale. The labels show the starting cost (\(data.currency ?? "")) below each bar and the turn count above it. The last bar includes all higher costs."))
                .foregroundStyle(Color.previewDetail).font(.callout)
        }.padding(.vertical,6)
    }
    @ViewBuilder private func reasons(_ counts:[String:Int],unassigned:Int,cost:Double?,priced:Int)->some View {
        let reasons=[("mixed",L("混合模型","Multiple models")),("partial",L("不完整或有冲突","Incomplete or conflicting data")),("unknown",L("主模型未知","Unknown primary model")),
            ("call",L("无法确认主调用","Primary call unverified")),("unclassified",L("任务未分类","Unclassified task")),("archiveTime",L("只有归档时间","Archive date only")),
            ("cumulative",L("累计读数","Cumulative readings")),("otherTask",L("其他任务","Other tasks")),("noEdit",L("无成功写入记录","No confirmed write")),
            ("otherModel",L("其他模型","Other models")),("detail",L("用量明细不足","Missing usage details")),("missingVolume",L("缺少筛选用量","Missing token count")),("outside",L("超出所选范围","Outside range"))]
        let skipped=counts.values.reduce(0,+)
        if skipped>0 || unassigned>0 {
            DisclosureGroup(isExpanded:$showExclusions) {
                VStack(alignment:.leading,spacing:5) {
                    ForEach(reasons.indices,id:\.self) {i in
                        let entry=reasons[i]
                        if let n=counts[entry.0],n>0 {
                            Text(entry.1+" · "+n.formatted()+L(" 轮"," turns")+(entry.0=="mixed" && showsPrices ?
                                    L("（\(priced) 轮有价格，合计 "," (\(AppLanguage.count(String(priced),"turn")) with prices, total ")+money(cost)+L("）",")"):""))
                        }
                    }
                    if unassigned>0 {Text(L("\(unassigned.formatted()) 条记录没有可核实的轮次。","Records without a verified turn: \(unassigned.formatted())"))}
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,4)
            } label:{
                Text([skipped>0 ? L("\(skipped.formatted()) 轮未纳入","\(AppLanguage.count(skipped.formatted(),"turn")) excluded"):nil,
                    unassigned>0 ? L("\(unassigned.formatted()) 条记录无法归入轮次","Records with no matching turn: \(unassigned.formatted())"):nil].compactMap{$0}.joined(separator:" · "))
            }.font(.callout).foregroundStyle(Color.previewDetail)
        }
    }
    private func samples(_ side:Side)->some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(side.model).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(L("\(side.turns.formatted()) 轮 · \(side.sessions.formatted()) 个会话","\(AppLanguage.count(side.turns.formatted(),"turn")) · \(AppLanguage.count(side.sessions.formatted(),"session"))"))
            }
            Divider()
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(side.samples) {s in
                        Button {selected=s} label:{
                            HStack(spacing:14) {
                                VStack(alignment:.leading,spacing:5) {
                                    Text((s.multipleProjects ? L("多个项目","Multiple projects"):model.name(s.project))+" · "+s.group.label).fontWeight(.medium)
                                    let session=model.sessionName(s.id.session,client:s.client) ?? clients[s.client]
                                    Text(localText(s.start,"M/d HH:mm")+" · "+session+L(" · 第 \(s.ordinal) 轮"," · Turn \(s.ordinal)"))
                                        .font(.callout).foregroundStyle(Color.previewDetail)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:8)
                                VStack(alignment:.trailing,spacing:5) {
                                    Text(L("\(AppLanguage.tokens(s.tokens)) · 重试 \(s.retries) 次","\(AppLanguage.tokens(s.tokens)) · Retries: \(s.retries)"))
                                    Text(L("输入 ","Input ")+integer(s.input)+L(" · 输出 "," · Output ")+integer(s.output)+L(" · 输入与缓存 "," · Input & cache ")+integer(s.context))
                                        .font(.callout).foregroundStyle(Color.previewDetail)
                                }
                                if showsPrices {Text(money(s.cost)).frame(width:115,alignment:.trailing)}
                                Image(systemName:"chevron.right").foregroundStyle(Color.previewDetail)
                            }.monospacedDigit().padding(.vertical,11).padding(.horizontal,7).contentShape(Rectangle())
                        }.buttonStyle(PreviewHover()).accessibilityHint(L("打开该会话的这一轮","Show this turn in its session"))
                            .accessibilityIdentifier("cohort.inspectTurn")
                        Divider()
                    }
                }.padding(.trailing,8)
            }
        }
    }
    private func integer(_ n:Int?)->String {n?.formatted() ?? "—"}
    private func number(_ n:Double?)->String {n?.formatted(.number.precision(.fractionLength(0...2))) ?? "—"}
    private func decimal(_ n:Double)->String {
        n>0 && n<0.000001 ? n.formatted(.number.notation(.scientific).precision(.significantDigits(2))) :
            n.formatted(.number.precision(.fractionLength(0...6)))
    }
    private func money(_ n:Double?)->String {
        guard let n,let currency=data.currency else {return "—"}
        return currency+" "+decimal(n)
    }
    private func percent(_ n:Double?)->String {n?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—"}
    private func retry(_ s:Side)->String {s.turns>0 ? L("\(s.retriedTurns.formatted()) 轮 · ","\(AppLanguage.count(s.retriedTurns.formatted(),"turn")) · ")+percent(s.retryRate):"—"}
    private func count(_ s:Side,_ n:Int)->String {s.turns>0 ? n.formatted():"—"}
    private func priced(_ s:Side)->String {s.turns>0 ? "\((s.turns-s.unpriced).formatted()) / \(s.turns.formatted())":"—"}
    private func interval(_ d:CohortAnalysis.Distribution?)->String {
        guard let d else {return "—"}
        return number(d.median)+" / "+number(d.p90)+L(" · \(d.count) 轮"," · \(AppLanguage.count(String(d.count),"turn"))")
    }
}
