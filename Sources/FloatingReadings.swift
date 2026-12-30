import Foundation

// Only presentation values leave the account model. This view of a reading
// never schedules a provider query or extends the life of a cached reply.
struct FloatingReadings:Equatable {
    struct Item:Equatable,Identifiable {
        let id:Int
        let title:String,value:String
        let fraction:Double?
        let details:[String]
        let observed:Date?
        var macThreshold=0
    }
    let items:[Item]
    let deadline:Date?
}

extension FloatingReadings {
    @MainActor init(model:Model,now:Date) {
        let accounts=model.accounts
        guard model.connected,model.quota,!model.clearing,!model.readingBlocked,
              !accounts.requestsPaused else {
            self.init(items:[],deadline:nil)
            return
        }
        var list=[Item](),next:Date?
        func expire(_ time:Date?) {
            if let time,time>now {next=min(next ?? time,time)}
        }
        func line(_ period:String,_ remaining:String,_ reset:Date?)->String {
            let when=reset.map { date in
                let stamp=usageStamp(date,reference:now,includeDay:true,includeYear:true)
                return L(stamp+" 重置","Resets "+stamp)
            } ?? L("重置时间未知","Reset time unknown")
            return period+" · "+remaining+" · "+when
        }
        let verified=model.verifiedAllowances(at:now)
        expire(accounts.quotaDisplayDeadline(verified,at:now))
        let windows=verified.map(\.value)
        for tool in SubscriptionTool.allCases {
            let state=accounts.state(tool)
            guard state.enabled,!state.optedOut else {continue}
            let rows=windows.filter{$0.client==tool.id}
            guard let low=rows.first else {continue}
            let details=QuotaEntry.ordered(rows).map { entry in
                let value=entry.value
                return line(value.period,entry.status,value.reset)
            }
            list.append(Item(id:tool.id,title:tool.title,value:QuotaEntry(value:low).percentage,
                             fraction:low.remaining,details:details,observed:low.observed,
                             macThreshold:QuotaEntry(value:low).macThreshold))
        }
        // Separately authorized services have no verified link to local
        // activity. A Go alert opt-in never affects the global minimum or forecasts.
        for service in ProviderAccess.Service.allCases {
            let state=accounts.providers.state(service)
            guard state.connected else {continue}
            let title=service == .go ? "OpenCode Go":"Kilo Code"
            guard let report=state.current(at:now) else {
                expire(state.nextReadingTime(after:now))
                continue
            }
            expire(state.binding?.expires)
            expire(report.expires)
            expire(report.observed.addingTimeInterval(300))
            switch service {
            case .go:
                let windows=state.windows(at:now)
                guard let primary=ProviderAccess.State.priorityWindow(in:windows) else {continue}
                let go=model.goAlertReadings(at:now).first { $0.meter==primary.period }
                let details=windows.map { window in
                    expire(window.expires)
                    expire(window.reset)
                    return line(window.label,window.limited ? L("已限流","Rate limited"):L("剩 \(window.remaining)%","\(window.remaining)% left"),window.reset)
                }
                list.append(Item(id:service.client,title:title,value:primary.limited ? L("限流","Limited"):"\(primary.remaining)%",
                                 fraction:primary.limited ? nil:Double(primary.remaining)/100,details:details,observed:report.observed,
                                 macThreshold:go.map {QuotaEntry(value:$0.value).macThreshold} ?? 0))
            case .kilo:
                guard let credit=state.creditText(at:now) else {continue}
                list.append(Item(id:service.client,title:title,value:credit,fraction:nil,
                                 details:[L("余额 · ","Balance · ")+credit],observed:report.observed))
            }
        }
        self.init(items:list.sorted{$0.id<$1.id},deadline:next)
    }
}
