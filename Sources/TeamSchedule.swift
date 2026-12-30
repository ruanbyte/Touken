import Foundation
import Observation

// Owned by the live model, independent of the settings sheet. The process
// owns the login and receipts. No login, grant or wake-up job is persisted.
@Observable final class TeamSchedule {
    enum Phase {
        case idle,preparing,login,enabled,stopping
        var transitioning:Bool {
            switch self {
            case .preparing,.login,.stopping:return true
            case .idle,.enabled:return false
            }
        }
        var title:String {
            switch self {
            case .idle:return L("定时同步未开启","Scheduled sync is off")
            case .preparing:return L("正在准备定时同步…","Setting up scheduled sync…")
            case .login:return L("等待浏览器登录","Waiting for browser sign-in")
            case .enabled:return L("定时同步已开启","Scheduled sync is on")
            case .stopping:return L("正在停止定时同步…","Stopping scheduled sync…")
            }
        }
        var explanation:String {
            switch self {
            case .idle:return L("向团队服务发送本机每日用量。可选单次、定时或指定日期。","Send daily usage from this Mac once, on a schedule, or for selected dates.")
            case .preparing,.login:
                return L("关闭设置后仍会等待登录。授权后将发送已核对的待发用量，并按计划继续检查。","Closing Settings keeps sign-in pending. After authorization, Touken sends the reviewed pending usage and checks for new usage on schedule.")
            case .enabled:return L("关闭设置后继续运行，退出应用时停止。再次开启需重新授权。","Sync continues after you close Settings and stops when you quit Touken. Restarting requires authorization.")
            case .stopping:return L("正在结束本次授权。已送达的数据无法收回。","Ending this authorization. You can’t recall data that’s already arrived.")
            }
        }
        var closeLabel:String {
            switch self {
            case .preparing,.login:return L("关闭，继续等待登录","Close & Keep Waiting for Sign-In")
            case .enabled:return L("关闭并在后台运行","Run in Background")
            case .idle,.stopping:return L("关闭","Close")
            }
        }
    }
    private(set) var phase=Phase.idle
    // The lifetime of a consent includes preparation and cancellation.
    // Only a "scheduled" worker response confirms a running plan.
    var active:Bool {phase != .idle}
    var stopping:Bool {phase == .stopping}
    private(set) var every:Int?
    private(set) var destination:String?
    private(set) var latest:TeamReply?
    var lastDelivery:Date? {TeamReview.date(latest?.lastSync)}
    var deliveryText:String {
        if let lastDelivery {return localText(lastDelivery,"yyyy/M/d HH:mm:ss")}
        return phase == .enabled ? L("暂无送达记录","No deliveries yet"):"—"
    }
    private(set) var message:String?
    @ObservationIgnored private var owner:TeamClient?
    @ObservationIgnored private var listener:Task<Void,Never>?

    @MainActor func uses(_ id:String)->Bool {
        active && !stopping && owner?.tools.contains(id)==true
    }
    @MainActor var toolNames:[String] {
        (owner?.tools ?? []).compactMap {PairProgress.providers[$0]?.rawValue}
    }
    @MainActor func pauseWarning(_ tool:String)->String? {
        guard active,!stopping,toolNames.contains(tool) else {return nil}
        return L("暂停 \(tool) 会停止整项团队定时同步。恢复读取后请在「团队同步」中重新开启。","Pausing \(tool) stops the entire team schedule. Restart it in Team Sync after resuming tracking.")
    }

    @MainActor func start(client:TeamClient,confirm:String,model:Model) {
        guard !active else {return}
        guard let (worker,interval,destination)=client.takeSchedule(confirm) else {
            message=L("定时确认已失效，请重新预览。","Schedule confirmation expired. Preview again.")
            return
        }
        guard !worker.tools.isEmpty,Set(worker.tools).isSubset(of:model.pairTools) else {
            message=L("所选工具的读取权限已变化，请重新选择。","Access to the selected tools has changed. Select the tools again.")
            return
        }
        owner=worker
        self.destination=destination
        phase = .preparing
        every=interval
        latest=nil
        message=nil
        watch(model,worker)
        let events=worker.run(.schedule(confirm))
        listener=Task { @MainActor [weak self,weak worker] in
            for await reply in events {
                guard !Task.isCancelled,let self,let worker,self.owner===worker,!self.stopping else {return}
                switch reply.state {
                case "login":self.latest=reply;self.phase = .login
                case "scheduled":self.latest=reply;self.phase = .enabled
                default:
                    self.end(reply.message ?? L("定时同步已中断，请查看接收记录。","Scheduled sync was interrupted. Check delivery status."))
                    return
                }
            }
            guard !Task.isCancelled,let self,let worker,self.owner===worker,!self.stopping else {return}
            self.end(L("定时同步已结束，请查看接收记录。","Scheduled sync ended. Check delivery status."))
        }
    }

    // Re-arm observation after each model change, even with no window open.
    // Reading eligibility includes pauses, unreadable logs and exclusions.
    @MainActor private func watch(_ model:Model,_ worker:TeamClient) {
        let allowed=withObservationTracking {
            Set(worker.tools).isSubset(of:model.syncEligibleTools)
        } onChange:{ [weak self,weak worker,weak model] in
            Task { @MainActor in
                guard let self,let worker,self.owner===worker,!self.stopping else {return}
                guard let model else {self.stop();return}
                self.watch(model,worker)
            }
        }
        if !allowed {end(L("所选工具的读取范围已变化，定时同步已停止。","Scheduled sync stopped because the records available for the selected tools changed."))}
    }

    @MainActor func stop() {end(L("已停止定时同步。","Scheduled sync stopped."))}
    @MainActor private func end(_ reason:String) {
        guard let worker=owner,!stopping else {return}
        phase = .stopping
        listener?.cancel()
        listener=nil
        worker.stop { [weak self] in
            guard let self else {return}
            self.owner=nil
            self.destination=nil
            self.latest=nil
            self.every=nil
            self.message=reason
            self.phase = .idle
        }
    }
    deinit {
        owner?.stop()
        listener?.cancel()
    }
}
