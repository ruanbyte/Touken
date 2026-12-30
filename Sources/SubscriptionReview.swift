import SwiftUI
import UniformTypeIdentifiers
import Darwin

struct SubscriptionWindow:Equatable {
    let cycle:Range<Date>,through:Date,elapsedDays:Int,asOf:Date
    init?(plan:ManualSubscription,now:Date,previous:Bool) {
        let cal=calendar
        guard let current=plan.cycle(on:now),
              let interval=previous ? plan.cycle(on:current.lowerBound.addingTimeInterval(-1)):current,
              let last=cal.date(byAdding:.day,value:-1,to:interval.upperBound) else {return nil}
        cycle=interval
        asOf=now
        through=min(cal.startOfDay(for:now),last)
        guard let elapsed=cal.dateComponents([.day],from:interval.lowerBound,to:through).day,elapsed>=0 else {return nil}
        elapsedDays=elapsed+1
    }
    var label:String {PreferenceLayout.date(cycle.lowerBound)+" – "+PreferenceLayout.date(through)}
}

extension UsageSum {
    var displayWithUnit:String {
        known==0 ? display : display+" "+AppLanguage.tokenUnit(total)
    }
}

struct SubscriptionBreakdown {
    struct Tool {
        let client:Int
        var usage=UsageSum([],net:false)
        var days=Set<Int>()
    }
    let tools:[Tool],activeDays:Int,usage:UsageSum,archived:Int
    let valuation:LocalPricing.Summary?
    var coverage:SpendingCoverage {
        .estimate(priced:valuation?.priced ?? 0,records:usage.count)
    }
    let billing:[BillingGroup]
    let models:[String]

    init(snapshot:Snapshot,window:SubscriptionWindow,members:[Int],net:Bool,pricing:LocalPricing?) throws {
        let snapshot=snapshot.usesCurrentZone ? snapshot:Snapshot(snapshot.readings,now:snapshot.captured)
        let cutoff=min(snapshot.captured,window.asOf)
        let cal=calendar,today=cal.startOfDay(for:snapshot.captured)
        let first=cal.dateComponents([.day],from:window.through,to:today).day ?? 0
        var rows=[Event](),days=Set<Int>(),parts=[Int:Tool](),seen=Set<String>()
        for i in members {parts[i]=Tool(client:i)}
        var sum=UsageSum([],net:net),archiveCount=0
        // Use the same post-exclusion, post-grouping snapshot as the main
        // window. A cycle can begin on a clipped renewal date or a DST day.
        for event in snapshot.slice(first,first+window.elapsedDays) {
            guard parts[event.client] != nil, event.row.date<=cutoff,
                  window.cycle.contains(event.row.date) else {continue}
            if sum.count.isMultiple(of:512) {try Task.checkCancellation()}
            let value=event.amount(net:net)
            sum.add(value)
            if event.row.archiveTime {archiveCount+=1}
            days.insert(event.day)
            if !event.row.archiveTime && !event.row.cumulative && event.row.missing.isEmpty {
                seen.insert(event.model)
            }
            parts[event.client]?.days.insert(event.day)
            parts[event.client]?.usage.add(value)
            rows.append(event)
        }
        self.tools=members.compactMap{parts[$0]}
        self.activeDays=days.count
        self.usage=sum
        self.archived=archiveCount
        self.models=Array(Set(seen.compactMap{LocalPricing.canonicalModel($0,in:pricing)})).sorted()
        try Task.checkCancellation()
        valuation=pricing?.value(rows)
        billing=try BillingGroup.groups(rows,members:members,net:net,pricing:pricing)
    }
}

extension LocalPricing {
    static let preferenceKey="localModelPriceTable168"
    static func read(_ url:URL) throws->LocalPricing {
        guard url.isFileURL else {throw CocoaError(.fileReadUnsupportedScheme)}
        let access=url.startAccessingSecurityScopedResource()
        defer {if access {url.stopAccessingSecurityScopedResource()}}
        let fd=Darwin.open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else {throw CocoaError(.fileReadNoPermission)}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? file.close()}
        var info=stat()
        guard fstat(fd,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else {throw CocoaError(.fileReadUnknown)}
        guard info.st_size<=Self.maxBytes else {throw CocoaError(.fileReadTooLarge)}
        guard let bytes=try file.read(upToCount:Self.maxBytes+1),bytes.count==info.st_size else {throw CocoaError(.fileReadCorruptFile)}
        return try LocalPricing(data:bytes)
    }
}

struct SubscriptionReview:View {
    let model:Model
    let plan:ManualSubscription
    let primary:Int
    let subscriptions:SubscriptionBook
    let back:()->Void
    @Binding var previous:Bool
    @State private var rates:SavedRates?
    @State private var loadedRevision:Int?
    private var pricing:LocalPricing? {rates?.book}
    @State private var choosing=false
    @State private var importing=false
    @State private var change:TableChange?
    @State private var notice:String?
    @State private var finished:Result?
    @State private var failure=false
    @State private var priceSheet:PriceSheet?
    @State private var paymentCycle:PaymentCycle?
    @State private var billingReview:BillingReview.Context?
    @State private var rules:BillingRules?
    private struct PriceSheet:Identifiable {
        let id=UUID()
        let models:[String],start:Date,rates:SavedRates
    }
    private enum TableChange:Identifiable {
        case replace(LocalPricing,SavedRates),remove(SavedRates)
        var id:Int {if case .remove=self {return 1};return 0}
    }
    // Moving the clock within a day changes the figures only when an event
    // crosses the cutoff. An idle refresh must leave the analysis visible.
    struct Key:Equatable {
        let members:[Int],versions:[UUID?],zone:String,net:Bool,revision:Int
        let cycle:Range<Date>,through:Date,capturedDay:Date,futureRows:Int,nextEvent:Date?
        init(snapshot:Snapshot,window:SubscriptionWindow,members:[Int],net:Bool,revision:Int) {
            self.members=members
            versions=members.map{snapshot.readings.indices.contains($0) ? snapshot.readings[$0].revision:nil}
            zone=calendar.timeZone.identifier
            self.net=net
            self.revision=revision
            cycle=window.cycle
            through=window.through
            capturedDay=calendar.startOfDay(for:snapshot.captured)
            futureRows=snapshot.futureRowCount
            nextEvent=snapshot.nextCapturedEvent(after:window.asOf)
        }
    }
    private struct Result {let key:Key,value:SubscriptionBreakdown}
    private var members:[Int] {plan.members(primary:primary)}
    init(model:Model,plan:ManualSubscription,primary:Int,subscriptions:SubscriptionBook,previous:Binding<Bool>,back:@escaping ()->Void) {
        self.model=model; self.plan=plan;self.primary=primary;self.back=back;self.subscriptions=subscriptions
        _previous=previous
        _rules=State(initialValue:BillingRules.read(model.localPreferences))
    }

    var body:some View {
        HStack(spacing:12) {
            Button(action:back){Image(systemName:"chevron.left").frame(width:18,height:20)}
                .buttonStyle(.glass).accessibilityLabel(L("返回订阅列表","Back to Subscriptions"))
            Text(L("订阅分析","Subscription Analysis")).font(.system(size:20,weight:.bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength:0)
            SpendingButton(model:model)
            Picker(L("订阅周期","Billing cycle"),selection:$previous) {
                Text(L("本期至今","This cycle to date")).tag(false)
                Text(L("上一期","Previous period")).tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().paymentActionIdentifier("subscription.cycle")
        }
        if !model.privacy {
            TimelineView(.periodic(from:.now,by:60)) { _ in
                // A new snapshot can arrive between scheduled timeline ticks.
                let now=Date()
                if let window=SubscriptionWindow(plan:plan,now:now,previous:previous) {
                    let key=Key(snapshot:model.snapshot,window:window,members:members,net:model.ui.net,revision:model.ui.pricingRevision)
                    ScrollView {
                        if let result=finished,result.key==key {
                            details(result.value,window:window,now:now)
                        } else if failure {
                            Text(L("暂时无法计算，请返回订阅列表重试。","Can’t calculate usage. Go back to Subscriptions and try again."))
                        } else {ProgressView(L("正在核对本机记录…","Checking local records…")).padding(.top,60)}
                    }.preferenceScrolling()
                        .task(id:key){await calculate(key,window:window)}
                }
            }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.json]) { result in
                switch result {
                case .success(let url):importTable(url)
                case .failure:notice=L("未能打开所选文件，请检查访问权限。","Can’t open the file. Check access permissions.")
                }
            }
            .sheet(item:$priceSheet,onDismiss:{model.ui.managingRates=false}) { sheet in
                RateManagement(model:model,rates:sheet.rates,currency:plan.currency,models:sheet.models,
                    start:sheet.start,close:{priceSheet=nil})
                    .interactiveDismissDisabled()
            }
            .sheet(item:$billingReview,onDismiss:{model.ui.editingSpending=false}) {review in
                if !model.privacy {
                    BillingReview(review) {draft in
                        guard !model.privacy,SubscriptionBook(model.localPreferences).matches(review.cycle,primary:primary,plan:plan),
                              draft.save(model.localPreferences,replacing:review.original) else {return false}
                        rules=draft
                        return true
                    }.interactiveDismissDisabled()
                }
            }
            .sheet(item:$paymentCycle,onDismiss:{model.ui.editingSpending=false}) {cycle in
                if !model.privacy {
                    CyclePaymentSheet(model:model,subscriptions:subscriptions,primary:primary,plan:plan,cycle:cycle)
                }
            }
            .onDisappear {model.ui.managingRates=false;model.ui.editingSpending=false}
            .alert(item:$change){item in
                switch item {
                case .replace(let table,let original):
                    return Alert(title:Text(original.book==nil ? L("使用这份价表？","Use these rates?"):L("替换本机价表？","Replace local rates?")),
                        message:Text(L("\(table.rateCount) 项价格 · \(table.currency)\n适用于所有订阅。只保存模型、别名和费率。原文件和订阅记录不会改变。","\(AppLanguage.count(String(table.rateCount),"rate")) · \(table.currency)\nApplies to all subscriptions. Only models, aliases, and rates are saved. The original file and subscription records stay intact.")),
                        primaryButton:.default(Text(L("使用价表","Use Rates"))){update(table,replacing:original)},secondaryButton:.cancel())
                case .remove(let original):
                    return Alert(title:Text(L("移除本机价表？","Remove local rates?")),message:Text(L("所有订阅将停止估算 API 费用。原文件和用量历史会保留。","API estimates will stop for all subscriptions. The original file and usage history will be kept.")),
                        primaryButton:.destructive(Text(L("移除","Remove"))){update(nil,replacing:original)},secondaryButton:.cancel())
                }
            }
        }
    }

    private func calculate(_ key:Key,window:SubscriptionWindow) async {
        failure=false
        if loadedRevision != key.revision {
            let saved=LocalPricing.savedRates(in:model.localPreferences)
            let loaded=await Task.detached(priority:.userInitiated){SavedRates(saved)}.value
            guard !model.privacy,!Task.isCancelled,model.ui.pricingRevision==key.revision else {return}
            rates=loaded
            loadedRevision=key.revision
            notice=nil
        }
        let snapshot=model.snapshot,table=pricing
        let worker=Task.detached(priority:.userInitiated) {
            try SubscriptionBreakdown(snapshot:snapshot,window:window,members:key.members,net:key.net,pricing:table)
        }
        do {
            let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
            if !Task.isCancelled && !model.privacy {finished=Result(key:key,value:result)}
        } catch {if !Task.isCancelled {failure=true}}
    }
    private func update(_ table:LocalPricing?,replacing original:SavedRates) {
        guard !model.privacy else {return}
        if !model.savePricing(table,replacing:original) {
            notice=L("未能更新价表，请重新打开订阅分析并核对原价表。","Couldn’t update rates. Reopen Subscription Analysis to check the saved rates.")
        }
    }
    private func importTable(_ url:URL) {
        guard !model.privacy,!importing,let rates,!rates.needsRecovery else {return}
        let epoch=model.ui.privacyEpoch
        notice=nil;importing=true
        Task {
            defer {importing=false}
            do {
                let table=try await Task.detached(priority:.userInitiated){try LocalPricing.read(url)}.value
                guard !model.privacy,epoch==model.ui.privacyEpoch else {return}
                change = .replace(table,rates)
            } catch let error as LocalizedError {
                notice=error.errorDescription ?? L("无法读取价表，请选择不超过 2 MB 的 JSON 文件。","Choose a JSON price list up to 2 MB.")
            } catch {
                notice=L("请检查文件权限和内容，价表应为不超过 2 MB 的本机 JSON 文件。","Check the file and its permissions. Use a local JSON price list up to 2 MB.")
            }
        }
    }
    private func warning(_ i:Int,_ window:SubscriptionWindow)->String? {
        if model.paused.contains(clients[i]) {return L("已暂停读取","Tracking paused")}
        let snap=model.snapshot
        guard snap.readings.indices.contains(i) else {return L("未读取","Not read yet")}
        let source=snap.readings[i]
        if source.absent || source.paused || source.unavailable {return source.stateLabel}
        if model.sync.unverified.contains(clients[i]) {return L("历史待核对","History needs review")}
        let through=calendar.date(byAdding:.day,value:1,to:window.through) ?? window.cycle.upperBound
        let bounds=window.cycle.lowerBound..<through
        if model.sourceIncomplete(client:i,bounds:bounds) {return L("记录可能不完整","Records may be incomplete")}
        if model.rules.exclusions.contains(where:{ ($0.tool==nil || $0.tool==clients[i]) &&
            $0.coverageStart<bounds.upperBound && bounds.lowerBound<$0.end }) {return L("已排除部分时段","Some periods excluded")}
        return nil
    }
    private func metric(_ title:String,_ value:String,_ note:String)->some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(Color.previewDetail)
            ViewThatFits(in:.horizontal) {
                Text(value).font(.system(size:20,weight:.semibold)).fixedSize()
                Text(value).font(ToukenType.panelTitle).fixedSize(horizontal:false,vertical:true)
            }.help(value)
            Text(note).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                .fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).monospacedDigit()
            .accessibilityElement(children:.combine)
    }
    @ViewBuilder private func details(_ result:SubscriptionBreakdown,window:SubscriptionWindow,now:Date)->some View {
        let current=model.snapshot.captured<=now && calendar.isDate(model.snapshot.captured,inSameDayAs:now)
        let partial = !current || members.contains{warning($0,window) != nil} || (result.valuation?.unpriced ?? 0)>0
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(window.label).font(ToukenType.body.weight(.semibold)).monospacedDigit()
                Spacer()
                if let rules,let cycle=subscriptions.paymentCycle(primary:primary,window:window),!result.billing.isEmpty {
                    Button(L("核对计费…","Review Billing…")){
                        model.ui.editingSpending=true
                        billingReview=BillingReview.Context(cycle:cycle,groups:result.billing,currency:pricing?.currency,original:rules)
                    }.accessibilityIdentifier("subscription.billing")
                }
                if !current {
                    Button(L("更新用量","Refresh Usage")){model.recount()}.disabled(model.loading)
                } else {
                    Text(L("截至 ","As of ")+usageStamp(min(model.snapshot.captured,window.cycle.upperBound.addingTimeInterval(-1)),reference:now,includeDay:true))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            }
            VStack(spacing:10) {
              HStack(alignment:.top,spacing:12) {
                metric(L("手动记录的订阅费","Subscription fee entered manually"),plan.currency+" "+plan.localizedAmount,
                       plan.cadence == .monthly ? L("每月一次","Monthly"):L("每年一次","Yearly"))
                    .accessibilityIdentifier("subscription.fee")
                estimate(result,partial:partial)
                    .accessibilityIdentifier("subscription.estimate")
              }
              Text(L("订阅费和 API 费用估算均不计入实付。","Neither the subscription fee nor the API estimate counts as a payment."))
                  .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                  .frame(maxWidth:.infinity,alignment:.leading)
              Divider()
              HStack(alignment:.top,spacing:12) {
                metric(L("有记录的天数","Days active"),result.activeDays==0 ? "—":L("\(result.activeDays) / \(window.elapsedDays) 天","\(result.activeDays) of \(AppLanguage.count(String(window.elapsedDays),"day"))"),
                       members.count>1 ? L("同一天只计一次","Each day counts once"):L("按本机日历统计","Based on local dates"))
                metric(L("已记录用量","Recorded usage"),result.usage.displayWithUnit,model.ui.basis)
                    .help(result.usage.exact).accessibilityValue(result.usage.exact)
              }
              if let cycle=subscriptions.paymentCycle(primary:primary,window:window) {
                Divider()
                HStack(spacing:10) {
                    Text(L("周期实付","Paid this cycle")).foregroundStyle(Color.previewDetail)
                    if let book=model.spending.book {
                        let payment=book.payment(for:cycle)
                        if let payment {
                            Text(payment.displayAmount).fontWeight(.medium).monospacedDigit()
                            Text(payment.displayDay+L(" 付款"," payment")).foregroundStyle(Color.previewDetail).monospacedDigit()
                        } else {
                            Text(L("尚未关联","Not linked"))
                        }
                        Spacer()
                        Button(payment==nil ? L("关联付款…","Link Payment…"):L("查看付款…","View Payment…")){
                            model.ui.editingSpending=true;paymentCycle=cycle
                        }.paymentActionIdentifier("subscription.payment")
                    } else {
                        Text(L("无法读取付款记录","Can’t read payments"))
                        Spacer()
                    }
                }
              }
            }.preferencesGroup()
            VStack(spacing:10) {
                ForEach(result.tools,id:\.client) {t in
                    if t.client != primary {Divider()}
                    HStack(spacing:10) {
                        ToolMark(client:t.client,size:ToolSize.featured.rawValue)
                        Text(clients[t.client]).fontWeight(.medium)
                        if let text=warning(t.client,window) {Text(text).foregroundStyle(Color.previewDetail).font(ToukenType.detail)}
                        Spacer()
                        if t.usage.count>0 {
                            Text(L("\(t.days.count) 天",AppLanguage.count(String(t.days.count),"day"))).monospacedDigit().foregroundStyle(Color.previewDetail)
                            Text(t.usage.displayWithUnit).monospacedDigit().help(t.usage.exact).accessibilityLabel(t.usage.exact)
                            Button(L("查看用量","View Usage")){
                                plan.openCycle(t.client,model:model,now:Date(),previous:previous)
                            }.disabled(!current || model.paused.contains(clients[t.client]))
                                .accessibilityLabel(L("查看 "+clients[t.client]+" 的"+(previous ? "上期":"本期")+"用量","View "+clients[t.client]+" usage for "+(previous ? "the previous":"this")+" billing cycle"))
                        } else if warning(t.client,window)==nil {
                            Text(L("这段时间暂无记录","No records for this period")).foregroundStyle(Color.previewDetail)
                        }
                    }
                }
            }.preferencesGroup()
            pricingBlock(result,window:window)
            if let cycle=subscriptions.paymentCycle(primary:primary,window:window),!result.billing.isEmpty {
                if let rules {
                    Text(rules.summary(result.billing,cycle:cycle)).foregroundStyle(Color.previewDetail)
                } else {
                    Text(L("无法读取计费设置，原记录已保留。","Can’t read billing settings. Your records are intact.")).foregroundStyle(Color.previewDetail)
                }
            }
            if result.archived>0 {
                Text(L("\(result.archived) 条仅有归档时间，日期和订阅周期可能有偏差，未计入 API 费用估算。","Archive date only · \(AppLanguage.count(String(result.archived),"record")). The date or billing cycle may be off. API estimates exclude these records."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            if !current {
                Text(model.snapshot.captured>now
                     ? L("系统时间已回拨，仅统计到当前时间。","The clock moved back. Only usage up to now is included.")
                     : L("本机记录尚未更新到今天。","Local records aren’t up to date yet.")).foregroundStyle(Color.previewDetail)
            }
            if members.count>1 {
                Text(L("订阅费只列一次。如果多个工具记录了同一次调用，用量可能重复。","Each subscription is counted once. If several tools record the same call, usage may be counted twice."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    @ViewBuilder private func estimate(_ result:SubscriptionBreakdown,partial:Bool)->some View {
        let title=L("按单价估算的 API 费用","Estimated API cost at local rates")
        if let table=pricing,let value=result.valuation {
            let amount=value.priced>0 ? money(value.knownEquivalent,table.currency):"—"
            let note=(partial && value.priced>0 ? L("仅已知部分 · ","Partial · "):"")+result.coverage.label
            metric(title,amount,note)
        } else {
            metric(title,"—",L("暂无可用的本机价表","No local rates available"))
        }
    }
    private func money(_ value:Double,_ currency:String)->String {
        if value>0 && value<0.0001 {return currency+" <0.0001"}
        return currency+" "+value.formatted(.number.precision(.fractionLength(2...4)))
    }
    private func manage(_ result:SubscriptionBreakdown,_ window:SubscriptionWindow) {
        guard let rates,!rates.needsRecovery else {return}
        model.ui.managingRates=true
        priceSheet=PriceSheet(models:result.models,start:window.cycle.lowerBound,rates:rates)
    }
    @ViewBuilder private func pricingBlock(_ result:SubscriptionBreakdown,window:SubscriptionWindow)->some View {
        VStack(alignment:.leading,spacing:8) {
            Text(L("API 费用估算依据","How API cost is estimated")).font(ToukenType.panelTitle)
                .accessibilityAddTraits(.isHeader)
            Text(L("按本机价表和原始明细计算，始终包含缓存读取。估算不代表账单或实际节省。","Estimates use local rates and the original token breakdown, including cache reads. They don’t show actual charges or savings."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if let rates,rates.needsRecovery {
                RateRecoveryView(model:model)
            } else if let rates,let table=rates.book,let v=result.valuation {
                if v.unpriced>0 {
                    let reasons=[(v.missingModel,RankKind.unspecifiedLabel),(v.missingDetail,L("缺少用量明细","Missing usage details")),(v.missingRate,L("没有对应价格","No matching rate")),
                                 (v.missingTime,L("仅有归档时间","Archive time only")),(v.missingCall,L("为累计读数","Cumulative reading"))]
                        .filter{$0.0>0}.map{L("\($0.0) 条",AppLanguage.count("\($0.0)","record")+" · ")+$0.1}.joined(separator:L("，",", "))
                    if !reasons.isEmpty {Text(reasons).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
                }
                if table.currency != plan.currency {Text(L("价表与订阅币种不同，金额未换算。","Rates and subscription use different currencies. No conversion applied.")).foregroundStyle(Color.previewDetail)}
                HStack {
                    Text(L("\(table.rateCount) 项价格 · ","\(AppLanguage.count(String(table.rateCount),"rate")) · ")+table.currency).foregroundStyle(Color.previewDetail)
                    Spacer()
                    Button(L("管理单价…","Manage Rates…")){manage(result,window)}.disabled(importing)
                    Button(L("更换价表…","Change Rates…")){choosing=true}.disabled(importing)
                    Button(L("移除","Remove")){change = .remove(rates)}.accessibilityLabel(L("移除本机价表","Remove Local Rates"))
                }
            } else {
                HStack {
                    Text(L("按模型分别计算输入、输出和缓存费用。","Input, output, and cache costs are calculated separately for each model.")).foregroundStyle(Color.previewDetail)
                    Spacer()
                    Button(L("添加单价…","Add Rate…")){manage(result,window)}.disabled(importing)
                    Button(L("导入价表…","Import Rates…")){choosing=true}.disabled(importing)
                }
            }
            if let notice {Text(notice).foregroundStyle(Color.previewDetail)}
        }.preferencesGroup()
    }
}
