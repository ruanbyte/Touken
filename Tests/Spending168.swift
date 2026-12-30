import Foundation
import UsageCore
import UserNotifications

@main @MainActor enum Spending168 {
    static func main() async throws {
        setbuf(stdout,nil)
        let suite="Spending168-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let cal=calendar
        func d(_ month:Int,_ day:Int)->Date {
            cal.date(from:DateComponents(year:2026,month:month,day:day,hour:12))!
        }
        let now=d(3,4)
        let windows=SpendWindow.windows(now)
        precondition(windows.map(\.elapsed)==[1,3,4] && windows.map(\.days)==[1,7,31])
        precondition(windows.map(\.start)==["2026-03-04","2026-03-02","2026-03-01"])
        precondition(SpendWindow.windows(d(3,8))[1].days==7 && SpendWindow.windows(d(3,9))[1].elapsed==1)
        var book=SpendingBook()
        book.limits=SpendingLimits(basis:.paid,currency:"USD",day:"0.3",week:"2",month:"4",notify:true)
        func add(_ day:Date,_ amount:String,_ currency:String="USD")->Bool {
            book.add(Payment(day:SpendWindow.label(day),currency:currency,amount:amount,tool:clients[0]),now:now)
        }
        precondition(add(now,"0.1") && add(now,"0.2") && !add(now,"0.1"))
        precondition(add(now,"10","CNY") && add(d(3,1),"1") && add(d(3,2),"2") && add(d(2,28),"100"))
        precondition(!add(d(3,5),"4") && !add(now,"-5") && !add(now,"2","???"))
        precondition(book.save(prefs) && SpendingBook.load(prefs)==book)
        var recharge=book
        let second=Payment(day:SpendWindow.label(now),currency:"USD",amount:"0.1",tool:clients[0])
        precondition(!recharge.add(second,now:now))
        precondition(recharge.add(second,now:now,confirmedRepeat:true) && !recharge.add(second,now:now,confirmedRepeat:true))
        precondition(recharge.save(prefs) && SpendingBook.load(prefs)==recharge)
        recharge.remove(second.id)
        precondition(recharge==book && book.save(prefs))
        let snap=Snapshot([],now:now)
        let paid=try SpendingReport(book:book,windows:windows,snapshot:snap,pricing:nil,incomplete:[])
        precondition(paid.rows.map(\.known)==[0.3,2.3,3.3])
        precondition(paid.rows.map(\.coverage)==[.payments(2),.payments(3),.payments(4)])
        precondition(paid.rows.map(\.state)==[.reached,.over,.within] && paid.rows.allSatisfy{$0.projection==nil})
        let sent=paid.alerts(excluding:[])
        precondition(sent.count==2 && paid.alerts(excluding:Set(sent.map(\.key))).isEmpty)
        let next=try SpendingReport(book:book,windows:SpendWindow.windows(d(3,5)),snapshot:snap,pricing:nil,incomplete:[])
        precondition(next.rows[0].state == .incomplete && next.alerts(excluding:Set(sent.map(\.key))).isEmpty)
        print("PASS paid ledger, exact decimal equality, currency isolation, duplicate and future rejection, local day/week/month resets")
        let before=prefs.data(forKey:SpendingBook.key)
        book.limits?.month="0.000001"
        precondition(!book.save(prefs) && prefs.data(forKey:SpendingBook.key)==before)
        prefs.set(Data("corrupt".utf8),forKey:SpendingBook.key)
        precondition(SpendingBook.load(prefs)==nil)
        book.limits=SpendingLimits(basis:.equivalent,currency:"USD",day:"0",week:"5",month:"12",notify:true)
        let price=try LocalPricing.adding(to:nil,currency:"USD",model:"Sample",since:"2020-01-01",
                                          input:1,cacheRead:1,cacheWrite:1,output:1)
        let sample=try Sample.history(at:now,count:3000,tools:[0,1])
        let summary=try SpendingReport(book:book,windows:windows,snapshot:sample,pricing:price,incomplete:[.week])
        let counted=sample.events.filter{$0.row.date<=now && $0.row.date>=windows[2].bounds.lowerBound}
        let expected=Double(counted.reduce(0){$0+$1.total})/1_000_000
        precondition(expected>0 && abs(summary.rows[2].known-expected)<1e-8)
        precondition(summary.rows[0].state == .over && summary.rows[1].state == .incomplete)
        let unavailable=try SpendingReport(book:book,windows:windows,snapshot:sample,pricing:nil,incomplete:[])
        precondition(unavailable.rows.allSatisfy{$0.state == .incomplete && $0.known==0} && unavailable.alerts(excluding:[]).isEmpty)
        for i in windows.indices {
            let records=sample.events.filter{windows[i].bounds.contains($0.row.date) && $0.row.date<=now}.count
            precondition(summary.rows[i].coverage == .estimate(priced:records,records:records))
            precondition(unavailable.rows[i].coverage == .estimate(priced:0,records:records))
        }
        let week=windows[1]
        let forecast=SpendRow(window:week,limit:6,known:2.1,complete:true,completed:2,coverage:.estimate(priced:3,records:3))
        precondition(forecast.projection==7 && forecast.state == .forecast)
        let highToday=SpendRow(window:week,limit:10,known:8,complete:true,completed:2,coverage:.estimate(priced:3,records:3))
        precondition(highToday.projection==12)
        let gap=SpendRow(window:week,limit:5,known:5,complete:false,completed:2,coverage:.estimate(priced:2,records:3))
        precondition(gap.projection==nil && gap.state == .reached && !gap.complete)
        precondition(gap.coverage.description.contains(L("还有 1 条未计价","1 unpriced")))
        let over=SpendRow(window:week,limit:5,known:6,complete:false,completed:2,coverage:.estimate(priced:2,records:3))
        precondition(over.projection==nil && over.state == .over)
        print("PASS rate coverage, no projected spend from gaps, incomplete lower bound, completed days only")
        try await checkThreshold(now:now)
        try await checkClockRollback(now:now,price:price)
        // Once excluded at first launch an unrelated tool must not prevent
        // a complete budget for the one source actually in use.
        prefs.removeObject(forKey:SpendingBook.key)
        prefs.set(Array(clients.dropFirst()),forKey:"pausedSources")
        prefs.set(price.data,forKey:LocalPricing.preferenceKey)
        precondition(book.save(prefs))
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        let ahead=cal.date(byAdding:.minute,value:2,to:now)!
        let source=try Sample.history(at:ahead,count:5,tools:[0])
        func observe(_ snapshot:Snapshot) async throws->SpendRow {
            model.snapshot=snapshot
            model.spending.refresh(model,now:snapshot.captured)
            for _ in 0..<200 {
                if let value=model.spending.report?.rows.first {return value}
                try await Task.sleep(for:.milliseconds(10))
            }
            throw CocoaError(.fileReadUnknown)
        }
        let prior=Snapshot(source.readings,now:now)
        let early=try await observe(prior)
        precondition(early.complete && prior.futureRowCount==1)
        let later=try await observe(source)
        precondition(later.complete && later.known>early.known)
        model.snapshot=Snapshot()
        model.spending.refresh(model,now:ahead)
        precondition(model.spending.report==nil)
        _=try await observe(source)
        model.privacy=true
        model.spending.refresh(model,now:ahead)
        precondition(model.spending.report==nil)
        print("PASS first-use scope, unchanged revision after clock catch-up and privacy")
        // Cross a real API-equivalent threshold with newly recorded usage
        // while hidden. Only the OS notification sink is replaced here.
        var budget=book
        budget.limits=SpendingLimits(basis:.equivalent,currency:"USD",day:"0.0002",week:nil,month:nil,notify:true)
        precondition(budget.save(prefs))
        let privacy=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        var delivered=[[SpendingReport.Alert]]()
        privacy.spending.captureAlerts={batch in
            // The OS can display the banner before its submission returns.
            precondition(prefs.stringArray(forKey:SpendMonitor.sentKey)==batch.map(\.key))
            delivered.append(batch)
        }
        // The preceding privacy check persisted the hidden layout.
        precondition(privacy.privacy)
        privacy.setPrivacy(false,now:now)
        func waitForReport() async throws -> SpendRow {
            for _ in 0..<200 {
                if let row=privacy.spending.report?.rows.first {return row}
                try await Task.sleep(for:.milliseconds(10))
            }
            throw CocoaError(.fileReadUnknown)
        }
        privacy.snapshot=try Sample.history(at:now,count:1,tools:[0])
        privacy.spending.refresh(privacy,now:now)
        let under=try await waitForReport()
        precondition(under.state == .within && delivered.isEmpty)
        privacy.setPrivacy(true,now:now)
        precondition(privacy.spending.report==nil)
        privacy.snapshot=source
        privacy.spending.refresh(privacy,now:ahead)
        precondition(privacy.spending.report==nil && delivered.isEmpty && prefs.object(forKey:SpendMonitor.sentKey)==nil)
        privacy.setPrivacy(false,now:ahead)
        let crossed=try await waitForReport()
        precondition(crossed.state == .over && delivered.count==1 && delivered.first?.map(\.unit)==[.day])
        precondition(prefs.stringArray(forKey:SpendMonitor.sentKey)==delivered[0].map(\.key))
        privacy.spending.refresh(privacy,now:ahead)
        privacy.setPrivacy(true,now:ahead)
        privacy.setPrivacy(false,now:ahead)
        let repeated=try await waitForReport()
        precondition(repeated.state == .over && delivered.count==1)
        print("PASS no delivery while hidden, immediate recalculation, one budget alert across refresh and repeated privacy switches")
        let zone=TimeZone.autoupdatingCurrent.identifier
        defer {setenv("TZ",zone,1);NSTimeZone.resetSystemTimeZone()}
        setenv("TZ","Asia/Singapore",1);NSTimeZone.resetSystemTimeZone()
        let capture=d(3,4)
        let east=try Sample.history(at:capture,count:1000,tools:[0])
        setenv("TZ","America/Los_Angeles",1);NSTimeZone.resetSystemTimeZone()
        precondition(!east.usesCurrentZone && SpendWindow.label(capture)=="2026-03-03")
        let local=try SpendingReport(book:book,windows:SpendWindow.windows(capture),snapshot:east,pricing:price,incomplete:[])
        let all=Double(east.history)/1_000_000
        precondition(east.slice(0,1).count<1000 && local.rows[0].complete && abs(local.rows[0].known-all)<1e-9)
        precondition(SpendWindow.windows(d(3,8))[1].bounds.upperBound.timeIntervalSince(SpendWindow.windows(d(3,8))[1].bounds.lowerBound)==167*3600)
        print("PASS time zone change regroups frozen events, 167-hour week remains seven civil days")
    }

    static func checkClockRollback(now:Date,price:LocalPricing) async throws {
        let suite="SpendingRollback-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        var book=SpendingBook()
        book.limits=SpendingLimits(basis:.equivalent,currency:"USD",day:"0.0002",week:"0.0002",month:"0.0002",notify:true)
        precondition(book.save(prefs))
        prefs.set(price.data,forKey:LocalPricing.preferenceKey)
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        var sent=[SpendingReport.Alert]()
        model.spending.captureAlerts={sent.append(contentsOf:$0)}
        // Five consecutive minutes. Four had arrived when the reader ran.
        // Keep both the capture and revisions frozen while the clock catches up.
        let later=try Sample.history(at:now.addingTimeInterval(120),count:5,tools:[0])
        model.snapshot=Snapshot(later.readings,now:now)
        func check(_ time:Date,count:Int,notices:Int) async throws {
            model.spending.refresh(model,now:time)
            for _ in 0..<200 where model.spending.report==nil {try await Task.sleep(for:.milliseconds(10))}
            precondition(sent.count==notices,"Clock rollback sent a premature or repeated budget alert")
            let next=model.snapshot.events.map(\.row.date).filter {
                $0>time && $0<=model.snapshot.captured && calendar.isDate($0,inSameDayAs:time)
            }.min()
            precondition(model.spending.nextEvent==next)
            let direct=try SpendingReport(book:book,windows:SpendWindow.windows(time),snapshot:model.snapshot,pricing:price,incomplete:[])
            for report in [direct,model.spending.report!] {
                precondition(report.rows.count==3)
                for row in report.rows {
                    precondition(row.coverage == .estimate(priced:count,records:count))
                    let tokens=count*100+count*(count-1)/2
                    precondition(abs(row.known-Double(tokens)/1_000_000)<1e-12)
                }
            }
        }
        let yesterday=calendar.date(byAdding:.day,value:-1,to:now)!
        try await check(yesterday,count:0,notices:0)
        try await check(now.addingTimeInterval(-180),count:1,notices:0)
        try await check(now.addingTimeInterval(-121),count:1,notices:0)
        precondition(model.spending.report?.rows.first?.window.asOf==now.addingTimeInterval(-180))
        try await check(now.addingTimeInterval(-120),count:2,notices:3)
        try await check(now.addingTimeInterval(-181),count:0,notices:3)
        try await check(now,count:4,notices:3)
        try await check(later.captured,count:4,notices:3)
        model.snapshot=later
        try await check(later.captured,count:5,notices:3)
        var paid=book
        paid.limits?.basis = .paid
        precondition(paid.add(Payment(day:SpendWindow.label(now),currency:"USD",amount:"4",tool:""),now:now))
        let charges=try SpendingReport(book:paid,windows:SpendWindow.windows(now.addingTimeInterval(-181)),
            snapshot:later,pricing:nil,incomplete:[])
        precondition(charges.rows.allSatisfy{$0.known==4 && $0.coverage == .payments(1)})
        print("PASS same-day and previous-day rollback, inclusive cutoff, catch-up without a rescan, one alert per period and civil payment dates")
    }

    static func checkThreshold(now:Date) async throws {
        let suite="SpendingThreshold-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        var book=SpendingBook()
        book.limits=SpendingLimits(basis:.equivalent,currency:"USD",day:"5",notify:true)
        precondition(book.save(prefs))
        func snapshot(_ count:Int) throws -> Snapshot {
            var ledger=Ledger()
            let usage=(0..<count).map { i in
                Usage(id:"record-\(i)",date:now,project:"demo",session:"sample",model:i==0 ? "gpt-5":"gpt-5-mini",
                      total:1_000_000,cached:0,written:0,output:0)
            }
            try ledger.merge(ParseReport(rows:usage),from:.codex)
            var readings=clients.map{Reading(tool:$0,files:1)}
            readings[0].rows=ledger.previewRows.map{MeasureRow($0,DisplayNames())}
            readings[0].total=1_000_000*count
            return Snapshot(readings,now:now)
        }
        func price(_ amount:Double) throws -> LocalPricing {
            try LocalPricing.adding(to:nil,currency:"USD",model:"gpt-5",since:"2020-01-01",
                                    input:amount,cacheRead:0,cacheWrite:0,output:0)
        }
        let partial=try snapshot(2),complete=try snapshot(1),windows=SpendWindow.windows(now)
        for (rate,expected) in [(4.99,SpendRow.Status.incomplete),(5,.reached),(5.01,.over)] {
            let report=try SpendingReport(book:book,windows:windows,snapshot:partial,pricing:price(rate),incomplete:[])
            let row=report.rows[0]
            precondition(row.coverage == .estimate(priced:1,records:2))
            precondition(row.state==expected && row.known==rate && !row.complete && row.projection==nil)
            let alerts=report.alerts(excluding:[])
            precondition(alerts.count==(rate<5 ? 0:1) && report.alerts(excluding:Set(alerts.map(\.key))).isEmpty)
        }
        var zero=book
        zero.limits?.day="0"
        for source in [partial,complete] {
            let free=try SpendingReport(book:zero,windows:windows,snapshot:source,pricing:price(0),incomplete:[])
            let unknown=try SpendingReport(book:zero,windows:windows,snapshot:source,pricing:nil,incomplete:[])
            precondition(free.alerts(excluding:[]).isEmpty && unknown.alerts(excluding:[]).isEmpty)
            precondition(unknown.rows[0].state == .incomplete)
        }
        let key=LocalPricing.preferenceKey,old=Data("broken".utf8)
        func makeModel()->Model {
            Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        }
        let file=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString+".json")
        defer {try? FileManager.default.removeItem(at:file)}
        let atLimit=try price(5),other=try price(7)
        // A missing table permits ordinary edits. A present but unreadable
        // table must never be treated as a new, empty one by any editor.
        precondition(prefs.object(forKey:key)==nil)
        let editor=makeModel()
        editor.savePricing(other)
        precondition(prefs.data(forKey:key)==other.data && editor.priceUpdates.customCurrency=="USD")
        editor.savePricing(atLimit)
        precondition(prefs.data(forKey:key)==atLimit.data)
        editor.savePricing(nil)
        precondition(prefs.object(forKey:key)==nil && editor.priceUpdates.customCurrency==nil)
        try atLimit.data.write(to:file)
        for wrongType in [false,true] {
            if wrongType {prefs.set("wrong type",forKey:key)} else {prefs.set(old,forKey:key)}
            let model=makeModel()
            let revision=model.ui.pricingRevision
            let original=SavedRates(LocalPricing.savedRates(in:prefs))
            precondition(original.needsRecovery && original.book==nil)
            func intact()->Bool {
                let unchanged=wrongType ? prefs.string(forKey:key)=="wrong type":prefs.data(forKey:key)==old
                return unchanged && model.ui.pricingRevision==revision && model.priceUpdates.customCurrency==nil
            }
            precondition(!model.savePricing(other) && intact(),"An ordinary rate edit overwrote unreadable custom rates")
            precondition(!model.savePricing(nil,replacing:original) && intact(),"An ordinary rate removal erased unreadable custom rates")
            let staged=try await RateReplacement(file:file,model:model)
            precondition(intact() && staged.confirm(model) && prefs.data(forKey:key)==atLimit.data)
            precondition(!staged.confirm(model) && SpendingBook.load(prefs)==book)
            model.savePricing(nil)
            precondition(prefs.object(forKey:key)==nil)
        }
        print("PASS missing and valid rates editable, unreadable bytes and wrong preference types require confirmed recovery")
        // Non-Data values all appear as empty Data to the pricing decoder.
        // A pending recovery must still notice a changed value or type.
        let conflicts:[(Any,Any)]=[
            ("first","second"),("first",Data()),(Data(),"second"),(1,true),
            (["rates":[1,2]],["rates":[1,3]])
        ]
        for (initial,later) in conflicts {
            prefs.set(initial,forKey:key)
            let owner=makeModel()
            let revision=owner.ui.pricingRevision
            let pending=try await RateReplacement(file:file,model:owner)
            // Defaults coalesces an in-place 1 → true write as equal. Simulate
            // replacement of the preference and verify its actual type first.
            prefs.removeObject(forKey:key)
            prefs.set(later,forKey:key)
            func encoded(_ value:Any)throws->Data {
                try PropertyListSerialization.data(fromPropertyList:value,format:.binary,options:0)
            }
            let before=try encoded(initial),after=try encoded(later)
            let stored=try encoded(prefs.object(forKey:key)!)
            precondition(before != after && stored==after,"The fixture must actually change the stored preference")
            precondition(!pending.confirm(owner),"Stale recovery overwrote a changed, unreadable preference")
            let preserved=try encoded(prefs.object(forKey:key)!)
            precondition(preserved==after)
            precondition(owner.ui.pricingRevision==revision && owner.priceUpdates.customCurrency==nil)
            let current=try await RateReplacement(file:file,model:owner)
            precondition(current.confirm(owner) && prefs.data(forKey:key)==atLimit.data)
            precondition(SpendingBook.load(prefs)==book)
        }
        print("PASS recovery requires the same original preference type and contents")
        prefs.set(old,forKey:key)
        let model=makeModel()
        try old.write(to:file)
        do {_=try await RateReplacement(file:file,model:model);preconditionFailure("Invalid rates staged")}
        catch {precondition(prefs.data(forKey:key)==old)}
        try atLimit.data.write(to:file)
        let cancelled=try await RateReplacement(file:file,model:model)
        precondition(cancelled.table.rateCount==1 && prefs.data(forKey:key)==old)
        prefs.set(other.data,forKey:key)
        precondition(!cancelled.confirm(model) && prefs.data(forKey:key)==other.data)
        prefs.set(old,forKey:key)
        let checked=try await RateReplacement(file:file,model:model)
        try old.write(to:file)
        precondition(checked.confirm(model) && !cancelled.confirm(model) && SpendingBook.load(prefs)==book)
        model.snapshot=partial
        func refresh() async throws {
            model.spending.refresh(model,now:now)
            for _ in 0..<200 where model.spending.report==nil {try await Task.sleep(for:.milliseconds(10))}
            precondition(model.spending.report?.rows.first?.state == .reached)
        }
        var notices=0
        model.spending.captureAlerts={notices+=$0.count}
        model.spending.capturePermission = .denied
        try await refresh()
        precondition(notices==0 && model.spending.notice != nil && prefs.object(forKey:SpendMonitor.sentKey)==nil)
        model.spending.capturePermission = .authorized
        let prior=(0..<96).map{"prior-\($0)"}
        prefs.set(prior,forKey:SpendMonitor.sentKey)
        model.spending.captureAlerts={batch in
            precondition(prefs.stringArray(forKey:SpendMonitor.sentKey)==Array((prior+batch.map(\.key)).suffix(96)))
            throw CocoaError(.fileWriteUnknown)
        }
        precondition(model.spending.save(book,model:model))
        try await refresh()
        precondition(model.spending.notice != nil && prefs.stringArray(forKey:SpendMonitor.sentKey)==prior)
        model.spending.captureAlerts={_ in
            prefs.removeObject(forKey:SpendMonitor.sentKey)
            throw CocoaError(.fileWriteUnknown)
        }
        precondition(model.spending.save(book,model:model))
        try await refresh()
        precondition(model.spending.notice != nil && prefs.object(forKey:SpendMonitor.sentKey)==nil)
        model.spending.captureAlerts={notices+=$0.count}
        precondition(model.spending.save(book,model:model))
        try await refresh()
        try await refresh()
        precondition(notices==1 && prefs.stringArray(forKey:SpendMonitor.sentKey)?.count==1)
        print("PASS alert keys reserved before submission, explicit rejection restores history without reviving cleared records")
        print("PASS API 4.99/5/5.01 with unpriced rows, unknown and zero limits, denied then single captured alert")
        print("PASS no subscriptions, corrupt rates, cancel, confirmed bytes, stale confirmation and ledger intact")
    }
}
