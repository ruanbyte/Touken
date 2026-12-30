import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum Journey168 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(History.directoryName(for:"local.interaction.tokenpreview.live")=="Token Preview")
        precondition(History.directoryName(for:"local.interaction.tokenpreview.validation")=="Token Preview Validation")
        for id in ["org.example.other","customer.preview"] {
            precondition(!["Token Preview","Token Preview Validation"].contains(History.directoryName(for:id)))
        }
        let install=try TestInstallation([.codex,.grok])
        defer {install.remove()}
        let key="journey-fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:key)!
        defer {prefs.removePersistentDomain(forName:key)}
        let center=AccountCenter(prefs,detect:install.detect,login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        let start=Model(preferences:prefs,accounts:center)
        precondition(start.ui.quotaRings && !start.ui.ring)
        start.ui.quotaRings=false
        let local=LiveSources(home:install.home,storage:install.home.appendingPathComponent("db"),paused:[],interval:60)
        let excluded=Set(clients.dropFirst())
        start.startSetup(.local,sources:local,excludingLocal:excluded)
        for _ in 0..<300 {
            if start.connected && !start.loading {break}
            try await Task.sleep(for:.milliseconds(20))
        }
        precondition(start.connected && local.active==[0])
        precondition(start.snapshot.readings.dropFirst().allSatisfy(\.paused))
        let restored=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        precondition(restored.paused==excluded)
        precondition(!restored.ui.quotaRings && !restored.ui.ring)
        restored.ui.quotaRings=true
        precondition(PreviewUI(prefs).quotaRings)
        print("PASS quota display setting persists independently of the model chart")
        start.disconnect()
        print("PASS validation storage separation; first local selection constrains actual readers, persists without online requests")
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let now=calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:17))!
        func date(_ d:Int,_ h:Int)->Date {calendar.date(from:DateComponents(year:2026,month:12,day:d,hour:h))!}
        let decoder=JSONDecoder(), names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings=clients.map{Reading(tool:$0,files:1)}
        func add(_ day:Int,_ hour:Int,_ session:String,_ total:Int,_ read:Int?,project:String="A",tool:Int=1,model:String?="Sample",write:Int=0) throws {
            let id=readings[tool].rows.count
            var row:[String:Any]=["id":"record\(id)","provider":clients[tool],"scope":"synthetic","project":project,
                                  "session":session,"date":date(day,hour).timeIntervalSince1970,"total":total,"written":write,"output":0]
            if let read {row["cached"]=read}
            if let model {row["model"]=model}
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[tool].rows.append(MeasureRow(entry,names))
            readings[tool].total+=total
        }
        func publish() {
            m.snapshot=Snapshot(readings,now:now)
            m.snapshot.names=["A":"示例项目","B":"示例项目二","-":"未指定项目"]
        }
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames)
        }
        try add(21,10,"prior",100,30)
        try add(22,9,"main",500,100)
        try add(22,9,"main",200,20)
        try add(22,11,"main",100,0)
        try add(22,12,"other",40,10)
        try add(22,9,"codex",3600,15,tool:0)
        publish()
        m.range(0)
        m.ui.page = .overview
        m.ui.filter=SelectionScope(client:1)
        m.ui.scroll=142
        m.openUsage(.project,project:"A")
        precondition(m.ui.page == .project && m.activeReturn?.origin.page == .overview)
        m.ui.scroll=225
        m.openUsage(.activity)
        precondition(m.ui.page == .activity && m.activeReturn?.origin.page == .project)
        m.returnToList()
        precondition(m.ui.page == .project && m.ui.scroll==225 && m.ui.filter.project=="A")
        m.returnToList()
        precondition(m.ui.page == .overview && m.ui.scroll==142 && m.ui.filter==SelectionScope(client:1))
        m.ui.pendingReturn=nil
        for net in [false,true] {
            let components=PreviewPart.included(net:net)
            precondition(components == (net ? [.input,.output]:[.input,.output,.cache]))
            for period in 0...3 {
                let key=MenuQuery(capture:now,period:period,client:1,net:net,privacyEpoch:0)
                let data=MenuDataset(snapshot:m.snapshot,query:key)!
                for series in [data.compact,data.expanded,data.fine].compactMap({$0}) {
                    precondition(series.bars.map{$0.amount.total}.reduce(0,+)==data.overall.total)
                    for bar in series.bars {
                        let stacked=components.map{$0.value(bar.parts).value}.reduce(0,+)
                        precondition(stacked+bar.parts.stackRemainder==bar.amount.total)
                    }
                }
            }
        }
        print("PASS overview to project to records and back, menu component totals by interval and basis")
        m.ui.filter=SelectionScope(client:1,project:"A")
        m.ui.page = .sessions;m.ui.sessionOrder = .cache
        m.ui.scroll=231
        let q=try query()
        let group=q.analytics.groups.first!
        precondition(!q.analytics.canCompare(to:q.comparison!.baseline.sessions))
        let bins=SessionHours.build(q.rows,session:group.id,net:false)
        precondition(bins.map(\.sum.total)==[700,100])
        precondition(SessionHours.scalePeak(bins)==700 && SessionHours.scalePeak([bins[0]])==nil)
        precondition(SessionHours.scalePeak(Array(bins.reversed()))==700,"Chronological bars must scale to the peak, not the first hour")
        var partial=bins
        partial[1].sum.add(nil)
        precondition(SessionHours.scalePeak(partial)==nil)
        let net=SessionHours.build(q.rows,session:group.id,net:true)
        precondition(net.map(\.sum.total)==[580,100])
        m.inspectSessionHour(group.id,bin:bins[0],title:"09:00")
        let hour=try query()
        precondition(m.hasSessionBack && hour.matches.count==2 && hour.count.total==700)
        m.backToSessions()
        precondition(m.ui.page == .sessions && m.ui.scroll==231 && m.ui.filter==q.key.scope && m.ui.sessionOrder == .cache)
        m.inspectSession(group)
        let whole=try query()
        precondition(m.hasSessionBack && whole.matches.count==3 && whole.count.total==800)
        m.backToSessions()
        print("PASS no common session; hourly usage and net cache; drilldown and return to preserved filters/order/position")
        // The same session link appears below the overview and both rankings.
        for page in [PreviewPage.overview,.project,.model] {
            m.ui.pendingReturn=nil
            m.ui.page=page
            m.ui.scroll=436
            m.inspectSession(group)
            let selected=try query()
            precondition(m.ui.page == .activity && selected.count.total==800)
            precondition(!m.hasSessionBack && m.activeReturn?.label=="返回"+page.rawValue)
            m.ui.scroll=0
            m.returnToList()
            precondition(m.ui.page==page && m.ui.pendingReturn?.scroll==436 && m.ui.filter==q.key.scope)
            precondition(m.activeReturn==nil)
        }
        m.ui.pendingReturn=nil
        m.openUsage(.overview)
        precondition(m.activeReturn?.origin.page == .model && m.ui.filter==q.key.scope)
        m.ui.scroll=119
        m.openUsage(.model)
        precondition(m.ui.page == .model && m.ui.scroll==436 && m.activeReturn==nil)
        m.ui.pendingReturn=nil
        m.ui.page = .sessions
        m.ui.scroll=231
        m.openUsage(.activity)
        precondition(m.hasSessionBack && m.ui.filter==q.key.scope)
        m.backToSessions()
        precondition(m.ui.page == .sessions && m.ui.filter==q.key.scope && m.ui.scroll==231)
        m.ui.pendingReturn=nil
        print("PASS session links restore all origins, repeated ranking links unwind and ungrouped records return to sessions")
        // A record is a route to project/model totals. Only the session and
        // its temporary hour disappear; the user's tool and time stay intact.
        m.ui.expandedSession=group.id
        m.ui.sessionLimit=60
        m.ui.sessions.hourLimit=27
        for page in [PreviewPage.project,.model] {
            m.ui.filter=SelectionScope(client:1)
            m.selectTime(date(22,8)..<date(22,13),title:"08:00 – 13:00")
            let selected=m.ui.filter
            for text in ["","模型:Sample"] {
                m.inspectSessionHour(group.id,bin:bins[0],title:"09:00")
                m.ui.activityOrder = .smallest
                m.ui.scroll=57
                m.search=text
                let activity=try query(),record=activity.matches[0]
                precondition(activity.matches.map(\.total)==[200,500])
                m.analyze(record,by:page)
                let expanded=try query()
                var expected=selected
                if page == .project {expected.project="A"} else {expected.model="Sample"}
                precondition(m.ui.page==page && expanded.key.scope==expected)
                precondition(expanded.rows.count==4 && expanded.count.total==840 && !m.hasSessionBack)
                precondition(m.activeReturn?.label==(text.isEmpty ? "返回全部记录":"返回搜索结果"))
                let note=m.activeReturn!.analysisNote!
                precondition(note.contains("会话筛选") && note.contains("临时时段") && note.contains("搜索条件") == !text.isEmpty)
                m.selectTool(0)
                m.ui.activityOrder = .latest
                precondition(m.activeReturn?.origin.recordID==record.id)
                m.returnToList()
                let restored=try query()
                precondition(m.ui.page == .activity && m.hasSessionBack && m.ui.filter==activity.key.scope)
                precondition(m.search==text && m.ui.markedRecord==record.id && m.ui.scroll==57)
                precondition(restored.key.order == .smallest && restored.matches.map(\.id)==activity.matches.map(\.id))
                m.backToSessions()
                precondition(m.ui.page == .sessions && m.ui.filter==selected && m.ui.scroll==231)
                precondition(m.ui.expandedSession==group.id && m.ui.sessionLimit==60 && m.ui.sessions.hourLimit==27)
                precondition(m.ui.sessionOrder == .cache && m.activeReturn==nil)
            }
            m.ui.filter=SelectionScope()
            m.inspectSession(group)
            m.analyze(whole.matches[0],by:page)
            let acrossTools=try query()
            precondition(acrossTools.rows.count==5 && acrossTools.count.total==4440)
            precondition(m.ui.filter.session==nil && m.ui.filter.sessionTitle.isEmpty && !m.hasSessionBack)
            precondition(m.activeReturn?.origin.page == .activity && m.activeReturn?.analysisNote?.contains("临时时段")==false)
            m.returnToList()
            precondition(m.hasSessionBack && m.ui.filter.session==group.id && m.ui.markedRecord==whole.matches[0].id)
            m.backToSessions()
            precondition(m.ui.page == .sessions && m.ui.filter==SelectionScope() && m.ui.sessionOrder == .cache)
        }
        m.inspectSessionHour(group.id,bin:bins[0],title:"09:00")
        m.selectTool(1)
        m.selectModel("Sample")
        m.search="模型:Sample"
        let original=try query(), event=original.matches[0]
        m.analyze(event.session!,by:.sessions,recordID:event.id)
        let single=try query()
        precondition(m.ui.page == .sessions && m.ui.expandedSession==event.session && single.analytics.groups.count==1)
        precondition(single.key.scope.time==nil && single.key.scope.client==1 && single.key.scope.model=="Sample")
        precondition(single.rows.count==3 && single.count.total==800 && m.activeReturn?.label=="返回搜索结果")
        m.ui.sessionOrder = .recent
        m.returnToList()
        precondition(m.ui.page == .activity && m.ui.filter==original.key.scope && m.search==original.key.search)
        precondition(m.ui.markedRecord==event.id && m.hasSessionBack)
        m.backToSessions()
        precondition(m.ui.page == .sessions && m.ui.sessionOrder == .cache && m.ui.scroll==231 && !m.ui.filter.active)
        precondition(m.ui.expandedSession==group.id && m.ui.sessionLimit==60 && m.ui.sessions.hourLimit==27)
        print("PASS record to session, project and model, one back step per visit with or without search, filters edited independently")
        // A menu conversation is already frozen before the detail is opened.
        // Its analysis must not silently swap in live rows from other sessions.
        m.ui.filter=q.key.scope
        m.jump(rows:whole.rows,bounds:m.periodRange.bounds,client:1,title:"会话",session:group.id,origin:m.periodRange)
        m.analyze(whole.matches[0],by:.project)
        let frozen=try query()
        precondition(m.ui.report?.session==group.id && frozen.rows.count==3 && frozen.count.total==800)
        let fixedID=m.ui.report!.id
        m.inspectSession(group)
        precondition(m.activeReturn?.report==fixedID && m.ui.page == .activity)
        m.returnToList()
        precondition(m.ui.page == .project && m.ui.report?.id==fixedID && m.ui.filter==frozen.key.scope)
        precondition(m.activeReturn?.origin.page == .activity)
        m.returnFromReport()
        precondition(m.ui.page == .sessions && m.ui.filter==q.key.scope && m.ui.scroll==231)
        print("PASS record analysis drops session/hour, keeps selected filters, restores the list, and respects frozen menu records")
        let context=OverviewContext.summary(q.ranks.totals,prior:q.comparison!.totals,net:false)
        precondition(context.contains("710") && context.contains("4 倍"))
        m.jump(rows:q.rows,bounds:m.periodRange.bounds,client:1,title:"Claude Code",origin:m.periodRange)
        precondition(m.toolScopeNotice(for:0,amount:nil) == .outside)
        precondition(m.toolScopeNotice(for:1,amount:q.toolSums[1]) == nil)
        m.selectModel("Sample")
        m.search="模型:Sample"
        m.ui.activityOrder = .earliest
        m.selectTool(0)
        let empty=try query()
        precondition(empty.matches.isEmpty)
        m.leaveReport(for:0)
        let other=try query()
        precondition(other.count.total==3600 && m.ui.report==nil && m.ui.filter==SelectionScope(client:0))
        precondition(m.search.isEmpty && m.ui.activityOrder == .earliest && m.ui.markedRecord==nil && m.activeReturn==nil)
        precondition(m.toolScopeNotice(for:0,amount:other.toolSums[0]) == nil)
        m.updateRules{$0.exclude(clients[1],from:date(22,0),until:date(23,0))}
        precondition(!m.hasExcludedActivity)
        m.ui.filter=SelectionScope(client:1)
        precondition(m.hasExcludedActivity)
        m.ui.filter.model="unrelated"
        precondition(!m.hasExcludedActivity)
        print("PASS overview explanation, cross-tool menu exit, empty vs actually excluded events")

        // A typed tool constraint and a sidebar selection must route to the
        // same failed reader. Other tools can still have a genuine zero result.
        let searchModel=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        var sources=clients.map{Reading(tool:$0)}
        sources[0].issues=["inaccessible"]
        sources[1]=readings[1]
        sources[2].issues=["storage"]
        searchModel.snapshot=Snapshot(sources,now:now)
        searchModel.ui.page = .activity
        searchModel.range(0)
        func search(_ text:String) throws -> PreviewQuery {
            searchModel.search=text
            return try PreviewQuery(key:QueryKey(searchModel),snapshot:searchModel.snapshot,offset:0,report:nil,names:searchModel.visibleNames)
        }
        searchModel.ui.accountSelection=1
        for (text,index) in [("工具:Codex",0),("tool：\"grok build\" 模型:Sample",2)] {
            let denied=try search(text)
            precondition(denied.matches.isEmpty && denied.rows.count==4)
            precondition(searchModel.failedUsageSource==index && searchModel.readFailure?.partialSearch==false)
            precondition(searchModel.searchSummary(matched:0,count:4)==nil)
            searchModel.showAccount(searchModel.failedUsageSource!)
            precondition(searchModel.settings && searchModel.ui.settingsTab==2 && searchModel.ui.accountSelection==index)
            searchModel.settings=false
        }
        let across=try search("模型:missing")
        precondition(across.matches.isEmpty && searchModel.readFailure?.partialSearch==true)
        precondition(searchModel.readFailure?.title=="已读取的记录中没有匹配项")
        let healthy=try search("工具:Claude 模型:missing")
        precondition(healthy.matches.isEmpty && searchModel.failedUsageSource==nil)
        precondition(searchModel.searchSummary(matched:0,count:4)=="找到 0 条，共 4 条")
        let matched=try search("工具:Claude")
        precondition(matched.matches.count==4 && matched.count.total==840 && matched.activityListTitle=="匹配记录用量")
        func gaps(_ q:PreviewQuery)->Set<Int> {
            ExportMenu(model:searchModel,query:q).coverageGaps(for:q.matches)
        }
        precondition(gaps(matched).isEmpty && !matched.key.incomplete)
        searchModel.ui.filter.client=1
        let sidebar=try search("")
        precondition(gaps(sidebar).isEmpty && sidebar.count==matched.count)
        searchModel.ui.filter.client=nil
        let broad=try search("Claude")
        precondition(broad.count==matched.count && gaps(broad).isSuperset(of:[0,2]) && broad.key.incomplete)
        searchModel.ui.page = .overview
        searchModel.search="tool:Claude"
        precondition(searchModel.sourceIncomplete && gaps(broad).contains(0))
        searchModel.ui.page = .activity
        searchModel.ui.filter.client=0
        _=try search("工具:Claude")
        precondition(searchModel.readFailure==nil)
        _=try search("")
        precondition(searchModel.failedUsageSource==0 && searchModel.readFailure?.partialSearch==false)
        print("PASS activity search distinguishes failed readers, cross-tool gaps and real zero matches; matching totals appear once")
        sources=clients.map{Reading(tool:$0)}
        sources[0]=readings[0]
        sources[1].issues=["inaccessible"]
        searchModel.snapshot=Snapshot(sources,now:now)
        for role in [AgentRole.main,.subagent] {
            searchModel.ui.filter=SelectionScope(agent:role)
            let none=try search("模型:missing")
            precondition(none.matches.isEmpty && !none.key.incomplete && searchModel.failedUsageSource==nil)
            precondition(searchModel.matchingUsageTools==[0] && gaps(none).isEmpty)
            _=try search("工具:Claude")
            precondition(searchModel.matchingUsageTools.isEmpty && searchModel.readFailure==nil)
            searchModel.ui.filter.client=1
            _=try search("")
            precondition(searchModel.matchingUsageTools.isEmpty && searchModel.readFailure==nil)
        }
        searchModel.ui.filter=SelectionScope(agent:.unknown)
        let unknown=try search("模型:missing")
        precondition(unknown.key.incomplete && searchModel.failedUsageSource==1 && searchModel.readFailure?.partialSearch==true)
        _=try search("tool:Claude")
        precondition(searchModel.failedUsageSource==1 && searchModel.readFailure?.partialSearch==false)
        _=try search("tool:Codex")
        precondition(searchModel.failedUsageSource==nil)
        searchModel.ui.filter=SelectionScope(agent:.subagent)
        sources[0].issues=["inaccessible"]
        searchModel.snapshot=Snapshot(sources,now:now)
        let denied=try search("tool:Codex")
        precondition(searchModel.failedUsageSource==0 && gaps(denied)==[0])
        print("PASS export and recovery intersect role, sidebar and explicit tool search while broad searches retain warnings")
    }
}
