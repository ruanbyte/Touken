import AppKit
import SwiftUI
import UsageCore

@main @MainActor enum EditorExport168 {
    static func main() {
        let interactive=ProcessInfo.processInfo.environment["TP_EDITOR_UI"]=="1"
        NSApplication.shared.setActivationPolicy(interactive ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {try await run(interactive);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func run(_ interactive:Bool) async throws {
        let suite="EditorExport-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        let now=calendar.date(from:DateComponents(year:2026,month:3,day:16,hour:14,minute:30))!
        let labels=DisplayNames(), decoder=JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var sources=clients.map{Reading(tool:$0,files:1)}
        func add(_ key:String,_ total:Int,_ age:Int,tool:Int=0,group:Bool=false) throws {
            let fields:[String:Any]=["id":"PRIVATE-\(age)","scope":"PRIVATE","session":"PRIVATE-session",
                "provider":clients[tool],"model":"gpt-5","project":key,"total":total,"output":0,"written":0,
                "cached":0,"date":now.addingTimeInterval(-Double(age*60)).timeIntervalSince1970]
            var row=MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),labels)
            if group {row.displayGroup=Origin(key:"group-private",name:"Group")}
            sources[tool].rows.append(row)
            sources[tool].total+=total
        }
        let first="PRIVATE-first",second="PRIVATE-second",third="PRIVATE-other"
        try add(first,100,1)
        try add(second,200,2)
        try add(first,300,3,tool:1)
        try add(third,400,4)
        try add("—",500,5)
        try add("PRIVATE-group-a",600,6,group:true)
        try add("PRIVATE-group-b",700,7,group:true)
        try add(first,800,8)
        var snapshot=Snapshot(sources,now:now)
        snapshot.names[first]="Atlas"
        snapshot.names[second]="Atlas"
        snapshot.names[third]="Orchard"
        model.snapshot=snapshot
        model.privacy=false
        // Deliberately use a non-chronological filter, excluding another row
        // of the same project. The picker must not widen this to the ledger.
        let filtered=Array(snapshot.events.filter{$0.total != 800}.reversed())
        let index=try EditorProjectIndex(events:filtered,names:model.visibleNames)
        precondition(index.items.count==3 && index.skipped==3)
        precondition(index.matching(" atlas ").count==2 && index.matching("PRIVATE").isEmpty)
        precondition(index.items[0].title != index.items[1].title)
        precondition(index.rows(0).map(\.total)==[300,100] && index.rows(1).map(\.total)==[200])
        precondition(index.rows(-1).isEmpty && index.rows(3).isEmpty)
        precondition(Set(index.rows(0).map(\.client))==[0,1])
        var bad=model.visibleNames
        bad[first]="/PRIVATE/work/Atlas"
        bad[second]="C:\\PRIVATE\\Atlas"
        let safe=try EditorProjectIndex(events:filtered,names:bad)
        precondition(safe.items.map(\.title)==["Orchard"] && safe.skipped==6)
        let empty=try EditorProjectIndex(events:[],names:[:])
        precondition(empty.items.isEmpty && empty.rows(0).isEmpty)
        print("PASS distinct same-name folders, separate tools, preserved order, group, unknown and path exclusions")

        func verify(_ rows:[Event],hidden:Bool) throws {
            precondition(rows.map(\.total)==[300,100])
            let data=try ActivityExport(events:rows,name:model.name).data(.report)
            let text=String(decoding:data,as:UTF8.self)
            let decoded=try JSONSerialization.jsonObject(with:data) as! [[String:Any]]
            precondition(decoded.count==2 && decoded.allSatisfy{($0["project"] as? String)==model.name(first)})
            precondition(decoded.allSatisfy{$0["session_alias"] != nil && $0["project_ambiguous"]==nil})
            precondition(!text.contains("PRIVATE") && !text.contains("Orchard") && !text.contains("Group"))
            precondition(text.contains("Atlas") != hidden)
        }
        try verify(index.rows(0),hidden:false)
        model.privacy=true
        let privateIndex=try EditorProjectIndex(events:filtered,names:model.visibleNames)
        precondition(!index.unchanged(0,model:model) && privateIndex.unchanged(0,model:model))
        precondition(privateIndex.items.count==3 && privateIndex.items.allSatisfy{$0.name.hasPrefix(L("项目 ","Project "))})
        precondition(privateIndex.matching("Atlas").isEmpty && privateIndex.matching("PRIVATE").isEmpty)
        precondition(privateIndex.matching(model.name(first)).count==1)
        try verify(privateIndex.rows(0),hidden:true)
        print("PASS visible-name search, privacy alias and existing report JSON without paths or private sessions")
        try manualHistoryExport(snapshot,prefs)
        guard interactive else {return}
        for hidden in [false,true] {
            model.privacy=hidden
            var selected=[Event](),cancelled=false
            let window=NSWindow(contentRect:CGRect(x:0,y:0,width:510,height:466),styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            window.appearance=NSAppearance(named:hidden ? .darkAqua:.aqua)
            defer {window.orderOut(nil)}
            let view=EditorExportPicker(model:model,events:filtered,cancel:{cancelled=true},choose:{selected=$0})
            let content=NSHostingView(rootView:view.background(Color.previewPaper))
            window.contentView=content
            window.orderBack(nil)
            try await pause()
            window.setContentSize(content.fittingSize)
            try await pause()
            try await click(window,x:136,y:156)
            try capture(window,hidden ? "editor-private":"editor-projects")
            try await click(window,x:447,y:content.bounds.height-38)
            guard !cancelled,!selected.isEmpty else {
                print("Selection failed",content.bounds)
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            try verify(selected,hidden:hidden)
        }
        print("PASS actual picker selects and confirms only the intended project in light and private dark appearance")
    }
    static func manualHistoryExport(_ saved:Snapshot,_ prefs:UserDefaults) throws {
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        model.chooseRefresh(.manual)
        model.snapshot=saved
        model.ui.page = .activity
        model.range(0)
        // Both ledgers are readable. Only Claude was written after the last
        // successful check, as when a read was cancelled before publication.
        let now=saved.captured
        model.sync.record(Array(saved.readings.prefix(2)),at:now.addingTimeInterval(-15))
        for i in [0,1] {
            var reading=saved.readings[i]
            reading.restoredWrite=now.addingTimeInterval(i==0 ? -20:-5)
            model.sync.reconcileSaved(reading)
        }
        precondition(model.sync.unverified==[clients[1]] && model.readFailure==nil)
        precondition(model.menuGap(1,in:model.usageBounds,at:now) && !model.menuGap(0,in:model.usageBounds,at:now))
        func check(_ client:Int?,gaps:Set<Int>) throws -> String {
            model.ui.filter.client=client
            let q=try PreviewQuery(key:QueryKey(model),snapshot:model.snapshot,offset:0,report:nil,names:model.visibleNames)
            let menu=ExportMenu(model:model,query:q)
            let (panel,report)=menu.preparedExport(.report)
            let rows=try JSONSerialization.jsonObject(with:report.data(.report)) as! [[String:Any]]
            let expected=Set(gaps.map{clients[$0]})
            let actual=menu.coverageGaps(for:q.matches)
            precondition(actual==gaps,"Export gaps \(actual), expected \(gaps) for manual history")
            precondition(Set(rows.compactMap{$0["tool"] as? String})==Set(client.map{[clients[$0]]} ?? Array(clients.prefix(2))))
            for row in rows {
                if expected.contains(row["tool"] as! String) {precondition(row["coverage_incomplete"] as? Bool == true)}
                else {precondition(row["coverage_incomplete"]==nil)}
            }
            return panel.message
        }
        let mixed=try check(nil,gaps:[1])
        let notice=model.exportCoverageExplanation([1]).trimmingCharacters(in:.whitespacesAndNewlines)
        precondition(notice.contains(L("核实","verified")) && mixed.contains(notice))
        precondition(![L("归档","archive"),L("授权","authorization"),L("权限","permission"),
                       L("无法读取","can’t read")].contains{mixed.localizedCaseInsensitiveContains($0)})
        let healthy=try check(0,gaps:[])
        precondition(!healthy.contains(notice))
        model.snapshot.readings[0].issues=["invalid"]
        model.snapshot.readings[0].skipped=1
        model.snapshot.readings[0].archiveWarnings=now.addingTimeInterval(-60)...now
        let both=try check(nil,gaps:[0,1])
        precondition(both.contains(notice) && both.contains(L("归档待核实","archives are unverified")))
        model.snapshot=saved
        model.sync.record([saved.readings[1]],at:now)
        let confirmed=try check(nil,gaps:[])
        precondition(model.sync.unverified.isEmpty && !confirmed.contains(notice))
        print("PASS manual export marks only unverified history, preserves archive warnings and clears after a successful read")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(490))}
    static func click(_ window:NSWindow,x:CGFloat,y:CGFloat) async throws {
        let point=NSPoint(x:x,y:window.contentView!.bounds.height-y)
        func event(_ type:NSEvent.EventType)->NSEvent {
            NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        // NSTableView can run a tracking loop during mouseDown. Queue the
        // release in this fixture process, never in the system event stream.
        NSApp.postEvent(event(.leftMouseUp),atStart:true)
        window.sendEvent(event(.leftMouseDown))
        try await pause()
    }
    static func capture(_ window:NSWindow,_ name:String) throws {
        let path=Sample.out.appendingPathComponent(name+".png")
        if ProcessInfo.processInfo.environment["TP_COMPOSITE"]=="1",CGPreflightScreenCaptureAccess(),window.windowNumber>0 {
            let shot=Process()
            shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments=["-x","-o","-l",String(window.windowNumber),path.path]
            try shot.run();shot.waitUntilExit()
            guard shot.terminationStatus==0 else {throw CocoaError(.fileReadUnknown)}
            return
        }
        let view=window.contentView!
        let image=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:path)
    }
}
