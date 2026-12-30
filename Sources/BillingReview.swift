import SwiftUI
import UsageCore

// A channel identifies the route, not the account, amount paid or quota.
enum BillingChannel:String,Codable,CaseIterable,Sendable {
    case direct,bedrock,openrouter,vertex,conflict
    init(_ event:Event) {
        self=event.row.billingRoute.flatMap{Self(rawValue:$0.rawValue)} ?? .direct
    }
    var title:String {
        switch self {
        case .direct:return L("渠道未知","Unknown source")
        case .bedrock:return "Amazon Bedrock"
        case .openrouter:return "OpenRouter"
        case .vertex:return "Vertex AI"
        case .conflict:return L("渠道记录冲突","Conflicting sources")
        }
    }
    var inferred:BillingChoice? {
        switch self {
        case .direct,.conflict:return nil
        default:return .metered
        }
    }
}
enum BillingChoice:String,Codable,Sendable {
    case subscription,metered
    var title:String {self == .subscription ? L("套餐已含","Included in plan"):L("按量计费","Pay as you go")}
}
struct BillingGroup:Identifiable,Sendable {
    struct Key:Codable,Hashable,Sendable {
        let tool:String,channel:BillingChannel
    }
    let id:Key
    let usage:UsageSum
    let price:LocalPricing.Summary?
    static func groups(_ rows:[Event],members:[Int],net:Bool,pricing:LocalPricing?) throws ->[Self] {
        let split=Dictionary(grouping:rows){Key(tool:clients[$0.client],channel:BillingChannel($0))}
        var result=[Self]()
        for member in members {
            for channel in BillingChannel.allCases {
                try Task.checkCancellation()
                let key=Key(tool:clients[member],channel:channel)
                guard let entries=split[key] else {continue}
                result.append(Self(id:key,usage:UsageSum(entries,net:net),price:pricing?.value(entries)))
            }
        }
        return result
    }
    func estimate(currency:String?)->String {
        guard let currency,let price,price.priced>0 else {return "—"}
        return (price.unpriced>0 ? L("已知 ","Known "):"")+currency+" "+spendAmount(price.knownEquivalent)
    }
}

// A local rule belongs to one subscription, one exact renewal period,
// one tool and one route. It never changes a payment or an exported row.
struct BillingRules:Equatable,Sendable {
    static let key="localBillingRules168"
    private struct Rule:Hashable,Codable {
        let cycle:PaymentCycle,group:BillingGroup.Key
    }
    private struct Record:Codable {
        let rule:Rule,mode:BillingChoice
    }
    private var rules=[Rule:BillingChoice]()
    static func read(_ prefs:UserDefaults?)->Self? {
        var result=Self()
        guard let raw=prefs?.object(forKey:key) else {return result}
        guard let data=raw as? Data,data.count<=1_500_000,
              let rows=try? JSONDecoder().decode([Record].self,from:data),rows.count<=4096 else {return nil}
        for item in rows {
            let rule=item.rule
            guard rule.cycle.valid,clients.contains(rule.group.tool),rule.group.channel != .conflict,
                  result.rules.updateValue(item.mode,forKey:rule)==nil else {return nil}
        }
        return result
    }
    subscript(_ cycle:PaymentCycle,_ group:BillingGroup.Key)->BillingChoice? {
        get {rules[Rule(cycle:cycle,group:group)]}
        set {
            guard group.channel != .conflict,clients.contains(group.tool),cycle.valid else {return}
            rules[Rule(cycle:cycle,group:group)]=newValue
        }
    }
    func save(_ prefs:UserDefaults?,replacing original:Self)->Bool {
        guard let prefs,Self.read(prefs)==original,rules.count<=4096 else {return false}
        if rules.isEmpty {prefs.removeObject(forKey:Self.key)}
        else {
            guard let data=try? JSONEncoder().encode(rules.map{Record(rule:$0.key,mode:$0.value)}),
                  data.count<=1_500_000 else {return false}
            prefs.set(data,forKey:Self.key)
        }
        return Self.read(prefs)==self
    }
    func summary(_ groups:[BillingGroup],cycle:PaymentCycle)->String {
        var included=0,metered=0,undecided=0
        for group in groups {
            switch self[cycle,group.id] ?? group.id.channel.inferred {
            case .subscription:included+=group.usage.count
            case .metered:metered+=group.usage.count
            case nil:undecided+=group.usage.count
            }
        }
        return [(included,L("套餐已含","Included in plan")),(metered,L("按量计费","Pay as you go")),(undecided,L("待核对","Needs review"))].filter{$0.0>0}
            .map{$0.1+" "+$0.0.formatted()+L(" 条","")}.joined(separator:"  ·  ")
    }
}

struct BillingReview:View {
    struct Context:Identifiable {
        let cycle:PaymentCycle,groups:[BillingGroup],currency:String?,original:BillingRules
        var id:PaymentCycle {cycle}
    }
    let context:Context,save:(BillingRules)->Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft:BillingRules
    @State private var failed=false
    init(_ context:Context,save:@escaping (BillingRules)->Bool) {
        self.context=context;self.save=save
        _draft=State(initialValue:context.original)
    }
    private var cycle:PaymentCycle {context.cycle}
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(L("核对计费方式","Review Billing")).font(.title2.bold())
                Spacer()
                Text(cycle.displayPeriod).monospacedDigit().foregroundStyle(Color.previewDetail)
            }
            Text(draft.summary(context.groups,cycle:cycle)).fontWeight(.medium).monospacedDigit()
            ScrollView {
                VStack(alignment:.leading,spacing:0) {
                    ForEach(context.groups) {group in
                        if group.id != context.groups.first?.id {Divider()}
                        HStack(spacing:12) {
                            VStack(alignment:.leading,spacing:4) {
                                Text(group.id.tool+" · "+group.id.channel.title).fontWeight(.medium)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(L("\(group.usage.count.formatted()) 条 · ","\(AppLanguage.count(group.usage.count.formatted(),"record")) · ")+group.usage.displayWithUnit)
                                        .help(group.usage.exact)
                                    if context.currency != nil {
                                        Text(L("API 费用估算 ","Estimated API cost ")+group.estimate(currency:context.currency))
                                    }
                                }.font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail)
                            }
                            Spacer()
                            if group.id.channel == .conflict {
                                Text(L("待核对","Needs review")).foregroundStyle(Color.previewDetail)
                            } else {
                                Picker(group.id.tool+" "+group.id.channel.title+L(" 计费方式"," billing"),selection:$draft[cycle,group.id]) {
                                    Text(group.id.channel.inferred==nil ? L("自动 · 待核对","Auto · Review"):L("自动 · 按量","Auto · Metered")).tag(nil as BillingChoice?)
                                    Text(L("套餐已含","Included in plan")).tag(BillingChoice.subscription as BillingChoice?)
                                    Text(L("按量计费","Pay as you go")).tag(BillingChoice.metered as BillingChoice?)
                                }.pickerStyle(.segmented).labelsHidden().frame(width:264)
                            }
                        }.padding(.vertical,12)
                    }
                }
            }.frame(height:min(264,CGFloat(context.groups.count)*86)).preferenceScrolling()
            Text(L("已识别的云端渠道默认按量计费。手动选择适用于本周期该工具和渠道的所有记录，含新增记录。若混用多种计费方式，请保留自动判断。","Recognized cloud providers default to pay as you go. Your choice applies to all records for this tool and provider in this cycle, including new ones. Leave it on Auto if billing varies."))
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
            Text(L("仅用于用量分析。API 费用估算不计入实付。","For comparison only. API estimates don’t count toward actual spending.")).foregroundStyle(Color.previewDetail)
            if failed {Text(L("未能保存。请重新打开设置，核对订阅和计费方式。","Couldn’t save. Reopen Settings and check your subscriptions and billing methods.")).foregroundStyle(Color.previewDetail)}
            HStack {
                Button(L("恢复自动判断","Reset to Auto")){
                    for group in context.groups {draft[cycle,group.id]=nil}
                }.disabled(!context.groups.contains{draft[cycle,$0.id] != nil})
                Spacer()
                Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction)
                Button(L("保存","Save")){
                    if save(draft) {dismiss()} else {failed=true}
                }.disabled(draft==context.original).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:616)
    }
}
