import SwiftUI

// The comparison owns its date selection. Leaving it must not reset the
// dashboard's calendar, filters, billing cycle or navigation history.
struct ComparePeriodsView:View {
    let model:Model
    @State private var dates:CompareDates
    @State private var inputs=[String:String]()
    private var validInputs:Bool {
        inputs.values.allSatisfy{CivilDateField.parse($0,through:model.snapshot.captured) != nil}
    }
    @State private var followChart=false
    @State private var dimension=DateComparison.Dimension.project
    @State private var result:(ComparisonRequest,DateComparison)?
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss

    init(model:Model) {
        self.model=model
        _dates=State(initialValue:CompareDates(model.ui.comparisonDraft ?? model.periodRange,now:model.snapshot.captured))
    }
    private var current:Bool {calendar.isDate(dates.last,inSameDayAs:model.snapshot.captured)}
    var filters:String {
        let f=model.ui.filter
        let role=f.agent.map{$0 == .unknown ? L("未识别角色","Unknown role"):$0.localizedTitle}
        let scope=[f.client.map{clients[$0]},f.project.map(model.name),f.model.map(RankKind.modelLabel),
                   f.session == nil ? nil:L("所选会话","Selected session"),role].compactMap{$0}
        return ([model.ui.basis]+scope).joined(separator:" · ")
    }
    private var comparisonHint:String {
        if followChart && model.periodRange.isLast24Hours {
            return L("与 24 小时前相同时长的区间对比。","Compared with the same interval 24 hours earlier.")
        }
        if !followChart && dates.elapsedRange != nil {
            return L("按实际经过的时间统计，每个时段均为 24 小时。","Both periods span exactly 24 hours, including clock changes.")
        }
        if followChart {
            return L("沿用图中所选日期或小时，与上期对应时段对比。","Compares the selected dates or hour with the corresponding interval last period.")
        }
        if current && dates.align {
            return L("两边均截至上次读取对应的当地时刻。","Both periods end at the local time of the last scan.")
        }
        if current && dates.through < calendar.startOfDay(for:model.snapshot.captured) {
            return L("所选时段截至上次读取，对比时段包含结束日全天。","The selected period ends at the last scan. The reference includes the full final day.")
        }
        return L("按本机日期统计，含开始和结束当天。","Dates are local and include both the start and end dates.")
    }
    var body:some View {
        let request=ComparisonRequest(model,dates:followChart ? dates.followingChart(QueryKey(model)):dates)
        let scope=filters
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:12) {
                Text(L("对比时段","Compare Periods")).font(.system(size:20,weight:.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(scope).lineLimit(1).truncationMode(.middle).help(scope).foregroundStyle(.secondary)
                    .accessibilityLabel(scope).accessibilityIdentifier("compare.scope")
            }
            if let time=request.key.scope.time,model.ui.comparisonDraft==nil || model.ui.comparisonDraft==request.key.period {
                chartChoice(request,time)
            }
            if !followChart,dates.elapsedRange != nil {
                HStack {
                    Text(L("所选 24 小时与前 24 小时","Selected 24 hours vs. previous 24 hours")).fontWeight(.medium)
                    Spacer()
                    Button(L("自选日期","Choose Dates")) {dates.preceding()}
                        .accessibilityIdentifier("compare.chooseDates")
                }
            } else if !followChart {
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        datesRow(L("所选时段","Selected"),id:"compare.selected",first:$dates.start,end:$dates.last)
                        Spacer()
                        if current {
                            Toggle(L("对齐到同一时刻","Match elapsed time"),isOn:$dates.align)
                                .help(dates.matchesYear ?
                                      L("对齐到去年同月同日的读取时刻。若去年没有 2 月 29 日，则使用 2 月 28 日。","Match the same date and local time last year. February 29 maps to February 28.") :
                                      L("用上次读取的当地时间，比较两个时段相同天数、相同时刻前的记录。","Compare the same number of days in both periods, up to the local time of the last scan."))
                                .accessibilityIdentifier("compare.align")
                        }
                    }
                    HStack {
                        datesRow(L("对比时段","Reference"),id:"compare.reference",first:$dates.reference,end:$dates.through)
                        Spacer()
                        Button(L("选前一时段","Previous Period")){
                            inputs.removeAll()
                            dates.preceding()
                        }.disabled(!validInputs)
                            .help(L("紧接所选时段之前的相同天数","Use the same number of days immediately before the selected period"))
                            .accessibilityIdentifier("compare.previous")
                    }
                }
            }
            Divider()
            ScrollView {
                if !followChart && !validInputs {
                    Text(CivilDateField.hint).foregroundStyle(Color.red)
                } else if let (key,report)=result,key==request {
                    VStack(alignment:.leading,spacing:12) {
                        summary(report)
                        Picker(L("按类别查看","Group by"),selection:$dimension) {
                            ForEach(DateComparison.Dimension.allCases,id:\.self) {dim in
                                Text(dim.kind.title).tag(dim)
                            }
                        }.pickerStyle(.segmented).labelsHidden().frame(width:220,alignment:.leading)
                        table(report)
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6)
                } else if let error {
                    Text(error).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                } else {
                    ProgressView(L("正在对比…","Comparing…")).padding(.top,60)
                }
            }.id(request.dates)
            Divider()
            HStack {
                Text(comparisonHint)
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
                    .accessibilityIdentifier("compare.done")
            }
        }
        .padding(21).frame(width:664,height:526)
        .task(id:request) {
            let snapshot=model.snapshot
            error=nil
            let task=Task.detached(priority:.userInitiated) {
                try DateComparison(snapshot:snapshot,scope:request.key.scope,net:request.key.net,
                                   dates:request.dates,gap:request.gap,observed:request.observed,allowRecorded:request.allowRecorded)
            }
            do {
                let value=try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                if !Task.isCancelled {result=(request,value)}
            } catch let problem as CompareDates.Invalid {
                if !Task.isCancelled {self.error=problem.message}
            } catch {
                if !Task.isCancelled {self.error=L("暂时无法比较，请重新选择时段。","Can’t compare these periods. Try different dates.")}
            }
        }
    }

    private func chartChoice(_ request:ComparisonRequest,_ interval:Range<Date>)->some View {
        let f=request.key.scope
        let label=f.timeTitle.isEmpty ? PeriodComparison.Window(start:interval.lowerBound,end:interval.upperBound,partial:false).caption : f.timeTitle
        let message=followChart ? L("沿用图中时段 · \(label)","Using chart selection · \(label)") :
            L("按所选日期对比，未使用图中 \(label)","Comparing dates without the chart selection \(label)")
        let problem:String? = {
            do { _=try dates.followingChart(request.key).windows(at:request.observed);return nil }
            catch let issue as CompareDates.Invalid {return issue.message}
            catch {return L("无法匹配上期时段。","No matching prior period.")}
        }()
        return HStack(alignment:.firstTextBaseline,spacing:8) {
            VStack(alignment:.leading,spacing:4) {
                Text(message).fontWeight(.medium).monospacedDigit().accessibilityIdentifier("compare.chartNotice")
                if !followChart,let problem {Text(problem).font(.callout).foregroundStyle(.secondary)}
            }.fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:4)
            if problem==nil || followChart {
                Button(followChart ? L("按日期对比","Compare Dates"):L("沿用所选时段","Use Chart Selection")) {followChart.toggle()}
                    .fixedSize().accessibilityIdentifier("compare.chartSelection")
            }
        }
    }
    private func datesRow(_ name:String,id:String,first:Binding<Date>,end:Binding<Date>)->some View {
        HStack(spacing:10) {
            Text(name).fontWeight(.medium).fixedSize().frame(width:70,alignment:.leading)
            CivilDateField(label:name+L("开始日期"," start date"),id:id+".start",through:model.snapshot.captured,
                           date:first,inputs:$inputs)
            Text(L("至","to")).foregroundStyle(.secondary)
            CivilDateField(label:name+L("结束日期"," end date"),id:id+".end",through:model.snapshot.captured,
                           date:end,inputs:$inputs)
        }.fixedSize()
    }

    private func rate(_ number:Double?)->String {
        guard let number else {return "—"}
        if number>0 && number<0.01 {return "<0.01"}
        return number.formatted(.number.precision(.fractionLength(0...2)))
    }
    private func change(_ n:Int)->String {
        n==0 ? L("持平","No change"):(n>0 ? "+":"−")+abs(n).formatted()
    }
    private func coverage(_ s:DateComparison.Summary)->String {
        if s.window.elapsed || (followChart && s.window.days==1) {
            return L("\(s.amount.count.formatted()) 条记录",AppLanguage.count(s.amount.count.formatted(),"record"))
        }
        return L("\(s.recordedDays)/\(s.window.days) 天有记录","Active days: \(s.recordedDays)/\(s.window.days)")
    }
    @ViewBuilder private func summary(_ c:DateComparison)->some View {
        let a=c.selected,b=c.reference
        let selected=L("所选 · ","Selected · ")+a.window.caption
        let reference=L("对比 · ","Comparison · ")+b.window.caption
        ViewThatFits(in:.horizontal) {
            HStack {Text(selected).fixedSize();Spacer();Text(reference).fixedSize()}
            VStack(alignment:.leading,spacing:3) {Text(selected);Text(reference)}
        }.font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail)
        if let delta=c.timed?.change ?? c.change {
            if c.timed != nil {
                Label(c.recordedOnly
                    ? L("部分数据未读到。变化和分组只比较已读且有实际时间的记录。","Some records are missing. Changes and groups use only timestamped records.")
                    : L("仅有归档日期的记录计入总量，不参与变化计算和分组。","Records with only an archive date count toward totals, but not changes or groups."),
                      systemImage:"info.circle")
                    .font(ToukenType.detail).foregroundStyle(.secondary)
                    .accessibilityIdentifier("compare.timed")
            } else if c.recordedOnly {
                Label(L("仅比较已记录用量，部分数据未读到","Recorded usage only · Some records are missing"),systemImage:"info.circle")
                    .font(ToukenType.detail).foregroundStyle(.secondary)
            }
            HStack(alignment:.firstTextBaseline,spacing:9) {
                Text(delta==0 ? L("用量持平","Usage unchanged"):change(delta)+" "+AppLanguage.tokenUnit(abs(delta)))
                    .font(.system(size:22,weight:.semibold)).monospacedDigit()
                    .fixedSize()
                if let now=c.timed?.selected ?? a.total,let prior=c.timed?.reference ?? b.total,
                   let percent=AttributionChange.rate(now:now,before:prior) {
                    Text((delta>0 ? L("增加 ","Up "):L("减少 ","Down "))+percent).foregroundStyle(.secondary)
                }
                Spacer()
                if !a.window.elapsed && a.window.days != b.window.days && !c.recordedOnly && c.timed==nil {
                    if dates.matchesYear && !followChart {
                        Text(L("按自然年对齐，闰年会多一天","Calendar dates match. Leap years include an extra day.")).foregroundStyle(.secondary)
                    } else {
                        Text(a.perDay != nil && b.perDay != nil
                             ? L("时段天数不同，可比较日均用量","These periods differ in length. Compare daily averages instead.")
                             : L("两个时段的天数不同","The periods span different numbers of days.")).foregroundStyle(.secondary)
                    }
                }
            }
        } else if let reason=c.reason {
            Label(reason,systemImage:"info.circle").foregroundStyle(.secondary)
        }
        VStack(spacing:8) {
            row(L("已记录用量","Recorded usage"),a.total?.formatted() ?? a.amount.display,b.total?.formatted() ?? b.amount.display,nil,tip:a.amount.exact+" / "+b.amount.exact,
                captions:(L("所选 · ","Selected · ")+coverage(a),L("对比 · ","Comparison · ")+coverage(b)))
            if let timed=c.timed {
                row(L("有实际时间的用量","Timestamped usage"),timed.selected.formatted(),timed.reference.formatted(),nil,
                    tip:L("仅这些用量参与对比和分组。","Only this usage counts toward the change and the breakdown."))
            }
            if a.perDay != nil && b.perDay != nil {
                row(L("日均","Daily average"),rate(a.perDay),rate(b.perDay),nil,tip:L("已记录用量除以所选的日历天数。","Recorded usage divided by all calendar days in the period."))
            }
            if a.per100 != nil || b.per100 != nil {
                row(L("每百次调用","Per 100 calls"),rate(a.per100),rate(b.per100),nil,
                    tip:L("只统计能区分主调用和辅助记录的时段。历史记录缺少调用标记时显示 —。","Only periods with identifiable primary calls count. A dash means older records lack call markers."))
            } else if c.reason==nil && !c.recordedOnly {
                Text(L("无法确认调用次数，暂不比较每百次调用的用量。","The call count is unknown, so usage per 100 calls can’t be compared."))
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        if a.window.bounds.overlaps(b.window.bounds) {
            Text(L("两个时段有重叠，重叠日期分别计入两边。","The periods overlap. Dates in both periods count toward both totals.")).foregroundStyle(.secondary)
        }
    }
    private func row(_ name:String,_ a:String,_ b:String,_ delta:String?,tip:String,
                     captions:(String,String)?=nil)->some View {
        VStack(spacing:7) {
            if let captions {
                HStack {
                    Spacer()
                    Text(captions.0).frame(width:173,alignment:.trailing)
                    Text(captions.1).frame(width:173,alignment:.trailing)
                }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:6)
                Text(a).frame(width:delta==nil ? 173:100,alignment:.trailing)
                Text(b).frame(width:delta==nil ? 173:100,alignment:.trailing)
                if let delta {Text(delta).frame(width:114,alignment:.trailing)}
            }.lineLimit(1).minimumScaleFactor(0.82).monospacedDigit().accessibilityElement(children:.combine)
        }.help(tip)
    }
    @ViewBuilder private func table(_ c:DateComparison)->some View {
        let list=(c.timed?.rows ?? c.rows)[dimension] ?? []
        if !list.isEmpty {
            LazyVStack(alignment:.leading,spacing:9) {
                let title=dimension.kind.title+(c.timed == nil ? "" : L(" · 仅计有时间戳的记录"," · Timestamped only"))
                row(title,L("所选","Selected"),L("对比","Comparison"),L("增减","Change"),tip:L("按已记录用量的变化幅度排序。","Sorted by the size of the change in recorded usage."))
                    .foregroundStyle(.secondary).font(.callout)
                Divider()
                ForEach(list) { r in
                    let name=dimension.kind.name(r.id,model:model)
                    let tip=name+L(" · 所选 "," · Selected ")+(r.selected?.exact ?? L("无记录","No records"))+L(" · 对比 "," · Comparison ")+(r.reference?.exact ?? L("无记录","No records"))
                    HStack(spacing:5) {
                        if dimension == .model && RankKind.isUnspecified(r.id) {ModelNameInfo()}
                        row(name,quantity(r.selected),quantity(r.reference),
                            r.observedChange.map{abs($0)<1_000_000_000 ? change($0):PeriodComparison.signed($0)} ?? r.coverage,tip:tip)
                    }
                }
                Text(L("只比较已记录用量。没有记录的日期或项目，用量未知。","Only recorded usage is compared. Missing dates or projects have unknown usage."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    private func quantity(_ amount:UsageSum?)->String {
        guard let amount else {return "—"}
        return amount.complete && amount.total<1_000_000_000 ? amount.total.formatted():amount.display
    }
}

extension View {
    func comparisonSheet(_ model:Model)->some View {
        @Bindable var ui=model.ui
        return self.sheet(isPresented:$ui.comparing,onDismiss:{ui.comparisonDraft=nil}) {ComparePeriodsView(model:model)}
            .onChange(of:ui.privacyEpoch) {ui.comparing=false}
            .onChange(of:ui.report?.id) {ui.comparing=false}
    }
}
