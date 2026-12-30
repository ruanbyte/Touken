import Foundation

/// A new value represents a new verified grant, even for the same subject.
/// Codex-only, in-memory. No credentials, account discovery or persistence.
public struct QuotaIdentity: Hashable, Sendable {
    fileprivate let subject: String
    fileprivate let workspace: String
    private let grant = UUID()

    public init?(user: String, workspace: String) {
        guard [user, workspace].allSatisfy({ s in
            (1...128).contains(s.utf8.count) && s.utf8.allSatisfy { (33...126).contains($0) }
        }) else { return nil }
        self.subject = user
        self.workspace = workspace
    }
}

public struct QuotaWindow: Equatable, Sendable {
    public enum Slot: String, CaseIterable, Sendable { case primary, secondary }
    // Even identical meters from separate refreshes must not validate one another.
    fileprivate let request: UUID
    public let slot: Slot
    public let usedPercent: Int
    public let minutes: Int?
    public let reset: Date?
}

public struct QuotaReading: Sendable {
    public let observed: Date
    let requested: Date
    public let windows: [QuotaWindow]
    fileprivate let permission: QuotaExchange.Permission
    public var allowed: Bool { permission == .allowed }
    public let otherBuckets: Int

    // Only project the Codex bucket. Never combine different meters, guess the
    // duration of a slot, or count the legacy view and its map entry twice.
    fileprivate init(data: Data, workspace: String, request: UUID, requested: Date, at now: Date) throws {
        typealias Object = [String: Any]
        guard !data.isEmpty, data.count <= 64 * 1024 else { throw LocalError.invalid }
        let (root, fields) = try EvidenceJSON.object(data, depthLimit: 8)
        func fieldCount(_ value: Any) -> Int {
            if let dict = value as? Object {
                return dict.values.reduce(dict.count) { $0 + fieldCount($1) }
            }
            if let array = value as? [Any] { return array.reduce(0) { $0 + fieldCount($1) } }
            return 0
        }
        guard fieldCount(root) == fields, root["accountId"] as? String == workspace,
              let flag = root["ordinaryUsageAllowed"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw LocalError.invalid }
        var restricted = !flag.boolValue
        func supplied(_ value: Any?) -> Bool { value != nil && !(value is NSNull) }
        func windows(_ bucket: Object) throws -> [QuotaWindow] {
            guard bucket["limitId"] as? String == "codex" else { throw LocalError.invalid }
            if supplied(bucket["rateLimitReachedType"]) { restricted = true }
            if supplied(bucket["spendControlReached"]) {
                guard let spend = bucket["spendControlReached"] as? NSNumber,
                      CFGetTypeID(spend) == CFBooleanGetTypeID() else { throw LocalError.invalid }
                restricted = restricted || spend.boolValue
            }
            var result = [QuotaWindow]()
            for slot in QuotaWindow.Slot.allCases where supplied(bucket[slot.rawValue]) {
                guard let w = bucket[slot.rawValue] as? Object else { throw LocalError.invalid }
                let used = try w.integer("usedPercent")
                let minutes = try supplied(w["windowDurationMins"]) ? w.integer("windowDurationMins") : nil
                let reset = try supplied(w["resetsAt"]) ? w.time("resetsAt") : nil
                guard (0...100).contains(used), minutes.map({ $0 > 0 }) ?? true else { throw LocalError.invalid }
                result.append(QuotaWindow(request:request, slot:slot, usedPercent:used, minutes:minutes, reset:reset))
            }
            return result
        }
        guard let legacy = root["rateLimits"] as? Object else { throw LocalError.invalid }
        let current = try windows(legacy)
        // This is a separate spend meter. Even an unlimited cap can report
        // 100% remaining for compatibility. Never derive permission from it.
        // An explicit false is different from an unavailable spend-control
        // flag. Only trust that flag after windows() checked its boolean type.
        func unresolvedSpend(_ bucket:Object) -> Bool {
            supplied(bucket["individualLimit"]) && !supplied(bucket["spendControlReached"])
        }
        var unknown = unresolvedSpend(legacy)
        if supplied(root["rateLimitsByLimitId"]) {
            guard let map = root["rateLimitsByLimitId"] as? Object,
                  let bucket = map["codex"] as? Object, try windows(bucket) == current
            else { throw LocalError.invalid }
            unknown = unknown || unresolvedSpend(bucket)
            otherBuckets = map.count - 1
        } else { otherBuckets = 0 }
        self.windows = current
        self.observed = now
        self.requested = requested
        self.permission = restricted ? .restricted : (unknown ? .unknown : .allowed)
    }
}

/// A missing forecast means insufficient evidence. Within a forecast, nil
/// runsOutAt means usage at the observed pace should last through the reset.
public struct QuotaForecast: Equatable, Sendable {
    public let runsOutAt: Date?
    public let sampleCount: Int
    public let elapsedSeconds: Int
    public let rise: Int
}

public struct QuotaMonitor: Sendable {
    public enum State: Sendable { case disconnected, ready, refreshing, received, offline, stale, unverified }
    public enum Status: Sendable { case fresh, stale, awaitingReset, restricted, unknown, unavailable }
    public struct Ticket: Equatable, Sendable {
        fileprivate let id = UUID()
        fileprivate let grant: QuotaIdentity
        fileprivate let started: Date
    }
    public private(set) var state = State.disconnected
    public private(set) var reading: QuotaReading?
    private var selected: QuotaIdentity?
    private var active: Ticket?
    private var lastFailed = false
    private var lastObserved: Date?
    // Retain the preceding verified response only for this continuous grant.
    private(set) var priorForAlerts:QuotaReading?
    fileprivate var remindersEnabled = true {
        didSet { if !remindersEnabled { crossings.removeAll() } }
    }
    // Slots describe the presentation order of one response. The provider
    // may move the same weekly limit when a shorter limit appears.
    private var resetByPeriod = [Int:Date]()
    private var lastSlot = [QuotaWindow.Slot:(minutes:Int?, reset:Date)]()
    private var notified = [Int:(reset:Date, high:Int)]()
    // At most two active Codex meters in the selected grant. Missing meters
    // drop out on every refresh, even when the other meter remains available.
    private var samples = [Int:[QuotaPace.Reading]]()
    public private(set) var crossings = [QuotaWindow.Slot:[Int]]()
    public var crossed: [Int] { Set(crossings.values.flatMap { $0 }).sorted() }
    public static let freshness: TimeInterval = 300
    public init() {}

    public mutating func select(_ identity: QuotaIdentity) {
        self = QuotaMonitor()
        selected = identity
        state = .ready
    }

    // Switching away cancels outstanding work. Keep only cycle watermarks
    // and preferences for this grant, never display a cached balance on return.
    fileprivate mutating func suspend() {
        active = nil
        reading = nil
        priorForAlerts = nil
        samples.removeAll()
        crossings.removeAll()
        state = .ready
    }

    public mutating func revoke() { self = QuotaMonitor() }

    public mutating func begin(at now: Date) -> Ticket? {
        guard let selected else { return nil }
        let next = Ticket(grant:selected,started:now)
        active = next
        state = .refreshing
        priorForAlerts = nil
        crossings = [:]
        return next
    }

    public mutating func offline(for ticket: Ticket) {
        guard active == ticket else { return }
        active = nil
        state = .offline
        lastFailed = true
        samples.removeAll()
    }

    /// 'verified' requires independent binding of this reply to the current
    /// authenticated user, workspace and grant. accountId alone cannot supply it.
    @discardableResult public mutating func receive(_ data: Data, for ticket: Ticket,
                                                   verified: QuotaIdentity?, at now: Date) -> Bool {
        guard active == ticket else { return false }
        active = nil
        guard verified == ticket.grant, verified == selected,
              let next = try? QuotaReading(data:data,workspace:ticket.grant.workspace,request:ticket.id,requested:ticket.started,at:now)
        else {
            revoke()
            state = .unverified
            return false
        }
        // A late snapshot must not replace a newer cycle or revive an expired window.
        guard now >= ticket.started, now.timeIntervalSince(ticket.started) < Self.freshness,
              now >= (lastObserved ?? ticket.started),
              next.windows.allSatisfy({ w in
                  // Without a duration, keep the old slot's rollback guard.
                  // Never treat an unknown period as a match for alerts.
                  if let minutes = w.minutes, let last = resetByPeriod[minutes],
                     w.reset.map({ $0 >= last }) != true { return false }
                  guard let old = lastSlot[w.slot], w.minutes == nil || old.minutes == w.minutes
                  else { return true }
                  return w.reset.map { $0 >= old.reset } ?? false
              }) else {
            state = .stale
            lastFailed = true
            samples.removeAll()
            return false
        }
        let prior = lastFailed ? nil : reading
        priorForAlerts = prior
        lastFailed = false
        lastObserved = now
        reading = next
        state = .received
        notified = notified.filter { $0.value.reset > now }
        var updated = [Int:[QuotaPace.Reading]]()
        for w in next.windows {
            guard let end = w.reset else { continue }
            lastSlot[w.slot] = (w.minutes,end)
            guard let minutes = w.minutes else { continue }
            // A duplicate duration cannot identify either meter uniquely.
            guard next.windows.allSatisfy({ $0.slot == w.slot || $0.minutes != minutes }) else { continue }
            resetByPeriod[minutes] = end
            if status(of:w,at:now) == .fresh, w.usedPercent < 100,
               end.timeIntervalSince(next.requested) <= Double(minutes) * 60 {
                var series = [QuotaPace.Reading]()
                // Require continuous coverage from the previous request to
                // this response. Do not use upstream's cross-cycle tolerance.
                if let prior, next.requested >= prior.observed, now > prior.observed,
                   now.timeIntervalSince(prior.requested) < Self.freshness,
                   let history = samples[minutes], let last = history.last,
                   last.resetsAt == end, last.percent <= Double(w.usedPercent) {
                    series = history.suffix(511).filter {
                        now.timeIntervalSince($0.observedAt) <= QuotaPace.longWindowLookback
                    }
                }
                series.append(.init(percent:Double(w.usedPercent),resetsAt:end,observedAt:now))
                updated[minutes] = series
            }
            guard status(of:w,at:now) == .fresh, let prior, prior.allowed,
                  now.timeIntervalSince(prior.requested) < Self.freshness else { continue }
            let matches = prior.windows.filter { $0.minutes == minutes }
            guard matches.count == 1, let old = matches.first, old.reset == end else { continue }
            let existing = notified[minutes]
            let mark = max(old.usedPercent, existing?.reset == end ? existing?.high ?? -1 : -1)
            let hit = [80,90,100].filter { mark < $0 && $0 <= w.usedPercent }
            if let high = hit.last {
                notified[minutes] = (end, high)
                if remindersEnabled { crossings[w.slot] = hit }
            }
        }
        samples = updated
        return true
    }

    public func forecast(for window: QuotaWindow, at now: Date) -> QuotaForecast? {
        guard state == .received, status(of:window,at:now) == .fresh,
              let minutes = window.minutes, let end = window.reset,
              let history = samples[minutes], let oldest = history.first,
              let pace = QuotaPace.forecast(readings:history,resetsAt:end,now:now) else { return nil }
        // Match the exact subset used by CodeBurn when explaining the result.
        // All retained samples are ordered, nondecreasing and from one cycle.
        let long = end.timeIntervalSince(oldest.observedAt) > QuotaPace.etaSuppressionMaxSeconds
        let lookback = long ? QuotaPace.longWindowLookback : QuotaPace.shortWindowLookback
        let recent = history.drop { $0.observedAt < now.addingTimeInterval(-lookback) }
        guard let first = recent.first, let last = recent.last else { return nil }
        let eta: Date?
        switch pace {
        case .runsOut(let date):
            guard date > now, date < end else { return nil }
            eta = date
        case .lastsUntilReset: eta = nil
        }
        return QuotaForecast(runsOutAt:eta, sampleCount:recent.count,
                             elapsedSeconds:Int(last.observedAt.timeIntervalSince(first.observedAt)),
                             rise:Int(last.percent - first.percent))
    }

    public func remaining(for window: QuotaWindow, at now: Date) -> Int? {
        status(of:window,at:now) == .fresh ? 100 - window.usedPercent : nil
    }

    public func status(of window: QuotaWindow, at now: Date) -> Status {
        guard let reading, reading.windows.contains(window) else { return .unavailable }
        if let reset = window.reset, now >= reset { return .awaitingReset }
        let age = now.timeIntervalSince(reading.requested)
        if lastFailed || now < reading.observed || age >= Self.freshness { return .stale }
        switch reading.permission {
        case .allowed: return .fresh
        case .restricted: return .restricted
        case .unknown: return .unknown
        }
    }
}

/// In-memory only. The issuer supplies a fresh identity on each authorization.
/// Neither local aliases nor pasted one-time checks confer access.
public struct QuotaWorkspaces: Sendable {
    private var monitors = [QuotaIdentity: QuotaMonitor]()
    public private(set) var selected: QuotaIdentity?

    public init() {}

    public var monitor: QuotaMonitor {
        selected.flatMap { monitors[$0] } ?? QuotaMonitor()
    }

    public var remindersEnabled: Bool {
        get { selected != nil && monitor.remindersEnabled }
        set {
            if let selected { monitors[selected]?.remindersEnabled = newValue }
        }
    }

    public mutating func authorize(_ identity: QuotaIdentity) {
        if select(identity) { return }
        if let prior = monitors.keys.first(where: {
            $0.subject == identity.subject && $0.workspace == identity.workspace
        }) { disconnect(prior) }
        var fresh = QuotaMonitor()
        fresh.select(identity)
        monitors[identity] = fresh
        select(identity)
    }

    @discardableResult public mutating func select(_ identity: QuotaIdentity) -> Bool {
        guard monitors[identity] != nil else { return false }
        if let selected, selected != identity { monitors[selected]?.suspend() }
        selected = identity
        return true
    }

    public mutating func deselect() {
        if let selected { monitors[selected]?.suspend() }
        selected = nil
    }

    public mutating func disconnect(_ identity: QuotaIdentity) {
        monitors[identity] = nil
        if selected == identity { selected = nil }
    }

    public mutating func revokeAll() { self = QuotaWorkspaces() }

    public mutating func begin(at now: Date) -> QuotaMonitor.Ticket? {
        guard let selected else { return nil }
        return monitors[selected]?.begin(at: now)
    }

    public mutating func offline(for ticket: QuotaMonitor.Ticket) {
        guard let selected, selected == ticket.grant else { return }
        monitors[selected]?.offline(for: ticket)
    }

    @discardableResult public mutating func receive(_ data: Data, for ticket: QuotaMonitor.Ticket,
                                                   verified: QuotaIdentity?, at now: Date) -> Bool {
        guard let selected, selected == ticket.grant else { return false }
        let accepted = monitors[selected]?.receive(data, for: ticket, verified: verified, at: now) == true
        if monitors[selected]?.state == .unverified { disconnect(selected) }
        return accepted
    }
}
