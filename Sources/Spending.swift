import Foundation

// These are local amounts. The account/quota layer must never consume them.
enum SpendBasis:String,Codable,Sendable {
    case paid,equivalent
    var title:String {self == .paid ? L("实付","Payments"):L("API 费用估算","Estimated API cost")}
}
enum SpendUnit:String,CaseIterable,Codable,Sendable {
    case day,week,month
    var title:String {switch self {case .day:return L("今天","Today");case .week:return L("本周","This week");case .month:return L("本月","This month")}}
}

private let moneyLocale=Locale(identifier:"en_US_POSIX")
private func validAmount(_ s:String)->Bool { ManualSubscription.price(s,locale:moneyLocale)==s }
func spendAmount(_ n:Double)->String {
    if n>0 && n<0.000001 {return "<0.000001"}
    return n.formatted(.number.precision(.fractionLength(2...6)))
}

struct SpendingLimits:Codable,Equatable,Sendable {
    var basis:SpendBasis,currency:String
    var day:String?,week:String?,month:String?
    var notify=false
    subscript(unit:SpendUnit)->String? {
        switch unit {case .day:return day;case .week:return week;case .month:return month}
    }
    var valid:Bool {
        let values=[day,week,month].compactMap{$0}
        return ManualSubscription.currencies.contains(currency) && !values.isEmpty && values.allSatisfy(validAmount)
    }
}

// Dates describe the full local renewal cycle, even for a partial review.
// The charge itself keeps its original civil payment date and identity.
struct PaymentCycle:Codable,Hashable,Sendable,Identifiable {
    let owner:String, billingID:UUID?, from:String, until:String
    var id:Self {self}
    init(owner:String,billingID:UUID?,range:Range<Date>) {
        self.owner=owner;self.billingID=billingID
        from=SpendWindow.label(range.lowerBound)
        until=SpendWindow.label(range.upperBound)
    }
    var valid:Bool {clients.contains(owner) && Payment.validDay(from) && Payment.validDay(until) && from<until}
    var label:String {
        let last=ISO8601DateFormatter().date(from:until+"T12:00:00Z")?.addingTimeInterval(-86400)
        return from+" – "+(last.map{RateInput.day($0)} ?? "—")
    }
}

struct Payment:Codable,Identifiable,Equatable,Sendable {
    private(set) var id=UUID()
    let day:String,currency:String,amount:String,tool:String
    fileprivate(set) var cycle:PaymentCycle?
    static func validDay(_ day:String)->Bool {
        guard day.utf8.count==10,let date=ISO8601DateFormatter().date(from:day+"T12:00:00Z") else {return false}
        return RateInput.day(date)==day
    }
    var valid:Bool {
        validAmount(amount) && amount != "0" && ManualSubscription.currencies.contains(currency)
            && (tool.isEmpty || clients.contains(tool)) && Self.validDay(day) && cycle?.valid != false
    }
    var label:String {tool.isEmpty ? L("其他付款","Other payments"):tool}
    var signature:String {[day,currency,amount,tool].joined(separator:"|")}
    func mayRepeat(_ entry:Payment,relatedToPlan:Bool=false)->Bool {
        day==entry.day && currency==entry.currency && amount==entry.amount &&
            (tool==entry.tool || cycle?.owner==entry.tool || relatedToPlan)
    }
}

struct SpendingBook:Codable,Equatable,Sendable {
    static let key="localSpending168"
    static let capacity=4096
    var limits:SpendingLimits?
    private(set) var payments=[Payment]()
    private var valid:Bool {
        guard limits?.valid != false,payments.count<=Self.capacity,Set(payments.map(\.id)).count==payments.count else {return false}
        let links=payments.compactMap(\.cycle)
        return Set(links).count==links.count && payments.allSatisfy(\.valid)
    }
    mutating func add(_ entry:Payment,now:Date,confirmedRepeat:Bool=false)->Bool {
        guard entry.valid,entry.cycle==nil,entry.day<=SpendWindow.label(now),payments.count<Self.capacity,
              !payments.contains(where:{$0.id==entry.id || (!confirmedRepeat && $0.mayRepeat(entry))}) else {return false}
        let index=payments.firstIndex{$0.day<=entry.day} ?? payments.endIndex
        payments.insert(entry,at:index)
        return true
    }
    func payment(for cycle:PaymentCycle)->Payment? {payments.first{$0.cycle==cycle}}
    // One fixed subscription charge per cycle. Tag the original record
    // without adding any second amount to the personal budget.
    mutating func link(_ payment:Payment,to cycle:PaymentCycle)->Bool {
        guard cycle.valid,payment.cycle==nil,self.payment(for:cycle)==nil,
              let index=payments.firstIndex(of:payment) else {return false}
        payments[index].cycle=cycle
        return true
    }
    mutating func unlink(_ payment:Payment)->Bool {
        guard payment.cycle != nil,let index=payments.firstIndex(of:payment) else {return false}
        payments[index].cycle=nil
        return true
    }
    mutating func remove(_ id:UUID) {payments.removeAll{$0.id==id}}
    static func load(_ prefs:UserDefaults?)->Self? {
        guard let raw=prefs?.object(forKey:key) else {return Self()}
        guard let data=raw as? Data,data.count<=2_000_000,
              let value=try? JSONDecoder().decode(Self.self,from:data),value.valid else {return nil}
        return value
    }
    func save(_ prefs:UserDefaults?)->Bool {
        guard let prefs,valid,let data=try? JSONEncoder().encode(self),data.count<=2_000_000 else {return false}
        prefs.set(data,forKey:Self.key)
        return prefs.data(forKey:Self.key)==data
    }
}

struct SpendWindow:Equatable,Sendable {
    let unit:SpendUnit,bounds:Range<Date>,start:String,today:String,elapsed:Int,days:Int
    let asOf:Date
    static func label(_ date:Date)->String {
        let cal=calendar
        return String(format:"%04d-%02d-%02d",cal.component(.year,from:date),
                      cal.component(.month,from:date),cal.component(.day,from:date))
    }
    static func windows(_ now:Date)->[Self] {
        var cal=calendar
        cal.firstWeekday=2
        let today=cal.startOfDay(for:now)
        return SpendUnit.allCases.compactMap {unit in
            let component:Calendar.Component=unit == .day ? .day:unit == .week ? .weekOfYear:.month
            guard let span=cal.dateInterval(of:component,for:today),
                  let days=cal.dateComponents([.day],from:span.start,to:span.end).day,
                  let past=cal.dateComponents([.day],from:span.start,to:today).day else {return nil}
            return Self(unit:unit,bounds:span.start..<span.end,start:label(span.start),today:label(today),elapsed:past+1,days:days,asOf:now)
        }
    }
}

enum SpendingCoverage:Equatable,Sendable {
    case payments(Int)
    case estimate(priced:Int,records:Int)

    var description:String {
        guard case let .estimate(priced,records)=self,priced<records else {return label}
        let missing=(records-priced).formatted()
        return label+L(" · 还有 \(missing) 条未计价"," · \(missing) unpriced")
    }

    var label:String {
        switch self {
        case .payments(let count):
            return L("\(count.formatted()) 笔付款",AppLanguage.count(count.formatted(),"payment"))
        case .estimate(let priced,let records):
            if records==0 {return L("暂无用量记录","No usage records")}
            return L("已计价 \(priced.formatted()) / \(records.formatted()) 条",
                     "Priced \(priced.formatted()) of \(AppLanguage.count(records.formatted(),"record"))")
        }
    }
}

struct SpendRow:Sendable {
    enum Status {case within,reached,over,forecast,incomplete}
    let window:SpendWindow,limit:Double,known:Double,complete:Bool,projection:Double?,state:Status
    let coverage:SpendingCoverage
    init(window:SpendWindow,limit:Double,known:Double,complete:Bool,completed:Double?,coverage:SpendingCoverage) {
        self.coverage=coverage
        self.window=window;self.limit=limit;self.known=known;self.complete=complete
        if complete,let completed,window.elapsed>=3 {
            let avg=completed/Double(window.elapsed-1)
            let projected=max(known,completed+avg)+Double(window.days-window.elapsed)*avg
            projection=projected>=1e-9 ? Double(String(format:"%.9f",projected)):projected
        } else {projection=nil}
        // A verified lower bound can establish a threshold even when the
        // remainder is unknown. A zero limit only fires on positive spend.
        if known>limit {state = .over}
        else if known==limit && limit>0 {state = .reached}
        else if !complete {state = .incomplete}
        else if let projection,projection>limit {state = .forecast}
        else {state = .within}
    }
    var message:String {
        switch state {
        case .within:return L("预算剩余 ","Budget left: ")+spendAmount(limit-known)
        case .reached:return complete ? L("已达预算","Budget reached"):L("已达或超过预算","Budget reached or exceeded")
        case .over:return (complete ? L("超出 ","Over by "):L("至少超出 ","At least this much over: "))+spendAmount(known-limit)
        case .forecast:return L("预计超出 ","Projected overage: ")+spendAmount((projection ?? limit)-limit)
        case .incomplete:return L("记录不足","Not enough data")
        }
    }
}

struct SpendingReport:Sendable {
    let rows:[SpendRow],limits:SpendingLimits?
    let priced:Int,unpriced:Int
    init(book:SpendingBook,windows:[SpendWindow],snapshot:Snapshot,pricing:LocalPricing?,incomplete:Set<SpendUnit>) throws {
        limits=book.limits
        guard let limits,limits.valid else {rows=[];priced=0;unpriced=0;return}
        // A manual reader may keep yesterday's zone or a capture made before
        // the clock moved back. Reuse its day index when the day still fits.
        // Payments use their own civil dates, independent of the reader.
        let cutoff=min(snapshot.captured,windows.first?.asOf ?? snapshot.captured)
        let snapshot = limits.basis == .equivalent && (cutoff<snapshot.captured || !snapshot.usesCurrentZone)
            ? Snapshot(snapshot.readings,now:cutoff,previous:snapshot):snapshot
        var result=[SpendRow](),monthlyPriced=0,monthlyUnpriced=0
        for w in windows {
            guard let amount=limits[w.unit],let limit=Double(amount) else {continue}
            try Task.checkCancellation()
            if limits.basis == .paid {
                var sum=Decimal.zero,count=0
                for p in book.payments where p.currency==limits.currency && w.start<=p.day && p.day<=w.today {
                    guard let value=Decimal(string:p.amount,locale:moneyLocale) else {continue}
                    sum+=value;count+=1
                }
                result.append(SpendRow(window:w,limit:limit,known:Double(NSDecimalNumber(decimal:sum).stringValue) ?? 0,
                                       complete:count>0,completed:nil,coverage:.payments(count)))
            } else {
                var previous=[Event](),current=[Event](),days=Set<Int>()
                if let span=calendar.dateComponents([.day],from:w.bounds.lowerBound,to:calendar.startOfDay(for:snapshot.captured)).day,span>=0 {
                    for e in snapshot.slice(0,span+1) where w.bounds.contains(e.row.date) && e.row.date<=snapshot.captured {
                        if (previous.count+current.count).isMultiple(of:512) {try Task.checkCancellation()}
                        days.insert(e.day)
                        if e.day==0 {current.append(e)} else {previous.append(e)}
                    }
                }
                let table=pricing?.currency==limits.currency ? pricing:nil
                let value=table?.value(previous+current)
                let complete=value?.equivalent != nil && days.count==w.elapsed && !incomplete.contains(w.unit)
                    && SpendWindow.label(snapshot.captured)==w.today
                result.append(SpendRow(window:w,limit:limit,known:value?.knownEquivalent ?? 0,complete:complete,
                                       completed:complete ? table?.value(previous).knownEquivalent:nil,
                                       coverage:.estimate(priced:value?.priced ?? 0,records:previous.count+current.count)))
                if w.unit == .month {
                    monthlyPriced=value?.priced ?? 0
                    monthlyUnpriced=value?.unpriced ?? previous.count+current.count
                }
            }
        }
        rows=result;priced=monthlyPriced;unpriced=monthlyUnpriced
    }
    struct Alert:Equatable,Sendable {let key:String,unit:SpendUnit}
    func alerts(excluding sent:Set<String>)->[Alert] {
        guard let limits,limits.notify else {return []}
        return rows.compactMap{row in
            guard row.state == .over || row.state == .reached else {return nil}
            let unit=row.window.unit
            let key=[limits.basis.rawValue,limits.currency,unit.rawValue,row.window.start].joined(separator:".")
            return sent.contains(key) ? nil:Alert(key:key,unit:unit)
        }
    }
}
