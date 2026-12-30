import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum Interval163 {
    static func main() throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance=NSAppearance(named:.aqua)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let c=calendar
        func date(_ year:Int,_ month:Int,_ day:Int,_ hour:Int=0)->Date {
            c.date(from:DateComponents(year:year,month:month,day:day,hour:hour))!
        }
        let now=date(2026,12,25,14)
        let decoder=JSONDecoder(),catalog=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings=clients.map{Reading(tool:$0,files:1)}
        func add(_ when:Date,_ amount:Int) throws {
            let row:[String:Any]=["id":"i"+String(readings[0].rows.count),"provider":clients[0],"session":"s","project":"A","model":"Lab","scope":"test",
                                  "total":amount,"cached":0,"written":0,"output":0,"date":when.timeIntervalSince1970]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[0].rows.append(MeasureRow(entry,catalog))
            readings[0].total+=amount
        }
        func query()throws->PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,
                             report:model.ui.report,names:model.visibleNames)
        }
        try add(date(2024,2,29,9),6)
        try add(date(2025,12,24,9),10)
        try add(date(2025,12,29,23),100)
        try add(date(2026,1,3,23),200)
        try add(date(2026,1,4),300)
        try add(date(2026,12,25,8),400)
        try add(date(2026,12,25,15),500)
        model.snapshot=Snapshot(readings,now:now)
        model.ui.filter=SelectionScope(client:0,model:"Lab")
        let saved=model.ui.filter
        for (choice,days,last) in [(RecentRange.today,1,25),(.last24Hours,2,25),(.week,7,25),(.month,30,25)] {
            precondition(model.showInterval(from:date(2025,12,29),through:date(2026,1,3)))
            choice.select(in:model)
            precondition(choice.matches(model) && model.periodRange.days==days && model.periodRange.lastDay==date(2026,12,last))
            precondition(!model.periodRange.isCustom && model.ui.filter==saved)
        }
        print("PASS recent date choices leave a frozen range and preserve filters")
        precondition(model.showInterval(from:date(2025,12,29,20),through:date(2026,1,3)))
        let start=model.periodRange
        let q=try query()
        precondition(start.isCustom && start.days==6 && model.span==6 && q.count.total==300 && q.rows.count==2)
        precondition(q.plots.bars.count==6 && q.plots.heat.count==6 && q.comparison?.totals.amount.value==10)
        precondition(q.comparison?.prior.start==date(2025,12,23) && q.comparison?.prior.end==start.start)
        model.movePeriod(-1)
        precondition(model.periodRange.endExclusive==start.start)
        model.movePeriod(1)
        precondition(model.periodRange==start && model.ui.filter==saved)
        let state=try JSONDecoder().decode(Layout.self,from:JSONEncoder().encode(model.layout))
        precondition(state.customDays==6 && state.end?.day==3)
        model.jump(rows:q.rows,bounds:start.bounds,client:0,title:"筛选",origin:start)
        model.range(1)
        model.returnFromReport()
        precondition(model.periodRange==start && model.ui.filter==saved)
        model.selectTime(q.plots.bars.first!.interval,title:"12/29")
        model.changePeriod(1,to:now)
        precondition(model.customDays==nil && model.needsTimeReturn)
        model.restoreSelectedTime()
        precondition(model.periodRange==start && !model.needsTimeReturn)
        model.ui.filter.clearTime()
        print("PASS inclusive 6-day cross-year range, equal prior, navigation, layout, report, filter restoration")
        precondition(model.showInterval(from:date(2024,1,1),through:date(2025,1,1)))
        let extended=try query()
        precondition(model.span==367 && extended.count.total==6 && extended.plots.bars.count==13)
        precondition(model.showInterval(from:start.start,through:start.lastDay))
        precondition(!model.showInterval(from:date(2026,2,3),through:date(2026,2,1)))
        precondition(!model.showInterval(from:date(2027,1,1),through:date(2027,1,1)))
        precondition(model.periodRange==start)
        precondition(model.showInterval(from:date(2024,1,1),through:date(2024,12,31)))
        let leap=try query()
        precondition(model.span==366 && leap.plots.bars.count==12 && leap.plots.heat.count==366 && leap.count.total==6)
        precondition(model.showInterval(from:date(2025,12,29),through:date(2026,2,3)))
        let partial=try query()
        precondition(partial.plots.bars.count==3 && partial.plots.heat.count==37)
        precondition(partial.plots.bars.first?.interval.lowerBound==date(2025,12,29))
        precondition(partial.plots.bars.last?.interval.upperBound==date(2026,2,4))
        print("PASS reversed and future rejected. 367 days accepted. Leap year and clipped months correct")
        precondition(model.showInterval(from:now,through:date(2027,1,1)))
        let today=try query()
        precondition(model.span==1 && today.count.total==400 && today.plots.period==0)
        model.snapshot=Snapshot(readings,now:date(2026,12,26,1))
        let previous=try query()
        precondition(model.offset==1 && previous.count.total==900)
        model.latestPeriod()
        precondition(model.offset==0 && model.customDays==1 && model.periodRange.start==date(2026,12,26))
        model.changePeriod(3,to:date(2024,2,1))
        precondition(model.periodRange.start==date(2024,1,1) && model.span==366 && model.customDays==nil)
        model.movePeriod(1)
        precondition(model.periodRange.start==date(2025,1,1) && model.span==365)
        print("PASS inclusive today cutoff, fixed date across midnight, latest and year reset")
        readings[0].skipped=1
        readings[0].issues=["invalid"]
        readings[0].archiveWarnings=date(2026,6,2)...date(2026,6,29)
        model.snapshot=Snapshot(readings,now:now)
        model.changePeriod(3,to:now)
        model.selectTime(date(2026,12,25)..<date(2026,12,26),title:"12/25")
        let clean=try query()
        precondition(!clean.key.incomplete && clean.key.chartIncomplete && clean.visibleComparison(model) != nil)
        print("PASS selected day unaffected by unrelated historical warning, whole chart still flagged")
        for day in [date(2026,3,8),date(2026,11,1)] {
            let span=PeriodRange(index:2,end:day,customDays:1)
            let p=PlotSeries(rows:[],range:span,asOf:now,net:false,sourceIncomplete:false)
            precondition(p.bars.count==c.dateComponents([.hour],from:span.start,to:span.endExclusive).hour)
            print("PASS one-day interval",localText(day,"yyyy/M/d"),p.bars.count,"hours",c.timeZone.identifier)
        }
        if CommandLine.arguments.count>1 {
            let view=NSHostingView(rootView:IntervalEditor(model:model).background(Color.previewPaper))
            view.frame=NSRect(origin:.zero,size:view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            let url=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("interval.png")
            try rep.representation(using:.png,properties:[:])!.write(to:url)
        }
    }
}
