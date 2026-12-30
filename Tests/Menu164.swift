import Foundation
import SwiftUI
import UsageCore
import CZstd
import CryptoKit

// Local synthetic fixtures only. No system registration, notification,
// account discovery, real storage, foreground window or global shortcut.
@main @MainActor enum Menu164 {
    static func main() throws {
        let m=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let first=calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:23,minute:0))!
        let captured=first.addingTimeInterval(600)
        let later=captured.addingTimeInterval(3600)
        let decoder=JSONDecoder(),names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        func row(_ tool:Int,_ id:Int,_ amount:Int,at date:Date?=nil,session:String="test") throws -> MeasureRow {
            let fields:[String:Any]=["id":"r\(id)","provider":clients[tool],"scope":"synthetic","project":"demo","session":session,"date":(date ?? first).timeIntervalSince1970,"total":amount,"cached":2,"written":0,"output":1,"model":"hello"]
            return MeasureRow(try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields)),names)
        }
        let openCode=clients.firstIndex(of:"OpenCode")!
        let sharedRows=try [row(0,600,600),row(openCode,400,400)]
        let pair=Snapshot(clients.enumerated().map { i,name in
            var source=Reading(tool:name,files:1)
            if i==0 {source.rows=[sharedRows[0]]}
            if i==openCode {source.rows=[sharedRows[1]]}
            return source
        },now:captured)
        precondition(UsageSum(pair.events,net:false).total==1000)
        sharedWindows(captured,openCode)
        var sources=clients.map{Reading(tool:$0,files:1)}
        sources[0].rows=try [row(0,1,11),row(0,2,22)]
        sources[2].rows=try [row(2,3,555)]
        m.sync.record(sources,at:first)
        sources[0].issues=["inaccessible"]
        sources[0].rows=[]
        m.sync.record(sources,at:captured)
        m.snapshot=Snapshot(sources,now:captured)
        let d=MenuDataset(snapshot:m.snapshot,query:MenuQuery(capture:captured,period:0,client:2,net:false,privacyEpoch:0))!

        let healthy=MenuReadStatus(m,client:2,now:captured)
        precondition(healthy.details.count==1 && healthy.details[0].contains("Grok Build") && !healthy.details[0].contains("Codex"))
        m.ui.accountSelection=2
        precondition(m.failedUsageSource==0)
        m.ui.filter.client=2
        precondition(m.failedUsageSource==nil)
        m.ui.filter.client=0
        precondition(m.failedUsageSource==0)
        m.showAccount(m.failedUsageSource!)
        precondition(m.settings && m.ui.settingsTab==2 && m.ui.accountSelection==0)
        m.settings=false;m.ui.filter.client=nil
        let denied=MenuReadStatus(m,client:0,now:captured)
        precondition(denied.summary=="读取受限" && denied.empty.contains("读取受限"))
        precondition(denied.details[0].contains("23:00") && denied.details[0].contains("23:10"))
        precondition(MenuReadStatus(m,client:nil,now:captured).summary=="部分读取失败")
        precondition(d.perTool[2]!.menuValue=="555" && d.query.periodName(0,now:later)=="12/22")
        precondition(d.query.periodName(0,now:captured)=="今天" && d.sessions.first?.finalEvent?.total==555)
        precondition(d.query.usageHeading(at:later)=="Grok Build · 历史用量 · 12/22")
        precondition(d.query.quotaHeading(at:captured)=="当前额度 · 全部账户")
        precondition(RefreshPolicy.fifteen.quotaVisibilityHint?.contains("10 分钟")==true)
        precondition(RefreshPolicy.thirty.quotaVisibilityHint?.contains("25 分钟")==true)
        precondition(RefreshPolicy.manual.quotaVisibilityHint?.contains("手动")==true)
        precondition(RefreshPolicy.smart.quotaVisibilityHint==nil)
        print("PASS selected source, failed check vs last success, overnight picker, known final event")
        precondition(d.sessions.first?.timeLabel=="23:00")
        // At 23:10 both layouts use hourly bins. At 15:00 the extra space
        // permits half-hour bins, and reopening must keep the chosen scale.
        precondition(d.compact.intervalLabel=="每柱 60 分钟" && d.expanded.intervalLabel==d.compact.intervalLabel)
        let afternoon=calendar.date(bySettingHour:15,minute:0,second:0,of:first)!
        let afternoonSet=MenuDataset(snapshot:Snapshot(sources,now:afternoon),
            query:MenuQuery(capture:afternoon,period:0,client:nil,net:false,privacyEpoch:0))!
        precondition(afternoonSet.compact.intervalLabel=="每柱 60 分钟")
        precondition(afternoonSet.expandedSeries(fiveMinutes:false).intervalLabel=="每柱 30 分钟")
        precondition(afternoonSet.expandedSeries(fiveMinutes:true).intervalLabel=="每柱 5 分钟")
        precondition(d.expandedSeries(fiveMinutes:false).intervalLabel==d.expanded.intervalLabel)
        precondition(d.expandedSeries(fiveMinutes:true).intervalLabel=="每柱 5 分钟")
        var fine=d.fine!
        precondition(fine.bars.count>270 && fine.target(nil)?.amount.total==555)
        let earlier=first.addingTimeInterval(-60*60)
        fine.record(try row(2,4,2,at:earlier),0)
        precondition(fine.target(first,moving:-1)?.id==earlier)
        precondition(fine.target(earlier,moving:-1)?.id==earlier)
        precondition(fine.target(earlier,moving:1)?.id==first)
        precondition(fine.target(first,moving:1)?.id==first)
        precondition(denied.lastSuccess==nil && healthy.lastSuccess==captured)
        precondition(MenuReadStatus(m,client:nil,now:captured).failedTool==0 && healthy.failedTool==nil)
        let refreshed=MenuQuery(capture:captured.addingTimeInterval(60),period:0,client:2,net:false,privacyEpoch:0)
        precondition(d.query.sameScope(as:refreshed))
        precondition(!d.query.sameScope(as:MenuQuery(capture:later,period:0,client:2,net:false,privacyEpoch:0)))
        precondition(!d.query.sameScope(as:MenuQuery(capture:captured,period:0,client:2,net:false,privacyEpoch:1)))
        print("PASS one keyboard target across dense bars, real zero, empty intervals, first/last, read dates")
        do {
            let two=calendar.date(bySettingHour:2,minute:0,second:0,of:first)!
            let date=two.addingTimeInterval(-24*60)
            let chosen=try row(0,20,200,at:date)
            let newest=try row(0,21,100,at:two.addingTimeInterval(-4*60))
            func compact(_ seconds:Double,_ rows:[MeasureRow])->MenuDataset {
                let now=two.addingTimeInterval(seconds)
                var reading=Reading(tool:clients[0],files:1)
                reading.rows=rows
                return MenuDataset(snapshot:Snapshot([reading],now:now),
                    query:MenuQuery(capture:now,period:0,client:nil,net:false,privacyEpoch:0))!
            }
            let before=compact(-50,[chosen,newest])
            let bar=before.compact.target(before.compact.target(nil)!.id,moving:-1)!
            let anchor=MenuBucket.Anchor(bar,in:before.events)!
            precondition(bar.id==two.addingTimeInterval(-25*60) && bar.amount.total==200)
            let after=compact(0,[chosen,newest])
            let moved=after.compact.target(for:anchor,in:after.events)!
            precondition(moved.bounds == two.addingTimeInterval(-30*60)..<two.addingTimeInterval(-20*60))
            precondition(moved.amount.total==200 && moved.preparedHelp.contains("01:30–01:40"))
            precondition(after.compact.expandLabel(to:after.expanded)=="每 10 分钟 · 展开后每 5 分钟")
            let sameTime=try row(0,19,75,at:date)
            let merged=compact(5,[newest,sameTime,chosen])
            precondition(merged.compact.target(for:anchor,in:merged.events)?.amount.total==275)
            let replaced=compact(10,[sameTime,newest])
            precondition(replaced.compact.target(for:anchor,in:replaced.events)==nil)
            let removed=compact(15,[newest])
            precondition(removed.compact.target(for:anchor,in:removed.events)==nil)
            precondition(removed.compact.target(bar.id)==nil && removed.compact.target(nil)?.amount.total==100)
            print("PASS compact focus tracks the same event after 5 to 10 minute regrouping, no substitute after removal")
        }
        for series in [d.compact,d.expanded,d.fine!,afternoonSet.expanded] {
            for w:CGFloat in [235,269,288,CGFloat(series.bars.count)*12] {
                let ticks=series.ticks(width:w)
                precondition(!ticks.isEmpty && ticks.allSatisfy{$0.x>=20 && $0.x<=w-20 && series.bars.indices.contains($0.index)})
                precondition(zip(ticks,ticks.dropFirst()).allSatisfy{$1.x-$0.x>=41})
            }
        }
        precondition(denied.needsAttention && !healthy.needsAttention)
        var rules=LocalRules(nil)
        rules.exclude(clients[2],from:first,until:later)
        let projected=rules.project(m.snapshot)
        let hidden=MenuDataset(snapshot:projected,query:d.query,unfiltered:m.snapshot)!
        precondition(hidden.events.isEmpty && hidden.hiddenByExclusion)
        let otherQuery=MenuQuery(capture:captured,period:0,client:1,net:false,privacyEpoch:0)
        let empty=MenuDataset(snapshot:projected,query:otherQuery,unfiltered:m.snapshot)!
        precondition(empty.events.isEmpty && !empty.hiddenByExclusion)
        print("PASS non-overlapping chart ticks, targeted reading errors and hidden vs absent tool records")
        let yesterday=calendar.date(byAdding:.day,value:-1,to:first)!
        var dates=Reading(tool:clients[0],files:1)
        dates.rows=try [row(0,4,12,at:yesterday,session:"prior"),row(0,5,14,at:first,session:"new"),
                        row(0,6,16,at:first.addingTimeInterval(8),session:"new"),
                        row(0,7,17,at:yesterday,session:"cross"),row(0,8,18,at:captured,session:"cross"),
                        row(0,9,19,at:first,session:"short"),row(0,10,20,at:captured,session:"short")]
        let snapshot=Snapshot([dates],now:captured)
        for period in 1...3 {
            let q=MenuQuery(capture:captured,period:period,client:nil,net:false,privacyEpoch:0)
            let range=MenuDataset(snapshot:snapshot,query:q)!
            let labels=Set(range.sessions.map(\.timeLabel))
            precondition(labels==["12/21 23:00","12/22 23:00","12/21 23:00–12/22 23:10","12/22 23:00–23:10"])
            precondition(range.expandedSeries(fiveMinutes:true).intervalLabel==range.expanded.intervalLabel)
        }
        print("PASS daily and multi-day labels, same-minute collapse, midnight span and actual expanded chart intervals")
        let nextYear=calendar.date(from:DateComponents(year:2027,month:1,day:1,hour:1,minute:5))!
        let yearSpan=activityTimes(first,nextYear,includeDate:true)
        precondition(yearSpan.contains("2026") && yearSpan.contains("2027") && yearSpan.contains("23:00") && yearSpan.contains("01:05"))
        let previousYear=activityTimes(first,captured,includeDate:true,reference:nextYear)
        precondition(previousYear.components(separatedBy:"2026").count==2 && previousYear.hasSuffix("23:00–23:10"))
        precondition(menuResetTime(nextYear,relativeTo:captured).contains("2027"))
        precondition(menuResetTime(captured,relativeTo:first).contains("今天 23:10"))
        precondition(m.allowances(at:captured,client:0).isEmpty && m.accounts.state(.codex).path==nil)
        let prior=m.snapshot
        m.snapshot=Snapshot(clients.map{ name in
            var r=Reading(tool:name,files:0)
            r.issues=["paused"]
            return r
        },now:captured)
        precondition(m.menuLocalOff && !m.menuChecksEnabled)
        precondition(MenuReadStatus(m,client:nil,now:captured).empty=="本机统计未开启")
        m.snapshot=prior
        precondition(!m.menuLocalOff)
        print("PASS regional cross-year timestamps, missing CLI and intentionally disabled local tracking")
        let saved=m.sync
        m.sync=SyncLog()
        m.sync.record([sources[2]],at:captured)
        precondition(MenuReadStatus(m,client:1,now:captured).summary=="本机用量待更新")
        m.sync=saved
        try archive()
        try thresholds(first)
        NSApplication.shared.setActivationPolicy(.prohibited)
        m.ui.settingsTab=PreferencePane.menu.rawValue
        let host=NSHostingView(rootView:PreferencesView(model:m).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.light))
        let fitted=host.fittingSize
        precondition(fitted.width>500 && fitted.height<620 && fitted.height>350)
        print("PASS scrollable settings fitted",fitted)
        let window=NSWindow(contentRect:NSRect(origin:.zero,size:fitted),styleMask:.borderless,backing:.buffered,defer:false)
        window.contentView=host
        defer {window.contentView=nil}
        host.frame=NSRect(origin:.zero,size:fitted)
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        func screenshot(_ name:String) throws {
            guard CommandLine.arguments.count>1 else {return}
            let out=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
            let image=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(name+".png"))
        }
        try screenshot("menu-settings")
        func scroll(_ view:NSView)->NSScrollView? {
            if let found=view as? NSScrollView {return found}
            return view.subviews.compactMap{scroll($0)}.first
        }
        guard let full=scroll(host),let document=full.documentView else {preconditionFailure("missing settings scroller")}
        precondition(full.contentView.bounds.height>0 && document.bounds.height>0)
        // The default layout can fit all rows. Exercise the same real scroll
        // view at a bounded height, independently of which rows are enabled.
        do {
            let size=NSSize(width:PreferenceLayout.detail-44,height:240)
            let compact=NSHostingView(rootView:MenuSettings(model:m).frame(width:size.width,height:size.height))
            let panel=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
            panel.contentView=compact
            defer {panel.contentView=nil}
            compact.frame=NSRect(origin:.zero,size:size)
            RunLoop.main.run(until:Date().addingTimeInterval(0.15))
            compact.layoutSubtreeIfNeeded()
            guard let scroller=scroll(compact),let doc=scroller.documentView else {preconditionFailure("missing compact scroller")}
            precondition(scroller.contentView.bounds.height>0 && scroller.contentView.bounds.minY<1)
            precondition(doc.bounds.height>scroller.contentView.bounds.height)
            scroller.contentView.scroll(to:NSPoint(x:0,y:doc.bounds.height-scroller.contentView.bounds.height))
            RunLoop.main.run(until:Date().addingTimeInterval(0.1))
            compact.layoutSubtreeIfNeeded()
            precondition(scroller.contentView.bounds.minY>0 && scroller.contentView.bounds.maxY >= doc.bounds.height-1)
            print("PASS native scrolling, viewport",scroller.contentView.bounds.height,"document",doc.bounds.height)
            if CommandLine.arguments.count>1 {
                let out=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
                let image=compact.bitmapImageRepForCachingDisplay(in:compact.bounds)!
                compact.cacheDisplay(in:compact.bounds,to:image)
                try image.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent("menu-settings-end.png"))
            }
        }
        // Keep events inside our own offscreen settings window.
        m.settings=true
        window.makeFirstResponder(host)
        func escape() {
            RunLoop.main.run(until:Date().addingTimeInterval(0.1))
            for type in [NSEvent.EventType.keyDown,.keyUp] {
                let event=NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
                window.sendEvent(event)
            }
            RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        }
        m.clearing=true
        escape()
        precondition(m.settings)
        m.clearing=false
        escape()
        precondition(!m.settings)
        print("PASS Escape dismisses idle settings, preserves in-progress clear")
    }
    static func thresholds(_ t:Date) throws {
        try grokCycles()
        func row(_ remaining:Double,_ unverified:Bool=false)->QuotaEntry {
            QuotaEntry(value:AllowanceValue(client:0,period:"周额度",remaining:remaining,
                reset:nil,observed:t,minutes:10080,verifiedAccount:!unverified))
        }
        precondition(row(0.10).isLow(threshold:0) && !row(0.1001).isLow(threshold:0))
        precondition(row(0.06).isLow(threshold:10) && !row(0.06).isLow(threshold:5))
        precondition(row(0.3).isLow(threshold:30) && !row(0.3).isLow(threshold:20))
        precondition(row(0).label=="已用完" && row(0.000001).label=="剩 <0.01%")
        precondition(row(0,true).label=="已用完" && !row(0,true).isLow(threshold:30))
        print("PASS quota wording, exhaustion vs tiny balances, visual default, custom thresholds, unverified details")
        var s=OnlineState()
        s.enabled=true
        let reset=t.addingTimeInterval(86400)
        let item=OnlineWindow(label:"周",remaining:0.10,reset:reset,minutes:10080)
        let noReset=OnlineWindow(label:"未知",remaining:0.01,reset:nil,minutes:0)
        s.reply=OnlineReport(plan:nil,identity:"fixture-A",windows:[item,noReset],observed:t)
        var ledger=MenuAlertLedger()
        func alerts(_ n:Int,_ age:Double=0) ->[MenuAlertLedger.Alert] {
            ledger.candidates(.codex,state:s,threshold:n,now:t.addingTimeInterval(age))
        }
        precondition(alerts(20).isEmpty)
        s.identity="fixture-A"
        for remaining in [0.09996,0.10,0.10004] {
            var boundary=s
            let window=OnlineWindow(label:"周",remaining:remaining,reset:reset,minutes:10080)
            boundary.reply=OnlineReport(plan:nil,identity:s.identity,windows:[window],observed:t)
            var isolated=MenuAlertLedger()
            let eligible=isolated.candidates(.codex,state:boundary,threshold:10,now:t)
            precondition(eligible.count==(remaining<=0.10 ? 1:0))
            precondition(QuotaEntry.percent(remaining,threshold:10)==(remaining<=0.10 ? "10%":">10%"))
        }
        precondition(alerts(0).isEmpty && alerts(5).isEmpty && alerts(10).count==1)
        precondition(alerts(10,299).count==1 && alerts(10,300).isEmpty)
        s.error = .offline
        precondition(alerts(10).isEmpty)
        s.error=nil
        let shown=alerts(10)[0]
        func target(_ age:TimeInterval)->AllowanceValue? {
            let current=VerifiedAllowance.current([.init(.codex,state:s)],at:t.addingTimeInterval(age))
            return MenuAlertLedger.target(shown.id,in:current)
        }
        precondition(target(299)?.reset==reset && target(300)==nil)
        let line=shown.notificationLine(at:t)
        precondition(line.contains("Codex") && line.contains("周") && line.contains("仅剩 10%"))
        precondition(line.contains(menuResetTime(reset,relativeTo:t)) && !line.contains("fixture-A"))
        precondition(QuotaEntry.lowText(0)=="已用完" && QuotaEntry.lowText(0.000001)=="仅剩 <0.01%")
        precondition(s.menuReadingExpired(at:t.addingTimeInterval(300)) && !s.menuReadingExpired(at:t.addingTimeInterval(299)))
        var unknown=s
        unknown.identity=nil
        unknown.reply=OnlineReport(plan:nil,identity:nil,windows:[item],observed:t)
        precondition(unknown.menuReadingProblem(at:t)=="账户未核实")
        unknown.reply=OnlineReport(plan:nil,identity:nil,windows:[item],observed:t.addingTimeInterval(1))
        precondition(unknown.menuReadingProblem(at:t)=="读数时间异常")
        unknown.regionDenied=true
        precondition(!unknown.menuReadingExpired(at:t.addingTimeInterval(301)))
        print("PASS low alert includes the cycle and absolute reset, never the account identifier")
        ledger.sent[shown.id]=shown.reset
        ledger=MenuAlertLedger(ledger.sent)
        precondition(alerts(20).isEmpty)
        s.identity="fixture-B"
        precondition(alerts(10).isEmpty)
        s.reply=OnlineReport(plan:nil,identity:"fixture-B",windows:[item],observed:t)
        precondition(target(0)==nil)
        precondition(alerts(10).count==1)
        s.reply=OnlineReport(plan:nil,identity:"fixture-A",windows:[OnlineWindow(label:"周",remaining:0.001,reset:reset.addingTimeInterval(86400),minutes:10080)],observed:reset)
        s.identity="fixture-A"
        precondition(target(86400)==nil)
        precondition(alerts(10,86400).isEmpty && ledger.sent[shown.item] != nil)
        // Confirm recovery with a fresh sample before the next low.
        for balance in [0.91,0.04] {
            let next=OnlineWindow(label:"周",remaining:balance,reset:reset+86400,minutes:10080)
            let age:Double=balance>0.1 ? 86401:86402
            s.reply=OnlineReport(plan:nil,identity:"fixture-A",windows:[next],observed:t+age)
            precondition(alerts(10,age).count==(balance>0.1 ? 0:1))
        }
        precondition(MacMenuPreferences.shared.threshold==0 && MacMenuPreferences.shared.choice == .off && MacMenuPreferences.shared.dock)
        print("PASS opt-in defaults, identity, expiration, errors, reset rollover and deduplication")
    }
    static func sharedWindows(_ now:Date,_ openCode:Int) {
        // Two simulated clients report one provider-verified ChatGPT binding.
        // OpenCode Go credentials do not supply this proof in production.
        let reset=now.addingTimeInterval(3600)
        func source(_ client:Int,_ level:Double,_ account:String="A",_ age:Double=0,
                    resetAt:Date?=nil)->VerifiedAllowance.Source {
            var state=OnlineState()
            state.enabled=true;state.identity=account
            let w=OnlineWindow(label:client==0 ? "周额度":"7 天",remaining:level,reset:resetAt ?? reset,
                               minutes:10080,meter:.codex(10080))
            state.reply=OnlineReport(plan:nil,identity:account,windows:[w],observed:now.addingTimeInterval(-age))
            return .init(.codex,state:state,client:client)
        }
        let a=source(0,0.35),b=source(openCode,0.35)
        let shared=VerifiedAllowance.current([b,a],at:now)
        let values=shared.map(\.value)
        precondition(values.map(\.remaining)==[0.35] && MenuLabel.quotaText(current:values)=="35%")
        precondition(QuotaEntry.ordered(values).count==1)
        var ledger=MenuAlertLedger()
        let notifications=ledger.candidates(shared,threshold:35,now:now)
        precondition(notifications.count==1)
        ledger.sent[notifications[0].id]=reset
        let filtered=VerifiedAllowance.current([a,b],at:now,client:openCode)
        precondition(filtered.count==1 && filtered[0].value.client==openCode)
        precondition(ledger.candidates(filtered,threshold:35,now:now).isEmpty)
        let separate=VerifiedAllowance.current([a,b,source(openCode,0,"B")],at:now)
        precondition(separate.map(\.value.remaining)==[0,0.35])
        precondition(ledger.candidates(separate,threshold:35,now:now).map(\.remaining)==[0])
        let two=VerifiedAllowance.current([a,b,source(openCode,0.35,"B")],at:now,client:openCode)
        precondition(two.count==2 && Set(two.map(\.value.key)).count==2)
        let conflict=source(openCode,0.99)
        for rows in [[a,conflict],[conflict,a]] {
            precondition(VerifiedAllowance.current(rows,at:now,client:0).isEmpty)
        }
        let older=source(0,0.02,"A",10)
        precondition(VerifiedAllowance.current([older,b],at:now,client:0).first?.value.remaining==0.35)
        precondition(VerifiedAllowance.current([older,source(openCode,0,resetAt:now)],at:now).isEmpty)
        let expired=source(0,0.02,"A",5,resetAt:now)
        let expiredMember=[older,expired,b]
        precondition(VerifiedAllowance.current(expiredMember,at:now,client:0).isEmpty)
        precondition(VerifiedAllowance.current(expiredMember,at:now).map(\.value.client)==[openCode])
        precondition(VerifiedAllowance.current([older,source(0,0.03,"A",10),b],at:now,client:0).isEmpty)
        precondition(VerifiedAllowance.current([a,b],at:now.addingTimeInterval(300)).isEmpty)
        print("PASS 600 + 400, one verified 35% window, one candidate, separate 0%, ties, reset and expiry")
    }
    static func grokCycles() throws {
        let now=Date(timeIntervalSince1970:1_800_000_000)
        let end=ISO8601DateFormatter().string(from:now.addingTimeInterval(86_400))
        func credit(_ percent:Double,weekly:Bool=false)throws ->OnlineState {
            var config:[String:Any]=["creditUsagePercent":percent,"billingPeriodEnd":end]
            if weekly {config["currentPeriod"]=["type":"WEEKLY","end":end]}
            var state=OnlineState()
            state.enabled=true;state.identity="fixture"
            state.reply=try GrokOnline.report(JSONSerialization.data(withJSONObject:["config":config]),
                settings:nil,identity:state.identity,now:now)
            return state
        }
        var ledger=MenuAlertLedger()
        let unnamed=try credit(95),weekly=try credit(95,weekly:true)
        let first=ledger.candidates(.grok,state:unnamed,threshold:10,now:now)[0]
        ledger.sent[first.id]=first.reset
        let repeated=ledger.candidates(.grok,state:weekly,threshold:10,now:now)
        let previous=["grok","fixture","积分额度","0",String(Int(first.reset.timeIntervalSince1970))].joined(separator:"\u{0}")
        let oldID=Data(SHA256.hash(data:Data(previous.utf8))).base64EncodedString()
        var upgraded=MenuAlertLedger([oldID:first.reset])
        precondition(upgraded.candidates(.grok,state:weekly,threshold:10,now:now).isEmpty)
        var independent=weekly
        independent.reply=try GrokOnline.report(Data(#"{"config":{"onDemandUsed":{"val":95},"onDemandCap":{"val":100},"billingPeriodEnd":"\#(end)"}}"#.utf8),
                              settings:nil,identity:weekly.identity,now:now)
        precondition(ledger.candidates(.grok,state:independent,threshold:5,now:now).count==1)
        let misses=try [5,10,20,30].filter { limit in
            let state=try credit(Double(100-limit))
            var fresh=MenuAlertLedger()
            return fresh.candidates(.grok,state:state,threshold:limit,now:now).count != 1
        }
        guard repeated.isEmpty && misses.isEmpty else {
            throw NSError(domain:"Repeated reminders \(repeated.count), missed thresholds \(misses)",code:1)
        }
        let above=try credit(94.999999)
        var fresh=MenuAlertLedger()
        precondition(fresh.candidates(.grok,state:above,threshold:5,now:now).isEmpty)
        for (cap,used,limit) in [(1.0,0.95,5),(1.1,0.99,10),(1.0,0.7,30)] {
            let fields:[String:Any]=["billingPeriodEnd":end,"used":["val":used],"monthlyLimit":["val":cap]]
            independent.reply=try GrokOnline.report(JSONSerialization.data(withJSONObject:["config":fields]),
                                                   settings:nil,identity:weekly.identity,now:now)
            precondition(fresh.candidates(.grok,state:independent,threshold:limit,now:now).count==1)
        }
        print("PASS stable credit cycle across labels and exact threshold boundaries")
    }
    static func archive() throws {

        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("spawn-"+UUID().uuidString)
        let dir=root.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let parent="7BBBAA71-A278-4382-BC5B-AAA3B4E9E3B0",child="C96F3C79-1143-40D4-B40A-AC9400C0568E",turn="03294FEB-632B-4592-A527-2C735C528DF0"
        let store=root.appendingPathComponent("db")
        let time="2025-03-02T00:00:00Z"
        let epoch=Int(ISO8601DateFormatter().date(from:time)!.timeIntervalSince1970)
        func line(_ type:String,_ payload:String)->String {
            #"{"type":"\#(type)","timestamp":"\#(time)","payload":{\#(payload)}}"#
        }
        func event(_ kind:String,_ fields:String)->String {
            line("event_msg",#""type":"\#(kind)",\#(fields)"#)
        }
        func point(_ total:Int,_ amount:Int)->String {
            func counts(_ n:Int)->String {
                #""input_tokens":\#(n),"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\#(n==0 ? 19:n)"#
            }
            return event("token_count",#""info":{"total_token_usage":{\#(counts(total))},"last_token_usage":{\#(counts(amount))}}"#)
        }
        func item(_ name:String)->String {
            event("item_completed",#""thread_id":"\#(child)","turn_id":"wrapper","completed_at_ms":\#(epoch*1000),"item":{"type":"\#(name)","id":"local"}"#)
        }
        func save(_ name:String,_ lines:[String]) throws {
            let data=Data((lines.joined(separator:"\n")+"\n").utf8)
            var bytes=Data(count:ZSTD_compressBound(data.count))
            let n=data.withUnsafeBytes {src in bytes.withUnsafeMutableBytes {dst in
                ZSTD_compress(dst.baseAddress,dst.count,src.baseAddress,src.count,1)
            }}
            precondition(ZSTD_isError(n)==0)
            try bytes.prefix(n).write(to:dir.appendingPathComponent("rollout-"+name+".jsonl.zst"),options:.atomic)
        }
        let main=[line("session_meta",#""id":"\#(parent)","session_id":"\#(parent)","timestamp":"\#(time)""#),point(90,90)]
        let page=[
            line("session_meta",#""id":"\#(child)","session_id":"\#(child)","timestamp":"\#(time)","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\#(parent)"}}},"parent_thread_id":"\#(parent)","thread_source":"subagent","history_mode":"paginated","subagent_history_start_ordinal":12"#),
            line("compacted",""),line("turn_context",#""turn_id":"\#(turn)""#),point(300,0),
            event("task_started",#""turn_id":"wrapper","started_at":\#(epoch)"#),
            item("ContextCompaction"),point(327,27),item("AgentMessage"),
            line("response_item",#""type":"message","role":"assistant","phase":"final_answer""#),
            point(371,44),event("task_complete",#""turn_id":"\#(turn)","completed_at":\#(epoch+30),"duration_ms":30000"#),
            event("task_complete",#""turn_id":"wrapper","completed_at":\#(epoch)"#)
        ]

        try save("child", page)
        try save("parent", main)
        let r=try Reader(.codex,home:root,storage:store).read().reading
        let now=Date(timeIntervalSince1970:TimeInterval(epoch+61))
        let d=MenuDataset(snapshot:Snapshot([r],now:now),query:MenuQuery(capture:now,period:0,client:0,net:false,privacyEpoch:0))!

        let entry=d.sessions.first{$0.latest.contains{$0.row.archiveTime}}!
        precondition(entry.amount.total==71 && entry.finalEvent==nil && entry.timeLabel.contains("归档"))
        let week=MenuDataset(snapshot:Snapshot([r],now:now),query:MenuQuery(capture:now,period:1,client:0,net:false,privacyEpoch:0))!
        precondition(week.sessions.first{$0.id==entry.id}?.timeLabel==entry.timeLabel)
        print("PASS page timestamps do not establish the last event, unchanged cumulative 71")
    }
}
