import SwiftUI
import AppKit
import UsageCore

// Render the actual Mac surfaces, with an inert home and a private preference domain.
// Run each locale in a fresh process, just as the user does after a language change.
@main @MainActor enum Language168 {
    private final class ReadingWindow:NSWindow {
        override var canBecomeKey:Bool {true}
        override var canBecomeMain:Bool {true}
    }
    static var scenario:String {ProcessInfo.processInfo.environment["TP_REVIEW"] ?? ""}
    static func main() {
        NSApplication.shared.setActivationPolicy(["reader","active","keyboard","fullscreen"].contains(scenario) ? .accessory:.prohibited)
        Task { @MainActor in
            do {try await run();exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }

    static func run() async throws {
        let suite="language-test-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let original=UserDefaults.standard.stringArray(forKey:"AppleLanguages")
        prefs.set(4,forKey:"barStyle")
        precondition(AppLanguage.resolve(.system,preferred:["fr","zh-Hans","en"]) == .chinese)
        precondition(AppLanguage.resolve(.system,preferred:["de","ja"]) == .english)
        precondition(AppLanguage.resolve(.system,preferred:["en-GB","zh_CN"]) == .english)
        precondition(AppLanguage.resolve(.chinese,preferred:["en"]) == .chinese)
        precondition(AppLanguage.resolve(.english,preferred:["zh-Hans"]) == .english)
        let ui=PreviewUI(prefs)
        precondition(ui.language == .system)
        for choice in [AppLanguage.english,.chinese,.system] {
            ui.language=choice
            precondition(AppLanguage.selection(in:prefs,domain:suite) == choice)
            precondition(prefs.integer(forKey:"barStyle")==4)
            precondition(original==UserDefaults.standard.stringArray(forKey:"AppleLanguages"))
        }
        precondition(prefs.persistentDomain(forName:suite)?["AppleLanguages"] == nil)
        let terms=SearchTerm.parse("项目：Example project:Example 工具:Codex tool:Codex 模型:Sample model:Sample")
        precondition(terms.compactMap(\.field)==[0,0,1,1,2,2])
        let expected=ProcessInfo.processInfo.environment["TOUKEN_LANGUAGE"]
        if expected=="en" || expected=="zh-Hans" {precondition(AppLanguage.active.rawValue==expected)}
        let zh=AppLanguage.isChinese
        let copilot=SubscriptionTool.copilot.id
        precondition(SetupCapability.name(copilot)=="GitHub Copilot CLI")
        let quotaNote=zh ? "实验性":"experimental"
        precondition(SetupCapability.detail(copilot).contains(zh ? "不含编辑器补全":"excludes editor completions"))
        for tool in [SubscriptionTool.copilot,.antigravity] {
            precondition(SetupCapability.detail(tool.id).contains(quotaNote))
        }
        precondition(SetupCapability.localAction == (zh ? "仅统计本机用量":"Local Usage Only"))
        precondition(RefreshPolicy.manual.resumeHint.contains(zh ? "查找新工具":"Find Tools"))
        precondition(RefreshPolicy.smart.resumeHint.contains(zh ? "自动连接":"automatically"))
        print("PASS local action, CLI coverage, experimental quota and manual resume guidance")
        precondition(AppLanguage.tokens(1)==(zh ? "1 tokens":"1 token"))
        precondition(AppLanguage.tokens(0)=="0 tokens" && AppLanguage.tokens(2)=="2 tokens")
        precondition(PreferencePane.appearance.title==(zh ? "外观":"Appearance"))
        precondition(AppLanguage.count("1","session")=="1 session" && AppLanguage.count("2","session")=="2 sessions")
        precondition(RankKind.project.usageTitle==(zh ? "项目用量":"Usage by project"))
        precondition(RankKind.model.filterTitle==(zh ? "按模型筛选":"Filter by model"))
        precondition(QuotaEntry.remainingText(0.35)==(zh ? "剩 "+menuPercent(0.35):menuPercent(0.35)+" left"))
        let lines=MenuLabel.lines(style:7,usage:"10",quota:nil,showQuota:true,height:22,recent:1)
        precondition(lines.last==(zh ? "会话 1":"1 session"))
        if !scenario.isEmpty {
            try await review(prefs)
            return
        }
        let installation=try TestInstallation([])
        defer {installation.remove()}
        ToolDiscovery.shared=ToolDiscovery(home:installation.home,system:false)
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {accounts.stop()}
        let model=Model(preferences:prefs,accounts:accounts)
        model.chooseRefresh(.manual)
        let noon=calendar.date(from:DateComponents(year:2026,month:12,day:25,hour:12))!
        model.snapshot=try Sample.history(at:noon,count:320,tools:[0,0,1],modelName:"gpt-6.3-astra")
        model.range(0)
        model.ui.net=false
        prefs.set("damaged",forKey:LocalPricing.preferenceKey)
        let damaged=try await model.queryTask(QueryKey(model)).value
        precondition(damaged.cost==nil)
        prefs.removeObject(forKey:LocalPricing.preferenceKey)
        let first=try await model.queryTask(QueryKey(model)).value
        guard let priced=first.cost else {preconditionFailure("Missing offline price")}
        precondition(priced.summary.priced==320 && priced.summary.coverage==1)
        func reconciles(_ values:[PreviewQuery.Cost]) {
            precondition(values.reduce(0){$0+$1.summary.priced}==priced.summary.priced)
            precondition(abs(values.reduce(0.0){$0+$1.summary.knownEquivalent}-priced.summary.knownEquivalent)<1e-8)
        }
        reconciles(first.ranks.models.groups.compactMap{$0.totals.cost})
        reconciles(first.ranks.projects.groups.compactMap{$0.totals.cost})
        reconciles(first.attribution.projects.flatMap{Array($0.modelCosts.values)})
        reconciles(Array(first.toolCosts.values))
        reconciles(first.analytics.groups.compactMap{$0.totals.cost})
        reconciles(first.plots.bars.compactMap{$0.cost})
        let bucket=first.plots.bars.first{$0.amount.count>0}!
        model.ui.filter.toggleTime(bucket.interval,title:bucket.title,origin:first.key.period)
        let hour=try await model.queryTask(QueryKey(model),reusing:first).value
        precondition(hour.cost?.summary.equivalent==bucket.cost?.summary.equivalent)
        precondition(hour.cost!.summary.priced<320)
        reconciles(hour.plots.bars.compactMap{$0.cost})
        for session in hour.plots.sessions {
            precondition(session.cost?.summary.priced==session.amount.count)
        }
        model.ui.filter.clearTime()
        let key=MenuQuery(capture:noon,period:0,client:nil,net:false,privacyEpoch:0)
        let panel=MenuDataset(snapshot:model.snapshot,query:key,pricing:LocalPricing.effective(custom:nil))!
        precondition(panel.insights.estimate?.summary.equivalent==priced.summary.equivalent)
        reconciles(Array(panel.toolCosts.values))
        precondition(!panel.sessions.isEmpty && panel.sessions.allSatisfy{$0.cost?.summary.priced==$0.amount.count})
        let only=MenuQuery(capture:noon,period:0,client:0,net:true,privacyEpoch:0)
        let selected=MenuDataset(snapshot:model.snapshot,query:only,pricing:LocalPricing.effective(custom:nil))!
        reconciles(Array(selected.toolCosts.values))
        model.ui.net=true
        let net=try await model.queryTask(QueryKey(model),reusing:first).value
        precondition(net.cost?.summary.equivalent==priced.summary.equivalent)
        model.ui.filter.client=0
        let scoped=try await model.queryTask(QueryKey(model),reusing:net).value
        precondition(scoped.cost?.summary.priced==214 && scoped.cost!.summary.knownEquivalent<priced.summary.knownEquivalent)
        reconciles(Array(scoped.toolCosts.values))
        precondition(scoped.toolCosts[0]?.summary.equivalent==scoped.cost?.summary.equivalent)
        precondition(scoped.cost?.summary.equivalent==selected.insights.estimate?.summary.equivalent)
        model.privacy=true
        let hidden=try await model.queryTask(QueryKey(model),reusing:scoped).value
        precondition(hidden.cost==nil && prefs.object(forKey:LocalPricing.preferenceKey)==nil)
        precondition(hidden.pricing==nil && hidden.toolCosts.isEmpty && hidden.plots.bars.allSatisfy{$0.cost==nil})
        precondition(hidden.analytics.groups.allSatisfy{$0.totals.cost==nil} && hidden.attribution.projects.allSatisfy{$0.modelCosts.isEmpty})
        model.privacy=false
        model.ui.filter.client=nil
        model.ui.net=false
        try await render(CostDetails(summary:priced.summary,currency:"USD",incomplete:false).padding(18).frame(width:360).background(Color.previewPaper),.light,AppLanguage.active.rawValue+"-price",360,360,fit:true)
        try await render(Overview(model:model),.light,AppLanguage.active.rawValue+"-minimum",1000,593)
        try await checkPriceOptions(model,first,priced,prefs)
        print("PASS model, project, tool, session, trend, menu, time scope, net and privacy")
        model.ui.page = .sessions
        var partial=try Sample.history(at:noon,count:2200,tools:[0,1]).readings
        partial[1].issues=["inaccessible"]
        model.snapshot=Snapshot(partial,now:noon)
        model.range(0)
        let sessions=try await model.queryTask(QueryKey(model)).value
        precondition(sessions.recordedComparison(model)?.totals.complete==true)
        precondition(sessions.recordedComparison(model)?.recordedOnly==true)
        for mode in [1,2] {
            model.ui.appearance=mode
            let view=UsageInsights(model:model,query:sessions).padding(18).frame(width:mode==1 ? 760:620).background(Color.previewPaper)
            try await render(view,model.ui.scheme!,AppLanguage.active.rawValue+"-session-comparison-\(mode)",mode==1 ? 760:620,360,fit:true)
        }
        try await expandedSession(model,at:noon)
        model.ui.page = .overview
        model.snapshot=try Sample.history(at:Date(),count:320,tools:[0,0,1],modelName:"gpt-6.3-astra")
        model.range(0)
        model.ui.reduce=true
        let selection=MenuSelection()
        for mode in [1,2] {
            model.ui.appearance=mode
            let scheme=model.ui.scheme!
            let prefix=AppLanguage.active.rawValue+(mode==1 ? "-light-":"-dark-")
            precondition(ToolDiscovery.shared.installed.isEmpty && !ToolDiscovery.shared.geminiDesktop)
            try await render(SupportedTools().background(Color.previewCanvas),scheme,prefix+"supported",zh ? 490:555,452)
            for page in [PreviewPage.overview,.activity,.project,.model,.sessions] {
                model.ui.page=page
                try await render(Overview(model:model),scheme,prefix+(page == .overview ? "main":page.localizedTitle),mode == 1 ? 1080:1000,740)
            }
            if ProcessInfo.processInfo.environment["TP_LAYOUT"]=="1" {
                model.ui.page = .project
                let ranking=model.ui.projectRanking
                ranking.inspection.table=true
                ranking.showsBreakdown=true
                try await render(Overview(model:model),scheme,prefix+"breakdown",1000,593)
                ranking.showsBreakdown=false
                ranking.order = .cache
                try await render(Overview(model:model),scheme,prefix+"cache-sort",1000,593)
                ranking.order = .cost
                try await render(Overview(model:model),scheme,prefix+"cost-sort",1000,593)
                ranking.order = .total
                let rows=Array(model.snapshot.slice(0,1).prefix(101))
                model.jump(rows:rows,bounds:model.periodRange.bounds,client:nil,
                           title:L("所有工具 · 最近会话","All tools · Recent sessions"),
                           captured:model.snapshot.captured)
                try await render(Overview(model:model).environment(\.previewForceSolid,true),scheme,prefix+"pinned-solid",1000,593)
                model.returnFromReport()
                precondition(model.ui.page == .project && model.ui.report == nil)
            }
            model.ui.page = .overview
            try await render(MenuPanel(model:model,selection:selection,maxHeight:728,firstOpen:false)
                .background(Color.previewPaper),scheme,prefix+"menu",376,728,fit:true)
            for pane in PreferencePane.allCases {
                model.ui.settingsTab=pane.rawValue
                try await render(PreferencesView(model:model),scheme,prefix+"prefs-\(pane.rawValue)",
                                 PreferenceLayout.width,PreferenceLayout.height)
            }
            model.ui.settingsTab=PreferencePane.notifications.rawValue
            let previousQuota=model.quota
            model.quota=false
            try await render(PreferencesView(model:model),scheme,prefix+"notifications-paused",
                             PreferenceLayout.width,PreferenceLayout.height)
            model.quota=previousQuota
            print("PASS \(prefix)four pages with both session views, menu bar and eight settings panes")
        }
    }

    static func expandedSession(_ model:Model,at now:Date) async throws {
        var readings=clients.map{Reading(tool:$0)}
        let decoder=JSONDecoder(),catalog=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        let amounts=[254000,335300,413800,138161]
        for (hour,amount) in amounts.enumerated() {
            let row:[String:Any]=["id":"hour-\(hour)","provider":clients[0],"scope":"synthetic",
                                  "project":"demo","session":"long","date":now.timeIntervalSince1970-Double(4-hour)*3600,
                                  "total":amount+26783865,"cached":26783865,"written":0,"output":65085,"model":"gpt-6.3-astra"]
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:row))
            readings[0].rows.append(MeasureRow(entry,catalog))
            readings[0].total+=entry.total
        }
        readings[0].files=1
        model.snapshot=Snapshot(readings,now:now)
        model.snapshot.names=["demo":"Sample Project"]
        model.ui.net=true
        defer {model.ui.expandedSession=nil;model.ui.net=false}
        let q=try await model.queryTask(QueryKey(model)).value
        let id=q.analytics.groups[0].id
        precondition(q.analytics.inputFindings[id] != nil && q.count.total==amounts.reduce(0,+))
        model.ui.expandedSession=id
        for mode in [1,2] {
            model.ui.appearance=mode
            let wide=mode==2
            let view=ScrollView{SessionAnalysis(model:model,query:q,wide:wide).padding(12)}.background(Color.previewCanvas)
            try await render(view,model.ui.scheme!,AppLanguage.active.rawValue+"-expanded-\(mode)",wide ? 1080:655,730)
        }
    }
    // A clean preference domain, mock providers and mock history only. This
    // opt-in window never enables VoiceOver or changes system preferences.
    static func checkPriceOptions(_ model:Model,_ first:PreviewQuery,_ priced:PreviewQuery.Cost,_ prefs:UserDefaults) async throws {
        let updates=model.priceUpdates
        let prefix=AppLanguage.active.rawValue
        precondition(!updates.automatic && updates.enabled && updates.currency=="USD")
        try await render(PriceSettings(model:model,close:{}),.light,prefix+"-rates",590,510)
        let today=RateInput.day(Date())
        let response=Data(#"{"base":"USD","quote":"CNY","date":"\#(today)","rate":7.0}"#.utf8)
        updates.fetch={ request in
            switch request {
            case .fx("CNY"):return response
            case .catalog:throw URLError(.notConnectedToInternet)
            default:preconditionFailure("Unexpected FX request")
            }
        }
        func settled() async throws {
            for _ in 0..<200 where updates.busy {try await Task.sleep(for:.milliseconds(10))}
            precondition(!updates.busy)
        }
        updates.select("CNY")
        precondition(!updates.busy && updates.quote==nil && updates.source.table()?.currency=="USD")
        updates.refresh()
        try await settled()
        let quote=updates.quote!
        precondition(quote.date==today && quote.code=="CNY" && quote.rate==7 && updates.checked==nil)
        let converted=try await model.queryTask(QueryKey(model),reusing:first).value
        let summary=converted.cost!.summary
        precondition(converted.cost!.inlinePrice.contains("¥") && summary.fx==quote)
        precondition(abs(summary.knownEquivalent-priced.summary.knownEquivalent*7)<1e-8)
        let q=MenuQuery(capture:model.snapshot.captured,period:0,client:nil,net:false,privacyEpoch:0)
        let panel=MenuDataset(snapshot:model.snapshot,query:q,pricing:updates.source.table())!
        precondition(panel.insights.estimate?.summary.equivalent==summary.equivalent && panel.insights.estimate?.currency=="CNY")
        precondition(converted.analytics.groups.allSatisfy{$0.totals.cost?.currency=="CNY"})
        try await render(PriceSettings(model:model,close:{}),.dark,prefix+"-fx",590,510)
        try await render(Overview(model:model),.light,prefix+"-converted",1000,740)
        try await render(CostDetails(summary:summary,currency:"CNY",incomplete:false).padding(18).frame(width:360).background(Color.previewPaper),.light,prefix+"-fx-detail",360,520,fit:true)
        updates.fetch={_ in throw URLError(.timedOut)}
        updates.refresh()
        try await settled()
        precondition(updates.quote==quote && PriceUpdates(prefs).quote==quote)
        updates.select("EUR")
        precondition(updates.quote==nil && updates.source.table()?.currency=="USD")
        let savedStyle=model.ui.barStyle
        let savedPane=model.ui.settingsTab
        updates.setEnabled(false)
        let hidden=try await model.queryTask(QueryKey(model),reusing:converted).value
        precondition(hidden.cost==nil && hidden.toolCosts.isEmpty && hidden.pricing==nil)
        for style in MenuLabel.options.indices {
            model.ui.barStyle=style
            let expected=[5,6].contains(style) ? 1:style
            precondition(model.effectiveMenuStyle==expected && model.ui.barStyle==style)
            if expected==1 {
                let preview=MenuPreview(model:model,height:22)
                precondition(preview.sample==["12.8M"] && preview.missing==["—"])
            }
        }
        model.ui.barStyle=6
        model.ui.settingsTab=PreferencePane.menu.rawValue
        try await render(PreferencesView(model:model),.light,prefix+"-menu-estimates-off",PreferenceLayout.width,PreferenceLayout.height)
        model.ui.settingsTab=savedPane
        updates.refresh()
        precondition(!updates.busy)
        updates.setEnabled(true)
        precondition(model.effectiveMenuStyle==6 && MenuPreview(model:model,height:22).sample.count==2)
        updates.select("USD")
        model.privacy=true
        precondition(MenuPreview(model:model,height:22).sample==["12.8M"])
        model.ui.barStyle=5
        precondition(model.effectiveMenuStyle==5 && MenuPreview(model:model,height:22).sample==["—"])
        model.ui.barStyle=savedStyle
        updates.refresh()
        precondition(!updates.busy)
        model.privacy=false
        precondition(PriceRequest.fx("USD").url==nil && PriceRequest.fx("invalid").url==nil)
        for bad in ["EUR","USD"] {
            do {_=try FXQuote.parse(response,code:bad,now:Date());preconditionFailure("wrong currency")} catch {}
        }
        print("PASS opt-in, no-rate USD fallback, independent FX, menu consistency, offline restart, visibility and privacy")
    }
    static func review(_ prefs:UserDefaults) async throws {
        let installed:[SubscriptionTool]=[.codex,.grok,.copilot]
        let installation=try TestInstallation(installed)
        defer {installation.remove()}
        ToolDiscovery.shared=ToolDiscovery(home:installation.home,system:false)
        let center=AccountCenter(nil,detect:installation.detect,login:{_,_,_ in fatalError()},fetch:{ tool,_ in
            let now=Date()
            let week=OnlineWindow(label:L("周额度","Weekly quota"),remaining:tool == .grok ? 0.08:tool == .codex ? 0.63:0.45,
                                  reset:now.addingTimeInterval(18000),minutes:10080)
            return OnlineReport(plan:nil,identity:"sample",windows:[week],observed:now)
        })
        defer {center.stop()}
        let m=Model(preferences:prefs,accounts:center)
        m.chooseRefresh(.manual)
        m.ui.appearance=1
        m.ui.reduce=true
        m.quota=true
        let selection=MenuSelection()
        let now=Date()
        m.snapshot=try Sample.history(at:now,count:101)
        m.range(0)
        if scenario=="fullscreen" {
            let w=ReadingWindow(contentRect:NSRect(x:0,y:0,width:1000,height:593),
                                styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent=true
            w.collectionBehavior = .fullScreenPrimary
            let host=NSHostingView(rootView:Overview(model:m))
            host.sizingOptions=[]
            w.contentView=host
            w.center()
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            defer {w.orderOut(nil)}
            try await Task.sleep(for:.milliseconds(700))
            guard w.isKeyWindow else {throw CocoaError(.userCancelled)}
            let frame=w.frame
            w.toggleFullScreen(nil)
            try await Task.sleep(for:.milliseconds(1700))
            let full=w.styleMask.contains(.fullScreen) && w.frame.width>frame.width
            if full {
                host.layoutSubtreeIfNeeded()
                let image=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
                host.cacheDisplay(in:host.bounds,to:image)
                try image.representation(using:.jpeg,properties:[.compressionFactor:0.9])!.write(to:Sample.out.appendingPathComponent("fullscreen.jpg"))
                try Sample.composite(w,"fullscreen")
            }
            if w.styleMask.contains(.fullScreen) {w.toggleFullScreen(nil)}
            try await Task.sleep(for:.milliseconds(1600))
            precondition(full && !w.styleMask.contains(.fullScreen) && w.frame.size==frame.size)
            print("PASS native full screen and restored window size")
            return
        }
        if scenario=="keyboard" {
            let w=ReadingWindow(contentRect:NSRect(x:0,y:0,width:1000,height:593),styleMask:.borderless,backing:.buffered,defer:false)
            let host=NSHostingView(rootView:Overview(model:m))
            host.sizingOptions=[]
            w.contentView=host
            w.center()
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            defer {w.orderOut(nil)}
            try await Task.sleep(for:.milliseconds(650))
            func type(_ key:String,_ code:UInt16,_ modifiers:NSEvent.ModifierFlags=[]) async throws {
                guard w.isKeyWindow else {throw CocoaError(.userCancelled)}
                for kind in [NSEvent.EventType.keyDown,.keyUp] {
                    let e=NSEvent.keyEvent(with:kind,location:.zero,modifierFlags:modifiers,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                    if kind == .keyDown && modifiers.contains(.command) && w.performKeyEquivalent(with:e) {continue}
                    w.sendEvent(e)
                }
                try await Task.sleep(for:.milliseconds(360))
            }
            try await type("f",3,.command)
            print("Search shortcut",m.ui.page,m.ui.searchFocused)
            precondition(m.ui.page == .activity && m.ui.searchFocused)
            try await type("p",35)
            precondition(m.search=="p")
            try await type("\u{1b}",53)
            print("Escape cleared query",m.search.isEmpty,m.ui.searchFocused)
            precondition(m.search.isEmpty && m.ui.searchFocused)
            try await type("\u{1b}",53)
            precondition(!m.ui.searchFocused && m.ui.page == .activity)
            print("PASS Command-F, typing, Escape clears search, second Escape leaves search")
            return
        }
        if scenario=="active" || scenario=="extra" {
            m.ui.appearance=2
            m.ui.settingsTab=PreferencePane.allCases.first!.rawValue
            for variant in (scenario=="active" ? ["active"]:["inactive","contrast","solid"]) {
                m.ui.page = .activity
                try await render(Overview(model:m).environment(\.previewForceSolid,variant=="solid"),.dark,variant+"-activity",1000,593)
                try await render(PreferencesView(model:m).environment(\.previewForceSolid,variant=="solid"),.dark,variant+"-prefs",PreferenceLayout.width,PreferenceLayout.height)
            }
            if scenario=="active" {return}
            m.ui.appearance=1
            m.ui.page = .overview
            let sample=calendar.date(bySettingHour:14,minute:32,second:0,of:now)!
            m.snapshot=try Sample.history(at:sample,count:101,tools:[0],sampleShare:true)
            let q=try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames)
            precondition(q.matches.count==101 && q.count.total==14994 && q.plots.sessions.first?.amount.value==756)
            try await render(Overview(model:m),.light,"share",1120,760)
            m.ui.net=true
            let net=try PreviewQuery(key:QueryKey(m),snapshot:m.snapshot,offset:m.offset,report:nil,names:m.visibleNames)
            precondition(net.matches.count==101 && net.count.total==14489 && net.plots.sessions.first?.amount.value==736)
            try await render(Overview(model:m),.light,"net",1120,760)
            m.ui.net=false
            let newYear=calendar.date(from:DateComponents(year:2026,month:1,day:2,hour:14))!
            m.snapshot=try Sample.history(at:newYear,count:101,tools:[0,1,2,3,4],modelName:"sample-inference-model-research-long-context-2026-preview-0123456789")
            m.range(1)
            precondition(m.periodRange.caption.contains("2025") && m.periodRange.caption.contains("2026"))
            m.ui.page = .model
            try await render(Overview(model:m),.light,"narrow",1000,593)
            try await render(Overview(model:m),.light,"wide",1360,840)
            m.snapshot=try Sample.history(at:now,count:101)
            m.range(0)
            var book=SubscriptionBook(prefs)
            precondition(book.set(ManualSubscription(price:"20",currency:"USD",cadence:.monthly,renewal:now)!,for:0))
            m.ui.settingsTab=PreferencePane.subscriptions.rawValue
            m.ui.reviewingSubscription=0
            try await render(PreferencesView(model:m),.light,"review",PreferenceLayout.width,PreferenceLayout.height)
            m.ui.reviewingSubscription=nil
            m.ui.showingSpending=true
            try await render(PreferencesView(model:m),.light,"spending",PreferenceLayout.width,PreferenceLayout.height)
            m.ui.showingSpending=false
        }
        m.ui.page = .overview
        m.snapshot=try Sample.history(at:Date(),count:85,tools:[0,2,6])
        m.range(0)
        for t in installed {center.connect(t)}
        for _ in 0..<200 where center.states.values.contains(where:{$0.busy}) {try await Task.sleep(for:.milliseconds(20))}
        precondition(installed.allSatisfy{center.state($0).reply != nil})
        try await render(MenuPanel(model:m,selection:selection,maxHeight:728,firstOpen:false)
            .background(Color.previewPaper),.light,"quota",376,728,fit:true)
        print("PASS isolated "+scenario+" fixture")
    }

    static func render<V:View>(_ view:V,_ scheme:ColorScheme,_ name:String,
                               _ width:CGFloat,_ height:CGFloat,fit:Bool=false) async throws {
        let frame=NSRect(x:0,y:0,width:width,height:height)
        let window=ReadingWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let strong=name.hasSuffix("pinned-solid") || name.hasPrefix("contrast-")
        window.appearance=NSAppearance(named:strong ? (scheme == .light ? .accessibilityHighContrastAqua:.accessibilityHighContrastDarkAqua) : (scheme == .light ? .aqua:.darkAqua))
        let host=NSHostingView(rootView:view.environment(\.locale,AppLanguage.locale).environment(\.colorScheme,scheme))
        if !fit {host.sizingOptions=[]}
        window.contentView=host
        if scenario=="reader" || scenario=="active" {
            window.title="Touken · 模拟数据"
            window.center()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {window.orderBack(nil)}
        defer {window.orderOut(nil);window.contentView=nil}
        try await Task.sleep(for:.milliseconds(name.contains("prefs") ? 95:340))
        if fit {
            let size=host.fittingSize
            precondition(size.width<=width && size.height<=height && size.height>250,"\(name): \(size)")
            window.setContentSize(size)
            try await Task.sleep(for:.milliseconds(100))
        }
        host.layoutSubtreeIfNeeded()
        precondition(host.bounds.width==width && host.bounds.height<=height)
        if name.hasSuffix("-supported") {
            // All nine supported tools and the web-only link fit together
            // at the normal popover size, even with the longer English rows.
            func clipped(_ view:NSView)->Bool {
                if let scroll=view as? NSScrollView,let doc=scroll.documentView {
                    return doc.bounds.height>scroll.documentVisibleRect.height+1
                }
                return view.subviews.contains(where:clipped)
            }
            precondition(!clipped(host),"Supported tools require scrolling at the default size")
        }
        let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:bitmap)
        let data=bitmap.representation(using:.png,properties:[:])!
        precondition(data.count>4000)
        try data.write(to:Sample.out.appendingPathComponent(name+".png"))
        try Sample.composite(window,name)
        if scenario=="active" || scenario=="reader" {
            precondition(window.isKeyWindow && NSApp.isActive,"Expected an active test window")
            print("KEY",name,window.windowNumber)
        }
        if scenario=="reader" {
            let ready=Sample.out.appendingPathComponent("ready")
            try Data(String(window.windowNumber).utf8).write(to:ready)
            defer {try? FileManager.default.removeItem(at:ready)}
            for _ in 0..<1200 where FileManager.default.fileExists(atPath:ready.path) {
                try await Task.sleep(for:.milliseconds(100))
            }
        }
    }
}
