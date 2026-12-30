import SwiftUI
import AppKit
import UsageCore

@main @MainActor enum PaymentCycle168 {
    static func main() {
        setbuf(stdout,nil)
        let interactive=ProcessInfo.processInfo.environment["TP_PAY_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        Task { @MainActor in
            do {try checkLedger();if interactive {try await checkUI()};exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }

    static func checkLedger() throws {
        let id="PaymentCycle-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:id)!
        defer {prefs.removePersistentDomain(forName:id)}
        func d(_ month:Int,_ day:Int)->Date {
            calendar.date(from:DateComponents(year:2026,month:month,day:day,hour:12))!
        }
        let now=d(3,4)
        var plan=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:d(1,31))!
        plan.sharedTools=[clients[1]]
        let raw=try JSONEncoder().encode(plan)
        prefs.set([clients[0]:raw],forKey:SubscriptionBook.key)
        var plans=SubscriptionBook(prefs)
        let window=SubscriptionWindow(plan:plan,now:now,previous:false)!
        let cycle=plans.paymentCycle(primary:0,window:window)!
        let prev=plans.paymentCycle(primary:0,window:SubscriptionWindow(plan:plan,now:now,previous:true)!)!
        precondition(cycle.from=="2026-02-28" && cycle.until=="2026-03-31" && prev.until==cycle.from)
        precondition(cycle.label=="2026-02-28 – 2026-03-30" && cycle.billingID==nil)
        precondition(plans.owner(of:1)==0 && plans.paymentCycle(primary:1,window:window)==nil)
        precondition(prefs.dictionary(forKey:SubscriptionBook.key)?[clients[0]] as? Data==raw)
        let early=Payment(day:"2026-02-27",currency:"USD",amount:"20",tool:clients[1])
        let other=Payment(day:"2026-03-04",currency:"USD",amount:"3",tool:"")
        var original=SpendingBook()
        original.limits=SpendingLimits(basis:.paid,currency:"USD",month:"10")
        precondition(original.add(early,now:now) && original.add(other,now:now) && original.save(prefs))
        var book=SpendingBook.load(prefs)!
        precondition(book.payment(for:cycle)==nil && book.link(early,to:cycle))
        precondition(!book.link(early,to:prev) && !book.link(other,to:cycle))
        let linked=book.payment(for:cycle)!
        precondition(linked.id==early.id && linked.signature==early.signature && book.payments.count==2)
        precondition(!book.add(Payment(day:early.day,currency:early.currency,amount:early.amount,tool:early.tool),now:now))
        let repeated=Payment(day:early.day,currency:early.currency,amount:early.amount,tool:clients[0])
        precondition(linked.mayRepeat(repeated) && !book.add(repeated,now:now))
        var confirmed=book
        precondition(confirmed.add(repeated,now:now,confirmedRepeat:true))
        precondition(book.save(prefs) && SpendingBook.load(prefs)==book)
        for (day,amount) in [(now,3.0),(d(2,28),20.0)] {
            let report=try SpendingReport(book:book,windows:SpendWindow.windows(day),snapshot:Snapshot([],now:day),pricing:nil,incomplete:[])
            precondition(report.rows.map(\.known)==[amount])
        }
        precondition(plans.set(plan,for:0) && SubscriptionBook(prefs).matches(cycle,primary:0,plan:plan))
        precondition(plans.set(nil,for:0) && plans.set(plan,for:0))
        plans=SubscriptionBook(prefs)
        let next=plans.paymentCycle(primary:0,window:window)!
        precondition(next.billingID != nil && !plans.matches(cycle,primary:0,plan:plan) && book.payment(for:next)==nil)
        precondition(book.unlink(linked) && !book.unlink(linked) && book==original)
        precondition(book.link(other,to:next) && book.save(prefs))
        let duplicate=Payment(day:other.day,currency:other.currency,amount:other.amount,tool:clients[0])
        precondition(!book.add(duplicate,now:now))
        precondition(book.add(Payment(day:other.day,currency:"EUR",amount:other.amount,tool:clients[0]),now:now))
        precondition(plans.set(plan,for:0) && SubscriptionBook(prefs).matches(next,primary:0,plan:plan))
        precondition(plans.set(nil,for:0) && plans.set(plan,for:0))
        precondition(!SubscriptionBook(prefs).matches(next,primary:0,plan:plan))
        let annual=ManualSubscription(price:"30",currency:"EUR",cadence:.annual,renewal:d(1,1))!
        precondition(plans.set(annual,for:2))
        let year=plans.paymentCycle(primary:2,window:SubscriptionWindow(plan:annual,now:now,previous:false)!)!
        precondition(year.label=="2026-01-01 – 2026-12-31")
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        precondition(original.save(prefs) && !model.spending.save(book,model:model) && SpendingBook.load(prefs)==original)
        print("PASS payment identity, clipped and annual boundaries, prepayment, paid budget, unlink, recreate and stale save")
    }
    static func checkUI() async throws {
        let id="PaymentUI-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:id)!
        defer {prefs.removePersistentDomain(forName:id)}
        let now=Date()
        var plan=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:now)!
        plan.sharedTools=[clients[1]]
        var plans=SubscriptionBook(prefs)
        precondition(plans.set(plan,for:0))
        var book=SpendingBook()
        let p=Payment(day:SpendWindow.label(now),currency:"EUR",amount:"18",tool:clients[1])
        precondition(book.add(p,now:now) && book.save(prefs))
        let m=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        m.ui.settingsTab=PreferencePane.subscriptions.rawValue
        m.ui.reduce=true
        m.snapshot=try Sample.history(at:now,count:1600,tools:[0,1])
        m.ui.reviewingSubscription=0
        let b=NSRect(x:0,y:0,width:PreferenceLayout.width,height:PreferenceLayout.height)
        let w=NSWindow(contentRect:b,styleMask:.borderless,backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:PreferencesView(model:m).background(Color.previewPaper))
        host.sizingOptions=[]
        w.appearance=NSAppearance(named:.aqua)
        w.contentView=host;w.setContentSize(b.size)
        w.orderBack(nil)
        defer {w.orderOut(nil)}
        try await pause()
        try capture(w,"pay-first")
        try await press(w,"subscription.payment")
        guard let sheet=w.attachedSheet,m.settingsLocked else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(sheet,"pay-pick")
        try await press(sheet,"payment.choose.0")
        try await press(sheet,"payment.link")
        let cycle=plans.paymentCycle(primary:0,window:SubscriptionWindow(plan:plan,now:now,previous:false)!)!
        guard !m.settingsLocked,SpendingBook.load(prefs)?.payment(for:cycle)?.id==p.id else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(w,"pay-linked")
        w.appearance=NSAppearance(named:.darkAqua)
        m.ui.appearance=2
        try await pause()
        try await press(w,"subscription.payment")
        guard let second=w.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(second,"pay-detail")
        try await press(second,"payment.unlink")
        guard !m.settingsLocked,SpendingBook.load(prefs)==book else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await press(w,"subscription.payment")
        guard let third=w.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await press(third,"payment.record")
        try capture(third,"pay-add")
        try await press(third,"payment.useFee")
        try await press(third,"payment.save")
        guard !m.settingsLocked,let saved=SpendingBook.load(prefs),saved.payments.count==2,
              let entry=saved.payment(for:cycle),entry.amount=="20",entry.currency=="USD",
              entry.tool==clients[0],saved.payments.contains(p) else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await press(w,"subscription.cycle",fraction:0.75)
        try capture(w,"pay-previous")
        try await press(w,"subscription.payment")
        guard let prior=w.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(prior,"pay-prior")
        try await press(prior,"payment.cancel")
        guard !m.settingsLocked,SpendingBook.load(prefs)==saved else {throw CocoaError(.validationMissingMandatoryProperty)}
        print("PASS shared payment, original currency, unlink, save and link, previous cycle and cancel")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
    static func press(_ window:NSWindow,_ identifier:String,fraction:CGFloat=0.5) async throws {
        let point=try Sample.actionPoint(window,identifier,fraction:fraction)
        print("Window-local press",identifier,point)
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
            let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(e)
        }
        try await pause()
    }
    static func capture(_ window:NSWindow,_ name:String) throws {
        if ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1",CGPreflightScreenCaptureAccess(),window.windowNumber>0 {
            let shot=Process()
            shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments=["-x","-o","-l",String(window.windowNumber),Sample.out.appendingPathComponent(name+".png").path]
            try shot.run();shot.waitUntilExit()
            guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
            return
        }
        let view=window.contentView!
        let image=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name+".png"))
    }
}
