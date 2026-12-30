import Foundation
import Observation
import CryptoKit

enum PhoneChannel:String,Codable,CaseIterable,Sendable {
    case bark, wechat, telegram
    // Keep older ledgers decodable. Only these channels may connect or deliver.
    static let available: [Self] = [.bark, .wechat]
    var title:String {
        switch self {
        case .bark:return "Bark"
        case .wechat:return L("微信 · Server酱","WeChat · ServerChan")
        case .telegram:return "Telegram Bot"
        }
    }
}
enum PushResult:Equatable,Sendable { case accepted,unknown,invalid,limited(Int),failed }

func alertDigest(_ parts:String...)->String {
    Data(SHA256.hash(data:Data(parts.joined(separator:"\u{0}").utf8))).base64EncodedString()
}

extension Model {
    @MainActor func goAlertReadings(at now:Date)->[(binding:String,meter:String,value:AllowanceValue)] {
        let s=accounts.providers.state(.go)
        guard quota,!accounts.requestsPaused,let report=s.current(at:now),
              let grant=s.alertGrant,report.binding==s.binding else {return []}
        let binding=alertDigest("go",grant.uuidString,report.binding.scope)
        return s.windows(at:now).map { w in
            var v=AllowanceValue(client:5,period:w.label,remaining:Double(w.remaining)/100,reset:w.reset,
                                 observed:report.observed,minutes:0,verifiedAccount:true)
            v.alertID=alertDigest(binding,w.period)
            return (binding,w.period,v)
        }
    }
}

struct AlertItem:Identifiable {
    let value:AllowanceValue
    let started:Date
    let explicit:Bool
    var id:String {value.alertID}
    var tool:String {value.client==5 ? "OpenCode Go":clients[value.client]}
    var name:String {tool+" · "+value.period}

    @MainActor static func current(_ model:Model,_ now:Date)->[Self] {
        var items=model.verifiedAllowances(at:now).compactMap { r -> Self? in
            let state=model.accounts.state(r.key.issuer)
            guard !state.busy,let start=state.lastAttempt else {return nil}
            return Self(value:r.value,started:start,explicit:r.key.meter == .onDemand)
        }
        let go=model.accounts.providers.state(.go)
        if !go.busy,let start=go.alertStart {
            items += model.goAlertReadings(at:now).map { Self(value:$0.value,started:start,explicit:true) }
        }
        return items
    }
}

// Missing Mac overrides retain the previous native behavior. Remote rules
// instead require an exact grant for the account and meter, even after restart.
struct AlertRules:Codable,Equatable {
    static let levels=[5,10,20,30]
    var enabled=false
    var details=false
    var level=5
    var overrides=[Int:Int]()
    var selected=Set<String>()
    var excluded=Set<String>()
    var target:UUID?
    var since=Date.distantFuture
    func threshold(_ v:AllowanceValue,mac:Int?=nil)->Int {
        if mac == nil {
            guard enabled,target != nil,selected.contains(v.alertID) else {return 0}
        } else if v.client==5 && !selected.contains(v.alertID) {return 0}
        guard !excluded.contains(v.alertID),mac != 0 else {return 0}
        let threshold=overrides[v.client] ?? mac ?? level
        return Self.levels.contains(threshold) ? threshold:0
    }
}

// A later deadline alone can be a correction. A higher reading alone can
// be a refund. Require both a changed window and a verified recovery.
// Keep an elapsed boundary until recovery, even if the first new sample
// was already low. Never persist a balance or use the wall clock to rearm.
enum AlertCycle {
    static func boundary(after prior:Date,notifiedAtLevel:Int?,value:AllowanceValue,
                         reset:Date,level:Int)->Date? {
        let elapsed=value.observed >= prior
        let changed=reset.timeIntervalSince1970.rounded(.down) != prior.timeIntervalSince1970.rounded(.down)
        if (elapsed || changed) && !QuotaEntry.isLow(value.remaining,threshold:max(level,notifiedAtLevel ?? level)) {
            return nil
        }
        return elapsed ? prior:reset
    }
}

struct PushLedger:Codable {
    enum Status:String,Codable { case pending,accepted,unknown }
    struct Entry:Codable,Equatable {
        var until:Date
        var status:Status
        let attempt:UUID
        var level:Int?
    }
    var entries=[String:Entry]()
    var retry:Date?
    var last:Date?
    var outcome:String?
    mutating func candidates(_ items:[AlertItem],rules:AlertRules,at now:Date)->[AlertItem] {
        guard retry.map({$0<=now}) ?? true else {return []}
        return items.filter { item in
            let v=item.value,level=rules.threshold(v)
            guard level>0,v.verifiedAccount,!item.id.isEmpty,item.started>max(rules.since,retry ?? .distantPast),item.started<=now,
                  v.observed<=now,now.timeIntervalSince(v.observed)<300,
                  v.remaining.isFinite,(0...1).contains(v.remaining),let reset=v.reset,reset>now,
                  reset <= Date.distantFuture else {return false}
            if let previous=entries[item.id] {
                guard previous.status != .pending else {return false}
                if let boundary=AlertCycle.boundary(after:previous.until,notifiedAtLevel:previous.level,
                                                     value:v,reset:reset,level:level) {
                    entries[item.id]?.until=boundary
                } else {entries[item.id]=nil}
                return false
            }
            return QuotaEntry(value:v).isLow(threshold:level)
        }.sorted { ($0.value.remaining,$0.id)<($1.value.remaining,$1.id) }
    }
    mutating func reserve(_ items:[AlertItem],id:UUID,rules:AlertRules?=nil) {
        for item in items {
            if let reset=item.value.reset {
                entries[item.id]=Entry(until:reset,status:.pending,attempt:id,level:rules?.threshold(item.value))
            }
        }
    }
    mutating func finish(_ id:UUID,_ result:PushResult,now:Date) {
        let keys=entries.filter{$0.value.attempt==id}.map(\.key)
        guard !keys.isEmpty else {return}
        last=now
        for key in keys {
            switch result {
            case .accepted:entries[key]?.status = .accepted;outcome="accepted"
            case .unknown:entries[key]?.status = .unknown;outcome="unknown"
            case .failed,.invalid,.limited:
                entries.removeValue(forKey:key)
                outcome=result == .invalid ? "invalid":"failed"
                retry=now.addingTimeInterval(60)
                if case .limited(let seconds)=result {
                    outcome="limited";retry=now.addingTimeInterval(Double(max(60,seconds)))
                }
            }
        }
    }
}

struct AlertMessage {
    let title:String,body:String
    init(_ items:[AlertItem],details:Bool,channel:PhoneChannel?=nil) {
        guard details,let first=items.first else {
            #if TOUKEN_ALERT_DEMO
            title=L("Touken · 演示 · 订阅额度提醒","Touken · Demo · Quota alert")
            #else
            title=L("Touken · 订阅额度提醒","Touken · Quota alert")
            #endif
            body=L("有额度已降至提醒比例或更低，请查看最新用量。","A quota reached your alert level. Check the latest usage.")
            return
        }
        let format=DateFormatter()
        format.locale=AppLanguage.locale
        format.dateFormat="yyyy-MM-dd HH:mm Z"
        func line(_ item:AlertItem)->String {
            item.name+" · "+QuotaEntry.lowText(item.value.remaining)
        }
        // WeChat's service card can truncate the end of a title. Keep the
        // amount first, and make the detail page useful without the title.
        if items.count==1 && channel == .wechat {
            title=QuotaEntry.remainingText(first.value.remaining)+" · "+first.name
        } else {
            title=items.count==1 ? line(first):L("Touken · \(items.count) 项额度偏低","Touken · \(items.count) low quotas")
        }
        body=items.map { item in
            let value=item.value
            let dates=L("查询 ","Checked ")+format.string(from:value.observed)+(value.reset.map { L(" · 预计重置 "," · Resets ")+format.string(from:$0) } ?? "")
            if channel == .wechat {return line(item)+"\n\n"+dates}
            return (items.count>1 ? line(item)+"\n":"")+dates
        }.joined(separator:channel == .wechat ? "\n\n":"\n")
    }
}

@MainActor @Observable final class QuotaAlerts {
    static let shared=QuotaAlerts()
    private let file:URL?
    private var store:UserDefaults
    private let key="quota.alertRules.v1"
    private let pauseKey="quota.alertRules.recoveryRequired"
    private struct Settings:Codable {
        var mac=AlertRules()
        var phone=[PhoneChannel:AlertRules]()
        var ledger=[PhoneChannel:PushLedger]()

        // A damaged section must not erase unrelated local rules or re-arm
        // previous alerts. Never salvage a remote authorization.
        static func salvaged(_ data:Data)->Settings {
            struct Mac:Decodable {let mac:AlertRules}
            struct History:Decodable {let ledger:[PhoneChannel:PushLedger]}
            let decoder=JSONDecoder()
            return Settings(mac:(try? decoder.decode(Mac.self,from:data))?.mac ?? AlertRules(),
                            ledger:(try? decoder.decode(History.self,from:data))?.ledger ?? [:])
        }

        mutating func closePending() {
            for channel in PhoneChannel.allCases {
                guard var book=ledger[channel] else {continue}
                for entry in book.entries.values where entry.status == .pending {
                    book.finish(entry.attempt,.unknown,now:Date())
                }
                ledger[channel]=book
            }
        }
    }
    private var settings=Settings()
    private var unreadable=false
    private(set) var revision=0
    private(set) var saveFailed=false
    private var jobs=[PhoneChannel:Task<Void,Never>]()
    private enum Pause {case checksStopped, deliveryOnly}
    private var pause:Pause?
    private var resumeAfter=Date.distantPast
    private var queued=Set<PhoneChannel>()
    private let connections:PhoneConnections
    private let transport:AlertTransport

    init(defaults:UserDefaults?=nil,file:URL?=nil,connections:PhoneConnections?=nil,transport:AlertTransport=AlertTransport()) {
        #if CANDIDATE_TEST
        self.file=file
        store=defaults ?? UserDefaults(suiteName:"alert.fixture."+UUID().uuidString)!
        #else
        self.file=file ?? History.location.appendingPathComponent("quota-alerts.json")
        store=defaults ?? .standard
        #endif
        self.connections=connections ?? .shared
        self.transport=transport
        saveFailed=store.bool(forKey:pauseKey)
        do {
            if let data=try storedData() {
                if let value=try? JSONDecoder().decode(Settings.self,from:data) {
                    settings=value
                } else {
                    settings=Settings.salvaged(data)
                    unreadable=true
                    pauseForRecovery()
                }
                settings.closePending()
            }
        } catch {unreadable=true;pauseForRecovery()}
        self.connections.onRevoke={ [weak self] channel in self?.revoke(channel) }
        self.connections.onReverified={ [weak self] channel,id in
            guard let self else {return}
            let rule=self.rules(channel)
            guard rule.enabled,rule.target==id else {return}
            // Resume this rule from confirmation, never from a low reading
            // collected before the destination became usable again.
            self.configure(rule,for:channel)
        }
    }
    private func storedData() throws -> Data? {
        guard let file else {return store.data(forKey:key)}
        do {return try Data(contentsOf:file)}
        catch CocoaError.fileReadNoSuchFile {return nil}
    }
    private func pauseForRecovery() {
        // A failed write can leave a previously enabled rule on disk.
        // Keep the pause across restarts, independently of that file.
        saveFailed=true
        store.set(true,forKey:pauseKey)
    }
    @discardableResult private func save(_ proposed:Settings?=nil)->Bool {
        guard !saveFailed else {return false}
        do {
            try persist(proposed ?? settings)
            if let proposed {settings=proposed}
            return true
        }
        catch {pauseForRecovery();return false}
    }
    private func persist(_ value:Settings) throws {
        let data=try JSONEncoder().encode(value)
        // Commit the reservation before the request, even if the app exits mid-send.
        if let file {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
            try data.write(to:file,options:.atomic)
        } else {
            store.set(data,forKey:key)
            guard store.data(forKey:key)==data else {throw CocoaError(.fileWriteUnknown)}
        }
    }
    // User-confirmed only. Do not touch Keychain or resurrect phone grants.
    @discardableResult func rebuildSettings()->Bool {
        guard saveFailed else {return false}
        for c in PhoneChannel.allCases {stop(c)}
        var rebuilt=settings
        do {
            if let data=try storedData() {
                if unreadable {rebuilt=Settings.salvaged(data)}
                if (try? JSONDecoder().decode(Settings.self,from:data)) == nil {
                    if let file {
                        let backup=file.appendingPathExtension("damaged-"+UUID().uuidString)
                        try data.write(to:backup,options:.withoutOverwriting)
                    } else {
                        store.set(data,forKey:key+".damaged")
                    }
                }
            }
            rebuilt.closePending()
            rebuilt.phone.removeAll()
            rebuilt.ledger=rebuilt.ledger.filter{PhoneChannel.available.contains($0.key)}
            try persist(rebuilt)
        } catch {return false}
        settings=rebuilt
        unreadable=false
        store.removeObject(forKey:pauseKey)
        saveFailed=false
        revision+=1
        return true
    }
    func rules(_ c:PhoneChannel?)->AlertRules {
        guard let c else {return settings.mac}
        return settings.phone[c] ?? AlertRules()
    }
    func ledger(_ c:PhoneChannel)->PushLedger {settings.ledger[c] ?? PushLedger()}
    func macThreshold(_ value:AllowanceValue,defaultValue:Int)->Int {
        settings.mac.threshold(value,mac:defaultValue)
    }
    func configure(_ rules:AlertRules,for channel:PhoneChannel?) {
        guard !saveFailed else {return}
        var rule=rules
        if let channel {
            guard PhoneChannel.available.contains(channel) else {return}
            if rule.enabled {
                guard let ref=connections.reference(channel),rule.target==ref,!rule.selected.isEmpty else {return}
                rule.since=Date()
            }
            stop(channel)
            settings.phone[channel]=rule
            save()
        } else {
            // Mac alerts keep running during recovery. Never make an unsaved
            // override eligible for delivery or carry it into a rebuild.
            var proposed=settings
            proposed.mac=rule
            guard save(proposed) else {return}
        }
        revision+=1
    }
    private func stop(_ c:PhoneChannel) {
        jobs[c]?.cancel()
        var book=ledger(c)
        for entry in book.entries.values where entry.status == .pending {
            book.finish(entry.attempt,.unknown,now:Date())
        }
        settings.ledger[c]=book
    }
    private func revoke(_ c:PhoneChannel) {
        stop(c)
        settings.ledger[c]?.last=nil
        settings.ledger[c]?.outcome=nil
        if !PhoneChannel.available.contains(c) {settings.ledger[c]=nil}
        settings.phone.removeValue(forKey:c)
        save();revision+=1
    }
    func disconnectAll() {
        for channel in PhoneChannel.allCases {
            revoke(channel)
            connections.disconnect(channel)
        }
    }
    private func allowed(_ model:Model)->Bool {
        model.connected && model.quota && !model.privacy && !model.clearing && !model.readingBlocked &&
        !model.accounts.requestsPaused && model.rules.allSuspended==nil && !saveFailed
    }
    private func ready(_ c:PhoneChannel,_ rule:AlertRules)->Bool {
        rule.enabled && rule.target != nil && connections.reference(c)==rule.target && !connections.inaccessible(c)
    }
    func requireFreshReadings(at now:Date) {
        resumeAfter=now
        if !jobs.isEmpty {for c in jobs.keys {stop(c)};save()}
    }
    func refresh(_ model:Model,now:Date) {
        guard allowed(model) else {
            if pause == nil {requireFreshReadings(at:now)}
            pause=model.accounts.requestsPaused ? .checksStopped:.deliveryOnly
            return
        }
        // Suspend Requests clears readings and cancels in-flight checks. Resume
        // All starts a new check before the menu observes the change. Keep that
        // check, but discard readings collected while only delivery was paused.
        if pause == .deliveryOnly {resumeAfter=now}
        pause=nil
        let active=PhoneChannel.available.filter{ready($0,rules($0))}
        guard !active.isEmpty else {return}
        let items=AlertItem.current(model,now).filter{$0.started>resumeAfter}
        for c in active {
            if jobs[c] != nil {queued.insert(c);continue}
            let rule=rules(c)
            var book=ledger(c)
            let previous=book.entries
            let hits=book.candidates(items,rules:rule,at:now)
            if book.entries != previous {
                settings.ledger[c]=book;save()
            }
            guard !hits.isEmpty,!saveFailed else {continue}
            jobs[c]=Task { [weak self,weak model] in
                guard let self else {return}
                defer {
                    self.jobs[c]=nil
                    if self.queued.remove(c) != nil,let model {self.refresh(model,now:Date())}
                }
                guard let model,let destination=await self.connections.destination(c),
                      !Task.isCancelled,self.allowed(model),self.ready(c,rule),self.rules(c)==rule else {return}
                let date=Date()
                var current=self.ledger(c)
                let fresh=AlertItem.current(model,date).filter{$0.started>self.resumeAfter}
                let valid=current.candidates(fresh,rules:rule,at:date)
                guard !valid.isEmpty else {
                    // The reading can recover while the Keychain is unlocked.
                    if current.entries != self.ledger(c).entries {self.settings.ledger[c]=current;self.save()}
                    return
                }
                let message=AlertMessage(valid,details:rule.details,channel:c)
                let ticket=UUID()
                current.reserve(valid,id:ticket,rules:rule)
                self.settings.ledger[c]=current
                guard self.save() else {return}
                let result=await self.transport.send(destination,title:message.title,body:message.body)
                guard self.connections.reference(c)==rule.target, self.rules(c)==rule, !Task.isCancelled else {return}
                var latest=self.ledger(c)
                latest.finish(ticket,result,now:Date())
                self.settings.ledger[c]=latest
                if result == .invalid,self.connections.reference(c)==rule.target {
                    self.settings.phone[c]?.enabled=false
                    self.connections.reject(c);self.revision+=1
                }
                self.save()
            }
        }
    }
}
