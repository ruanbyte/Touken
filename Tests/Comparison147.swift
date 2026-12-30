import SwiftUI
import AppKit
import UsageCore

@main @MainActor enum Comparison147 {
    static func render<V:View>(_ view:V, _ name:String, width:CGFloat, height:CGFloat) throws {
        let host=NSHostingView(rootView:view.padding(12).frame(width:width,height:height).background(Color.previewCanvas))
        host.frame=NSRect(x:0,y:0,width:width,height:height)
        let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name+".png"))
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance=NSAppearance(named:.aqua)
        let cal=calendar
        let now=cal.date(from:DateComponents(year:2026,month:12,day:24,hour:11,minute:30))!
        let model=Model()
        let decoder=JSONDecoder(), catalog=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readers=[Reading(tool:clients[0],files:1),Reading(tool:clients[1],files:1)]
        func event(_ date:Date, _ total:Int, _ cache:Int?, _ output:Int, write:Int? = 0, tool:Int=0,
                   project:String="A", engine:String="M", session:String="first",archive:Bool=false) throws {
            let index=readers[tool].rows.count
            var row:[String:Any]=["provider":clients[tool],"id":"r\(tool)-\(index)","scope":"fixture",
                                 "session":session,"project":project,"date":date.timeIntervalSince1970,
                                 "total":total,"output":output,"model":engine]
            if let cache {row["cached"]=cache}
            if let write {row["written"]=write}
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readers[tool].rows.append(MeasureRow(entry,catalog,archiveTime:archive))
            readers[tool].total += total
        }
        func set(_ time:Date) {
            var snapshot=Snapshot(readers,now:time)
            snapshot.names=["A":"项目 A","B":"项目 B","C":"项目 C"]
            model.snapshot=snapshot
        }
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
        }
        func reset() {
            readers=[Reading(tool:clients[0],files:1),Reading(tool:clients[1],files:1)]
            model.ui.net=false
            model.ui.filter=SelectionScope()
        }
        for i in 0...3 {
            reset()
            let prior=cal.date(byAdding:i == 3 ? .year : .day,value:i == 3 ? -1 : -periods[i],to:now)!
            try event(now,1200,400,100,write:100)
            try event(now.addingTimeInterval(1),300,20,90)
            try event(prior,1000,350,50,write:100)
            try event(prior.addingTimeInterval(1),100,0,20)
            readers[0].issues=["ancestry"]
            set(now)
            model.range(i)
            let q=try query(), c=q.comparison!
            precondition(q.ranks.totals.amount.value==1200 && c.totals.amount.value==1100)
            precondition(q.ranks.totals.inputWithWrite.value==700 && q.ranks.totals.input.value==600)
            precondition(c.current.partial && !c.prior.partial && c.prior.end==cal.date(byAdding:.day,value:1,to:cal.startOfDay(for:prior)))
            precondition(c.prior.includes(prior+1) && !c.prior.includes(c.prior.end))
            precondition(c.totals.amount.value==Stats(model.data(prior:true)).total)
            if i==0 {precondition(c.label=="昨日全天")}
            precondition(c.change(1200,from:1000)=="↑ 20.0%" && c.change(1,from:0)=="+1" && c.change(1000,from:1000)=="持平")
            precondition(c.change(10000,from:1000)=="上期的 10 倍")
            precondition(c.change(10000,from:0)=="+10K" && c.change(0,from:10)=="↓ 100.0%")
            precondition(c.change(1,from:2500)=="↓ 99.96%" && c.change(1,from:100000)=="↓ >99.99%")
            precondition(q.visibleComparison(model)==nil)
            for key in [\RankTotals.amount,\.read,\.inputWithWrite,\.output] {
                let observed=MetricComparison(key,current:q.ranks.totals,verified:q.visibleComparison(model),recorded:c)
                precondition(!observed.change && observed.text.contains("时段不可比") && !observed.text.contains("%"))
                guard let measured=q.recordedComparison(model),measured.recordedOnly else {preconditionFailure("Missing recorded comparison")}
                let delta=MetricComparison(key,current:q.ranks.totals,verified:measured,recorded:c)
                precondition(delta.change && delta.text.contains("%") && delta.text.contains("↑"))
                let safe=MetricComparison(key,current:q.ranks.totals,verified:c,recorded:c)
                precondition(safe.change && safe.text.contains("%"))
            }
            try render(PreviewSummary(model:model,rows:q.rows,ranks:q.ranks,comparison:q.recordedComparison(model),recorded:c),"comparison-\(i)",width:756,height:176)
            model.ui.net=true
            let net=try query()
            precondition(net.ranks.totals.amount.value==800 && net.comparison!.totals.amount.value==750)
            for totals in [q.ranks.totals,net.ranks.totals] {
                precondition(totals.inputWithWrite.value == totals.input.value + totals.written.value)
                precondition(totals.inputWithWrite.value + totals.read.value + totals.output.value == totals.raw.value)
            }
            model.movePeriod(-1)
            let old=try query()
            precondition(!old.comparison!.current.partial && old.comparison!.totals.count==0)
            precondition(old.ranks.totals.amount.value==750)
            precondition(MetricComparison(\.amount,current:old.ranks.totals,verified:old.visibleComparison(model),recorded:old.comparison).text=="上期无记录")
        }
        print("PASS day, 7d, 30d, YTD: cutoff, full prior, no baseline, zero, writes, raw and net")

        // The very last second of yesterday counts on every surface, and
        // today's midnight belongs only to today. The scan cutoff stays live.
        reset()
        let midnight=cal.startOfDay(for:now),yStart=cal.date(byAdding:.day,value:-1,to:midnight)!
        try event(yStart,2_000_000,100_000,300_000)
        try event(midnight-1,18_000_000,4_000_000,700_000)
        try event(midnight,1_000_000,100_000,200_000)
        try event(now,2_000_000,200_000,300_000)
        try event(now+1,25_000_000,0,100)
        set(now)
        for custom in [false,true] {
            if custom {model.range(2,customDays:1)} else {model.range(0)}
            let today=try query(),comparison=today.visibleComparison(model)!
            precondition(today.count.total==3_000_000 && comparison.totals.amount.value==20_000_000)
            precondition(comparison.prior.bounds==yStart..<midnight && comparison.label=="昨日全天")
            precondition(comparison.projects.first?.before==20_000_000 && comparison.models.first?.before==20_000_000)
            precondition(comparison.totals.read.value==4_100_000 && comparison.totals.output.value==1_000_000)
            let summary=MetricComparison(\.amount,current:today.ranks.totals,verified:comparison,recorded:comparison)
            precondition(summary.change && summary.text.contains("85%") && summary.text.contains("↓"))
            let dates=CompareDates(model.periodRange,now:now)
            let full=try DateComparison(snapshot:model.snapshot,scope:model.ui.filter,net:false,dates:dates,gap:false)
            precondition(full.change == -17_000_000 && full.reference.window.bounds==comparison.prior.bounds)
            let menu=MenuQuery(capture:now,period:0,client:nil,net:false,privacyEpoch:0)
            precondition(MenuInsights.reference(menu)==comparison.prior.bounds)
            model.ui.net=true
            let net=try query()
            precondition(net.ranks.totals.amount.value==2_700_000 && net.comparison?.totals.amount.value==15_900_000)
            model.ui.net=false
        }
        model.range(0)
        set(midnight)
        let first=try query()
        precondition(first.count.total==1_000_000 && first.comparison?.totals.amount.value==20_000_000)
        set(now+1)
        let over=try query()
        precondition(over.count.total==28_000_000 && over.comparison?.totals.amount.value==20_000_000)
        model.movePeriod(-1)
        let priorDay=try query()
        precondition(priorDay.count.total==20_000_000 && priorDay.comparison?.prior.end==yStart)
        print("PASS Today and one-day custom: full yesterday, 85% drop, same baseline after crossing, input/output/cache, models, projects, sheet, menu")
        func coverage(prior:Int, current:Int, days:Int=7) throws -> PreviewQuery {
            reset()
            model.range(2,customDays:days)
            for back in Array(0..<current) + Array(days..<(days+prior)) {
                try event(cal.date(byAdding:.day,value:-back,to:now)!,1000,400,20)
            }
            set(now)
            return try query()
        }
        let sparse=try coverage(prior:6,current:1), both=sparse.visibleComparison(model)!
        precondition(both.sparseCaption=="记录天数 上期6/7 · 本期1/7")
        try render(PreviewSummary(model:model,rows:sparse.rows,ranks:sparse.ranks,comparison:both),
                   "sparse-both",width:708,height:176)
        let onlyCurrent=try coverage(prior:7,current:1)
        precondition(onlyCurrent.comparison?.sparseCaption=="本期 7 天中 1 天有记录")
        let complete=try coverage(prior:7,current:7)
        precondition(complete.comparison != nil && complete.comparison?.sparseCaption==nil)
        let onlyPrior=try coverage(prior:6,current:7)
        precondition(onlyPrior.comparison?.sparseCaption=="上期 7 天中 6 天有记录")
        let long=try coverage(prior:365,current:364,days:366)
        precondition(long.comparison?.sparseCaption=="记录天数 上期365/366 · 本期364/366")
        try render(PreviewSummary(model:model,rows:long.rows,ranks:long.ranks,comparison:long.comparison),
                   "sparse-long",width:708,height:176)
        print("PASS both sparse periods shown together, single sparse period and full coverage preserved")

        reset()
        model.range(1)
        let prior=cal.date(byAdding:.day,value:-7,to:now)!
        for time in [now,prior] {
            try event(time, time == prior ? 5000:9000, 10, 20)
            try event(time.addingTimeInterval(-10),time == prior ? 200:100,10,20,project:"B",engine:"N")
            try event(time.addingTimeInterval(-3600),50,0,3,write:nil)
            try event(time.addingTimeInterval(-1),50,10,3,tool:1)
            try event(time, 80,0,3,session:"other")
        }
        try event(now,1000,30,10,project:"C",engine:"P")
        set(now)
        let all=try query(), summary=all.comparison!
        precondition(summary.projects.count==3 && summary.projects.first?.id=="A")
        precondition(summary.projects[1].before==nil && summary.models[2].label=="−100")
        precondition(all.ranks.totals.input.known==5 && all.ranks.totals.inputWithWrite.known==6)
        try render(ComparisonDetails(model:model,ranks:all.ranks,comparison:summary),"changes",width:440,height:490)
        let id=all.rows.first{$0.total==9000}!
        model.ui.filter=SelectionScope(client:0,project:id.project,model:id.model,session:id.session,
                                       time:now.addingTimeInterval(-60)..<now.addingTimeInterval(60))
        let scoped=try query(), prev=scoped.comparison!
        precondition(scoped.ranks.totals.amount.value==9000 && prev.totals.amount.value==5000)
        precondition(prev.projects.map(\.id)==["A"] && prev.models.map(\.id)==["M"])
        precondition(prev.projects[0].now==9000 && prev.models[0].before==5000)
        print("PASS scoped time, project, model, session, tool; one-sided changes and order")

        reset()
        model.range(0)
        try event(now,100,nil,5)
        try event(cal.date(byAdding:.day,value:-1,to:now)!,100,10,5)
        set(now)
        model.ui.net=true
        let incomplete=try query()
        precondition(incomplete.comparison!.projects.isEmpty && !incomplete.ranks.totals.complete)
        precondition(incomplete.ranks.totals.netAmount.formatted(count:1)=="—")
        try event(now,40,40,0)
        set(now)
        let lowerZero=try query().ranks.totals
        precondition(lowerZero.netAmount.formatted(count:2)=="≥0")
        try event(now,40,38,2)
        set(now)
        let partial=try query()
        let known=partial.ranks.totals
        precondition(known.output.value==7 && known.amount.value==2 && known.netAmount.known==2)
        precondition(known.netAmount.formatted(count:3)=="≥2" && known.netCoverageNote != nil)
        model.ui.net=false
        let raw=try query().ranks.totals
        precondition(raw.amount.value==180 && raw.netAmount.formatted(count:3)=="≥2")
        let measured=UsageCompositionStrip.measured(raw,net:false)
        precondition(UsageCompositionStrip.segments(raw,net:false).isEmpty)
        precondition(measured.contains(.output) && measured.contains(.cache))
        precondition(measured.reduce(0){$0+$1.value(raw).value}==85)
        precondition(UsageCompositionStrip.measured(known,net:true).isEmpty)
        let cache=CacheComposition(partial.rows)
        precondition(cache.readShare==nil && cache.totals.netAmount.value==known.amount.value)
        try render(CacheMixView(totals:raw),"cache-partial",width:370,height:390)
        print("PASS cache details match the net summary for absent, partial, zero and complete reads")
        model.ui.net=true
        let verified=partial.visibleComparison(model)
        let output=MetricComparison(\.output,current:known,verified:verified,recorded:partial.comparison)
        precondition(output.change && output.text==MetricComparison.delta(now:known.output.value,before:verified!.totals.output.value) && output.text.contains("(40%)"))
        for key in [\RankTotals.amount,\.read,\.inputWithWrite] {
            precondition(!MetricComparison(key,current:known,verified:verified,recorded:partial.comparison).change)
        }
        print("PASS missing read does not suppress output comparison")
        reset()
        model.range(1)
        for (at,value) in [(now,90),(prior,60)] {
            try event(at,value,0,10)
            try event(at.addingTimeInterval(-3600),value,0,10)
            try event(at,value,0,10,tool:1)
        }
        readers[0].pendingRows=1
        readers[0].pendingFrom=prior
        readers[0].pendingThrough=prior
        set(now)
        let paired=try query()
        let hours=paired.recordedComparison(model)!.matched!
        precondition(paired.visibleComparison(model)==nil && hours.excluded==2)
        precondition(hours.current.amount.value==180 && hours.prior.amount.value==120)
        precondition(paired.ranks.totals.amount.value==270 && paired.comparison!.totals.amount.value==180)
        print("PASS only affected tool and matching hours excluded in supplemental comparison")

        reset()
        model.range(0)
        try event(now,3_000_000,0,0,tool:0)
        try event(now,2_000_000,0,0,tool:1)
        set(now)
        let together=try query()
        let project=together.ranks.projects.groups.first!
        let label=ProjectSources(project,kind:.project)
        precondition(together.ranks.projects.groups.count==1 && project.totals.amount.value==5_000_000)
        precondition(label.full=="Codex、Claude Code" && label.compact=="Codex +1")
        precondition(ProjectSources(project,kind:.model).full.isEmpty)
        let columns=RankBarColumns([project],kind:.project,model:model,denominator:5_000_000)
        precondition(columns.sources(columns.rows[0],in:190)=="Codex +1")
        precondition(columns.sources(columns.rows[0],in:510)==label.full)
        try render(PreviewRankings(model:model,projects:together.projects,models:together.models,ranks:together.ranks),"project-sources",width:728,height:285)
        model.ui.filter.client=0
        let onlyCodex=try query().ranks.projects.groups.first!
        precondition(onlyCodex.clients == [0] && onlyCodex.totals.amount.value==3_000_000)
        reset()
        try event(now,3_000_000,0,0,tool:0)
        try event(now,2_000_000,nil,0,tool:1)
        model.ui.net=true
        set(now)
        let noRead=try query().ranks.projects.groups.first!
        precondition(noRead.clients == [0] && noRead.totals.amount.value==3_000_000)
        print("PASS project attribution for shared projects, client filter and unmeasurable rows")
        let march=cal.date(from:DateComponents(year:2024,month:3,day:1,hour:12))!
        reset()
        try event(march,200,20,5)
        try event(cal.date(byAdding:.year,value:-1,to:march)!,40,0,1)
        set(march)
        model.range(3)
        let leap=try query()
        precondition(leap.comparison!.totals.amount.value==40)
        precondition(Stats(model.data(prior:true)).total==leap.comparison!.totals.amount.value)
        precondition(cal.dateComponents([.day],from:leap.comparison!.prior.start,to:leap.comparison!.current.start).day==365)
        print("PASS invalid cache, leap-year civil alignment")

        reset()
        let yesterday=cal.date(byAdding:.day,value:-1,to:now)!
        let dates=CompareDates(PeriodRange(index:0,end:now),now:now)
        func manual(_ span:CompareDates,gap:Bool=false,allow:Bool=false,filter:SelectionScope=SelectionScope())throws->DateComparison {
            set(now)
            return try DateComparison(snapshot:model.snapshot,scope:filter,net:true,dates:span,gap:gap,allowRecorded:allow)
        }
        try event(now,14,4,2,project:"B",engine:"N",archive:true)
        try event(yesterday,9,4,2,project:"B",engine:"N",archive:true)
        let archives=try manual(dates)
        precondition(archives.selected.total==10 && archives.reference.total==5 && archives.change==nil && archives.timed==nil)
        try event(now,230,30,20)
        let oneSided=try manual(dates)
        precondition(oneSided.timed==nil && oneSided.change==nil)
        try event(yesterday,120,20,10)
        try event(now,80,20,10,tool:1,project:"C",engine:"P")
        let mixed=try manual(dates)
        precondition(mixed.selected.total==270 && mixed.reference.total==105 && mixed.change==nil)
        precondition(mixed.rows.values.joined().allSatisfy{$0.delta==nil})
        guard let timed=mixed.timed else {fatalError("Missing manual timestamped comparison")}
        precondition(timed.selected==260 && timed.reference==100 && timed.change==160)
        for dim in DateComparison.Dimension.allCases {
            let list=timed.rows[dim]!
            precondition(list.count==2 && list.compactMap(\.delta).reduce(0,+)==160)
            precondition(list[0].observedChange==100 && list[1].delta==60 && list[1].observedChange==nil)
        }
        let scopedClean=try manual(dates,filter:SelectionScope(project:"A"))
        precondition(scopedClean.timed==nil && scopedClean.change==100)
        let blocked=try manual(dates,gap:true),recorded=try manual(dates,gap:true,allow:true)
        precondition(blocked.change==nil && blocked.timed==nil && recorded.recordedOnly && recorded.timed?.change==160)
        var aligned=dates
        aligned.align=true
        let matched=try manual(aligned)
        precondition(!dates.align && mixed.reference.window.end==cal.startOfDay(for:now))
        precondition(matched.reference.window.end==yesterday && matched.change==nil && matched.timed?.change==160)
        try event(yesterday,160,0,10)
        let equal=try manual(dates)
        precondition(equal.timed?.change==0 && equal.change==nil)
        try event(now,400,nil,10)
        let missing=try manual(dates)
        precondition(missing.timed==nil && missing.change==nil)
        print("PASS mixed archive manual comparison preserves totals, matches scoped groups and guards gaps, elapsed time and missing amounts")
    }
}
