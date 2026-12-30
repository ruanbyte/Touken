import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum DatePanel55 {
    static func main() async throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let c=calendar
        func day(_ year:Int,_ month:Int,_ day:Int,_ h:Int=0)->Date {
            c.date(from:DateComponents(year:year,month:month,day:day,hour:h))!
        }
        let now=day(2026,12,22,18),today=c.startOfDay(for:now)
        let accounts=AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()})
        let m=Model(accounts:accounts)
        var readings=clients.map{Reading(tool:$0,files:1)}
        let decoder=JSONDecoder(),catalog=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func add(_ when:Date,_ n:Int) throws {
            let id=String(readings[0].rows.count)
            let data:[String:Any]=["id":"long-"+id,"provider":clients[0],"scope":"test","session":"S-"+id,
                "model":"Sample","project":"A","date":when.timeIntervalSince1970,"total":n,"cached":0,"written":0,"output":0]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:data))
            readings[0].rows.append(MeasureRow(entry,catalog))
            readings[0].total+=n
        }
        func query()throws->PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames)
        }
        // Restore through the same decoder used on launch, with memory-only defaults.
        func restore()throws {
            let suite=UUID().uuidString
            let prefs=UserDefaults(suiteName:suite)!
            prefs.setVolatileDomain(["windowLayout":try JSONEncoder().encode(m.layout)],forName:UserDefaults.argumentDomain)
            let other=Model(preferences:prefs,accounts:accounts)
            other.snapshot=m.snapshot
            precondition(other.periodRange==m.periodRange)
        }
        // Leave the date panel open while a new scan crosses midnight.
        // The grid, fields, day count and comparison must describe what Apply uses.
        let december=day(2026,12,31,23),january=day(2027,1,1,1)
        var mismatches=[String]()
        for preset in RecentRange.allCases {
            m.snapshot=Snapshot(readings,now:december)
            m.range(0)
            var open=DateDraft(m)
            var staged=DateDraft(m)
            staged.choose(preset)
            var custom=staged
            custom.custom()
            let fixed=custom.range
            m.snapshot=Snapshot(readings,now:january)
            let planned=staged.range
            if staged.first != c.startOfDay(for:planned.start) || staged.last != planned.lastDay ||
                staged.cursor != planned.lastDay || staged.count != planned.days {
                mismatches.append(preset.rawValue)
            }
            if open.last != day(2027,1,1) {mismatches.append("open")}
            open.custom()
            if open.first != day(2027,1,1) {mismatches.append("switch to custom")}
            precondition(custom.range==fixed && custom.first==fixed.start && custom.last==fixed.lastDay)
            staged.apply()
            precondition(m.periodRange==planned && preset.matches(m))
        }
        // A manual scan remains frozen after midnight. Its date is still
        // valid for navigation, but it must not be called today's usage.
        let empty=readings
        try add(december,87)
        m.chooseRefresh(.manual)
        m.snapshot=Snapshot(readings,now:december)
        m.range(0)
        let yesterdayQuery=try query()
        let summary=PreviewSummary(model:m,rows:yesterdayQuery.rows,ranks:yesterdayQuery.ranks)
        precondition(summary.title(at:december)==L("今日总用量","Today’s usage"))
        precondition(summary.title(at:january)==usageDate(december,"MMMd")+L(" 总用量"," usage"))
        for preset in RecentRange.allCases {
            precondition(preset.displayTitle(through:december,at:december)==preset.localizedTitle)
            let label=preset.displayTitle(through:december,at:january)
            if preset != .lifetime {precondition(label != preset.localizedTitle)}
            if preset == .today || preset == .last24Hours {precondition(label.contains(usageDate(december,"yMd")))}
        }
        m.range(PeriodRange.last24HoursIndex)
        let elapsed=try query()
        let window=PreviewSummary(model:m,rows:elapsed.rows,ranks:elapsed.ranks)
        precondition(window.title(at:december)==L("近 24 小时用量","Last 24 hours"))
        precondition(window.title(at:january)==L("24 小时用量","24-hour usage"))
        precondition(yesterdayQuery.count.total==87 && elapsed.count.total==87 && m.snapshot.captured==december && m.refreshPolicy == .manual)
        precondition(mismatches.isEmpty,"Stale dates: \(mismatches)")
        print("PASS midnight and New Year presets, custom dates stay fixed, manual summary names the saved day")
        m.chooseRefresh(.smart)
        readings=empty
        try add(now,100)
        m.snapshot=Snapshot(readings,now:now)
        m.showAllTime()
        let single=try query()
        precondition(single.key.period.isAllTime && single.key.period.days==1 && single.count.total==100)
        precondition(single.comparison==nil && single.plots.period==0 && !single.key.compare)
        try restore()
        // A new import extends All Time in both directions, even after launch.
        for n in 1...3653 {
            try add(c.date(byAdding:.day,value:-n,to:now)!,n)
        }
        m.snapshot=Snapshot(readings,now:now)
        let all=try query()
        precondition(all.key.period.days==3654 && all.plots.trendUnit == .year)
        precondition(all.comparison==nil && all.plots.heat.isEmpty)
        try restore()
        m.selectTime(all.plots.bars[0].interval,title:"test")
        let lifetimeChart=CompareDates(m.periodRange,now:now).followingChart(QueryKey(m))
        do {
            _=try lifetimeChart.windows(at:now)
            preconditionFailure("All Time should never invent a previous period")
        } catch let issue as CompareDates.Invalid {
            precondition(issue.message.contains(RecentRange.lifetime.localizedTitle))
        }
        m.range(0)
        precondition(m.needsTimeReturn)
        m.restoreSelectedTime()
        precondition(!m.needsTimeReturn && m.periodRange==all.key.period)
        m.ui.filter.clearTime()
        print("PASS one-day and ten-year All Time, refresh, restore, no prior, drill return")
        // A live year is a civil year to date, even on either side of leap day.
        // Verify the actual dashboard windows, not just their duration.
        m.range(3)
        for at in [day(2024,2,29,15),day(2024,3,1,15),day(2025,3,1,15),day(2026,12,28,19)] {
            m.snapshot=Snapshot(readings,now:at)
            var dates=CompareDates(m.periodRange,now:at)
            let dashboard=PeriodComparison.windows(key:QueryKey(m),asOf:at)!
            let pair=try dates.windows(at:at)
            precondition(dates.matchesYear && pair.selected.bounds==dashboard.current.bounds &&
                         pair.reference.bounds==dashboard.prior.bounds)
            precondition(pair.reference.start==day(c.component(.year,from:at)-1,1,1))
            let lastYear=c.date(byAdding:.year,value:-1,to:at)!
            precondition(!dates.align && !pair.reference.partial && pair.reference.end==c.date(byAdding:.day,value:1,to:c.startOfDay(for:lastYear)))
            var matched=dates
            matched.align=true
            let sameTime=try matched.windows(at:at)
            precondition(sameTime.reference.partial && sameTime.reference.end==lastYear)
            var edited=dates
            edited.reference=c.date(byAdding:.day,value:-1,to:dates.reference)!
            precondition(!edited.matchesYear)
            dates.preceding()
            let preceding=try dates.windows(at:at)
            precondition(!dates.matchesYear && preceding.reference.days==preceding.selected.days)
            precondition(dates.through==c.date(byAdding:.day,value:-1,to:dates.start))
        }
        m.snapshot=Snapshot(readings,now:now)
        m.changePeriod(3,to:day(2024,6,1))
        let historical=try CompareDates(m.periodRange,now:now).windows(at:now)
        precondition(historical.reference.start==day(2023,1,1) && historical.reference.end==day(2024,1,1))
        precondition(historical.selected.days==366 && historical.reference.days==365)
        print("PASS calendar-year comparison parity, previous-period override and complete leap year")
        for n in [365,366,367,731,1826,3654] {
            let first=c.date(byAdding:.day,value:1-n,to:today)!
            precondition(m.showInterval(from:first,through:today))
            let q=try query()
            let expected=100+(n-1)*n/2
            precondition(q.count.total==expected && q.rows.count==n && m.span==n)
            precondition(q.plots.bars.reduce(0){$0+$1.amount.total}==expected)
            precondition(q.plots.bars.map(\.id)==q.ranks.dates)
            precondition(Set(q.plots.bars.map(\.label)).count==q.plots.bars.count)
            precondition(q.plots.bars.first?.id==first && q.plots.bars.last?.interval.upperBound==m.periodRange.endExclusive)
            let pair=try CompareDates(m.periodRange,now:now).windows(at:now)
            precondition(pair.selected.days==n && pair.reference.days==n && pair.selected.start==first)
            let summary=try DateComparison(snapshot:m.snapshot,scope:m.ui.filter,net:false,dates:CompareDates(m.periodRange,now:now),gap:false)
            precondition(summary.selected.total==expected)
            if n==1826 {
                precondition(q.plots.trendUnit == .quarter && q.plots.heat.isEmpty)
                let full=q.plots.bars.first(where:{$0.fullInterval})!
                let caption=q.plots.sessionIntervalLabel(full.interval)
                precondition(caption.contains(" Q") && caption.hasPrefix(localText(full.id,"yyyy")))
                precondition(activityTimes(day(2024,4,1),day(2024,4,3),includeDate:true,reference:now).contains("2024"))
                let exported=try ActivityExport(events:q.matches,name:m.name).data(.json)
                let rows=try JSONSerialization.jsonObject(with:exported) as! [[String:Any]]
                precondition(rows.count==n && rows.reduce(0){$0+($1["total_tokens"] as! Int)}==expected)
                m.ui.page = .activity
                m.search="Sample"
                let searched=try query()
                precondition(searched.matches.count==n)
                m.ui.page = .overview
                m.search=""
            }
            let saved=m.periodRange
            m.movePeriod(-1)
            precondition(m.periodRange.endExclusive==saved.start)
            m.movePeriod(1)
            precondition(m.periodRange==saved)
            m.jump(rows:q.rows,bounds:saved.bounds,client:0,title:"test",origin:saved)
            m.range(1)
            m.returnFromReport()
            precondition(m.periodRange==saved)
            try restore()
            print("PASS",n,"days",q.plots.bars.count,"buckets",expected,"tokens, compare, page & saved range")
        }
        precondition(!PeriodRange.validLength(Int.max,through:now))
        precondition(CivilDateField.parse("2024-02-29",through:today)==day(2024,2,29))
        precondition(CivilDateField.parse("2026/1/2",through:today)==day(2026,1,2))
        for invalid in ["","2024-02","2025-02-29","2024-00-01","2027-01-01","2026-12-23"] {
            precondition(CivilDateField.parse(invalid,through:today)==nil)
        }
        m.range(1,1)
        let aligned=CompareDates(m.periodRange,now:now)
        readings[0].skipped=1
        readings[0].issues=["invalid"]
        m.snapshot=Snapshot(readings,now:now)
        let stale=ComparisonRequest(m,dates:aligned)
        precondition(stale.gap && !stale.allowRecorded)
        m.sync.record(readings,at:now)
        let partial=ComparisonRequest(m,dates:aligned)
        precondition(partial.gap && partial.allowRecorded)
        let strict=try DateComparison(snapshot:m.snapshot,scope:m.ui.filter,net:false,dates:aligned,gap:partial.gap)
        let shown=try DateComparison(snapshot:m.snapshot,scope:m.ui.filter,net:false,dates:aligned,gap:partial.gap,allowRecorded:partial.allowRecorded)
        precondition(strict.change==nil && shown.change == -49 && shown.recordedOnly && shown.selected.perDay==nil)
        m.rules.pausedSince[clients[0]]=day(2020,1,1)
        let paused=ComparisonRequest(m,dates:aligned)
        precondition(paused.gap && !paused.allowRecorded)
        m.rules.pausedSince.removeAll()
        readings[0].skipped=0
        readings[0].issues=[]
        m.snapshot=Snapshot(readings,now:now)
        print("PASS ISO fields, strict missing data guard, recorded delta only with fresh reads")
        var draft=DateDraft(m)
        for shortcut in RecentRange.allCases {
            let original=m.periodRange
            draft.choose(shortcut)
            precondition(m.periodRange==original)
            let planned=draft.range
            draft.apply()
            precondition(shortcut.matches(m) && m.periodRange==planned)
        }
        draft.pick(day(2024,2,29),through:today)
        precondition(draft.choosingEnd && draft.count==1)
        draft.move(1,unit:.day,through:today)
        precondition(draft.cursor==day(2024,3,1))
        draft.pick(day(2023,12,31),through:today)
        precondition(!draft.choosingEnd && draft.count==61)
        draft.edit(day(2026,2,5),start:true)
        precondition(!draft.valid)
        draft.edit(day(2026,11,1),start:false)
        precondition(draft.valid)
        for date in [day(2026,3,8),day(2026,11,1)] {
            draft.pick(date,through:today)
            draft.pick(date,through:today)
            draft.apply()
            let q=try query()
            let hours=Int(c.dateInterval(of:.day,for:date)!.duration/3600)
            precondition(q.plots.bars.count==hours && q.ranks.dates==q.plots.bars.map(\.id))
            print("PASS",c.timeZone.identifier,hours,"hours")
        }
        print("PASS delayed presets, keyboard date movement, leap day, reversed endpoints, typed dates")
        if CommandLine.arguments.count>1 {
            let dir=URL(fileURLWithPath:CommandLine.arguments[1])
            func render(_ mode:String,_ scheme:ColorScheme)throws {
                NSApp.appearance=NSAppearance(named:scheme == .dark ? .darkAqua:.aqua)
                let host=NSHostingView(rootView:IntervalEditor(model:m).background(Color.previewPaper).environment(\.colorScheme,scheme))
                host.frame=NSRect(origin:.zero,size:host.fittingSize)
                host.layoutSubtreeIfNeeded()
                precondition(host.frame.width==511 && host.frame.height<480)
                let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
                host.cacheDisplay(in:host.bounds,to:bitmap)
                let data=bitmap.representation(using:.png,properties:[:])!
                try data.write(to:dir.appendingPathComponent(mode+".png"))
            }
            m.range(1)
            try render("week",.dark)
            m.showAllTime()
            try render("lifetime",.light)
            m.showInterval(from:day(2024,1,31),through:day(2024,2,14))
            try render("custom",.light)
            try await mounted(m,to:dir)
        }
    }

    // Only deliver synthetic events to this fixture panel. No cursor movement
    // or activation, and no access to the installed app or user defaults.
    private static func mounted(_ m:Model,to dir:URL)async throws {
        m.range(0)
        func openPanel<V:View>(_ view:V)->NSPanel {
            let host=NSHostingView(rootView:view.background(Color.previewPaper))
            let rect=NSRect(origin:.zero,size:host.fittingSize)
            let panel=NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isReleasedWhenClosed=false
            panel.hidesOnDeactivate=false
            panel.contentView=host
            panel.orderBack(nil)
            return panel
        }
        func choose(_ y:CGFloat,compare:Bool=false) async throws {
            let original=m.periodRange
            let panel=openPanel(IntervalEditor(model:m))
            defer {panel.orderOut(nil)}
            func click(_ x:CGFloat,_ y:CGFloat) async throws {
                precondition(panel.isVisible)
                for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                    let event=NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:panel.frame.height-y),modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,
                        eventNumber:1,clickCount:1,pressure:1)!
                    panel.sendEvent(event)
                }
                try await Task.sleep(for:.milliseconds(260))
            }
            try await Task.sleep(for:.milliseconds(400))
            try await click(70,y)
            precondition(m.periodRange==original)
            if compare {try await click(72,panel.frame.height-86)}
            else {try await click(460,panel.frame.height-29)}
        }
        try await choose(61)
        precondition(RecentRange.last24Hours.matches(m))
        m.movePeriod(-1)
        precondition(m.periodRange.isLast24Hours && m.offset==1)
        m.latestPeriod()
        precondition(RecentRange.last24Hours.matches(m))
        try await choose(26)
        precondition(RecentRange.today.matches(m))
        try await choose(201)
        precondition(m.periodRange.isAllTime)
        try await choose(96,compare:true)
        precondition(m.ui.comparing && m.ui.comparisonDraft?.days==7 && m.periodRange.isAllTime)
        let panel=openPanel(ComparePeriodsView(model:m))
        defer {panel.orderOut(nil)}
        let second=panel.contentView!
        try await Task.sleep(for:.milliseconds(480))
        second.layoutSubtreeIfNeeded()
        let image=second.bitmapImageRepForCachingDisplay(in:second.bounds)!
        second.cacheDisplay(in:second.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("compare.png"))
        print("PASS fixture clicks: stage, apply Last 24 hours, latest and Today, All Time, independent Compare draft")
    }
}
