import Foundation
import UsageCore
import SwiftUI

// Only the browser is substituted. Discovery, authorization, the registered
// callback, token exchange, OTLP and token revocation all run on loopback.
@main @MainActor enum TeamJourney168 {
    private struct Service:Decodable {
        let base:String,date:String,after:String,earlier:String,today:String,history:String,boundary:String,week:String
    }
    private struct Audit:Decodable {
        let discoveries:Int,logins:Int,grants:Int,uploads:Int,revoked:Int,valid:Bool
    }
    private static func check(_ value:Bool,_ step:String) throws {
        if !value {
            print("FAIL TeamJourney168",step)
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    // When requested, reopen the actual sheet against this isolated worker.
    // Closing it must not cancel the login or manufacture a delivery receipt.
    private static func capture(_ schedule:TeamSchedule,name:String) async throws {
        guard ProcessInfo.processInfo.environment["TP_TEAM_SCHEDULE_UI"]=="1" else {return}
        NSApplication.shared.setActivationPolicy(.accessory)
        let phase=schedule.phase
        let view=TeamView(tools:[],run:{_ in preconditionFailure("Unexpected activity")},stop:{},close:{},scheduler:schedule)
        let host=NSHostingView(rootView:view.background(Color.previewPaper))
        let window=NSWindow(contentRect:NSRect(origin:.zero,size:host.fittingSize),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=host
        window.orderBack(nil)
        defer {window.orderOut(nil)}
        try await Task.sleep(for:.milliseconds(550))
        host.layoutSubtreeIfNeeded()
        let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent("schedule-"+name+".png"))
        try check(schedule.phase==phase && host.bounds.width==610,"reopened schedule state")
    }

    static func main() async throws {
        setbuf(stdout,nil)
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("team journey "+UUID().uuidString)
        let support=home.appendingPathComponent("Library/Application Support")
        let logs=home.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:home)}
        for folder in [support,logs] {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }
        let base=URL(fileURLWithPath:fm.currentDirectoryPath)
        let resources=ProcessInfo.processInfo.environment["TP_TEAM_RESOURCES"].map{URL(fileURLWithPath:$0)}
            ?? base.appendingPathComponent("Helpers")
        let setup=ClaudeSetup(home:home,resources:resources.appendingPathComponent("claude"))
        guard let node=setup.runtime() else {throw CocoaError(.executableNotLoadable)}
        let service=Process(),input=Pipe(),output=Pipe()
        service.executableURL=node
        service.currentDirectoryURL=home
        service.arguments=[base.appendingPathComponent("Tests/team-service.mjs").path]
        service.environment=["HOME":home.path,"TMPDIR":home.path,"PATH":"/usr/bin:/bin"]
        service.standardInput=input
        service.standardOutput=output
        try service.run()
        defer {
            try? input.fileHandleForWriting.close()
            if service.isRunning {service.terminate()}
            service.waitUntilExit()
        }
        let config=try JSONDecoder().decode(Service.self,from:output.fileHandleForReading.availableData)
        guard let endpoint=URL(string:config.base),endpoint.scheme=="http",endpoint.host=="127.0.0.1",
              endpoint.port != nil else {throw CocoaError(.fileReadCorruptFile)}
        let url=config.base+"/team"
        let settings=URLSessionConfiguration.ephemeral
        settings.connectionProxyDictionary=[:]
        settings.timeoutIntervalForRequest=5
        settings.timeoutIntervalForResource=8
        let browser=URLSession(configuration:settings)
        defer {browser.invalidateAndCancel()}
        func verifyService(_ expected:Int,_ setups:Int,running:Bool=false) async throws {
            let (data,response)=try await browser.data(from:endpoint.appendingPathComponent("audit"))
            let audit=try JSONDecoder().decode(Audit.self,from:data)
            try check((response as? HTTPURLResponse)?.statusCode==200 && audit.valid &&
                audit.discoveries==setups && audit.logins==expected && audit.grants==expected &&
                audit.uploads==expected && audit.revoked==(expected-(running ? 1:0))*2,"service receipt")
        }

        let log=logs.appendingPathComponent("rollout-PRIVATE.jsonl")
        func write(_ extra:Bool) throws {
            func event(_ id:String,_ date:String,_ time:String)->String {
                #"{"type":"token_usage_record","timestamp":"\#(date)T\#(time)Z","payload":{"response_id":"PRIVATE-\#(id)","thread_id":"PRIVATE-session","model":"PRIVATE-model","usage":{"input_tokens":800,"cached_input_tokens":100,"cache_write_input_tokens":50,"output_tokens":200,"total_tokens":1000}}}"#
            }
            var rows=[#"{"type":"session_meta","payload":{"id":"PRIVATE-session","source":"cli","cwd":"/PRIVATE/project"}}"#]
            rows.append(event("history",config.history,"03:04:05"))
            rows.append(event("outside",config.boundary,"00:00:00"))
            if extra {rows.append(event("c",config.earlier,"03:04:05"))}
            rows.append(event("a",config.date,"03:04:05"))
            rows.append(event("b",config.date,"23:58:00"))
            rows.append(event("today",config.today,"00:00:00"))
            try Data((rows.joined(separator:"\n")+"\n").utf8).write(to:log,options:.atomic)
        }
        try write(false)
        var cancelLogin=false,opened=0
        var callback:Task<Bool,Never>?
        weak var active:TeamClient?
        let client=TeamClient(setup:setup,tools:["codex"],openURL:{ link in
            guard link.scheme==endpoint.scheme,link.host==endpoint.host,link.port==endpoint.port,
                  link.path=="/authorize",link.user==nil,link.password==nil else {return false}
            opened+=1
            if cancelLogin {return true}
            callback=Task { @MainActor in
                do {
                    let (_,response)=try await browser.data(from:link)
                    if (response as? HTTPURLResponse)?.statusCode==200 && response.url?.path=="/callback" {return true}
                } catch {}
                active?.stop()
                return false
            }
            return true
        })
        active=client
        defer {client.stop()}
        func perform(_ command:TeamCommand,_ expected:String) async throws -> TeamReply {
            let previous=opened
            var stream=client.run(command).makeAsyncIterator()
            if expected=="sent" {
                let event=await stream.next()
                try check(event?.state=="login" && event?.url==nil && opened==previous+1,"private login handoff")
            }
            guard let reply=await stream.next() else {throw CocoaError(.fileReadUnknown)}
            try check(reply.state==expected,"expected "+expected+", received "+reply.state)
            let done=await stream.next()
            try check(done==nil,"command completion")
            return reply
        }
        let source=TeamCommand.preview(.tools(["codex"]))
        _=try await perform(.status,"idle")
        let configured=try await perform(.setup(url),"status")
        try check(configured.enabled==true && configured.sent==0 && configured.destination==url+"/v1/traces","setup")
        _=try await perform(.preview(.tools(["claude"])),"error")
        let file=home.appendingPathComponent("PRIVATE-team-snapshot.json")
        let fixture=#"{"events":[{"tool":"codex","at":"\#(config.date)T08:00:00Z","total":42,"input":30,"output":12,"cacheRead":0,"cacheWrite":0}]}"#
        try Data(fixture.utf8).write(to:file)
        let inspected=await setup.inspectSnapshot(file)
        let selected=try await perform(.preview(.file(file)),"preview")
        try check(inspected==SnapshotDetails(first:config.date,last:config.date,tools:["codex"]) &&
                  selected.localSources==inspected?.tools && selected.days?.first?.date==config.date &&
                  selected.days?.first?.numbers["ai.total_tokens"]==42 && opened==0,
                  "snapshot selection agrees with team preview before sign-in")
        let preview=try await perform(source,"preview")
        let numbers=["ai.total_tokens":2000,"ai.input_tokens":1300,"ai.output_tokens":400,
            "ai.cache_read_tokens":200,"ai.cache_write_tokens":100,"ai.unclassified_tokens":0,
            "ai.record_count":2,"ai.call_count":2]
        try check(preview.localSources==["codex"] && preview.days?.count==1 && preview.days?.first?.date==config.date &&
            preview.days?.first?.numbers==numbers && preview.expires != nil && opened==0,"completed UTC day")
        try await verifyService(0,1)
        guard let approval=preview.confirm else {throw CocoaError(.fileReadUnknown)}
        print("PASS idle, local service discovery and Codex preview, no login or upload before confirmation")
        let sent=try await perform(.push(approval),"sent")
        let responded=await callback?.value
        try check(responded==true && sent.sent==1 && sent.revocation=="accepted" && sent.uncertain==[] &&
            sent.lastSync != nil && sent.result=="delivered","receipt and revocation")
        try await verifyService(1,1)
        print("PASS PKCE callback, exact 2,000 Token daily aggregate, no private fields, both credentials revoked")
        _=try await perform(.push(approval),"error")
        let duplicate=try await perform(source,"preview")
        try check(duplicate.confirm==nil && duplicate.days?.isEmpty==true && opened==1,"duplicate suppressed")
        let disabled=try await perform(.logout,"status")
        try check(disabled.enabled==false && disabled.sent==1,"logout preserves receipt")
        let restored=try await perform(.setup(url),"status")
        let unchanged=try await perform(source,"preview")
        try check(restored.sent==1 && unchanged.confirm==nil && unchanged.days?.isEmpty==true,"re-enable preserves receipt")
        let ledger=try Data(contentsOf:support.appendingPathComponent("Token Preview Team/team.sqlite"))
        for secret in ["sample-access","sample-refresh","sample-grant","PRIVATE-session","PRIVATE-project","PRIVATE-model"] {
            try check(ledger.range(of:Data(secret.utf8))==nil,"no private fields in ledger")
        }
        print("PASS single-use confirmation, duplicate suppression, logout and re-enable retain one receipt")

        try write(true)
        cancelLogin=true
        let fresh=try await perform(source,"preview")
        guard let code=fresh.confirm,fresh.days?.count==1,fresh.days?.first?.date==config.earlier else {
            throw CocoaError(.fileReadUnknown)
        }
        var pending=client.run(.push(code)).makeAsyncIterator()
        let login=await pending.next()
        try check(login?.state=="login" && opened==2,"second login")
        client.stop()
        let end=await pending.next()
        try check(end==nil,"cancel ends stream")
        let final=try await perform(.logout,"status")
        try check(final.enabled==false && final.sent==1 && final.uncertain==[],"cancel leaves prior receipt")
        try await verifyService(1,2)
        print("PASS cancel during login, no second token exchange or upload")

        cancelLogin=false
        _=try await perform(.setup(url),"status")
        let tools=PairSource.tools(["codex"])
        let history=TeamCommand.plan(tools,.history(from:config.history,until:config.boundary,resend:false))
        func plan(_ command:TeamCommand,_ date:String,_ count:Int) async throws -> String {
            let ready=try await perform(command,"preview")
            try check(ready.days?.count==1 && ready.days?.first?.date==date &&
                ready.days?.first?.numbers==numbers.mapValues{$0/2*count},"one exact day in preview")
            guard let code=ready.confirm else {throw CocoaError(.fileReadUnknown)}
            return code
        }
        let manual=try await plan(history,config.history,1)
        _=try await perform(.schedule(manual),"error")
        try await verifyService(1,3)
        let backfill=try await perform(history,"preview")
        guard let fill=backfill.confirm else {throw CocoaError(.fileReadUnknown)}
        try check(backfill.from==config.history && backfill.until==config.boundary && backfill.resend != true &&
            backfill.days?.count==1 && backfill.days?.first?.date==config.history,"half-open history range")
        let filled=try await perform(.push(fill),"sent")
        try check(filled.sent==2 && filled.revocation=="accepted","one older day delivered")
        let filledAgain=try await perform(history,"preview")
        try check(filledAgain.confirm==nil && filledAgain.days?.isEmpty==true,"backfill not offered twice")
        let unsent=TeamCommand.plan(tools,.history(from:config.boundary,until:config.week,resend:true))
        let excluded=try await perform(unsent,"preview")
        try check(excluded.confirm==nil && excluded.days?.isEmpty==true,"unsent day excluded from replay")
        let replay=try await perform(.plan(tools,.history(from:config.date,until:config.after,resend:true)),"preview")
        guard let repeatCode=replay.confirm else {throw CocoaError(.fileReadUnknown)}
        try check(replay.resend==true && replay.from==config.date && replay.until==config.after &&
            replay.days?.count==1 && replay.days?.first?.date==config.date &&
            replay.days?.first?.numbers==numbers,"replay one confirmed day")
        let repeated=try await perform(.push(repeatCode),"sent")
        try check(repeated.sent==2 && repeated.uncertain==[],"replay preserves distinct sent count")
        try await verifyService(3,3)
        print("PASS exact UTC history boundaries, replay preserves original device, trace, day and aggregate")

        let automatic=try await plan(.plan(tools,.automatic(1440)),config.earlier,1)
        _=try await perform(.push(automatic),"error")
        try await verifyService(3,3)
        let hourly=try await perform(.plan(tools,.automatic(60)),"preview")
        guard let ticket=hourly.confirm else {throw CocoaError(.fileReadUnknown)}
        try check(hourly.from==config.week && hourly.until==config.today && hourly.every==60 &&
            hourly.days?.count==1 && hourly.days?.first?.date==config.earlier,"recent unsent UTC day only")
        let suite="TeamJourney-"+UUID().uuidString,prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let model=Model(preferences:prefs,accounts:AccountCenter(nil,detect:{_ in nil},fetch:{_,_ in fatalError()}))
        model.paused=[]
        let cache=home.appendingPathComponent("local-cache")
        let seed=try Reader(.codex,home:home,storage:cache).read()
        try check(seed.reading.events>0,"backup contains mock Codex usage")
        let other=home.appendingPathComponent(".claude/projects/test/claude.jsonl")
        try fm.createDirectory(at:other.deletingLastPathComponent(),withIntermediateDirectories:true)
        let line = #"{"type":"assistant","sessionId":"sample","uuid":"test","cwd":"/test","timestamp":"2025-03-02T00:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"sample"}],"model":"claude-sonnet-4-5","id":"test","usage":{"input_tokens":8,"cache_read_input_tokens":4,"cache_creation_input_tokens":1,"output_tokens":5}}}"#
        try Data((line+"\n").utf8).write(to:other)
        let secondary=try Reader(.claude,home:home,storage:cache).read()
        try check(secondary.reading.events==1,"other sync source seeded")
        model.chooseRefresh(.manual)
        model.connect(using:LiveSources(home:home,storage:cache,paused:[]))
        defer {model.disconnect()}
        for _ in 0..<200 where model.loading {try await Task.sleep(for:.milliseconds(20))}
        try check(model.connected && !model.loading,"isolated manual sources ready")
        try check(model.pairTools.contains("codex") && model.pairTools.contains("claude"),"both tools initially eligible")
        let schedule=model.teamSchedule
        defer {schedule.stop()}
        schedule.start(client:client,confirm:ticket,model:model)
        try check(schedule.phase == .preparing && schedule.active && schedule.lastDelivery==nil,
                  "a worker alone is not a running schedule or a receipt")
        try check(model.exitProtection == .authorization && model.shouldDelayUpdate,"delay restart while preparing")
        for _ in 0..<150 {
            if schedule.latest?.state=="scheduled" || schedule.latest?.state=="error" {break}
            try await Task.sleep(for:.milliseconds(50))
        }
        guard schedule.active,let running=schedule.latest,running.state=="scheduled",let next=running.nextCheck,
              let date=try? Date(next,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:next.contains("."))) else {
            print("FAIL TeamJourney168 scheduled event",schedule.latest?.state ?? "missing")
            throw CocoaError(.fileReadUnknown)
        }
        try check(schedule.phase == .enabled && schedule.lastDelivery != nil &&
            running.sent==3 && running.mode=="schedule" && running.uncertain==[] &&
            (3500...3620).contains(date.timeIntervalSinceNow),"scheduled first receipt and next check")
        try check(model.exitProtection == nil && !model.shouldDelayUpdate,"active schedule alone does not block updates forever")
        // Closing the original sheet must not stop a schedule now owned by the model.
        client.stop()
        try await verifyService(4,3,running:true)
        try await capture(schedule,name:"enabled")
        try check(schedule.active,"schedule survives sheet closure")
        let backup=home.appendingPathComponent("test.touken")
        _=try await model.withHistoryPaused {
            Thread.sleep(forTimeInterval:0.35)
            return try HistoryBackup163.save(base:cache,to:backup)
        }
        try check(schedule.active && !schedule.stopping && fm.fileExists(atPath:backup.path),"delayed backup preserves a running schedule")
        print("PASS delayed local backup with live schedule")
        schedule.stop()
        try check(schedule.phase == .stopping && schedule.active,"stopping until the worker exits")
        var stopped:TeamReply?
        for _ in 0..<24 {
            try await Task.sleep(for:.milliseconds(100))
            let state=try await perform(.status,"status")
            if state.mode==nil && state.revocation=="accepted" {stopped=state;break}
        }
        try check(stopped?.enabled==true && stopped?.sent==3 && stopped?.uncertain==[] && !schedule.active,
                  "stopped schedule retained three receipts and revoked credentials")
        let recent=try await perform(source,"preview")
        try check(recent.confirm==nil && recent.days?.isEmpty==true,"no duplicate scheduled upload")
        // Authorize an empty first window, then leave the browser waiting.
        // The settings sheet is gone. Only the live model can revoke access.
        cancelLogin=true
        let empty=try await perform(.plan(tools,.automatic(1440)),"preview")
        guard let emptyTicket=empty.confirm,empty.days?.isEmpty==true else {throw CocoaError(.fileReadUnknown)}
        schedule.start(client:client,confirm:emptyTicket,model:model)
        for _ in 0..<100 {
            if schedule.latest?.state=="login" {break}
            try await Task.sleep(for:.milliseconds(40))
        }
        try check(schedule.active && schedule.latest?.state=="login" && schedule.phase == .login &&
            schedule.lastDelivery==nil && schedule.phase.title.contains("登录") &&
            schedule.phase.closeLabel.contains("继续等待登录"),"login does not imply an enabled schedule or a receipt")
        client.stop()
        try check(schedule.phase == .login && schedule.destination==configured.destination && schedule.deliveryText=="—",
                  "closing settings during login preserves the approved destination without claiming a receipt")
        try check(model.ui.teamClient == nil && model.exitProtection == .authorization && model.shouldDelayUpdate,
                  "closing settings does not release the sign-in protection")
        try await capture(schedule,name:"waiting")
        let codexWarning=model.exclusionImpact(for:clients[0]) ?? ""
        try check(schedule.toolNames==[clients[0]] && schedule.pauseWarning(clients[0]) != nil
            && schedule.pauseWarning(clients[1])==nil,"pause impact matches only scheduled sources")
        let otherWarning=model.exclusionImpact(for:clients[1]) ?? ""
        try check(codexWarning.contains(clients[0]) && codexWarning.contains("重新开启")
            && model.exclusionImpact(for:nil)?.contains("定时同步")==true,"warn before excluding a scheduled source")
        try check(otherWarning.contains(clients[1]) && !otherWarning.contains("定时同步"),"other tool only affects its own eligibility")
        model.rules.exclusions=[LocalRules.Exclusion(tool:clients[1],start:Date.distantPast,end:Date())]
        try await Task.sleep(for:.milliseconds(120))
        try check(model.exclusionImpact(for:clients[1])==nil && schedule.active && !schedule.stopping,"unrelated exclusion preserves schedule")
        model.rules.exclusions=[]
        await model.changeSource(clients[1],resume:false,keepHistory:true)
        try check(model.paused.contains(clients[1]),"unrelated source paused")
        try check(model.rules.skipSyncWarning([clients[1]])?.contains(clients[1])==true
            && !model.rules.canSkipPause(clients[1],at:.distantPast) && model.rules.canSkipPause(clients[1],at:.distantFuture),
            "skipped gap explains the sync impact and handles clock changes")
        try await Task.sleep(for:.milliseconds(120))
        try check(schedule.active && !schedule.stopping,"an unrelated pause must not stop this schedule")
        model.rules.exclusions=[LocalRules.Exclusion(tool:clients[0],start:Date.distantPast,end:Date())]
        for _ in 0..<100 {
            if !schedule.active {break}
            try await Task.sleep(for:.milliseconds(40))
        }
        try check(!schedule.active && schedule.message?.contains("读取范围")==true,
                  "exclusion of a selected tool cancels login without an open sheet")
        try check(model.exclusionImpact(for:clients[0])==nil,"already excluded tool is not newly affected")
        model.rules=LocalRules()
        model.paused=[]
        let revoked=try await perform(.status,"status")
        try check(revoked.mode==nil && revoked.sent==3 && revoked.uncertain==[] && !schedule.active,"exclusion stops, never resumes")
        try await verifyService(4,3)
        print("PASS daily schedule starts empty, unrelated pause ignored, selected exclusion stops without auto-resume")
        let pendingAgain=try await perform(.plan(tools,.automatic(1440)),"preview")
        guard let pendingTicket=pendingAgain.confirm else {throw CocoaError(.fileReadUnknown)}
        schedule.start(client:client,confirm:pendingTicket,model:model)
        for _ in 0..<100 where schedule.phase != .login {try await Task.sleep(for:.milliseconds(40))}
        try check(schedule.phase == .login,"reopened schedule waiting for login")
        schedule.stop()
        try check(schedule.phase == .stopping,"explicit stop during login")
        try check(model.shouldDelayUpdate && model.exitProtection == .authorization,"delay restart until sign-out finishes")
        for _ in 0..<100 where schedule.active {try await Task.sleep(for:.milliseconds(40))}
        try check(schedule.phase == .idle && !schedule.active && schedule.lastDelivery==nil,"sign-in cancelled")
        try check(model.exitProtection == nil && !model.shouldDelayUpdate,"allow restart after sign-in ends")
        try await verifyService(4,3)
        print("PASS preparing, pending sign-in after close, successful schedule and receipt, explicit cancellation during login")
        let pendingDay=TeamCommand.plan(tools,.history(from:config.boundary,until:config.week,resend:false))
        _=try await plan(pendingDay,config.boundary,1)
        let signedOut=try await perform(.logout,"status")
        try check(signedOut.enabled==false && signedOut.sent==3 && signedOut.mode==nil,"logout after stop")
        try await verifyService(4,3)
        print("PASS confirmation modes isolated, hourly first upload, explicit stop, both tokens revoked, unsent boundary retained")
    }
}
