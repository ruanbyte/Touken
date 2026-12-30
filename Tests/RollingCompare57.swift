import Foundation
import UsageCore

// Keep clock-boundary probes isolated from the user's time zone.
@main @MainActor enum RollingCompare57 {
    static func main() throws {
        let args=CommandLine.arguments
        if args.count != 3 || args[1] != "--clock" {
            for zone in ["America/Los_Angeles","Asia/Singapore"] {
                let job=Process()
                job.executableURL=URL(fileURLWithPath:args[0])
                job.arguments=["--clock",zone]
                job.environment=ProcessInfo.processInfo.environment.merging(["TZ":zone]) {_,next in next}
                try job.run()
                job.waitUntilExit()
                precondition(job.terminationReason == .exit && job.terminationStatus == 0)
            }
            return
        }
        precondition(calendar.timeZone.identifier==args[2])
        for (month,day,hour,minute) in [(3,9,0,5),(11,1,23,30),(12,28,0,0)] {
            let end=calendar.date(from:DateComponents(year:2026,month:month,day:day,hour:hour,minute:minute))!
            let model=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
            let decoder=JSONDecoder(),catalog=DisplayNames()
            decoder.dateDecodingStrategy = .secondsSince1970
            var readers=clients.map{Reading(tool:$0,files:1)}
            // The exact middle boundary belongs only to the previous period.
            for (index,seconds) in [-172800,-172799,-87600,-86400,-86399,-1200,0].enumerated() {
                let total=1<<index
                let row:[String:Any]=["provider":clients[0],"id":"r\(index)","scope":"fixture",
                    "session":"S","project":"P","model":"M","date":end.addingTimeInterval(Double(seconds)).timeIntervalSince1970,
                    "total":total,"output":0,"cached":0,"written":0]
                let item=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
                readers[0].rows.append(MeasureRow(item,catalog))
                readers[0].total += total
            }
            model.snapshot=Snapshot(readers,now:end)
            RecentRange.last24Hours.select(in:model)
            let key=QueryKey(model)
            let query=try PreviewQuery(key:key,snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
            let c=query.comparison!
            precondition(c.current.bounds==key.period.bounds && c.prior.bounds.upperBound==c.current.start)
            precondition(c.current.end.timeIntervalSince(c.current.start)==86400 && c.prior.end.timeIntervalSince(c.prior.start)==86400)
            precondition(c.current.includes(end) && !c.current.includes(end.addingTimeInterval(-86400)))
            precondition(c.prior.includes(end.addingTimeInterval(-86400)) && !c.prior.includes(end.addingTimeInterval(-172800)))
            precondition(query.count.total==112 && c.totals.amount.value==14 && c.sparseCaption==nil)
            let bars=query.plots.bars
            precondition(bars.count==24 && bars.map(\.id)==query.ranks.dates)
            precondition(bars.allSatisfy{$0.interval.upperBound.timeIntervalSince($0.interval.lowerBound)==3600})
            precondition(query.analytics.timeline.bins.map(\.interval)==bars.map(\.interval))
            precondition(query.analytics.timeline.columns.reduce(0){$0+$1.amount.value}==112)
            precondition(bars.reduce(0){$0+$1.amount.total}==112 && bars.first?.amount.total==16 && bars.last?.amount.total==96)
            precondition(model.data().count==3 && model.data(prior:true).count==3)
            let dates=CompareDates(key.period,now:end)
            let comparison=try DateComparison(snapshot:model.snapshot,scope:key.scope,net:false,dates:dates,gap:false)
            precondition(comparison.change==98 && comparison.selected.total==112 && comparison.reference.total==14)
            let older=try dates.windows(at:end.addingTimeInterval(-12))
            precondition(older.selected.end.timeIntervalSince(older.selected.start)==86400 && older.selected.start==older.reference.end)
            let bucket=end.addingTimeInterval(-1800)..<key.period.endExclusive
            model.selectTime(bucket,title:"sample")
            let selected=QueryKey(model)
            let detail=try DateComparison(snapshot:model.snapshot,scope:selected.scope,net:false,dates:dates.followingChart(selected),gap:false)
            precondition(detail.selected.total==96 && detail.reference.total==12)
            model.ui.filter.clearTime()
            model.range(PeriodRange.last24HoursIndex,1)
            precondition(model.periodRange.bounds==c.prior.bounds)
            RecentRange.today.select(in:model)
            let today=PeriodComparison.windows(key:QueryKey(model),asOf:end)!
            precondition(today.current.start==calendar.startOfDay(for:end) && !today.current.elapsed)
            precondition(today.prior.start==calendar.date(byAdding:.day,value:-1,to:today.current.start)!)
            print("PASS 24-hour comparisons, chart slice, prior block and Today",args[2],month,day)
        }
    }
}
