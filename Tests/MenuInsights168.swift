import Foundation
import UsageCore

@main @MainActor enum MenuInsights168 {
    static func main() throws {
        let cal=calendar
        func civil(_ year:Int,_ month:Int,_ day:Int,_ hour:Int=12,_ minute:Int=0)->Date {
            cal.date(from:DateComponents(year:year,month:month,day:day,hour:hour,minute:minute))!
        }
        let now=civil(2026,3,31),names=DisplayNames(),decoder=JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let price=try LocalPricing(data:Data(#"{"currency":"USD","rates":[{"model":"demo","since":"2020-01-01","input":5,"cacheRead":1.2}]}"#.utf8))
        var readings=clients.map{Reading(tool:$0,files:1)}
        func add(_ at:Date,_ amount:Int,_ tool:Int=0,session:String="session",cached:Int?=0,
                 model:String="demo",archive:Bool=false,cumulative:Bool=false) throws {
            var value:[String:Any]=["id":"r\(tool)-\(readings[tool].rows.count)","scope":"fixture","provider":clients[tool],
                                    "project":"sample","session":session,"date":at.timeIntervalSince1970,
                                    "model":model,"total":amount,"output":0,"written":0]
            if let cached {value["cached"]=cached}
            if cumulative {value["series"]="counter"}
            let row=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:value))
            readings[tool].rows.append(MeasureRow(row,names,archiveTime:archive))
            readings[tool].total+=amount
        }
        func query(_ period:Int=0,_ tool:Int?=0,net:Bool=false,at:Date?=nil)->MenuQuery {
            MenuQuery(capture:at ?? now,period:period,client:tool,net:net,privacyEpoch:0)
        }
        func read(_ q:MenuQuery,book:LocalPricing?=nil,incomplete:Bool=false,gap:Bool=false)->MenuInsights {
            let snapshot=Snapshot(readings,now:q.capture)
            let menu=MenuDataset(snapshot:snapshot,query:q)!
            return MenuInsights(snapshot:snapshot,query:q,events:menu.events,pricing:book,
                                incomplete:incomplete,comparisonIncomplete:gap)
        }
        try add(now,800_000,cached:200_000)
        try add(now.addingTimeInterval(-900),400_000)
        try add(now.addingTimeInterval(1),6_000_000)
        try add(now,30,1)
        precondition(read(query()).change==nil && read(query()).price==nil)
        try add(civil(2026,3,30),1_000_000)
        // Yesterday’s last second contributes to gross usage even at noon
        // today. It was entirely a cache read, so net usage stays level.
        let today=civil(2026,3,31,0)
        try add(today-1,5_000_000,cached:5_000_000)
        let reference=civil(2026,3,30,0)..<today
        for time in [today,now,today+86399] {
            precondition(MenuInsights.reference(query(at:time))==reference)
        }
        let gross=read(query(),book:price),net=read(query(net:true),book:price)
        precondition(gross.change=="较昨日全天 −"+menuPercent(0.8) && net.change=="与昨日全天持平")
        precondition(gross.price=="API 费用估算 USD "+spendAmount(5.24) && gross.price==net.price)
        precondition(gross.compactPrice=="≈USD "+5.24.formatted(.number) && gross.priceHelp.contains("2/2"))
        precondition(gross.priceHelp.contains("本机价表") && gross.priceHelp.contains("不计入实付"))
        precondition(gross.recent.map(\.total)==[800_000,400_000] && gross.recentCount(at:now)==1)
        precondition(read(query(0,nil)).recentCount(at:now)==2)
        precondition(gross.recentCount(at:now.addingTimeInterval(-1))==nil)
        precondition(gross.recentCount(at:now.addingTimeInterval(899))==1 && gross.recentCount(at:now.addingTimeInterval(900))==nil)
        precondition(gross.shortRecentTitle(at:now.addingTimeInterval(59)) && !gross.shortRecentTitle(at:now.addingTimeInterval(60)))
        precondition(gross.recentLabel=="11:45–12:00 · 1 个活跃会话")
        precondition(gross.recentBounds.contains(now) && gross.recentBounds.lowerBound==now.addingTimeInterval(-900))
        let gaps=read(query(),book:price,incomplete:true)
        precondition(gaps.change==nil && gaps.recentCount(at:now)==nil && gaps.price!.hasPrefix("已知"))
        let recorded=MenuDataset(snapshot:Snapshot(readings,now:now),query:query(),incomplete:true,comparisonIncomplete:true,recordedOnly:true)!
        precondition(recorded.insights.change=="已记录 · "+gross.change! && recorded.insights.recentCount(at:now)==nil)
        let earlier=read(query(),book:price,gap:true)
        precondition(earlier.change==nil && earlier.price==gross.price && earlier.recentCount(at:now)==1)
        print("PASS full yesterday through its last second, tool scope, future rows, gross and net, independent pricing and prior gaps")

        try add(now.addingTimeInterval(-901),100,session:"outside",model:"unpriced")
        try add(now.addingTimeInterval(-61),100,session:"archive",archive:true)
        try add(now.addingTimeInterval(-62),100,session:"counter",cumulative:true)
        try add(now.addingTimeInterval(-63),100,session:"—",cached:nil)
        try add(now.addingTimeInterval(-64),0,session:"zero")
        let partial=read(query(),book:price)
        precondition(partial.recent.map(\.id)==gross.recent.map(\.id) && partial.recentCount(at:now)==1)
        precondition(partial.price!.hasPrefix("已知") && partial.compactPrice!.hasPrefix("≥USD "))
        precondition(partial.change==nil && partial.priceHelp.contains("归档") && partial.priceHelp.contains("累计"))
        let tiny=try LocalPricing(data:Data(#"{"currency":"EUR","rates":[{"model":"demo","since":"2020-01-01","input":0.0000001,"cacheRead":0}]}"#.utf8))
        let mark=MenuInsights.compactPrice(gross.recent,pricing:tiny,incomplete:false)
        precondition(mark?.hasPrefix("≈EUR ")==true && mark != "≈EUR 0")
        let none=try LocalPricing(data:Data(#"{"currency":"EUR","rates":[{"model":"other","since":"2020-01-01","input":1}]}"#.utf8))
        let noRate=read(query(),book:none)
        precondition(noRate.compactPrice==nil && noRate.price=="API 费用估算 —")
        print("PASS duplicate sessions, archive and cumulative exclusion, partial pricing, tiny and absent rates")
        func lines(_ style:Int,_ height:CGFloat=22,price:String?=nil,recent:Int?=nil)->[String] {
            MenuLabel.lines(style:style,usage:"42K",quota:"80%",showQuota:true,height:height,price:price,recent:recent)
        }
        precondition(lines(4)==["42K","80%"] && lines(5)==["—"])
        precondition(lines(5,price:gross.compactPrice)==[gross.compactPrice!])
        precondition(lines(6,price:partial.compactPrice)==["42K",partial.compactPrice!])
        precondition(lines(6,18,price:gross.compactPrice)==["42K · "+gross.compactPrice!])
        precondition(lines(7,recent:gross.recentCount(at:now))==["42K","会话 1"])
        precondition(lines(7,recent:gross.recentCount(at:now.addingTimeInterval(900)))==["42K"])
        print("PASS legacy label, compact price styles, short menu row and expired session fallback")

        readings=clients.map{Reading(tool:$0,files:1)}
        try add(now,120)
        try add(civil(2026,3,24),100)
        try add(civil(2026,3,24,12,1),200)
        try add(civil(2026,3,1),840)
        try add(civil(2026,3,1,12,1),400)
        precondition(read(query(1)).change=="较上期 −"+menuPercent(0.6)) // 120 vs 300
        precondition(read(query(2)).change=="较上期 −"+menuPercent(0.661)) // 420 vs 1,240
        try add(civil(2026,3,24,10),1,cached:nil)
        precondition(read(query(1,net:true)).change==nil)
        let leap=civil(2024,2,29),march=civil(2024,3,1)
        let previousYear=civil(2023,1,1,0)
        precondition(MenuInsights.reference(query(3,at:leap))==(previousYear..<civil(2023,3,1,0)))
        precondition(MenuInsights.reference(query(3,at:march))==(previousYear..<civil(2023,3,2,0)))
        let late=civil(2026,4,2,23,59),early=late.addingTimeInterval(120)
        try add(late,100)
        precondition(read(query(at:late)).recentCount(at:early)==nil)
        let overnight=read(query(1,at:early))
        precondition(read(query(at:early)).recent.isEmpty && overnight.recent.isEmpty && overnight.recentCount(at:early)==nil)
        precondition(overnight.recentBounds.lowerBound==cal.startOfDay(for:early))
        print("PASS week, month, missing cache, year-to-date alignment and date rollover")

        // The live cutoff is inclusive. At midnight the current day has
        // one representable instant in the frozen report, not zero days.
        let midnight=civil(2026,4,3,0)
        try add(midnight,200)
        precondition(read(query(at:midnight)).change=="较昨日全天 +"+menuPercent(1))
        try add(midnight,100,1)
        try add(midnight,300,session:"—")
        try add(midnight,400,session:"summary",cumulative:true)
        try add(midnight,500,session:"page",archive:true)
        try add(midnight.addingTimeInterval(1),600)
        let app=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        app.snapshot=Snapshot(readings,now:midnight)
        let day=MenuDataset(snapshot:app.snapshot,query:query(at:midnight))!
        let week=read(query(1,at:early))
        precondition(!week.shortRecentTitle(at:early) && week.recentLabel=="00:00–00:01 · 1 个活跃会话")
        precondition(week.recent.map(\.total)==[600,200])
        app.revealRecentUsage(day)
        let report=app.ui.report!
        precondition(app.ui.page == .sessions && report.rows.map(\.total)==[200])
        precondition(report.bounds.lowerBound==midnight && report.bounds.contains(midnight))
        let refreshed=Snapshot(readings,now:early)
        precondition(!report.hasChanges(in:refreshed))
        precondition(report.candidates(in:refreshed).filter{report.includes($0,at:early)}.map(\.total)==[200])
        print("PASS menu recent usage opens and reloads exactly the eligible midnight record")
    }
}
