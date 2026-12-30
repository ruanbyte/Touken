import Foundation

extension ModelBreakdown {
    /// A session within the selected board and label, not its lifetime totals.
    public struct Match: Identifiable, Sendable {
        public let id: String
        public fileprivate(set) var project: String?
        public let latest: Date
        public fileprivate(set) var usage = ActivityUsage()
        fileprivate let scope: String
        fileprivate let firstRow: Int
        fileprivate var rest = [Int]()
        // Most sessions have just one kind. Avoid one dictionary allocation
        // per row when looking through a large number of one-off sessions.
        fileprivate let first: UsagePurpose
        fileprivate var mixed: [UsagePurpose:ActivityUsage]?
        public var parts: [UsagePurpose:ActivityUsage] { mixed ?? [first:usage] }

        fileprivate mutating func add(_ row: Entry) {
            if project != row.project { project = nil }
            if mixed == nil && row.purpose != first { mixed = [first:usage] }
            mixed?[row.purpose, default:ActivityUsage()].add(row)
            usage.add(row)
        }
    }

    public struct Lookup: Sendable {
        public fileprivate(set) var total = ActivityUsage()
        public fileprivate(set) var parts = [UsagePurpose:ActivityUsage]()
        public fileprivate(set) var sessions = [Match]()
        public fileprivate(set) var unlocated = ActivityUsage()
        public fileprivate(set) var inconclusive = 0
        public fileprivate(set) var snapshots = 0
        public fileprivate(set) var hasUnverifiedScope = false
        public fileprivate(set) var multipleScopes = false
        fileprivate let boardID: UUID

        /// Resolve at most the requested page against the original snapshot.
        public func records(in board:Board, session:Int, page:Int) -> [Entry] {
            guard board.searchID == boardID, sessions.indices.contains(session), page >= 0 else { return [] }
            let match = sessions[session]
            guard page <= match.rest.count / Self.pageSize else { return [] }
            let start = page * Self.pageSize
            return (start..<min(start + Self.pageSize,match.usage.count)).map { i in
                board.rows[i == 0 ? match.firstRow : match.rest[i-1]]
            }
        }
        public static let pageSize = 5
    }

    /// Exact log label only. Never add review hints, defaults, summary models
    /// or related tasks. Ledger session aliases already include source scope.
    public static func lookup(_ label: String, in board: Board, net: Bool) -> Lookup? {
        var result = Lookup(boardID:board.searchID)
        var firstScope: String?
        var index = [String:Int]()
        for (i, row) in board.rows.enumerated() {
            if i.isMultiple(of:512), Task.isCancelled { return nil }
            guard row.provider == .codex, (row.model ?? "—") == label else { continue }
            if firstScope == nil { firstScope = row.scope }
            if firstScope != row.scope { result.multipleScopes = true }
            if row.scope == "—" { result.hasUnverifiedScope = true }
            if row.attribution == .ambiguous { result.inconclusive += 1 }
            if row.series != nil { result.snapshots += 1 }
            result.total.add(row)
            result.parts[row.purpose, default:ActivityUsage()].add(row)
            if row.session == "—" {
                result.unlocated.add(row)
                continue
            }
            let slot = index[row.session] ?? result.sessions.count
            if slot == result.sessions.count {
                index[row.session] = slot
                result.sessions.append(Match(id:row.session, project:row.project, latest:row.date,
                                             scope:row.scope, firstRow:i, first:row.purpose))
            } else if result.sessions[slot].scope != row.scope || result.sessions[slot].usage.count == 0 {
                // Even a colliding display alias must not join different scopes.
                result.unlocated.combine(result.sessions[slot].usage)
                result.sessions[slot].usage = ActivityUsage()
                result.unlocated.add(row)
                continue
            } else {
                result.sessions[slot].rest.append(i)
            }
            result.sessions[slot].add(row)
        }
        guard result.total.count > 0, !Task.isCancelled else { return nil }
        result.sessions.removeAll { $0.usage.count == 0 }
        result.sessions.sort {
            let a = $0.usage.shown(net:net) ?? -1, b = $1.usage.shown(net:net) ?? -1
            return a == b ? $0.id < $1.id : a > b
        }
        return result
    }
}

extension ModelBreakdown {
    /// At most the latest forwarded notice per retained turn and label.
    /// No usage is inferred from a notice, even when the label occurs in both lists.
    public struct ReviewHint: Sendable, Equatable {
        public let session:String
        public let observed:Date
        public let afterEnd:Bool
    }

    static func reviewHints(_ board:Board, activities:[SessionActivity], interval:DateInterval?) -> [String:[ReviewHint]] {
        guard board.sources.contains(where:{ $0.id == .codex }), let interval else { return [:] }
        var result = [String:[ReviewHint]]()
        for task in activities where task.parent == nil {
            for turn in task.turns {
                for (label,date) in turn.reviews where label != "—" && date >= interval.start && date < interval.end {
                    result[label,default:[]].append(ReviewHint(session:task.id,observed:date,
                                                              afterEnd:turn.end.map { date > $0 } ?? false))
                }
            }
        }
        for key in Array(result.keys) {
            result[key]?.sort { $0.observed == $1.observed ? $0.session < $1.session : $0.observed > $1.observed }
        }
        return result
    }
}
