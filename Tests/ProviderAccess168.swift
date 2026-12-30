import Foundation

// The fake keychain and transport cannot touch the login keychain or network.
private actor MemoryVault:ProviderVault {
    var items=[UUID:String]()
    var deny=false
    var saving=false, slow=false
    func holdWrite(){slow=true}
    func fail(_ flag:Bool) {deny=flag}
    func add(_ value:String,id:UUID,for provider:ProviderQuery.Provider) async throws {
        guard !deny else {throw CocoaError(.fileWriteNoPermission)}
        saving=true
        if slow {try? await Task.sleep(for:.milliseconds(160))}
        saving=false
        precondition(items[id]==nil)
        items[id]=value
    }
    func read(_ id:UUID,for provider:ProviderQuery.Provider) throws -> String {
        guard !deny, let item=items[id] else {throw CocoaError(.fileReadNoPermission)}
        return item
    }
    func remove(_ id:UUID,for provider:ProviderQuery.Provider) throws {
        guard !deny else {throw CocoaError(.fileWriteNoPermission)}
        items[id]=nil
    }
    var count:Int {items.count}
}

@main @MainActor struct ProviderAccess168 {
    typealias Q=ProviderQuery
    static func main() async throws {
        let name="provider-access-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        defer {prefs.removePersistentDomain(forName:name)}
        let vault=MemoryVault(), secret="LOCAL-ONLY-"+UUID().uuidString
        var now=Date(timeIntervalSince1970:1_800_000_000), requests=0
        var fail:Q.Issue?, delay=false, changed=false, shorter:Date?,age:Double=0
        let fetch:ProviderAccess.Fetch={provider,token,expected,onBind in
            precondition(token==secret)
            requests+=1
            let b=Q.Binding(kind:provider == .go ? "workspace-member":"personal",
                            scope:String(repeating:changed ? "b":"a",count:24),
                            key:provider == .go ? String(repeating:"c",count:64):nil,expires:shorter)
            await onBind(b)
            if delay {try? await Task.sleep(for:.seconds(1))}
            if let fail {throw fail}
            let reset=now.addingTimeInterval(30)
            return Q.Report(binding:b,observed:now.addingTimeInterval(-age),expires:now.addingTimeInterval(300-age),windows:provider == .go ? [
                .init(period:"rolling",label:"5 小时",used:100,remaining:0,reset:reset,expires:reset,limited:true),
                .init(period:"weekly",label:"每周",used:20,remaining:80,reset:now.addingTimeInterval(3600),expires:now.addingTimeInterval(300),limited:false)
            ]:[],balance:provider == .go ? nil:.init(credits:0,isDepleted:true))
        }
        func make()->ProviderAccess {ProviderAccess(prefs,vault:vault,clock:{now},fetch:fetch)}
        func settle(_ access:ProviderAccess) async throws {
            for _ in 0..<200 {
                if !access.state(.go).busy && !access.state(.kilo).busy {return}
                try await Task.sleep(for:.milliseconds(10))
            }
            throw CocoaError(.coderInvalidValue)
        }
        let first=make()
        let model=Model(accounts:AccountCenter(nil,providers:first,detect:{_ in nil}))
        first.refreshDue(.smart,at:now)
        precondition(requests==0)
        first.connect(.go,token:secret)
        first.connect(.kilo,token:secret)
        precondition(model.exitProtection == .authorization && model.shouldDelayUpdate,
                     "Don't restart while a provider grant is being authorized")
        try await settle(first)
        precondition(model.exitProtection==nil)
        precondition(first.state(.go).windows(at:now).map(\.remaining)==[0,80])
        precondition(first.state(.kilo).balance(at:now)?.credits==0 && first.state(.kilo).windows(at:now).isEmpty)
        let records=prefs.persistentDomain(forName:name)!.values.compactMap{$0 as? Data}
        precondition(records.count==2)
        for record in records {
            precondition(record.range(of:Data(secret.utf8))==nil && record.range(of:Data("remaining".utf8))==nil)
            let data=try JSONSerialization.jsonObject(with:record)
            precondition(!String(describing:data).contains(secret))
        }
        now.addTimeInterval(31)
        precondition(first.state(.go).windows(at:now).map(\.remaining)==[80])
        let reloaded=make()
        let active=Model(accounts:AccountCenter(nil,providers:reloaded,detect:{_ in nil}))
        reloaded.refreshDue(.manual,at:now)
        precondition(requests==2 && reloaded.state(.go).windows(at:now).isEmpty)
        reloaded.refreshDue(.smart,at:now)
        precondition(active.exitProtection==nil,"Ordinary background refresh must not block exit")
        try await settle(reloaded)
        precondition(requests==4)
        print("PASS separate zero credits and zero quota, per-window expiry, private preferences, resume and manual mode")

        age=200
        reloaded.refresh(.go)
        try await settle(reloaded)
        precondition(reloaded.state(.go).issue == .stale && reloaded.state(.go).windows(at:now).isEmpty)
        age=0
        fail = .unavailable
        reloaded.refresh(.go)
        try await settle(reloaded)
        precondition(reloaded.state(.go).windows(at:now).isEmpty && reloaded.state(.kilo).balance(at:now) != nil)
        fail=nil
        now.addTimeInterval(180)
        reloaded.refreshDue(.smart,at:now)
        try await settle(reloaded)
        precondition(reloaded.state(.go).windows(at:now).count==2)
        changed=true
        reloaded.refresh(.go)
        try await settle(reloaded)
        precondition(reloaded.state(.go).windows(at:now).isEmpty)
        changed=false
        let next=make(),before=requests
        next.refreshDue(.smart,at:now)
        try await settle(next)
        precondition(requests==before+1 && next.state(.kilo).balance(at:now) != nil && next.state(.go).windows(at:now).isEmpty)
        next.disconnect(.go)
        try await settle(next)
        shorter=now.addingTimeInterval(15)
        fail = .unavailable
        next.refresh(.kilo)
        try await settle(next)
        now.addTimeInterval(180)
        let expired=make(),attempts=requests
        expired.refreshDue(.smart,at:now)
        try await settle(expired)
        precondition(attempts==requests && expired.state(.kilo).balance(at:now)==nil)
        print("PASS failure clears only one service, temporary recovery, scope change and earlier expiration survive restart")
        expired.disconnect(.kilo)
        try await settle(expired)
        delay=true;shorter=nil;fail=nil
        expired.connect(.go,token:secret)
        try await Task.sleep(for:.milliseconds(50))
        expired.suspend()
        try await Task.sleep(for:.milliseconds(40))
        let count=await vault.count
        precondition(count==0 && !expired.state(.go).connected)
        delay=false
        let atPause=requests
        expired.connect(.go,token:secret)
        expired.refreshDue(.smart,at:now)
        try await settle(expired)
        precondition(requests==atPause,"pause must also block new requests")
        expired.paused=false
        await vault.fail(true)
        expired.connect(.go,token:secret)
        try await settle(expired)
        precondition(!expired.state(.go).connected)
        await vault.fail(false)
        expired.connect(.go,token:secret)
        try await settle(expired)
        precondition(expired.state(.go).connected)
        delay=true
        expired.refresh(.go)
        try await Task.sleep(for:.milliseconds(40))
        await vault.fail(true)
        expired.disconnect(.go)
        try await settle(expired)
        let recovered=make()
        precondition(recovered.state(.go).needsRemoval && !recovered.state(.go).connected)
        await vault.fail(false)
        recovered.disconnect(.go)
        try await settle(recovered)
        let total=await vault.count
        precondition(total==0 && !recovered.state(.go).needsRemoval && !expired.state(.go).connected)
        delay=false
        for reason in [Q.Issue.denied,.expired] {
            fail=nil
            recovered.connect(.go,token:secret)
            try await settle(recovered)
            fail=reason
            recovered.refresh(.go)
            try await settle(recovered)
            let relaunched=make(), previous=requests
            relaunched.refreshDue(.smart,at:now)
            try await settle(relaunched)
            precondition(previous==requests && relaunched.state(.go).issue==reason)
            recovered.disconnect(.go)
            try await settle(recovered)
        }
        fail = .limited
        recovered.connect(.go,token:secret)
        try await settle(recovered)
        let cooled=make(),atLimit=requests
        cooled.suspend()
        cooled.paused=false
        cooled.connect(.go,token:secret)
        try await settle(cooled)
        precondition(cooled.state(.go).limited(at:now) && requests==atLimit)
        now.addTimeInterval(901)
        precondition(!cooled.state(.go).limited(at:now))
        fail=nil
        await vault.holdWrite()
        let saving=Model(accounts:AccountCenter(nil,providers:recovered,detect:{_ in nil}))
        shorter=now.addingTimeInterval(15)
        recovered.connect(.kilo,token:secret)
        for _ in 0..<100 {
            if await vault.saving {break}
            try await Task.sleep(for:.milliseconds(10))
        }
        now.addTimeInterval(16)
        try await settle(recovered)
        let remaining=await vault.count
        precondition(remaining==0 && !make().state(.kilo).connected)
        shorter=nil
        print("PASS no rollback to older observation, cooldown persists, expired grant during Keychain prompt discarded")
        recovered.connect(.kilo,token:secret)
        for _ in 0..<100 {
            if await vault.saving {break}
            try await Task.sleep(for:.milliseconds(10))
        }
        let writing=await vault.saving
        precondition(writing)
        precondition(saving.exitProtection == .writing && saving.shouldDelayUpdate)
        recovered.stop()
        precondition(saving.exitProtection == .writing)
        try await Task.sleep(for:.milliseconds(215))
        let left=await vault.count
        precondition(saving.exitProtection==nil)
        precondition(left==0 && !make().state(.kilo).connected,"stop during keychain prompt must not revive grant")
        print("PASS no grant on pause, keychain refusal, late response after revoke, retry pending removal")
    }
}
