import Foundation

// No global menu item, live credential store, vendor CLI or network.
private actor RailVault:ProviderVault {
    func add(_ value:String,id:UUID,for provider:ProviderQuery.Provider) async throws {}
    func read(_ id:UUID,for provider:ProviderQuery.Provider) async throws ->String {
        fatalError("Manual mode must not fetch with a saved credential")
    }
    func remove(_ id:UUID,for provider:ProviderQuery.Provider) async throws {}
}

private actor RailAccounts {
    private(set) var requests=0
    func read(_ tool:SubscriptionTool,at now:Date)->OnlineReport {
        requests+=1
        let short=OnlineWindow(label:L("5 小时额度","5-hour quota"),remaining:0.045,reset:now.addingTimeInterval(20),minutes:300)
        let day=OnlineWindow(label:L("日额度","Daily quota"),remaining:0.10004,reset:now.addingTimeInterval(25),minutes:1440)
        let week=OnlineWindow(label:L("周额度","Weekly quota"),remaining:0.7,reset:nil,minutes:10080)
        let identity=tool == .copilot ? nil:(requests>2 ? "PRIVATE-second":"PRIVATE-first")
        return OnlineReport(plan:nil,identity:identity,windows:[week,day,short],observed:now)
    }
}

@main @MainActor enum FloatingReadings168 {
    static func main() async throws {
        let suite="FloatingReadings-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        prefs.set(RefreshPolicy.manual.rawValue,forKey:RefreshPolicy.key)
        let markers=try TestInstallation([.codex,.copilot])
        defer {markers.remove()}
        let now=Date().addingTimeInterval(-1)
        var providerRequests=0
        let access=ProviderAccess(prefs,vault:RailVault(),clock:{now}) { service,_,_,_ in
            providerRequests+=1
            let binding=ProviderQuery.Binding(kind:service == .go ? "workspace-member":"personal",
                scope:"PRIVATE-scope",key:nil,expires:service == .kilo ? now.addingTimeInterval(40):nil)
            let windows:[ProviderQuery.Window]=[
                .init(period:"rolling",label:L("5 小时","5 hours"),used:30,remaining:70,reset:now.addingTimeInterval(900),
                      expires:now.addingTimeInterval(45),limited:false),
                .init(period:"weekly",label:L("每周","Weekly"),used:100,remaining:0,reset:now.addingTimeInterval(30),
                      expires:now.addingTimeInterval(30),limited:true),
                .init(period:"monthly",label:L("账单月","Billing month"),used:0,remaining:100,reset:now.addingTimeInterval(900),
                      expires:now.addingTimeInterval(50),limited:false)]
            return .init(binding:binding,observed:service == .kilo ? now-1:now,expires:now.addingTimeInterval(180),
                         windows:service == .go ? windows:[],balance:service == .kilo ? .init(credits:0,isDepleted:true):nil)
        }
        let fixture=RailAccounts()
        let center=AccountCenter(nil,providers:access,detect:markers.detect,
            login:{_,_,_ in fatalError("Unexpected login")},fetch:{tool,_ in await fixture.read(tool,at:now)})
        defer {center.stop()}
        let model=Model(preferences:prefs,accounts:center)
        func read(_ seconds:Double=0)->FloatingReadings {
            FloatingReadings(model:model,now:now.addingTimeInterval(seconds))
        }
        func settle() async throws {
            for _ in 0..<200 {
                if !center.states.values.contains(where:{$0.busy}) && !access.state(.go).busy && !access.state(.kilo).busy {return}
                try await Task.sleep(for:.milliseconds(10))
            }
            throw CocoaError(.coderInvalidValue)
        }
        precondition(center.refreshPolicy == .manual && read().items.isEmpty)
        model.snapshot=try Sample.history(at:now,count:120,tools:[0,1,4])
        precondition(read().items.isEmpty)
        center.connect(.codex)
        center.connect(.copilot)
        try await settle()
        // After a clock rollback the overview ticks every second, but the menu
        // and strip need a redraw at the first eligible observation.
        let rewind=now-1
        precondition(read(-1).items.isEmpty && model.allowances(at:rewind,client:nil).isEmpty)
        precondition(read(-1).deadline==now,"Clock rollback left the quota bar waiting past the next verified reading")
        precondition(center.quotaDisplayDeadline(model.verifiedAllowances(at:rewind),at:rewind)==now)
        let older=OnlineWindow(label:"Weekly",remaining:0.8,reset:now+3600,minutes:10080,meter:.credit)
        center.testGrokReading(.init(plan:nil,identity:"PRIVATE-older",windows:[older],observed:now-30),expires:now+3600)
        precondition(model.allowances(at:rewind,client:nil).first?.remaining==0.8)
        precondition(read(-1).items.map(\.id)==[SubscriptionTool.grok.id] && read(-1).deadline==now)
        precondition(model.allowances(at:now,client:nil).first?.remaining==0.045 && read().deadline==now+20)
        center.disconnect(.grok)
        access.connect(.go,token:"SYNTHETIC")
        access.connect(.kilo,token:"SYNTHETIC")
        try await settle()
        let go=ProviderAccess.Service.go.client,kilo=ProviderAccess.Service.kilo.client
        let first=read()
        precondition(first.items.map(\.id)==[0,go,kilo].sorted())
        precondition(first.deadline==now.addingTimeInterval(20))
        let low=first.items.first!
        precondition(low.fraction==0.045 && low.value==menuPercent(0.045) && low.observed==now)
        precondition(low.details.count==3 && low.details.first!.contains(usageStamp(now.addingTimeInterval(20),reference:now,includeDay:true,includeYear:true)))
        precondition(low.details.last!.contains(L("重置时间未知","Reset time unknown")))
        precondition(read(20).items.first?.fraction==0.10004 && read(20).deadline==now.addingTimeInterval(25))
        precondition(read(20).items.first?.value==">10%" && low.details[1].contains(">10%"))
        precondition(read(25).items.first?.fraction==0.7 && read(25).deadline==now.addingTimeInterval(30))
        precondition(!first.items.contains{$0.id==SubscriptionTool.copilot.id})
        precondition(!String(describing:first).contains("PRIVATE"))
        print("PASS stable floating order, verified minimum, exact reset, hidden unverified reading and private identity")
        let grok=SubscriptionTool.grok.id
        let expiry=now.addingTimeInterval(2)
        let window=OnlineWindow(label:"Weekly",remaining:0.04,reset:now.addingTimeInterval(3600),minutes:10080,meter:.credit)
        center.testGrokReading(.init(plan:nil,identity:"PRIVATE-grok",windows:[window],observed:now),expires:expiry)
        let before=expiry.addingTimeInterval(-0.001)
        precondition(read(1.999).items.first{$0.id==grok}?.fraction==0.04)
        precondition(read().deadline==expiry,"Login can expire before the next reset or cache timeout")
        precondition(center.quotaDisplayDeadline(model.verifiedAllowances(at:before),at:before)==expiry)
        precondition(center.quotaDisplayDeadline(model.verifiedAllowances(at:expiry),at:expiry)==first.deadline)
        precondition(model.allowances(at:before,client:nil).first?.client==grok)
        precondition(model.allowances(at:expiry,client:nil).first?.client==SubscriptionTool.codex.id)
        let after=read(2)
        precondition(after.items.map(\.id)==first.items.map(\.id) && after.deadline==first.deadline)
        precondition(MenuAlertLedger.readings(model,at:before).contains{$0.value.client==grok})
        precondition(!MenuAlertLedger.readings(model,at:expiry).contains{$0.value.client==grok})
        precondition(AlertItem.current(model,before).contains{$0.value.client==grok})
        precondition(!AlertItem.current(model,expiry).contains{$0.value.client==grok})
        center.disconnect(.grok)
        print("PASS Grok login expiry removes the minimum and alert eligibility at the same instant without a refresh")
        let blocked=first.items.first{$0.id==go}!
        precondition(blocked.value==L("限流","Limited") && blocked.fraction==nil && blocked.details.count==3)
        let state=access.state(.go)
        let windows=state.windows(at:now)
        precondition(state.summary(at:now)==L("每周 · 已限流","Weekly · Rate limited"))
        let details=state.summary(at:now,includingOtherPeriods:true)
        precondition(details.hasPrefix(state.summary(at:now)) && details.contains("70%") && details.contains("100%"))
        precondition(ProviderAccess.State.priorityWindow(in:[windows[2],windows[0]])==windows[0])
        let exhausted=ProviderQuery.Window(period:"rolling",label:"5h",used:100,remaining:0,
                                           reset:windows[0].reset,expires:windows[0].expires,limited:false)
        precondition(ProviderAccess.State.priorityWindow(in:[exhausted,windows[1]])==windows[1])
        precondition(!model.allowances(at:now,client:nil).contains{$0.client==go})
        let credit=first.items.first{$0.id==kilo}!
        precondition(credit.value==L("0 积分","0 credits") && credit.fraction==nil)
        precondition(state.summary(at:now+30).contains("70%"))
        precondition(read(30).items.first{$0.id==go}?.fraction==0.7 && read(30).deadline==now.addingTimeInterval(40))
        precondition(!read(40).items.contains{$0.id==kilo} && read(40).deadline==now.addingTimeInterval(45))
        precondition(state.summary(at:now+45).contains("100%") && read(45).items.first{$0.id==go}?.fraction==1)
        precondition(read(45).deadline==now.addingTimeInterval(50))
        precondition(state.summary(at:now+50)==L("等待新窗口的官方读数","Waiting for the provider’s next reading"))
        precondition(!read(50).items.contains{$0.id==go})
        precondition(read(299).items.first?.fraction==0.7 && read(299).deadline==now.addingTimeInterval(300))
        let expired=read(300)
        precondition(expired.items.isEmpty && expired.deadline==nil)
        let calls=await fixture.requests
        precondition(calls==2 && providerRequests==2)
        print("PASS manual mode, Go limits, Kilo zero credits, grant, window and 300-second expiry")
        model.quota=false
        precondition(read().items.isEmpty && read().deadline==nil)
        precondition(read(-2).items.isEmpty && read(-2).deadline==nil)
        model.quota=true
        center.refresh(.codex)
        try await settle()
        precondition(center.state(.codex).accountChanged && !read().items.contains{$0.id==0})
        precondition(center.quotaDisplayDeadline(model.verifiedAllowances(at:rewind),at:rewind)==nil,
                     "An unverified reply must not schedule a status item redraw")
        precondition(read(-2).items.isEmpty && read(-2).deadline==now-1)
        precondition(read(-1).items.map(\.id)==[kilo] && read(-1).deadline==now)
        precondition(read().items.map(\.id)==[go,kilo].sorted() && model.allowances(at:now,client:nil).isEmpty)
        print("PASS clock rollback redraws verified readings, Go and Kilo at their own observation times")
        center.disconnect(.codex)
        access.disconnect(.go)
        try await settle()
        precondition(!read().items.contains{$0.id==0 || $0.id==go})
        center.suspendRequests()
        precondition(read().items.isEmpty && read().deadline==nil)
        precondition(read(-2).items.isEmpty && read(-2).deadline==nil)
        print("PASS hide, changed account, disconnect and suspended queries remove displayed quota")
    }
}
