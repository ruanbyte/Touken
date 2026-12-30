import Foundation

// Personal classification and exclusion never rewrite the manufacturer's log or ledger.
struct LocalRules: Codable, Equatable, Sendable {
    struct Group: Codable, Equatable, Identifiable {
        var id = "group-" + UUID().uuidString
        var title:String
        var keys:Set<String>
    }
    struct Exclusion: Codable, Equatable, Identifiable {
        var id = UUID()
        let tool:String?
        let start:Date
        let end:Date
        var operation:UUID?
        // nil for date-based and legacy rules. A timestamp rounded down to the
        // second can predate the pause even when the event arrived during it.
        var seenAtStart:Set<String>?
        var coverageStart:Date {seenAtStart == nil ? start:start.wholeSecond}
        func hides(_ date:Date, _ source:String, id:String?=nil)->Bool {
            guard (tool == nil || tool == source), date < end else {return false}
            guard let seenAtStart, date == start.wholeSecond else {return date >= start}
            return id.map { !seenAtStart.contains($0) } ?? true
        }
        var title:String {
            let pattern = seenAtStart == nil ? "yyyy/M/d HH:mm":"yyyy/M/d HH:mm:ss"
            return (tool ?? L("全部工具","All Tools")) + " · " + localText(start,pattern) + " – " + localText(end,pattern)
        }
    }
    struct ExclusionGroup:Identifiable {
        let id:UUID
        var items:[Exclusion]
        var pauseTitle:String {
            let start=items.map(\.start).min()!, end=items.map(\.end).max()!
            let seconds=end.timeIntervalSince(start)
            let duration=seconds < 1 ? L("不足 1 秒","Less than a second"):Duration.seconds(seconds.rounded()).formatted(.time(pattern:.hourMinuteSecond))
            let scope=items.count == clients.count ? L("暂停全部","All tools paused"):L("暂停 \(items.count) 个工具","Paused \(items.count) tool\(items.count == 1 ? "" : "s")")
            return scope+" · "+localText(start,"yyyy/M/d HH:mm:ss")+" · "+duration
        }
    }
    var exclusionGroups:[ExclusionGroup] {
        var result=[ExclusionGroup](), indices=[UUID:Int]()
        for item in exclusions {
            let key=item.operation ?? item.id
            if let index=indices[key] {result[index].items.append(item)}
            else {
                indices[key]=result.count
                result.append(ExclusionGroup(id:key,items:[item]))
            }
        }
        return result
    }
    var groups:[Group] = []
    var exclusions:[Exclusion] = []
    var pausedSince:[String:Date] = [:]
    private var pausedBoundary:[String:Set<String>]?
    var allSuspended:Set<String>?
    // A missing preference is normal on first launch. An unreadable preference
    // may be the only record of pauses or exclusions and must stay untouched.
    private(set) var unreadable=false
    private enum CodingKeys:String,CodingKey {
        case groups,exclusions,pausedSince,pausedBoundary,allSuspended
    }
    mutating func beginPause(_ tool:String, rows:[MeasureRow], now:Date) {
        let second=now.wholeSecond
        pausedSince[tool]=now
        if pausedBoundary == nil {pausedBoundary=[:]}
        pausedBoundary?[tool]=Set(rows.lazy.filter{$0.date==second}.map(\.id))
    }
    mutating func forgetPausedRows(_ tool:String) {
        // Keep the pause decision open. An empty set excludes the entire
        // rounded second on skip. Older pauses without witnesses stay nil.
        guard pausedBoundary?[tool] != nil else {return}
        pausedBoundary?[tool] = pausedSince[tool] == nil ? nil : []
    }
    mutating func finishPause(_ tool:String, includeGap:Bool, now:Date, operation:UUID?) {
        guard includeGap || pausedSince[tool].map({$0<now}) == true else {return}
        let seen=pausedBoundary?.removeValue(forKey:tool)
        guard let start=pausedSince.removeValue(forKey:tool),!includeGap else {return}
        exclusions.append(Exclusion(tool:tool,start:start,end:now,operation:operation,seenAtStart:seen))
    }
    mutating func beginAll(_ tools:Set<String>,readings:[Reading],now:Date) {
        allSuspended=tools
        for tool in tools {
            beginPause(tool,rows:readings.first{$0.tool==tool}?.rows ?? [],now:now)
        }
    }
    func canSkipPause(at now:Date)->Bool {
        guard let names=allSuspended else {return false}
        return names.allSatisfy {canSkipPause($0,at:now)}
    }
    func canSkipPause(_ tool:String,at now:Date)->Bool {
        pausedSince[tool].map{$0<now} == true
    }
    func skipSyncWarning(_ tools:Set<String>)->String? {
        let names=clients.filter {tool in
            tools.contains(tool) && pausedSince[tool] != nil &&
            !exclusions.contains(where:{$0.tool==nil || $0.tool==tool})
        }.joined(separator:L("、",", "))
        guard !names.isEmpty else {return nil}
        return L("跳过暂停期间会排除这段用量，\(names) 的所有日期都将无法同步。可在「数据管理」取消排除。","Skipping the gap excludes those records and blocks sync for all dates for \(names). Remove the exclusion in Data Management to restore sync.")
    }
    mutating func finishAll(includeGap:Bool,now:Date) {
        guard let names=allSuspended,includeGap || canSkipPause(at:now) else {return}
        let operation=UUID()
        for name in names.sorted() {
            finishPause(name,includeGap:includeGap,now:now,operation:operation)
        }
        allSuspended=nil
    }
    static let key="localRules163"
    init(_ defaults:UserDefaults?=nil) {
        guard let value=defaults?.object(forKey:Self.key) else {return}
        guard let data=value as? Data,let saved=try? JSONDecoder().decode(Self.self,from:data),
              saved.isValid else {unreadable=true;return}
        self=saved
    }
    private var isValid:Bool {
        let tools=Set(clients)
        var projects=Set<String>()
        return Set(groups.map(\.id)).count==groups.count &&
            groups.allSatisfy { group in
                !group.id.isEmpty && !group.title.isEmpty && !group.keys.isEmpty &&
                group.keys.allSatisfy { !$0.isEmpty && $0 != "-" && projects.insert($0).inserted }
            } &&
            Set(exclusions.map(\.id)).count==exclusions.count &&
            exclusions.allSatisfy { $0.start<$0.end && ($0.tool.map(tools.contains) ?? true) } &&
            (allSuspended ?? []).isSubset(of:tools) && Set(pausedSince.keys).isSubset(of:tools)
    }
    var hasProjection: Bool { !groups.isEmpty || !exclusions.isEmpty }
    mutating func exclude(_ tool:String?,from:Date,until:Date) {
        guard from<until else {return}
        exclusions.append(Exclusion(tool:tool,start:from,end:until))
    }
    func visible(_ date:Date,_ tool:String,id:String?=nil)->Bool { !unreadable && !exclusions.contains{$0.hides(date,tool,id:id)} }

    // A tool failure or user request can fall in an excluded interval
    // without any token measurement there. Keep visible charges, suppress
    // the entire turn's labels and counters in every projected copy.
    @discardableResult
    private func redactTurn(_ row:inout MeasureRow,tool:String)->Bool {
        guard !exclusions.isEmpty, let note=row.turnEvidence else {return false}
        let overlap=exclusions.contains { rule in
            guard rule.tool==nil || rule.tool==tool else {return false}
            guard let first=note.earliest,let last=note.latest else {return true}
            return first < rule.end && last >= rule.coverageStart
        }
        if overlap {row.omitTurn()}
        return overlap
    }

    // Re-label exactly the same project(s). Never expand A into A+B when the
    // user is about to export a filtered list. A stale chip stays removable.
    func preserving(_ selection:SelectionScope,from old:LocalRules)->SelectionScope {
        guard let key=selection.project, old.groups != groups else {return selection}
        let keys=old.groups.first{$0.id==key}?.keys ?? [key]
        var result=selection
        if let replacement=groups.first(where:{$0.keys==keys}) {result.project=replacement.id}
        else if keys.count==1 {result.project=keys.first}
        return result
    }
    // A frozen menu selection must stay frozen. Reapply visibility to those
    // records only; rebuilding it from the live ledger could silently add rows.
    func projecting(_ report:FocusedReport,from old:LocalRules)->FocusedReport {
        var previous=report.previous
        previous.filter=preserving(previous.filter,from:old)
        let rows=report.rows.compactMap { event -> Event? in
            var row=event.row
            guard visible(row.date,clients[event.client],id:row.id) else {return nil}
            redactTurn(&row,tool:clients[event.client])
            row.displayGroup=nil
            if let group=groups.first(where:{$0.keys.contains(row.origin.key)}) {
                row.displayGroup=Origin(key:group.id,name:group.title)
            }
            return Event(row:row,client:event.client,day:event.day,minute:event.minute)
        }
        return FocusedReport(captured:report.captured,rows:rows,bounds:report.bounds,sourceTitle:report.sourceTitle,
                             client:report.client,session:report.session,period:report.period,
                             sessionFilter:report.sessionFilter,previous:previous)
    }
    func refreshed(_ batch:[SourceUpdate],raw:Snapshot,visible:Snapshot,paused:Set<String>)->(Snapshot,Snapshot)? {
        guard let next=LiveSources.merging(batch,into:raw,paused:paused) else {return nil}
        guard hasProjection,raw.sharesDay(with:next),!raw.readings.isEmpty,
              raw.readings.count==next.readings.count,visible.readings.count==next.readings.count
        else {return (next,project(next))}
        // Only reuse a prefix the reader proved immutable. A rule change,
        // retraction, a replacement ledger or a day boundary rebuilds it.
        var result=next.readings
        for i in result.indices {
            let old=raw.readings[i],shown=visible.readings[i]
            var updated=result[i]
            guard old.tool==updated.tool,shown.tool==old.tool else {return (next,project(next))}
            let unchanged=updated.revision==old.revision && updated.events==old.events
            guard unchanged || (updated.appendedTo==old.revision && updated.events>old.events)
            else {return (next,project(next))}
            let tail=updated.rows.dropFirst(old.events)
            updated.rows=shown.rows
            updated.total=shown.total
            updated.today=shown.today
            updated.incomplete=shown.incomplete
            updated.latest=shown.latest
            for var row in tail where self.visible(row.date,updated.tool,id:row.id) {
                redactTurn(&row,tool:updated.tool)
                if let group=groups.first(where:{$0.keys.contains(row.origin.key)}) {
                    row.displayGroup=Origin(key:group.id,name:group.title)
                }
                updated.rows.append(row)
                updated.total+=row.total
                if !row.missing.intersection([.input,.read,.output]).isEmpty {updated.incomplete+=1}
                if calendar.isDate(row.date,inSameDayAs:next.captured),row.date<=next.captured {updated.today+=row.total}
                updated.latest=max(updated.latest ?? .distantPast,row.date)
            }
            if updated.events==shown.events {updated.revision=shown.revision;updated.appendedTo=nil}
            else {updated.appendedTo=shown.revision}
            result[i]=updated
        }
        return (next,Snapshot(result,now:next.captured,previous:visible))
    }
    func project(_ source:Snapshot)->Snapshot {
        guard !unreadable else {return Snapshot(now:source.captured)}
        guard hasProjection else {return source}
        var map=[String:Group]()
        for group in groups {
            for key in group.keys where key != "-" {map[key]=group}
        }
        var readings=source.readings
        for i in readings.indices {
            var r=readings[i]
            let name=r.tool, relevant=exclusions.filter{$0.tool==nil || $0.tool==name}
            guard !r.rows.isEmpty else {continue}
            if !relevant.isEmpty {
                let count=r.events
                r.rows.removeAll { row in relevant.contains{$0.hides(row.date,name,id:row.id)} }
                var changed=r.events != count
                for j in r.rows.indices where redactTurn(&r.rows[j],tool:name) {changed=true}
                if changed {r.revision=UUID()}
                r.total=r.rows.reduce(0){$0+$1.total}
                r.incomplete=r.rows.count{!$0.missing.intersection([.input,.read,.output]).isEmpty}
                let midnight=calendar.startOfDay(for:source.captured)
                r.today=r.rows.reduce(0){$0+($1.date >= midnight && $1.date<=source.captured ? $1.total : 0)}
                r.latest=r.rows.map(\.date).max()
            }
            if !map.isEmpty {
                for j in r.rows.indices {
                    if let group=map[r.rows[j].origin.key] {
                        r.rows[j].displayGroup=Origin(key:group.id,name:group.title)
                    }
                }
            }
            r.appendedTo=nil
            readings[i]=r
        }
        return Snapshot(readings,now:source.captured)
    }
}

private extension Date {
    var wholeSecond:Date {Date(timeIntervalSince1970:timeIntervalSince1970.rounded(.down))}
}

extension Model {
    var originalSnapshot:Snapshot { unmodified ?? snapshot }
    @discardableResult func updateRules(_ mutate:(inout LocalRules)->Void)->Bool {
        guard !readingBlocked else {return false}
        var next=rules
        mutate(&next)
        guard next != rules else {return true}
        guard let bytes=try? JSONEncoder().encode(next) else {return false}
        let refresh=next.groups != rules.groups || next.exclusions != rules.exclusions
        let raw=originalSnapshot
        localPreferences?.set(bytes,forKey:LocalRules.key)
        let old=rules
        rules=next
        if refresh {
            ui.privacyEpoch += 1
            ui.filter=next.preserving(ui.filter,from:old)
            if let report=ui.report {ui.report=next.projecting(report,from:old)}
            detailID=nil
            unmodified=raw
            snapshot=next.project(raw)
        }
        return true
    }
}
