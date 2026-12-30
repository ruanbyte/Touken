import AppKit
import SwiftUI
import Observation

/// Install once. The controller, its item, and the observation of the source model
/// outlive the main window. Opening or closing the popover never starts a reader.
struct MenuHost: View {
    let model: Model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true).onAppear {
            MenuController.shared.install(model) {
                openWindow(id: "overview",value:"main")
                NSApp.activate()
                NSApp.windows.first { $0.identifier?.rawValue == "overview" }?.makeKeyAndOrderFront(nil)
            }
        }
    }
}

@Observable final class MenuSelection {
    var tool: Int?
    var period = 0
    var pinned = false
    var choosing = false
    var replacing: Int?
    var search = ""
    func doneChoosing() {
        choosing = false
        replacing = nil
        search = ""
    }
    func dismiss() {
        doneChoosing()
        pinned = false
    }
}

/// The system supplies the template tint on both light and dark menu bars.
/// Drawing both rows in a single fixed-height template avoids AppKit laying
/// out a multiline button title with paragraph leading in a 22-point bar.
struct MenuLabel: Equatable {
    let lines: [String]
    let help: String
    let height: CGFloat
    // Persisted indexes 0...4 predate the cost and session choices.
    static let options=[L("仅图标","Icon only"),L("今日用量","Today’s usage"),L("最低剩余额度","Lowest remaining quota"),L("用量和额度（单行）","Usage and quota (one line)"),L("用量和额度（双行）","Usage and quota (two lines)"),
                        L("今日 API 费用估算","Today’s estimated API cost"),L("用量和 API 费用估算","Usage and estimated API cost"),L("用量和近期会话","Usage and recent sessions")]

    static func quotaText(current:[AllowanceValue],threshold:Int=0) -> String? {
        current.filter(\.verifiedAccount).map(\.remaining).min().map {QuotaEntry.percent($0,threshold:threshold)}
    }

    static func lines(style: Int, usage: String, quota: String?, showQuota: Bool, height: CGFloat,
                      price:String?=nil,recent:Int?=nil) -> [String] {
        func pair(_ second:String?)->[String] {
            guard let second else {return [usage]}
            if usage == "—" {return [second]}
            return height>=22 ? [usage,second]:[usage+" · "+second]
        }
        switch style {
        case 0: return []
        case 1: return [usage]
        case 2: return showQuota ? [quota ?? "—"] : []
        case 5: return [price ?? "—"]
        case 6: return pair(price)
        case 7: return pair(recent.map{L("会话 "+$0.formatted(),AppLanguage.count($0.formatted(),"session"))})
        default:
            guard showQuota, let quota else { return [usage] }
            if usage == "—" {return [quota]}
            return style == 4 && height >= 22 ? [usage, quota] : [usage + " · " + quota]
        }
    }
    @MainActor func template() -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: lines.count > 1 ? 12 : 13,
                                                    weight: lines.count > 1 ? .medium : .regular)
        let labels = lines.map { text in
            let label=NSMutableAttributedString(string:text,attributes:[.font:font,.foregroundColor:NSColor.black])
            // A CJK prefix has taller glyphs than the figures. Give it room
            // inside the second 11-point line without shrinking the numbers.
            if lines.count == 2 {
                let prefix=String(text.prefix(while:{$0.isLetter && !$0.isASCII}))
                if !prefix.isEmpty {
                    label.addAttribute(.font,value:NSFont.systemFont(ofSize:10,weight:.medium),
                                       range:NSRange(location:0,length:prefix.utf16.count))
                }
            }
            return label
        }
        let textWidth = ceil(labels.map { $0.size().width }.max() ?? 0)
        let width: CGFloat = 16 + (lines.isEmpty ? 0 : 5 + textWidth)
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { bounds in
            let mid = bounds.midY
            ToukenBrand.drawMenuMark(midY:mid)
            for (index,label) in labels.enumerated() {
                let center = mid + (labels.count == 1 ? 0 : (index == 0 ? 5.5 : -5.5))
                let baseline = center - font.capHeight/2
                let start = 21 + (textWidth - label.size().width)/2
                // Use a baseline rather than an attributed-string bounding box.
                let line = CTLineCreateWithAttributedString(label)
                if let cg = NSGraphicsContext.current?.cgContext {
                    cg.saveGState()
                    cg.textMatrix = .identity
                    cg.textPosition = CGPoint(x:start, y:baseline)
                    CTLineDraw(line, cg)
                    cg.restoreGState()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor final class MenuController: NSObject, NSPopoverDelegate {
    static let shared = MenuController()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let selection = MenuSelection()
    var isShown: Bool {popover.isShown}
    var isPinned: Bool {selection.pinned}
    var clock: () -> Date = Date.init
    private var model: Model?
    private var openWindow: () -> Void = {}
    private var deadline: Timer?
    private var keyMonitor: Any?
    private(set) var lastLabel: MenuLabel?
    private struct PriceKey:Equatable {
        let source:ObjectIdentifier,revision:Int,epoch:Int,day:Date,future:Int,readings:[UUID],incomplete:Bool
    }
    private var priceKey:PriceKey?
    private var priceTask:Task<Void,Never>?
    private var priceText:String?
    // Pricing can include thousands of date bands. Do it off the main
    // thread only for users who chose an amount in the status item.
    private func price(_ model:Model,rows:[Event],enabled:Bool,incomplete:Bool)->String? {
        let key=enabled && !model.privacy && !rows.isEmpty ?
            PriceKey(source:ObjectIdentifier(model),revision:model.estimateRevision,epoch:model.ui.privacyEpoch,
                     day:calendar.startOfDay(for:model.snapshot.captured),future:model.snapshot.futureRowCount,
                     readings:model.snapshot.readings.map(\.revision),incomplete:incomplete):nil
        guard priceKey != key else {return priceText}
        priceTask?.cancel()
        priceTask=nil;priceKey=key;priceText=nil
        guard let key else {return nil}
        let prices=model.priceUpdates.source
        let worker=Task.detached(priority:.utility) {
            MenuInsights.compactPrice(rows,pricing:prices.table(),incomplete:incomplete)
        }
        priceTask=Task { [weak self] in
            let value=await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
            guard !Task.isCancelled,let self,self.priceKey==key else {return}
            self.priceText=value
            self.refresh()
        }
        return nil
    }
    private(set) var quotaHistory=QuotaHistory()
    private var observed = false
    private var appeared = false
    private lazy var quotaStrip=FloatingQuotaController { [weak self] tool in
        self?.showSettings(.accounts,account:tool)
    }

    func install(_ source: Model, show: @escaping () -> Void) {
        openWindow = show
        guard model !== source else {refresh(); return}
        quotaHistory=QuotaHistory()
        model = source
        popover.delegate = self
        popover.animates = false
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleNone
        item.button?.setAccessibilityIdentifier("preview.status")
        if !observed {
            observed = true
            let center = NotificationCenter.default
            for change in [NSApplication.didChangeScreenParametersNotification, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
                center.addObserver(self,selector:#selector(environmentChanged),name:change,object:nil)
            }
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wokeUp),
                                                               name:NSWorkspace.didWakeNotification,object:nil)
        }
        MacMenuPreferences.shared.install()
        observe(source)
    }

    @objc private func wokeUp() {
        let now=clock()
        QuotaAlerts.shared.requireFreshReadings(at:now)
        MacMenuPreferences.shared.requireFreshReadings(at:now)
        environmentChanged()
    }
    @objc private func environmentChanged(_ change:Notification? = nil) {
        // AppKit can remove an anchor while switching screens or spaces.
        if isShown { close() }
        if let model,model.connected,change?.name != .NSSystemTimeZoneDidChange || model.refreshPolicy != .manual {
            model.accounts.refreshDue()
        }
        refresh()
    }

    private func observe(_ source: Model) {
        withObservationTracking {
            _ = source.snapshot
            _ = source.quota
            _ = source.accounts.states
            _ = source.paused
            _ = source.loading
            _ = source.waiting
            _ = MacMenuPreferences.shared.threshold
            _ = QuotaAlerts.shared.revision
            _ = source.privacy
            _ = source.clearing
            _ = source.ui.net
            _ = source.ui.barStyle
            _ = source.estimateRevision
            _ = source.spending.book
            _ = source.ui.scheme
            _ = source.ui.slots
            _ = source.ui.floatingQuota
            _ = source.accounts.requestsPaused
            _ = source.rules.allSuspended
            _ = source.readingBlocked
            _ = source.refreshPolicy
            for service in ProviderAccess.Service.allCases {_ = source.accounts.providers.state(service)}
        } onChange: { [weak self, weak source] in
            Task { @MainActor in
                guard let self, let source, source === self.model else {return}
                self.observe(source)
            }
        }
        source.priceUpdates.schedule()
        refresh()
    }

    func refresh() {
        guard let model else {return}
        let now=clock(), snapshot=model.snapshot
        QuotaAlerts.shared.refresh(model,now:now)
        MacMenuPreferences.shared.notifyIfNeeded(model,now:now)
        guard let button=item.button else {return}
        model.spending.refresh(model,now:now)
        // A scan can temporarily remove a provider, even while the popover
        // is closed. Only the user can widen a local usage filter.
        if !model.connected {selection.tool=nil; selection.doneChoosing()}
        let today = snapshot.usesCurrentZone && snapshot.captured<=now && calendar.isDate(snapshot.captured, inSameDayAs: now)
        let verified=model.verifiedAllowances(at:now)
        let windows=verified.map(\.value)
        quotaHistory.observe(model.clearing || model.privacy || model.readingBlocked ? []:verified,at:now)
        let rows = today ? snapshot.slice(0,1) : []
        // Snapshots are sorted newest first. Reuse the day projection rather
        // than allocating a second copy for every change of appearance.
        let hasFuture = rows.first.map { $0.row.date > snapshot.captured } ?? false
        let eligible=hasFuture ? rows.filter { $0.row.date <= snapshot.captured } : rows
        let value = UsageSum(eligible,net:model.ui.net)
        let style = model.effectiveMenuStyle
        let paused=model.rules.allSuspended != nil
        let localOff=model.menuLocalOff
        let display=today && model.connected && !model.clearing && !model.readingBlocked && !paused && !localOff
        let gap=style>=5 && model.menuGap(nil,in:PeriodRange(index:0,end:now).bounds,at:snapshot.captured)
        let amount=price(model,rows:eligible,enabled:display && (style==5 || style==6),incomplete:gap)
        var count:Int?
        let recentEnd=snapshot.captured.addingTimeInterval(900)
        if style==7,display,!gap,now<recentEnd {
            let bounds=MenuInsights.activityBounds(ending:snapshot.captured)
            let ids=Set(eligible.prefix(while:{bounds.contains($0.row.date)}).filter(MenuInsights.qualifies).compactMap(\.conversation))
            if !ids.isEmpty {count=ids.count}
        }
        let incomplete = model.sourceIncomplete(client:nil,bounds:PeriodRange(index:0,end:now).bounds)
        let visible = value.count>0 && value.complete && !incomplete
        // A failed reader does not erase measured records from another one.
        // Qualify the total in the tooltip and panel, never invent a zero.
        let usage = display && value.known>0 ? short(value.total) : "—"
        let usageDescription:String
        if paused {usageDescription=L("已暂停读取和查询","Usage and quota checks paused")}
        else if model.readingBlocked {usageDescription=L("已停止读取","Tracking stopped")}
        else if model.clearing {usageDescription=L("正在清除数据","Clearing data")}
        else if localOff {usageDescription=MenuReadStatus(model,client:nil,now:now).empty}
        else if !today {usageDescription=L("本机用量截至 ","Local usage as of ")+menuTime(snapshot.captured,date:true,reference:now)}
        else if visible {usageDescription=value.exact}
        else if value.known>0 {usageDescription=L("仅统计已读取的记录 · ","Available records only · ")+value.exact}
        else if value.count>0 && value.known==0 {usageDescription=value.exact}
        else {usageDescription=MenuReadStatus(model,client:nil,now:now,incomplete:incomplete).empty}
        var tip = model.connected ? L("今日全部工具 · ","All tools today · ") + model.ui.basis + " · " + usageDescription : L("尚未连接","Not connected")
        if model.connected,let hidden=model.menuHiddenChecks {tip+="\n"+hidden}
        if display,style==5 || style==6 {
            if let amount {tip+=L("\n今日 API 费用估算 ","\nToday’s estimated API cost · ")+amount+L(" · 按本机价表计算，不代表实际付款。"," · Based on local rates. Actual spending may differ.")}
            if amount != nil,let quote=model.priceUpdates.quote {tip+="\n"+quote.detail}
            if amount==nil {tip+=model.privacy ? L("\n已隐藏 API 费用估算","\nAPI estimate hidden"):L("\n暂无可估算金额，请检查用量与模型单价。","\nNo estimate available. Check your usage and model rates.")}
        }
        if let count {
            let bounds=MenuInsights.activityBounds(ending:snapshot.captured)
            tip+="\n"+MenuInsights.activityLabel(bounds,ending:snapshot.captured,count:count)
        }
        if model.quota && model.connected && (2...4).contains(style) {
            if let low=windows.first {
                let reset=low.reset.map{menuResetTime($0,relativeTo:now)} ?? L("重置时间未知","Reset time unknown")
                let amount=QuotaEntry(value:low).status
                tip += "\n"+[L("最低剩余额度","Lowest remaining quota"),quotaTitle(low.client),low.period,amount,reset].joined(separator:" · ")
                tip += L("\n在线更新 · ","\nOnline update · ")+menuTime(low.observed,date:true,reference:now)
            }
            for group in QuotaGroup.grouped(QuotaEntry.ordered(windows)) {
                tip += "\n" + quotaTitle(group.id) + " · " + model.quotaSource(group.id)
                for entry in group.periods {
                    let w=entry.value
                    tip += "\n  " + w.period
                    tip += " · " + entry.status
                    tip += w.reset.map{" · "+menuResetTime($0,relativeTo:now)} ?? L(" · 重置时间未知"," · Reset time unknown")
                }
            }
        }
        let height = max(16,min(24,floor(NSStatusBar.system.thickness)))
        let lines = model.connected ? MenuLabel.lines(style:style,usage:usage,
                        quota:windows.first.map {QuotaEntry(value:$0).percentage},showQuota:model.quota,height:height,
                        price:amount,recent:count) : []
        let label = MenuLabel(lines:lines, help:tip, height:height)
        if label != lastLabel {
            if label.lines != lastLabel?.lines || label.height != lastLabel?.height {button.image=label.template()}
            button.toolTip = tip
            button.setAccessibilityLabel(ToukenBrand.name + " · " + tip)
            lastLabel=label
        }
        popover.appearance = model.ui.scheme.flatMap {NSAppearance(named:$0 == .dark ? .darkAqua : .aqua)}
        // Invalidate stale labels even when no new records arrive and both
        // windows are closed. Never extend validity on a re-render.
        let tomorrow=calendar.date(byAdding:.day,value:1,to:calendar.startOfDay(for:now))!
        let stripDeadline=quotaStrip.update(model,now:now)
        MacMenuPreferences.shared.floatingStatus=quotaStrip.status(for:model)
        let quotaDeadline=model.quota ? model.accounts.quotaDisplayDeadline(verified,at:now):nil
        let next=min(tomorrow,stripDeadline ?? .distantFuture,quotaDeadline ?? .distantFuture,
                     model.spending.nextEvent ?? .distantFuture,count != nil ? recentEnd:.distantFuture)
        if let current=deadline, current.isValid, model.connected,
           abs(current.fireDate.timeIntervalSinceNow-next.timeIntervalSince(now)) < 0.02 {return}
        deadline?.invalidate()
        deadline=nil
        if model.connected, next>now {
            let timer=Timer(timeInterval:next.timeIntervalSince(now), target:self, selector:#selector(expired),userInfo:nil,repeats:false)
            RunLoop.main.add(timer,forMode:.common)
            deadline=timer
        }
    }
    @objc private func expired() {refresh()}

    @objc func toggle() {
        if isShown {close(); return}
        guard let model, let button=item.button else {return}
        refresh()
        let screen=button.window?.screen ?? NSScreen.main
        let height=max(180,(screen?.visibleFrame.height ?? 720)-36)
        let content=MenuPanel(model:model, selection:selection, maxHeight:height, firstOpen:!appeared)
        let host=NSHostingController(rootView:content)
        host.sizingOptions = [.preferredContentSize]
        popover.behavior = .transient
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        guard isShown else {popover.contentViewController=nil; return}
        if !model.snapshot.isEmpty {appeared=true}
        button.highlight(true)
        host.view.window?.makeKey()
        keyMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard event.keyCode==53, let self, self.isShown,
                  event.window === self.popover.contentViewController?.view.window else {return event}
            self.escape()
            return nil
        }
    }
    func escape() {
        if selection.choosing {selection.doneChoosing()} else {close()}
    }
    func pin() {
        guard isShown else {return}
        selection.pinned.toggle()
        popover.behavior = selection.pinned ? .applicationDefined : .transient
    }
    func close() {
        if isShown {popover.close()}
    }
    func popoverShouldClose(_ popover: NSPopover) -> Bool { !selection.pinned }
    func popoverDidClose(_ notification: Notification) {
        if let keyMonitor {NSEvent.removeMonitor(keyMonitor); self.keyMonitor=nil}
        item.button?.highlight(false)
        selection.dismiss()
        popover.contentViewController = nil
    }
    func showDetection() {
        showMain { source in
            guard !source.settings else {return}
            if let workspace=source.activeDetection,workspace.session.active {workspace.backToSession()}
            source.openDetection()
        }
    }
    func showSettings(_ pane:PreferencePane, account:Int?=nil) {
        showMain(settings:true) { source in
            source.ui.settingsTab=pane.rawValue
            if pane == .accounts {source.ui.accountSelection=account}
        }
    }
    var hasNestedEditor:Bool {
        NSApp.windows.contains {
            $0.identifier?.rawValue.hasPrefix("overview")==true && $0.attachedSheet?.attachedSheet != nil
        }
    }
    func navigationLocked(_ source:Model)->Bool {
        source.ui.recordDetail != nil || source.settingsLocked || hasNestedEditor
    }
    func showMain(settings: Bool=false, navigate:(Model)->Void = {_ in}) {
        // Never dismiss an editor to open a menu report. This also protects
        // nested sheets such as the project group and exclusion editors.
        let allowed = model.map{!navigationLocked($0)} ?? false
        if allowed,let model {navigate(model)}
        close()
        openWindow()
        if allowed && settings {model?.settings=true}
    }
}
