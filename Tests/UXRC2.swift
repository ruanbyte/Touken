import AppKit
import UsageCore
import SwiftUI

private struct SearchFixture:View {
    let model:Model
    @FocusState private var focus:Bool
    var body:some View {
        VStack(spacing:12) {
            ActivitySearch(model:model,focus:$focus,ready:false,count:0)
            Divider()
            ActivitySearch(model:model,focus:$focus,ready:true,count:23)
        }.padding(18).frame(width:616).background(Color.previewCanvas)
    }
}

// No settings, account discovery, live files or foreground windows.
@main @MainActor enum UXRC2 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let m = Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let start = calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:11))!
        let decoder = JSONDecoder(), names = DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func row(_ id:Int,_ second:Int,_ total:Int,_ model:String="Sample",cumulative:Bool=false) throws -> MeasureRow {
            var fields:[String:Any] = ["id":"record\(id)","provider":clients[0],"scope":"synthetic","project":"private-demo",
                "session":"private-session-\(id)","date":start.timeIntervalSince1970+Double(second),
                "total":total,"cached":2,"written":0,"output":1,"model":model]
            if cumulative {fields["series"]="counter"}
            return MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),names)
        }
        func source(_ rows:[MeasureRow])->[Reading] {
            var readings = clients.map{Reading(tool:$0,files:1)}
            readings[0].rows = rows
            readings[0].total = rows.reduce(0){$0+$1.total}
            return readings
        }
        func query() throws -> PreviewQuery {
            try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:m.ui.report,names:m.visibleNames)
        }
        let rows = try source([row(1,0,10),row(2,10,20),row(3,10,30),row(4,20,40)])
        m.snapshot = Snapshot(rows,now:start)
        m.changePeriod(0,to:start)
        m.ui.page = .activity
        let before = try query()
        precondition(before.matches.count == 1 && m.snapshot.futureRowCount == 3)
        func idle(_ previous:Snapshot,_ second:TimeInterval)->Snapshot? {
            let check=SourceUpdate(epoch:0,index:0,reading:rows[0],changed:false,checked:start+second,forced:false)
            return LiveSources.nextFrame(rows,previous:previous,batch:[check])
        }
        precondition(idle(m.snapshot,9)==nil)
        let advanced=idle(m.snapshot,10)
        precondition(advanced?.futureRowCount==1,"Idle checks must release records within the same minute")
        precondition(idle(advanced!,11)==nil && idle(advanced!,9)?.futureRowCount==3)
        m.snapshot = Snapshot(rows,now:start.addingTimeInterval(9))
        precondition(QueryKey(m)==before.key)
        let period = m.periodRange
        m.jump(rows:before.matches,bounds:period.bounds,client:0,title:"今日",origin:period)
        let frozen = m.ui.report!, check = ReportCheck(m)
        precondition(!frozen.hasChanges(in:m.snapshot))
        m.snapshot = advanced!
        precondition(check != ReportCheck(m) && frozen.hasChanges(in:m.snapshot))
        m.returnFromReport()
        let eligible = try query()
        precondition(eligible.key != before.key && eligible.count.total == 60 && m.snapshot.futureRowCount == 1)
        print("PASS time boundary, two simultaneous records visible on capture without file changes, idle cache reused")

        m.jump(rows:eligible.matches,bounds:period.bounds,client:0,title:"今日",origin:period)
        let report = m.ui.report!
        let now = m.snapshot.captured
        precondition(!report.hasChanges(in:m.snapshot))
        let removed = try source([row(1,0,10),row(2,10,20)])
        precondition(report.hasChanges(in:Snapshot(removed,now:now)))
        let relabeled = try source([row(1,0,10,"Corrected"),row(2,10,20),row(3,10,30)])
        precondition(report.hasChanges(in:Snapshot(relabeled,now:now)))
        let cumulative = try source([row(1,0,10,cumulative:true),row(2,10,20),row(3,10,30)])
        precondition(cumulative[0].rows[0].cumulative && report.hasChanges(in:Snapshot(cumulative,now:now)))
        let revised = try source([row(1,0,110),row(2,10,20),row(3,10,30)])
        m.snapshot = Snapshot(revised,now:now)
        let old = try query()
        precondition(report.hasChanges(in:m.snapshot) && old.count.total == 60)
        m.updateReport(report)
        for _ in 0..<100 where m.ui.report?.id==report.id {try await Task.sleep(for:.milliseconds(20))}
        let fresh = try query()
        precondition(fresh.count.total == 160 && !m.ui.report!.hasChanges(in:m.snapshot))
        let data = try ActivityExport(events:fresh.matches,name:m.name).data(.json)
        let items = try JSONSerialization.jsonObject(with:data) as! [[String:Any]]
        precondition(items.reduce(0){$0+($1["total_tokens"] as! Int)} == 160)
        print("PASS same-ID corrections, metadata changes and retractions detected, frozen 60 → explicit refresh and export 160")
        try checkSessionEvidence(at:start)
        m.privacy = true
        precondition(m.ui.report == nil && m.search.isEmpty)
        let hidden = try ActivityExport(events:query().matches,name:m.name)
        for format in [ActivityExport.Format.csv,.json] {
            let text = String(decoding:try hidden.data(format),as:UTF8.self)
            precondition(!text.contains("private-demo") && !text.contains("private-session"))
        }
        let many = try (1...23).map{try row($0,0,10)}
        let menu = MenuDataset(snapshot:Snapshot(source(many),now:now),query:MenuQuery(capture:now,period:0,client:0,net:false,privacyEpoch:m.ui.privacyEpoch))!
        precondition(menu.sessionsCount==23 && menu.sessions.count==10 && menu.events.count==23)
        print("PASS privacy mode clears report, CSV/JSON hide project and session, menu 10 recent and all 23 activities")
        if CommandLine.arguments.count > 1 {
            m.search = "工具:Codex 模型:Sample"
            let host = NSHostingView(rootView:SearchFixture(model:m))
            host.frame = NSRect(origin:.zero,size:host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent("UXRC2-search.png"))
            print("PASS rendered native search in loading and ready states")
        }
    }

    private static func checkSessionEvidence(at now:Date) throws {
        let home=Sample.fixtureRoot.appendingPathComponent("report-"+UUID().uuidString)
        let log=home.appendingPathComponent(".claude/projects/demo/claude.jsonl")
        try FileManager.default.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:home)}
        let tool=clients.firstIndex(of:Provider.claude.rawValue)!
        let reader=Reader(.claude,home:home)
        func read(branch:Bool)throws->Snapshot {
            let usage=["input_tokens":90_000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":100]
            let message:[String:Any]=["role":"assistant","model":"claude-sonnet-4","id":"m1","usage":usage,"content":[]]
            let line:[String:Any]=["type":"assistant","sessionId":"demo","message":message,"isSidechain":branch,
                                   "timestamp":ISO8601DateFormatter().string(from:now)]
            let bytes=try JSONSerialization.data(withJSONObject:line)+Data([10])
            try bytes.write(to:log,options:.atomic)
            var sources=clients.map{Reading(tool:$0,files:1)}
            sources[tool]=try reader.read(now:now,force:true).reading
            return Snapshot(sources,now:now)
        }
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        model.snapshot=try read(branch:false)
        let period=model.periodRange
        model.jump(rows:model.snapshot.events,bounds:period.bounds,client:tool,title:"Claude Code",origin:period)
        let original=model.ui.report!
        precondition(!original.hasChanges(in:model.snapshot))
        let revised=try read(branch:true)
        precondition(original.rows.count==1 && original.rows.map(\.id)==revised.events.map(\.id))
        precondition(original.rows[0].total==revised.events[0].total && revised.events[0].row.claudeSidechain)
        let before=try SessionLedger(original.rows,net:false),after=try SessionLedger(revised.events,net:false)
        precondition(before.inputRecordCount==1 && after.inputRecordCount==0)
        precondition(original.hasChanges(in:revised),"A branch correction changes the high-input export")
        print("PASS same-total Claude sidechain correction changes high-input membership and prompts reload")
    }
}
