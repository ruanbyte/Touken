import SwiftUI
import AppKit
import UsageCore

@main @MainActor enum BillingReview168 {
    static func main() {
        setbuf(stdout,nil)
        let interactive=ProcessInfo.processInfo.environment["TP_BILL_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }

    static func run(_ interactive:Bool) async throws {
        let suite="BillingReview-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let tool=clients.firstIndex(of:Provider.opencode.rawValue)!
        let now=Date(),stamp=Int(now.timeIntervalSince1970)
        func raw(_ provider:String?,_ nested:String?=nil,model:String="gpt-5",id:String="m1")->[String:Any] {
            var obj:[String:Any]=["sessionID":"SECRET_SESSION","id":id,"role":"assistant",
                "modelID":model,"time":["created":stamp],"tokens":["input":20000,"output":300,"cache":["read":0,"write":0]],
                "cost":0,"billing":"subscription","text":"PRIVATE_MESSAGE"]
            if let provider {obj["providerID"]=provider}
            if let nested {obj["model"]=["id":model,"providerID":nested]}
            return obj
        }
        func parse(_ items:[[String:Any]]) throws ->Event {
            let labels=DisplayNames()
            var ledger=Ledger()
            for item in items {
                let data=try JSONSerialization.data(withJSONObject:item)
                let report=try labels.collecting {try Importer.parse(data,provider:.opencode)}
                try ledger.merge(report,from:.opencode)
            }
            precondition(ledger.previewRows.count==1)
            let entry=ledger.previewRows.first!
            precondition(MeasureRow(entry,labels,archiveTime:true).billingRoute==nil)
            precondition(MeasureRow(entry,DisplayNames()).billingRoute==nil)
            return Event(row:MeasureRow(entry,labels),client:tool,day:0,minute:0)
        }
        let bedrock="us.anthropic.claude-sonnet-4-20250514-v1:0"
        let samples:[([[String:Any]],PreviewRoute?)]=[
            ([raw("amazon-bedrock")],.bedrock),([raw(nil,"google-vertex")],.vertex),
            ([raw("google-vertex-anthropic")],.vertex),([raw("openrouter")],.openrouter),
            ([raw("openai")],nil),([raw(nil,model:bedrock)],.bedrock),
            ([raw(nil,model:"fake/"+bedrock)],nil),([raw("openrouter",model:bedrock)],.openrouter),
            ([raw("openrouter","openai")],.conflict),([raw("openrouter","google-vertex")],.conflict),
            ([raw("openrouter"),raw(nil)],.conflict),([raw(nil),raw("openrouter")],.conflict),
            ([raw("openrouter"),raw("openrouter")],.openrouter)]
        for (rows,expected) in samples {
            let value=try parse(rows)
            precondition(value.row.billingRoute==expected)
        }
        try checkStream(bedrock)
        try checkCline(bedrock)
        let a=try parse([raw("openai")]),b=try parse([raw("openrouter",id:"m2")])
        let c=try parse([raw("openrouter","bedrock",id:"m3")])
        let export=ActivityExport(events:[a,b,c],net:false,name:{_ in "Sample"})
        let json=String(decoding:try export.data(.report),as:UTF8.self)
        let plain=String(decoding:try export.data(.json),as:UTF8.self)
        precondition(json.contains(#""route":"openrouter""#) && json.contains(#""billingConflict":true"#))
        precondition(!plain.contains("openrouter") && plain.contains("billingConflict"))
        for output in [json,plain] {
            precondition(!output.contains("subscription") && !output.contains("SECRET") && !output.contains("PRIVATE"))
        }
        print("PASS OpenCode endpoint, routed model, conflicting copies, unknown direct, archive, log privacy and report")

        // A second copy can retract a route without changing any token count,
        // project, model, timestamp or session. Keep pinned bytes until reload.
        do {
            let route=try parse([raw("openrouter")])
            let duplicate=try parse([raw("openrouter"),raw("openrouter")])
            let conflict=try parse([raw("openrouter"),raw(nil)])
            func snapshot(_ event:Event)->Snapshot {
                var tools=clients.map{Reading(tool:$0,files:1)}
                tools[tool].rows=[event.row]
                tools[tool].total=event.total
                return Snapshot(tools,now:now)
            }
            let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
            model.snapshot=snapshot(route)
            model.range(0)
            let span=model.periodRange
            model.jump(rows:model.snapshot.events,bounds:span.bounds,client:tool,title:"OpenCode",origin:span)
            let pinned=model.ui.report!
            precondition(!pinned.hasChanges(in:snapshot(duplicate)))
            model.snapshot=snapshot(conflict)
            precondition(pinned.hasChanges(in:model.snapshot),"Billing evidence alone must trigger the reload action")
            func exported() throws -> [String:Any] {
                let q=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:model.offset,
                                       report:model.ui.report,names:model.visibleNames)
                let rows=ExportMenu(model:model,query:q).exportRows()
                let bytes=try ActivityExport(events:rows,name:model.name).data(.report)
                return (try JSONSerialization.jsonObject(with:bytes) as! [[String:Any]])[0]
            }
            let old=try exported()
            precondition(old["route"] as? String=="openrouter" && old["billingConflict"]==nil)
            model.updateReport(pinned)
            for _ in 0..<100 where model.ui.report?.id==pinned.id {try await Task.sleep(for:.milliseconds(20))}
            let updated=try exported()
            precondition(updated["billingConflict"] as? Bool==true && updated["route"]==nil)
            precondition(!model.ui.report!.hasChanges(in:model.snapshot))
        }
        print("PASS same-ID billing correction prompts reload, pinned export keeps original route until reloaded")

        let plan=ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:now)!
        var plans=SubscriptionBook(prefs)
        precondition(plans.set(plan,for:tool))
        let cycle=plans.paymentCycle(primary:tool,window:SubscriptionWindow(plan:plan,now:now,previous:false)!)!
        let prior=plans.paymentCycle(primary:tool,window:SubscriptionWindow(plan:plan,now:now,previous:true)!)!
        let table=try LocalPricing.adding(to:nil,currency:"USD",model:"gpt-5",since:"2020-01-01",input:10,cacheRead:0,cacheWrite:0,output:0)
        prefs.set(table.data,forKey:LocalPricing.preferenceKey)
        let groups=try BillingGroup.groups([a,b,c],members:[tool],net:false,pricing:table)
        precondition(groups.count==3 && groups.allSatisfy{$0.price?.equivalent==0.2})
        let initial=BillingRules.read(prefs)!
        precondition(initial.summary(groups,cycle:cycle)=="按量计费 1 条  ·  待核对 2 条")
        var edited=initial
        for group in groups {edited[cycle,group.id] = .subscription}
        precondition(edited.summary(groups,cycle:cycle)=="套餐已含 2 条  ·  待核对 1 条")
        precondition(edited.summary(groups,cycle:prior)==initial.summary(groups,cycle:cycle))
        precondition(edited.save(prefs,replacing:initial) && BillingRules.read(prefs)==edited)
        precondition(!initial.save(prefs,replacing:initial) && initial.save(prefs,replacing:edited))
        precondition(prefs.object(forKey:SpendingBook.key)==nil && prefs.object(forKey:BillingRules.key)==nil)
        prefs.set(Data("broken".utf8),forKey:BillingRules.key)
        precondition(BillingRules.read(prefs)==nil && !edited.save(prefs,replacing:initial))
        prefs.removeObject(forKey:BillingRules.key)
        print("PASS cycle isolation, automatic billing, same-model route groups, stale write, corrupt settings and no payment")
        guard interactive else {return}
        var readings=clients.map{Reading(tool:$0)}
        readings[tool].files=1
        readings[tool].rows=[a.row,b.row,c.row]
        readings[tool].total=a.total+b.total+c.total
        let m=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil}))
        m.ui.settingsTab=PreferencePane.subscriptions.rawValue
        m.ui.reduce=true
        m.snapshot=Snapshot(readings,now:now)
        m.ui.reviewingSubscription=tool
        let rect=NSRect(x:0,y:0,width:PreferenceLayout.width,height:PreferenceLayout.height)
        let w=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        let host=NSHostingView(rootView:PreferencesView(model:m).background(Color.previewPaper))
        host.sizingOptions=[]
        w.appearance=NSAppearance(named:.aqua)
        w.contentView=host;w.setContentSize(rect.size)
        w.orderBack(nil)
        defer {w.orderOut(nil)}
        try await pause()
        try capture(w,"bill-first")
        try await press(w,x:635,y:73)
        guard let sheet=w.attachedSheet,m.settingsLocked else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(sheet,"bill-pick")
        try await press(sheet,x:462,y:116)
        try capture(sheet,"bill-chosen")
        try await press(sheet,x:566,y:388)
        func readFirst()->BillingChoice? {BillingRules.read(prefs)?[cycle,groups[0].id]}
        guard !m.settingsLocked,readFirst() == .subscription,prefs.object(forKey:SpendingBook.key)==nil else {throw CocoaError(.validationMissingMandatoryProperty)}
        w.appearance=NSAppearance(named:.darkAqua)
        m.ui.appearance=2
        try await pause()
        try capture(w,"bill-saved")
        try await press(w,x:660,y:74)
        guard let second=w.attachedSheet,m.settingsLocked else {throw CocoaError(.validationMissingMandatoryProperty)}
        try capture(second,"bill-dark")
        try await press(second,x:68,y:388)
        try await press(second,x:507,y:388)
        guard !m.settingsLocked,readFirst() == .subscription else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await press(w,x:660,y:74)
        guard let third=w.attachedSheet else {throw CocoaError(.validationMissingMandatoryProperty)}
        try await press(third,x:68,y:388)
        try await press(third,x:566,y:388)
        guard !m.settingsLocked,BillingRules.read(prefs)==initial,prefs.object(forKey:SpendingBook.key)==nil else {throw CocoaError(.validationMissingMandatoryProperty)}
        print("PASS Mac billing controls, save, dark reopen, cancel, restore automatic and unchanged payments")
    }
    static func checkStream(_ model:String) throws {
        let labels=DisplayNames()
        var bytes=Data()
        for output in [0,2] {
            var payload:[String:Any]=["id":"stream","role":"assistant","model":model,
                "usage":["input_tokens":10,"output_tokens":output,"cache_read_input_tokens":0,"cache_creation_input_tokens":0]]
            if output>0 {payload["stop_reason"]="end_turn"}
            let line:[String:Any]=["sessionId":"s","type":"assistant","message":payload,
                                   "timestamp":"2026-01-01T00:00:0\(output)Z"]
            bytes.append(try JSONSerialization.data(withJSONObject:line));bytes.append(10)
        }
        let report=try labels.collecting {try Importer.parse(bytes,provider:.claude)}
        var ledger=Ledger()
        try ledger.merge(report,from:.claude)
        precondition(ledger.previewRows.count==1)
        let row=MeasureRow(ledger.previewRows.first!,labels)
        precondition(row.total==12 && row.billingRoute == .bedrock)
        print("PASS confirmed Claude stream retains Bedrock for one 12-token record")
    }
    static func checkCline(_ model:String) throws {
        let home=Sample.fixtureRoot.appendingPathComponent("session-"+UUID().uuidString)
        let dir=home.appendingPathComponent(".cline/data/sessions/cli-42")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? FileManager.default.removeItem(at:home)}
        let meta=["session_id":"cli-42","workspace_root":"/example","model":"gpt-5","started_at":"2026-01-01T00:00:00Z"]
        try JSONSerialization.data(withJSONObject:meta).write(to:dir.appendingPathComponent("cli-42.json"))
        let entries:[[String:Any]]=[model,"/PRIVATE/"+model].enumerated().map {i,name in
            ["role":"assistant","id":"turn-\(i)","ts":1767225601000+i*1000,
             "metrics":["inputTokens":10+i,"outputTokens":3,"cacheReadTokens":0,"cacheWriteTokens":0],
             "modelInfo":["id":name]]
        }
        try JSONSerialization.data(withJSONObject:["messages":entries]).write(to:dir.appendingPathComponent("cli-42.messages.json"))
        let reading=try Reader(.cline,home:home,storage:nil).read().reading
        precondition(reading.rows.count==2 && reading.rows.first{$0.total==13}?.billingRoute == .bedrock &&
                     reading.rows.first{$0.total==14}?.billingRoute==nil)
        print("PASS Cline raw ID recognizes Bedrock but never a path suffix")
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
