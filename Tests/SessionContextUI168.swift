import AppKit
import SwiftUI
import UsageCore

// Only explicit UI runs render a local fixture window and send events to it.
@main @MainActor enum SessionContextUI168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_CONTEXT_UI"]=="1"
        let exportWindow=ProcessInfo.processInfo.environment["TP_EXPORT_LIFECYCLE"]=="1"
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        else if exportWindow {NSApplication.shared.setActivationPolicy(.prohibited)}
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        if interactive || exportWindow {NSApp.run()} else {dispatchMain()}
    }
    static func run(_ interactive:Bool) async throws {
        if interactive || ProcessInfo.processInfo.environment["TP_EXPORT_LIFECYCLE"]=="1" {
            try await checkProjectDates()
        }
        try await checkTenSessions()
        try await checkSelectedRecords(interactive)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=try Sample.contextSnapshot()
        model.ui.page = .sessions
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,
                             report:nil,names:model.visibleNames)
        }
        let q=try query(), ledger=q.analytics
        precondition(!model.analyzesTurns && ledger.groups.count==6)
        precondition(ledger.inputFindings.count==3 && ledger.context.checked==5 && ledger.context.skipped==1)
        let selected=ledger.groups.first{ledger.inputFindings[$0.id]?.lowerBound==true}!
        for role in AgentRole.allCases {
            model.ui.filter.agent=role
            let label=role == .unknown ? L("未识别角色","Unknown role"):role.localizedTitle
            precondition(ComparePeriodsView(model:model).filters==model.ui.basis+" · "+label)
        }
        model.ui.filter.agent=nil
        precondition(ComparePeriodsView(model:model).filters==model.ui.basis)
        let hidden=ledger.groups.first{ledger.inputFindings[$0.id]==nil && $0.totals.complete}!
        var zero=UsageSum([],net:false)
        zero.add(0)
        var previous=[hidden.id:zero]
        precondition(ledger.ordered(.growth,inputOnly:false,baseline:previous).0 == .growth)
        let (fallback,visible)=ledger.ordered(.growth,inputOnly:true,baseline:previous)
        precondition(fallback == .total && visible.count==3)
        precondition(visible.map(\.id)==ledger.groups.filter{ledger.inputFindings[$0.id] != nil}.map(\.id))
        previous[selected.id]=zero
        let (restored,byChange)=ledger.ordered(.growth,inputOnly:true,baseline:previous)
        precondition(restored == .growth && byChange.first?.id==selected.id)
        let message=UsageOrder.growth.fallback(singular:L("会话","Session"))
        precondition(message.contains(L("会话，已按用量排序","No session can be compared")) && !message.contains("sessionss"))
        let hour=SessionHours.build(q.rows,session:selected.id,net:false)
        let march=calendar.date(from:DateComponents(year:2026,month:3,day:4,hour:9))!
        let example=SessionHours.Hour(id:march,end:march.addingTimeInterval(3600),sum:UsageSum([],net:false))
        precondition(example.label(locale:Locale(identifier:"en_GB")).hasPrefix("04/03 09:00"))
        precondition(example.label(locale:Locale(identifier:"en_US")).hasPrefix("3/4 09:00"))
        precondition(example.label().hasPrefix(usageDate(march,"Md")+" "))
        precondition(hour.count==1 && SessionHours.scalePeak(hour)==nil)
        var bin=SessionHours.Hour(id:hour[0].id,end:hour[0].end,sum:UsageSum([],net:false))
        for n in 0...2 {
            if n>0 {bin.sum.add(1)}
            let count=SessionHours.intervalCount(n,limit:3)
            precondition(count==L("\(n) 个时段",n==1 ? "1 interval":"\(n) intervals"))
            precondition(bin.reading.hasPrefix(L("\(n) 条 · ",n==1 ? "1 record · ":"\(n) records · ")))
        }
        precondition(SessionHours.intervalCount(4,limit:3)==L("3 / 4 个时段","3 of 4 intervals"))
        precondition(UsageInsights.dailyUsage(prior:2,current:1).contains(L("2 tokens 变为 1 tokens","2 tokens to 1 token.")))
        print("PASS role captions, high-input sort fallback and recovery, single hour and localized record, interval and daily units")
        model.ui.sessions.inputOnly=true
        let filtered=try query()
        let menu=ExportMenu(model:model,query:filtered)
        precondition(menu.filtered && menu.scopeSummary.contains("3") && menu.exportRows(all:true).count==6)
        precondition(filtered.matches.count==6 && filtered.count.total==q.count.total)
        let export=ActivityExport(events:menu.exportRows(),net:filtered.key.net,name:model.name)
        let json=try JSONSerialization.jsonObject(with:export.data(.json)) as! [[String:Any]]
        let csv=String(decoding:try export.data(.csv),as:UTF8.self)
        precondition(json.count==3 && csv.split(whereSeparator:\.isNewline).count==4)
        precondition(ledger.inputRecordCount==3 && menu.scopeSummary.contains(ledger.inputSelectionTitle))
        print("PASS three matching sessions, filtered CSV/JSON, six records available on explicit request")
        model.ui.expandedSession=selected.id
        model.inspectSession(selected)
        let detail=try query()
        precondition(detail.rows.count==1 && detail.rows.first?.session==selected.id)
        model.backToSessions()
        precondition(model.ui.page == .sessions && model.ui.sessions.inputOnly && model.ui.expandedSession==selected.id)
        model.ui.pendingReturn=nil
        model.ui.net.toggle()
        let net=try query()
        precondition(net.analytics.context.findings.map(\.weightedInput)==ledger.context.findings.map(\.weightedInput))
        model.ui.net=q.key.net
        model.ui.filter.project=selected.projects.first
        let project=try query()
        precondition(project.analytics.context.checked==2 && project.analytics.context.findings.count==2)
        model.ui.filter=SelectionScope()
        model.ui.discardSensitive()
        precondition(!model.ui.sessions.inputOnly && model.ui.expandedSession==nil)
        print("PASS scoped macOS input review, net, navigation, privacy and disabled turn analysis")
        guard interactive else {return}
        let view=Overview(model:model).frame(width:1000,height:710)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:710),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        window.contentView=host
        window.orderBack(nil)
        defer {window.close()}
        window.appearance=NSAppearance(named:.aqua)
        try await pause()
        try capture(window,"context-list")
        try await Sample.activate("sessions.context")
        try capture(window,"context-selected")
        precondition(model.ui.sessions.inputOnly)
        window.appearance=NSAppearance(named:.darkAqua)
        try await pause()
        try capture(window,"context-dark")
        try await Sample.activate("sessions.expand")
        try capture(window,"context-expanded")
        precondition(model.ui.expandedSession==selected.id)
        try await Sample.activate("sessions.activity")
        try capture(window,"context-activity")
        precondition(model.ui.page == .activity && model.ui.filter.session==selected.id)
        try await Sample.activate("records.backToSessions")
        precondition(model.ui.page == .sessions && model.ui.sessions.inputOnly && model.ui.expandedSession==selected.id)
        try await Sample.activate("sessions.expand")
        precondition(model.ui.expandedSession==nil)
        try await Sample.activate("sessions.criteria")
        try capture(window,"context-criteria")
        try await Sample.activate("sessions.context")
        precondition(!model.ui.sessions.inputOnly)
        print("PASS native light/dark list, filter, expanded evidence, activity and back, criteria and clear")
    }
    // Send Continue only to a fixture panel. Never show or confirm the save dialog.
    static func checkProjectDates() async throws {
        let original=ProcessInfo.processInfo.environment["TZ"]
        func useZone(_ zone:String?) {
            if let zone {setenv("TZ",zone,1)} else {unsetenv("TZ")}
            NSTimeZone.resetSystemTimeZone()
            NotificationCenter.default.post(name:.NSSystemTimeZoneDidChange,object:nil)
        }
        defer {useZone(original)}
        useZone("Asia/Singapore")
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let midnight=ISO8601DateFormatter().date(from:"2026-12-23T00:00:00+08:00")!
        let decoder=JSONDecoder(),names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        var readings=clients.map{Reading(tool:$0,files:1)}
        func add(_ at:Date,_ amount:Int) throws {
            let row:[String:Any]=["id":"test-\(amount)","scope":"fixture","session":"test","project":"Demo",
                                  "provider":clients[0],"model":"Demo","date":at.timeIntervalSince1970,
                                  "total":amount,"output":0,"cached":0,"written":0]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[0].rows.append(MeasureRow(entry,names))
            readings[0].total+=amount
        }
        func choose(_ values:[Int],changed:Bool=false,during:() throws->Void) async throws {
            let q=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
            let caption=model.periodRange.caption,rows=q.matches
            precondition(rows.map(\.total)==values)
            var picked=[Event](),cancelled=false
            let host=NSHostingView(rootView:EditorExportPicker(model:model,events:rows,origin:q.key,cancel:{cancelled=true},choose:{picked=$0}))
            let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:510,height:466),
                              styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isReleasedWhenClosed=false
            defer {panel.orderOut(nil);panel.contentView=nil}
            panel.contentView=host
            panel.orderBack(nil)
            try await pause()
            panel.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let height=host.fittingSize.height
            try during()
            try await press(panel,x:447,y:host.bounds.height-38)
            precondition(!cancelled,"A changed range must not silently close the project picker")
            precondition(q.key.matchesExportScope(model) == !changed)
            if changed {
                precondition(picked.isEmpty,"A stale project can reach Save under a different date or time zone")
                precondition(host.fittingSize.height>height+5,"Explain why the project must be reselected")
            } else {
                precondition(picked.map(\.total)==values,"A normal scan must not cancel project selection")
                let current=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
                let (save,snapshot)=ExportMenu(model:model,query:current).preparedExport(.report,project:picked,origin:q.key)
                let data=try JSONSerialization.jsonObject(with:snapshot.data(.report)) as! [[String:Any]]
                precondition(save.message.contains(caption) && data.compactMap{$0["total_tokens"] as? Int}==values,
                             "The save panel date and exported records must match the chosen project")
            }
        }
        try add(midnight-14*3600,100)
        try add(midnight-6*3600,200)
        model.apply(Snapshot(readings,now:midnight-120))
        model.range(0)
        try await choose([200,100]) {model.apply(Snapshot(readings,now:midnight-60))}
        try await choose([200,100],changed:true) {
            try add(midnight+60,300)
            model.apply(Snapshot(readings,now:midnight+120))
        }
        try await choose([300]) {}
        try await choose([300],changed:true) {useZone("America/Los_Angeles")}
        try await choose([300,200]) {}
        // A rolling refresh moves past the oldest row. Keep the original
        // cutoff on the save panel and the original four records in the JSON.
        try add(midnight-86400+150,400)
        model.apply(Snapshot(readings,now:midnight+120))
        model.range(PeriodRange.last24HoursIndex)
        try await choose([300,200,100,400]) {model.apply(Snapshot(readings,now:midnight+180))}
        precondition(model.snapshot.rollingRows(model.periodRange).map(\.total)==[300,200,100])
        print("PASS single-project date, rollover and time zone reselection, ordinary refresh, rolling cutoff and matching JSON")
    }
    // Exercise the mounted menu without a save dialog, system events or screen capture.
    static func checkExportNavigation(_ menu:ExportMenu) async throws {
        let model=menu.model,job=ExportJob.shared
        let snapshot=ActivityExport(events:menu.exportRows(all:true),net:false,name:model.name)
        let expected=try snapshot.data(.json)
        let target=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString+".json")
        defer {job.dismissCompletion();try? FileManager.default.removeItem(at:target)}
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:160,height:52),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        defer {panel.orderOut(nil);panel.contentView=nil}
        let original=Data("keep this file".utf8)
        func leave(_ action:()->Void) async throws {
            try original.write(to:target)
            var appeared=false,removedWhileWriting=false
            let host=NSHostingView(rootView:AnyView(menu.onAppear {appeared=true}.onDisappear {removedWhileWriting=job.active}))
            panel.contentView=host
            panel.orderBack(nil)
            for _ in 0..<100 where !appeared {try await Task.sleep(for:.milliseconds(10))}
            precondition(appeared && !job.active)
            let permission=ExportMenu.Permission(model)
            precondition(job.start(snapshot,format:.json,to:target,allowed:{permission.valid(model)}))
            // Remove the toolbar in this same main-actor turn before publication.
            host.rootView=AnyView(Color.clear)
            host.layoutSubtreeIfNeeded()
            action()
            for _ in 0..<250 where job.active {try await Task.sleep(for:.milliseconds(10))}
            precondition(removedWhileWriting,"The export menu must disappear before publication")
            precondition(!job.active && !job.failed)
        }
        try await leave {}
        precondition(job.completion != nil && (try? Data(contentsOf:target))==expected,
                     "Leaving the dashboard cancelled an authorized export")
        try await leave {job.cancel()}
        precondition(job.completion==nil && (try? Data(contentsOf:target))==original)
        try await leave {model.clearing=true}
        precondition(job.completion==nil && (try? Data(contentsOf:target))==original)
        model.clearing=false
        try await leave {model.ui.privacyEpoch+=1}
        precondition(job.completion==nil && (try? Data(contentsOf:target))==original)
        print("PASS toolbar removal preserves approved bytes, cancellation, clearing and invalidation preserve the original")
    }
    static func checkTenSessions() async throws {
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        model.snapshot=try Sample.contextSnapshot(tenSessions:true)
        model.ui.page = .sessions
        model.ui.sessions.inputOnly=true
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
        }
        let q=try query()
        precondition(q.analytics.groups.count==10 && q.analytics.inputFindings.count==2 && q.matches.count==10)
        let menu=ExportMenu(model:model,query:q,compact:true)
        precondition(menu.filtered && menu.scopeSummary.contains("2") && menu.exportRows().count==2)
        let snapshot=ActivityExport(events:menu.exportRows(all:true),net:false,name:model.name)
        let rows=try JSONSerialization.jsonObject(with:snapshot.data(.report)) as! [[String:Any]]
        precondition(rows.count==10 && Set(rows.compactMap{$0["session_alias"] as? String}).count==10)
        if ProcessInfo.processInfo.environment["TP_EXPORT_LIFECYCLE"]=="1" || ProcessInfo.processInfo.environment["TP_CONTEXT_UI"]=="1" {
            try await checkExportNavigation(menu)
        }
        if ProcessInfo.processInfo.environment["TP_CONTEXT_UI"]=="1" {
            let (panel,export)=menu.preparedExport(.report)
            precondition(export.count==2 && panel.nameFieldStringValue=="Touken-Sessions.json")
            precondition(panel.message.contains(L("将导出 2 条记录","Exporting 2 records")))
            precondition(panel.message.contains(L("会话编号分组","file-local session IDs")))
            precondition(panel.message.contains(q.analytics.inputSelectionTitle))
            let (fullPanel,full)=menu.preparedExport(.report,all:true)
            precondition(full.count==10 && fullPanel.message.contains(L("将导出 10 条记录","Exporting 10 records")))
            let one=q.matches.filter{$0.project==q.matches[0].project}
            let (single,part)=menu.preparedExport(.report,project:one)
            precondition(part.count==one.count && part.count<10 && single.nameFieldStringValue=="Touken-Project.json")
            let project=model.name(one[0].project)
            precondition(single.title==L("导出单个项目","Export a Single Project"))
            precondition(single.message.contains(L("仅导出「\(project)」的会话统计（JSON）。","Exporting only “\(project)” as a JSON file with session statistics.")))
            let records=try JSONSerialization.jsonObject(with:part.data(.report)) as! [[String:Any]]
            precondition(records.count==one.count && records.allSatisfy{$0["project"] as? String==project})
            let job=ExportJob()
            let folder=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString)
            let target=folder.appendingPathComponent("recover.json")
            func waitForJob() async throws {
                for _ in 0..<250 where job.active {try await Task.sleep(for:.milliseconds(10))}
                precondition(!job.active && !job.cancelling)
            }
            precondition(job.start(snapshot,format:.json,to:target,allowed:{true}))
            try await waitForJob()
            precondition(job.failed && job.completion==nil)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
            defer {try? FileManager.default.removeItem(at:folder)}
            let before=Data("previous".utf8)
            try before.write(to:target)
            precondition(job.start(snapshot,format:.json,to:target,allowed:{true}))
            job.cancel()
            try await waitForJob()
            precondition(!job.failed && job.completion==nil && (try? Data(contentsOf:target))==before)
            var permission=true
            precondition(job.start(snapshot,format:.json,to:target,allowed:{permission}))
            permission=false
            try await waitForJob()
            precondition(!job.failed && job.completion==nil && (try? Data(contentsOf:target))==before)
            precondition(job.start(snapshot,format:.json,to:target,allowed:{true}))
            try await waitForJob()
            let retried=try JSONSerialization.jsonObject(with:Data(contentsOf:target)) as! [[String:Any]]
            precondition(!job.failed && job.completion != nil && retried.count==10)
            print("PASS write failure, cancel and privacy change preserve destination, retry publishes ten rows")
        }
        if ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1" {
            let window=NSWindow(contentRect:.init(x:0,y:0,width:1080,height:740),styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            defer {window.orderOut(nil);window.contentView=nil}
            window.appearance=NSAppearance(named:.aqua)
            let host=NSHostingView(rootView:Overview(model:model).frame(width:1080,height:740))
            window.contentView=host
            window.orderBack(nil)
            try await pause()
            try capture(window,"export")
            let job=ExportJob.shared
            let path=Sample.out.appendingPathComponent("scope-\(UUID().uuidString).json")
            defer {try? FileManager.default.removeItem(at:path)}
            precondition(job.start(snapshot,format:.json,to:path,allowed:{true}))
            for _ in 0..<200 where job.active {try await Task.sleep(for:.milliseconds(10))}
            let actual=try JSONSerialization.jsonObject(with:Data(contentsOf:path)) as! [[String:Any]]
            precondition(actual.count==10 && job.completion?.contains("10")==true)
            try await pause()
            try capture(window,"export-result")
            for _ in 0..<140 where job.completion != nil {try await Task.sleep(for:.milliseconds(25))}
            precondition(job.completion==nil)
        }
        model.ui.page = .activity
        model.search="project:产品文档"
        let matches=try query()
        precondition(matches.matches.count==2 && menu.filtered && menu.exportRows().count==2)
        let visible=ExportMenu(model:model,query:matches)
        precondition(!visible.filtered && visible.scopeSummary.contains("2"))
        if ProcessInfo.processInfo.environment["TP_CONTEXT_UI"]=="1" {
            let (panel,export)=visible.preparedExport(.csv)
            precondition(panel.message.contains(L("将导出 2 条记录","Exporting 2 records")) && export.count==2)
            precondition(panel.message.contains(L("含搜索条件","Includes search filters")))
        }
        model.search=""
        model.privacy=true
        let hidden=try query()
        let anonymous=ExportMenu(model:model,query:hidden)
        precondition(anonymous.scopeSummary.contains(L("已隐藏","hidden")))
        if ProcessInfo.processInfo.environment["TP_CONTEXT_UI"]=="1" {
            let (panel,_)=anonymous.preparedExport(.json)
            precondition(panel.message.contains(L("项目名已隐藏","Project names hidden")) && !panel.message.contains("产品文档"))
            print("PASS native save panel names, scope, search, group keys, one project and privacy")
        }
        let bytes=try ActivityExport(events:hidden.matches,net:false,name:model.name).data(.json)
        precondition(!String(decoding:bytes,as:UTF8.self).contains("产品文档"))
        print("PASS 2/10 high input, 10 scoped records, 2 activity search results, anonymized export")
    }
    static func checkSelectedRecords(_ interactive:Bool) async throws {
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let now=calendar.date(from:DateComponents(year:2026,month:12,day:21,hour:10))!
        var readings=clients.map{Reading(tool:$0,files:1)}
        let decoder=JSONDecoder(),names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func add(_ session:String,amount:Int,age:Int) throws {
            let id="fixture-\(readings[0].rows.count)"
            let value:[String:Any]=["id":id,"provider":clients[0],"scope":"PRIVATE-SCOPE","project":"private",
                                    "session":session,"date":now.timeIntervalSince1970-Double(age),"model":"Demo",
                                    "total":amount,"output":10,"cached":0,"written":0]
            let e=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:value))
            readings[0].rows.append(MeasureRow(e,names))
            readings[0].total+=amount
        }
        for i in 0..<8 {try add(i<3 ? "PRIVATE-FIRST":"PRIVATE-SECOND",amount:30_000,age:3600+i)}
        for i in 0..<3 {try add("PRIVATE-LOW-\(i)",amount:20,age:i*420)}
        try add("—",amount:50,age:22)
        model.snapshot=Snapshot(readings,now:now)
        model.snapshot.names=["private":"PRIVATE-NAME"]
        model.privacy=true
        model.ui.page = .sessions
        model.ui.sessions.inputOnly=true
        func result() throws->PreviewQuery {
            try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:model.ui.report,names:model.visibleNames)
        }
        let q=try result(),menu=ExportMenu(model:model,query:q)
        precondition(q.matches.count==12 && q.analytics.missing.count==1)
        precondition(q.analytics.inputFindings.count==2 && q.analytics.inputRecordCount==8)
        precondition(menu.exportRows().count==8 && menu.exportRows(all:true).count==12)
        let snapshot=ActivityExport(events:menu.exportRows(),net:false,name:model.name)
        let bytes=try snapshot.data(.report)
        let report=try JSONSerialization.jsonObject(with:bytes) as! [[String:Any]]
        let aliases=Dictionary(grouping:report,by:{$0["session_alias"] as! String})
        precondition(aliases.values.map(\.count).sorted()==[3,5] && !String(decoding:bytes,as:UTF8.self).contains("PRIVATE"))
        let target=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString+".json")
        defer {try? FileManager.default.removeItem(at:target)}
        let job=ExportJob()
        precondition(job.start(snapshot,format:.report,to:target,allowed:{true}))
        for _ in 0..<250 where job.active {try await Task.sleep(for:.milliseconds(10))}
        let written=try JSONSerialization.jsonObject(with:Data(contentsOf:target)) as! [[String:Any]]
        precondition(written.count==8 && job.completion?.contains("8")==true)
        if interactive {
            let (panel,selected)=menu.preparedExport(.csv)
            precondition(selected.count==8 && panel.message.contains(q.analytics.inputSelectionTitle))
            precondition(panel.message.contains(L("将导出 8 条记录","Exporting 8 records")) && !panel.message.contains("PRIVATE"))
        }
        let id=q.analytics.groups.first!.id
        model.ui.sessions = SessionListState(order:.cache,inputOnly:true,limit:60,expanded:id,hourLimit:9)
        model.ui.scroll=142
        let dataset=MenuDataset(snapshot:model.snapshot,query:MenuQuery(capture:now,period:0,client:0,net:false,privacyEpoch:model.ui.privacyEpoch))!
        model.revealRecentUsage(dataset)
        let recent=try result(),unfiltered=ExportMenu(model:model,query:recent)
        precondition(model.ui.report?.bounds==dataset.insights.recentBounds && model.ui.scroll==0 && model.ui.expandedSession==nil)
        precondition(!model.ui.sessions.inputOnly && recent.analytics.groups.count==3 && recent.matches.count==3)
        precondition(recent.analytics.ordered(model.ui.sessionOrder,inputOnly:model.ui.sessions.inputOnly,baseline:[:]).1.count==3)
        model.ui.sessions.inputOnly=true
        let empty=ExportMenu(model:model,query:recent)
        precondition(unfiltered.exportRows().count==3 && empty.exportRows().isEmpty && empty.exportRows(all:true).count==3)
        model.returnFromReport()
        precondition(model.ui.page == .sessions && model.ui.report==nil && model.ui.sessions.inputOnly)
        precondition(model.ui.sessionOrder == .cache && model.ui.expandedSession==id && model.ui.sessions.hourLimit==9)
        precondition(model.ui.sessionLimit==60 && model.ui.scroll==142 && model.ui.pendingReturn?.scroll==142)
        print("PASS 3+5 selected rows saved from 12, anonymous IDs, no fallback with zero matches, pinned 3 sessions, exact list and navigation restoration")
        guard interactive else {return}
        model.ui.pendingReturn=nil
        model.ui.scroll=0
        let pinned=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:593),styleMask:.borderless,backing:.buffered,defer:false)
        pinned.isReleasedWhenClosed=false
        let overview=NSHostingView(rootView:Overview(model:model).frame(width:1000,height:593))
        overview.sizingOptions=[]
        pinned.contentView=overview
        pinned.orderBack(nil)
        defer {pinned.orderOut(nil);pinned.contentView=nil}
        try await pause()
        model.revealRecentUsage(dataset)
        try await pause()
        try capture(pinned,"recent-sessions")
        precondition(!model.ui.sessions.inputOnly && model.ui.expandedSession==nil)
        try await press(pinned,x:314,y:102)
        precondition(model.ui.report==nil && model.ui.sessions.inputOnly && model.ui.sessionOrder == .cache)
        precondition(model.ui.expandedSession==id && model.ui.sessions.hourLimit==9 && model.ui.sessionLimit==60)
        try capture(pinned,"recent-return")
        pinned.orderOut(nil)
        pinned.contentView=nil
        print("PASS pinned sessions native Back restores input filter, sort, expansion and limits")
        try add("prior",amount:60,age:29*3600+1800)
        try add("current",amount:120,age:5*3600+1800)
        model.ui.page = .overview
        model.snapshot=Snapshot(readings,now:now)
        model.sync.record(readings,at:now)
        let start=now.addingTimeInterval(-6*3600)
        model.selectTime(start..<start.addingTimeInterval(3600),title:"04:00–05:00")
        let before=QueryKey(model)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:664,height:526),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:ComparePeriodsView(model:model).environment(\.locale,AppLanguage.locale).background(Color.previewCanvas))
        window.orderBack(nil)
        defer {window.orderOut(nil);window.contentView=nil}
        try await pause()
        try capture(window,"comparison-dates")
        try await press(window,x:587,y:70)
        try capture(window,"comparison-chart")
        precondition(QueryKey(model)==before)
        print("PASS comparison window preserves selected chart hour")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
    static func press(_ window:NSWindow,x:CGFloat,y:CGFloat) async throws {
        let point=NSPoint(x:x,y:window.contentView!.bounds.height-y)
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
            let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(e)
        }
        try await pause()
    }
    static func capture(_ window:NSWindow,_ name:String) throws {
        if ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1",CGPreflightScreenCaptureAccess(),window.windowNumber>0 {
            let shot=Process()
            shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments=["-x","-o","-l",String(window.windowNumber),Sample.out.appendingPathComponent(name+".png").path]
            try shot.run();shot.waitUntilExit()
            guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
            return
        }
        let view=window.contentView!
        let image=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(name+".png"))
    }
}
