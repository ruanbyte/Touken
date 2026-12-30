import Foundation
import UsageCore

@main @MainActor enum Period168 {
    static func main() throws {
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        func date(_ d:Int,_ h:Int=0,_ minute:Int=0)->Date {
            calendar.date(from:DateComponents(year:2026,month:12,day:d,hour:h,minute:minute))!
        }
        var readings=clients.map{Reading(tool:$0,files:1)}
        let names=DisplayNames(), decoder=JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        func add(_ when:Date,_ total:Int,_ client:Int=1,project:String="P",engine:String="Sample",archive:Bool=false) throws {
            let uid="p"+String(client)+"-"+String(readings[client].rows.count)
            let row:[String:Any]=["id":uid,"provider":clients[client],"scope":"fixture","project":project,"session":uid,
                                  "date":when.timeIntervalSince1970,"total":total,"written":0,"cached":0,"output":0,"model":engine]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[client].rows.append(MeasureRow(entry,names,archiveTime:archive))
            readings[client].total+=total
        }
        func query(reusing previous:PreviewQuery?=nil) throws ->PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames,reusing:previous)
        }
        func civil(_ y:Int,_ month:Int,_ day:Int,_ hour:Int=0,_ minute:Int=0)->Date {
            calendar.date(from:DateComponents(year:y,month:month,day:day,hour:hour,minute:minute))!
        }
        // The production calendar follows the process time zone. Isolate each
        // fixture in a child so the test never changes the Mac's time zone.
        let args=CommandLine.arguments
        if args.count==3, args[1]=="--clock" {
            let zone=args[2], fold=zone=="America/Los_Angeles"
            precondition(calendar.timeZone.identifier==zone)
            let yesterday=civil(2026,11,1), today=civil(2026,11,2)
            for minutes in [15,75,135] {
                try add(yesterday.addingTimeInterval(Double(minutes*60)),100)
            }
            try add(civil(2026,11,2,0,15),100)
            try add(civil(2026,11,2,1,15),100)
            try add(civil(2026,12,1,0,15),100)
            try add(civil(2026,3,8,1,15),100)
            try add(civil(2026,3,8,3,15),900)
            try add(civil(2026,3,9,1,15),100)
            try add(civil(2026,3,9,2,15),100)
            m.snapshot=Snapshot(readings,now:civil(2026,11,2,11))
            m.range(0)
            func checkMidnight(_ start:Date) throws {
                m.selectTime(start..<start.addingTimeInterval(3600),title:"00")
                let q=try query(), c=q.visibleComparison(m)!
                precondition(q.count.total==100 && c.totals.amount.value==100)
                precondition(c.prior.start==yesterday && c.prior.end==yesterday.addingTimeInterval(3600))
                m.ui.filter.clearTime()
            }
            try checkMidnight(today)
            m.selectTime(civil(2026,11,2,1)..<civil(2026,11,2,2),title:"01")
            let repeated=try query()
            precondition(repeated.count.total==100 && (repeated.comparison==nil)==fold)
            let repeatedSheet=CompareDates(m.periodRange,now:m.snapshot.captured).followingChart(QueryKey(m))
            precondition(((try? repeatedSheet.windows(at:m.snapshot.captured))==nil)==fold)
            m.ui.filter.clearTime()
            m.snapshot=Snapshot(readings,now:civil(2026,11,2,1,10))
            let partial=try query()
            precondition(partial.count.total==100 && partial.visibleComparison(m)?.totals.amount.value==300)
            var matched=CompareDates(m.periodRange,now:m.snapshot.captured)
            let completeFall=try matched.windows(at:m.snapshot.captured)
            precondition(!matched.align && completeFall.reference.bounds==yesterday..<today)
            matched.align=true
            let ambiguous=try? matched.windows(at:m.snapshot.captured)
            precondition((ambiguous==nil)==fold)
            m.snapshot=Snapshot(readings,now:civil(2026,11,3))
            m.range(0,1)
            let fullDay=try query(), prior=fullDay.visibleComparison(m)!.prior
            precondition(prior.start==yesterday && prior.end==today && prior.days==1)
            precondition(fullDay.comparison?.totals.amount.value==300)
            m.snapshot=Snapshot(readings,now:civil(2026,3,9,2,30))
            m.range(0)
            let skipped=try query()
            precondition(skipped.count.total==200 && skipped.visibleComparison(m)?.totals.amount.value==1000)
            matched=CompareDates(m.periodRange,now:m.snapshot.captured)
            let completeSpring=try matched.windows(at:m.snapshot.captured)
            precondition(!matched.align && completeSpring.reference.bounds==civil(2026,3,8)..<civil(2026,3,9))
            matched.align=true
            let nonexistent=try? matched.windows(at:m.snapshot.captured)
            precondition((nonexistent==nil)==fold)
            m.selectTime(civil(2026,3,9,2)..<civil(2026,3,9,3),title:"02")
            let skippedSheet=CompareDates(m.periodRange,now:m.snapshot.captured).followingChart(QueryKey(m))
            precondition(((try? skippedSheet.windows(at:m.snapshot.captured))==nil)==fold)
            m.ui.filter.clearTime()
            m.snapshot=Snapshot(readings,now:civil(2026,12,1,12))
            let plan=ManualSubscription(price:"1",currency:"USD",cadence:.monthly,renewal:yesterday)!
            precondition(plan.openCurrent(1,model:m,now:m.snapshot.captured))
            try checkMidnight(civil(2026,12,1))
            print("PASS \(zone) single hour, repeated and skipped cutoff, civil day, renewal hour")
            if !fold {
                // Move a frozen manual capture across midnight without a new read.
                // Only the child process changes TZ. The 10:00 row becomes yesterday.
                m.chooseRefresh(.manual)
                m.range(0)
                readings=clients.map{Reading(tool:$0,files:1)}
                let capture=date(23,20)
                try add(date(23,10),100_000,engine:"gpt-5")
                try add(date(23,18),20_000,engine:"gpt-5")
                try add(date(23,19),777,0)
                m.snapshot=Snapshot(readings,now:capture)
                precondition(m.updateRules{$0.exclude(clients[0],from:date(23,19),until:capture)})
                let panel=m.panel
                func menuKey()->MenuQuery {
                    MenuQuery(capture:capture,period:0,client:nil,net:false,privacyEpoch:m.ui.privacyEpoch)
                }
                let initialMenu=menuKey()
                let firstHour=date(23,10)..<date(23,11)
                let secondHour=date(23,18)..<date(23,19)
                var earlier=m.ui.filter, later=m.ui.filter
                earlier.toggleTime(firstHour,title:"10:00–11:00",origin:m.periodRange)
                later.toggleTime(secondHour,title:"18:00–19:00",origin:m.periodRange)
                var previous=try query()
                precondition(previous.count.total==120_000)
                let originalDay=m.periodRange, firstRows=previous.rows.filter{firstHour.contains($0.row.date)}
                func switchZone(_ target:String) {
                    setenv("TZ",target,1);NSTimeZone.resetSystemTimeZone()
                    NotificationCenter.default.post(name:.NSSystemTimeZoneDidChange,object:nil)
                }
                func exportedTotal(_ q:PreviewQuery)->Int {
                    ExportMenu(model:m,query:q).exportRows().reduce(0){$0+$1.total}
                }
                // Calendar navigation keeps a local date. A pinned report instead
                // keeps its exact events, including when they cross local midnight.
                m.jump(rows:firstRows,bounds:firstHour,client:1,title:"Claude Code · 10:00–11:00",origin:originalDay)
                switchZone("America/Los_Angeles")
                let pinned=try query(), adjustedTitle=m.ui.report!.title
                precondition(pinned.count.total==100_000 && exportedTotal(pinned)==100_000)
                m.returnFromReport()
                let returned=try query()
                precondition(m.offset==0 && returned.count.total==20_000 && exportedTotal(returned)==20_000,
                             "Back from pinned records must restore Dec 23 and its local export")
                precondition(adjustedTitle.contains("18:00") && adjustedTitle.contains("19:00")
                             && adjustedTitle.contains("12/22") && adjustedTitle.contains(clients[1]))
                switchZone(zone)
                m.range(2,1,customDays:2)
                m.jump(rows:[],bounds:originalDay.bounds,client:0,title:"Codex",origin:originalDay)
                switchZone("America/Los_Angeles")
                m.returnFromReport()
                precondition(m.periodRange.start==date(21) && m.periodRange.lastDay==date(22))
                switchZone(zone)
                m.range(0)
                m.jump(rows:[],bounds:originalDay.bounds,client:0,title:"Codex",origin:originalDay)
                switchZone("America/Los_Angeles")
                m.leaveReport(for:1)
                let switched=try query()
                precondition(m.ui.report==nil && m.ui.filter.client==1 && m.ui.filter.time==originalDay.bounds)
                precondition(!m.needsTimeReturn && switched.count.total==120_000 && exportedTotal(switched)==120_000,
                             "Switching tools must keep both local dates and the exact pinned interval")
                switchZone(zone)
                m.ui.filter=SelectionScope()
                m.range(1)
                m.selectTime(originalDay.bounds,title:"12/23")
                switchZone("Asia/Tokyo")
                // Singapore's day ends at 01:00 tomorrow in Tokyo. There is
                // no later day to navigate to until a new capture arrives.
                m.restoreSelectedTime()
                let east=try query()
                let settled = !m.needsTimeReturn && m.periodRange.index==1 && m.ui.filter.time==originalDay.bounds
                precondition(east.count.total==120_000 && exportedTotal(east)==120_000)
                switchZone(zone)
                m.ui.filter.clearTime()
                let session=previous.analytics.groups.first{firstHour.contains($0.earliest)}!
                m.inspectSession(session)
                let sessionTitle=m.ui.filter.sessionTitle
                switchZone("America/Los_Angeles")
                precondition(m.ui.filter.sessionTitle.contains(sessionTag(session.id)) && !m.ui.filter.sessionTitle.contains("10:00"))
                switchZone(zone)
                precondition(m.ui.filter.sessionTitle==sessionTitle)
                m.returnToList()
                m.range(1)
                let week=m.periodRange
                let month=PeriodRange(index:2,end:capture),year=PeriodRange(index:3,end:capture)
                m.jump(rows:previous.rows,bounds:week.bounds,client:1,title:"Week",origin:week)
                switchZone("America/Los_Angeles")
                let fixedWeek=try query(), chart=fixedWeek.plots
                precondition(chart.bars.count==8 && chart.heat.count==168)
                let indexed=chart.heat.allSatisfy { bin in
                    chart.bars.indices.contains(bin.dayIndex) && chart.bars[bin.dayIndex].interval.contains(bin.id)
                }
                func reachable(_ series:PlotSeries,heat:Bool)->Bool {
                    let bins=heat ? series.heat:series.bars
                    let layout=PlotLayout(CGSize(width:600,height:210),bins:bins,data:series,heat:heat)
                    return layout.rects.indices.allSatisfy { i in
                        let box=layout.rects[i],center=CGPoint(x:box.midX,y:box.midY)
                        return layout.plot.contains(center) && layout.hit(center)==i
                    }
                }
                precondition(settled && indexed && reachable(chart,heat:true))
                precondition(chart.heat.reduce(0){$0+$1.amount.total}==exportedTotal(fixedWeek))
                let closed=PlotSeries(rows:previous.rows,range:week,asOf:week.endExclusive,net:false,sourceIncomplete:false)
                precondition(closed.bars.filter(\.fullInterval).count==6 && closed.averageCount==1 && closed.barPeak==nil)
                for range in [month,year] {
                    let series=PlotSeries(rows:previous.rows,range:range,asOf:capture,net:false,sourceIncomplete:false)
                    precondition(series.bars.count==(range.index==2 ? 31:13))
                    precondition(reachable(series,heat:false) && reachable(series,heat:true))
                    for bins in [series.bars,series.heat] {
                        precondition(bins.first?.id==range.start && bins.last?.interval.upperBound==range.endExclusive)
                        precondition(bins.reduce(0){$0+$1.amount.total}==120_000)
                    }
                }
                // This click is made in Los Angeles on a Singapore report.
                let localHour=chart.heat.first{$0.interval==firstHour}!
                m.selectTime(localHour.interval,title:localHour.title)
                precondition(m.ui.filter.timeTitle.contains("18:00"))
                switchZone(zone)
                let backHome=try query()
                precondition(m.ui.filter.timeTitle.contains("10:00") && exportedTotal(backHome)==100_000)
                m.returnFromReport()
                m.range(0)
                print("PASS pinned hour, local return and export, custom dates and switch tool across time zones")
                for name in ["America/Los_Angeles",zone] {
                    let west=name != zone
                    switchZone(name)
                    let total=west ? 20_000:120_000
                    let current=try query(reusing:previous)
                    precondition(current.count.total==total && current.matches.count==(west ? 1:2))
                    precondition(current.plots.bars.reduce(0){$0+$1.amount.total}==total)
                    precondition(abs((current.cost?.summary.knownEquivalent ?? -1)-(west ? 0.025:0.15))<1e-9)
                    precondition(m.snapshot.captured==capture && m.snapshot.today==total && m.snapshot.usesCurrentZone)
                    precondition(m.originalSnapshot.today==total+777 && m.originalSnapshot.usesCurrentZone)
                    precondition(panel.snapshot.today==total && m.refreshPolicy == .manual && !m.loading)
                    let menu=MenuDataset(snapshot:m.snapshot,query:menuKey())!
                    precondition(menu.events.map(\.id)==current.rows.map(\.id))
                    precondition(initialMenu.sameScope(as:menu.query) == !west)
                    // A navigation return can bring back a filter made in the original zone.
                    m.ui.filter=later
                    precondition(!m.needsTimeReturn && m.ui.filter.timeTitle.contains(west ? "02:00":"18:00"))
                    m.ui.filter=earlier
                    precondition(m.ui.filter.timeTitle.contains(west ? "18:00":"10:00"))
                    precondition(m.needsTimeReturn==west)
                    m.restoreSelectedTime()
                    let selected=try query()
                    precondition(!m.needsTimeReturn && m.ui.filter.time==firstHour && selected.count.total==100_000)
                    m.ui.filter.clearTime()
                    m.range(PeriodRange.last24HoursIndex)
                    let rolling=try query()
                    precondition(rolling.count.total==120_000)
                    m.range(0)
                    previous=current
                }
                print("PASS manual zone changes regroup overview, details, menu, plots and costs without moving the capture")
            }
            return
        }
        for zone in ["America/Los_Angeles","Asia/Singapore"] {
            let child=Process()
            child.executableURL=URL(fileURLWithPath:args[0])
            child.arguments=["--clock",zone]
            child.environment=ProcessInfo.processInfo.environment.merging(["TZ":zone]) {_,new in new}
            try child.run()
            child.waitUntilExit()
            precondition(child.terminationReason == .exit && child.terminationStatus==0)
        }
        let refreshing=ExportMenu(model:m,query:nil)
        precondition(refreshing.scopeSummary==L("正在更新记录…","Updating records…") && refreshing.exportRows().isEmpty)
        for day in [21,22] {
            try add(date(day,9),900)
            try add(date(day,10),100)
            try add(date(day,10),50,0)
        }
        // Previous invoice, previous invoice to date and ordinary two-day
        // baseline must never yield the same answer by coincidence.
        try add(civil(2026,10,21),289)
        try add(civil(2026,11,20,20),1)
        try add(civil(2026,11,21,9),60)
        try add(civil(2026,11,21,10),40)
        try add(civil(2026,11,22,10,10),73)
        try add(civil(2026,11,22,10,15),42,0)
        try add(civil(2026,11,22,17),3)
        try add(civil(2026,11,22,17,1),301)
        try add(civil(2026,11,23,10,30),5)
        try add(date(19,12),421)
        try add(date(20,12),11)
        let now=date(22,17)
        m.snapshot=Snapshot(readings,now:now)
        m.range(0)
        let original=try query()
        precondition(original.visibleComparison(m)?.totals.amount.value==1050)
        var periods=CompareDates(m.periodRange,now:now)
        // At 09:30, yesterday's 10:00 rows belong to the full reference.
        // Only an explicit match should clip them to the earlier scan time.
        func morning()throws->DateComparison {
            try DateComparison(snapshot:m.snapshot,scope:SelectionScope(),net:false,dates:periods,gap:false,observed:date(22,9,30))
        }
        let defaultPair=try morning()
        precondition(!periods.align && defaultPair.reference.window.bounds==date(21)..<date(22))
        precondition(defaultPair.selected.total==900 && defaultPair.reference.total==1050 && defaultPair.change == -150)
        precondition(defaultPair.selected.perDay==nil && defaultPair.reference.perDay==1050)
        for dim in DateComparison.Dimension.allCases {
            precondition(defaultPair.rows[dim]!.compactMap(\.delta).reduce(0,+) == -150)
        }
        periods.align=true
        let matchedPair=try morning()
        precondition(matchedPair.reference.window.end==date(21,9,30) && matchedPair.reference.total==900 && matchedPair.change==0)
        print("PASS Today vs full yesterday and explicit same-time comparison across project, model and tool")
        periods.reference=civil(2026,11,22)
        periods.through=civil(2026,11,30)
        func pair(_ filter:SelectionScope=SelectionScope(),gap:Bool=false)throws->DateComparison {
            try DateComparison(snapshot:m.snapshot,scope:filter,net:false,dates:periods,gap:gap)
        }
        let pair1=try pair()
        var zero=UsageSum([],net:false),measured=UsageSum([],net:false)
        zero.add(0);measured.add(500)
        let recentOnly=DateComparison.Contribution(id:"A",selected:measured,reference:nil,delta:500)
        let previousOnly=DateComparison.Contribution(id:"B",selected:nil,reference:measured,delta:-500)
        precondition(recentOnly.observedChange==nil && recentOnly.coverage=="仅所选期")
        precondition(previousOnly.observedChange==nil && previousOnly.coverage=="仅对比期")
        precondition(DateComparison.Contribution(id:"C",selected:measured,reference:zero,delta:500).observedChange==500)
        precondition(DateComparison.Contribution(id:"D",selected:zero,reference:measured,delta:nil).observedChange==nil)
        precondition(pair1.reference.total==118 && pair1.selected.total==1050 && pair1.change==932)
        precondition(pair1.reference.window.end==civil(2026,11,22,17) && pair1.reference.perDay==nil)
        precondition(pair1.selected.per100==nil)
        for dim in DateComparison.Dimension.allCases {
            precondition(pair1.rows[dim]!.compactMap(\.delta).reduce(0,+)==932)
        }
        let narrowed=try pair(SelectionScope(client:1,time:date(22,9)..<date(22,10)))
        precondition(narrowed.reference.total==76 && narrowed.selected.total==1000 && narrowed.change==924)
        periods.align=false
        let unmatched=try pair()
        precondition(unmatched.change==626 && unmatched.reference.total==424)
        periods.through=date(22)
        let unfinishedReference=try pair()
        precondition(unfinishedReference.change==nil && unfinishedReference.reason != nil)
        periods.through=civil(2026,11,30)
        periods.start=date(20);periods.last=date(21)
        let fullDates=try pair()
        precondition(fullDates.selected.perDay==530.5 && fullDates.reference.window.days==9 && fullDates.change==637)
        let unavailable=try pair(gap:true)
        precondition(unavailable.change==nil && unavailable.reference.perDay==nil && unavailable.selected.perDay==nil)
        periods.last=date(19)
        let invalidWindow=try? pair()
        precondition(invalidWindow==nil)
        periods=CompareDates(m.periodRange,now:now)
        precondition(ComparisonRequest(m,dates:periods).gap)
        m.sync.record([readings[1]],at:now.addingTimeInterval(-2))
        m.ui.filter.client=1
        let narrowRequest=ComparisonRequest(m,dates:periods)
        precondition(!narrowRequest.gap && narrowRequest.observed==now.addingTimeInterval(-2))
        let cutoff=try periods.windows(at:narrowRequest.observed)
        precondition(cutoff.selected.caption.hasSuffix("16:59:58") && cutoff.reference.bounds==date(21)..<date(22))
        periods.align=true
        let alignedCutoff=try periods.windows(at:narrowRequest.observed)
        precondition(alignedCutoff.reference.caption.hasSuffix("16:59:58"))
        periods.align=false
        m.ui.filter.client=nil
        m.sync.record(readings.filter{$0.events>0},at:now)
        precondition(!ComparisonRequest(m,dates:periods).gap,"An unused installation must not block period comparisons")
        m.sync.record(readings,at:now)
        precondition(!ComparisonRequest(m,dates:periods).gap)
        print("PASS independent dates, same clock, partial cutoff, scopes, missing proof, stale reader and calendar bounds")
        m.selectTime(date(22,10)..<date(22,11),title:"10:00–11:00")
        let savedScope=m.ui.filter
        let byDate=try pair(savedScope)
        precondition(byDate.selected.total==1050)
        let chartDates=periods.followingChart(QueryKey(m))
        let chartRequest=ComparisonRequest(m,dates:chartDates)
        let byHour=try DateComparison(snapshot:m.snapshot,scope:savedScope,net:false,dates:chartDates,gap:chartRequest.gap)
        precondition(byHour.selected.total==150 && byHour.reference.total==150 && byHour.change==0)
        precondition(byHour.selected.window.bounds==savedScope.time && byHour.reference.window.bounds==date(21,10)..<date(21,11))
        precondition(byHour.selected.perDay==nil && byHour.reference.perDay==nil && m.ui.filter==savedScope)
        let earlier=try chartDates.windows(at:date(22,10,7))
        precondition(earlier.selected.partial && earlier.selected.end==date(22,10,7) && earlier.reference.end==date(21,10,7))
        precondition((try? chartDates.windows(at:date(22,9,59)))==nil)
        m.selectTime(date(22,4)..<date(22,5),title:"04:00–05:00")
        let dawn=try periods.followingChart(QueryKey(m)).windows(at:now)
        precondition(dawn.selected.bounds==date(22,4)..<date(22,5) && dawn.reference.bounds==date(21,4)..<date(21,5))
        m.ui.filter.clearTime()
        print("PASS full dates vs chart selection, exact 04–05, aligned partial hour, no hourly daily average or scope mutation")
        m.updateRules{$0.exclude(clients[1],from:date(21,9),until:date(21,10))}
        precondition(ComparisonRequest(m,dates:periods).gap)
        precondition(original.visibleComparison(m)==nil)
        let gap=try query()
        precondition(gap.visibleComparison(m)==nil && gap.comparisonNotice(m) != nil)
        m.ui.filter.client=1
        let scoped=try query()
        precondition(scoped.count.total==1000 && scoped.comparison?.totals.amount.value==100)
        precondition(scoped.visibleComparison(m)==nil && scoped.key != original.key)
        m.selectTime(date(22,10)..<date(22,11),title:"10")
        let hour=try query()
        precondition(hour.visibleComparison(m)?.totals.amount.value==100 && hour.comparisonNotice(m)==nil)
        m.ui.filter=SelectionScope(client:0)
        let unrelated=try query()
        precondition(unrelated.visibleComparison(m)?.totals.amount.value==50)
        m.ui.filter=SelectionScope(client:1)
        m.updateRules {
            $0.exclude(clients[1],from:date(22,9),until:date(22,9,30))
            $0.exclude(nil,from:date(22,9,30),until:date(22,10))
        }
        let equal=try query()
        precondition(equal.count.total==100 && equal.visibleComparison(m)?.totals.amount.value==100)
        m.updateRules{$0.exclusions=[];$0.exclude(nil,from:date(22,9),until:date(22,10))}
        let reversed=try query()
        precondition(reversed.count.total==100 && reversed.visibleComparison(m)==nil)
        m.updateRules{$0.exclusions=[];$0.exclude(nil,from:date(1),until:date(2))}
        let old=try query()
        precondition(old.visibleComparison(m)?.totals.amount.value==1000)
        print("PASS both asymmetric exclusions suppressed, valid unrelated, scoped, hourly, symmetric split/merged periods compared")

        m.updateRules{$0.exclusions=[]}
        let sub=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:date(21))!
        precondition(sub.openCurrent(1,model:m,now:now))
        let initial=try query()
        precondition(initial.count.total==2000 && m.subscriptionLabel != nil)
        let cycle=initial.visibleComparison(m)!
        precondition(cycle.prior.start==civil(2026,11,21) && cycle.prior.end==civil(2026,11,22,17))
        precondition(cycle.totals.amount.value==176 && cycle.baseline.projects["P"]?.total==176)
        precondition(cycle.label.contains("订阅") && cycle.label.contains("同期") && cycle.prior.caption.contains("2026/11/21"))
        m.openUsage(.project)
        m.selectTool(0)
        precondition(m.subscriptionLabel==nil && m.activeReturn?.origin.page == .overview)
        m.returnToList()
        let returned=try query()
        precondition(m.ui.page == .overview && m.subscriptionLabel=="本期订阅")
        precondition(returned.key==initial.key && returned.visibleComparison(m)?.totals.amount.value==176)
        m.openUsage(.project)
        m.stopFollowingSubscription()
        m.returnToList()
        precondition(m.subscriptionLabel==nil)
        let detached=try query(reusing:initial)
        precondition(detached.key.period==initial.key.period && detached.key != initial.key)
        precondition(detached.visibleComparison(m)?.totals.amount.value==432)
        precondition(sub.openCurrent(1,model:m,now:now))
        m.selectTime(date(22,10)..<date(22,11),title:"10")
        let cycleHour=try query()
        precondition(cycleHour.count.total==100 && cycleHour.visibleComparison(m)?.totals.amount.value==73)
        precondition(cycleHour.comparison?.prior.start==civil(2026,11,22,10))
        m.selectTime(date(20,10)..<date(21,11),title:"跨周期")
        let crossing=try query()
        precondition(crossing.count.total==1000 && crossing.comparison==nil && crossing.comparisonNotice(m) != nil)
        m.ui.filter.clearTime()
        m.updateRules{$0.exclude(clients[1],from:civil(2026,11,21,9),until:civil(2026,11,21,10))}
        let missingHour=try query()
        precondition(missingHour.visibleComparison(m)==nil && missingHour.comparison?.unequalGaps==true)
        m.updateRules{$0.exclude(clients[1],from:date(21,9),until:date(21,10))}
        let both=try query()
        precondition(both.count.total==1100 && both.visibleComparison(m)?.totals.amount.value==116)
        m.updateRules{$0.exclusions=[]}
        print("PASS renewal 176 vs custom 432, scoped hour 73, crossing rejected, paired and asymmetric gaps")
        try add(date(23,11),500)
        m.snapshot=Snapshot(readings,now:date(23,17))
        let next=try query()
        precondition(next.count.total==2500 && next.key.period.start==date(21) && m.offset==0)
        precondition(next.visibleComparison(m)?.totals.amount.value==482)
        m.movePeriod(-1)
        let previous=m.periodRange
        precondition(previous.start==calendar.date(from:DateComponents(year:2026,month:11,day:21)))
        precondition(previous.endExclusive==date(21))
        let history=try query()
        let full=history.visibleComparison(m)!
        precondition(history.count.total==914 && full.totals.amount.value==290)
        precondition(full.current.days==30 && full.prior.days==31 && !full.prior.partial)
        let means=full.dailyMeans(history.count.total)!
        precondition(means.current==914.0/30.0 && means.prior==290.0/31.0)
        let daily=UsageInsights.dailyUsage(prior:means.prior,current:means.current)
        precondition(daily.components(separatedBy:" tokens").count==3 && !daily.contains(" Token"))
        precondition(full.prior.caption=="2026/10/21 – 2026/11/20")
        m.openUsage(.project,project:"P")
        RankKind.project.openSessions("P",model:m)
        m.selectTool(0)
        m.returnToList()
        precondition(m.ui.page == .project && m.subscriptionLabel=="往期订阅")
        m.selectTool(0)
        m.returnToList()
        let restoredHistory=try query()
        precondition(m.ui.page == .overview && restoredHistory.key==history.key)
        precondition(restoredHistory.visibleComparison(m)?.totals.amount.value==290)
        print("PASS project and nested session returns restore renewal comparisons, explicit stop stays detached")
        m.snapshot=Snapshot(readings,now:date(24,17))
        precondition(m.periodRange==previous)
        m.latestPeriod()
        let latest=try query()
        precondition(latest.count.total==2500 && m.periodRange.start==date(21) && m.periodRange.lastDay==date(24))
        m.jump(rows:latest.rows,bounds:m.periodRange.bounds,client:1,title:"menu")
        m.snapshot=Snapshot(readings,now:date(25,17))
        m.returnFromReport()
        precondition(m.periodRange.lastDay==date(25) && m.periodRange.start==date(21) && m.subscriptionLabel != nil)
        let nextRenewal=calendar.date(from:DateComponents(year:2027,month:1,day:21))!
        m.snapshot=Snapshot(readings,now:nextRenewal)
        precondition(m.periodRange.start==nextRenewal && m.periodRange.days==1)
        m.selectTool(0)
        precondition(m.subscriptionLabel==nil)
        m.snapshot=Snapshot(readings,now:nextRenewal.addingTimeInterval(90000))
        precondition(m.offset==1 && m.periodRange.days==1)
        print("PASS active cycle 2000 -> 2500, previous pinned, latest, menu return, rollover and detachment")
        let jan31=civil(2024,1,31),feb29=civil(2024,2,29)
        readings=clients.map{Reading(tool:$0,files:1)}
        try add(civil(2023,2,28),181)
        try add(civil(2023,3,31),4)
        try add(civil(2023,3,31,0,1),361)
        try add(civil(2023,12,31),3)
        try add(jan31,7)
        try add(civil(2024,2,1,12),41)
        try add(civil(2024,2,28,11),21)
        try add(feb29,24)
        try add(civil(2024,3,1,12),25)
        try add(civil(2024,3,30),26)
        try add(civil(2024,3,31),27)
        try add(civil(2025,2,28),38)
        m.snapshot=Snapshot(readings,now:jan31)
        let monthly=ManualSubscription(price:"1",currency:"USD",cadence:.monthly,renewal:jan31)!
        precondition(monthly.openCurrent(1,model:m,now:jan31))
        let yearBoundary=try query()
        precondition(yearBoundary.visibleComparison(m)?.totals.amount.value==3)
        m.snapshot=Snapshot(readings,now:feb29)
        precondition(m.periodRange.start==feb29 && m.span==1)
        let leapBoundary=try query()
        precondition(leapBoundary.visibleComparison(m)?.totals.amount.value==7)
        m.snapshot=Snapshot(readings,now:civil(2024,3,29))
        let noPeer=try query()
        precondition(noPeer.count.total==49 && noPeer.comparison==nil && noPeer.comparisonNotice(m) != nil)
        m.snapshot=Snapshot(readings,now:civil(2024,3,30))
        precondition(m.periodRange.start==feb29 && m.span==31)
        m.selectTime(civil(2024,3,1)..<civil(2024,3,2),title:"3/1")
        let dayTwo=try query()
        precondition(dayTwo.count.total==25 && dayTwo.visibleComparison(m)?.totals.amount.value==41)
        m.selectTime(civil(2024,3,30)..<civil(2024,3,31),title:"3/30")
        let day31=try query()
        precondition(day31.count.total==26 && day31.comparison==nil)
        m.ui.filter.clearTime()
        m.snapshot=Snapshot(readings,now:civil(2024,3,31))
        precondition(m.periodRange.start==civil(2024,3,31) && m.span==1)
        m.movePeriod(-1)
        let previousMonth=try query()
        precondition(previousMonth.count.total==75 && previousMonth.visibleComparison(m)?.totals.amount.value==69)
        precondition(previousMonth.comparison?.prior.start==jan31 && previousMonth.comparison?.prior.end==feb29)
        let leap=ManualSubscription(price:"1",currency:"USD",cadence:.annual,renewal:feb29)!
        precondition(leap.openCurrent(1,model:m,now:m.snapshot.captured))
        let leapAnnual=try query()
        precondition(leapAnnual.visibleComparison(m)?.totals.amount.value==185)
        m.snapshot=Snapshot(readings,now:civil(2025,2,28))
        precondition(m.periodRange.start==civil(2025,2,28) && m.span==1)
        let renewal=try query()
        precondition(renewal.visibleComparison(m)?.totals.amount.value==24)
        m.movePeriod(-1)
        let annualHistory=try query()
        precondition(annualHistory.count.total==102 && annualHistory.visibleComparison(m)?.totals.amount.value==618)
        precondition(annualHistory.comparison?.prior.days==366 && annualHistory.comparison?.current.days==365)
        m.latestPeriod()
        m.stopFollowingSubscription()
        m.snapshot=Snapshot(readings,now:civil(2025,3,1))
        precondition(m.periodRange.start==civil(2025,2,28) && m.offset==1 && m.subscriptionLabel==nil)
        print("PASS automatic month-end and leap year rollovers, freeze dates")
        readings=clients.map{Reading(tool:$0,files:1)}
        try add(date(15,9),90,project:"A",engine:"Alpha")
        try add(date(15,10),10,project:"B",engine:"Bravo")
        try add(date(14,9),11,0)
        try add(date(16,9),10,project:"A",engine:"Alpha")
        try add(date(17,9),60,project:"B",engine:"Bravo")
        try add(date(18,9),61830,project:"C",engine:"Charlie")
        m.snapshot=Snapshot(readings,now:now)
        m.range(1)
        m.ui.filter=SelectionScope(client:1)
        let sparse=try query()
        let summary=sparse.visibleComparison(m)!
        precondition(sparse.count.total==61900 && summary.totals.amount.value==100)
        precondition(summary.sparseCaption=="记录天数 上期1/7 · 本期3/7" && summary.currentRecordedDays==3)
        precondition(summary.projects.first?.id=="C" && summary.projects.first?.before==nil)
        precondition(summary.projects[1].id=="A" && summary.projectMovement?.id=="B")
        precondition(summary.modelMovement?.id=="Bravo" && summary.modelMovement?.label=="+50")
        m.ui.filter.project="C"
        let oneSide=try query()
        precondition(oneSide.comparison?.totals.count==0 && oneSide.comparison?.sparseCaption==nil)
        precondition(oneSide.comparison?.projectMovement==nil)
        print("PASS 619x based on just 1/7 days, scoped coverage, only matching two-sided increases highlighted")
        for (current,prior) in [(true,false),(false,true),(true,true)] {
            readings=clients.map{Reading(tool:$0,files:1)}
            try add(date(21,9),100,project:"A")
            try add(date(22,9),200,project:"A")
            try add(date(21,10),9,project:"B",archive:prior)
            try add(date(22,10),11,project:"B",archive:current)
            m.snapshot=Snapshot(readings,now:now)
            m.range(0)
            m.ui.filter=SelectionScope(client:1)
            let all=try query()
            precondition(!all.key.incomplete && all.count.total==211 && all.comparison?.totals.amount.value==109)
            precondition(all.visibleComparison(m)==nil && all.comparison?.projects.isEmpty==true)
            guard let info=all.comparisonNotice(m),info.contains("归档日期"),info.contains("实际时间"),
                  let notice=all.comparison?.archiveNotice,let timedPair=all.comparison?.timed else {fatalError("Missing archive explanation")}
            precondition(timedPair.current.amount.value==(current ? 200:211) && timedPair.prior.amount.value==(prior ? 100:109))
            let delta=MetricComparison(\.amount,current:all.ranks.totals,verified:nil,recorded:all.comparison)
            precondition(delta.change && delta.text==MetricComparison.delta(now:timedPair.current.amount.value,before:timedPair.prior.amount.value))
            // A valid delta in the strip must agree with the model chart.
            // Keep archive amounts in the full totals, never in the deltas.
            let chart=all.attributionComparison(m)
            let modelChange=all.attribution.changes(chart)
            precondition(modelChange.count==1 && modelChange[0].now?.total==211 && modelChange[0].before?.total==109)
            precondition(modelChange[0].delta==timedPair.current.amount.value-timedPair.prior.amount.value)
            let perProject=all.attribution.projectChanges(chart)
            precondition(perProject.first{$0.id=="A"}?.delta==100)
            precondition(perProject.first{$0.id=="B"}?.delta==nil)
            for p in all.attribution.projects {
                let values=p.changes(chart)
                precondition(values.count==1 && values[0].now?.total==p.recordedDenominator)
                precondition(values[0].delta==(p.id=="A" ? 100:nil))
            }
            let key=MenuQuery(capture:now,period:0,client:1,net:false,privacyEpoch:0)
            let menu=MenuInsights(snapshot:m.snapshot,query:key,events:all.rows,pricing:nil,incomplete:false)
            precondition(menu.change==nil && menu.comparisonHelp==notice)
            let dates=CompareDates(m.periodRange,now:now)
            let pair=try DateComparison(snapshot:m.snapshot,scope:m.ui.filter,net:false,dates:dates,gap:false)
            precondition(pair.reason==notice && pair.change==nil && pair.selected.total==211 && pair.reference.total==109)
            precondition(pair.rows.values.joined().allSatisfy{$0.delta==nil})
            m.ui.filter.project="A"
            let clean=try query()
            let comparable=clean.visibleComparison(m)!
            precondition(clean.comparisonNotice(m)==nil && clean.count.total==200 && comparable.totals.amount.value==100)
            // The project ranking still lists B while A is selected.
            let b=clean.ranks.projects.groups.first{$0.id=="B"}!
            precondition(UsageOrder.growth.value(b.totals,b.latest,comparable.baseline.projects[b.id])==nil)
            m.ui.filter.project=nil
            m.selectTime(date(22,9)..<date(22,10),title:"09")
            let hour=try query()
            precondition(hour.count.total==200 && hour.visibleComparison(m)?.totals.amount.value==100)
        }
        print("PASS archived sides preserve totals, scoped timestamped changes match headline, clean project and hour remain comparable")
        let de=Locale(identifier:"de_DE"),us=Locale(identifier:"en_US")
        precondition(ManualSubscription.price("1.200",locale:de)==nil)
        precondition(ManualSubscription.price("1,200",locale:us)==nil)
        precondition(ManualSubscription.price("1.200",locale:us)=="1.2")
        precondition(ManualSubscription.price("19,99",locale:de)=="19.99")
        let bytes=try JSONEncoder().encode(sub)
        var existing=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
        existing["amount"]="19.99"
        let saved=try JSONDecoder().decode(type(of:sub),from:JSONSerialization.data(withJSONObject:existing))
        precondition(saved.valid)
        print("PASS local decimal separator and portable on-disk decimal")
        let calls=try Sample.callHistory()
        let dayPair=CompareDates(PeriodRange(index:0,end:civil(2025,3,2)),now:calls.captured)
        let compared=try DateComparison(snapshot:calls,scope:SelectionScope(),net:false,dates:dayPair,gap:false)
        precondition(compared.change==0 && compared.selected.calls==2 && compared.reference.per100==2000)
        let limited=try DateComparison(snapshot:calls,scope:SelectionScope(),net:false,dates:dayPair,gap:true)
        precondition(limited.change==nil && limited.selected.per100==nil && limited.reference.perDay==nil)
        print("PASS primary and advisor proof, shifted duplicate, restore and forced scan")
    }
}
