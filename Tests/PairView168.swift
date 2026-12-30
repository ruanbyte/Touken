import AppKit
import SwiftUI

private actor PairFixture {
    var response:PairReading
    let revoked:PairReading
    var reads=0,writes=0
    init(_ response:PairReading,revoked:PairReading) {
        self.response=response
        self.revoked=revoked
    }
    func replace(_ reading:PairReading) {response=reading}
    func request(_ url:URL,_ identity:String?) async ->PairReading {
        precondition(url.lastPathComponent=="PRIVATE-pair")
        if let identity {
            precondition(identity=="first" && response.identity==identity)
            writes+=1
            try? await Task.sleep(for:.milliseconds(80))
            response=revoked
        } else {reads+=1}
        return response
    }
    func verify(_ count:Int) {precondition(reads>0 && writes==count)}
}

@main @MainActor enum PairView168 {
    static func main() {
        let ui=ProcessInfo.processInfo.environment["TP_PAIR_UI"]=="1"
        NSApplication.shared.setActivationPolicy(ui ? .accessory:.prohibited)
        setbuf(stdout,nil)
        Task { @MainActor in
            do {try await run(ui);exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func run(_ ui:Bool) async throws {
        func read(_ fields:String) throws ->PairReading {
            try JSONDecoder().decode(PairReading.self,from:Data(fields.utf8))
        }
        let ready=try read(#"{"state":"paired","identity":"first","role":"server","lastSync":"2026-12-26T06:32:16.356Z","summary":{"local":1245000,"other":685000,"overlap":120000,"total":1810000,"verified":1810000,"conflicts":0,"incomplete":false}}"#)
        let failed=try read(#"{"state":"paired","identity":"first","role":"client","lastSync":"2026-12-26T06:32:16.356Z","failed":true,"summary":{"local":1245000,"other":685000,"overlap":120000,"total":null,"verified":1525000,"conflicts":0,"incomplete":true}}"#)
        let never=try read(#"{"state":"paired","identity":"first","role":"server"}"#)
        let replacement=try read(#"{"state":"paired","identity":"other","role":"server"}"#)
        let revoked=try read(#"{"state":"revoked"}"#)
        let unavailable=try read(#"{"state":"unavailable"}"#)
        let changed=try read(#"{"state":"changed"}"#)
        let runtime=try read(#"{"state":"runtime"}"#)
        var details=PairDetails()
        details.accept(never)
        precondition(details.paired && details.reading?.summary==nil)
        details.accept(ready)
        precondition(details.notice==nil && details.reading?.summary?.total==1810000)
        details.confirm()
        details.accept(failed)
        precondition(details.confirming && details.notice != nil && details.reading?.summary?.total==nil)
        details.cancel()
        details.commit()
        precondition(details.removing==nil)
        details.confirm()
        details.accept(unavailable)
        details.commit()
        precondition(!details.confirming && details.removing==nil && !details.paired)
        details.accept(replacement)
        details.accept(ready)
        precondition(details.changed && details.stopped && details.reading==nil)
        for result in [runtime,unavailable,changed,revoked] {
            var state=PairDetails()
            state.accept(ready)
            state.confirm()
            state.commit()
            state.commit()
            precondition(state.removing=="first" && !state.confirming)
            state.accept(result)
            precondition(state.removing==nil && !state.paired)
            precondition(state.stopped == (result.state == .changed || result.state == .revoked))
        }
        for key in [#""needsResync":true"#,#""conflicts":2"#,#""total":null"#] {
            var state=PairDetails()
            state.accept(try read(#"{"state":"paired","identity":"first","summary":{\#(key)}}"#))
            precondition(state.notice != nil)
        }
        print("PASS unknown totals, incomplete, conflicts, resync, failed refresh, pinned identity and confirmation guards")
        guard ui else {return}
        for dark in [false,true] {
            let fixture=PairFixture(dark ? failed:ready,revoked:revoked)
            let window=NSWindow(contentRect:CGRect(x:0,y:0,width:490,height:350),styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false
            window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            defer {window.orderOut(nil)}
            var closed=false
            let view=PairView(folder:URL(fileURLWithPath:"/PRIVATE/PRIVATE-pair"),
                access:{url,identity in await fixture.request(url,identity)},close:{closed=true})
            let content=NSHostingView(rootView:view.background(Color.previewPaper))
            window.contentView=content
            window.orderBack(nil)
            func fit() async throws {
                try await Task.sleep(for:.milliseconds(340))
                window.setContentSize(content.fittingSize)
                try await Task.sleep(for:.milliseconds(220))
            }
            try await fit()
            try capture(window,dark ? "pair-dark":"pair-light")
            try click(window,x:72)
            try await fit()
            precondition(!closed)
            await fixture.verify(0)
            if dark {
                try capture(window,"pair-confirm")
                try click(window,x:322)
                try await fit()
                await fixture.verify(0)
                try click(window,x:72)
                try await fit()
                try click(window,x:420)
                try await fit()
                precondition(!closed)
                await fixture.verify(1)
                try capture(window,"pair-revoked")
            } else {
                let first=await fixture.reads
                await fixture.replace(replacement)
                NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
                try await fit()
                let second=await fixture.reads
                precondition(second>first)
                NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
                try await fit()
                let final=await fixture.reads
                precondition(final==second)
                await fixture.verify(0)
            }
            try click(window,x:432)
            try await fit()
            precondition(closed)
        }
        print("PASS light/dark pair sheet, foreground replacement during confirmation, cancel, single revoke and close")
    }
    static func click(_ window:NSWindow,x:CGFloat) throws {
        func event(_ type:NSEvent.EventType) throws ->NSEvent {
            guard let e=NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:38),modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:1) else {throw CocoaError(.validationMissingMandatoryProperty)}
            return e
        }
        NSApp.postEvent(try event(.leftMouseUp),atStart:true)
        window.sendEvent(try event(.leftMouseDown))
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
