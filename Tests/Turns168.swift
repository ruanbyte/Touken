import Foundation
import UsageCore
import SwiftUI

@main @MainActor struct Turns168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TOKEN_PREVIEW_TURN_CHECK"]=="1"
        let titles=ProcessInfo.processInfo.environment["TP_TITLE_UI"]=="1"
        if interactive || titles {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {
                if titles {try await reviewTitles();exit(0)}
                try await check()
                if interactive {try await review()}
                exit(0)
            } catch {print("FAIL",error);exit(1)}
        }
        if interactive || titles {NSApp.run()} else {dispatchMain()}
    }

    // Only the explicit UI probe touches its own, isolated window.
    static func reviewTitles() async throws {
        let home=Sample.fixtureRoot.appendingPathComponent("title-window-"+UUID().uuidString)
        let domain="titles-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer {prefs.removePersistentDomain(forName:domain);try? FileManager.default.removeItem(at:home)}
        try Sample.turnLog(at:home)
        let title=L("核对菜单栏用量与归档记录，修复切换时区后仍然显示昨天日期的问题",
                    "Check the menu bar totals and fix yesterday’s date showing up after a time zone change")
        let json=try JSONSerialization.data(withJSONObject:["id":"session-MUST_NOT_COPY","thread_name":title])
        try json.write(to:home.appendingPathComponent(".codex/session_index.jsonl"))
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        model.chooseRefresh(.manual)
        let sources=LiveSources(home:home,storage:home.appendingPathComponent("data"),paused:[],interval:60)
        model.startSetup(.local,sources:sources,excludingLocal:Set(clients.dropFirst()),analyzeTurns:true)
        defer {model.disconnect()}
        func settle() async throws {
            for _ in 0..<400 {
                if model.connected && !model.loading {return}
                try await Task.sleep(for:.milliseconds(20))
            }
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try await settle()
        guard let event=model.snapshot.events.first,let key=event.session else {throw LocalError.invalid}
        model.changePeriod(0,to:event.row.date)
        model.ui.page = .sessions
        let query=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
        precondition(query.analytics.groups.count==1 && model.sessionName(key,client:0)==title)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:390),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:AnyView(EmptyView()))
        host.sizingOptions=[]
        window.contentView=host
        defer {window.close()}
        func section(_ wide:Bool) -> AnyView {
            AnyView(ScrollView{SessionAnalysis(model:model,query:query,wide:wide).padding(16)}.background(Color.previewCanvas))
        }
        host.rootView=section(false)
        window.orderBack(nil)
        func capture(_ name:String) async throws {
            try await Task.sleep(for:.milliseconds(340))
            guard let image=host.bitmapImageRepForCachingDisplay(in:host.bounds) else {throw LocalError.invalid}
            host.cacheDisplay(in:host.bounds,to:image)
            let filename="session-"+name+"-"+L("zh","en")+".png"
            try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(filename))
        }
        window.appearance=NSAppearance(named:.aqua)
        try await Task.sleep(for:.milliseconds(440))
        precondition(model.showsSessionTitles && model.sessionName(key,client:0)==title)
        try await capture("short")
        window.appearance=NSAppearance(named:.darkAqua)
        window.setContentSize(NSSize(width:950,height:390))
        host.rootView=section(true)
        try await capture("wide")
        window.setContentSize(NSSize(width:486,height:549))
        host.rootView=AnyView(RecordSheet(model:model,event:event).background(Color.previewPaper))
        try await capture("record")
        let clock=MenuController.shared.clock
        defer {MenuController.shared.clock=clock}
        MenuController.shared.clock={event.row.date}
        model.snapshot=Snapshot(model.snapshot.readings,now:event.row.date)
        window.setContentSize(NSSize(width:376,height:760))
        host.rootView=AnyView(MenuPanel(model:model,selection:MenuSelection(),maxHeight:760,firstOpen:false)
            .background(Color.previewPaper))
        try await capture("menu")
        window.setContentSize(NSSize(width:950,height:390))
        host.rootView=section(true)
        model.privacy=true
        precondition(model.sessionName(key,client:0)==nil)
        try await capture("private")
        model.privacy=false
        try await Sample.activate("sessions.titles")
        try await settle()
        precondition(!model.showsSessionTitles && model.sessionName(key,client:0)==nil)
        try addChild(home)
        model.showSessionTitles(true)
        try await settle()
        model.changePeriod(0,to:event.row.date)
        model.ui.page = .project
        model.ui.filter.project=event.project
        model.ui.filter.model="gpt-5"
        let project=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
        let items=project.analytics.groups
        precondition(items.count==1 && items[0].children.count==1 && items[0].id==key)
        let child=items[0].children.first!
        precondition(model.sessionName(child,client:0)=="Ada" && model.sessionName(key,client:0)==title)
        model.ui.page = .sessions
        model.ui.expandedSession=nil
        window.setContentSize(NSSize(width:950,height:690))
        host.rootView=AnyView(ScrollView{SessionAnalysis(model:model,query:project,wide:true).padding(16)}.background(Color.previewCanvas))
        try await Task.sleep(for:.milliseconds(440))
        try await Sample.activate("sessions.expand")
        precondition(model.ui.expandedSession==key)
        try await capture("family")
        try await Sample.activate("sessions.children")
        try await capture("children")
        model.ui.page = .project
        window.setContentSize(NSSize(width:680,height:440))
        let chart=AttributionChart(model:model,data:project.attribution,isProject:true,comparison:nil,net:false,compact:true){EmptyView()}
        host.rootView=AnyView(ScrollView{chart}.padding(16).background(Color.previewCanvas))
        try await capture("project")
        try await Sample.activate("sessions.titles")
        try await settle()
        precondition(items.allSatisfy{model.sessionName($0.id,client:$0.client)==nil})
        try await capture("project-private")
        print("PASS session title switch, narrow and wide native views, privacy and revocation")
    }

    private static func addChild(_ home:URL)throws {
        let parent=home.appendingPathComponent(".codex/sessions/rollout-turns.jsonl")
        let source=try String(contentsOf:parent,encoding:.utf8)
        try source.replacingOccurrences(of:#""cwd":"/tmp/Sample""#,with:#""cwd":"/tmp/Sample","source":"cli""#)
            .write(to:parent,atomically:true,encoding:.utf8)
        let worker = #"""
        {"timestamp":"2026-01-12T03:35:00Z","type":"session_meta","payload":{"id":"child","cwd":"/tmp/Sample","session_id":"session-MUST_NOT_COPY","parent_thread_id":"session-MUST_NOT_COPY","thread_source":"subagent","agent_nickname":"Ada","source":{"subagent":{"thread_spawn":{"parent_thread_id":"session-MUST_NOT_COPY","agent_nickname":"Ada"}}}}}
        {"timestamp":"2026-01-12T03:36:00Z","type":"token_usage_record","payload":{"thread_id":"child","session_id":"session-MUST_NOT_COPY","response_id":"worker-1","model":"gpt-5","usage":{"input_tokens":100,"output_tokens":5}}}

        """#
        try Data(worker.utf8).write(to:home.appendingPathComponent(".codex/sessions/rollout-child.jsonl"))
    }

    private static func family() throws {
        let home=Sample.fixtureRoot.appendingPathComponent("family-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        try Sample.turnLog(at:home)
        try addChild(home)
        let rows=try Reader(.codex,home:home).read(analyzeTurns:true,permit:TurnPermission(titles:false)).reading
        var readings=clients.map{Reading(tool:$0)}
        readings[0]=rows
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let now=ISO8601DateFormatter().date(from:"2026-01-12T04:00:00Z")!
        m.snapshot=Snapshot(readings,now:now)
        m.ui.page = .sessions
        m.range(0)
        func query()throws->PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames)
        }
        let q=try query(),raw=Set(q.rows.compactMap{$0.session})
        precondition(raw.count==2 && q.rows.count==8 && q.analytics.groups.count==1)
        let family=q.analytics.groups[0]
        precondition(family.children.count==1 && family.totals.count==8 && family.totals.amount.value==q.count.total)
        precondition(q.analytics.timeline.rows[family.id]?.values.reduce(0){$0+$1.count}==8)
        precondition(SessionHours.build(q.rows,session:family.id,net:false).reduce(0){$0+$1.sum.count}==8)
        let key=family.children.first!
        precondition(raw.contains(key) && raw.contains(family.id) && key != family.id)
        let menu=MenuDataset(snapshot:m.snapshot,query:MenuQuery(capture:now,period:0,client:nil,net:false,privacyEpoch:0))!
        precondition(menu.sessionsCount==1 && menu.sessions.first?.amount.count==8 && menu.sessions.first?.id==family.id)
        let exported=try ActivityExport(events:q.rows,net:false,name:{_ in "Example"}).data(.report)
        let records=try JSONSerialization.jsonObject(with:exported) as! [[String:Any]]
        precondition(records.count==8 && Set(records.compactMap{$0["session_alias"] as? String}).count==2)
        m.inspectSession(family)
        let full=try query()
        precondition(full.matches.count==8)
        m.search=sessionTag(family.id)
        let tagged=try query()
        precondition(tagged.matches.count==8 && !tagged.sessionTagCollision)
        m.search=sessionTag(key)
        let one=try query()
        precondition(one.matches.count==1 && one.matches[0].session==key)
        m.search=""
        m.returnToList()
        m.viewSessionRecords(key,title:sessionTag(key))
        let child=try query()
        precondition(child.matches.count==1 && child.matches.first?.total==105)
        m.returnToList()
        m.selectAgent(.subagent)
        let workers=try query()
        precondition(workers.count.total==105 && workers.analytics.groups[0].id==key)
        print("PASS verified parent and child counted once, combined hours, timeline, drill-down and separate agent filtering")
    }

    static func review() async throws {
        let home=Sample.fixtureRoot.appendingPathComponent("turn-check-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        try timedLog(at:home)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.setTurnAnalysis(true)
        let reading=try Reader(.codex,home:home).read(analyzeTurns:true).reading
        var rows=clients.map {Reading(tool:$0)}
        rows[0]=reading
        let snapshot=Snapshot(rows,now:Sample.clock)
        let session=TurnSelection(snapshot.events).groups.first!.id.session
        let item=SessionGroup(id:session,client:0,earliest:Sample.clock,latest:Sample.clock)
        let b=NSRect(x:0,y:0,width:710,height:570)
        let window=NSWindow(contentRect:b,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let view=TurnSection(model:model,item:item,rows:snapshot.events,net:false)
            .padding(18).frame(width:710,height:570,alignment:.topLeading)
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        window.contentView=host
        window.setContentSize(b.size)
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await Task.sleep(for:.milliseconds(430))
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
            let event=NSEvent.mouseEvent(with:type,location:NSPoint(x:138,y:b.height-28),modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
        try await Task.sleep(for:.milliseconds(720))
        guard let sheet=window.attachedSheet,let root=sheet.contentView else {
            print("提示未打开可核对的轮次")
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        for dark in [false,true] {
            sheet.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            try await Task.sleep(for:.milliseconds(330))
            let file=dark ? "turn-review-dark.png":"turn-review.png"
            if ProcessInfo.processInfo.environment["TOKEN_PREVIEW_COMPOSITED"]=="1",
               CGPreflightScreenCaptureAccess(),sheet.windowNumber>0 {
                let shot=Process()
                shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
                shot.arguments=["-x","-o","-l",String(sheet.windowNumber),Sample.out.appendingPathComponent(file).path]
                try shot.run();shot.waitUntilExit()
                guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
            } else {
                let image=root.bitmapImageRepForCachingDisplay(in:root.bounds)!
                root.cacheDisplay(in:root.bounds,to:image)
                try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent(file))
            }
        }
        model.setTurnAnalysis(false)
        try await Task.sleep(for:.milliseconds(540))
        guard window.attachedSheet==nil else {throw CocoaError(.validationMissingMandatoryProperty)}
        print("PASS flagged shortcut, light/dark sheet and revoke")
    }

    static func check() async throws {
        try family()
        try checkToolResults()
        let home=Sample.fixtureRoot.appendingPathComponent("turns-"+UUID().uuidString)
        let domain="turns-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        let fm=FileManager.default
        defer {prefs.removePersistentDomain(forName:domain);try? fm.removeItem(at:home)}
        try Sample.turnLog(at:home)
        let index=home.appendingPathComponent(".codex/session_index.jsonl")
        let initial = #"""
        {"id":"session-MUST_NOT_COPY","thread_name":"First name"}
        {"id":"session-MUST_NOT_COPY","thread_name":"Fix   the report MUST_NOT_COPY","updated_at":"2026-01-01T00:00:00Z"}
        {"id":"session-MUST_NOT_COPY","thread_name":"Earlier","updated_at":"2025-01-01T00:00:00Z"}
        {"id":"unrelated","thread_name":"Unrelated"}
        """#
        try Data(initial.utf8).write(to:index)
        let db=home.appendingPathComponent("history")
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        model.chooseRefresh(.manual)
        let sources=LiveSources(home:home,storage:db,paused:[],interval:60)
        func settle() async throws {
            for _ in 0..<400 {
                if model.connected && !model.loading {return}
                try await Task.sleep(for:.milliseconds(20))
            }
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        model.startSetup(.local,sources:sources,excludingLocal:Set(clients.dropFirst()))
        try await settle()
        let original=model.snapshot.events
        precondition(original.count==7 && sources.active==[0])
        precondition(!model.analyzesTurns && original.allSatisfy{$0.row.turnEvidence==nil})
        model.setTurnAnalysis(true)
        try await settle()
        let key=original.first!.session!
        func title()->String? {model.sessionName(key,client:0)}
        precondition(title()=="Fix the report MUST_NOT_COPY" && model.showsSessionTitles)
        model.showSessionTitles(false)
        try await settle()
        precondition(title()==nil && !Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil})).showsSessionTitles)
        model.setTurnAnalysis(false)
        model.setTurnAnalysis(true)
        try await settle()
        precondition(!model.showsSessionTitles && title()==nil)
        model.showSessionTitles(true)
        try await settle()
        precondition(title()=="Fix the report MUST_NOT_COPY" && model.sessionName(key,client:1)==nil)
        precondition(Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil})).showsSessionTitles)
        let firstName="Fix the report MUST_NOT_COPY"
        model.jump(rows:model.snapshot.events,bounds:model.periodRange.bounds,client:0,title:sessionTag(key),session:key)
        precondition(model.ui.report != nil && title()==nil && model.liveSessionName(key,client:0)==firstName)
        model.returnFromReport()
        precondition(title()==firstName)
        model.privacy=true
        precondition(title()==nil && model.liveSessionName(key,client:0)==nil)
        model.privacy=false
        precondition(title()=="Fix the report MUST_NOT_COPY")
        let permit=TurnPermission(titles:true)
        let reader=Reader(.codex,home:home)
        func read()throws -> (reading:Reading,changed:Bool) {try reader.read(analyzeTurns:true,permit:permit)}
        func check(_ result:(reading:Reading,changed:Bool),_ name:String?,changed:Bool=true) {
            precondition(result.changed==changed && result.reading.events==7)
            precondition(result.reading.sessionNames.name(key,tool:clients[0],using:permit)==name)
        }
        check(try read(),"Fix the report MUST_NOT_COPY")
        check(try read(),"Fix the report MUST_NOT_COPY",changed:false)
        let renamed=Data(#"""
        {"id":"session-MUST_NOT_COPY","thread_name":"Older","updated_at":"2025-12-30T00:00:00Z"}
        {"id":"session-MUST_NOT_COPY","thread_name":"改名后 MUST_NOT_COPY","updated_at":"2090-02-11T11:00:00.123Z"}
        {"id":"session-MUST_NOT_COPY","thread_name":"Stale"}
        """#.utf8)
        try renamed.write(to:index,options:.atomic)
        check(try read(),"改名后 MUST_NOT_COPY")
        try Data(#"{"id":"session-MUST_NOT_COPY","thread_name":"spoof\u202Etxt"}"#.utf8).write(to:index,options:.atomic)
        check(try read(),nil)
        try Data("invalid\n".utf8).write(to:index)
        check(try read(),nil,changed:false)
        let other=home.appendingPathComponent("unrelated.jsonl")
        try renamed.write(to:other)
        try fm.removeItem(at:index)
        try fm.createSymbolicLink(at:index,withDestinationURL:other)
        check(try read(),nil,changed:false)
        try fm.removeItem(at:index)
        try fm.linkItem(at:other,to:index)
        check(try read(),nil,changed:false)
        try fm.removeItem(at:index)
        try renamed.write(to:index)
        let named=try read()
        check(named,"改名后 MUST_NOT_COPY")
        permit.revoke()
        check(named,nil)
        model.recount(0)
        try await settle()
        precondition(title()=="改名后 MUST_NOT_COPY")
        let safeLabel=clients[0]+" "+sessionTag(key)
        model.viewSessionRecords(key,title:safeLabel,project:nil,engine:nil)
        precondition(model.ui.filter.sessionTitle==safeLabel && !model.ui.filter.sessionTitle.contains("MUST_NOT_COPY"))
        let filter=model.ui.filter
        precondition(model.sessionFilterLabel(filter)=="改名后 MUST_NOT_COPY")
        model.privacy=true
        precondition(model.sessionFilterLabel(filter)==safeLabel)
        model.privacy=false
        model.ui.filter=SelectionScope()
        print("PASS explicit title consent, private display, rename without usage, invalid text, replacement and link rejection")
        let current=model.snapshot.events
        let selection=TurnSelection(current)
        precondition(selection.groups.count==5 && selection.unmatched==1,"\(selection.groups.count) turns, \(selection.unmatched) unassigned")
        precondition(selection.unmatchedUsage.total==1100 && TurnSelection(current,net:true).unmatchedUsage.total==1000)
        for net in [false,true] {
            let split=TurnSelection(current.filter{$0.model=="gpt-5.6"},net:net)
            precondition(split.unmatched==2 && split.unmatchedUsage.total==(net ? 2650:2850))
        }
        precondition(selection.groups.map(\.task)==["fix","review","docs","research","refactor"])
        precondition(selection.groups[0].rows.count==2 && selection.groups[0].failures==1 && selection.groups[0].retries==1)
        precondition(selection.groups.filter(\.flagged).count==1 && selection.authorized)
        precondition(selection.groups[0].operations==["读取 · 成功","终端命令 · 结果未知"])
        let partialTiming=selection.groups[0].timing
        precondition(partialTiming?.activeRate==nil && partialTiming?.toolWaitMs==nil)
        let last=selection.groups[0].rows.max{$0.row.date<$1.row.date}!
        precondition(partialTiming?.intervalRate(last)==500.0/240.0)
        precondition(selection.reviewTitle=="1 轮有失败和重试…")
        let notes=selection.groups[0].review.joined()
        precondition(notes.contains("无法对应") && notes.contains("正常恢复") && notes.contains("结果未知"))
        precondition(!notes.contains("读取失败") && !notes.contains("成功") && !notes.contains("MUST_NOT_COPY"))
        precondition(TurnSelection(current.filter{$0.model=="gpt-5.6"}).reviewTitle==nil)
        precondition(ToolStep.parse("read:success,private:failure").isEmpty)
        precondition(ToolStep.parse("read:success,,shell:failure").isEmpty)
        precondition(current.map(\.id)==original.map(\.id) && UsageSum(current,net:true)==UsageSum(original,net:true))
        precondition(sources.active==[0] && Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil})).analyzesTurns)
        func export(_ events:[Event],_ format:ActivityExport.Format = .report)throws->String {
            let data=try ActivityExport(events:events,net:false,name:{_ in "Sample"}).data(format)
            let contents=String(decoding:data,as:UTF8.self)
            precondition(!contents.contains("MUST_NOT_COPY") && !contents.contains("原文"))
            return contents
        }
        let analysis=try export(current)
        let bytes=Data(analysis.utf8)
        let items=try JSONSerialization.jsonObject(with:bytes) as! [[String:Any]]
        precondition(items.filter{$0["turn_evidence"] != nil}.count==6)
        for ordinary in [ActivityExport.Format.json,.csv] {
            let regular=try export(current,ordinary)
            precondition(!regular.contains("turn_evidence") && !regular.contains("fix"))
        }
        let single=try export(current.filter{$0.model=="gpt-5"})
        precondition(!single.contains("turn_evidence") && !single.contains("tool_sequence") && single.contains("codex_response"))
        let remaining=try export(current.filter{$0.model=="gpt-5.6"})
        precondition(!remaining.contains("fix") && remaining.contains("review"))
        print("PASS 5 turns, 1 retry, 1 unmatched, manual consent & no partial turn export")
        let t=ISO8601DateFormatter().date(from:"2026-01-12T03:02:00Z")!
        let added=model.updateRules{$0.exclusions=[LocalRules.Exclusion(tool:clients[0],start:t,end:t.addingTimeInterval(90))]}
        let after=try export(model.snapshot.events)
        precondition(added && model.snapshot.events.count==7 && !after.contains("fix") && after.contains("review"),
                     "excluded retry must hide its entire turn even when both calls are visible")
        let reset=model.updateRules{$0.exclusions=[]}
        precondition(reset && TurnSelection(model.snapshot.events).groups.count==5)
        model.setTurnAnalysis(false)
        precondition(title()==nil && model.liveSessionName(key,client:0)==nil && !model.showsSessionTitles && prefs.bool(forKey:TurnPermission.titleKey))
        let stale=try export(current)
        precondition(!stale.contains("turn_evidence") && !selection.authorized && !model.loading)
        precondition(selection.groups[0].timing==nil && !stale.contains("checkpoint"))
        precondition(selection.reviewTitle==nil && selection.groups[0].review.isEmpty && selection.groups[0].steps.isEmpty)
        model.setTurnAnalysis(true)
        try await settle()
        precondition(title()=="改名后 MUST_NOT_COPY" && model.showsSessionTitles)
        let again=try export(model.snapshot.events)
        precondition(again==analysis && !selection.authorized && TurnSelection(current).groups.isEmpty)
        model.disconnect()
        precondition(!model.analyzesTurns && prefs.object(forKey:TurnPermission.key)==nil)
        try auditHistory(db)
        print("PASS excluded retry, frozen report revoke/regrant, no new raw text or turn metadata in history")
    }
    static func timedLog(at home:URL) throws {
        try Sample.turnLog(at:home)
        let url=home.appendingPathComponent(".codex/sessions/rollout-turns.jsonl")
        var lines=try String(contentsOf:url,encoding:.utf8).components(separatedBy:"\n")
        let first=lines.firstIndex{$0.contains("step-a")}!
        let last=lines.firstIndex{$0.contains("step-b")}!
        let start=lines[first],end=lines[first+1]
        lines.replaceSubrange(first...last,with:[
            start,end.replacingOccurrences(of:"true",with:"false"),
            start.replacingOccurrences(of:"step-a",with:"step-b").replacingOccurrences(of:"03:01:",with:"03:03:"),
            end.replacingOccurrences(of:"step-a",with:"step-b").replacingOccurrences(of:"03:02:",with:"03:04:")
        ])
        let done=lines.firstIndex{$0.contains("task_complete")}!
        lines[done]=lines[done].replacingOccurrences(of:#""task_complete""#,with:#""task_complete","duration_ms":360000"#)
        try Data(lines.joined(separator:"\n").utf8).write(to:url)
    }
    // Same tool and arguments, with a failed call followed by a successful
    // retry. The scanner proves the steps but does not prove task completion.
    static func checkToolResults() throws {
        let home=Sample.fixtureRoot.appendingPathComponent("tool-steps-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        try timedLog(at:home)
        let reading=try Reader(.codex,home:home).read(analyzeTurns:true).reading
        var rows=clients.map {Reading(tool:$0)}
        rows[0]=reading
        let selection=TurnSelection(Snapshot(rows,now:Sample.clock).events)
        let group=selection.groups.first!
        let timing=group.timing!
        precondition(timing.turnMs==360000 && timing.toolWaitMs==120000 && timing.activeRate==1000.0/240.0)
        precondition(timing.ordered && TurnSelection(Array(group.rows.dropFirst())).groups.isEmpty)
        let report=ActivityExport(events:Array(group.rows.reversed()),net:true,name:{_ in "Sample"})
        let payload=try report.data(.report)
        let object=try JSONSerialization.jsonObject(with:payload) as! [[String:Any]]
        let stamps=object.compactMap{$0["turn_evidence"] as? [String:Any]}.sorted{
            ($0["checkpointIndex"] as! Int)<($1["checkpointIndex"] as! Int)
        }
        precondition(stamps.count==2 && stamps[0]["checkpointMs"]==nil && stamps[1]["checkpointMs"] as? Int==240000)
        precondition(stamps.allSatisfy{$0["turnMs"] as? Int==360000 && $0["toolWaitMs"] as? Int==120000})
        for type in [ActivityExport.Format.csv,.json] {
            let ordinary=String(decoding:try report.data(type),as:UTF8.self)
            precondition(!ordinary.contains("checkpoint") && !ordinary.contains("toolWaitMs") && !ordinary.contains("turnMs"))
        }
        if ProcessInfo.processInfo.environment["TOKEN_PREVIEW_TIMING_EXPORT"]=="1" {
            try payload.write(to:Sample.out.appendingPathComponent("timing.json"),options:.withoutOverwriting)
        }
        print("PASS timed Codex report, net independent, ordinary exports omit timing")
        precondition(group.operations==["读取 · 失败","读取 · 成功"])
        precondition(group.failures==1 && group.retries==1 && group.repeatedReads==1 && group.reads==2)
        let note=group.review.joined()
        precondition(note.contains("第 1 步") && note.contains("最后一步") && note.contains("成功"))
        precondition(note.contains("任务是否完成") && note.contains("2 次读取") && !note.contains("MUST_NOT_COPY"))
        precondition(selection.groups.dropFirst().allSatisfy{$0.review.isEmpty})
        print("PASS failed tool, subsequent success, repeated read, no claim about task outcome")
    }
    static func auditHistory(_ db:URL)throws {
        for case let file as URL in FileManager.default.enumerator(at:db,includingPropertiesForKeys:[.isRegularFileKey])! {
            guard try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else {continue}
            let data=try Data(contentsOf:file)
            for forbidden in ["MUST_NOT_COPY","turn_evidence","repeatedReads","checkpointIndex","turnMs","toolWaitMs"] {
                precondition(data.range(of:Data(forbidden.utf8))==nil)
            }
        }
    }
}
