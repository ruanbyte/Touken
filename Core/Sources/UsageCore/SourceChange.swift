import Foundation

/// The last nonempty import difference, never a log of files, IDs or prompts.
public struct SourceChange: Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable { case manual, folder, backfill }
    public let origin: Origin
    public let observed: Date
    public private(set) var added = 0, addedTokens = 0, earlier = 0
    public private(set) var withdrawn = 0, withdrawnTokens = 0, enriched = 0
    public private(set) var rangeStart: Date?, rangeEnd: Date?

    public var changed: Bool { added > 0 || withdrawn > 0 || enriched > 0 }
    private var completedOutput:Int?
    public var totalDelta: Int { addedTokens - withdrawnTokens + (completedOutput ?? 0) }
    var valid: Bool {
        guard (0...250000).contains(added), (0...500000).contains(withdrawn),
              (0...250000).contains(enriched), (0...added).contains(earlier), changed,
              (0...enriched*1_000_000_000_000).contains(completedOutput ?? 0),
              (0...added*1_000_000_000_000).contains(addedTokens),
              (0...withdrawn*1_000_000_000_000).contains(withdrawnTokens),
              let rangeStart, let rangeEnd, rangeStart <= rangeEnd else { return false }
        return [rangeStart,rangeEnd,observed].allSatisfy { (0...253402300799).contains($0.timeIntervalSince1970) }
    }
    private mutating func note(_ date: Date) {
        rangeStart = min(rangeStart ?? date,date)
        rangeEnd = max(rangeEnd ?? date,date)
    }
    mutating func insert(_ row: Entry, today: Date) {
        note(row.date)
        added += 1
        addedTokens += row.total
        if row.date < today { earlier += 1 }
    }
    mutating func retract(_ row: Entry) {
        note(row.date)
        withdrawn += 1
        withdrawnTokens += row.total
    }
    mutating func enrich(_ row: Entry,extraOutput:Int = 0) {
        if extraOutput > 0 { completedOutput = (completedOutput ?? 0) + extraOutput }
        note(row.date)
        enriched += 1
    }
}

extension Health {
    var valid: Bool {
        (0...100_000_000).contains(duplicates) && (0...100_000_000).contains(skipped)
            && restoredGap != false && change?.valid != false && (issues?.count ?? 0) <= ScanIssue.allCases.count
            && (issues?.count ?? 0) == Set(issues ?? []).count
    }
    mutating func record(_ reasons: Set<ScanIssue>) {
        issues = reasons.isEmpty ? nil : ScanIssue.allCases.filter { reasons.contains($0) }
    }
}
