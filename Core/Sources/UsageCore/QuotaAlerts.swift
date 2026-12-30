import Foundation
import CryptoKit

/// One instance per saved Codex user/workspace approval. Adapted from CodeBurn
/// QuotaCrossing.swift (AgentSeal, MIT). No clock-only or first-sample alerts.
public struct QuotaAlerts:Codable,Equatable,Sendable {
    public enum Kind:String,Codable,CaseIterable,Sendable { case usage, pace, upcoming, reset }
    public struct Event:Equatable,Sendable {
        public let slot:QuotaWindow.Slot
        public let kind:Kind
        public let threshold:Int?
    }
    public var enabled:Set<Kind> = []
    public var warning = 80
    // Persist opaque cycle and level receipts, never percentages from a reading,
    // time series, credentials or identifiers. The enclosing grant owns them.
    private struct Receipt:Codable,Equatable,Sendable {
        let cycle:Data
        var levels:Set<String> = []
    }
    private var receipts = [Int:Receipt]()
    public init() {}

    public mutating func evaluate(_ monitor:QuotaMonitor,at now:Date,
                                  calendar:Calendar = .current) -> [Event] {
        guard !enabled.isEmpty, monitor.state == .received,
              let current = monitor.reading, current.allowed,
              let prior = monitor.priorForAlerts, prior.allowed,
              prior.observed <= current.requested, current.observed > prior.observed,
              now.timeIntervalSince(prior.requested) < QuotaMonitor.freshness,
              calendar.isDate(prior.requested,inSameDayAs:now) else { return [] }
        var result = [Event]()
        for window in current.windows {
            guard monitor.status(of:window,at:now) == .fresh,
                  let minutes = window.minutes, let end = window.reset,
                  end.timeIntervalSince(current.requested) <= Double(minutes)*60,
                  current.windows.filter({ $0.minutes == minutes }).count == 1 else { continue }
            let matches = prior.windows.filter { $0.minutes == minutes }
            guard matches.count == 1, let old = matches.first, let last = old.reset,
                  last > prior.observed, last.timeIntervalSince(prior.requested) <= Double(minutes)*60 else { continue }
            // Match provider jitter within the same minute, but never infer a
            // reset from a new timestamp alone or from a falling percentage.
            let cycle = Data(SHA256.hash(data:Data(String(Int((end.timeIntervalSince1970/60).rounded())).utf8)))
            var receipt = receipts[minutes] ?? Receipt(cycle:cycle)
            if receipt.cycle != cycle { receipt = Receipt(cycle:cycle) }
            func emit(_ kind:Kind,_ threshold:Int? = nil) {
                guard enabled.contains(kind) else { return }
                let level = kind.rawValue + (threshold.map(String.init) ?? "")
                if receipt.levels.insert(level).inserted {
                    result.append(Event(slot:window.slot,kind:kind,threshold:threshold))
                }
            }
            if last == end {
                if old.usedPercent < 100,window.usedPercent == 100 {
                    emit(.usage,100)
                    // Do not issue a lesser warning if usage subsequently dips.
                    if enabled.contains(.usage) { receipt.levels.insert(Kind.usage.rawValue + String(warning)) }
                } else if (1...99).contains(warning),old.usedPercent < warning,window.usedPercent >= warning {
                    emit(.usage,warning)
                }
                if enabled.contains(.pace),let eta = monitor.forecast(for:window,at:now)?.runsOutAt,
                   eta.timeIntervalSince(now) <= 1800 { emit(.pace) }
                if end.timeIntervalSince(now) <= 900 { emit(.upcoming) }
            } else if last <= current.requested, end > last, window.usedPercent < old.usedPercent {
                emit(.reset)
            }
            if !receipt.levels.isEmpty { receipts[minutes] = receipt }
        }
        return result
    }
}
