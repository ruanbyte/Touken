import Foundation

/// A gap is retained independently of a bookmark, so reconnecting cannot
/// silently import a previously paused period. End timestamps are exclusive.
public struct CollectionPolicy: Codable, Equatable, Sendable {
    public struct Gap: Codable, Equatable, Sendable {
        public let from, until: Date
    }
    public var automatic = true
    public private(set) var pausedAt: Date?
    public private(set) var gaps: [Gap] = []
    // Older files have no group marker. Never include a pre-existing pause
    // in a bulk resume merely because every source happens to be paused.
    private var groupPause: Bool?
    public var pausedWithGroup: Bool { paused && groupPause == true }
    public var paused:Bool { pausedAt != nil }
    public init() {}
    public mutating func pause(at date:Date = Date()) {
        guard !paused else { return }
        pausedAt = date
        groupPause = nil
    }
    public mutating func pauseWithGroup(at date: Date = Date()) {
        guard !paused else { return }
        pausedAt = date
        groupPause = true
    }
    public mutating func keepPausedIndividually() {
        groupPause = nil
    }
    public mutating func resume(at date:Date = Date()) throws {
        guard let from = pausedAt else { return }
        guard date >= from, gaps.count < 4096 else { throw LocalError.invalid }
        gaps.append(Gap(from:from,until:date))
        pausedAt = nil
        groupPause = nil
    }
    public mutating func allowBackfill() { gaps.removeAll() }

    public func applying(to report:ParseReport) throws -> ParseReport {
        guard !paused else { throw LocalError.notPermitted }
        guard let first = gaps.map(\.from).min() else { return report }
        var copy = report
        // A cumulative counter observed after a gap might include work done
        // during the gap. Only an explicit review can accept that ambiguity.
        copy.turns.removeAll { signal in gaps.contains { $0.from <= signal.date && signal.date < $0.until } }
        for i in copy.turns.indices {
            if let output = copy.turns[i].output {
                copy.turns[i].output = output.filtered { date in
                    !gaps.contains { $0.from <= date && date < $0.until }
                }
            }
            if let notice = copy.turns[i].noticeAt, gaps.contains(where: { $0.from <= notice && notice < $0.until }) {
                copy.turns[i].noticeAt = nil
            }
        }
        copy.rows.removeAll { item in
            (item.cumulative != nil && item.date >= first) ||
                gaps.contains { $0.from <= item.date && item.date < $0.until }
        }
        copy.skipped += report.rows.count - copy.rows.count
        // A conflict has no timestamp. Never use a paused record to
        // withdraw a confirmed historical response.
        copy.skipped += copy.conflicts.count
        copy.conflicts = []
        // A pre-parsed update lacks the marker date. The streaming importer
        // applies gaps before correlating and is the only safe backfill path.
        copy.purposeUpdates = [:]
        for i in copy.rows.indices where copy.rows[i].attribution?.source == .compaction {
            copy.rows[i].attribution = nil
        }
        return copy
    }
}
