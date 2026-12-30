import AppKit
import SwiftUI
import UsageCore

private final class TransferFixture:@unchecked Sendable {
    private let lock=NSLock()
    private var selections=[[String]]()
    let ready:PairStep
    let output=AsyncStream<PairStep>.makeStream()
    init(_ ready:PairStep) {self.ready=ready}
    func begin(_ source:PairSource)->AsyncStream<PairStep> {
        guard case .tools(let ids)=source else {preconditionFailure("Unexpected file request")}
        lock.withLock {selections.append(ids)}
        output.continuation.yield(ready)
        return output.stream
    }
    var reads:[[String]] {lock.withLock {selections}}
}

@main @MainActor enum PairTransferView168 {
    static let tools=["codex","claude","grok","gemini","antigravity","opencode","copilot","cline","kilo"]
    static let host="192.168.1.12"
    static func main() {
        let ui=ProcessInfo.processInfo.environment["TP_PAIR_TRANSFER_UI"]=="1"
        NSApplication.shared.setActivationPolicy(ui ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {try await run(ui);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func run(_ ui:Bool) async throws {
        let receiver=PairStep(state:"ready",role:"server",total:3240000,count:552,uncertain:0,incomplete:false,
                              hosts:["0.0.0.0",host,"127.0.0.1",host,"8.8.8.8"])
        let sender=PairStep(state:"ready",role:"client",total:1570000,count:183,uncertain:32000,incomplete:true)
        let listening=PairStep(state:"listening",port:47382),synced=PairStep(state:"synced")
        precondition(tools.compactMap{PairProgress.providers[$0]}==Provider.quickConnections)
        let candidates=["codex","claude"],selected=PairSource.tools(["codex"])
        let remaining=SyncToolScope(candidates,current:["codex","grok"])
        precondition(remaining.tools==["codex"] && remaining.allows(selected))
        precondition(!remaining.allows(.tools(["grok"])) && !remaining.allows(.tools(["codex","claude"])))
        precondition(!remaining.allows(.tools([])) && !remaining.allows(.tools(["codex","codex"])))
        let revoked=SyncToolScope(candidates,current:["claude"])
        precondition(!revoked.allows(selected) && revoked.allows(nil))
        precondition(revoked.allows(.file(Sample.out.appendingPathComponent("fixture.json"))))
        print("PASS unrelated tool loss preserves a transfer, selected loss stops it and new tools cannot join")
        for valid in [host,"10.0.0.8","172.16.2.1","172.31.254.22"] {precondition(PairProgress.privateIP(valid))}
        for bad in ["127.0.0.1","192.167.1.1","172.15.2.3","172.32.0.8","8.8.8.8","10..2.3","10.00.1.2",
                    "10.1.2.256","10.2.3","10.2.3.4:47382","::1","localhost","10.+1.2.3"] {
            precondition(!PairProgress.privateIP(bad))
        }
        var state=PairProgress()
        state.phase = .preparing
        state.receive(receiver,role:"server")
        precondition(state.hosts==[host] && state.canStart("server"))
        state.host="10.10.10.10"
        precondition(!state.canStart("server"))
        state.host=host
        state.phase = .sending
        state.receive(listening,role:"server")
        precondition(state.phase == .listening && !state.canStart("server"))
        state.receive(synced,role:"server")
        precondition(state.phase == .synced)
        state=PairProgress()
        state.phase = .preparing
        state.receive(sender,role:"client")
        precondition(!state.canStart("client"))
        state.host="  "+host+" "
        precondition(state.canStart("client") && state.address==host)
        state.receive(synced,role:"client")
        guard case .failed=state.phase else {preconditionFailure("Synced before approval")}
        for error in ["runtime","unavailable","empty","changed","invalid","expired","older","failed"] {
            state=PairProgress()
            state.phase = .preparing
            state.receive(PairStep(state:error),role:"server")
            precondition(state.phase == .failed(error) && !state.canStart("server"))
        }
        state=PairProgress()
        state.phase = .preparing
        state.receive(receiver,role:"client")
        precondition(state.phase == .failed("changed"))
        print("PASS nine display names, private IPv4 and advertised host checks, role, step ordering and failure states")
        guard ui else {return}
        for server in [true,false] {
            let fixture=TransferFixture(server ? receiver:sender)
            var starts=[String](),stops=0,closures=[Bool]()
            let view=PairTransferView(role:server ? "server":"client",tools:tools,begin:{fixture.begin($0)},
                start:{address,port in
                    precondition(port==47382)
                    starts.append(address)
                    if server {fixture.output.continuation.yield(listening)}
                },stop:{stops+=1},close:{closures.append($0)})
            let window=NSWindow(contentRect:CGRect(x:0,y:0,width:510,height:390),styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            window.appearance=NSAppearance(named:server ? .aqua:.darkAqua)
            defer {window.orderOut(nil);fixture.output.continuation.finish()}
            let content=NSHostingView(rootView:view.background(Color.previewPaper))
            window.contentView=content
            window.orderBack(nil)
            func fit() async throws {
                try await Task.sleep(for:.milliseconds(240))
                window.setContentSize(content.fittingSize)
                try await Task.sleep(for:.milliseconds(180))
            }
            try await fit()
            try await Sample.clickAction(window,"transfer.prepare")
            precondition(fixture.reads.isEmpty && starts.isEmpty)
            try await Sample.clickAction(window,"transfer.all")
            if server {try capture(window,"transfer-source")}
            try await Sample.clickAction(window,"transfer.prepare")
            try await fit()
            guard fixture.reads==[tools],starts.isEmpty else {
                print("Tool selection failed",content.bounds,fixture.reads)
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            if server {
                try capture(window,"transfer-server")
            } else {
                try await Sample.clickAction(window,"transfer.start")
                precondition(starts.isEmpty)
                try await Sample.clickAction(window,"transfer.host")
                guard let editor=window.firstResponder as? NSTextView else {
                    try capture(window,"transfer-client")
                    print("Address field not focused",content.bounds)
                    throw CocoaError(.validationMissingMandatoryProperty)
                }
                editor.insertText(host,replacementRange:NSRange(location:0,length:editor.string.utf16.count))
                try await fit()
                try capture(window,"transfer-client")
            }
            try await Sample.clickAction(window,"transfer.start")
            try await fit()
            precondition(starts==[host] && stops==0 && closures.isEmpty)
            if server {
                try capture(window,"transfer-listening")
                try await Sample.clickAction(window,"transfer.cancel")
                precondition(closures==[false] && stops==1)
            }
            fixture.output.continuation.yield(synced)
            try await fit()
            precondition(starts==[host] && closures==[!server] && stops==1)
        }
        print("PASS light and dark tool selection, local preview, input, explicit approval, stop, stale completion and success")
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
