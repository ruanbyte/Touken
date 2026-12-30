import SwiftUI
import Foundation

@main @MainActor enum SubscriptionReview168 {
    static func main() throws {
        let cal=calendar
        func day(_ month:Int,_ day:Int,_ hour:Int=0)->Date {
            cal.date(from:DateComponents(year:2026,month:month,day:day,hour:hour))!
        }
        let name="SubscriptionReview-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        defer {prefs.removePersistentDomain(forName:name)}
        let plan=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:day(1,31))!
        let old=try JSONEncoder().encode(plan)
        precondition(!String(decoding:old,as:UTF8.self).contains("sharedTools"))
        prefs.set([clients[0]:old],forKey:SubscriptionBook.key)
        var book=SubscriptionBook(prefs)
        precondition(book[0]==plan && book.owner(of:0)==0)
        var group=plan
        group.sharedTools=[clients[1],clients[5]]
        precondition(book.set(group,for:0))
        book=SubscriptionBook(prefs)
        precondition(book[0]?.members(primary:0)==[0,1,5] && book.owner(of:5)==0 && book[5]==nil)
        precondition(!book.set(plan,for:5) && !book.set(group,for:3))
        for bad in [[clients[0]],[clients[1],clients[1]],["unknown"]] {
            var invalid=plan
            invalid.sharedTools=bad
            precondition(!book.set(invalid,for:0))
        }
        precondition(book.set(plan,for:2) && book.owner(of:2)==2)
        precondition(book.set(plan,for:0) && book.owner(of:1)==nil)
        precondition(book.set(plan,for:5) && !book.set(group,for:0))
        precondition(book.set(nil,for:5) && book.set(group,for:0))
        precondition(book.set(nil,for:0) && book.owner(of:5)==nil && book[2]==plan)
        let legacy:[String:Data]=[clients[0]:try JSONEncoder().encode(group),clients[1]:old]
        prefs.set(legacy,forKey:SubscriptionBook.key)
        book=SubscriptionBook(prefs)
        precondition(book.conflicts==[clients[1]] && book[0]?.members(primary:0)==[0,5] && book.owner(of:1)==1)
        precondition((prefs.dictionary(forKey:SubscriptionBook.key) as? [String:Data])==legacy)
        precondition(book.set(nil,for:1) && SubscriptionBook(prefs).owner(of:1)==nil)
        print("PASS previous settings, explicit shared plans, collision and release")
        let now=day(3,1,12)
        let original=try Sample.history(at:now,count:3000,tools:[0,1,5,2])
        let request=SubscriptionWindow(plan:group,now:now,previous:false)!
        let past=SubscriptionWindow(plan:group,now:now,previous:true)!
        precondition(request.cycle==day(2,28)..<day(3,31) && request.elapsedDays==2)
        precondition(past.cycle==day(1,31)..<day(2,28) && past.elapsedDays==28)
        let report=try SubscriptionBreakdown(snapshot:original,window:request,members:[0,1,5],net:false,pricing:nil)
        let rows=original.events.filter{$0.client != 2 && $0.row.date>=day(2,28) && $0.row.date<=now}
        precondition(report.usage.total==rows.reduce(0){$0+$1.total} && report.usage.count==rows.count)
        precondition(report.activeDays==2 && report.tools.map(\.client)==[0,1,5] && report.valuation==nil)
        precondition(report.coverage == .estimate(priced:0,records:rows.count))
        precondition(report.tools.reduce(0){$0+$1.usage.total}==report.usage.total)
        let earlier=try SubscriptionBreakdown(snapshot:original,window:past,members:[0,1,5],net:true,pricing:nil)
        precondition(earlier.activeDays==1 && earlier.usage.count>0 && earlier.usage.total==original.events.filter{
            $0.client != 2 && $0.row.date<day(2,28)
        }.reduce(0){$0+$1.total-$1.row.read})
        let after=Snapshot(original.readings,now:day(2,28,12))
        let filtered=try SubscriptionBreakdown(snapshot:after,window:request,members:[0],net:false,pricing:nil)
        precondition(filtered.usage.count==rows.filter{$0.client==0 && $0.row.date<=after.captured}.count)
        let empty=try SubscriptionBreakdown(snapshot:original,window:request,members:[4],net:false,pricing:nil)
        precondition(empty.activeDays==0 && empty.usage.display=="—")
        let raw=Data(#"{"currency":"USD","rates":[{"model":"Sample","since":"2025-10-01","input":1,"cacheWrite":1,"cacheRead":1,"output":1}],"bills":[{"memo":"PRIVATE"}]}"#.utf8)
        let pricing=try LocalPricing(data:raw)
        precondition(!String(decoding:pricing.data,as:UTF8.self).contains("PRIVATE"))
        let blank=try RateInput.parse(" ")
        let comma=try RateInput.parse("0,000002",locale:Locale(identifier:"fr_FR"))
        let zero=try RateInput.parse("0")
        precondition(blank==nil && zero==0 && comma==0.000002)
        for bad in ["1,000","1e-3","-1","0.0000000001","1.2.3","0\n"] {
            do {_=try RateInput.parse(bad,locale:Locale(identifier:"en_US"));preconditionFailure("Invalid number accepted")}
            catch is RateInput.Problem {}
        }
        let initial=RateInput(input:"1",output:"2",read:"0",write:"")
        let manual=try initial.add(to:nil,model:"Sample",currency:"USD",since:day(2,28))
        precondition(manual.lines.first?.cacheRead==0 && manual.lines.first?.cacheWrite==nil)
        precondition(manual.lines.first?.since==String(ISO8601DateFormatter().string(from:day(2,28)).prefix(10)))
        let temp=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString+".json")
        let link=temp.appendingPathExtension("link")
        try raw.write(to:temp,options:.withoutOverwriting)
        defer {try? FileManager.default.removeItem(at:temp)}
        let loaded=try LocalPricing.read(temp)
        precondition(loaded.data==pricing.data)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:temp)
        defer {try? FileManager.default.removeItem(at:link)}
        do {_=try LocalPricing.read(link);preconditionFailure("Link accepted")} catch {}
        print("PASS user-entered rates, money locale, UTC dates and regular-file-only import")
        let priced=try SubscriptionBreakdown(snapshot:original,window:request,members:[0,1,5],net:true,pricing:pricing)
        precondition(priced.usage.total==report.usage.total-5*rows.count)
        precondition(priced.coverage == .estimate(priced:rows.count,records:rows.count))
        let foreign=try LocalPricing.adding(to:nil,currency:"CNY",model:"Different",since:"2020-01-01",
                                           input:1,cacheRead:1,cacheWrite:1,output:1)
        let uncovered=try SubscriptionBreakdown(snapshot:original,window:request,members:[0,1,5],net:true,pricing:foreign)
        precondition(uncovered.coverage == .estimate(priced:0,records:rows.count) && uncovered.valuation?.equivalent==nil)
        precondition(group.currency=="USD" && foreign.currency=="CNY")
        precondition(abs((priced.valuation?.equivalent ?? -1)-Double(report.usage.total)/1_000_000)<0.000000001)
        print("PASS active days distinct across tools, half-open months, no future usage, net-independent valuation")
        let rewind=day(3,1,11)
        let rewound=SubscriptionWindow(plan:group,now:rewind,previous:false)!
        let partial=try SubscriptionBreakdown(snapshot:original,window:rewound,members:[0,1,5],net:false,pricing:pricing)
        let eligible=rows.filter{$0.row.date<=rewind}
        precondition(!eligible.isEmpty && eligible.count<rows.count && eligible.contains{$0.row.date==rewind})
        precondition(partial.usage.count==eligible.count && partial.usage.total==eligible.reduce(0){$0+$1.total})
        precondition(abs((partial.valuation?.equivalent ?? -1)-Double(partial.usage.total)/1_000_000)<0.000000001)
        precondition(partial.billing.reduce(0){$0+$1.usage.total}==partial.usage.total)
        print("PASS subscription usage and cost respect same-day clock rollback through the exact event")
        func analysisKey(_ snapshot:Snapshot,_ date:Date)->SubscriptionReview.Key {
            let window=SubscriptionWindow(plan:group,now:date,previous:false)!
            return SubscriptionReview.Key(snapshot:snapshot,window:window,members:[0,1,5],net:false,revision:0)
        }
        let initialKey=analysisKey(original,now)
        let idle=now.addingTimeInterval(60)
        let checked=Snapshot(original.readings,now:idle,previous:original)
        precondition(initialKey==analysisKey(checked,idle))
        var updated=original.readings
        updated[2]=Reading(tool:clients[2])
        precondition(initialKey==analysisKey(Snapshot(updated,now:idle),idle))
        updated[0]=Reading(tool:clients[0])
        precondition(initialKey != analysisKey(Snapshot(updated,now:idle),idle))
        let beforeEvent=rewind.addingTimeInterval(-1)
        let justBefore=analysisKey(original,beforeEvent)
        precondition(justBefore==analysisKey(original,rewind.addingTimeInterval(-2)))
        precondition(justBefore != analysisKey(original,rewind))
        let fast=Snapshot(original.readings,now:beforeEvent)
        let caughtUp=Snapshot(original.readings,now:rewind)
        precondition(analysisKey(fast,now) != analysisKey(caughtUp,now))
        print("PASS idle ticks and unrelated sources retain results, included events and member edits invalidate them")
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        let key=LocalPricing.preferenceKey
        let blankRates=SavedRates(LocalPricing.savedRates(in:prefs))
        precondition(blankRates.book==nil && !blankRates.needsRecovery)
        prefs.set(raw,forKey:key)
        let imported=SavedRates(LocalPricing.savedRates(in:prefs))
        precondition(!imported.needsRecovery && imported.book?.data==pricing.data && raw != pricing.data)
        precondition(!model.savePricing(manual,replacing:blankRates) && prefs.data(forKey:key)==raw)
        precondition(model.savePricing(manual,replacing:imported) && prefs.data(forKey:key)==manual.data)
        precondition(!model.savePricing(nil,replacing:imported) && prefs.data(forKey:key)==manual.data)
        let current=SavedRates(LocalPricing.savedRates(in:prefs))
        precondition(model.savePricing(nil,replacing:current) && prefs.object(forKey:key)==nil)
        print("PASS original import bytes accepted, stale add and stale removal leave newer rates intact")
        model.snapshot=original
        model.settings=true
        model.privacy=true
        precondition(!group.openCycle(5,model:model,now:now,previous:true))
        model.privacy=false
        precondition(!group.openCycle(5,model:model,now:rewind,previous:false) && model.settings)
        precondition(group.openCycle(5,model:model,now:now,previous:true))
        precondition(model.ui.filter==SelectionScope(client:5) && model.periodRange.bounds==past.cycle)
        precondition(!model.settings && model.ui.subscription?.followsToday==false)
        print("PASS selected member drilldown and privacy protection")
    }
}
