import AppKit
import SwiftUI
import UsageCore

// Re-read a synthetic, consented source. The opt-in AppKit probe sends
// events only to its own windows; it never moves the system pointer.
@main @MainActor enum ModelAdviceUI168 {
    static func main() {
        if CommandLine.arguments.dropFirst().first=="--study-probe" {inspectStudy()}
        let interactive=ProcessInfo.processInfo.environment["TP_ADVICE_UI"]=="1" || privateStudies
        if interactive {NSApplication.shared.setActivationPolicy(.accessory)}
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        if interactive {NSApp.run()} else {dispatchMain()}
    }
    static var privateStudies:Bool {ProcessInfo.processInfo.environment["TP_PRIVATE_STUDIES"]=="1"}

    // Only inspect the parent fixture. A separate process can see SwiftUI's
    // combined labels and help text as well as the visible currency strings.
    static func inspectStudy()->Never {
        let expected=CommandLine.arguments[2],hidden=CommandLine.arguments[3]=="private"
        func value(_ element:AXUIElement,_ key:String)->CFTypeRef? {
            var raw:CFTypeRef?
            guard AXUIElementCopyAttributeValue(element,key as CFString,&raw) == .success else {return nil}
            return raw
        }
        var text=[String]()
        func visit(_ element:AXUIElement) {
            for key in ["AXIdentifier","AXTitle","AXDescription","AXValue","AXHelp"] {
                if let label=value(element,key) as? String {text.append(label)}
            }
            for child in value(element,"AXChildren") as? [AXUIElement] ?? [] {visit(child)}
        }
        let app=AXUIElementCreateApplication(getppid())
        for window in value(app,"AXWindows") as? [AXUIElement] ?? [] {visit(window)}
        let labels=text.joined(separator:"\n")
        guard text.contains(expected) else {print("FAIL missing study control",expected);exit(1)}
        guard labels.contains("USD") != hidden else {print("FAIL study currency visibility",expected,"privacy",hidden);exit(1)}
        if hidden {
            let suppressed=["Example","50%","50 %",L("没有可用的本机价表","No prices available"),
                            L("缺少可用的模型价格","Missing model prices"),L("每轮 API 折算","Est. API cost per turn"),
                            L("折算费用分布","Estimated cost distribution")]
            guard !suppressed.contains(where:labels.contains),
                  labels.contains(L("隐藏项目名时不显示 API 费用估算。","Hiding project names also hides API cost estimates.")) else {
                print("FAIL private project, price labels or missing privacy notice",expected);exit(1)
            }
        }
        print("PASS study labels and help",expected,"privacy",hidden)
        exit(0)
    }
    static func checkStudy(_ id:String,hidden:Bool) async throws {
        let probe=Process()
        probe.executableURL=Bundle.main.executableURL
        probe.arguments=["--study-probe",id,hidden ? "private":"normal"]
        try probe.run()
        for _ in 0..<200 where probe.isRunning {try await Task.sleep(for:.milliseconds(50))}
        if probe.isRunning {probe.terminate();throw CocoaError(.validationMissingMandatoryProperty)}
        guard probe.terminationStatus==0 else {throw CocoaError(.validationMissingMandatoryProperty)}
    }
    static func verifyPrivacy(_ model:Model,readings:[Reading]) async throws {
        model.setTurnAnalysis(true)
        model.snapshot=Snapshot(readings)
        model.range(1)
        model.ui.page = .model
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:850,height:650),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        defer {window.orderOut(nil)}
        for hidden in [false,true,false] {
            model.setPrivacy(hidden)
            let query=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
            window.contentView=NSHostingView(rootView:Color.clear.frame(width:850,height:650).cohortSheet(model,query:query))
            window.orderBack(nil)
            try await pause()
            for advice in [false,true] {
                model.ui.advisingModels=advice
                model.ui.comparingTasks=true
                try await pause()
                guard window.attachedSheet != nil else {throw CocoaError(.validationMissingMandatoryProperty)}
                let target=advice ? "advice.candidate":"cohort.sampleA"
                try await checkStudy(target,hidden:hidden)
                try await Sample.activate(target)
                try await checkStudy("cohort.inspectTurn",hidden:hidden)
                model.ui.comparingTasks=false
                try await pause()
                precondition(window.attachedSheet==nil)
            }
        }
    }
    static func checkUnreported(_ model:Model,_ window:NSWindow,id:String) async throws {
        let original=model.ui.filter,consent=model.analyzesTurns
        model.selectModel(id)
        let selected=model.ui.filter
        try await pause()
        let query=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
        precondition(query.rows.map(\.model)==[id] && query.models.contains{TurnPermission.supports($0.client)})
        try await Sample.activate("advice.show")
        try await Sample.activate("advice.keepFilter")
        precondition(window.attachedSheet==nil && model.ui.filter==selected && model.analyzesTurns==consent)
        try await Sample.activate("advice.show")
        try await Sample.activate("advice.removeFilter")
        precondition(window.attachedSheet==nil && model.ui.filter==original && model.analyzesTurns==consent)
    }
    static func run(_ interactive:Bool) async throws {
        let home=Sample.fixtureRoot.appendingPathComponent("advice-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        let pricing=try Sample.adviceLog(at:home)
        let rows=try Reader(.codex,home:home).read(analyzeTurns:true).reading
        var readings=clients.map{Reading(tool:$0)}
        readings[0]=rows
        let snapshot=Snapshot(readings,now:rows.rows[0].date)
        let data=CohortAnalysis(rows:snapshot.events,net:false,pricing:pricing)
        let advice=ModelAdvice(data)
        precondition(advice.entries.map(\.status)==["trial","reliability"])
        let item=advice.entries[0]
        precondition(item.current.turns==30 && item.candidate.turns==30 && item.current.sessions==3)
        precondition(advice.samples(for:item,model:item.candidate.model).count==30)
        precondition(item.task=="fix" && abs(item.difference!-0.5)<0.00001)
        var linked=try JSONSerialization.jsonObject(with:pricing.data) as! [String:Any]
        linked["aliases"]=["gpt-5-mini":"gpt-5"]
        let conflict=try JSONSerialization.data(withJSONObject:linked)
        precondition((try? LocalPricing(data:conflict))==nil,"A redirect must not hide the candidate’s own price")
        let rates=linked["rates"] as! [[String:Any]]
        linked["rates"]=rates.filter{($0["model"] as? String) != "gpt-5-mini"}
        let oneModel=try LocalPricing(data:JSONSerialization.data(withJSONObject:linked))
        let aliases=CohortAnalysis(rows:snapshot.events,net:false,pricing:oneModel)
        precondition(aliases.models.count==2 && ModelAdvice(aliases).entries.isEmpty)
        let flagged=try ActivityExport(events:snapshot.events,net:false,incompleteClients:[1],name:{_ in "Example"}).data(.report)
        precondition(!String(decoding:flagged,as:UTF8.self).contains("coverage_incomplete"))
        let gapped=try ActivityExport(events:snapshot.events,net:false,incompleteClients:[0],name:{_ in "Example"}).data(.report)
        precondition(String(decoding:gapped,as:UTF8.self).contains("coverage_incomplete"))
        print("PASS distinct labels sharing one rate key never suggested as alternatives, export flags only affected tools")
        let missing=ModelAdvice(data,incompleteClients:[0])
        precondition(missing.entries.count==2 && missing.entries.allSatisfy{$0.status=="incomplete"})
        let grouped=snapshot.events.map {e in
            var r=e.row
            r.displayGroup=r.origin
            return Event(row:r,client:e.client,day:e.day,minute:e.minute)
        }
        let export=try ActivityExport(events:grouped,net:false,name:{_ in "Mixed"}).data(.report)
        let objects=try JSONSerialization.jsonObject(with:export) as! [[String:Any]]
        precondition(objects.count==120 && objects.allSatisfy{$0["project_ambiguous"] as? Bool==true})
        print("PASS model suggestion, drill-down samples, source-specific gap and merged project export")
        let missingRoot=home.appendingPathComponent("partial")
        _=try Sample.adviceLog(at:missingRoot,missingRead:true)
        let subset=Snapshot([try Reader(.codex,home:missingRoot).read(analyzeTurns:true).reading]).events
        for net in [false,true] {
            let analysis=CohortAnalysis(rows:subset,net:net,pricing:pricing)
            let result=ModelAdvice(analysis).entries.first{$0.task=="fix"}!
            precondition(result.status=="price" && result.candidate.turns==30 && result.candidate.priced==29)
            let pair=analysis.compare("gpt-5","gpt-5-mini",task:"fix",edits:true)!
            precondition(pair.right.turns==(net ? 29:30))
        }
        print("PASS unknown cache read stays unpriced under net and gross, net token comparison keeps its own filter")
        guard interactive else {return}
        let domain="advice-ui-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer {prefs.removePersistentDomain(forName:domain)}
        prefs.set(pricing.data,forKey:LocalPricing.preferenceKey)
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        if privateStudies {try await verifyPrivacy(model,readings:readings);return}
        // A model-only filter still leaves Codex in the model facet. Neither
        // editor selection nor Auto can be a baseline for model advice.
        let grok=Provider.grokBuild.rawValue
        let log=home.appendingPathComponent(".grok/agent-host-daemon/daemon.log")
        try FileManager.default.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        let clock=ISO8601DateFormatter()
        clock.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let lines=["grok-4.7","auto"].enumerated().map { i,name in
            let time=clock.string(from:snapshot.captured.addingTimeInterval(Double(i)))
            return #"\#(time) DEBUG Setting token details for client token ring meta={module_channel: "stable", loop: "local_loop", action: "userMessageAction", modelName: "\#(name)", usedTokens: 120, maxTokens: 256000, inputTokens: 100, outputTokens: 20, cacheReadTokens: 40, cacheWriteTokens: 0}"#
        }
        try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:log,options:.withoutOverwriting)
        model.chooseRefresh(.manual)
        let sources=LiveSources(home:home,storage:home.appendingPathComponent("history"),paused:[],interval:60)
        model.startSetup(.local,sources:sources,excludingLocal:Set(clients.dropFirst()).subtracting([grok]))
        defer {model.disconnect()}
        for _ in 0..<400 {
            if model.connected && !model.loading {break}
            try await Task.sleep(for:.milliseconds(20))
        }
        precondition(!model.analyzesTurns && model.snapshot.events.filter{$0.client==0}.count==120)
        let selection="grok-4.7"
        precondition(Set(model.snapshot.events.filter{clients[$0.client]==grok}.map(\.model))==[selection,"—"])
        let off=calendar.dateComponents([.day],from:calendar.startOfDay(for:snapshot.captured),
            to:calendar.startOfDay(for:model.snapshot.captured)).day!
        model.range(0,off)
        model.ui.page = .model
        let view=Overview(model:model).frame(width:1300,height:740)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1300,height:740),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:view)
        host.sizingOptions=[]
        window.contentView=host
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await pause()
        try await checkUnreported(model,window,id:selection)
        try await checkUnreported(model,window,id:"—")
        print("PASS unreported baselines offer to keep or remove the filter before turn consent")
        try capture(window,"advice-overview")
        try await Sample.activate("advice.show")
        guard let panel=window.attachedSheet,model.ui.advisingModels else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(panel,"advice-first")
        try await Sample.activate("advice.allowTurns")
        for _ in 0..<60 {
            if model.analyzesTurns && panel.contentView!.bounds.width>700 {break}
            try await Task.sleep(for:.milliseconds(80))
        }
        guard model.analyzesTurns,window.attachedSheet===panel,panel.contentView!.bounds.width>700 else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        for dark in [false,true] {
            panel.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            try await pause()
            try capture(panel,dark ? "advice-dark":"advice-light")
        }
        try await Sample.activate("advice.candidate")
        try capture(panel,"advice-samples")
        try await Sample.activate("cohort.inspectTurn")
        guard let detail=panel.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(detail,"advice-turn")
        if ProcessInfo.processInfo.environment["TP_FILTERED_ADVICE"]=="1" {
            panel.endSheet(detail)
            try await pause()
            model.ui.comparingTasks=false
            try await pause()
            try await checkUnreported(model,window,id:selection)
            model.selectModel("gpt-5-mini")
            let saved=model.ui.filter
            try await pause()
            let q=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,report:nil,names:model.visibleNames)
            precondition(q.rows.count>0 && Set(q.rows.map(\.model))==["gpt-5-mini"])
            precondition(Set(q.relatedModelRows.map(\.model)).count>1 && Set(q.relatedModelRows.map(\.project)).isSubset(of:Set(q.rows.map(\.project))))
            model.ui.advisingModels=true;model.ui.comparingTasks=true
            try await pause()
            guard let choice=window.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
            try capture(choice,"advice-filtered")
            try await Sample.activate("advice.includeRelated")
            try await pause()
            precondition(choice.contentView!.bounds.width>700 && model.ui.filter==saved)
            try capture(choice,"advice-related")
            model.ui.comparingTasks=false
            try await pause()
            precondition(window.attachedSheet==nil && model.ui.filter==saved)
            print("PASS same-project modal only, original model filter preserved")
            model.ui.advisingModels=true;model.ui.comparingTasks=true
            try await pause()
        }
        model.setTurnAnalysis(false)
        try await pause()
        precondition(window.attachedSheet==nil && !model.ui.comparingTasks)
        print("PASS model advice window, explicit consent, light and dark, candidate samples, turn and revocation")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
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
