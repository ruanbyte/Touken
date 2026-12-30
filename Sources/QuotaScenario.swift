import SwiftUI

/// Only verified provider readings enter the in-memory sample. A reset, an
/// account change or a missing current reading invalidates the entire series.
struct QuotaHistory {
    struct Meter:Equatable {
        let period:String, minutes:Int
        let start:Date, observed:Date, reset:Date
        let initial:Double, remaining:Double
        let declines:Int

        init?(_ value:AllowanceValue,previous:Self?,at now:Date) {
            guard value.verifiedAccount,value.client==SubscriptionTool.codex.id,
                  [300,10080].contains(value.minutes),let reset=value.reset,reset>now,
                  value.observed<=now,now.timeIntervalSince(value.observed)<OnlineWindow.validity,
                  reset.timeIntervalSince(value.observed)<=Double(value.minutes*60),
                  value.remaining>0,value.remaining<=1 else {return nil}
            self.reset=reset
            period=value.period
            minutes=value.minutes
            observed=value.observed
            remaining=value.remaining
            // Wake and expiry callbacks may arrive in either order. A new
            // reading can continue a series only when the two windows touch
            // or overlap, even if no render ever saw an empty set.
            if let previous,previous.reset==reset,previous.minutes==minutes,
               previous.observed<observed,observed.timeIntervalSince(previous.observed)<=OnlineWindow.validity,
               previous.remaining>=remaining {
                start=previous.start
                initial=previous.initial
                declines=previous.declines+(previous.remaining>remaining ? 1:0)
            } else {
                start=observed
                initial=remaining
                declines=0
            }
        }
        var eligible:Bool {
            declines>=2 && observed.timeIntervalSince(start)>=300 && initial-remaining>=0.02-Double.ulpOfOne
        }
        func outcome(at now:Date)->Outcome {
            let elapsed=observed.timeIntervalSince(start)
            let used=initial-remaining
            let left=reset.timeIntervalSince(observed)
            // Rounding by a percentage point must not reverse a prediction.
            if abs(used*left/elapsed-remaining)<=0.01000001 {return .closeToReset}
            let end=observed.addingTimeInterval(elapsed*remaining/used)
            if end>reset {return .spare}
            return end.timeIntervalSince(now)>=60 ? .beforeReset(end):.tooClose
        }
    }
    enum Outcome:Equatable {
        case beforeReset(Date),spare,closeToReset,tooClose
    }
    private var series=[VerifiedAllowance.Key:Meter]()
    mutating func observe(_ readings:[VerifiedAllowance],at now:Date) {
        var next=[VerifiedAllowance.Key:Meter]()
        for reading in readings where reading.key.issuer == .codex {
            let old=series[reading.key]
            let value=reading.value
            guard let sample=Meter(value,previous:old,at:now) else {continue}
            // Rendering the same observation repeatedly is not a sample.
            if let old,old.observed==sample.observed,old.reset==sample.reset,
               old.remaining==sample.remaining,old.minutes==sample.minutes {
                next[reading.key]=old
            } else {
                next[reading.key]=sample
            }
        }
        series=next
    }
    func estimates(_ readings:[VerifiedAllowance],at now:Date)->[Meter] {
        readings.compactMap { reading in
            guard let old=series[reading.key],old.eligible,
                  let current=Meter(reading.value,previous:nil,at:now),
                  current.observed==old.observed,current.reset==old.reset,
                  current.remaining==old.remaining,current.minutes==old.minutes else {return nil}
            return old
        }.sorted{$0.minutes<$1.minutes}
    }
}

extension Model {
    func permitsQuotaScenario(at now:Date)->Bool {
        !clearing && !privacy && !readingBlocked && !allowances(at:now,client:SubscriptionTool.codex.id).isEmpty
    }
}

/// No estimate or prompt appears until the matching live meter has sufficient
/// movement. Confirmation is scoped to one set of readings in this detail view.
struct QuotaScenarioView:View {
    let model:Model
    let now:Date
    @State private var confirmed=[QuotaHistory.Meter]()

    private func description(_ outcome:QuotaHistory.Outcome)->String {
        switch outcome {
        case .beforeReset(let date):return L("预计 ","Estimated to run out ")+localText(date,"M/d HH:mm")+L(" 用完","")
        case .spare:return L("预计重置前仍有余量","Likely to last until reset")
        case .closeToReset:return L("可能在重置前后用完","May run out around reset")
        case .tooClose:return L("额度可能已用完，请刷新确认","You may have run out. Refresh to check.")
        }
    }
    var body:some View {
        let current=model.verifiedAllowances(at:now,client:SubscriptionTool.codex.id)
        let meters=MenuController.shared.quotaHistory.estimates(current,at:now)
        if model.permitsQuotaScenario(at:now),!meters.isEmpty {
            VStack(alignment:.leading,spacing:5) {
                if confirmed != meters {
                    Text(L("请先确认 Codex 账户和工作区。估算只使用本次打开 Touken 后观测到的官方额度变化。","Check your Codex account and workspace. Estimates use changes in official quota readings since you opened Touken."))
                        .foregroundStyle(.secondary)
                    Button(L("已确认，估算剩余时间","Confirm and Estimate")){confirmed=meters}
                        .buttonStyle(.link).accessibilityIdentifier("quota.estimate")
                } else {
                    HStack {
                        Text(L("按观测到的额度变化估算","Based on observed quota changes")).fontWeight(.medium)
                        Spacer()
                        Button(L("收起估算","Hide estimate")){confirmed=[]}.buttonStyle(.link)
                    }
                    ForEach(meters,id:\.minutes) { meter in
                        Text("Codex · "+meter.period+" · "+description(meter.outcome(at:now)))
                    }
                    Text(L("仅供参考，实际余量取决于后续使用。","Actual time left depends on what you do next.")).foregroundStyle(.secondary)
                }
            }.font(ToukenType.detail).monospacedDigit()
             .frame(maxWidth:.infinity,alignment:.leading)
             .fixedSize(horizontal:false,vertical:true)
             .onChange(of:meters) {confirmed=[]}
        }
    }
}
