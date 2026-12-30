import Foundation
import Observation
import Security
import LocalAuthentication

protocol PhoneVault: Sendable {
    func add(_ value: PushDestination, id: UUID) async throws
    func read(_ channel: PhoneChannel, id: UUID, interactive: Bool) async throws -> PushDestination
    func remove(_ channel: PhoneChannel, id: UUID) async throws
}

private actor PhoneKeychain: PhoneVault {
    enum Failure: Error { case inaccessible }

    private func match(_ channel: PhoneChannel, _ id: UUID) throws -> [String:Any] {
        #if CANDIDATE_TEST
        throw Failure.inaccessible
        #else
        guard let bundle = Bundle.main.bundleIdentifier,
              ["local.interaction.tokenpreview.live","local.interaction.tokenpreview.validation"].contains(bundle)
        else { throw Failure.inaccessible }
        return [kSecClass as String:kSecClassGenericPassword,
                kSecAttrSynchronizable as String:false,
                kSecAttrService as String:bundle+".quota.phone."+channel.rawValue,
                kSecAttrAccount as String:id.uuidString]
        #endif
    }

    func add(_ value: PushDestination, id: UUID) throws {
        var item = try match(value.channel,id)
        item[kSecAttrLabel as String] = "Touken · "+value.channel.title
        item[kSecValueData as String] = try JSONEncoder().encode(value)
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw Failure.inaccessible }
    }

    func read(_ channel: PhoneChannel, id: UUID, interactive: Bool) throws -> PushDestination {
        var query = try match(channel,id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&item) == errSecSuccess,
              let data = item as? Data, data.count <= 16_384,
              let value = try? JSONDecoder().decode(PushDestination.self,from:data),
              value.channel == channel else { throw Failure.inaccessible }
        return value
    }

    func remove(_ channel: PhoneChannel, id: UUID) throws {
        let status = SecItemDelete(try match(channel,id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.inaccessible }
    }
}

@MainActor @Observable final class PhoneConnections {
    typealias Channel = PhoneChannel
    typealias Prepare = (Channel,String,@escaping @Sendable (URL)->Void) async throws -> PushDestination
    typealias Send = (PushDestination,String,String) async -> PushResult

    #if CANDIDATE_TEST
    static let shared = PhoneConnections(UserDefaults(suiteName:"phone.fixture."+UUID().uuidString)!)
    #else
    static let shared = PhoneConnections()
    #endif
    @ObservationIgnored var onRevoke: ((Channel)->Void)?
    @ObservationIgnored var onReverified: ((Channel,UUID)->Void)?
    @ObservationIgnored private let prefs: UserDefaults
    @ObservationIgnored private let vault: any PhoneVault
    @ObservationIgnored private let clock: ()->Date
    @ObservationIgnored private let prepare: Prepare
    @ObservationIgnored private let send: Send
    @ObservationIgnored private var jobs: [Channel:Task<Void,Never>] = [:]
    @ObservationIgnored private var tickets: [Channel:UUID] = [:]
    @ObservationIgnored private var expiry: [Channel:Task<Void,Never>] = [:]
    @ObservationIgnored private var cooldown: [Channel:Date] = [:]
    @ObservationIgnored private var challenges: [Channel:Challenge] = [:]

    // Only the opaque reference and its status leave memory.
    private enum Record: Codable, Equatable {
        case verified(UUID), retestRequired(UUID), removing(UUID)
        var id: UUID { switch self {case .verified(let id), .retestRequired(let id), .removing(let id): return id} }
    }
    private struct Challenge {
        let target: PushDestination
        let code: String
        let end: Date
        let retest: Bool
        var attempts = 3
    }
    struct State {
        var busy = false
        var waiting = false
        var link: URL?
        var error: String?
        var confirmed = false
    }

    private var records: [Channel:Record] = [:]
    private var states: [Channel:State] = [:]
    private var locked: Set<Channel> = []
    private static func key(_ channel: Channel) -> String { "quota.phone.target.v1."+channel.rawValue }

    init(_ prefs: UserDefaults = .standard, vault: (any PhoneVault)? = nil,
         clock: @escaping ()->Date = Date.init, prepare: Prepare? = nil, send: Send? = nil) {
        self.prefs = prefs
        self.vault = vault ?? PhoneKeychain()
        self.clock = clock
        let transport = AlertTransport()
        self.prepare = prepare ?? {try await transport.prepare($0,input:$1,link:$2)}
        self.send = send ?? {await transport.send($0,title:$1,body:$2)}
        for channel in Channel.allCases {
            if let data = prefs.data(forKey:Self.key(channel)),
               let record = try? JSONDecoder().decode(Record.self,from:data) {
                records[channel] = record
            }
        }
    }

    func reference(_ channel: Channel) -> UUID? {
        guard Channel.available.contains(channel), !needsRemoval(channel) else {return nil}
        return records[channel]?.id
    }
    // Retired destinations are never active, even when an older version
    // verified them. Keep their opaque IDs solely for explicit local removal.
    var retiredConnections: [Channel] {
        Channel.allCases.filter { !Channel.available.contains($0) && records[$0] != nil }
    }
    func needsRemoval(_ channel: Channel) -> Bool {
        if case .removing = records[channel] {return true}
        return false
    }
    // Include retired channels, but never race a Keychain add or delete in flight.
    var pendingRemovals: [Channel] {
        Channel.allCases.filter {needsRemoval($0) && !state($0).busy}
    }
    func retryRemovals() {
        for channel in pendingRemovals {
            if case .removing(let id) = records[channel] {scheduleRemoval(channel,id)}
        }
    }
    func state(_ channel: Channel) -> State {states[channel] ?? State()}
    func inaccessible(_ channel: Channel) -> Bool {
        if case .retestRequired = records[channel] {return true}
        return locked.contains(channel)
    }
    private func pause(_ channel: Channel) {
        if reference(channel) != nil {locked.insert(channel)}
    }
    // A service rejection outlives the process. A temporarily locked Keychain
    // does not change the verified record.
    func reject(_ channel: Channel) {
        if let id=reference(channel) {save(channel,.retestRequired(id))}
    }

    func destination(_ channel: Channel) async -> PushDestination? {
        guard Channel.available.contains(channel), let id = reference(channel), !inaccessible(channel) else {return nil}
        let target = try? await vault.read(channel,id:id,interactive:false)
        guard !Task.isCancelled, reference(channel) == id, !inaccessible(channel) else {return nil}
        guard let target, target.channel == channel else {pause(channel);return nil}
        return target
    }

    private func save(_ channel: Channel, _ record: Record?) {
        prefs.set(record.flatMap {try? JSONEncoder().encode($0)},forKey:Self.key(channel))
        records[channel] = record
    }

    // A sheet can cancel a test or a pending add, never a deletion.
    func cancel(_ channel: Channel) {
        expiry.removeValue(forKey:channel)?.cancel()
        challenges[channel] = nil
        if tickets.removeValue(forKey:channel) != nil { jobs[channel]?.cancel() }
        if needsRemoval(channel), state(channel).busy { return }
        jobs[channel] = nil
        states[channel] = State()
    }

    func disconnect(_ channel: Channel) {
        onRevoke?(channel)
        cancel(channel)
        locked.remove(channel)
        guard let record = records[channel], !state(channel).busy else {return}
        save(channel,.removing(record.id))
        scheduleRemoval(channel,record.id)
    }

    private func scheduleRemoval(_ channel: Channel, _ id: UUID) {
        states[channel] = State(busy:true)
        jobs[channel] = Task { await self.remove(channel,id) }
    }

    private func remove(_ channel: Channel, _ id: UUID) async {
        do {
            try await vault.remove(channel,id:id)
            save(channel,nil)
        } catch {
            states[channel]?.error = L("已停用。未能从钥匙串移除凭据，请重试。","Disabled. Retry removing the credential from Keychain.")
        }
        states[channel]?.busy = false
        jobs[channel] = nil
    }

    @discardableResult func test(_ channel: Channel, input: String) -> Bool {
        guard Channel.available.contains(channel), !needsRemoval(channel), !state(channel).busy else {return false}
        let now = clock()
        if let until = cooldown[channel], until > now {
            let seconds = Int(ceil(until.timeIntervalSince(now)))
            states[channel,default:State()].error = L("请在 \(seconds) 秒后重试。","Retry in \(seconds) seconds.")
            return false
        }
        let prior = reference(channel)
        guard (prior != nil && input.isEmpty) || (prior == nil && !input.isEmpty && input.utf8.count <= 4096) else {return false}
        cancel(channel)
        let ticket = UUID()
        tickets[channel] = ticket
        states[channel] = State(busy:true)
        cooldown[channel] = now.addingTimeInterval(10)
        jobs[channel] = Task { [self] in
            defer {
                if self.tickets[channel] == ticket {
                    self.tickets[channel] = nil
                    self.jobs[channel] = nil
                    self.states[channel]?.busy = false
                    self.states[channel]?.link = nil
                }
            }
            let target: PushDestination
            do {
                if let prior {
                    target = try await self.vault.read(channel,id:prior,interactive:true)
                } else {
                    target = try await self.prepare(channel,input) { [weak self] url in
                        Task { @MainActor in
                            guard let self, self.tickets[channel] == ticket else {return}
                            self.states[channel]?.link = url
                        }
                    }
                }
            } catch {
                guard self.tickets[channel] == ticket else {return}
                if prior != nil {self.pause(channel)}
                self.states[channel]?.error = (error as? AlertTransport.Issue)?.localizedDescription ??
                    L("无法读取钥匙串，请重试或重新连接。","Cannot read Keychain. Retry or reconnect.")
                return
            }
            guard self.tickets[channel] == ticket, !Task.isCancelled, target.channel == channel else {return}
            self.states[channel]?.link = nil
            var code: String
            repeat {code = String(Int.random(in:100000...999999))}
            while self.challenges.values.contains(where:{$0.code == code})
            let result = await self.send(target,"Touken · "+code,"Touken")
            guard self.tickets[channel] == ticket else {return}
            switch result {
            case .accepted:
                self.challenges[channel] = Challenge(target:target,code:code,end:self.clock().addingTimeInterval(300),retest:prior != nil)
                self.states[channel]?.waiting = true
                self.expiry[channel] = Task { [weak self] in
                    do {try await Task.sleep(for:.seconds(300))} catch {return}
                    self?.expire(channel)
                }
            case .invalid:
                self.reject(channel)
                self.states[channel]?.error = L("凭据或接收目标无效，请重新连接。","Invalid credential or recipient. Reconnect.")
            case .limited(let seconds):
                self.cooldown[channel] = self.clock().addingTimeInterval(Double(max(10,seconds)))
                self.states[channel]?.error = L("服务已限流，请稍后再试。","Rate limited. Try later.")
            case .failed:
                self.states[channel]?.error = L("测试发送失败，请检查连接。","Test failed. Check the connection.")
            case .unknown:
                self.states[channel]?.error = L("发送结果未知。本次验证码已失效。","Send result unknown. This code is no longer valid.")
            }
        }
        return true
    }

    private func expire(_ channel: Channel) {
        cancel(channel)
        states[channel]?.error = L("验证码已失效，请重新测试。","Code expired. Send a new test.")
    }

    func verify(_ channel: Channel, code: String) {
        guard var challenge = challenges[channel], !state(channel).busy else {return}
        guard clock() < challenge.end else {expire(channel);return}
        guard code == challenge.code else {
            challenge.attempts -= 1
            if challenge.attempts == 0 {expire(channel);return}
            challenges[channel] = challenge
            states[channel]?.error = L("验证码不匹配，请核对接收渠道。","Code mismatch. Check the channel.")
            return
        }
        cancel(channel)
        if challenge.retest {
            // Both a locked Keychain and a provider rejection suspend delivery.
            // A routine test of a healthy channel must leave its cutoff alone.
            if inaccessible(channel), let id=reference(channel) {
                onReverified?(channel,id)
                if case .retestRequired = records[channel] {save(channel,.verified(id))}
            }
            locked.remove(channel)
            states[channel] = State(confirmed:true)
            return
        }
        let id = UUID()
        let ticket = UUID()
        tickets[channel] = ticket
        // Crash or revocation during SecItemAdd must leave an inert reference.
        save(channel,.removing(id))
        states[channel] = State(busy:true)
        jobs[channel] = Task {
            let added: Bool
            do {try await self.vault.add(challenge.target,id:id);added = true}
            catch {added = false}
            let current = self.tickets[channel] == ticket
            self.tickets[channel] = nil
            if added && current {
                self.save(channel,.verified(id))
                self.states[channel] = State(confirmed:true)
                self.jobs[channel] = nil
            } else {
                if current {self.states[channel]?.error = L("未保存到钥匙串，连接未开启。","Keychain save failed. Connection stays off.")}
                // The write may have completed after cancellation.
                await self.remove(channel,id)
            }
        }
    }
}
