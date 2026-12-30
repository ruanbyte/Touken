import SwiftUI

// Ledger dates are civil dates, not UTC instants. Keep storage keys stable
// and only localize the strings that are actually shown in Settings.
private func paymentDate(_ day:String)->Date? {
    let parts=day.split(separator:"-").compactMap{Int($0)}
    guard parts.count==3 else {return nil}
    return calendar.date(from:DateComponents(year:parts[0],month:parts[1],day:parts[2]))
}

extension Payment {
    var displayDay:String {paymentDate(day).map{PreferenceLayout.date($0)} ?? day}
    var displayAmount:String {currency+" "+amount.replacingOccurrences(of:".",with:Locale.current.decimalSeparator ?? ".")}
}

extension PaymentCycle {
    var displayPeriod:String {
        guard let start=paymentDate(from),let end=paymentDate(until),
              let last=calendar.date(byAdding:.day,value:-1,to:end) else {return label}
        return PreferenceLayout.date(start)+" – "+PreferenceLayout.date(last)
    }
}

struct SpendingView:View {
    let model:Model,subscriptions:SubscriptionBook
    @State private var sheet:Editor?
    @State private var removing:Payment?
    private struct Prices {
        let source:RateModelSource,rates:SavedRates,models:[String]
    }
    @State private var prices:Prices?
    @State private var interrupted=false
    private var rates:SavedRates? {prices?.rates}
    private var table:LocalPricing? {rates?.book}
    private var loaded:Bool {prices?.source==RateModelSource(model)}
    private var priceError:Bool {rates?.needsRecovery==true}
    @State private var visible=30
    private enum Editor:Int,Identifiable {case budget,payment,prices;var id:Int {rawValue}}
    private var monitor:SpendMonitor {model.spending}
    private var currency:String {monitor.book?.limits?.currency ?? table?.currency ?? "USD"}
    private func show(_ editor:Editor) {
        if editor == .prices {
            guard !model.privacy,loaded else {return}
            interrupted=false
        }
        model.ui.editingSpending=true;sheet=editor
    }

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                Button {model.ui.showingSpending=false} label:{
                    Image(systemName:"chevron.left").frame(width:18,height:20)
                }.buttonStyle(.glass).accessibilityLabel(model.ui.reviewingSubscription == nil ? L("返回订阅列表","Back to Subscriptions"):L("返回订阅分析","Back to Subscription Analysis"))
                Text(L("支出与预算","Spending & Budgets")).font(.system(size:20,weight:.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if monitor.book != nil && !priceError {
                    Button(table==nil ? L("添加单价…","Add Rate…"):L("管理单价…","Manage Rates…")){show(.prices)}
                        .accessibilityIdentifier("spending.rates")
                        .disabled(!loaded)
                        .help(L("按模型单价估算 API 费用，不影响实际付款。","Estimate API costs from model rates without affecting actual payments."))
                }
                if monitor.book != nil {
                    Button(monitor.book?.limits==nil ? L("设置预算","Set Budget"):L("修改预算","Edit Budget")){show(.budget)}
                        .accessibilityIdentifier("spending.limits")
                    Button(L("记一笔","Add Payment")){show(.payment)}.buttonStyle(PreviewAction(primary:true))
                        .accessibilityIdentifier("spending.payment")
                }
            }.buttonStyle(PreviewAction())
            if interrupted {note(RateManagement.interruption)}
            if priceError {RateRecoveryView(model:model)}
            if let book=monitor.book {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        if let limits=book.limits {
                            budget(limits)
                        } else {
                            Text(L("可按实际付款或 API 价表设置日、周、月预算。达到预算时提醒，不会限制工具使用。","Set daily, weekly, and monthly budgets using payments or API estimates. You’ll get an alert at the limit. Your tools will keep working."))
                                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
                        }
                        note(L("预算和订阅分析只使用自定义单价。用量页的参考价格和显示币种可在「订阅 → API 等值费用」中设置。","Budgets and subscription reports use custom rates only. To change reference prices or the display currency for usage, open Subscriptions → API Estimates."))
                        if let notice=monitor.notice {Text(notice).foregroundStyle(Color.previewDetail)}
                        payments(book)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.preferenceScrolling()
            } else {
                Text(monitor.error ?? L("无法读取预算。","Can’t read the budget.")).foregroundStyle(Color.previewDetail)
                Spacer()
            }
        }
        .task(id:model.ui.pricingRevision) {
            monitor.refresh(model,now:Date())
        }
        .task(id:RateModelSource(model)) {
            let key=RateModelSource(model)
            let data=LocalPricing.savedRates(in:model.localPreferences)
            let snapshot=model.snapshot
            let value=await Task.detached(priority:.utility) {
                let rates=SavedRates(data)
                let names=Set(snapshot.slice(0,31).compactMap{LocalPricing.canonicalModel($0.model,in:rates.book)})
                return Prices(source:key,rates:rates,models:names.sorted())
            }.value
            guard !Task.isCancelled,!model.privacy,key==RateModelSource(model) else {return}
            prices=value
        }
        .sheet(item:$sheet,onDismiss:{model.ui.editingSpending=false}) {editor in
            if !model.privacy,let book=monitor.book {
                switch editor {
                case .budget:
                    BudgetEditor(limits:book.limits,currency:currency,priceCurrency:table?.currency) {limits in
                        var updated=book;updated.limits=limits
                        return monitor.save(updated,model:model)
                    }
                case .payment:
                    PaymentEditor(subscriptions:subscriptions,currency:currency,existing:book.payments) {p,confirmed in
                        var updated=book
                        guard updated.add(p,now:Date(),confirmedRepeat:confirmed) else {
                            return book.payments.count>=SpendingBook.capacity ? L("记录已满。请先清理不需要的付款记录。","You’ve reached the payment limit. Remove any entries you no longer need."):L("已有相同的付款记录。请核对日期、工具和金额。","A matching payment already exists. Check the date, tool, and amount.")
                        }
                        return monitor.save(updated,model:model) ? nil:monitor.notice ?? L("未能保存。","Couldn’t save.")
                    }
                case .prices:
                    if let prices {
                        RateManagement(model:model,rates:prices.rates,currency:currency,models:prices.models,
                                       start:SpendWindow.windows(Date()).last?.bounds.lowerBound ?? Date(),
                                       source:prices.source,invalidated:{interrupted=true},
                                       close:{sheet=nil}).interactiveDismissDisabled()
                    }
                }
            }
        }
        .alert(item:$removing) {payment in
            Alert(title:Text(L("移除这笔付款？","Remove this payment?")),
                  message:Text(payment.displayDay+" · "+payment.label+" · "+payment.displayAmount +
                               (payment.cycle==nil ? L("。只改本机记录。",". Only the local record will change."):L("。同时解除与订阅周期的关联。",". This will also unlink the payment from its billing cycle."))),
                  primaryButton:.destructive(Text(L("移除","Remove"))){
                    guard var next=monitor.book else {return}
                    next.remove(payment.id);_=monitor.save(next,model:model)
                  },secondaryButton:.cancel())
        }
        .onDisappear {model.ui.editingSpending=false}
    }

    @ViewBuilder private func budget(_ limits:SpendingLimits)->some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(L("预算 · ","Budget · ")+limits.basis.title+" · "+limits.currency)
                    .font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            if let report=monitor.report {
                VStack(spacing:0) {
                    ForEach(report.rows,id:\.window.unit) {row in
                        if row.window.unit != report.rows.first?.window.unit {Divider()}
                        meter(row)
                    }
                }.preferencesGroup()
                if limits.basis == .equivalent {
                    note(L("按本机价表估算 API 费用，不计入实付。","Estimated API costs use local rates and do not count as payments."))
                    if table==nil && loaded && !priceError {note(L("添加自定义单价后即可计算 API 预算。","Add custom rates to track your API budget."))}
                    else if let table,table.currency != limits.currency {note(L("价表使用 ","Your rates use ")+table.currency+L("。预算不自动换汇，请修改预算币种。",". Change the budget currency to match. Budgets don’t convert currencies."))}
                    else if report.rows.contains(where:{!$0.complete}) {
                        note(L("仅计入可核实的估算金额。缺少单价、调用明细或每日记录时，无法预测该时段支出。","Only verified estimates count. Forecasts require prices, call details, and daily records."))
                    } else {note(L("预测参考已结束的完整日期，至少需要两天。","Based on local usage. Forecasts need at least two full days of data."))}
                } else {
                    note(L("按付款日期统计同币种记录。订阅费和 API 费用估算均不自动记入。未记账的时段显示未知。","Counts payments in the same currency by payment date. Subscription fees and API estimates aren’t added automatically. Periods with no payments recorded show as unknown."))
                }
            } else {ProgressView().controlSize(.small)}
        }
    }
    private func note(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }
    private func meter(_ row:SpendRow)->some View {
        let value = !row.complete && row.known==0 ? "—":(row.complete ? "":"≥ ")+spendAmount(row.known)
        let ratio=row.limit>0 ? min(1,row.known/row.limit):row.known>0 ? 1.0:0.0
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(row.window.unit.title).fontWeight(.medium).fixedSize()
                Text(value+" / "+spendAmount(row.limit)).monospacedDigit()
                Spacer()
                Text(row.message).foregroundStyle(row.state == .over || row.state == .forecast ? Color.adaptive(0xa23e00,0xffaf61):Color.previewDetail)
            }.monospacedDigit().fixedSize(horizontal:false,vertical:true)
            Text(row.coverage.description).font(ToukenType.unit).foregroundStyle(Color.previewDetail)
                .accessibilityIdentifier("budget.coverage."+row.window.unit.rawValue)
            if row.complete || row.known>0 {
                ProgressView(value:ratio).progressViewStyle(.linear)
                    .tint(row.state == .over ? Color.orange:model.ui.chartTint)
                    .accessibilityHidden(true)
            }
        }.padding(.vertical,11).padding(.horizontal,14).accessibilityElement(children:.combine)
    }
    private func payments(_ book:SpendingBook)->some View {
        let month=SpendWindow.windows(Date()).last
        let recent=book.payments.filter{$0.day >= (month?.start ?? "") && $0.day <= (month?.today ?? "")}
        let totals=Dictionary(grouping:recent,by:\.currency).mapValues {group in
            group.reduce(Decimal.zero){$0+(Decimal(string:$1.amount,locale:Locale(identifier:"en_US_POSIX")) ?? 0)}
        }
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(L("实际付款记录","Payments")).font(ToukenType.panelTitle).fixedSize().accessibilityAddTraits(.isHeader)
                Spacer()
                if !totals.isEmpty {
                    Text(L("本月 ","This month · ")+totals.keys.sorted().map{$0+" "+(totals[$0] ?? 0).formatted()}.joined(separator:" · "))
                        .foregroundStyle(Color.previewDetail).monospacedDigit().fixedSize(horizontal:false,vertical:true)
                }
            }
            if book.payments.isEmpty {
                VStack(spacing:8) {
                    Image(systemName:"receipt").font(.system(size:28)).accessibilityHidden(true)
                    Text(L("还没有付款记录","No payments yet")).fontWeight(.medium)
                    note(L("收到订阅或按量计费的账单后，点「记一笔」填写实际金额。","When you get a subscription or usage bill, choose Add Payment and enter the amount you paid."))
                }.padding(.vertical,22).frame(maxWidth:.infinity).preferencesGroup()
            } else {
                LazyVStack(spacing:0) {
                    ForEach(book.payments.prefix(visible)) {p in
                        if p.id != book.payments.first?.id {Divider()}
                        HStack(spacing:14) {
                            Text(p.displayDay).monospacedDigit().foregroundStyle(Color.previewDetail)
                            VStack(alignment:.leading,spacing:3) {
                                Text(p.label)
                                if let cycle=p.cycle {
                                    Text(cycle.owner+" · "+cycle.displayPeriod).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                                        .fixedSize(horizontal:false,vertical:true)
                                }
                            }
                            Spacer()
                            if p.cycle != nil {
                                Button(L("解除关联","Unlink")){
                                    guard var next=monitor.book,next.unlink(p) else {return}
                                    _=monitor.save(next,model:model)
                                }.help(L("保留付款，取消与订阅周期的关联","Keep the payment and unlink it from this cycle"))
                            }
                            Text(p.displayAmount).monospacedDigit()
                            Button {removing=p} label:{Image(systemName:"trash")}
                                .buttonStyle(.borderless).accessibilityLabel(L("移除 ","Remove ")+p.displayDay+" "+p.label+L(" 的付款"," payment"))
                        }.padding(.horizontal,14).padding(.vertical,11)
                    }
                    if visible<book.payments.count {Button(L("显示更多","Show More")){visible+=30}.padding(9)}
                }.preferencesGroup()
            }
        }
    }
}

private struct BudgetEditor:View {
    @Environment(\.dismiss) private var dismiss
    let limits:SpendingLimits?,priceCurrency:String?,save:(SpendingLimits?)->Bool
    @State private var basis:SpendBasis
    @State private var currency:String
    @State private var day=""
    @State private var week=""
    @State private var month=""
    @State private var notify=false
    @State private var warning:String?
    @State private var working=false
    @State private var clearing=false

    init(limits:SpendingLimits?,currency:String,priceCurrency:String?,save:@escaping (SpendingLimits?)->Bool) {
        self.limits=limits;self.priceCurrency=priceCurrency;self.save=save
        _basis=State(initialValue:limits?.basis ?? .paid)
        _currency=State(initialValue:currency)
        _notify=State(initialValue:limits?.notify ?? false)
        func field(_ value:String?)->String {(value ?? "").replacingOccurrences(of:".",with:Locale.current.decimalSeparator ?? ".")}
        _day=State(initialValue:field(limits?.day))
        _week=State(initialValue:field(limits?.week))
        _month=State(initialValue:field(limits?.month))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L("个人预算","Personal Budget")).font(.system(size:20,weight:.bold))
            HStack(spacing:18) {
                Picker(L("统计依据","Based on"),selection:$basis){
                    Text(L("实际付款","Actual payments")).tag(SpendBasis.paid)
                    Text(SpendBasis.equivalent.title).tag(SpendBasis.equivalent)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                moneyPicker($currency)
            }
            HStack(spacing:14) {
                amountField(L("每天","Daily"),$day)
                amountField(L("每周","Weekly"),$week)
                amountField(L("每月","Monthly"),$month)
            }
            Text(L("留空表示不限，填 0 则有支出才提醒。每周从周一开始，每月从 1 日开始。","Leave blank for no limit. Enter 0 for alerts on any spending. Weeks start on Monday and months on the 1st."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            Toggle(L("达到预算时发送系统通知","Notify me when I reach my budget"),isOn:$notify)
            Text(basis == .paid ? L("只统计已记入的同币种付款。每个周期最多提醒一次。","Counts recorded payments in this currency only. One alert per period."):L("按本机价表估算，不代表实际扣款。每个周期最多提醒一次。","Estimates use local rates. Actual charges may differ. One alert per period."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            if let warning {Text(warning).foregroundStyle(Color.previewDetail)}
            HStack {
                if limits != nil {Button(L("移除预算","Remove Budget"),role:.destructive){clearing=true}}
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("保存","Save")){submit()}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }.buttonStyle(PreviewAction())
        }.padding(22).frame(width:510).disabled(working)
        .alert(L("移除个人预算？","Remove your budget?"),isPresented:$clearing) {
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("移除","Remove"),role:.destructive){finish(nil)}
        } message:{Text(L("停止预算提醒，保留付款记录和模型单价。","Budget alerts will stop. Your payments and model rates will be kept."))}
    }
    private func amountField(_ label:String,_ field:Binding<String>)->some View {
        VStack(alignment:.leading,spacing:6){
            Text(label)
            TextField(label,text:field,prompt:Text(L("不限","No limit"))).labelsHidden()
        }
    }
    private func submit() {
        let values=[day,week,month].map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}
        guard values.contains(where:{!$0.isEmpty}) else {warning=L("请至少设置一项预算。","Set at least one budget.");return}
        guard values.allSatisfy({$0.isEmpty || ManualSubscription.price($0) != nil}) else {
            warning=L("请填写非负金额，最多 4 位小数，不带千位分隔符。","Enter zero or more with up to four decimal places. Omit thousands separators.");return
        }
        if basis == .equivalent,let priceCurrency,priceCurrency != currency {
            warning=L("本机价表使用 ","Local rates use ")+priceCurrency+L("，请选择相同币种。",". Choose the same currency.");return
        }
        let next=SpendingLimits(basis:basis,currency:currency,day:ManualSubscription.price(day),
            week:ManualSubscription.price(week),month:ManualSubscription.price(month),notify:notify)
        if !notify {finish(next);return}
        working=true
        Task {
            defer {working=false}
            if await SpendMonitor.requestNotifications() {finish(next)}
            else {notify=false;warning=L("未获通知权限。可直接保存预算，或在系统设置中允许通知。","Notifications are off. Save the budget anyway or allow alerts in System Settings.")}
        }
    }
    private func finish(_ next:SpendingLimits?) {
        if save(next) {dismiss()} else {warning=L("未能保存预算，请重新打开应用核对。","Couldn’t save the budget. Reopen Touken to check.")}
    }
}

private func moneyPicker(_ binding:Binding<String>)->some View {
    Picker(L("币种","Currency"),selection:binding) {
        ForEach(ManualSubscription.currencies,id:\.self){Text($0).tag($0)}
    }.fixedSize()
}

struct PaymentEditor:View {
    let cycle:PaymentCycle?
    @Environment(\.dismiss) private var dismiss
    let subscriptions:SubscriptionBook,existing:[Payment],save:(Payment,Bool)->String?
    @State private var currency:String
    @State private var tool=""
    @State private var day=Date()
    @State private var amount=""
    @State private var warning:String?
    @State private var possibleRepeat:Payment?
    init(subscriptions:SubscriptionBook,currency:String,existing:[Payment],cycle:PaymentCycle?=nil,save:@escaping (Payment,Bool)->String?) {
        self.subscriptions=subscriptions;self.existing=existing;self.save=save;_currency=State(initialValue:currency)
        self.cycle=cycle;_tool=State(initialValue:cycle?.owner ?? "")
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(cycle==nil ? L("记录付款","Record Payment"):L("记录并关联付款","Record and Link Payment")).font(.system(size:20,weight:.bold))
            if let cycle {Text(cycle.owner+" · "+cycle.displayPeriod).foregroundStyle(Color.previewDetail)}
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:14) {
                GridRow {
                    Text(L("付款日期","Payment date"))
                    DatePicker(L("付款日期","Payment date"),selection:$day,in:...Date(),displayedComponents:.date)
                        .labelsHidden().environment(\.calendar,calendar).environment(\.locale,AppLanguage.locale)
                }
                GridRow {
                    Text(L("付款项目","Paid for"))
                    if let cycle {Text(cycle.owner)} else {
                        Picker(L("付款项目","Paid for"),selection:$tool) {
                            Text(L("其他付款","Other payments")).tag("")
                            ForEach(clients.indices.filter{(subscriptions.owner(of:$0) ?? $0)==$0},id:\.self){i in
                                Text(clients[i]+((subscriptions[i]?.sharedTools?.isEmpty==false) ? L(" · 共用订阅"," · Shared plan"):"")).tag(clients[i])
                            }
                        }.labelsHidden()
                    }
                }
                GridRow {
                    Text(L("实付金额","Amount paid"))
                    HStack {
                        TextField(L("实付金额","Amount paid"),text:$amount,prompt:Text(L("按账单填写","Enter the amount on your bill"))).labelsHidden()
                        moneyPicker($currency)
                    }
                }
            }
            if let index=clients.firstIndex(of:tool),let plan=subscriptions[index] {
                Button(L("使用订阅标价 ","Use list price: ")+plan.currency+" "+plan.localizedAmount){amount=plan.localizedAmount;currency=plan.currency}
                    .paymentActionIdentifier("payment.useFee")
            }
            if let warning {Text(warning).foregroundStyle(Color.previewDetail)}
            HStack {
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(cycle==nil ? L("保存","Save"):L("记录并关联","Record and Link")){
                    guard let value=ManualSubscription.price(amount),value != "0" else {warning=L("请输入大于 0 的金额，最多 4 位小数。","Enter an amount above zero with up to four decimal places.");return}
                    let payment=Payment(day:SpendWindow.label(day),currency:currency,amount:value,tool:tool)
                    if existing.contains(where:{$0.mayRepeat(payment,relatedToPlan:cycle != nil)}) {possibleRepeat=payment}
                    else {finish(payment,confirmed:false)}
                }.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true)).paymentActionIdentifier("payment.save")
            }.buttonStyle(PreviewAction())
        }.padding(22).frame(width:460)
        .alert(item:$possibleRepeat){payment in
            Alert(title:Text(L("同一天已记录相同金额","A payment for the same amount is already recorded on this date")),
                  message:Text(payment.displayDay+" · "+payment.label+" · "+payment.displayAmount+L("。如果是另一笔付款，可以继续记录。",". Continue if this is a separate payment.")),
                  primaryButton:.default(Text(L("再记一笔","Record Another Payment"))){finish(payment,confirmed:true)},secondaryButton:.cancel())
        }
    }
    private func finish(_ p:Payment,confirmed:Bool) {
        warning=save(p,confirmed)
        if warning==nil {dismiss()}
    }
}
