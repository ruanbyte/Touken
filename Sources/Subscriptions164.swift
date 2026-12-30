import SwiftUI

// Civil components preserve the chosen renewal day across time zones.
// Reconstruct every boundary from the original day, never the clipped day.
struct ManualSubscription:Codable,Equatable {
    enum Cadence:String,Codable {case monthly,annual}
    let amount:String, currency:String, cadence:Cadence
    let year:Int, month:Int, day:Int
    // The existing tool remains the only owner of a fee. Older records have
    // no additional tools. Never infer a group from price, dates or account.
    var sharedTools:[String]?
    func members(primary:Int)->[Int] {
        [primary]+clients.indices.filter{ $0 != primary && sharedTools?.contains(clients[$0])==true }
    }
    static let currencies:[String] = {
        let common=["USD","CNY","SGD","HKD","EUR","GBP","JPY","TWD","AUD","CAD","KRW"]
        return common+Locale.commonISOCurrencyCodes.filter{!common.contains($0)}.sorted()
    }()
    static func price(_ text:String,locale:Locale = .current)->String? {
        let value=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.range(of:#"^[0-9]{1,10}(?:[.,][0-9]{1,4})?$"#,options:.regularExpression) != nil else {return nil}
        // A pasted thousands separator must not silently divide the price by 1,000.
        let comma=locale.decimalSeparator==","
        guard !value.contains(comma ? ".":",") else {return nil}
        let decimal=value.replacingOccurrences(of:",",with:".")
        guard let number=Decimal(string:decimal,locale:Locale(identifier:"en_US_POSIX")),number>=0 else {return nil}
        return NSDecimalNumber(decimal:number).stringValue
    }
    init?(price:String,currency:String,cadence:Cadence,renewal:Date) {
        guard let amount=Self.price(price),Self.currencies.contains(currency) else {return nil}
        self.amount=amount;self.currency=currency;self.cadence=cadence
        let c=calendar.dateComponents([.year,.month,.day],from:renewal)
        guard let y=c.year, let m=c.month, let d=c.day, (1...9999).contains(y) else {return nil}
        year=y;month=m;day=d
    }
    var anchor:Date? {
        let c=calendar
        let parts=DateComponents(year:year,month:month,day:day)
        guard (1...9999).contains(year),(1...12).contains(month),(1...31).contains(day),
              let date=c.date(from:parts),c.dateComponents([.year,.month,.day],from:date)==parts else {return nil}
        return date
    }
    var valid:Bool {anchor != nil && Self.price(amount,locale:Locale(identifier:"en_US_POSIX"))==amount && Self.currencies.contains(currency)}
    // The on-disk representation is always POSIX, including after a locale switch.
    var localizedAmount:String {Locale.current.decimalSeparator=="," ? amount.replacingOccurrences(of:".",with:",") : amount}
    var priceLabel:String {currency+" "+localizedAmount+(cadence == .monthly ? L(" / 月"," / month"):L(" / 年"," / year"))}

    var schedule:RenewalSchedule { RenewalSchedule(month:month,day:day,monthly:cadence == .monthly) }
    func cycle(on now:Date)->Range<Date>? {schedule.cycle(on:now)}
    @discardableResult @MainActor func openCurrent(_ client:Int,model:Model,now:Date)->Bool {
        openCycle(client,model:model,now:now,previous:false)
    }
    @discardableResult @MainActor func openCycle(_ client:Int,model:Model,now:Date,previous:Bool)->Bool {
        guard clients.indices.contains(client),!model.privacy,let window=SubscriptionWindow(plan:self,now:now,previous:previous),
              model.snapshot.captured<=now,calendar.isDate(now,inSameDayAs:model.snapshot.captured) else {return false}
        if model.ui.report != nil {model.returnFromReport()}
        guard model.showSubscription(schedule,client:client,on:window.cycle.lowerBound) else {return false}
        model.ui.pendingReturn=nil;model.search="";model.detailID=nil
        model.ui.scroll=0;model.ui.searchFocused=false
        model.ui.filter=SelectionScope(client:client)
        model.ui.page = .overview
        model.settings=false
        return true
    }
}

struct SubscriptionBook {
    static let key="localSubscriptions164"
    private let prefs:UserDefaults?
    // Compare the untouched bytes, not the working copy with duplicate
    // memberships removed. Unknown tools may belong to a later app version.
    private var original:[String:Data]?
    var needsRecovery:Bool {original==nil}
    private static func stored(in preferences:UserDefaults?)->[String:Data]? {
        guard let value=preferences?.object(forKey:key) else {return [:]}
        return value as? [String:Data]
    }
    private var records:[String:Data]
    private var plans=[Int:ManualSubscription]()
    // Keep the editable terms independent of the identity of a saved plan.
    // The flat encoding stays readable by older builds. A pre-ID plan keeps
    // its legacy owner key across edits. Recreating a plan always gives it
    // a fresh ID, even with identical dates, price and shared tools.
    private struct Identity:Codable {let billingID:UUID?}
    private struct Stored:Encodable {
        let terms:ManualSubscription
        let identity:Identity
        func encode(to encoder:Encoder) throws {
            try terms.encode(to:encoder)
            try identity.encode(to:encoder)
        }
    }
    private var identities=[Int:Identity]()
    func paymentCycle(primary:Int,window:SubscriptionWindow)->PaymentCycle? {
        guard let identity=identities[primary],plans[primary] != nil else {return nil}
        return PaymentCycle(owner:clients[primary],billingID:identity.billingID,range:window.cycle)
    }
    func matches(_ cycle:PaymentCycle,primary:Int,plan:ManualSubscription)->Bool {
        guard let identity=identities[primary],self[primary]==plan else {return false}
        return cycle.owner==clients[primary] && identity.billingID==cycle.billingID
    }
    private(set) var conflicts=[String]()
    init(_ preferences:UserDefaults?) {
        prefs=preferences
        original=Self.stored(in:preferences)
        records=original ?? preferences?.dictionary(forKey:Self.key)?.compactMapValues{$0 as? Data} ?? [:]
        var claims=[String:Int]()
        for i in clients.indices {
            guard let data=records[clients[i]] else {continue}
            guard let plan=try? JSONDecoder().decode(ManualSubscription.self,from:data),
                  plan.valid,let identity=try? JSONDecoder().decode(Identity.self,from:data) else {original=nil;continue}
            identities[i]=identity
            plans[i]=plan
            for name in plan.sharedTools ?? [] {claims[name,default:0]+=1}
        }
        // An older release may have saved a new individual plan after a
        // rollback. Keep it, skip ambiguous links and never rewrite on read.
        for (i,var plan) in plans {
            guard let shared=plan.sharedTools else {continue}
            let safe=shared.filter {name in
                guard clients.contains(name),records[name]==nil,claims[name]==1 else {
                    if clients.contains(name),!conflicts.contains(name) {conflicts.append(name)}
                    return false
                }
                return true
            }
            if safe != shared {
                plan.sharedTools=safe.isEmpty ? nil:safe
                plans[i]=plan
                if let identity=identities[i],let data=try? JSONEncoder().encode(Stored(terms:plan,identity:identity)) {
                    records[clients[i]]=data
                }
            }
        }
    }
    subscript(_ tool:Int)->ManualSubscription? {plans[tool]}
    func owner(of tool:Int)->Int? {
        guard clients.indices.contains(tool) else {return nil}
        if records[clients[tool]] != nil {return tool}
        return clients.indices.first{self[$0]?.sharedTools?.contains(clients[tool])==true}
    }
    func choices(for tool:Int)->[Int] {
        clients.indices.filter {i in
            guard i != tool else {return false}
            let owner=owner(of:i)
            return owner==nil || owner==tool
        }
    }
    @discardableResult mutating func set(_ entry:ManualSubscription?,for tool:Int)->Bool {
        guard clients.indices.contains(tool),let prefs,let original,Self.stored(in:prefs)==original else {return false}
        let name=clients[tool]
        var next=records
        var nextIdentity:Identity?
        if let entry {
            let identity=identities[tool] ?? Identity(billingID:UUID())
            let shared=entry.sharedTools ?? []
            let available=Set(choices(for:tool).map{clients[$0]})
            guard owner(of:tool).map({$0==tool}) ?? true,Set(shared).count==shared.count,
                  Set(shared).isSubset(of:available),entry.valid,
                  let data=try? JSONEncoder().encode(Stored(terms:entry,identity:identity)) else {return false}
            next[name]=data
            nextIdentity=identity
        } else {next[name]=nil}
        if next.isEmpty {prefs.removeObject(forKey:Self.key)}
        else {prefs.set(next,forKey:Self.key)}
        guard Self.stored(in:prefs)==next else {return false}
        self.original=next
        records=next
        identities[tool]=nextIdentity
        plans[tool]=entry
        conflicts=[]
        return true
    }
}

struct SpendingButton:View {
    let model:Model
    var body:some View {
        Button {model.ui.showingSpending=true} label:{
            let warning = !model.privacy && model.spending.report?.rows.contains{$0.state == .over || $0.state == .reached || $0.state == .forecast} == true
            Label(L("支出与预算","Spending & Budgets"),systemImage:warning ? "exclamationmark.circle":"creditcard")
        }.fixedSize().accessibilityIdentifier("subscription.spending")
            .disabled(model.settingsLocked || model.privacy)
    }
}

struct SubscriptionPreferences:View {
    let model:Model
    @State private var book:SubscriptionBook
    @Binding var editing:Int?
    @State private var removing:Int?
    @State private var saveFailed=false
    @State private var previousCycle=false
    @State private var estimates=false
    private var reviewing:Int? {
        get {model.ui.reviewingSubscription}
        nonmutating set {model.ui.reviewingSubscription=newValue}
    }
    init(model:Model,editing:Binding<Int?>) {
        self.model=model
        _editing=editing
        _book=State(initialValue:SubscriptionBook(model.localPreferences))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if model.privacy {
                HStack {
                    Text(L("订阅","Subscriptions")).font(.system(size:20,weight:.bold)).frame(height:30).accessibilityAddTraits(.isHeader)
                    Spacer()
                    SpendingButton(model:model)
                }
                ContentUnavailableView(L("订阅信息已隐藏","Subscription details hidden"),systemImage:"eye.slash",
                    description:Text(L("预算提醒已暂停。在「工具与账户」中关闭「隐藏项目名」或按 ⇧⌘P，即可查看订阅并恢复预算提醒。","Budget alerts are paused. Turn off Hide project names in Tools & Accounts or press ⇧⌘P to see subscriptions and resume budget alerts.")))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if let tool=editing {
                SubscriptionEditor(tool:tool,plan:book[tool],choices:book.choices(for:tool)) {entry in
                    let followed=model.ui.subscription?.client
                    if let entry {
                        guard book.set(entry,for:tool) else {saveFailed=true;return}
                        if let client=followed,book.owner(of:client)==tool {
                            _=model.showSubscription(entry.schedule,client:client,on:model.snapshot.captured)
                        } else if let client=followed,book.owner(of:client)==nil {
                            model.stopFollowingSubscription()
                        }
                    }
                    editing=nil
                }.id(tool)
            } else if model.ui.showingSpending {
                SpendingView(model:model,subscriptions:book)
            } else if let tool=reviewing,let plan=book[tool] {
                SubscriptionReview(model:model,plan:plan,primary:tool,subscriptions:book,previous:$previousCycle) {reviewing=nil}
            } else {
                let saved=clients.indices.filter{book[$0] != nil}
                HStack {
                    Text(L("订阅","Subscriptions")).font(.system(size:20,weight:.bold)).frame(height:30).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(L("API 等值费用…","API Estimates…")) {
                        model.ui.managingRates=true
                        estimates=true
                    }.fixedSize().disabled(model.settingsLocked)
                        .accessibilityIdentifier("subscription.estimates")
                    SpendingButton(model:model)
                    if !saved.isEmpty && clients.indices.contains(where:{book.owner(of:$0)==nil}) {addMenu}
                }
                Text(saved.isEmpty
                     ? L("订阅费由你手动记录。实际付款和预算可在「支出与预算」单独管理。","Enter subscription fees manually. Manage payments separately in Spending & Budgets.")
                     : L("订阅费由你手动记录。点按「分析」可按单价估算本期 API 费用。两者均不计入实付。","Enter subscription fees manually. Choose Analyze to estimate API costs at local rates. Neither counts as a payment."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                if book.needsRecovery {
                    Label(L("部分订阅记录无法读取。原数据已保留，暂时无法编辑。","Some subscriptions couldn’t be read. Your data is intact. Editing is unavailable."),systemImage:"exclamationmark.triangle")
                        .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                }
                if saved.isEmpty {
                    VStack(spacing:10) {
                        Image(systemName:"calendar.badge.clock").font(.system(size:36)).foregroundStyle(Color.previewDetail)
                            .accessibilityHidden(true).padding(.bottom,5)
                        Text(L("按订阅周期查看用量","Track usage by billing cycle")).font(ToukenType.section)
                        Text(L("填入价格和续费日，查看使用天数和用量。共用一份订阅的工具可以一起统计。","Enter your price and renewal date to see active days and usage. Group tools that share a plan."))
                            .foregroundStyle(Color.previewDetail).multilineTextAlignment(.center)
                        addMenu.controlSize(.large).padding(.top,8)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    if !book.conflicts.isEmpty {
                        Text(book.conflicts.sorted().joined(separator:L("、",", "))+L(" 的归属有冲突，已暂时排除重复关联。请在编辑中核对。"," is linked more than once. Duplicate links are excluded until you review them."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                    TimelineView(.periodic(from:.now,by:60)) {_ in
                        let now=Date()
                        ScrollView {
                            VStack(spacing:0) {
                                ForEach(saved,id:\.self) {i in
                                    if i != saved.first {Divider()}
                                    if let entry=book[i] {toolRow(i,entry:entry,now:now)}
                                }
                            }.preferencesGroup()
                        }.preferenceScrolling()
                    }
                }
            }
            if editing==nil || model.privacy {
                HStack {
                    if !model.privacy {
                        Text(L("仅在这台 Mac 上保存，不会扣款或更改实际订阅。","Saved on this Mac only. No charges or changes to your subscription."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                    Spacer()
                    Button(L("完成","Done")){model.settings=false}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
                }
            }
        }.padding(22)
        .onDisappear {reviewing=nil;model.ui.showingSpending=false}
        .onChange(of:model.privacy) {editing=nil;removing=nil;saveFailed=false;reviewing=nil;estimates=false;model.ui.showingSpending=false}
        .sheet(isPresented:$estimates,onDismiss:{model.ui.managingRates=false}) {
            if !model.privacy {
                PriceSettings(model:model,close:{estimates=false})
            }
        }
        .alert(L("移除订阅记录？","Remove subscription record?"),isPresented:Binding(get:{removing != nil && !model.privacy},set:{if !$0 {removing=nil}}),presenting:removing) {i in
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("移除","Remove"),role:.destructive){
                let followed=model.ui.subscription.map{book.owner(of:$0.client)==i} ?? false
                guard book.set(nil,for:i) else {saveFailed=true;return}
                if followed {model.stopFollowingSubscription()}
            }
        } message:{i in
            let names=(book[i]?.members(primary:i) ?? [i]).map{clients[$0]}.joined(separator:L("、",", "))
            Text(L("将移除 ","Remove the local subscription for ")+names+L(" 的这份本机订阅记录。用量历史会保留，实际订阅不会取消。","? Usage history will be kept and your plan will stay active."))
        }
        .alert(L("未能保存订阅记录","Couldn’t save the subscription"),isPresented:$saveFailed) {
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("重新载入","Reload")) {editing=nil;book=SubscriptionBook(model.localPreferences)}
        } message:{
            Text(L("本机记录可能已更改。重新载入会放弃未保存的编辑。","Local records may have changed. Reloading discards unsaved edits."))
        }
    }
    private var addMenu:some View {
        Menu(L("添加订阅记录","Add Subscription")) {
            ForEach(clients.indices.filter{book.owner(of:$0)==nil},id:\.self) {i in
                Button(clients[i]){editing=i}
            }
        }.fixedSize().disabled(book.needsRecovery).help(L("选择要记录订阅的工具","Choose a tool to track"))
    }
    private func toolRow(_ i:Int,entry:ManualSubscription,now:Date)->some View {
        HStack(spacing:10) {
            ToolMark(client:i,size:ToolSize.featured.rawValue)
            VStack(alignment:.leading,spacing:3) {
                Text(clients[i]).fontWeight(.semibold)
                if let n=entry.sharedTools?.count,n>0 {
                    Text(L("\(n+1) 个工具共用","Shared by \(AppLanguage.count("\(n+1)","tool"))")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            }.frame(width:108,alignment:.leading)
            VStack(alignment:.leading,spacing:3) {
                Text(entry.priceLabel).font(ToukenType.action).fixedSize(horizontal:false,vertical:true).help(entry.priceLabel)
                if let range=entry.cycle(on:now) {
                    Text(L("下次续费 ","Renews ")+PreferenceLayout.date(range.upperBound)).foregroundStyle(.secondary).font(ToukenType.detail)
                }
            }.monospacedDigit()
            Spacer(minLength:0)
            if entry.sharedTools?.isEmpty != false && model.availableTools.contains(i) &&
                !model.paused.contains(clients[i]) && model.snapshot.captured<=now && calendar.isDate(now,inSameDayAs:model.snapshot.captured) {
                Button(L("查看本期用量","View Cycle Usage")){entry.openCurrent(i,model:model,now:Date())}
                    .accessibilityLabel(L("查看 ","View ")+clients[i]+L(" 本期用量"," usage this cycle"))
                    .help(L("清除现有筛选和搜索，查看从本期续费日到今天的用量。续费后自动进入下一期。","Clear filters and search to show usage since the last renewal. Each new cycle starts automatically."))
            }
            Button(L("分析","Analyze")){previousCycle=false;reviewing=i}.accessibilityLabel(L("分析 ","Analyze ")+clients[i]+L(" 订阅"," subscription"))
                .accessibilityIdentifier("subscription.review.\(i)")
            Button(L("编辑","Edit")){editing=i}.accessibilityLabel(L("编辑 ","Edit ")+clients[i]+L(" 订阅记录"," subscription record"))
                .disabled(book.needsRecovery)
            Button {removing=i} label:{Image(systemName:"trash").frame(width:28,height:28)}
                .buttonStyle(PreviewHover(pill:true))
                .disabled(book.needsRecovery)
                .help(L("移除订阅记录","Remove Subscription Record")).accessibilityLabel(L("移除 ","Remove ")+clients[i]+L(" 订阅记录"," subscription record"))
        }.frame(minHeight:60)
    }
}

struct SubscriptionEditor:View {
    let tool:Int
    let choices:[Int]
    let finish:(ManualSubscription?)->Void
    @State private var price:String
    @State private var currency:String
    @State private var cadence:ManualSubscription.Cadence
    @State private var renewal:Date
    @State private var shared:Set<Int>
    init(tool:Int,plan:ManualSubscription?,choices:[Int],finish:@escaping (ManualSubscription?)->Void) {
        self.tool=tool;self.finish=finish;self.choices=choices
        _shared=State(initialValue:Set((plan?.members(primary:tool) ?? []).dropFirst()))
        _price=State(initialValue:plan?.localizedAmount ?? "")
        _currency=State(initialValue:plan?.currency ?? "USD")
        _cadence=State(initialValue:plan?.cadence ?? .monthly)
        _renewal=State(initialValue:plan?.anchor ?? Date())
    }
    var body:some View {
        let draft=ManualSubscription(price:price,currency:currency,cadence:cadence,renewal:renewal)
        let monthly=cadence == .monthly
        let date=calendar.dateComponents([.month,.day],from:renewal)
        let example=Locale.current.decimalSeparator=="," ? "19,99":"19.99"
        VStack(alignment:.leading,spacing:14) {
            Label {Text(clients[tool]+L(" 订阅记录"," subscription record")).font(.system(size:20,weight:.bold))} icon:{ToolMark(client:tool,size:ToolSize.title.rawValue)}
            Grid(alignment:.leading,horizontalSpacing:24,verticalSpacing:16) {
                GridRow {
                    Text(L("付费周期","Billing cycle"))
                    Picker(L("付费周期","Billing cycle"),selection:$cadence) {
                        Text(L("月付","Monthly")).tag(ManualSubscription.Cadence.monthly)
                        Text(L("年付","Yearly")).tag(ManualSubscription.Cadence.annual)
                    }.pickerStyle(.segmented).tint(.secondary).labelsHidden().frame(width:160,alignment:.leading)
                }
                GridRow {
                    let title=monthly ? L("每月价格","Monthly price"):L("每年价格","Yearly price")
                    Text(title)
                    HStack {
                        TextField(title,text:$price,prompt:Text(L("例如 ","e.g. ")+example))
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(width:160)
                        Picker(L("币种","Currency"),selection:$currency) {
                            ForEach(ManualSubscription.currencies,id:\.self) {code in Text(code).tag(code)}
                        }.labelsHidden().frame(width:88)
                    }
                }
                if !price.isEmpty && draft==nil {
                    GridRow {
                        Color.clear.frame(width:1,height:1)
                        Label(L("请输入 0 或正数，不带千位分隔符。最多 10 位整数和 4 位小数。","Enter zero or more with up to 10 digits and four decimal places. Omit thousands separators."),systemImage:"exclamationmark.circle")
                            .font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                    }
                }
                GridRow(alignment:.top) {
                    Text(L("续费日期","Renewal date")).padding(.top,3)
                    VStack(alignment:.leading,spacing:7) {
                        DatePicker(L("续费日期","Renewal date"),selection:$renewal,displayedComponents:.date)
                            .environment(\.calendar,calendar).environment(\.locale,AppLanguage.locale).labelsHidden()
                        Text(L("选一次实际续费的日期，过去或将来的都可以。","Choose a past or future renewal date for this plan."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                }
                if !choices.isEmpty {
                    GridRow(alignment:.top) {
                        Text(L("共用订阅","Shared subscription")).padding(.top,3)
                        VStack(alignment:.leading,spacing:5) {
                            Menu(shared.isEmpty ? L("仅 ","Only ")+clients[tool]:L("共 \(shared.count+1) 个工具",AppLanguage.count("\(shared.count+1)","tool"))) {
                                ForEach(choices,id:\.self) {i in
                                    Toggle(clients[i],isOn:Binding(get:{shared.contains(i)},set:{chosen in
                                        if chosen {shared.insert(i)} else {shared.remove(i)}
                                    }))
                                }
                            }.fixedSize().frame(width:160,alignment:.leading)
                            Text(shared.isEmpty ? L("只勾选使用同一份套餐的工具，订阅费只算一次。","Select only tools on the same plan. The subscription price counts once."):
                                ([tool]+shared.sorted()).map{clients[$0]}.joined(separator:L("、",", ")))
                                .foregroundStyle(Color.previewDetail).font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).preferencesGroup()
            if let month=date.month,let day=date.day {
                if let period=RenewalSchedule(month:month,day:day,monthly:monthly).cycle(on:Date()) {
                    HStack(spacing:38) {
                        LabeledContent(L("本期开始","Cycle start"),value:localText(period.lowerBound,"yyyy/M/d"))
                        LabeledContent(L("下次续费","Next renewal"),value:localText(period.upperBound,"yyyy/M/d"))
                    }.monospacedDigit().preferencesGroup()
                }
                if monthly && day>28 {
                    Text(L("每月 \(day) 日续费。遇到没有这一天的月份，就用当月最后一天。","Renews on day \(day) of each month, or the last day of shorter months."))
                        .foregroundStyle(Color.previewDetail)
                } else if !monthly && month==2 && day==29 {
                    Text(L("每年 2 月 29 日续费。平年按 2 月 28 日计算。","Renews on February 29, or February 28 in non-leap years.")).foregroundStyle(Color.previewDetail)
                }
            }
            Spacer()
            HStack {
                Text(L("仅在这台 Mac 上保存，不会扣款或更改实际订阅。","Saved on this Mac only. No charges or changes to your subscription.")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                Spacer()
                Button(L("取消","Cancel")){finish(nil)}.keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
                Button(L("保存","Save")){
                    if var draft {
                        draft.sharedTools=shared.isEmpty ? nil:shared.sorted().map{clients[$0]}
                        finish(draft)
                    }
                }.disabled(draft==nil).keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }
    }
}
