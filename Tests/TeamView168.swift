import AppKit
import SwiftUI

@main @MainActor enum TeamView168 {
    static let service="https://metrics.example.org"
    static let tools=["codex","claude","grok","gemini","antigravity","opencode","copilot","cline","kilo"]
    static let token="0123456789abcdef"
    static func main() {
        let ui=ProcessInfo.processInfo.environment["TP_TEAM_UI"]=="1"
        NSApplication.shared.setActivationPolicy(ui ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {try await run(ui);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func run(_ ui:Bool) async throws {
        let now=Date(),expiry=now.addingTimeInterval(600).ISO8601Format()
        func key(_ offset:Int)->String {TeamReview.key(TeamReview.offset(now,offset))}
        let recipient=service+"/v1/traces",issuer="https://accounts.example.org"
        let status=TeamReply(state:"status",url:service,enabled:true,destination:recipient,issuer:issuer,sent:2)
        let pending=TeamReply(state:"status",enabled:true,sent:0,uncertain:[key(-1)])
        var interrupted=pending
        interrupted.mode="push"
        for item in [pending,interrupted] {
            let receipt=TeamReceipt(item)
            precondition(receipt.dates==[key(-1)] && receipt.canResolve==(item.mode==nil))
            precondition(receipt.title==L("暂无已确认送达的用量","No deliveries confirmed yet"))
        }
        precondition(TeamReceipt(status).dates.isEmpty && TeamReceipt(status).title != TeamReceipt(pending).title)
        let reviewed=PairSource.tools(["codex"])
        let candidates=["codex","claude"]
        precondition(SyncToolScope(candidates,current:["codex"]).allows(reviewed))
        precondition(!SyncToolScope(candidates,current:["claude"]).allows(reviewed))
        precondition(!SyncToolScope(candidates,current:[]).allows(reviewed))
        print("PASS pending receipts remain visible after interruption and only reviewed tool loss interrupts delivery")
        var complete=TeamReply(state:"preview",destination:recipient,issuer:issuer)
        complete.authorization="https://login.example.org/authorize"
        complete.days=[
            TeamDay(date:key(-2),numbers:["ai.total_tokens":1324600,"ai.input_tokens":324000,
                "ai.output_tokens":85000,"ai.cache_read_tokens":865600,"ai.cache_write_tokens":50000,
                "ai.unclassified_tokens":0,"ai.record_count":713,"ai.call_count":700]),
            TeamDay(date:key(-1),numbers:["ai.total_tokens":25600,"ai.record_count":18])
        ]
        complete.localSources=tools
        complete.incomplete=false
        complete.confirm=token
        complete.expires=expiry
        complete.from=key(-7)
        complete.until=key(0)
        complete.resend=false
        precondition(TeamReview.fields.count==8 && TeamReview.blocked(complete,at:.now)==nil)
        precondition(TeamReview.blocked(complete,at:.now.addingTimeInterval(601)) != nil)
        precondition(TeamReview.validURL(service+"/team"))
        let endpoint="https://accounts.example.org/authorize"
        let query="?response_type=code&code_challenge_method=S256"
        precondition(TeamClient.loginURL(endpoint+query,endpoint:endpoint) != nil)
        for unsafe in [endpoint,endpoint+"?response_type=code",endpoint+"/other"+query,service+query,"file:///tmp"+query] {
            precondition(TeamClient.loginURL(unsafe,endpoint:endpoint)==nil)
        }
        for value in ["http://metrics.example.org","https://name@localhost","https://example.org?key=value",
                      "https://example.org/#item","https://example.org path","file:///PRIVATE"] {
            precondition(!TeamReview.validURL(value))
        }
        var incomplete=complete
        incomplete.incomplete=true
        incomplete.incompleteTools=["codex"]
        precondition(TeamReview.blocked(incomplete,at:.now)?.contains("Codex")==true)
        var empty=complete
        empty.days=[]
        var unknown=complete
        unknown.days=[TeamDay(date:key(-1),numbers:["ai.total_tokens":42,"ai.record_count":1,"unknown":42])]
        var duplicate=complete
        duplicate.days! += complete.days!
        var invalid=complete
        invalid.authorization="https://login.example.org?query=1"
        var missing=complete
        missing.confirm=nil
        for example in [incomplete,empty,unknown,duplicate,invalid,missing] {
            precondition(TeamReview.blocked(example,at:.now) != nil)
        }
        var automatic=empty
        automatic.every=60
        precondition(TeamReview.blocked(automatic,at:now,period:.automatic(60))==nil)
        precondition(TeamReview.blocked(automatic,at:now,period:.automatic(1440)) != nil)
        precondition(TeamReview.blocked(automatic,at:now) != nil)
        precondition(TeamReview.expiration(automatic,at:now.addingTimeInterval(601)) != nil)
        var daily=automatic
        daily.every=1440
        precondition(TeamReview.blocked(daily,at:now,period:.automatic(1440))==nil)
        daily.days=unknown.days
        precondition(TeamReview.blocked(daily,at:now,period:.automatic(1440)) != nil)
        var replay=complete
        replay.resend=true
        let resend=TeamPeriod.history(from:key(-7),until:key(0),resend:true)
        precondition(TeamReview.blocked(replay,at:now,period:resend)==nil)
        precondition(TeamReview.blocked(replay,at:now) != nil)
        precondition(TeamReview.blocked(complete,at:now,period:resend) != nil)
        precondition(TeamReview.expiration(replay,at:now.addingTimeInterval(601)) != nil)
        var historical=complete
        historical.from=key(-180)
        historical.days=(-180..<0).map{TeamDay(date:key($0),numbers:["ai.total_tokens":123,"ai.record_count":1])}
        let span=TeamPeriod.history(from:key(-180),until:key(0),resend:false)
        precondition(TeamReview.blocked(historical,at:now,period:span)==nil)
        precondition(TeamReview.blocked(historical,at:now) != nil)
        historical.days=[TeamDay(date:key(0),numbers:["ai.total_tokens":123,"ai.record_count":1])]
        precondition(TeamReview.blocked(historical,at:now,period:span) != nil)
        historical.days=unknown.days
        precondition(TeamReview.blocked(historical,at:now,period:span) != nil)
        historical.from=key(-181)
        historical.days=complete.days
        precondition(TeamReview.blocked(historical,at:now,period:.history(from:key(-181),until:key(0),resend:false)) != nil)
        print("PASS zero-day schedules, UTC 180-day inclusive/exclusive boundaries, mode binding and unknown fields")
        print("PASS eight daily numbers, omissions, identity endpoints, expiry, incomplete sources and no empty or duplicate approval")
        guard ui else {return}
        for scenario in ["recent","incomplete","automatic","resend"] {
            let dark=scenario=="incomplete" || scenario=="resend"
            let channel=AsyncStream<TeamReply>.makeStream()
            var commands=[String](),stops=0,closes=0
            let view=TeamView(tools:tools,run:{command in
                let reply:TeamReply
                switch command {
                case .status:commands.append("status");reply=status
                case .preview(.tools(let ids)):
                    precondition(ids==tools)
                    commands.append("preview")
                    reply=scenario=="incomplete" ? incomplete:complete
                case .plan(.tools(let ids),let period):
                    precondition(ids==tools)
                    commands.append("plan")
                    if scenario=="automatic" {
                        precondition(period == .automatic(60))
                        reply=automatic
                    } else {
                        precondition(scenario=="resend" && period==resend)
                        reply=replay
                    }
                case .push(let code):
                    precondition(code==token && (scenario=="recent" || scenario=="resend"))
                    precondition(commands==["status",scenario=="recent" ? "preview":"plan"])
                    commands.append("push")
                    channel.continuation.yield(TeamReply(state:"login"))
                    return channel.stream
                default:preconditionFailure("Unexpected team command")
                }
                return AsyncStream {continuation in continuation.yield(reply);continuation.finish()}
            },stop:{stops+=1},close:{closes+=1},startSchedule:{code in
                precondition(code==token && scenario=="automatic" && commands==["status","plan"])
                commands.append("schedule")
            })
            let window=NSWindow(contentRect:CGRect(x:0,y:0,width:610,height:490),styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            defer {window.orderOut(nil);channel.continuation.finish()}
            let content=NSHostingView(rootView:view.background(Color.previewPaper))
            window.contentView=content
            window.orderBack(nil)
            try await pause()
            window.setContentSize(content.fittingSize)
            try await pause()
            precondition(commands==["status"])
            if scenario=="recent" {try capture(window,"team-home")}
            try await Sample.clickAction(window,"team.sources")
            window.setContentSize(content.fittingSize)
            try await pause()
            try await Sample.clickAction(window,"team.preview")
            precondition(commands==["status"])
            try await Sample.clickAction(window,"team.all")
            if scenario=="recent" {try capture(window,"team-source")}
            if scenario=="automatic" {try await Sample.clickAction(window,"team.period")}
            if scenario=="resend" {
                try await Sample.clickAction(window,"team.period",fraction:0.835)
                window.setContentSize(content.fittingSize)
                try await pause()
                try await Sample.clickAction(window,"team.historyMode",fraction:0.75)
                try capture(window,"team-history")
            }
            let expected=["status",scenario=="automatic" || scenario=="resend" ? "plan":"preview"]
            try await Sample.clickAction(window,"team.preview")
            guard commands==expected else {
                print("Failed to select tools",content.bounds,commands)
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            window.setContentSize(content.fittingSize)
            try await pause()
            try capture(window,scenario=="recent" ? "team-review":"team-"+scenario)
            if scenario=="resend" {
                try await Sample.clickAction(window,"team.push")
                precondition(commands==expected)
                // Hit the square itself, not the gap before its localized label.
                let controls=Sample.anchors(window,"team.acknowledge")
                guard controls.count==1,let box=controls.first,box.bounds.width>=16 else {
                    throw Sample.ProbeFailure.missingOrClipped("team.acknowledge")
                }
                try await Sample.clickAction(window,"team.acknowledge",fraction:8/box.bounds.width)
                try capture(window,"team-acknowledged")
            }
            if scenario=="incomplete" {
                precondition(Sample.anchors(window,"team.push").isEmpty)
                try await Sample.clickAction(window,"team.change")
                // Invalidate the unusable approval before returning to sources.
                precondition(commands==expected && stops==1 && closes==0)
                _=try Sample.actionPoint(window,"team.preview")
            } else {
                try await Sample.clickAction(window,"team.push")
            }
            if scenario=="automatic" {
                precondition(commands==expected+["schedule"])
            } else if scenario != "incomplete" {
                guard commands==expected+["push"] else {
                    print("Failed to approve",commands)
                    throw CocoaError(.validationMissingMandatoryProperty)
                }
                if scenario=="recent" {try capture(window,"team-login")}
            }
            window.setContentSize(content.fittingSize)
            try await pause()
            let beforeClose=scenario=="incomplete" ? 1:0
            precondition(stops==beforeClose && closes==0)
            try await Sample.clickAction(window,"team.close")
            channel.continuation.yield(TeamReply(state:"sent"))
            try await pause()
            precondition(stops==beforeClose+1 && closes==1 && commands.count==(scenario=="incomplete" ? 2:3))
        }
        print("PASS local status on open, tool opt-in, exact ticket, incomplete blocked, login cancellation, scheduled handoff and explicit resend consent")
    }
    static func pause() async throws {try await Task.sleep(for:.milliseconds(350))}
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
