import SwiftUI
import ServiceManagement
import UserNotifications
import Carbon.HIToolbox
import CryptoKit

// Keep opaque item IDs, reset boundaries and configured thresholds only.
// Existing date dictionaries remain readable on upgrade and rollback.
struct MenuAlertLedger {
    static let key="menuAlertCycles"
    static let levelsKey="menuAlertSentLevels"
    var sent:[String:Date]
    private var levels:[String:Int]
    init(_ saved:[String:Date]=[:],levels:[String:Int]=[:]) {
        sent=saved
        self.levels=levels.filter{saved[$0.key] != nil && AlertRules.levels.contains($0.value)}
    }
    func save(to prefs:UserDefaults) {
        prefs.set(sent,forKey:Self.key)
        prefs.set(levels,forKey:Self.levelsKey)
    }
    struct Alert {
        let id:String, item:String, title:String, reset:Date, remaining:Double, level:Int
        let started:Date
        func notificationLine(at now:Date)->String {
            title+" · "+QuotaEntry.lowText(remaining)+" · "+menuResetTime(reset,relativeTo:now)
        }
    }
    // One opaque token binds navigation and deduplication to the exact
    // issuer, account, meter and reset. No account IDs enter notifications.
    private static func digest(_ binding:VerifiedAllowance.Key,_ reset:Date,legacy:[String]?=nil)->String {
        let parts=legacy ?? ["meter-v2",binding.meter.identifier]
        let key=([binding.issuer.executable,binding.account]+parts+[String(Int(reset.timeIntervalSince1970))]).joined(separator:"\u{0}")
        return Data(SHA256.hash(data:Data(key.utf8))).base64EncodedString()
    }
    // Keep separately granted Go readings out of the shared minimum and forecasts.
    struct Reading {
        let value:AllowanceValue
        let title:String
        let started:Date
        private let key:VerifiedAllowance.Key?
        init(_ official:VerifiedAllowance,started:Date?=nil) {
            value=official.value
            title=official.key.issuer.title
            self.started=started ?? official.value.observed
            key=official.key
        }
        init(go:AllowanceValue,started:Date?=nil) {
            value=go
            title=L("OpenCode Go（单独授权）","OpenCode Go (separate account)")
            self.started=started ?? go.observed
            key=nil
        }
        var cycle:String? {
            guard value.verifiedAccount,let reset=value.reset,reset<=Date.distantFuture,reset>=Date.distantPast else {return nil}
            if let key {return digest(key,reset)}
            guard !value.alertID.isEmpty else {return nil}
            let raw="go|"+value.alertID+"|"+String(Int(reset.timeIntervalSince1970))
            return Data(SHA256.hash(data:Data(raw.utf8))).base64EncodedString()
        }
        // Recompute the old digest at the saved boundary, not just at the
        // possibly corrected boundary in today's provider response.
        func legacyIDs(at reset:Date)->[String] {
            guard let binding=key else {return []}
            // Legacy keys used the Chinese display name and duration.
            var legacy=[(value.period,value.minutes)]
            switch binding.meter {
            case .credit: legacy += [("积分额度",0),("周额度",10080),("月额度",0)]
            case .onDemand: legacy.append(("按需用量上限",0))
            case .monthly: legacy.append(("月额度",0))
            case .copilot(let category):
                let names=["premium_interactions":"高级请求","chat":"聊天","completions":"代码补全"]
                if let name=names[category] {legacy.append((name,0))}
            case .codex(let minutes):
                let name=minutes==10080 ? "周额度" : minutes%1440==0 ? "\(minutes/1440) 天额度" :
                    minutes%60==0 ? "\(minutes/60) 小时额度" : "\(minutes) 分钟额度"
                legacy.append((name,minutes))
            case .named:break
            }
            return [digest(binding,reset)]+legacy.map {digest(binding,reset,legacy:[$0.0,String($0.1)])}
        }
    }
    @MainActor static func readings(_ model:Model,at now:Date,forDeliveryAfter cutoff:Date?=nil)->[Reading] {
        guard model.quota,!model.accounts.requestsPaused,!model.readingBlocked,!model.clearing else {return []}
        // A pre-sleep or hidden check can finish later. Only delivery needs a new
        // check; a click may still locate the same verified account and cycle.
        func eligible(_ busy:Bool,_ started:Date?)->Bool {
            guard let cutoff else {return true}
            guard !busy,let started else {return false}
            return started>cutoff && started<=now
        }
        let official=model.verifiedAllowances(at:now).compactMap { quota -> Reading? in
            let state=model.accounts.state(quota.key.issuer)
            guard eligible(state.busy,state.lastAttempt) else {return nil}
            return Reading(quota,started:state.lastAttempt)
        }
        let go=model.accounts.providers.state(.go)
        guard eligible(go.busy,go.alertStart) else {return official}
        return official + model.goAlertReadings(at:now).map{Reading(go:$0.value,started:go.alertStart)}
    }
    static func target(_ id:String,in current:[VerifiedAllowance])->AllowanceValue? {
        current.first{Reading($0).cycle==id}?.value
    }
    static func selected(_ requested:[String],from readings:[Reading])->Reading? {
        readings.filter{item in item.cycle.map{requested.contains($0)} ?? false}
            .min{$0.value.remaining<$1.value.remaining}
    }
    mutating func candidates(_ tool:SubscriptionTool, state s:OnlineState,
                             threshold:Int, now:Date) -> [Alert] {
        candidates(VerifiedAllowance.current([.init(tool,state:s)],at:now),threshold:threshold,now:now)
    }
    mutating func candidates(_ readings:[VerifiedAllowance],threshold:Int,now:Date)->[Alert] {
        candidates(readings.map{Reading($0)},now:now){ _ in threshold }
    }
    func hasAlerted(_ value:AllowanceValue,at now:Date)->Bool {
        !value.alertID.isEmpty && sent["item."+value.alertID] != nil
    }
    mutating func record(_ alerts:[Alert]) {
        for alert in alerts {
            sent[alert.item]=alert.reset
            levels[alert.item]=alert.level
        }
    }
    mutating func forget(_ alert:Alert) {
        sent[alert.item]=nil
        levels[alert.item]=nil
    }
    // Migrate matching pre-item digests once. If left behind they could
    // suppress a legitimate second alert after an early refill.
    private mutating func migrate(_ reading:Reading,item:String,hash:String)->Date? {
        var prior=sent[item]
        if item != hash,let exact=sent.removeValue(forKey:hash) {prior=prior ?? exact}
        let legacy=sent.filter{!$0.key.hasPrefix("item.") && $0.key != item}
        for date in Set(legacy.values) {
            for id in reading.legacyIDs(at:date) where legacy[id]==date {
                sent[id]=nil
                prior=prior ?? date
            }
        }
        return prior
    }
    mutating func candidates(_ readings:[Reading],now:Date,threshold:(AllowanceValue)->Int)->[Alert] {
        readings.compactMap { reading in
            let w=reading.value,limit=threshold(w)
            guard (1...100).contains(limit),let reset=w.reset,reset>now,let hash=reading.cycle,
                  w.observed<=now,now.timeIntervalSince(w.observed)<300,(0...1).contains(w.remaining) else {return nil}
            let item=w.alertID.isEmpty ? hash:"item."+w.alertID
            if let prior=migrate(reading,item:item,hash:hash) {
                sent[item]=AlertCycle.boundary(after:prior,notifiedAtLevel:levels[item],value:w,reset:reset,level:limit)
                if sent[item]==nil {levels[item]=nil}
                return nil
            }
            guard QuotaEntry(value:w).isLow(threshold:limit) else {return nil}
            return Alert(id:hash,item:item,title:reading.title+" · "+w.period,reset:reset,remaining:w.remaining,
                         level:limit,started:reading.started)
        }
    }
}

enum MenuShortcut:Int,CaseIterable {
    case off, optionCommand, shiftCommand
    var title:String {
        switch self {
        case .off:return L("关闭","Off")
        case .optionCommand:return "⌃⌥⌘T"
        case .shiftCommand:return "⌃⇧⌘T"
        }
    }
    var modifiers:UInt32 {
        UInt32(cmdKey | controlKey | (self == .optionCommand ? optionKey : shiftKey))
    }
}

// The system delivers only the explicitly registered combination. No event
// tap or accessibility permission is needed.
private final class MenuHotKey {
    private var ref:EventHotKeyRef?
    private var handler:EventHandlerRef?
    private static let signature:OSType=0x54505657
    func apply(_ choice:MenuShortcut)->Bool {
        if let ref {
            guard UnregisterEventHotKey(ref)==noErr else {return false}
            self.ref=nil
        }
        guard choice != .off else {return true}
        if handler==nil {
            var kind=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
            let code=InstallEventHandler(GetApplicationEventTarget(),{_,event,_ in
                var id=EventHotKeyID()
                guard GetEventParameter(event,EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID),nil,
                                        MemoryLayout<EventHotKeyID>.size,nil,&id)==noErr,
                      id.signature==MenuHotKey.signature,id.id==1 else {return OSStatus(eventNotHandledErr)}
                Task { @MainActor in MenuController.shared.showMain() }
                return noErr
            },1,&kind,nil,&handler)
            guard code==noErr else {return false}
        }
        return RegisterEventHotKey(UInt32(kVK_ANSI_T),choice.modifiers,EventHotKeyID(signature:Self.signature,id:1),
                                   GetApplicationEventTarget(),0,&ref)==noErr
    }
}

@MainActor @Observable final class MacMenuPreferences:NSObject, UNUserNotificationCenterDelegate {
    static let shared=MacMenuPreferences()
    // Only install() connects a running app to the Mac's real login item.
    struct LoginItem {
        let status:()->SMAppService.Status
        let change:@MainActor (Bool) async throws->Void
    }
    @ObservationIgnored private var loginItem:LoginItem?
    init(loginItem:LoginItem?=nil) {
        self.loginItem=loginItem
        super.init()
    }
    private var prefs=UserDefaults.standard
    struct Delivery {
        let permission:@MainActor () async->UNAuthorizationStatus
        let submit:@MainActor (UNNotificationRequest) async throws->Void
        let cancel:@MainActor (String)->Void
    }
    @ObservationIgnored private var delivery:Delivery?
    private func restoreAlerts() {
        let saved=prefs.dictionary(forKey:MenuAlertLedger.key) as? [String:Date] ?? [:]
        ledger=MenuAlertLedger(saved.filter{$0.value <= Date.distantFuture && $0.value >= Date.distantPast},
                               levels:prefs.dictionary(forKey:MenuAlertLedger.levelsKey) as? [String:Int] ?? [:])
        let level=prefs.integer(forKey:"quotaAlertThreshold")
        threshold=AlertRules.levels.contains(level) ? level:0
    }
    #if CANDIDATE_TEST
    var alertPendingForTests:Bool {!pending.isEmpty}
    func installAlertsForTests(_ defaults:UserDefaults,delivery:Delivery) {
        precondition(defaults !== UserDefaults.standard && !installed)
        prefs=defaults
        self.delivery=delivery
        restoreAlerts()
    }
    #endif
    private let hotKey=MenuHotKey()
    private var installed=false
    private var ledger=MenuAlertLedger()
    private var pending=Set<String>()
    // A denial or a rejected submission only blocks that check, not future
    // readings of this quota. Never persist the failure as a sent cycle.
    @ObservationIgnored private var rejectedChecks=[String:Date]()
    private var deliveryAfter=Date.distantPast
    private var quotasHidden=false
    func requireFreshReadings(at now:Date) {deliveryAfter=now}
    private var loginStatus=SMAppService.Status.notRegistered
    private(set) var dock=true
    private(set) var dockMode=0
    private(set) var choice=MenuShortcut.off
    private(set) var threshold=0
    var floatingStatus:FloatingQuotaStatus = .paused
    private(set) var quotaNotice:String?
    func dismissQuotaNotice() {quotaNotice=nil}
    private(set) var loginBusy=false
    private(set) var loginError:String?
    private(set) var authorizing=false
    private(set) var macError:String?
    private(set) var alertError:String?
    var login:Bool {loginStatus == .enabled || loginStatus == .requiresApproval}
    var approval:Bool {loginStatus == .requiresApproval}

    func install() {
        guard !installed,Bundle.main.bundleURL.pathExtension=="app" else {return}
        #if !CANDIDATE_TEST
        installed=true
        loginItem=LoginItem(status:{SMAppService.mainApp.status},change:{enabled in
            if enabled {try SMAppService.mainApp.register()}
            else {try await SMAppService.mainApp.unregister()}
        })
        restoreAlerts()
        let center=UNUserNotificationCenter.current()
        delivery=Delivery(permission:{await center.notificationSettings().authorizationStatus},
            submit:{try await center.add($0)},cancel:{ id in
                center.removePendingNotificationRequests(withIdentifiers:[id])
                center.removeDeliveredNotifications(withIdentifiers:[id])
            })
        let mode=prefs.object(forKey:"dockDisplayMode") as? Int ?? (prefs.bool(forKey:"hideDockIcon") ? 2:0)
        if mode != 0 {setMode(mode)}
        if let saved=MenuShortcut(rawValue:prefs.integer(forKey:"menuShortcut")),saved != .off {setShortcut(saved)}
        center.delegate=self
        readStatus()
        #endif
    }
    func readStatus() {
        if let status=loginItem?.status(),status != loginStatus {
            loginStatus=status
            loginError=nil
        }
        guard installed,threshold>0 else {return}
        Task {
            let status=await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard threshold>0 else {return}
            if status == .denied {alertError=L("请在「系统设置」的「通知」中允许 Touken 发送通知。","Allow Touken notifications in System Settings → Notifications.")}
            else if status == .authorized && alertError != nil {alertError=nil;MenuController.shared.refresh()}
        }
    }
    // A selected low quota can disappear or reset between scheduling the
    // check and delivering its notification. Validate again on the main actor.
    private func eligible(_ model:Model,now:Date)->[MenuAlertLedger.Alert] {
        let previous=ledger.sent
        let level=threshold
        let alerts=ledger.candidates(MenuAlertLedger.readings(model,at:now,forDeliveryAfter:deliveryAfter),now:now) {
            QuotaAlerts.shared.macThreshold($0,defaultValue:level)
        }
        if ledger.sent != previous {ledger.save(to:prefs)}
        return alerts.filter{rejectedChecks[$0.item] != $0.started}
    }
    func hasAlerted(_ value:AllowanceValue,at now:Date)->Bool {
        ledger.hasAlerted(value,at:now)
    }
    func setMode(_ mode:Int) {
        guard installed,(0...2).contains(mode) else {return}
        let prior=dockMode
        dockMode=mode
        setDock(mode != 2)
        if dock != (mode != 2) {dockMode=prior;return}
        prefs.set(mode,forKey:"dockDisplayMode")
        prefs.set(mode==2,forKey:"hideDockIcon")
    }
    func mainVisibility(_ visible:Bool) {
        guard installed,dockMode==1,visible != dock else {return}
        setDock(visible)
    }
    private func setDock(_ visible:Bool) {
        guard installed else {return}
        guard NSApp.setActivationPolicy(visible ? .regular:.accessory) else {
            macError=L("无法切换 Dock 图标，请退出应用后重试。","Couldn’t change the Dock icon. Quit Touken and try again.");return
        }
        dock=visible;macError=nil

    }
    func setShortcut(_ value:MenuShortcut) {
        guard installed else {return}
        guard hotKey.apply(value) else {
            macError=L("快捷键不可用，可能已被占用。请换一个组合。","This shortcut may already be in use. Choose another key combination.")
            if !hotKey.apply(choice) {choice = .off}
            return
        }
        choice=value;macError=nil
        prefs.set(value.rawValue,forKey:"menuShortcut")
    }
    func setLogin(_ enabled:Bool) async {
        guard let loginItem,!loginBusy else {return}
        loginBusy=true
        var failure:String?
        do {
            try await loginItem.change(enabled)
        } catch {
            failure=L("无法修改登录项。请确认应用已移入「应用程序」，再检查系统设置的「登录项与扩展」。","Couldn’t change the login item. Move Touken to Applications and check Login Items & Extensions in System Settings.")
        }
        readStatus()
        loginError=failure
        loginBusy=false
    }
    func setThreshold(_ value:Int) {
        guard installed,!authorizing,value==0 || AlertRules.levels.contains(value) else {return}
        alertError=nil
        if value==0 {
            threshold=0;prefs.removeObject(forKey:"quotaAlertThreshold")
            SpendMonitor.clearNotifications(prefix:"quota.")
            return
        }
        authorizing=true
        Task {
            defer {authorizing=false}
            do {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert]) else {
                    alertError=L("请先在「系统设置」的「通知」中允许 Touken 发送通知，再选择提醒比例。","Allow Touken notifications in System Settings → Notifications, then choose a threshold.")
                    return
                }
                threshold=value;prefs.set(value,forKey:"quotaAlertThreshold")
                MenuController.shared.refresh()
            } catch {alertError=L("无法申请通知权限，请检查系统设置的「通知」。","Can’t request permission. Check Notifications in System Settings.")}
        }
    }
    func notifyIfNeeded(_ model:Model, now:Date) {
        guard model.quota else {quotasHidden=true;return}
        if quotasHidden {requireFreshReadings(at:now);quotasHidden=false}
        guard let delivery,threshold>0,model.connected,!model.clearing else {return}
        let batch=eligible(model,now:now).filter{!pending.contains($0.item)}
        let items=Set(batch.map(\.item))
        guard !items.isEmpty else {return}
        pending.formUnion(items)
        Task {
            var rejected=[MenuAlertLedger.Alert]()
            defer {
                pending.subtract(items)
                if !rejected.isEmpty {
                    for alert in rejected {rejectedChecks[alert.item]=alert.started}
                    // A fresh check may have finished while delivery was pending.
                    notifyIfNeeded(model,now:Date())
                }
            }
            let permission=await delivery.permission()
            guard threshold>0,model.quota,!quotasHidden,model.connected,!model.clearing else {return}
            guard permission == .authorized else {
                rejected=batch
                alertError=L("请在「系统设置」的「通知」中允许 Touken 发送通知。","Allow Touken notifications in System Settings → Notifications.")
                return
            }
            alertError=nil
            // Rebuild the batch immediately before submission. Account changes
            // or revoked scopes can remove one member without dropping others.
            let submitted=Date()
            let ordered=eligible(model,now:submitted).filter{items.contains($0.item)}.sorted{$0.remaining<$1.remaining}
            guard let lowest=ordered.first else {return}
            let content=UNMutableNotificationContent()
            content.title=ordered.count>1 ? L("剩余额度提醒 · \(ordered.count) 项","Low quota · \(ordered.count) limits"):L("剩余额度提醒","Low quota")
            content.body=ordered.map{$0.notificationLine(at:submitted)}.joined(separator:"\n")
            if ordered.count>1 {content.userInfo=["cycles":ordered.map(\.id)]}
            let request=UNNotificationRequest(identifier:"quota."+lowest.id,content:content,trigger:nil)
            // A crash in add() leaves delivery uncertain. Suppress a second
            // submission on restart, and roll back on an explicit rejection.
            ledger.record(ordered)
            ledger.save(to:prefs)
            do {
                try await delivery.submit(request)
                for item in items {rejectedChecks[item]=nil}
                if threshold==0 {delivery.cancel(request.identifier)}
            } catch {
                rejected=ordered
                for item in ordered {ledger.forget(item)}
                ledger.save(to:prefs)
                if threshold>0 {alertError=L("通知发送失败，请检查系统设置的「通知」。","Couldn’t send a notification. Check Notifications in System Settings.")}
            }
        }
    }
    func openNotification(_ identifier:String,cycles:[String]=[]) {
        let menu=MenuController.shared
        // showMain raises a locked editor intact and skips navigation.
        menu.showMain { model in
            if identifier.hasPrefix("budget.") {model.showMenuPricing();return}
            guard identifier.hasPrefix("quota."),model.connected else {return}
            let first=String(identifier.dropFirst("quota.".count))
            let current=MenuAlertLedger.readings(model,at:menu.clock())
            let chosen=MenuAlertLedger.selected([first]+cycles,from:current)
            quotaNotice=chosen?.cycle ?? first
            model.ui.settingsTab=PreferencePane.accounts.rawValue
            model.ui.accountSelection=chosen?.value.client
            model.settings=true
        }
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
                                             withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {
        completionHandler([.banner,.list])
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,
                                             withCompletionHandler completionHandler:@escaping ()->Void) {
        if response.actionIdentifier==UNNotificationDefaultActionIdentifier {
            let request=response.notification.request
            let identifier=request.identifier, cycles=request.content.userInfo["cycles"] as? [String] ?? []
            Task { @MainActor in self.openNotification(identifier,cycles:cycles) }
        }
        completionHandler()
    }
}

struct QuotaAlertNotice:View {
    let model:Model,index:Int
    private var prefs:MacMenuPreferences {.shared}
    var body:some View {
        if let id=prefs.quotaNotice {
            TimelineView(.periodic(from:.now,by:1)) { _ in
                let now=MenuController.shared.clock()
                let target=MenuAlertLedger.selected([id],from:MenuAlertLedger.readings(model,at:now))?.value
                if target == nil || target?.client==index {
                    HStack(spacing:8) {
                        Image(systemName:"bell")
                        if let target {
                            Text(L("额度提醒 · ","Quota alert · ")+QuotaEntry(value:target).readingLabel(at:now))
                                .menuActionIdentifier("accounts.quotaAlert")
                        } else {
                            Text(L("额度提醒已过期或暂时无法核实原账户和周期。请查看最新查询结果。",
                                   "This alert has expired or its account and cycle can’t be verified. Check the latest reading."))
                                .menuActionIdentifier("accounts.expiredQuotaAlert")
                        }
                        Spacer(minLength:0)
                        Button(action:prefs.dismissQuotaNotice) {Image(systemName:"xmark").frame(width:20,height:20)}
                            .buttonStyle(.plain).accessibilityLabel(L("关闭提醒","Dismiss alert"))
                    }.font(ToukenType.detail).fixedSize(horizontal:false,vertical:true)
                }
            }
        }
    }
}

struct MacMenuControls:View {
    @Bindable var model:Model
    private var prefs:MacMenuPreferences {.shared}
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:7) {
                row(L("显示剩余额度","Show remaining quota")) {
                    Toggle(L("显示剩余额度","Show remaining quota"),isOn:$model.quota).toggleStyle(.switch).labelsHidden()
                        .preferenceIdentifier("preferences.showQuota")
                        .accessibilityHint(L("隐藏额度会暂停提醒，不会停止联网查询。","Hiding quotas pauses alerts without disabling online checks."))
                }
                if model.quota {
                    note(L("仅比较最近 5 分钟内查到、账户已核实且未重置的官方额度。","Only verified quota readings from the last five minutes count. Readings expire at reset."))
                }
                HStack(alignment:.firstTextBaseline) {
                    note(model.quota
                         ? L("隐藏额度会暂停提醒，不会停止联网查询。","Hiding quotas pauses alerts without disabling online checks.")
                         : L("额度已隐藏，提醒已暂停。联网查询设置不变。","Quotas are hidden and alerts are paused. Online checks are unchanged."))
                    Spacer(minLength:4)
                    Button(L("管理联网查询","Manage Online Checks")) {
                        model.ui.settingsTab=PreferencePane.accounts.rawValue
                    }.buttonStyle(.link).foregroundStyle(model.ui.linkTint).fixedSize()
                        .disabled(model.settingsLocked)
                        .help(L("在「工具与账户」中选择「停止查询」。","Choose Stop Checking in Tools & Accounts."))
                        .accessibilityIdentifier("preferences.manageQuotaChecks")
                }
                Divider()
                row(L("悬浮额度栏","Floating Quota Bar")) {
                    if model.ui.floatingQuota {
                        Text(prefs.floatingStatus.label).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                            .accessibilityIdentifier("preferences.floatingStatus")
                    }
                    Toggle(L("悬浮额度栏","Floating Quota Bar"),isOn:Binding(get:{model.ui.floatingQuota},set:{model.ui.floatingQuota=$0}))
                        .toggleStyle(.switch).labelsHidden().disabled(!model.canToggleFloatingQuota)
                        .accessibilityIdentifier("preferences.floatingQuota")
                }
                if model.ui.floatingQuota {
                    switch prefs.floatingStatus {
                    case .showing:
                        note(L("拖动把手可吸附到屏幕四边。移到工具图标上查看重置时间，点按打开账户详情。","Drag the bar to any screen edge. Hover over a tool to see when its quota resets, or click for account details."))
                    case .waiting:
                        note(L("有效读数到达后自动显示。可在「工具与账户」查看下次查询时间或手动更新额度。","The bar appears when a valid reading arrives. See Tools & Accounts for the next check or refresh manually."))
                    case .paused:
                        note(model.quota ? L("查询恢复并收到有效读数后自动显示。","The bar will return when checks resume and a valid reading arrives."):L("请先开启「显示剩余额度」。","Turn on Show remaining quota first."))
                    }
                }
            }.preferencesGroup(vertical:12)
        }
    }
    private func row<C:View>(_ label:String,@ViewBuilder control:()->C)->some View {
        HStack {
            Text(label).font(ToukenType.body.weight(.semibold))
            Spacer()
            control()
        }
    }
    private func note(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }
}

extension AppLanguage {
    var nextLaunchNote:String {
        self == .system
            ? L("重新打开 Touken 后跟随系统语言。","Reopen Touken to use the system language.")
            : L("下次打开 Touken 时使用 \(label)。","Touken will use \(label) the next time it opens.")
    }
}

struct GeneralPreferences:View {
    @Bindable var ui:PreviewUI
    let prefs:MacMenuPreferences
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            group(L("应用行为","App behavior")) {
                VStack(alignment:.leading,spacing:4) {
                    let title=L("语言","Language")
                    PreferenceRow(title) {
                        Picker(title,selection:$ui.language) {
                            ForEach(AppLanguage.allCases,id:\.self) {language in
                                Text(language.label).tag(language)
                            }
                        }.fixedSize().preferenceIdentifier("settings.language")
                    }
                    if ui.language != AppLanguage.startupSelection {
                        note(ui.language.nextLaunchNote).accessibilityIdentifier("settings.language.nextLaunch")
                    }
                }
                Divider()
                login
                Divider()
                let dock=L("Dock 图标","Dock icon")
                PreferenceRow(dock) {
                    Picker(dock,selection:Binding(get:{prefs.dockMode},set:{prefs.setMode($0)})) {
                        Text(L("始终显示","Always show")).tag(0)
                        Text(L("主窗口打开时显示","When the main window is open")).tag(1)
                        Text(L("隐藏","Hide")).tag(2)
                    }.fixedSize().preferenceIdentifier("preferences.dock")
                }
                Divider()
                VStack(alignment:.leading,spacing:4) {
                    let title=L("打开主窗口的快捷键","Main window shortcut")
                    PreferenceRow(title) {
                        Picker(title,selection:Binding(get:{prefs.choice},set:{prefs.setShortcut($0)})) {
                            ForEach(MenuShortcut.allCases,id:\.self) {key in Text(key.title).tag(key)}
                        }.fixedSize().preferenceIdentifier("preferences.hotkey")
                    }
                    note(L("在任何应用中按此快捷键均可打开主窗口。","Use this shortcut to open Touken from any app."))
                }
                if let error=prefs.macError {note(error)}
            }
            group(L("用量","Usage")) {
                VStack(alignment:.leading,spacing:4) {
                    let title=L("全局用量统计","Global token count")
                    PreferenceRow(title) {
                        Picker(title,selection:$ui.net) {
                            Text(UsageBasis.title(false)).tag(false)
                            Text(UsageBasis.title(true)).tag(true)
                        }.fixedSize().help(UsageBasis.help).preferenceIdentifier("menu.usageBasis")
                    }
                    note(UsageBasis.help)
                }
            }
        }
        .onAppear {prefs.readStatus()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in prefs.readStatus() }
    }
    private var login:some View {
        VStack(alignment:.leading,spacing:5) {
            let title=L("登录 Mac 时启动","Open at login")
            PreferenceRow(title) {
                Toggle(title,isOn:Binding(get:{prefs.login},set:{value in Task {await prefs.setLogin(value)}}))
                    .disabled(prefs.loginBusy).toggleStyle(.switch).preferenceIdentifier("preferences.login")
            }
            if prefs.approval {
                Button(L("前往「系统设置」批准登录项","Approve in System Settings")){SMAppService.openSystemSettingsLoginItems()}
                    .buttonStyle(.link).foregroundStyle(ui.linkTint).accessibilityIdentifier("preferences.login.approve")
            }
            if let error=prefs.loginError {note(error).accessibilityIdentifier("preferences.login.error")}
        }
    }
    private func group<Rows:View>(_ title:String,@ViewBuilder rows:()->Rows)->some View {
        VStack(alignment:.leading,spacing:7) {
            Text(title).font(ToukenType.body.weight(.semibold)).foregroundStyle(Color.previewDetail)
                .padding(.leading,3).accessibilityAddTraits(.isHeader)
            VStack(alignment:.leading,spacing:11,content:rows).preferencesGroup()
        }
    }
    private func note(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }
}
