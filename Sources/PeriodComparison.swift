import Foundation

// Built alongside the current query, never on hover or a SwiftUI redraw.
// Calendar presets use civil days. Only the 24-hour preset uses elapsed time.
struct PeriodComparison {
    struct Gap:Hashable {
        let tool:String, start:Date, end:Date
    }
    struct Window {
        let start, end: Date
        let partial,elapsed: Bool
        let days:Int
        init(start:Date,end:Date,partial:Bool,elapsed:Bool=false) {
            self.elapsed=elapsed
            self.start=start; self.end=end; self.partial=partial
            let cal=calendar, endDay=cal.startOfDay(for:end)
            let distance=cal.dateComponents([.day],from:cal.startOfDay(for:start),to:endDay).day ?? 0
            days=distance + (partial || end != endDay ? 1 : 0)
        }
        func includes(_ date: Date) -> Bool {
            date >= start && (partial ? date <= end : date < end)
        }
        var bounds:Range<Date> {
            let right=partial ? Date(timeIntervalSinceReferenceDate:end.timeIntervalSinceReferenceDate.nextUp) : end
            return start..<right
        }
        var overviewCaption:String {
            if !elapsed, calendar.isDate(start,inSameDayAs:end) {
                return localText(start,"yyyy/M/d HH:mm")+"–"+localText(end,"HH:mm")
            }
            return formatted(showSeconds:false)
        }
        var caption:String {formatted(showSeconds:true)}
        private func formatted(showSeconds:Bool)->String {
            if elapsed {
                let date = showSeconds ? "yyyy/M/d HH:mm:ss" : "M/d HH:mm"
                let zone = calendar.timeZone
                let offset = zone.secondsFromGMT(for:start) != zone.secondsFromGMT(for:end) ? " Z" : ""
                return localText(start,date+offset)+" – "+localText(end,date+offset)
            }
            let cal=calendar, fromMidnight=start == cal.startOfDay(for:start)
            // A billing period ending at midnight does not include renewal day.
            if fromMidnight, !partial, end == cal.startOfDay(for:end),
               let last=cal.date(byAdding:.day,value:-1,to:end) {
                let first=localText(start,"yyyy/M/d")
                return last == start ? first : first+" – "+localText(last,"yyyy/M/d")
            }
            let sameDay=cal.isDate(start,inSameDayAs:end)
            let lo = localText(start, fromMidnight && !sameDay ? "yyyy/M/d" : "yyyy/M/d HH:mm")
            let seconds=showSeconds && partial && cal.component(.second,from:end) != 0
            let hi = localText(end, (sameDay ? "" : "yyyy/M/d ")+(seconds ? "HH:mm:ss":"HH:mm"))
            return lo + " – " + hi
        }
    }

    struct Change: Identifiable {
        let id: String
        let now, before: Int?
        // Rank one-sided records by their size but never report missing data as zero.
        var weight: Int {
            if let now, let before { return abs(now - before) }
            return now ?? before ?? 0
        }
        var label: String {
            switch (now,before) {
            case let (.some(a),.some(b)): return PeriodComparison.signed(a-b)
            case let (.some(a),nil): return L("仅本期 ","Current only: ") + short(a)
            case let (nil,.some(b)): return L("仅上期 ","Previous only: ") + short(b)
            default: return "—"
            }
        }
    }

    // Project exclusions into the same calendar window as the baseline.
    // Merge overlapping and adjacent intervals so splitting one rule in two
    // doesn't turn a symmetric exclusion into a false warning.
    private static func unequal(_ gaps:[Gap],current:Window,prior:Window,matchEnd:Bool,shift:(Date)->Date?)->Bool {
        guard !gaps.isEmpty else {return false}
        func clipped(_ window:Window,project:Bool)->[Gap]? {
            let bounds=window.bounds, target=prior.bounds
            var spans=[Gap]()
            for gap in gaps where gap.start<bounds.upperBound && gap.end>bounds.lowerBound {
                let start=max(gap.start,bounds.lowerBound), end=min(gap.end,bounds.upperBound)
                if project {
                    guard let lo=start==bounds.lowerBound ? target.lowerBound : shift(start),
                          let hi=matchEnd && end==bounds.upperBound ? target.upperBound : shift(end),
                          lo<hi, lo>=target.lowerBound, hi<=target.upperBound else {return nil}
                    spans.append(Gap(tool:gap.tool,start:lo,end:hi))
                } else {spans.append(Gap(tool:gap.tool,start:start,end:end))}
            }
            spans.sort {$0.tool == $1.tool ? $0.start<$1.start : $0.tool<$1.tool}
            var merged=[Gap]()
            for gap in spans {
                if let last=merged.last,last.tool==gap.tool,last.end>=gap.start {
                    merged[merged.count-1]=Gap(tool:gap.tool,start:last.start,end:max(last.end,gap.end))
                } else {merged.append(gap)}
            }
            return merged
        }
        return clipped(current,project:true) != clipped(prior,project:false)
    }
    // Keep the original totals for the chart and attribution. A second
    // calculation in Details compares like hours for the affected tool.
    struct MatchedHours {
        var current=RankTotals(),prior=RankTotals()
        var excluded=0
        private var omitted=[Int:[Range<Date>]]()
        init?(key:QueryKey,current:Window,prior:Window) {
            guard !key.missing.isEmpty,key.renewal==nil else {return nil}
            let c=calendar
            let unit:Calendar.Component=key.period.isLast24Hours ? .second : key.period.index==3 ? .year:.day
            let step=unit == .second ? 86400 : unit == .year ? 1:key.period.days
            for (client,spans) in key.missing {
                for (window,shift) in [(current,-step),(prior,step)] {
                    for span in spans where span.upperBound>=window.start && span.lowerBound<window.bounds.upperBound {
                        guard let start=c.dateInterval(of:.hour,for:max(span.lowerBound,window.start))?.start,
                              let end=c.dateInterval(of:.hour,for:min(span.upperBound,window.end))?.end,
                              let a=c.date(byAdding:unit,value:shift,to:start),
                              let b=c.date(byAdding:unit,value:shift,to:end),a<b,
                              c.date(byAdding:unit,value:-shift,to:a)==start,c.date(byAdding:unit,value:-shift,to:b)==end,
                              end.timeIntervalSince(start)==b.timeIntervalSince(a)
                        else {return nil}
                        if key.period.isLast24Hours {
                            // Rounding a gap to an hour can cross the moving boundary.
                            // Clip before shifting so a gap on one side cannot also
                            // remove unrelated events from the other period.
                            let clipped=(start..<end).clamped(to:window.bounds)
                            let seconds=TimeInterval(shift)
                            omitted[client,default:[]].append(contentsOf:[
                                clipped,clipped.lowerBound.addingTimeInterval(seconds)..<clipped.upperBound.addingTimeInterval(seconds)
                            ])
                        } else {
                            omitted[client,default:[]].append(contentsOf:[start..<end,a..<b])
                        }
                    }
                }
            }
            if omitted.isEmpty {return nil}
        }
        mutating func add(_ event:Event,amount:Int?,previous:Bool) {
            if omitted[event.client]?.contains(where:{$0.contains(event.row.date)})==true {excluded+=1;return}
            if previous {prior.add(event.row,amount:amount)} else {current.add(event.row,amount:amount)}
        }
    }
    // The dashboard keeps all recorded totals. A request without its own
    // timestamp cannot contribute to a claim about a particular hour or day.
    // These intersections use the same fully filtered events as the four
    // deltas. Never substitute them for the full ranking or project share.
    struct TimedGroups {
        var totals=RankTotals()
        var models=[String:UsageSum]()
        var mix=[String:[String:UsageSum]]()
        mutating func add(_ event:Event,net:Bool) {
            let value=event.amount(net:net)
            totals.add(event.row,amount:value)
            models[event.model,default:UsageSum([],net:net)].add(value)
            mix[event.project,default:[:]][event.model,default:UsageSum([],net:net)].add(value)
        }
    }
    struct TimedPair {
        let selected,reference:TimedGroups
        var current:RankTotals {selected.totals}
        var prior:RankTotals {reference.totals}
        static var label:String { L("仅比较有准确时间的记录","Changes use timestamped records only") }
    }
    let timed:TimedPair?
    let matched:MatchedHours?
    var recordedOnly=false
    let unequalGaps:Bool
    // Archived amounts still count. The archive date cannot establish
    // which comparison window a request actually belongs to.
    let archiveNotice:String?
    static func archiveNotice(current:Bool,prior:Bool)->String? {
        guard current || prior else {return nil}
        let period=current && prior ? L("两期","both periods") : current ? L("本期","this period"):L("上期","the previous period")
        return L("\(period)部分记录只有归档日期，暂不比较用量。","Some records in \(period) have only an archive date. Usage can’t be compared.")
    }
    let current, prior: Window
    let label: String
    let totals: RankTotals
    let projects, models: [Change]
    // The summary deliberately shows three changes. The analysis pages also
    // need the full, scoped intersections, including actual recorded zeroes.
    let previousMix: [String: [String: UsageSum]]
    let projectMovement, modelMovement:Change?
    let baseline: GrowthBaseline
    let currentRecordedDays, priorRecordedDays:Int
    // Compare calendar days only when both measured intervals contain
    // whole days. A partial first day must never look like a full day.
    func dailyMeans(_ currentTotal:Int)->(prior:Double,current:Double)? {
        guard !current.elapsed,!current.partial,!prior.partial,current.days>0,prior.days>0,
              !unequalGaps,archiveNotice == nil,totals.complete,currentRecordedDays>0,priorRecordedDays>0,
              [prior.start,prior.end,current.start,current.end].allSatisfy({calendar.startOfDay(for:$0)==$0})
        else {return nil}
        return (Double(totals.amount.value)/Double(prior.days),Double(currentTotal)/Double(current.days))
    }
    var sparseCaption:String? {
        guard !current.elapsed,priorRecordedDays > 0 else {return nil}
        if priorRecordedDays < prior.days && currentRecordedDays < current.days {
            return L("记录天数 上期\(priorRecordedDays)/\(prior.days) · 本期\(currentRecordedDays)/\(current.days)","Active days: previous \(priorRecordedDays)/\(prior.days) · current \(currentRecordedDays)/\(current.days)")
        }
        if priorRecordedDays < prior.days {return L("上期 \(prior.days) 天中 \(priorRecordedDays) 天有记录","Previous period: \(priorRecordedDays) of \(prior.days) days with records")}
        if currentRecordedDays < current.days {return L("本期 \(current.days) 天中 \(currentRecordedDays) 天有记录","Current period: \(currentRecordedDays) of \(current.days) days with records")}
        return nil
    }
    var recordedDays:String {
        L("有记录的天数　上期 \(priorRecordedDays)/\(prior.days) · 本期 \(currentRecordedDays)/\(current.days)","Days with records: previous \(priorRecordedDays)/\(prior.days) · current \(currentRecordedDays)/\(current.days)")
    }

    static func uniqueTime(_ date:Date,_ time:DateComponents)->Bool {
        let cal=calendar
        guard let day=cal.dateInterval(of:.day,for:date) else {return false}
        guard day.duration > 86400 else {return true}
        // Both occurrences of a repeated clock reading look identical in
        // DateComponents. Never silently choose one for a comparison.
        func match(_ policy:Calendar.RepeatedTimePolicy)->Date? {
            cal.date(bySettingHour:time.hour!,minute:time.minute!,second:time.second!,of:date,
                     matchingPolicy:.strict,repeatedTimePolicy:policy)
        }
        guard let first=match(.first) else {return false}
        return first==match(.last)
    }

    // Use the exact same half-open bounds as the chart. A 24-hour period
    // may cover one, two or three calendar dates around a DST transition.
    static func elapsedWindows(_ interval:Range<Date>)->(current:Window,prior:Window) {
        let a=interval.lowerBound,b=interval.upperBound
        return (Window(start:a,end:b,partial:false,elapsed:true),
                Window(start:a.addingTimeInterval(-86400),end:b.addingTimeInterval(-86400),partial:false,elapsed:true))
    }

    static func calendarLabel(_ span:PeriodRange,live:Bool)->String {
        if span.index==3 {return live ? L("去年截至对应日期","Last year through the same date"):L("上一年","Previous year")}
        if span.days==1 {return live ? L("昨日全天","Yesterday’s total"):L("前一天","Previous day")}
        return L("前 \(span.days) 天","Previous \(AppLanguage.count(String(span.days),"day"))")
    }

    // The chart and the comparison sheet must use identical clock, renewal,
    // and leap-day rules. No database reads are needed to resolve the windows.
    static func windows(key:QueryKey,asOf:Date)->(current:Window,prior:Window,label:String,unequalGaps:Bool)? {
        guard !key.period.isAllTime else {return nil}
        let span = key.period, cal = calendar
        let interval = key.scope.time.map { $0.clamped(to: span.bounds) } ?? span.bounds
        if span.isLast24Hours {
            let upper=min(interval.upperBound,Date(timeIntervalSinceReferenceDate:asOf.timeIntervalSinceReferenceDate.nextUp))
            guard interval.lowerBound<upper else {return nil}
            let pair=elapsedWindows(interval.lowerBound..<upper)
            let label=key.scope.time == nil ? L("前 24 小时","Previous 24 hours") : L("24 小时前同一时段","Same interval 24 hours earlier")
            let excluded=unequal(key.gaps,current:pair.current,prior:pair.prior,matchEnd:true) { $0.addingTimeInterval(-86400) }
            return (pair.current,pair.prior,label,excluded)
        }
        let cutoff = min(asOf, interval.upperBound)
        let open = cutoff < interval.upperBound
        let historical = asOf >= span.endExclusive
        let previousCycle:Range<Date>?
        let shiftDays:Int
        if let schedule=key.renewal {
            // Anchor both cycles to the original renewal rule, including a
            // shortened February. The visible period may still be in progress.
            guard let cycle=schedule.cycle(on:span.start), cycle.lowerBound==span.start,
                  span.endExclusive<=cycle.upperBound, !historical || span.endExclusive==cycle.upperBound,
                  key.scope.time == nil || key.scope.time == interval,
                  let previous=schedule.cycle(on:span.start.addingTimeInterval(-1)),
                  previous.upperBound==span.start,
                  let days=cal.dateComponents([.day],from:previous.lowerBound,to:span.start).day else {return nil}
            previousCycle=previous
            shiftDays=days
        } else {
            previousCycle=nil
            shiftDays=span.days
        }
        let clock:Set<Calendar.Component>=[.hour,.minute,.second]
        func shifted(_ date: Date) -> Date? {
            let year=span.index==3
            guard let result=cal.date(byAdding:year ? .year:.day,value:year ? -1 : -shiftDays,to:date) else {return nil}
            let time=cal.dateComponents(clock,from:date)
            guard time==cal.dateComponents(clock,from:result),
                  Self.uniqueTime(date,time),Self.uniqueTime(result,time) else {return nil}
            return result
        }
        // Calendar presets, custom dates and the menu share the date picker’s
        // full reference dates. Only the current side stops at the last scan.
        if previousCycle == nil && key.scope.time == nil {
            guard let pair=try? CompareDates(span,now:asOf).calendarWindows(at:asOf) else {return nil}
            let gaps=Self.unequal(key.gaps,current:pair.selected,prior:pair.reference,
                                  matchEnd:!pair.selected.partial,shift:shifted)
            return (pair.selected,pair.reference,Self.calendarLabel(span,live:pair.selected.partial),gaps)
        }
        // A complete calendar cell maps to one local day. Translating both
        // endpoints independently would include Feb 29 when comparing Feb 28.
        let calendarSelection = previousCycle == nil && key.scope.time != nil &&
            interval.lowerBound == cal.startOfDay(for:interval.lowerBound) &&
            interval.upperBound == cal.startOfDay(for:interval.upperBound)
        let selectedDay = calendarSelection && cal.date(byAdding:.day,value:1,to:interval.lowerBound) == interval.upperBound
        // Historical cycles compare in full even when lengths differ.
        // A selected hour/day or unfinished cycle must fit without truncation.
        let wholeCycle = previousCycle != nil && historical && key.scope.time == nil
        guard interval.lowerBound <= cutoff, let lo = shifted(interval.lowerBound) else {return nil}
        // Match one complete hour to one chart bucket. Shifting its exclusive
        // end separately can choose the second 01:00 and include an extra hour.
        let selectedHour = key.scope.time != nil && !open &&
            cal.dateInterval(of:.hour,for:interval.lowerBound)==DateInterval(start:interval.lowerBound,end:cutoff)
        let hi:Date
        if selectedHour {
            guard let hour=cal.dateInterval(of:.hour,for:lo),hour.start==lo,
                  hour.duration==cutoff.timeIntervalSince(interval.lowerBound) else {return nil}
            hi=hour.end
        } else if calendarSelection && (open || selectedDay) {
            // A live month or multi-day chart selection includes all of the
            // corresponding reference date, even before today's first hour.
            let last=selectedDay ? lo:shifted(cal.startOfDay(for:cutoff))
            guard let last,let end=cal.date(byAdding:.day,value:1,to:last) else {return nil}
            hi=end
        } else {
            guard let end=wholeCycle ? previousCycle?.upperBound:shifted(cutoff) else {return nil}
            hi=end
        }
        guard lo < hi || (open && lo == hi) else {return nil}
        // A selected leap day or nonexistent DST hour has no matching clock
        // interval. Avoid silently comparing an adjacent day or hour instead.
        if key.scope.time != nil {
            let fields:Set<Calendar.Component> = span.index == 3 ? [.month,.day,.hour,.minute] : [.hour,.minute]
            guard cal.dateComponents(fields,from:lo) == cal.dateComponents(fields,from:interval.lowerBound),
                  (calendarSelection && open) || selectedDay || selectedHour || cal.dateComponents(fields,from:hi) == cal.dateComponents(fields,from:cutoff) else { return nil }
        }
        let current = Window(start:interval.lowerBound, end:cutoff, partial:open)
        let prior = Window(start:lo, end:hi, partial:open && !calendarSelection)
        let label:String
        if let previousCycle {
            guard previousCycle.contains(lo), prior.bounds.upperBound<=previousCycle.upperBound else {return nil}
            label=wholeCycle ? L("上个订阅周期","Previous billing cycle") : L("上个订阅周期同期","Same point last cycle")
        } else {
            if selectedDay && span.days==1 {
                label=Self.calendarLabel(span,live:open)
            } else if selectedDay {
                label=L("上期对应日全天","Full corresponding day")
            } else if calendarSelection {
                label=L("上期对应日期","Corresponding dates last period")
            } else {
                label=span.days==1 && !historical ? L("昨日同一时段","Same interval yesterday"):L("上期同一时段","Same interval last period")
            }
        }
        // Never stretch an exclusion across the rest of a day or billing cycle.
        return (current,prior,label,Self.unequal(key.gaps,current:current,prior:prior,
                                                matchEnd:!wholeCycle && current.partial==prior.partial,shift:shifted))
    }
    // Use the same civil-day index at both levels. Exact inclusion is
    // determined by Window, including a partial or rolling cutoff.
    static func candidates(_ prior:Window, in snapshot:Snapshot)->[Event] {
        let cal=calendar,hi=prior.end,lo=prior.start,open=prior.partial
        let today = cal.startOfDay(for:snapshot.captured)
        func distance(_ date: Date) -> Int {
            cal.dateComponents([.day],from:cal.startOfDay(for:date),to:today).day!
        }
        let firstDay = distance(hi) + (!open && hi == cal.startOfDay(for:hi) ? 1 : 0)
        return snapshot.slice(firstDay,distance(lo)+1)
    }
    init?(key: QueryKey, snapshot: Snapshot, ranks: RankData, rows:[Event]) throws {
        guard let pair=Self.windows(key:key,asOf:snapshot.captured) else {return nil}
        (current,prior,label,unequalGaps)=pair
        var paired=MatchedHours(key:key,current:current,prior:prior)
        let filter = key.scope.replacingTimeBounds(prior.bounds)
        var history = GrowthBaseline()
        var mix = [String: [String: UsageSum]]()
        var base = RankTotals(), byProject = [String:Int](), byModel = [String:Int]()
        var days=Set<Int>()
        let candidates = Self.candidates(prior,in:snapshot)
        for e in candidates {
            try Task.checkCancellation()
            guard prior.includes(e.row.date) else {continue}
            history.record(e,scope:filter,net:key.net)
            guard filter.contains(e) else {continue}
            days.insert(e.day)
            let value = e.amount(net:key.net)
            base.add(e.row,amount:value)
            paired?.add(e,amount:value,previous:true)
            mix[e.project,default:[:]][e.model,default:UsageSum([],net:key.net)].add(value)
            if let value {
                byProject[e.project,default:0] += value
                byModel[e.model,default:0] += value
            }
        }
        if paired != nil {
            for event in rows {
                try Task.checkCancellation()
                paired?.add(event,amount:event.amount(net:key.net),previous:false)
            }
        }
        if (ranks.totals.hasArchiveTime || base.hasArchiveTime) && !unequalGaps && base.count>0 {
            var a=TimedGroups(),b=TimedGroups()
            for event in rows where !event.row.archiveTime {
                try Task.checkCancellation()
                a.add(event,net:key.net)
            }
            for event in candidates where !event.row.archiveTime && prior.includes(event.row.date) && filter.contains(event) {
                try Task.checkCancellation()
                b.add(event,net:key.net)
            }
            timed = a.totals.count>0 && b.totals.count>0 ? TimedPair(selected:a,reference:b):nil
        } else {timed=nil}
        matched=paired
        totals = base
        previousMix = mix
        archiveNotice=Self.archiveNotice(current:ranks.totals.hasArchiveTime,prior:base.hasArchiveTime)
        baseline = archiveNotice == nil ? history:GrowthBaseline()
        priorRecordedDays=days.count
        currentRecordedDays=Set(rows.lazy.map(\.day)).count
        guard archiveNotice == nil, ranks.totals.complete && base.complete else {
            projects = []; models = []
            projectMovement=nil; modelMovement=nil
            return
        }
        // Facet lists deliberately ignore their own filter. Reapply just
        // that key so a selected project cannot pull in other projects.
        let totalChange=ranks.totals.amount.value-base.amount.value
        func leaders(_ list: RankList, _ selected: String?, _ previous: [String:Int]) -> ([Change],Change?) {
            var unseen = previous
            var changes = [Change]()
            for group in list.groups where selected == nil || group.id == selected {
                changes.append(Change(id:group.id,now:group.totals.amount.value,before:unseen.removeValue(forKey:group.id)))
            }
            changes += unseen.map { Change(id:$0.key,now:nil,before:$0.value) }
            let sorted=changes.filter { $0.weight > 0 }.sorted {
                $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight
            }
            // A large decrease or a one-sided record cannot explain growth.
            let movement=sorted.first { row in
                guard let now=row.now, let before=row.before else {return false}
                return (totalChange>0 && now>before) || (totalChange<0 && now<before)
            }
            return (Array(sorted.prefix(3)),movement)
        }
        (projects,projectMovement) = leaders(ranks.projects,filter.project,byProject)
        (models,modelMovement) = leaders(ranks.models,filter.model,byModel)
    }

    static func signed(_ value: Int) -> String {
        value == 0 ? L("持平","No change") : (value > 0 ? "+" : "−") + short(abs(value))
    }

    // Very large increases are easier to read as a ratio of totals. This
    // always means current / prior, not the percentage-point change.
    static func largeMultiple(_ now:Int, from before:Int) -> String? {
        guard before > 0, Double(now) / Double(before) >= 10 else {return nil}
        return UsageFactor.text(Double(now), Double(before)) + L(" 倍","×")
    }

    func change(_ now: Int, from before: Int) -> String {
        if before == now { return L("持平","No change") }
        if before == 0 { return Self.signed(now) }
        if let factor = Self.largeMultiple(now, from:before) {return L("上期的 ","vs. last period: ") + factor}
        let ratio = Double(abs(now - before)) / Double(before) * 100
        // Only an actual zero may be described as a 100% drop.
        if now > 0 && now < before && ratio >= 99.95 {
            return "↓ " + (ratio >= 99.995 ? ">99.99%" : String(format:"%.2f%%",ratio))
        }
        let fmt = ratio < 1 ? "%.2f%%" : "%.1f%%"
        let pct = ratio < 0.01 ? "<0.01%" : String(format:fmt,ratio)
        return (now > before ? "↑ " : "↓ ") + pct
    }
}
