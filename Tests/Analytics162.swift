import AppKit
import SwiftUI
import UsageCore

// Offline only. Render isolated native views, without opening desktop windows.
@main @MainActor enum Analytics162 {
    static func render<V:View>(_ view:V,_ name:String,width:CGFloat=756,height:CGFloat=950) throws {
        guard CommandLine.arguments.count>1 else {return}
        let host=NSHostingView(rootView:view.padding(10).frame(width:width,height:height,alignment:.top).background(Color.previewCanvas))
        host.frame=NSRect(x:0,y:0,width:width,height:height)
        host.layoutSubtreeIfNeeded()
        let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:rep)
        let url=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent(name+".png")
        try rep.representation(using:.png,properties:[:])!.write(to:url)
    }
    static func checkAgents(_ now:Date)throws {
        let root=Sample.fixtureRoot.appendingPathComponent("agents-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        try Sample.agentLog(at:root)
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        var readings=clients.map{Reading(tool:$0)}
        let reader=Reader(.codex,home:root)
        readings[0]=try reader.read().reading
        m.snapshot=Snapshot(readings,now:now)
        m.ui.page = .sessions
        func query(_ prev:PreviewQuery?=nil)throws->PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames,reusing:prev)
        }
        let q=try query()
        precondition(q.count.total==1600 && q.count.count==3 && q.agentSums.count==3)
        precondition(q.agentSums[.main]?.total==1000 && q.agentSums[.subagent]?.total==400 && q.agentSums[.unknown]?.total==200)
        precondition(q.rows.allSatisfy{$0.row.primaryCall==true && $0.row.turnEvidence==nil})
        try render(SessionAnalysis(model:m,query:q),"agent-sessions",width:672,height:525)
        m.selectAgent(.subagent)
        let just=try query(q)
        precondition(just.rows.count==1 && just.analytics.groups.count==1 && just.count.total==400)
        precondition(just.agentSums==q.agentSums && just.toolSums[0]?.total==400)
        NSApp.appearance=NSAppearance(named:.darkAqua)
        try render(SessionAnalysis(model:m,query:just),"agent-sessions-filtered",width:610,height:470)
        NSApp.appearance=NSAppearance(named:.aqua)
        precondition(just.visibleComparison(m)?.baseline.models["gpt-5"]?.total==250)
        let group=just.analytics.groups[0]
        precondition(group.agent == .subagent)
        m.inspectSession(group)
        precondition(m.ui.filter.agent == .subagent && m.ui.filter.conditionCount==2)
        m.returnToList()
        precondition(m.ui.page == .sessions && m.ui.filter.agent == .subagent && m.ui.filter.session==nil)
        m.ui.net=true
        m.selectModel("gpt-5")
        let net=try query(just)
        precondition(net.count.total==350 && net.agentSums[.main]?.total==950)
        let export=ActivityExport(events:q.rows,net:false,name:{_ in "Example"})
        let rows=try JSONSerialization.jsonObject(with:export.data(.report)) as! [[String:Any]]
        precondition(rows.compactMap{$0["subagent"] as? Bool}.count==2)
        for type in [ActivityExport.Format.csv,.json] {
            let plain=String(decoding:try export.data(type),as:UTF8.self)
            precondition(!plain.contains("subagent") && !plain.contains("worker"))
        }
        m.selectAgent(.subagent)
        let back=try query(net)
        precondition(back.count.total==1450 && back.key.scope.agent==nil)
        readings[1].issues=["inaccessible"]
        m.snapshot=Snapshot(readings,now:now)
        precondition(m.sourceIncomplete)
        m.selectAgent(.subagent)
        let covered=try query()
        precondition(!covered.key.incomplete && covered.visibleComparison(m)?.baseline.models["gpt-5"]?.total==200,
                     "An unrelated account must not suppress the Codex comparison")
        m.selectAgent(.unknown)
        precondition(m.sourceIncomplete)
        m.ui.filter=SelectionScope()
        let period=m.periodRange
        m.jump(rows:just.rows,bounds:period.bounds,client:0,title:"子代理",session:just.rows.first!.session,origin:period)
        let frozen=m.ui.report!
        precondition(!frozen.hasChanges(in:m.snapshot))
        let source=root.appendingPathComponent(".codex/sessions/rollout-0.jsonl")
        let parked=root.appendingPathComponent("parked")
        try FileManager.default.moveItem(at:source,to:parked)
        readings[0]=try reader.read().reading
        let revised=Snapshot(readings,now:now)
        precondition(revised.events.count==6 && !revised.events.contains{$0.row.subagent==true})
        precondition(frozen.hasChanges(in:revised),"A previously identified child lost its parent")
        try FileManager.default.moveItem(at:parked,to:source)
        readings[0]=try reader.read().reading
        precondition(!frozen.hasChanges(in:Snapshot(readings,now:now)))
        print("PASS agent grouping and scoped prior, models, query reuse, session drill and return, net, analysis-only export")
    }
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance=NSAppearance(named:.aqua)
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let now=calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:17))!
        try checkAgents(now)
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
        let grok=clients.firstIndex(of:Provider.grokBuild.rawValue)!
        let openCode=clients.firstIndex(of:Provider.opencode.rawValue)!
        try add(22,9,"—",100,0,tool:grok,model:"grok-4.3")
        try add(22,10,"—",200,0,tool:grok,model:nil)
        try add(22,11,"a",300,0,tool:openCode,model:"grok-4.3")
        publish()
        let named=try query()
        let impact=try ImpactData(query:named,focus:ImpactFocus(project:nil,engine:nil,byModel:true),
                                  comparison:nil,snapshot:m.snapshot)
        let latest=impact.sessionActivity[named.analytics.groups[0].id]
        precondition(latest?.client==openCode && latest?.date==date(22,11))
        for tools in [named.analytics.coverage,impact.coverage] {
            let editor=tools.first{$0.id==grok}!,logged=tools.first{$0.id==openCode}!
            precondition(editor.count==2 && editor.modelNameCount==1 && editor.selected==1 && editor.logged==0)
            precondition(logged.count==1 && logged.modelNameCount==1 && logged.logged==1 && logged.selected==0)
        }
        precondition(UsageInsights(model:m,query:named).modelSummary==L("2 条有模型名 · 1 条未注明模型","2 with a model name · 1 without"))
        print("PASS model name coverage includes both sources once and keeps unnamed records separate")
        readings=clients.map{Reading(tool:$0,files:1)}
        // A leading session can still be a small part of the current scope.
        try add(22,9,"55467",756,20)
        try add(22,10,"—",14_238,485)
        publish()
        for net in [false,true] {
            m.ui.net=net
            let sample=try query(), scope=sample.ranks.totals
            precondition(sample.plots.sessions.count==1 && sample.analytics.groups.count==1)
            let item=sample.plots.sessions[0], group=sample.analytics.groups[0]
            let share=SessionShare(item.amount.value,of:scope,incomplete:sample.key.incomplete)!
            precondition(share.label==(net ? "5.08%":"5.04%"))
            precondition(share.ratio==group.share(of:scope,incomplete:false))
            precondition(SessionShare(item.amount.value,of:scope,incomplete:true)==nil)
            precondition(SessionShare(nil,of:scope,incomplete:false)==nil)
            precondition(SessionShare(0,of:RankTotals(),incomplete:false)==nil)
        }
        print("PASS overview and detail shares include unassigned usage, 5.04% gross and 5.08% net")
        m.ui.net=false
        readings=clients.map{Reading(tool:$0,files:1)}
        try add(21,9,"a",1_000,0)
        try add(21,11,"b",1_500,0,project:"B")
        try add(22,9,"a",29_000,800,write:400)
        try add(22,10,"a",1_000,0)
        try add(22,11,"b",2_000,1_000,project:"B")
        try add(22,12,"c",900,0)
        try add(22,13,"d",1_500,0)
        try add(22,14,"e",1_500,0)
        try add(22,14,"—",100,0,project:"—",model:nil)
        publish()
        let q=try query()
        let ledger=q.analytics, coverage=ledger.coverage.first!
        precondition(ledger.groups.count==5 && ledger.missing.total==100 && ledger.missing.count==1)
        precondition(coverage.attributed==6 && coverage.logged==6 && coverage.identified==6 && coverage.count==7)
        let peak=ledger.outlier!
        precondition(peak.totals.amount.value==30_000 && peak.totals.count==2 && ledger.median==1_500)
        precondition(peak.totals.inputWithWrite.value==29_200 && peak.totals.written.value==400)
        let c=q.visibleComparison(m)!
        precondition(c.baseline.sessions[peak.id]?.total==1_000 && c.baseline.projects["B"]?.total==1_500)
        let winners:[UsageOrder:Int]=[.cost:30_000,.total:30_000,.growth:30_000,.perEvent:30_000,.cache:2_000,.recent:1_500]
        for order in UsageOrder.allCases {
            let resolved=order.resolved(ledger.groups,baseline:c.baseline.sessions,totals:\.totals,latest:\.latest)
            precondition(resolved==(order == .cost ? .total:order))
            let sorted=resolved.sorted(ledger.groups,baseline:c.baseline.sessions,totals:\.totals,latest:\.latest)
            precondition(sorted.first!.totals.amount.value==winners[order]!)
        }
        print("PASS grouping, missing IDs, counts, anomalies, sorts and unpriced fallback, baseline and write split")
        let share=peak.share(of:q.ranks.totals,incomplete:false)!
        precondition(share==Double(30_000)/Double(q.count.total))
        precondition(peak.share(of:q.ranks.totals,incomplete:true)==nil)
        try render(VStack {SessionAnalysis(model:m,query:q)},"sessions")
        m.ui.expandedSession=peak.id
        try render(VStack {SessionAnalysis(model:m,query:q)},"sessions-expanded",width:704)
        m.ui.expandedSession=nil
        try render(PreviewAnalysis(model:m,rows:q.projects,isProject:true,range:q.key.period,ranks:q.ranks,comparison:c),"project")
        m.selectTool(1)
        m.selectTime(date(22,9)..<date(22,10),title:"09:00")
        let hour=try query()
        precondition(hour.plots.sessions.count==1 && hour.plots.sessions.first?.amount.total==29_000)
        precondition(hour.plots.bars.filter{$0.amount.count>0}.count==6)
        let picked=hour.analytics.groups.first!
        m.inspectProject(picked.projects.first!)
        m.inspectSession(picked)
        let filtered=try query()
        precondition(m.ui.page == .activity && filtered.matches.count==1 && filtered.count.total==29_000)
        precondition(m.ui.filter.client==1 && m.ui.filter.time != nil && m.ui.filter.project=="A")
        print("PASS hourly session window, surrounding chart and activity drilldown with project + client + date")
        m.ui.page = .overview
        m.ui.filter=SelectionScope()
        m.ui.net=true
        let net=try query()
        precondition(net.ranks.totals.raw.value==q.count.total && net.count.total==q.count.total-1_800)
        try add(22,15,"a",1_000,nil,tool:0)
        publish()
        let partial=try query()
        precondition(partial.analytics.groups.count==6 && partial.analytics.outlier==nil)
        precondition(partial.analytics.groups.last?.totals.complete==false)
        precondition(partial.analytics.coverage.count==2 && !partial.count.complete)
        print("PASS raw cache basis, distinct providers, unknown values suppress outliers")
        precondition(peak.share(of:partial.ranks.totals,incomplete:false)==nil)
        try add(22,16,"a",100,100,tool:0)
        try add(22,14,"a",600,100,tool:0)
        try add(22,13,"a",900,200,tool:0)
        try add(22,13,"a",50,nil,tool:0)
        publish()
        let mixed=try query()
        let g=mixed.analytics.groups.first{$0.client==0}!
        let bins=SessionHours.build(mixed.rows,session:g.id,net:true)
        precondition(bins.map(\.id)==[date(22,14),date(22,16),date(22,13),date(22,15)])
        precondition(bins[1].sum.complete && bins[1].sum.total==0)
        precondition(!bins[2].sum.complete && bins[2].sum.total==700 && bins[3].sum.known==0)
        var east=Calendar(identifier:.gregorian)
        east.timeZone=TimeZone(identifier:"America/New_York")!
        let first=east.date(from:DateComponents(year:2026,month:11,day:1,hour:0))!.addingTimeInterval(3600)
        let second=first.addingTimeInterval(3600)
        let repeated=SessionHours.Hour(id:first,end:second,sum:bins[1].sum)
        let next=SessionHours.Hour(id:second,end:second.addingTimeInterval(3600),sum:bins[1].sum)
        precondition(repeated.label(using:east).contains("-0400") && repeated.label(using:east).contains("-0500"))
        precondition(repeated.label(using:east) != next.label(using:east))
        let beforeMidnight=SessionHours.Hour(id:date(21,23),end:date(22,0),sum:bins[0].sum)
        precondition(beforeMidnight.label().hasSuffix("24:00"))
        m.ui.page = .sessions
        m.ui.expandedSession=g.id
        try render(VStack {SessionAnalysis(model:m,query:mixed)},"sessions-partial",width:704)
        m.inspectSessionHour(g.id,bin:bins[3],title:bins[3].label())
        let missing=try query()
        precondition(missing.matches.count==1 && missing.count.known==0 && m.hasSessionBack)
        m.returnToList()
        precondition(m.ui.page == .sessions && m.ui.expandedSession==g.id)
        print("PASS session share includes ungrouped rows, complete before unknown, midnight and DST labels, fourth-hour navigation")
    }
}
