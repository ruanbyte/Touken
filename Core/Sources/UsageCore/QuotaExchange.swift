import Foundation

/// One manual comparison. Matching the request ID cannot establish the
/// signed-in user or workspace. Keep these values out of QuotaMonitor.
public struct QuotaExchange: Sendable {
    public enum Issue: Error, Equatable { case invalid, mismatch, expired, consumed }
    public enum Permission: String, Sendable { case allowed, restricted, unknown }

    public struct Window: Identifiable, Equatable, Sendable {
        public let id: String
        public let usedPercent: Int
        public let minutes: Int?
        public let reset: Date?
    }

    public struct Snapshot: Equatable, Sendable {
        public let observed: Date
        public let permission: Permission
        public let windows: [Window]

        /// Use the same value for the label and the bar. This is only
        /// a point-in-time reading, never a grant to start another task.
        public func remaining(for window: Window) -> Int? {
            guard permission == .allowed, windows.contains(window) else { return nil }
            return 100 - window.usedPercent
        }
    }

    public let id = UUID()
    public let started: Date
    public private(set) var snapshot: Snapshot?
    private var ended = false

    public init(at now: Date) { started = now }

    public var expires: Date {
        let deadline = started.addingTimeInterval(300)
        guard let reset = snapshot?.windows.compactMap(\.reset).min() else { return deadline }
        return min(deadline, reset)
    }

    public func valid(at now: Date) -> Bool {
        !ended && now >= started && now >= (snapshot?.observed ?? started) && now < expires
    }

    /// TCQ1 UUID observedSeconds permission primary secondary
    /// A window is usedPercent/minutes/resetSeconds. "-" omits a slot and
    /// "?" leaves duration or reset unknown. Never infer period from slot.
    public mutating func receive(_ text: String, at now: Date) throws {
        guard snapshot == nil else { throw Issue.consumed }
        guard valid(at: now) else {
            ended = true
            throw Issue.expired
        }
        guard text.utf8.count <= 512, text.utf8.allSatisfy({ $0 < 128 }) else { throw Issue.invalid }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard line.utf8.allSatisfy({ (32...126).contains($0) }),
              parts.count == 6, parts[0] == "TCQ1", parts[1].count == 36,
              let request = UUID(uuidString: String(parts[1])),
              let permission = Permission(rawValue: String(parts[3])) else { throw Issue.invalid }
        guard request == id else { throw Issue.mismatch }
        let observed = try Self.time(parts[2])
        guard observed <= now else { throw Issue.invalid }
        // The host reports whole seconds, while the start has subsecond precision.
        guard observed.timeIntervalSince1970 >= started.timeIntervalSince1970.rounded(.down)
        else { throw Issue.expired }

        var windows = [Window]()
        for (slot, field) in [("p", parts[4]), ("s", parts[5])] where field != "-" {
            let values = field.split(separator: "/", omittingEmptySubsequences: false)
            guard values.count == 3 else { throw Issue.invalid }
            let used = try Self.number(values[0], in: 0...100)
            let minutes = values[1] == "?" ? nil : try Self.number(values[1], in: 1...(Int.max / 60))
            let reset = values[2] == "?" ? nil : try Self.time(values[2])
            if let reset, reset <= now { throw Issue.expired }
            windows.append(Window(id: slot, usedPercent: used, minutes: minutes, reset: reset))
        }
        guard !windows.isEmpty else { throw Issue.invalid }
        snapshot = Snapshot(observed: observed, permission: permission, windows: windows)
    }

    private static func number(_ field: Substring, in range: ClosedRange<Int>) throws -> Int {
        guard field.utf8.allSatisfy({ (48...57).contains($0) }),
              let n = Int(field), range.contains(n) else { throw Issue.invalid }
        return n
    }

    private static func time(_ field: Substring) throws -> Date {
        let seconds = try number(field, in: 1...253_402_300_799)
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
