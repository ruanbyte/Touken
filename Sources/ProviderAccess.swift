import Foundation
import Observation
import Security
import CryptoKit

// Never read the CLI's login store. Each explicit grant owns a randomly
// addressed item. Validation builds have their own service namespace.
protocol ProviderVault:Sendable {
    func add(_ value:String,id:UUID,for provider:ProviderQuery.Provider) async throws
    func read(_ id:UUID,for provider:ProviderQuery.Provider) async throws -> String
    func remove(_ id:UUID,for provider:ProviderQuery.Provider) async throws
}

private actor ProviderKeychain:ProviderVault {
    enum Failure:Error {case locked}
    private func match(_ id:UUID,_ provider:ProviderQuery.Provider) throws -> [String:Any] {
        #if CANDIDATE_TEST
        throw Failure.locked
        #else
        guard let bundle=Bundle.main.bundleIdentifier,
              ["local.interaction.tokenpreview.live","local.interaction.tokenpreview.validation"].contains(bundle)
        else {throw Failure.locked}
        return [kSecClass as String:kSecClassGenericPassword,
                kSecAttrService as String:bundle+".official."+provider.rawValue,
                kSecAttrAccount as String:id.uuidString]
        #endif
    }
    func add(_ value:String,id:UUID,for provider:ProviderQuery.Provider) throws {
        var attributes=try match(id,provider)
        attributes[kSecAttrLabel as String]="Touken · "+(provider == .go ? "OpenCode Go":"Kilo")
        attributes[kSecValueData as String]=Data(value.utf8)
        guard SecItemAdd(attributes as CFDictionary,nil)==errSecSuccess else {throw Failure.locked}
    }
    func read(_ id:UUID,for provider:ProviderQuery.Provider) throws -> String {
        var query=try match(id,provider)
        query[kSecReturnData as String]=true
        query[kSecMatchLimit as String]=kSecMatchLimitOne
        var value:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&value)==errSecSuccess,
              let bytes=value as? Data,bytes.count<=16_384,let text=String(data:bytes,encoding:.utf8)
        else {throw Failure.locked}
        return text
    }
    func remove(_ id:UUID,for provider:ProviderQuery.Provider) throws {
        let query=try match(id,provider)
        let result=SecItemDelete(query as CFDictionary)
        guard result==errSecSuccess || result==errSecItemNotFound else {throw Failure.locked}
    }
}

// A subscription key proves which grant we queried, not which subscription
// local events belong to. No path from this type into forecasts or alerts.
@Observable final class ProviderAccess {
    typealias Service=ProviderQuery.Provider
    typealias Binding=ProviderQuery.Binding
    typealias Issue=ProviderQuery.Issue
    typealias Report=ProviderQuery.Report
    typealias Fetch = @MainActor (Service,String,Binding?,@escaping @Sendable (Binding) async -> Void) async throws -> Report

    fileprivate struct Grant:Codable {
        let id:UUID, digest:Data
        var binding:Binding
        var blocked:String?
    }
    // Record an intent before touching Keychain. A crash between the two
    // stores must never restart an unconfirmed or revoked authorization.
    fileprivate enum Record:Codable {
        case active(Grant)
        case removing(UUID)
    }
    struct State {
        fileprivate var record:Record?
        fileprivate var report:Report?
        fileprivate var attempt:Date?
        fileprivate var lastObservation:Date?
        fileprivate var retryAfter:Date?
        fileprivate var grant:Grant? {if case .active(let g)=record {return g};return nil}
        fileprivate(set) var busy=false
        fileprivate(set) var vaultFailure=false
        fileprivate(set) var issue:Issue?
        var connected:Bool {grant != nil}
        var needsRemoval:Bool {if case .removing=record {return true};return false}
        var review:Bool {grant?.blocked != nil}
        var binding:Binding? {grant?.binding}
        var alertGrant:UUID? {grant?.id}
        var alertStart:Date? {attempt}
        func expired(_ now:Date)->Bool {binding?.expires.map{$0<=now} ?? false}
        func current(at now:Date)->Report? {
            guard connected,!review,!vaultFailure,issue==nil,!expired(now),
                  let report,report.observed<=now,report.expires>now,
                  now.timeIntervalSince(report.observed)<300 else {return nil}
            return report
        }
        func windows(at now:Date)->[ProviderQuery.Window] {
            current(at:now)?.windows.filter{$0.expires>now && $0.reset>now} ?? []
        }
        func nextReadingTime(after now:Date)->Date? {
            guard let observed=report?.observed,observed>now,
                  balance(at:observed) != nil || !windows(at:observed).isEmpty else {return nil}
            return observed
        }
        // This comparison stays within one grant. Preserve provider order for
        // ties and keep separately authorized accounts out of shared alerts.
        static func priorityWindow(in windows:[ProviderQuery.Window])->ProviderQuery.Window? {
            windows.min { a,b in
                if a.limited != b.limited {return a.limited}
                return a.remaining < b.remaining
            }
        }
        func balance(at now:Date)->ProviderQuery.Balance? {current(at:now)?.balance}
        func limited(at now:Date)->Bool {
            (retryAfter ?? .distantPast)>now
        }
    }

    private var states=[Service:State]()
    var paused=false
    @ObservationIgnored private let prefs:UserDefaults?
    @ObservationIgnored private let vault:any ProviderVault
    @ObservationIgnored private let clock:()->Date
    @ObservationIgnored private let fetch:Fetch
    @ObservationIgnored private var jobs=[Service:Task<Void,Never>]()
    @ObservationIgnored private var tickets=[Service:UUID]()
    private static func key(_ service:Service)->String {"official.grant.v1."+service.rawValue}
    init(_ prefs:UserDefaults?,vault:(any ProviderVault)?=nil,clock:@escaping ()->Date=Date.init,fetch:Fetch?=nil) {
        self.prefs=prefs
        self.vault=vault ?? ProviderKeychain()
        self.clock=clock
        self.fetch=fetch ?? { service,token,expected,onBind in
            try await ProviderQuery.read(service,token:token,expected:expected,onBind:onBind)
        }
        for service in Service.allCases {
            if let data=prefs?.data(forKey:Self.key(service)),
               let record=try? JSONDecoder().decode(Record.self,from:data) {
                var restored=State(record:record)
                restored.issue=restored.grant?.blocked.flatMap(Issue.init(rawValue:))
                states[service]=restored
            }
            if let end=prefs?.object(forKey:Self.key(service)+".retry") as? Date,end>clock() {
                states[service,default:State()].retryAfter=end
                if !state(service).review {states[service]?.issue = .limited}
            }
        }
    }
    deinit {for job in jobs.values {job.cancel()}}
    func state(_ service:Service)->State {states[service] ?? State()}
    var enabled:Bool {states.values.contains(where:\.connected)}
    // New grants have no record until verification succeeds. Keychain
    // writes and removals both use a pending removal record until settled.
    var changingCredentials:Bool {states.values.contains{$0.busy && $0.needsRemoval}}
    var authorizing:Bool {states.values.contains{$0.busy && $0.record==nil}}
    @MainActor private func save(_ record:Record?,_ service:Service) {
        states[service,default:State()].record=record
        prefs?.set(record.flatMap{try? JSONEncoder().encode($0)},forKey:Self.key(service))
    }
    @MainActor private func cancel(_ service:Service) {
        tickets[service]=nil
        jobs.removeValue(forKey:service)?.cancel()
        states[service]?.busy=false
        states[service]?.report=nil
        states[service]?.attempt=nil
    }
    @MainActor func suspend() {
        paused=true
        for service in Service.allCases {
            if state(service).needsRemoval {cancelSave(service)} else {cancel(service)}
        }
    }
    @MainActor func cancelRefresh(_ service:Service) {
        guard state(service).connected else {return}
        cancel(service)
        states[service]?.attempt=clock()
    }
    @MainActor func stop() {
        for service in Service.allCases {
            if state(service).needsRemoval {cancelSave(service)} else {disconnect(service)}
        }
    }
    // An in-progress SecItemAdd can outlive the consent screen. Invalidate
    // its ticket and let the same job remove the item after the write returns.
    // A genuine deletion has no ticket and must run to completion.
    @MainActor private func cancelSave(_ service:Service) {
        if tickets.removeValue(forKey:service) != nil {jobs[service]?.cancel()}
    }
    @MainActor func disconnect(_ service:Service) {
        let prior=state(service)
        if prior.needsRemoval && prior.busy {cancelSave(service);return}
        cancel(service)
        states[service]=State(retryAfter:prior.retryAfter)
        guard let record=prior.record else {return}
        let id:UUID
        switch record {case .active(let g):id=g.id;case .removing(let old):id=old}
        save(.removing(id),service)
        states[service]?.busy=true
        jobs[service]=Task { @MainActor [weak self,vault] in
            do {
                try await vault.remove(id,for:service)
                self?.save(nil,service)
            } catch {self?.states[service]?.vaultFailure=true}
            self?.states[service]?.busy=false
            self?.jobs[service]=nil
        }
    }
    @MainActor func refreshDue(_ policy:RefreshPolicy,at now:Date) {
        guard !paused,let interval=policy.onlineInterval else {return}
        for service in Service.allCases {
            let s=state(service)
            guard s.connected,!s.busy,!s.review,!s.vaultFailure,!s.expired(now),
                  s.issue==nil || [.unavailable,.timeout,.stale,.limited].contains(s.issue) else {continue}
            let age=now.timeIntervalSince(s.attempt ?? .distantPast)
            let crossed=policy == .smart && s.report?.windows.contains(where:{$0.reset<=now})==true
            if age>=interval || age<0 || crossed {refresh(service)}
        }
    }
    @MainActor func connect(_ service:Service,token:String) {
        let value=token.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !paused,!state(service).busy,state(service).record==nil,!state(service).limited(at:clock()) else {return}
        guard !value.isEmpty,value.utf8.count<=16_384 else {
            states[service]=State(issue:.credential)
            return
        }
        request(service,provided:value)
    }
    @MainActor func refresh(_ service:Service) {
        let s=state(service)
        guard !paused,s.connected,!s.busy,!s.review,!s.expired(clock()),!s.limited(at:clock()) else {return}
        request(service,provided:nil)
    }
    private static func digest(_ token:String)->Data {Data(SHA256.hash(data:Data(token.utf8)))}

    // Restrict the deadline even if the subsequent meter request fails.
    @MainActor private func bind(_ binding:Binding,to service:Service,ticket:UUID) {
        guard tickets[service]==ticket,var g=state(service).grant else {return}
        let existing=g.binding
        guard existing.scope==binding.scope,existing.key==binding.key,existing.kind==binding.kind else {
            g.blocked=Issue.changed.rawValue
            save(.active(g),service)
            states[service]?.report=nil
            return
        }
        if let until=binding.expires,until<(existing.expires ?? .distantFuture) {
            g.binding=binding
            save(.active(g),service)
        }
    }

    @MainActor private func request(_ service:Service,provided:String?) {
        let ticket=UUID(), original=state(service).grant
        tickets[service]=ticket
        states[service,default:State()].busy=true
        states[service]?.attempt=clock()
        jobs[service]=Task { @MainActor [weak self,vault,fetch] in
            guard let self,self.tickets[service]==ticket else {return}
            defer {
                if self.tickets[service]==ticket {
                    self.tickets[service]=nil
                    self.states[service]?.busy=false
                    self.jobs[service]=nil
                }
            }
            do {
                let secret:String
                if let original {
                    secret=try await vault.read(original.id,for:service)
                    guard self.tickets[service]==ticket else {return}
                    guard Self.digest(secret)==original.digest else {throw Issue.changed}
                    guard !self.state(service).expired(self.clock()) else {throw Issue.expired}
                } else if let provided {secret=provided}
                else {return}
                let report=try await fetch(service,secret,original?.binding) { [weak self] binding in
                    await self?.bind(binding,to:service,ticket:ticket)
                }
                guard self.tickets[service]==ticket else {return}
                self.bind(report.binding,to:service,ticket:ticket)
                guard !self.state(service).review else {throw Issue.changed}
                let now=self.clock()
                guard report.observed >= (self.state(service).lastObservation ?? .distantPast),
                      report.observed<=now,report.expires>now,!self.state(service).expired(now) else {throw Issue.stale}
                if original==nil {
                    guard self.prefs != nil else {throw ProviderKeychain.Failure.locked}
                    let id=UUID()
                    self.save(.removing(id),service)
                    do {try await vault.add(secret,id:id,for:service)}
                    catch {
                        self.save(nil,service)
                        if self.tickets[service] != ticket {
                            self.states[service]=State()
                            self.jobs[service]=nil
                            return
                        }
                        throw error
                    }
                    let current=self.tickets[service]==ticket
                    guard current,(report.binding.expires ?? .distantFuture)>self.clock() else {
                        self.states[service]?.busy=false
                        self.disconnect(service)
                        if current {self.states[service]?.issue = .expired}
                        return
                    }
                    self.save(.active(Grant(id:id,digest:Self.digest(secret),binding:report.binding)),service)
                }
                self.states[service]?.report=report
                self.states[service]?.lastObservation=report.observed
                self.states[service]?.issue=nil
                self.states[service]?.vaultFailure=false
            } catch {
                guard self.tickets[service]==ticket else {return}
                self.states[service]?.report=nil
                self.states[service]?.vaultFailure = !(error is Issue)
                self.states[service]?.issue=error as? Issue
                if error as? Issue == .limited {
                    let end=self.clock().addingTimeInterval(900)
                    self.states[service]?.retryAfter=end
                    self.prefs?.set(end,forKey:Self.key(service)+".retry")
                }
                if let issue=error as? Issue,[.changed,.expired,.denied,.credential].contains(issue),var g=self.state(service).grant {
                    g.blocked=issue.rawValue
                    self.save(.active(g),service)
                }
            }
        }
    }
}
