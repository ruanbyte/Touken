import SwiftUI
import UserNotifications

extension Model {
    // Both the settings switch and ⇧⌘P must retire old budget work immediately,
    // even if the status item isn't visible to drive the normal refresh.
    @MainActor var privacyControl:Binding<Bool> {
        Binding(get:{self.privacy},set:{self.setPrivacy($0)})
    }
    @MainActor func setPrivacy(_ hidden:Bool,now:Date=Date()) {
        guard hidden != privacy else {return}
        privacy=hidden
        spending.refresh(self,now:now)
    }
    var privacyNotice:String {
        if privacy {
            return L("项目名和订阅已隐藏，预算提醒已暂停。关闭「隐藏项目名」后恢复。","Project names and subscriptions are hidden. Budget alerts are paused until you turn off Hide project names.")
        }
        return L("隐藏项目名也会隐藏订阅并暂停预算提醒。","Hiding project names also hides subscriptions and pauses budget alerts.")
    }
}

extension Snapshot {
    // Only a backwards clock can make a previously captured event ineligible.
    // Today's slice is newest first. The menu already wakes at midnight.
    func nextCapturedEvent(after now:Date)->Date? {
        guard now<captured else {return nil}
        let cal=calendar
        guard let day=cal.dateComponents([.day],from:cal.startOfDay(for:now),to:cal.startOfDay(for:captured)).day else {return nil}
        let rows=slice(day,day+1)
        var low=0,high=rows.count
        while low<high {
            let middle=(low+high)/2
            if rows[middle].row.date>now {low=middle+1} else {high=middle}
        }
        guard low>0,rows[low-1].row.date<=captured else {return nil}
        return rows[low-1].row.date
    }
}

@Observable final class SpendMonitor {
    private struct Key:Equatable {
        let today:String?,revisions:[UUID],zone:String,incomplete:Set<SpendUnit>
        let capturedDay:Date,futureRows:Int,nextEvent:Date?
    }
    var nextEvent:Date? {last?.nextEvent}
    private(set) var report:SpendingReport?
    private(set) var book:SpendingBook?
    private(set) var error:String?
    private(set) var notice:String?
    @ObservationIgnored private var last:Key?
    @ObservationIgnored private var token=UUID()
    @ObservationIgnored private var job:Task<Void,Never>?
    @ObservationIgnored private var sending=false
    #if CANDIDATE_TEST
    @ObservationIgnored var captureAlerts:(([SpendingReport.Alert])throws->Void)?
    @ObservationIgnored var capturePermission=UNAuthorizationStatus.authorized
    #endif
    static let sentKey="personalBudgetNotifications168"
    init(_ preferences:UserDefaults?) {
        book=SpendingBook.load(preferences)
        if book==nil {error=L("无法读取已存的预算和付款记录。原数据已保留。","Can’t read saved budgets and payments. Your data is intact.")}
    }
    private func invalidate() {
        job?.cancel();job=nil;token=UUID();last=nil;report=nil
    }
    @MainActor func save(_ next:SpendingBook,model:Model)->Bool {
        let prefs=model.localPreferences
        guard !model.privacy,let book,SpendingBook.load(prefs)==book,next.save(prefs) else {
            notice=L("未能保存，原记录可能已变化。请重新打开应用核对。","Couldn’t save. The records may have changed. Reopen Touken to check.");return false
        }
        self.book=next
        notice=nil
        if book.limits?.notify==true && next.limits?.notify != true {
            Self.clearNotifications(prefix:"budget.")
        }
        changed(model)
        return true
    }
    @MainActor func changed(_ model:Model) {
        invalidate()
        refresh(model,now:Date())
    }
    @MainActor func refresh(_ model:Model,now:Date) {
        guard let book,let limits=book.limits,model.connected,!model.privacy,!model.clearing,!model.readingBlocked else {
            if last != nil {invalidate()}
            return
        }
        let windows=SpendWindow.windows(now),snap=model.snapshot
        let api=limits.basis == .equivalent
        var gaps=Set<SpendUnit>()
        if api {
            // First-use opt-outs share the paused set, but supply no history.
            // Only a real interruption or an active unverified reader is a gap.
            let stale = !model.waiting.isEmpty || !model.sync.unverified.subtracting(model.paused).isEmpty ||
                !model.keptOnPause.isEmpty || !model.rules.pausedSince.isEmpty || model.rules.allSuspended != nil ||
                model.availableTools.contains{model.sync.late(clients[$0],at:now)}
            for w in windows {
                if stale || model.sourceIncomplete(client:nil,bounds:w.bounds) ||
                    model.rules.exclusions.contains(where:{$0.coverageStart<w.bounds.upperBound && $0.end>w.bounds.lowerBound}) {
                    gaps.insert(w.unit)
                }
            }
        }
        // Key the civil periods by date and zone, never by the moving instant.
        let key=Key(today:windows.first?.today,revisions:api ? snap.readings.map(\.revision):[],
                    zone:calendar.timeZone.identifier,incomplete:gaps,
                    capturedDay:calendar.startOfDay(for:api ? snap.captured:now),futureRows:api ? snap.futureRowCount:0,
                    nextEvent:api ? snap.nextCapturedEvent(after:now):nil)
        guard last != key else {
            if let report {deliver(report,model:model)}
            return
        }
        invalidate();last=key
        let expected=token
        let data=api ? model.localPreferences?.data(forKey:LocalPricing.preferenceKey):nil
        let missing=gaps
        let work=Task.detached(priority:.utility) {
            let table=data.flatMap{try? LocalPricing(data:$0)}
            return try SpendingReport(book:book,windows:windows,snapshot:snap,pricing:table,incomplete:missing)
        }
        job=Task { [weak self,weak model] in
            let value=await withTaskCancellationHandler(operation:{try? await work.value},onCancel:{work.cancel()})
            guard let self,let model,self.token==expected,!Task.isCancelled,model.connected,!model.privacy else {return}
            self.report=value
            if let value {self.deliver(value,model:model)}
        }
    }

    @MainActor static func requestNotifications() async->Bool {
        #if CANDIDATE_TEST
        return false
        #else
        guard Bundle.main.bundleURL.pathExtension=="app" else {return false}
        do {return try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert])}
        catch {return false}
        #endif
    }
    @MainActor static func clearNotifications(prefix:String) {
        #if !CANDIDATE_TEST
        guard Bundle.main.bundleURL.pathExtension=="app" else {return}
        UNUserNotificationCenter.current().getDeliveredNotifications{notes in
            let ids=notes.map{$0.request.identifier}.filter{$0.hasPrefix(prefix)}
            if !ids.isEmpty {UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers:ids)}
        }
        #endif
    }
    // The banner can appear before add() returns. Reserve the whole batch
    // first, just like quota alerts. Only a definite rejection permits retry.
    private struct Reservation {
        let prefs:UserDefaults
        let previous:[String],pending:[String]
        init?(_ alerts:[SpendingReport.Alert],in prefs:UserDefaults) {
            self.prefs=prefs
            previous=prefs.stringArray(forKey:SpendMonitor.sentKey) ?? []
            let keys=alerts.map(\.key)
            guard Set(previous).isDisjoint(with:keys) else {return nil}
            pending=Array((previous+keys).suffix(96))
            prefs.set(pending,forKey:SpendMonitor.sentKey)
            guard prefs.stringArray(forKey:SpendMonitor.sentKey)==pending else {return nil}
        }
        func rollback() {
            // Never restore records cleared or replaced during submission.
            guard prefs.stringArray(forKey:SpendMonitor.sentKey)==pending else {return}
            if previous.isEmpty {prefs.removeObject(forKey:SpendMonitor.sentKey)}
            else {prefs.set(previous,forKey:SpendMonitor.sentKey)}
        }
    }
    private func rejected(_ reservation:Reservation) {
        reservation.rollback()
        notice=L("预算通知发送失败，请检查系统通知权限。","Couldn’t send a budget alert. Check notification permissions in System Settings.")
    }
    @MainActor private func canNotify(_ permission:UNAuthorizationStatus)->Bool {
        guard permission == .authorized else {
            notice=L("通知未开启。可在系统设置中允许通知，再重新保存预算。","Notifications are off. Allow them in System Settings and save the budget again.")
            return false
        }
        return true
    }
    @MainActor private func deliver(_ report:SpendingReport,model:Model) {
        guard let limits=report.limits,limits.notify,!sending,notice==nil,let prefs=model.localPreferences,
              model.connected,!model.privacy,!model.clearing,!model.loading else {return}
        let sent=prefs.stringArray(forKey:Self.sentKey) ?? []
        let alerts=report.alerts(excluding:Set(sent))
        #if CANDIDATE_TEST
        guard !alerts.isEmpty,let captureAlerts,canNotify(capturePermission),
              let reservation=Reservation(alerts,in:prefs) else {return}
        do {try captureAlerts(alerts)} catch {rejected(reservation)}
        #else
        guard Bundle.main.bundleURL.pathExtension=="app",let first=alerts.first else {return}
        sending=true
        let id="budget."+first.key
        let content=UNMutableNotificationContent()
        content.title=L("已达个人预算","Budget reached")
        content.body=alerts.map{$0.unit.title}.joined(separator:L("、",", "))+L("的"," ")+limits.basis.title+L("已达到预算。可在「订阅」中核对。"," budget reached. Review it in Subscriptions.")
        let request=UNNotificationRequest(identifier:id,content:content,trigger:nil)
        Task { [weak self,weak model] in
            guard let self else {return}
            defer {self.sending=false}
            let center=UNUserNotificationCenter.current()
            let settings=await center.notificationSettings()
            guard let model,self.active(alerts,model:model) else {return}
            guard self.canNotify(settings.authorizationStatus),let reservation=Reservation(alerts,in:prefs) else {return}
            do {
                try await center.add(request)
                guard self.active(alerts,model:model) else {
                    center.removeDeliveredNotifications(withIdentifiers:[id]);return
                }
            } catch {self.rejected(reservation)}
        }
        #endif
    }
    @MainActor private func active(_ alerts:[SpendingReport.Alert],model:Model)->Bool {
        let now=Date()
        guard model.connected,!model.privacy,!model.clearing,!model.readingBlocked,
              let current=report,let window=current.rows.first?.window,window.today==SpendWindow.label(now) else {return false}
        if current.limits?.basis == .equivalent,now<window.asOf,model.snapshot.nextCapturedEvent(after:now) != nextEvent {return false}
        let valid=current.alerts(excluding:[])
        return alerts.allSatisfy{valid.contains($0)}
    }
}
