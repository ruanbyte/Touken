import Foundation
import SwiftUI

@main @MainActor enum PhoneConnectionsTests {
    private actor Vault: PhoneVault {
        var items = [UUID:PushDestination]()
        var failRemoval = false
        var failReading = false
        var hold = false
        var paused: CheckedContinuation<Void,Never>?
        enum Failure: Error {case locked}
        func lockRemoval(_ v: Bool) {failRemoval = v}
        func lockRead(_ v: Bool) {failReading = v}
        func holdWrite() {hold = true}
        func waiting() -> Bool {paused != nil}
        func release() {paused?.resume();paused = nil;hold = false}
        func add(_ value: PushDestination,id:UUID) async throws {
            if hold {await withCheckedContinuation {paused = $0}}
            items[id] = value
        }
        func remove(_ channel:PhoneChannel,id:UUID) throws {
            guard !failRemoval else {throw Failure.locked}
            items[id] = nil
        }
        func read(_ channel:PhoneChannel,id:UUID,interactive:Bool) throws -> PushDestination {
            guard !failReading, let target = items[id],target.channel == channel else {throw Failure.locked}
            return target
        }
    }

    static func main() async throws {
        let name = "fixture.phone."+UUID().uuidString
        let prefs = UserDefaults(suiteName:name)!
        defer {prefs.removePersistentDomain(forName:name)}
        let vault = Vault()
        var now = Date()
        var codes = [PhoneChannel:String]()
        var calls = 0
        var revoked = [PhoneChannel]()
        var result = PushResult.accepted
        let secret = "fixture-secret-123456"
        func launch() -> PhoneConnections {
            let center = PhoneConnections(prefs,vault:vault,clock:{now},prepare:{ channel,input,link in
                guard input == secret else {throw AlertTransport.Issue.input}
                return PushDestination(channel:channel,key:input,chatID:channel == .telegram ? 23456789 : nil)
            },send:{ target,title,body in
                calls += 1
                let code = String(title.suffix(6))
                precondition(Int(code) != nil && title == "Touken · "+code && body == "Touken")
                codes[target.channel] = code
                return result
            })
            center.onRevoke = {revoked.append($0)}
            return center
        }
        var manager = launch()
        func idle(_ channel:PhoneChannel) async {
            for _ in 0..<500 where manager.state(channel).busy {try? await Task.sleep(for:.milliseconds(2))}
            precondition(!manager.state(channel).busy)
        }
        func test(_ channel:PhoneChannel,_ text:String) async {
            now.addTimeInterval(20)
            manager.test(channel,input:text)
            await idle(channel)
        }
        precondition(PhoneChannel.available == [.bark, .wechat])
        precondition(!manager.test(.telegram,input:secret))
        precondition(calls == 0)
        for channel in PhoneChannel.available {
            precondition(manager.reference(channel) == nil)
            await test(channel,secret)
            precondition(manager.reference(channel) == nil && manager.state(channel).waiting)
            manager.verify(channel,code:"invalid")
            precondition(manager.reference(channel) == nil)
            now.addTimeInterval(301)
            manager.verify(channel,code:codes[channel]!)
            precondition(manager.reference(channel) == nil && !manager.state(channel).waiting)
            await test(channel,secret)
            manager.cancel(channel)
            manager.verify(channel,code:codes[channel]!)
            precondition(manager.reference(channel) == nil)
            await test(channel,secret)
            manager.verify(channel,code:codes[channel]!)
            await idle(channel)
            let id = manager.reference(channel)
            precondition(id != nil)
            await test(channel,"")
            manager.verify(channel,code:codes[channel]!)
            precondition(manager.reference(channel) == id)
        }
        let saved = String(describing:prefs.persistentDomain(forName:name))
        precondition(!saved.contains(secret) && !saved.contains("23456789"))
        for value in (prefs.persistentDomain(forName:name) ?? [:]).values {
            guard let data = value as? Data,let text = String(data:data,encoding:.utf8) else {fatalError()}
            precondition(!text.contains(secret) && !text.contains("23456789"))
        }
        let oldCalls = calls
        manager = launch()
        precondition(calls == oldCalls)
        for channel in PhoneChannel.available {
            let savedTarget = await manager.destination(channel)
            precondition(savedTarget?.channel == channel)
        }
        await vault.lockRead(true)
        let target = await manager.destination(.bark)
        precondition(target == nil && manager.inaccessible(.bark))
        await vault.lockRead(false)
        await test(.bark,"")
        manager.verify(.bark,code:codes[.bark]!)
        precondition(!manager.inaccessible(.bark))
        // A provider's explicit rejection of an existing target must survive a
        // restart. Network failures and a cancelled challenge do not revoke it.
        let originalWechat=manager.reference(.wechat)!
        result = .failed
        await test(.wechat,"")
        manager=launch()
        let afterFailure=await manager.destination(.wechat)
        precondition(afterFailure?.channel == .wechat && manager.reference(.wechat)==originalWechat)
        result = .invalid
        await test(.wechat,"")
        precondition(manager.inaccessible(.wechat) && !manager.state(.wechat).waiting)
        manager=launch()
        let rejected=await manager.destination(.wechat)
        let unaffected=await manager.destination(.bark)
        precondition(rejected==nil && manager.inaccessible(.wechat),"Rejected destination became active after restart")
        precondition(manager.reference(.wechat)==originalWechat && unaffected?.channel == .bark)
        result = .accepted
        await test(.wechat,"")
        precondition(manager.state(.wechat).waiting && manager.inaccessible(.wechat))
        manager.cancel(.wechat)
        manager=launch()
        precondition(manager.inaccessible(.wechat))
        await test(.wechat,"")
        manager.verify(.wechat,code:codes[.wechat]!)
        manager=launch()
        let verified=await manager.destination(.wechat)
        precondition(verified?.channel == .wechat && manager.reference(.wechat)==originalWechat && revoked.isEmpty)
        print("PASS invalid retest stays paused across restart until receipt is confirmed, temporary failure and other channel unaffected")
        await vault.lockRemoval(true)
        manager.disconnect(.bark)
        precondition(manager.reference(.bark) == nil && revoked == [.bark])
        await idle(.bark)
        manager = launch()
        precondition(manager.needsRemoval(.bark) && manager.reference(.bark) == nil && manager.reference(.wechat) != nil)
        precondition(manager.pendingRemovals == [.bark])
        await vault.lockRemoval(false)
        manager.retryRemovals()
        await idle(.bark)
        precondition(manager.pendingRemovals.isEmpty && manager.reference(.wechat) != nil)
        result = .unknown
        await test(.bark,secret)
        precondition(!manager.state(.bark).waiting && manager.reference(.bark) == nil)
        result = .accepted
        await vault.holdWrite()
        await test(.bark,secret)
        manager.verify(.bark,code:codes[.bark]!)
        for _ in 0..<500 {
            if await vault.waiting() {break}
            try? await Task.sleep(for:.milliseconds(2))
        }
        let paused = await vault.waiting()
        precondition(paused)
        manager.disconnect(.bark)
        await vault.release()
        await idle(.bark)
        let items = await vault.items
        precondition(items.count == 1 && manager.reference(.bark) == nil && !manager.needsRemoval(.bark))
        print("PASS phone pairing, expiration, cancellation, retesting, isolated grants, restart, lock, removal retry, late write cleanup")

        let initialCalls=calls
        let wechat=manager.reference(.wechat)!
        let legacy=UUID(),legacyKey="quota.phone.target.v1.telegram"
        try await vault.add(PushDestination(channel:.telegram,key:secret,chatID:23456789),id:legacy)
        prefs.set(try JSONSerialization.data(withJSONObject:["verified":["_0":legacy.uuidString]]),forKey:legacyKey)
        manager=launch()
        let retired=await manager.destination(.telegram)
        precondition(retired==nil && manager.reference(.telegram)==nil && !manager.test(.telegram,input:""))
        precondition(manager.retiredConnections == [.telegram] && calls==initialCalls)

        let fm=FileManager.default,root=Sample.fixtureRoot.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let file=root.appendingPathComponent("quota-alerts.json")
        let damaged=Data("{corrupt".utf8)
        try damaged.write(to:file)
        func openAlerts()->QuotaAlerts {
            QuotaAlerts(defaults:prefs,file:file,connections:manager,transport:AlertTransport(request:{_ in fatalError("Unexpected request")}))
        }
        var alerts=openAlerts()
        precondition(alerts.saveFailed)
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let accounts=AccountCenter(nil,detect:{_ in nil},login:{_,_,_ in fatalError()},fetch:{_,_ in fatalError()})
        defer {accounts.stop()}
        let model=Model(preferences:prefs,accounts:accounts)
        let view=PhoneAlertPreferences(model:model,connections:manager,alerts:alerts)
        let host=NSHostingView(rootView:view.preferencesGroup().frame(width:500).background(Color(nsColor:.windowBackgroundColor)))
        host.frame=NSRect(origin:.zero,size:host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:Sample.out.appendingPathComponent("phone-recovery.png"))
        await vault.lockRemoval(true)
        manager.disconnect(.telegram)
        await idle(.telegram)
        precondition(manager.needsRemoval(.telegram) && manager.state(.telegram).error != nil)
        manager=launch()
        alerts=openAlerts()
        precondition(manager.retiredConnections == [.telegram] && manager.needsRemoval(.telegram))
        await vault.lockRemoval(false)
        manager.disconnect(.telegram)
        await idle(.telegram)
        let remaining=await vault.items
        precondition(manager.retiredConnections.isEmpty && prefs.data(forKey:legacyKey)==nil)
        precondition(remaining.count==1 && remaining[wechat] != nil && manager.reference(.wechat)==wechat && calls==initialCalls)
        print("PASS retired connection visible, inert, removal retried across restart, other credentials preserved")

        var phone=AlertRules()
        phone.target=wechat;phone.enabled=true;phone.selected=["quota"]
        alerts.configure(phone,for:.wechat)
        alerts.refresh(model,now:Date())
        let original=try Data(contentsOf:file)
        precondition(original==damaged && alerts.saveFailed && !alerts.rules(.wechat).enabled)
        precondition(alerts.rebuildSettings() && !alerts.saveFailed)
        let backups=try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0 != file}
        precondition(backups.count==1)
        let backup=try Data(contentsOf:backups[0])
        precondition(backup==damaged)
        alerts=openAlerts()
        precondition(!alerts.saveFailed && alerts.rules(.wechat)==AlertRules() && manager.reference(.wechat)==wechat)
        precondition(!alerts.rebuildSettings())
        let mac=AlertRules(overrides:[2:20])
        let disabled=AlertRules(overrides:[2:0])
        let sample=AllowanceValue(client:2,period:"Week",remaining:0.15,reset:now+3600,observed:now,minutes:10080,verifiedAccount:true)
        alerts.configure(disabled,for:nil)
        let stale=root.appendingPathComponent("prior.json")
        try fm.moveItem(at:file,to:stale)
        try fm.createDirectory(at:file,withIntermediateDirectories:false)
        alerts.configure(mac,for:nil)
        precondition(alerts.saveFailed && alerts.rules(nil)==disabled && alerts.macThreshold(sample,defaultValue:5)==0,
                     "A failed Mac rule edit enabled a previously disabled platform")
        try fm.removeItem(at:file)
        try fm.moveItem(at:stale,to:file)
        precondition(alerts.rebuildSettings() && alerts.rules(nil)==disabled)
        alerts=openAlerts()
        precondition(!alerts.saveFailed && alerts.rules(nil)==disabled)
        alerts.configure(mac,for:nil)
        precondition(alerts.macThreshold(sample,defaultValue:5)==20)
        print("PASS failed Mac override never applied, last saved rule survived repair and restart, successful edit applied")
        alerts.configure(phone,for:.wechat)
        precondition(alerts.rules(.wechat).enabled)

        // Force an atomic-write failure, then put the stale enabled file back.
        try fm.moveItem(at:file,to:stale)
        try fm.createDirectory(at:file,withIntermediateDirectories:false)
        phone.enabled=false
        alerts.configure(phone,for:.wechat)
        precondition(alerts.saveFailed && !alerts.rebuildSettings())
        try fm.removeItem(at:file)
        try fm.moveItem(at:stale,to:file)
        alerts=openAlerts()
        precondition(alerts.saveFailed && alerts.rules(.wechat).enabled)
        alerts.refresh(model,now:Date())
        precondition(alerts.rebuildSettings())
        alerts=openAlerts()
        precondition(!alerts.saveFailed && alerts.rules(.wechat)==AlertRules() && alerts.rules(nil)==mac)
        precondition(manager.reference(.wechat)==wechat && calls==initialCalls)
        var partial=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
        partial["phone"]="bad rules"
        try JSONSerialization.data(withJSONObject:partial).write(to:file)
        alerts=openAlerts()
        precondition(alerts.saveFailed && alerts.rules(nil)==mac && alerts.rules(.wechat)==AlertRules())
        precondition(alerts.rebuildSettings())
        alerts=openAlerts()
        precondition(!alerts.saveFailed && alerts.rules(nil)==mac && alerts.rules(.wechat)==AlertRules())
        print("PASS corrupt rules backed up, persisted pause after failed write, Mac overrides retained, phone requires renewed opt-in")

        // Disconnect All may close Settings before the keychain responds. The welcome
        // screen must recover every pending deletion without reactivating any channel.
        for channel in [PhoneChannel.bark,.telegram] {
            let id=UUID()
            try await vault.add(PushDestination(channel:channel,key:secret,chatID:channel == .telegram ? 23456789:nil),id:id)
            prefs.set(try JSONSerialization.data(withJSONObject:["verified":["_0":id.uuidString]]),
                      forKey:"quota.phone.target.v1."+channel.rawValue)
        }
        manager=launch()
        alerts=openAlerts()
        await vault.lockRemoval(true)
        alerts.disconnectAll()
        for channel in PhoneChannel.allCases {await idle(channel)}
        manager=launch()
        precondition(manager.pendingRemovals==PhoneChannel.allCases && !model.connected)
        precondition(PhoneChannel.allCases.allSatisfy {manager.reference($0)==nil})
        let recovery=NSHostingView(rootView:PhoneRemovalRecovery(connections:manager).frame(width:544))
        precondition(recovery.fittingSize.height>0)
        await vault.lockRemoval(false)
        manager.retryRemovals()
        for channel in PhoneChannel.allCases {await idle(channel)}
        manager=launch()
        let empty=await vault.items.isEmpty
        precondition(empty && manager.pendingRemovals.isEmpty && calls==initialCalls && !model.connected)
        print("PASS welcome retries all disabled phone credentials after disconnect and restart without reconnecting or sending")
    }
}
