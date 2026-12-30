import SwiftUI

@main @MainActor enum Subscription164 {
    static func main() throws {
        let c=calendar
        func day(_ y:Int,_ m:Int,_ d:Int)->Date {c.date(from:DateComponents(year:y,month:m,day:d))!}
        let separator=Locale.current.decimalSeparator=="," ? ",":"."
        let monthly=ManualSubscription(price:"20"+separator+"00",currency:"USD",cadence:.monthly,renewal:day(2024,1,31))!
        let annual=ManualSubscription(price:"299"+separator+"95",currency:"SGD",cadence:.annual,renewal:day(2024,2,29))!
        precondition(monthly.priceLabel=="USD 20 / 月" && annual.priceLabel=="SGD 299"+separator+"95 / 年")
        precondition(monthly.amount=="20" && annual.amount=="299.95")
        precondition(monthly.cycle(on:day(2025,2,27))==day(2025,1,31)..<day(2025,2,28))
        precondition(monthly.cycle(on:day(2025,2,28))==day(2025,2,28)..<day(2025,3,31))
        precondition(monthly.cycle(on:day(2024,3,30))==day(2024,2,29)..<day(2024,3,31))
        precondition(monthly.cycle(on:day(2026,1,1))==day(2025,12,31)..<day(2026,1,31))
        precondition(annual.cycle(on:day(2027,2,28))==day(2027,2,28)..<day(2028,2,29))
        precondition(annual.cycle(on:day(2028,2,29))==day(2028,2,29)..<day(2029,2,28))
        for bad in ["","-1","1e10","1.00001","1.2.3","1,00001","1,2,3","NaN","10USD","12345678901"] {
            precondition(ManualSubscription.price(bad)==nil)
        }
        print("PASS month-end, leap renewal, year rollover, price validation")
        let id="Subscription164-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:id)!
        defer {prefs.removePersistentDomain(forName:id)}
        var book=SubscriptionBook(prefs)
        precondition(book.set(monthly,for:0) && book.set(annual,for:2))
        book=SubscriptionBook(prefs)
        precondition(book[0]==monthly && book[2]==annual && book[1]==nil)
        precondition(book.set(annual,for:0) && SubscriptionBook(prefs)[0]==annual)
        precondition(book.set(nil,for:2) && SubscriptionBook(prefs)[2]==nil && book[0]==annual)
        precondition(book.set(nil,for:0) && prefs.object(forKey:SubscriptionBook.key)==nil)
        print("PASS separate currencies, persisted edit and removal")
        let key=SubscriptionBook.key
        precondition(book.set(monthly,for:0))
        var stale=SubscriptionBook(prefs)
        precondition(book.set(annual,for:1))
        let before=prefs.dictionary(forKey:key) as! [String:Data]
        precondition(!stale.set(annual,for:0) && !stale.set(nil,for:0))
        precondition(stale[0]==monthly && (prefs.dictionary(forKey:key) as? [String:Data])==before)
        prefs.set([clients[0]:before[clients[0]]!,"unknown":"unexpected"] as [String:Any],forKey:key)
        var mixed=SubscriptionBook(prefs)
        precondition(mixed.needsRecovery && mixed[0]==monthly && !mixed.set(annual,for:1))
        precondition(prefs.dictionary(forKey:key)?["unknown"] as? String=="unexpected")
        prefs.set("unexpected",forKey:key)
        var damaged=SubscriptionBook(prefs)
        precondition(damaged.needsRecovery && !damaged.set(monthly,for:0) && prefs.string(forKey:key)=="unexpected")
        let corrupt=[clients[0]:Data([1,2]),clients[1]:before[clients[1]]!]
        prefs.set(corrupt,forKey:key)
        var unreadable=SubscriptionBook(prefs)
        precondition(unreadable.needsRecovery && unreadable[1]==annual && !unreadable.set(nil,for:0))
        precondition((prefs.dictionary(forKey:key) as? [String:Data])==corrupt)
        prefs.set(["unknown":Data([1,2])],forKey:key)
        var compatible=SubscriptionBook(prefs)
        precondition(!compatible.needsRecovery && compatible.set(monthly,for:0) && prefs.dictionary(forKey:key)?["unknown"] as? Data==Data([1,2]))
        prefs.removeObject(forKey:key)
        print("PASS stale edits and deletes rejected, malformed values preserved, unknown tool records retained")
        let m=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        let now=day(2028,2,28)
        let sources=clients.map{Reading(tool:$0,files:1)}
        m.snapshot=Snapshot(sources,now:now)
        m.ui.filter=SelectionScope(client:1,project:"old",model:"x",session:"s")
        m.privacy=true
        m.search="old";m.settings=true;m.ui.page = .activity
        precondition(!annual.openCurrent(2,model:m,now:now) && m.settings && m.search=="old")
        m.privacy=false;m.search="old"
        precondition(!annual.openCurrent(2,model:m,now:day(2028,2,29)) && m.settings)
        m.jump(rows:[],bounds:m.periodRange.bounds,client:1,title:"fixture")
        m.settings=true
        precondition(annual.openCurrent(2,model:m,now:now))
        precondition(m.periodRange.start==day(2027,2,28) && m.periodRange.days==366 && m.periodRange.lastDay==now)
        precondition(m.ui.filter==SelectionScope(client:2) && m.ui.page == .overview)
        precondition(!m.settings && m.search.isEmpty && m.ui.report==nil && m.ui.pendingReturn==nil)
        m.snapshot=Snapshot(sources,now:day(2028,2,29))
        precondition(annual.openCurrent(0,model:m,now:m.snapshot.captured) && m.periodRange.days==1)
        print("PASS privacy, stale day protection, focused report reset, 366-day and first-day drilldown")
    }
}
