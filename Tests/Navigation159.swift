import AppKit
import UsageCore

// Deterministic controller tests. Synthetic records only, with no provider
// credentials, release data, injected clicks or desktop windows.
@main @MainActor enum Navigation159 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let cal=calendar
        func date(_ y:Int,_ month:Int,_ d:Int,_ h:Int=0) -> Date {
            cal.date(from:DateComponents(year:y,month:month,day:d,hour:h))!
        }
        let now=date(2026,12,22,11)
        let decoder=JSONDecoder(), names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings=clients.map{Reading(tool:$0,files:1)}
        func add(_ t:Date,_ total:Int,known:Bool=true) throws {
            let id=readings[0].rows.count
            var fields:[String:Any]=["id":"record\(id)","provider":clients[0],"scope":"synthetic","project":"A",
                                     "session":known ? "s":"—","date":t.timeIntervalSince1970,
                                     "total":total,"cached":0,"written":0,"output":1]
            if known {fields["model"]="Sample"}
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields))
            readings[0].rows.append(MeasureRow(entry,names))
            readings[0].total += total
        }
        func publish() {
            m.snapshot=Snapshot(readings,now:now)
            m.snapshot.names=["A":"示例项目"]
        }
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames)
        }
        func exported(_ q:PreviewQuery) throws -> [[String:Any]] {
            let data=try ActivityExport(events:q.matches,name:m.name).data(.json)
            return try JSONSerialization.jsonObject(with:data) as! [[String:Any]]
        }

        for y in 2023...2026 {try add(date(y,2,28,10),100)}
        try add(date(2024,2,29,10),900)
        try add(date(2025,12,31,9),75)
        try add(date(2026,3,9,9),90)
        try add(date(2025,3,9,9),90)
        try add(date(2026,11,1,9),100)
        try add(date(2026,11,15,9),900)
        try add(date(2026,12,22,10),50,known:false)
        for i in 1...99 {try add(date(2026,12,22,9).addingTimeInterval(Double(i)),12)}
        publish()

        for y in 2024...2026 {
            let d=date(y,2,28)
            m.changePeriod(3,to:d)
            m.selectTime(d..<cal.date(byAdding:.day,value:1,to:d)!,title:"2/28")
            let c=try query().comparison!
            precondition(c.prior.start==date(y-1,2,28))
            precondition(c.prior.end==cal.date(byAdding:.day,value:1,to:c.prior.start))
            precondition(c.totals.count==1 && c.totals.amount.value==100)
        }
        m.changePeriod(3,to:date(2024,2,29))
        m.selectTime(date(2024,2,29)..<date(2024,3,1),title:"2/29")
        let leap=try query()
        precondition(leap.comparison==nil)
        m.changePeriod(3,to:date(2025,2,1))
        m.selectTime(date(2025,2,1)..<date(2025,3,1),title:"2 月")
        let feb=try query()
        precondition(feb.comparison?.totals.amount.value==1000)
        m.changePeriod(3,to:now)
        m.selectTime(date(2026,3,9)..<date(2026,3,10),title:"3/9")
        let march=try query().comparison!
        precondition(march.prior.start==date(2025,3,9) && march.prior.end==date(2025,3,10))
        if cal.timeZone.identifier=="America/Los_Angeles" {
            precondition(march.prior.end.timeIntervalSince(march.prior.start)==23*3600)
        }
        print("PASS Feb 28 aligned across 2024-2026, leap-day excluded, full February and civil-day boundaries retained")

        m.changePeriod(3,to:now)
        m.ui.filter=SelectionScope(client:0,project:"A",model:"Sample")
        let year=m.periodRange
        let nov=date(2026,11,1)..<date(2026,12,1)
        m.selectTime(nov,title:"11 月")
        let selected=m.ui.filter
        for outside in [now,date(2026,11,1)] {
            m.changePeriod(0,to:outside)
            precondition(m.needsTimeReturn)
            m.restoreSelectedTime()
            let restored=try query(), data=try exported(restored)
            precondition(!m.needsTimeReturn && m.periodRange==year && m.ui.filter==selected)
            precondition(restored.rows.count==2 && restored.count.total==1000)
            precondition(data.count==2 && data.reduce(0){$0+($1["total_tokens"] as! Int)}==1000)
        }
        m.changePeriod(1,to:date(2026,1,3))
        let week=m.periodRange
        m.selectTime(date(2025,12,31,9)..<date(2025,12,31,10),title:"9 时")
        m.changePeriod(0,to:now)
        m.restoreSelectedTime()
        let crossYear=try query()
        precondition(m.periodRange==week && !m.needsTimeReturn && crossYear.count.total==75)
        m.ui.filter.clearTime()
        precondition(m.ui.filter.timeOrigin==nil && m.ui.filter.project=="A")
        print("PASS full and partial conflicts, entire November 1000/2 rows in display and export, cross-year week and hour restored")

        m.ui.filter=SelectionScope()
        m.changePeriod(0,to:now)
        m.ui.page = .activity
        for text in ["未注明模型","模型:未注明","模型未知","模型:未知","模型：模型未知","model:未知 工具:Codex"] {
            m.search=text
            let q=try query(), data=try exported(q)
            precondition(q.matches.count==1 && q.count.total==50 && data[0]["model"] is NSNull)
        }
        print("PASS displayed unknown model label, field and composed search, export remains null")

        for page in [PreviewPage.project,.model] {
            m.ui.filter=SelectionScope(client:0)
            m.ui.activityOrder = .earliest
            m.ui.scroll=334; m.ui.searchFocused=true; m.search="工具:Codex 模型:Sample"
            let result=try query(), record=result.matches[20]
            let data=try exported(result)
            precondition(data.count==99 && result.rows.count==100 && result.toolSums[0]?.count==100)
            m.analyze(record,by:page)
            precondition(m.activeReturn?.label=="返回搜索结果" && m.search.isEmpty && !m.hasSessionBack)
            m.ui.net=true
            let summary=try query()
            precondition(summary.key.scope.client==0 && summary.key.net)
            precondition(summary.key.scope.toolCaption(period:m.periodRange,fixed:false).contains("已筛选"))
            precondition(m.activeReturn?.analysisNote?.contains("搜索条件")==true)
            if page == .project {m.selectProject("B")} else {m.selectModel("Another")}
            let changed=try query()
            precondition(changed.rows.isEmpty && m.activeReturn?.label=="返回搜索结果")
            m.ui.filter=SelectionScope()
            m.ui.activityOrder = .largest
            precondition(m.activeReturn?.origin.filter==result.key.scope)
            m.returnToList()
            let again=try query()
            precondition(m.ui.page == .activity && m.ui.markedRecord==record.id && m.ui.scroll==334)
            precondition(m.ui.pendingReturn?.searchFocused==true && again.key.scope==result.key.scope)
            precondition(again.key.order == .earliest)
            precondition(again.matches.map(\.id)==result.matches.map(\.id) && again.key.search==result.key.search)
            let pending=m.ui.pendingReturn!
            let moved=Array(again.matches.reversed())
            precondition(moved[20].id != record.id && pending.recordTarget(in:moved)==record.id)
            precondition(pending.recordTarget(in:moved.filter{$0.id != record.id})==nil)
            precondition(m.activeReturn==nil && again.key.net)
            m.ui.net=false; m.ui.pendingReturn=nil
        }
        print("PASS edited project/model filters restore search, order, moved record by ID, missing-row fallback, focus and 99/100 export scope")

        m.changePeriod(0,to:date(2026,12,20))
        m.ui.filter=SelectionScope(client:2)
        m.ui.scroll=240; m.ui.searchFocused=true; m.search="Grok"; m.ui.activityOrder = .largest
        let old=m.periodRange
        let menu=MenuDataset(snapshot:m.snapshot,query:MenuQuery(capture:now,period:0,client:0,net:false,privacyEpoch:0))!
        precondition(menu.missingCount==1 && menu.events.count==100)
        for page in [PreviewPage.project,.model] {
            m.jump(rows:menu.events,bounds:menu.period.bounds,client:0,title:"今日 Codex",origin:menu.period)
            m.ui.activityOrder = .earliest
            let e=menu.events.first!
            m.analyze(e,by:page)
            let q=try query()
            precondition(m.ui.page==page && q.key.period==menu.period && m.ui.report?.client==0)
            precondition(q.rows.contains{$0.id==e.id} && q.ranks.dates.first==menu.period.start)
            precondition(m.ui.pendingReturn==nil && m.search.isEmpty)
            precondition(m.activeReturn?.label=="返回所选记录")
            let report=m.ui.report!.id
            m.selectTool(1)
            precondition(m.activeReturn?.report==report)
            m.returnToList()
            precondition(m.ui.page == .activity && m.ui.report?.id==report && m.ui.markedRecord==e.id)
            let fixed=try query()
            precondition(fixed.matches.count==100 && fixed.key.scope == SelectionScope() && fixed.key.order == .earliest)
            m.returnFromReport()
            precondition(m.periodRange==old && m.ui.filter==SelectionScope(client:2) && m.ui.report==nil)
            precondition(m.ui.page == .activity && m.search=="Grok" && m.ui.activityOrder == .largest && m.ui.pendingReturn?.scroll==240 && m.ui.pendingReturn?.searchFocused==true)
        }
        print("PASS project and model retain menu rows, date and chart axis; explicit return restores prior tool, date, query, scroll and focus")

        m.jump(rows:menu.events,bounds:menu.period.bounds,client:0,title:"缺少会话信息",origin:menu.period,sessionFilter:.missing)
        let oldReport=m.ui.report!
        let missing=try query(), data=try exported(missing)
        precondition(missing.rows.count==1 && missing.rows[0].session==nil && data.count==1)
        try add(date(2026,12,22,10),60,known:false)
        try add(date(2026,12,22,10),70)
        publish()
        m.updateReport(oldReport)
        for _ in 0..<100 where m.ui.report?.id==oldReport.id {try await Task.sleep(for:.milliseconds(20))}
        let updated=try query(), refreshed=try exported(updated)
        precondition(updated.rows.count==2 && updated.count.total==110 && refreshed.count==2)
        precondition(updated.matches.allSatisfy{$0.session==nil})
        m.returnFromReport()
        print("PASS missing sessions 1 of 100, 2 of 102 after refresh, no unrelated rows in export")

        m.ui.page = .overview
        m.search=""
        m.ui.filter=SelectionScope(client:0)
        m.changePeriod(0,to:now)
        let clean=try query()
        precondition(clean.visibleComparison(m) != nil)
        readings[0].pendingRows=1
        readings[0].pendingFrom=date(2026,12,21,11)
        readings[0].pendingThrough=date(2026,12,21,11)
        publish()
        precondition(!m.sourceIncomplete && clean.visibleComparison(m)==nil)
        readings[0].pendingFrom=date(2026,12,21,12)
        readings[0].pendingThrough=date(2026,12,21,12)
        publish()
        precondition(clean.visibleComparison(m)==nil)
        readings[0].pendingFrom=date(2026,12,20,23)
        readings[0].pendingThrough=date(2026,12,21).addingTimeInterval(-1)
        publish()
        precondition(clean.visibleComparison(m) != nil)
        readings[0].issues=["inaccessible"]
        publish()
        precondition(m.sourceIncomplete && clean.visibleComparison(m)==nil)
        precondition(m.toolScopeNotice(for:0,amount:UsageSum([],net:false)) == .restricted)
        precondition(m.toolScopeNotice(for:0,amount:clean.toolSums[0]) == nil)
        print("PASS coverage suppresses comparisons only for affected windows, late yesterday covered, earlier day ignored")

        m.ui.page = .activity
        m.search="模型:Sample"
        m.ui.activityOrder = .largest
        let row=clean.matches.first{$0.session != nil}!
        m.analyze(row,by:.project)
        m.jump(rows:clean.rows,bounds:clean.key.period.bounds,client:0,title:"固定记录",origin:clean.key.period)
        m.search="Sample"
        m.analyze(row.session!,by:.sessions,recordID:row.id)
        precondition(m.ui.expandedSession==row.session && m.activeReturn?.origin.search=="Sample")
        m.privacy=true
        m.returnToList()
        precondition(m.ui.report==nil && m.ui.drillBack==nil && m.ui.pendingReturn==nil)
        precondition(m.ui.expandedSession==nil && m.ui.markedRecord==nil && m.search.isEmpty && m.ui.activityOrder == .latest)
        print("PASS privacy clears both nested report and analysis history, expanded session, search and record anchor")

        let suite="Navigation159-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let plans=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        var book=SubscriptionBook(prefs)
        let sub=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:date(2026,12,21))!
        let edited=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:date(2026,12,20))!
        plans.snapshot=Snapshot(readings,now:now)
        precondition(book.set(sub,for:1))
        for previous in [false,true] {
            precondition(sub.openCycle(1,model:plans,now:now,previous:previous))
            let dates=plans.periodRange.bounds
            precondition(QueryKey(plans).renewal != nil && plans.ui.subscription?.followsToday == !previous)
            plans.privacy=true
            precondition(plans.ui.subscription==nil && QueryKey(plans).renewal==nil)
            precondition(!plans.showSubscription(sub.schedule,client:1,on:now))
            precondition(plans.periodRange.bounds==dates && plans.ui.filter.client==1)
            plans.privacy=false
            precondition(plans.ui.subscription==nil && plans.periodRange.bounds==dates)
        }
        precondition(sub.openCurrent(1,model:plans,now:now))
        plans.jump(rows:menu.events,bounds:menu.period.bounds,client:0,title:"Codex",origin:menu.period)
        plans.privacy=true
        plans.returnFromReport()
        precondition(plans.ui.report==nil && plans.ui.subscription==nil && QueryKey(plans).renewal==nil)
        plans.privacy=false
        print("PASS privacy detaches current and past cycles, keeps dates and prevents report return from restoring a schedule")
        func switchInProject() {
            plans.snapshot=Snapshot(readings,now:now)
            precondition(book.set(sub,for:1) && sub.openCurrent(1,model:plans,now:now))
            plans.openUsage(.project)
            plans.selectTool(0)
            precondition(plans.ui.subscription==nil && plans.activeReturn != nil)
        }
        for entry in [Optional(sub),Optional(edited),nil] {
            switchInProject()
            precondition(book.set(entry,for:1))
            plans.returnToList()
            precondition(plans.ui.page == .overview && plans.ui.filter.client==1)
            precondition((plans.ui.subscription != nil) == (entry==sub))
        }
        switchInProject()
        plans.jump(rows:menu.events,bounds:menu.period.bounds,client:0,title:"Codex",origin:menu.period)
        plans.returnFromReport()
        precondition(plans.ui.page == .project && plans.ui.subscription==nil)
        plans.returnToList()
        precondition(plans.ui.page == .overview && plans.subscriptionLabel=="本期订阅")
        switchInProject()
        plans.range(2,customDays:2)
        plans.returnToList()
        precondition(plans.ui.subscription==nil)
        switchInProject()
        plans.snapshot=Snapshot(readings,now:date(2026,12,23))
        plans.returnToList()
        precondition(plans.ui.subscription==nil)
        switchInProject()
        plans.privacy=true
        plans.returnToList()
        precondition(plans.ui.subscription==nil && plans.activeReturn==nil)
        print("PASS return respects saved renewal edits, removal, explicit dates, day rollover and privacy")
    }
}
