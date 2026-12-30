import SwiftUI
import UsageCore

// Runs with a private pasteboard. The optional registry test must be opted into.
@main @MainActor enum DetectionJourney {
    static func main(){
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {try await run();print("PASS DetectionJourney",AppLanguage.active.rawValue);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    // Exercise the actual ActivityList → RecordSheet binding. Send events
    // only to our fixture window, never to the user's mouse or keyboard.
    static func recordNavigation() async throws {
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {accounts.stop()}
        let model=Model(accounts:accounts)
        model.snapshot=try Sample.history(at:Sample.clock,count:32,tools:[0,1])
        model.ui.page = .activity
        model.search="Sample"
        let menu=MenuController.shared
        var opens=0
        menu.install(model){opens+=1}
        defer {NSStatusBar.system.removeStatusItem(menu.item)}
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:1000,height:593),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.identifier=NSUserInterfaceItemIdentifier("overview.fixture")
        panel.alphaValue=0
        let host=NSHostingView(rootView:Overview(model:model))
        host.sizingOptions=[]
        panel.contentView=host
        panel.orderBack(nil)
        defer {panel.orderOut(nil);panel.contentView=nil}
        func records(_ view:NSView)->NSScrollView? {
            if let scroll=view as? NSScrollView,scroll.bounds.width>500 {return scroll}
            for subview in view.subviews {
                if let list=records(subview) {return list}
            }
            return nil
        }
        func press(_ window:NSWindow,_ point:NSPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!)
            }
            try await Task.sleep(for:.milliseconds(480))
        }
        func clickRow() async throws {
            try await Task.sleep(for:.milliseconds(450))
            host.layoutSubtreeIfNeeded()
            guard let clip=records(host)?.contentView else {throw CocoaError(.validationMissingMandatoryProperty)}
            let y=clip.isFlipped ? clip.bounds.minY+94:clip.bounds.maxY-94
            try await press(panel,clip.convert(NSPoint(x:clip.bounds.midX,y:y),to:nil))
        }
        func showRecord() async throws -> NSWindow {
            try await clickRow()
            guard let sheet=panel.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
            return sheet
        }
        model.range(PeriodRange.last24HoursIndex)
        try await Task.sleep(for:.milliseconds(600))
        let original=model.snapshot
        let key=QueryKey(model)
        model.testQueryDelay = .seconds(2)
        model.apply(Snapshot(original.readings,now:original.captured+86460))
        precondition(QueryKey(model).canDisplay(key) && QueryKey(model) != key)
        try await clickRow()
        precondition(model.ui.recordDetail==nil && panel.attachedSheet==nil,"Stale rows opened after rolling expiry")
        model.testQueryDelay=nil
        model.apply(original)
        model.range(0)
        let sheet=try await showRecord()
        guard let event=model.ui.recordDetail,let session=event.session else {throw CocoaError(.validationMissingMandatoryProperty)}
        precondition(menu.navigationLocked(model) && !model.settingsLocked)
        let other=Model(accounts:accounts)
        precondition(!menu.navigationLocked(other))
        menu.showDetection()
        precondition(model.ui.page == .activity && model.search=="Sample" && panel.attachedSheet===sheet,
                     "Menu detection replaced the activity page behind Record Details")
        let prefs=MacMenuPreferences.shared,tab=model.ui.settingsTab
        menu.showSettings(.accounts,account:2)
        prefs.openNotification("quota.fixture")
        prefs.openNotification("budget.fixture")
        precondition(opens==4 && !model.settings && model.ui.settingsTab==tab && model.ui.accountSelection==nil)
        precondition(!model.ui.showingSpending && prefs.quotaNotice==nil && model.exitProtection==nil)
        menu.showMain{_ in preconditionFailure("A menu report replaced the record")}
        // Close with Done, then reopen exactly the same row and follow it.
        try await press(sheet,NSPoint(x:sheet.contentView!.bounds.width-50,y:35))
        precondition(panel.attachedSheet==nil && model.ui.recordDetail==nil && !menu.navigationLocked(model))
        let reopened=try await showRecord()
        precondition(model.ui.recordDetail?.id==event.id && menu.navigationLocked(model))
        try await press(reopened,NSPoint(x:228,y:35)) // View Session
        precondition(model.ui.page == .sessions && model.ui.filter.session==session &&
                     model.activeReturn?.origin.recordID==event.id && !menu.navigationLocked(model))
        model.returnToList()
        precondition(model.ui.page == .activity && model.search=="Sample" && model.ui.markedRecord==event.id)
        model.ui.recordDetail=event
        try await Task.sleep(for:.milliseconds(450))
        precondition(panel.attachedSheet != nil && !model.settingsLocked)
        model.openDetection(from:event)
        precondition(model.ui.page == .detection && model.detection.session.target==event.model)
        try await Task.sleep(for:.milliseconds(450))
        precondition(panel.attachedSheet==nil && !menu.navigationLocked(model))
        model.leaveDetection()
        precondition(model.ui.page == .activity && model.search=="Sample" && model.ui.markedRecord==event.id)
        model.ui.recordDetail=event
        model.privacy=true
        precondition(model.ui.recordDetail==nil && !menu.navigationLocked(model))
        panel.orderOut(nil)
        panel.contentView=nil
        menu.showDetection()
        precondition(model.ui.page == .detection)
        menu.showSettings(.accounts,account:2)
        precondition(model.settings && model.ui.settingsTab==PreferencePane.accounts.rawValue && model.ui.accountSelection==2)
        print("PASS Record Details protects menu and notification routes, keeps session and model actions, and unlocks on close")
    }
    static func recordDates() async throws {
        let original=ProcessInfo.processInfo.environment["TZ"]
        func useZone(_ zone:String?) {
            if let zone {setenv("TZ",zone,1)} else {unsetenv("TZ")}
            NSTimeZone.resetSystemTimeZone()
            NotificationCenter.default.post(name:.NSSystemTimeZoneDidChange,object:nil)
        }
        defer {useZone(original)}
        useZone("Asia/Singapore")
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {accounts.stop()}
        let model=Model(accounts:accounts)
        let midnight=ISO8601DateFormatter().date(from:"2026-12-23T00:00:00+08:00")!
        // In Los Angeles these records straddle local midnight.
        let history=try Sample.history(at:midnight-8*3600+60,count:3,tools:[0])
        let early=history.events.last!,late=history.events.first!
        func capture(_ now:Date) {model.apply(Snapshot(history.readings,now:now))}
        capture(midnight-120)
        model.range(0)
        model.ui.page = .activity
        let day=model.periodRange
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:1000,height:593),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.alphaValue=0
        let host=NSHostingView(rootView:Overview(model:model))
        host.sizingOptions=[]
        panel.contentView=host
        panel.orderBack(nil)
        defer {panel.orderOut(nil);panel.contentView=nil}
        func check(_ event:Event,visible:Bool) async throws {
            let query=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,
                                       report:model.ui.report,names:model.visibleNames)
            precondition(query.matches.contains{$0.id==event.id}==visible)
            try await Task.sleep(for:.milliseconds(360))
            for _ in 0..<60 where (panel.attachedSheet != nil) != visible {try await Task.sleep(for:.milliseconds(10))}
            if visible {
                precondition(model.ui.recordDetail?.id==event.id && panel.attachedSheet != nil,
                             "A record still in the selection lost its detail sheet")
            } else {
                precondition(model.ui.recordDetail==nil && panel.attachedSheet==nil,
                             "Record Details kept an out-of-range record after the calendar changed")
            }
            precondition(MenuController.shared.navigationLocked(model)==visible && model.ui.page == .activity)
        }
        func open(_ event:Event) async throws {
            try await Task.sleep(for:.milliseconds(160))
            model.ui.recordDetail=event
            try await check(event,visible:true)
        }
        try await open(early)
        capture(midnight-60)
        try await check(early,visible:true)
        capture(midnight+60)
        try await check(early,visible:false)
        capture(midnight-60)
        try await open(early)
        useZone("America/Los_Angeles")
        try await check(early,visible:false)
        try await open(late)
        useZone("Asia/Singapore")
        try await check(late,visible:true)
        model.range(PeriodRange.last24HoursIndex)
        capture(late.row.date+86399)
        try await check(late,visible:true)
        capture(late.row.date+86401)
        try await check(late,visible:false)
        model.range(0)
        model.jump(rows:history.events,bounds:day.bounds,client:0,title:"Pinned",origin:day)
        try await open(early)
        useZone("America/Los_Angeles")
        capture(midnight+86400)
        precondition(!model.periodRange.bounds.contains(early.row.date))
        try await check(early,visible:true)
        model.ui.recordDetail=nil
        print("PASS live record dates, time zone and rolling expiry close only out-of-range details and keep pinned reports")
    }
    static func run() async throws {
        let settings=ProcessInfo.processInfo.environment
        let out=Sample.out
        let temp=out.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:temp)}
        setenv("TOUKEN_DETECTION_TEST_STORE",temp.appendingPathComponent("lib").path,1)
        let board=NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        let lib=DetectionLibrary.shared
        precondition(!lib.ready && !lib.busy && !lib.autoUpdate)
        try await recordNavigation()
        try await recordDates()
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        let m=Model(accounts:accounts)
        defer{accounts.stop()}
        precondition(m.activeDetection==nil && !m.shouldDelayUpdate && m.activeDetection==nil)
        let appDelegate=ToukenAppDelegate()
        appDelegate.model=m
        precondition(appDelegate.terminationReply { _ in fatalError() } == .terminateNow)
        m.clearing=true
        precondition(m.shouldDelayUpdate && m.exitProtection == .writing)
        precondition(appDelegate.terminationReply {$0 == .writing} == .terminateCancel)
        m.clearing=false
        m.ui.managingRates=true
        precondition(m.shouldDelayUpdate && m.exitProtection == .editing)
        m.ui.managingRates=false
        m.loading=true
        precondition(m.shouldDelayUpdate && m.exitProtection == nil)
        m.loading=false
        try await verifyRetention(m,temp)
        let tempHistory=DetectionWorkspace.historyFile(nextTo:temp.appendingPathComponent("usage",isDirectory:true))
        precondition(!tempHistory.hasDirectoryPath && tempHistory.deletingLastPathComponent().path==temp.path)
        let work=DetectionWorkspace(preferences:nil,ui:m.ui,board:board,store:tempHistory)
        let s=work.session
        // The second reply contained 328 values with 360 at position 208.
        var values=(0..<328).map{($0*37)%355+1}
        values[207]=360
        let clean=values.map(String.init).joined(separator:", ")
        let wrapped=clean.replacingOccurrences(of:", ",with:", "+String(UnicodeScalar(92))+"\n")
        let fence=String(repeating:"\u{60}",count:3)
        let windows=fence+"json\r\n["+wrapped.replacingOccurrences(of:"\n",with:"\r\n")+"]\r\n"+fence
        for input in [clean,wrapped,windows] {
            let reply=DetectionSession.strictReply(input)!
            precondition(reply.meetsMinimum(328) && reply.skipped==1)
            precondition(reply.values==values && reply.text==clean)
            precondition(reply.usable==values.filter{$0 != 360})
            precondition(DetectionSession.manualReply(input).values==values)
            precondition(DetectionSession.parse(reply.text)==reply.usable)
        }
        precondition(DetectionSession.strictReply("Answer: "+clean)==nil)
        for (n,minimum) in [(100,80),(328,181)] {
            for valid in [minimum-1,minimum,n] {
                let list=(0..<n).map{$0<valid ? $0+1 : [0,-3,356,1000][$0%4]}
                let text=list.map(String.init).joined(separator:", ")
                for reply in [DetectionSession.manualReply(text),DetectionSession.strictReply(text)!] {
                    precondition(reply.values==list && reply.usable.count==valid)
                    precondition(reply.meetsMinimum(n)==(valid>=minimum))
                    precondition(DetectionSession.parse(reply.scoringText(n))==reply.usable)
                }
            }
        }
        print("PASS outliers, 55% and 80 minimums, escaped lines, unrelated text")
        let w=NSPanel(contentRect:NSRect(x:30,y:30,width:1000,height:593),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false;w.alphaValue=0
        defer{w.orderOut(nil)}
        func render<V:View>(_ view:V,_ name:String,_ dark:Bool=false,_ width:CGFloat=1000,_ height:CGFloat=593) async throws{
            let root=NSHostingView(rootView:view.environment(\.locale,AppLanguage.locale))
            root.sizingOptions=[]
            w.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            w.contentView=root;w.setContentSize(NSSize(width:width,height:height));w.orderBack(nil)
            try await Task.sleep(for:.milliseconds(280))
            root.layoutSubtreeIfNeeded()
            let rep=root.bitmapImageRepForCachingDisplay(in:root.bounds)!
            root.cacheDisplay(in:root.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(AppLanguage.active.rawValue+"-"+name+".png"))
        }
        precondition(PreviewPage.sidebarPages.last == .detection)
        m.openDetection()
        precondition(m.ui.page == .detection && !m.connected)
        try await render(Connect(model:m),"setup",false,640,420)
        m.leaveDetection()
        precondition(m.ui.page == .overview)
        m.snapshot=try Sample.history(at:Date(),count:32,tools:[0,1])
        m.openDetection()
        precondition(m.ui.page == .detection)
        m.leaveDetection()
        m.ui.page = .activity
        m.search="Sample"
        let q=try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames)
        guard let row=q.matches.first else{throw CocoaError(.fileReadCorruptFile)}
        do {
            m.openDetection(from:row)
            precondition(m.ui.page == .detection && m.detection.session.target=="Sample")
            m.leaveDetection()
            precondition(m.ui.page == .activity && m.search=="Sample" && m.ui.pendingReturn?.recordID==row.id)
        }
        m.ui.page = .overview
        m.openDetection()
        precondition(m.detection.session.target.isEmpty && m.detection.session.source.isEmpty)
        try await render(Overview(model:m),"start")
        m.detection.session.fresh(demo:true)
        let uiSession=m.detection.session
        uiSession.busy=true
        precondition(m.shouldDelayUpdate && m.exitProtection == .detection)
        uiSession.busy=false
        uiSession.edit()
        uiSession.draft="temporary in-memory reply"
        precondition(m.shouldDelayUpdate && m.exitProtection == .detection)
        precondition(appDelegate.terminationReply {reason in
            precondition(reason == .detection)
            return false
        } == .terminateCancel)
        precondition(uiSession.draft=="temporary in-memory reply")
        precondition(appDelegate.terminationReply { _ in
            m.clearing=true
            return true
        } == .terminateCancel)
        m.clearing=false
        precondition(appDelegate.terminationReply {$0 == .detection} == .terminateNow)
        let suite="local.touken.update-guard."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let updater=SoftwareUpdates(defaults:prefs,info:[:])
        updater.start {m.shouldDelayUpdate}
        var installs=0
        precondition(updater.deferRelaunch {installs+=1})
        uiSession.cancelEdit()
        uiSession.accept(uiSession.sample)
        precondition(uiSession.count==1 && m.shouldDelayUpdate)
        uiSession.score()
        precondition(uiSession.report != nil && m.shouldDelayUpdate)
        try await Task.sleep(for:.milliseconds(420))
        precondition(installs==0 && updater.waiting)
        for _ in 0..<2 {uiSession.accept(uiSession.sample)}
        precondition(uiSession.report?.decision=="scored" && m.detection.records.isEmpty)
        precondition(!m.shouldDelayUpdate && m.exitProtection==nil)
        for _ in 0..<20 where installs==0 {try await Task.sleep(for:.milliseconds(50))}
        precondition(installs==1 && !updater.waiting)
        precondition(appDelegate.terminationReply { _ in fatalError() } == .terminateNow)
        print("PASS quit and update guards for writes, editors, test drafts, partial and completed reports")
        try await render(Overview(model:m),"result",true)
        m.leaveDetection();precondition(m.ui.page == .overview)
        m.openDetection();precondition(m.detection.session.report != nil)
        uiSession.clear()
        s.fresh(demo:true)
        s.startSmart()
        precondition(s.watching && s.hasUnfinishedWork && s.promptVersion==board.changeCount)
        let original=s.prompt
        board.clearContents();board.setString("unrelated",forType:.string)
        try await Task.sleep(for:.milliseconds(210))
        precondition(s.count==0 && s.promptVersion==nil)
        s.recopy();precondition(board.string(forType:.string)==original)
        for i in 0..<3 {
            s.receive();precondition(s.generated)
            let sample=s.sample
            s.copySample()
            precondition(s.count==i+1 && board.string(forType:.string)==(i==2 ? sample:s.prompt))
        }
        precondition(!s.watching && s.report?.decision=="scored" && work.records.isEmpty)
        s.fresh(demo:true)
        s.smart=false
        s.copyPrompt()
        board.clearContents();board.setString(s.prompt,forType:.string)
        s.receive()
        precondition(!s.generated,"An external copy must not count as our prompt")
        s.copyPrompt();s.receive();s.copySample()
        board.clearContents();board.setString(s.sample,forType:.string)
        s.paste()
        precondition(s.count==0 && !s.simHint.isEmpty,"An external copy must not count as our sample")
        s.copySample();s.paste()
        precondition(s.count==1 && work.records.isEmpty)
        s.clear()
        let archive=settings["TOUKEN_TEST_FINGERPRINT_ARCHIVE"]
        if archive != nil || settings["TOUKEN_TEST_REGISTRY"]=="1" {
            if let archive {try lib.loadTestArchive(URL(fileURLWithPath:archive))}
            else {lib.download()}
            while lib.busy {try await Task.sleep(for:.milliseconds(200))}
            if !lib.ready {print("Library",lib.message);throw CocoaError(.fileReadUnknown)}
            try await render(Overview(model:m),"manual")
            m.detection.session.smart=false
            try await render(Overview(model:m),"manual-dark",true)
            m.detection.session.smart=true
            m.detection.session.edit()
            try await render(Overview(model:m),"editor")
            m.detection.session.cancelEdit()
            s.smart=true
            func answer(_ usable:Int)->String {
                let valid=(0..<usable).map{String(($0*37+1)%355+1)}
                return (valid+Array(repeating:"360",count:s.expected-usable)).joined(separator:", ")
            }
            let limit=DetectionSession.Reply.minimum(s.expected)
            s.accept(answer(limit-1))
            precondition(s.count==0 && !s.warning.isEmpty)
            board.clearContents();board.setString(answer(limit),forType:.string);s.paste()
            precondition(s.count==1 && s.skippedNotice != nil)
            s.clear()
            s.source="Test";s.target="Model A"
            s.startSmart()
            precondition(lib.locked)
            for i in 0..<3 {
                if i==0 {
                    let short=answer(DetectionSession.Reply.minimum(s.expected)-1)
                    board.clearContents();board.setString(short,forType:.string);s.checkBoard()
                    precondition(s.count==0 && board.string(forType:.string)==short)
                }else if i==1 {
                    let duplicate=s.saved[0]!
                    board.clearContents();board.setString(duplicate,forType:.string);s.checkBoard()
                    precondition(s.count==1 && board.string(forType:.string)==duplicate)
                }
                let text=i==0 ? answer(DetectionSession.Reply.minimum(s.expected)) :
                    (0..<s.expected).map{String($0<3 ? 360 : ($0*37+i+3)%355+1)}.joined(separator:", ")
                board.clearContents();board.setString(text,forType:.string)
                try await Task.sleep(for:.milliseconds(220))
                precondition(s.count==i+1)
                precondition(s.skippedNotice != nil)
                if i==0 {
                    s.undoLast()
                    precondition(s.count==0 && board.string(forType:.string)==text)
                    s.startSmart()
                    board.clearContents();board.setString(text,forType:.string);s.checkBoard()
                    precondition(s.count==1)
                    work.prepare(source:"Other",target:"Model B")
                    precondition(s.source=="Test" && s.target=="Model A")
                }
                if i==2{precondition(board.string(forType:.string)==text)}
            }
            while s.busy {try await Task.sleep(for:.milliseconds(200))}
            precondition(s.report != nil && !s.watching)
            precondition(work.records.count==1 && work.records.first?.id==s.roundID)
            try await render(DetectionResult(model:m,work:work,summary:work.current!,live:true).padding(20),"local-ranking",false,730,540)
            s.clear()
            print("PASS outliers in manual, clipboard, undo, duplicate and local scoring")
            precondition(!lib.locked)
            lib.remove()
            precondition(!lib.ready)
        }
        s.clear()
        let previous=work.records.map(\.id)
        work.received(DetectionEngine.exampleReport(3))
        precondition(work.records.map(\.id)==[s.roundID]+previous)
        let persisted=try String(contentsOf:tempHistory,encoding:.utf8)
        precondition(!persisted.contains(original) && !persisted.contains(s.sample))
        work.delete(nil)
        precondition(work.records.isEmpty && !FileManager.default.fileExists(atPath:tempHistory.path))
        try checkPartialReports(work,tempHistory)
        let folder=temp.appendingPathComponent("test-library")
        let bank=folder.appendingPathComponent("bank.plist")
        let library=DetectionLibrary(folder:folder,store:nil)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try Data("fixture".utf8).write(to:bank)
        library.remove()
        precondition(!FileManager.default.fileExists(atPath:bank.path))
        try FileManager.default.createDirectory(at:bank,withIntermediateDirectories:false)
        let marker=bank.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to:marker)
        library.remove()
        precondition(!library.message.isEmpty && FileManager.default.fileExists(atPath:marker.path))
        print("PASS fingerprint removal refuses an unexpected directory")
    }

    static func checkPartialReports(_ work:DetectionWorkspace,_ file:URL) throws {
        let session=work.session
        for save in [true,false] {
            session.clear()
            work.save=save
            let id=session.roundID
            session.saved[0]="1, 2, 3"
            session.report=DetectionEngine.exampleReport(1)
            work.received(session.report!)
            precondition(session.hasUnfinishedWork && work.records.count==(save ? 1:0))
            work.delete(save ? id:nil)
            precondition(session.hasUnfinishedWork && session.roundID==id && session.count==1 && work.current?.id==id)
            precondition(work.records.isEmpty && !FileManager.default.fileExists(atPath:file.path))
            session.select(1)
            precondition(session.current==1 && session.saved[0]=="1, 2, 3")
            work.received(DetectionEngine.exampleReport(2))
            precondition(work.records.isEmpty,"A deleted summary must not return when the same round continues")
        }
        session.clear()
        work.save=true
        work.received(DetectionEngine.exampleReport(1))
        precondition(work.records.count==1)
        work.delete(nil)
        print("PASS deleting summaries preserves unfinished replies and respects deletions across rescoring")
    }

    static func verifyRetention(_ model:Model,_ temp:URL) async throws {
        let fm=FileManager.default
        let folder=temp.appendingPathComponent("isolated",isDirectory:true)
        let file=DetectionWorkspace.historyFile(nextTo:folder)
        let other=DetectionWorkspace.historyFile(nextTo:temp.appendingPathComponent("other"))
        func summary(_ age:TimeInterval)->DetectionSummary {
            .init(id:UUID(),date:Date().addingTimeInterval(-age),source:"Example",target:"Model",
                  count:3,version:"1",report:DetectionEngine.exampleReport(3))
        }
        let old=summary(31*86400),recent=summary(3600)
        let sample=try JSONEncoder().encode([old,recent])
        try sample.write(to:other)
        try fm.createSymbolicLink(at:file,withDestinationURL:other)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        let link=try fm.destinationOfSymbolicLink(atPath:file.path)
        precondition(link==other.path)
        try fm.removeItem(at:file)
        try sample.write(to:file)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        let cleaned=try JSONDecoder().decode([DetectionSummary].self,from:Data(contentsOf:file))
        let mode=try fm.attributesOfItem(atPath:file.path)[.posixPermissions] as? NSNumber
        precondition(cleaned.map(\.id)==[recent.id] && mode?.intValue==0o600)
        try JSONEncoder().encode([old]).write(to:file)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        precondition(!fm.fileExists(atPath:file.path))
        let malformed=Data("invalid".utf8)
        let changed=temp.appendingPathComponent("changed.detections.json")
        let scratch=NSPasteboard.withUniqueName()
        defer {scratch.releaseGlobally()}
        for singleDelete in [false,true] {
            try JSONEncoder().encode([recent]).write(to:changed)
            let otherWork=DetectionWorkspace(preferences:nil,ui:model.ui,board:scratch,store:changed)
            try malformed.write(to:changed,options:.atomic)
            if singleDelete {otherWork.delete(recent.id)}
            else {otherWork.received(DetectionEngine.exampleReport(1))}
            let after=try Data(contentsOf:changed)
            precondition(after==malformed && !otherWork.issue.isEmpty && otherWork.records.count==1)
        }
        try JSONEncoder().encode([recent]).write(to:changed)
        let merged=DetectionWorkspace(preferences:nil,ui:model.ui,board:scratch,store:changed)
        let extra=summary(12)
        try JSONEncoder().encode([extra,recent]).write(to:changed,options:.atomic)
        merged.delete(recent.id)
        let saved=try JSONDecoder().decode([DetectionSummary].self,from:Data(contentsOf:changed))
        precondition(saved.map(\.id)==[extra.id] && merged.records.map(\.id)==[extra.id])
        try malformed.write(to:file)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        let unchanged=try Data(contentsOf:file)
        let untouched=try Data(contentsOf:other)
        precondition(unchanged==malformed && untouched==sample && model.activeDetection==nil)
        try JSONEncoder().encode([summary(30*86400-0.3)]).write(to:file)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        let active=temp.appendingPathComponent("active.detections.json")
        try JSONEncoder().encode([summary(30*86400-0.3)]).write(to:active)
        let board=NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        let work=DetectionWorkspace(preferences:nil,ui:model.ui,board:board,store:active)
        precondition(work.records.count==1)
        try malformed.write(to:active,options:.atomic)
        try await Task.sleep(for:.milliseconds(600))
        precondition(!fm.fileExists(atPath:file.path) && model.activeDetection==nil)
        let preserved=try Data(contentsOf:active)
        precondition(work.records.isEmpty && !work.issue.isEmpty && preserved==malformed)
        let oversized=Data(repeating:32,count:8*1024*1024+1)
        try oversized.write(to:file)
        DetectionWorkspace.maintainHistory(for:model,nextTo:folder)
        let capped=DetectionWorkspace(preferences:nil,ui:model.ui,board:board,store:file)
        capped.received(DetectionEngine.exampleReport(3))
        let retained=try Data(contentsOf:file)
        precondition(capped.records.isEmpty && capped.issue.contains("8 MB") && retained==oversized)
        capped.delete(nil)
        precondition(capped.issue.isEmpty && !fm.fileExists(atPath:file.path))
        try fm.createDirectory(at:file,withIntermediateDirectories:false)
        let sentinel=file.appendingPathComponent("unrelated")
        try malformed.write(to:sentinel)
        capped.delete(nil)
        precondition(!capped.issue.isEmpty && fm.fileExists(atPath:sentinel.path))
    }
}
