import Foundation

/// Usage records do not attest to which model served the response.
public struct ModelBreakdown: Sendable {
    /// The denominator includes unlabelled records. Never normalize only the
    /// groups with known cache reads when the net total is unavailable.
    public static func share(_ amount:Int?, of total:Int?) -> Double? {
        guard let amount, let total, total > 0, (0...total).contains(amount) else { return nil }
        return Double(amount) / Double(total)
    }

    public struct Key: Hashable, Sendable {
        public let provider: Provider
        public let label: String?
    }
    public struct Group: Identifiable, Sendable {
        public let id: Key
        public fileprivate(set) var records = 0
        public fileprivate(set) var total = 0
        public fileprivate(set) var shown: Int? = 0
    }
    public struct Purpose: Identifiable, Sendable {
        public let id: UsagePurpose
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var labels: [String:ActivityUsage] = [:]

        fileprivate mutating func add(_ row:Entry) {
            usage.add(row)
            labels[row.model ?? "—",default:ActivityUsage()].add(row)
        }
    }
    /// Days, sessions and turns partition their accepted Codex entries the same way.
    /// Rebuild from the ledger so a later marker can refine or withdraw a purpose.
    struct PurposeSummary: Sendable {
        private var groups = [UsagePurpose:Purpose]()
        private(set) var usage = ActivityUsage()
        private(set) var inconclusive = 0

        var purposes: [Purpose] {
            [UsagePurpose.compaction,.title,.review,.unknown].compactMap { groups[$0] }
        }

        // Search the retained labels directly, without sorting every session.
        func containsModel(_ text:String) -> Bool {
            groups.values.contains { group in
                group.labels.keys.contains { $0 != "—" && $0.lowercased().contains(text) }
            }
        }

        var byModel: [ModelPurposes] {
            var byLabel = [String:ModelPurposes]()
            for purpose in groups.values {
                for (key, usage) in purpose.labels {
                    byLabel[key, default:ModelPurposes(id:key)].usage.combine(usage)
                    byLabel[key]?.parts[purpose.id] = usage
                }
            }
            return byLabel.values.sorted {
                if $0.usage.total != $1.usage.total { return ($0.usage.total ?? 0) > ($1.usage.total ?? 0) }
                return $0.id < $1.id
            }
        }

        mutating func add(_ row:Entry) {
            usage.add(row)
            if row.attribution == .ambiguous { inconclusive += 1 }
            groups[row.purpose,default:Purpose(id:row.purpose)].add(row)
        }
    }
    /// The reverse lookup uses precisely the same partition. Missing cells
    /// remain absent even when a measured net count in another cell is zero.
    public struct ModelPurposes: Identifiable, Sendable {
        public let id: String
        public fileprivate(set) var usage = ActivityUsage()
        public fileprivate(set) var parts: [UsagePurpose:ActivityUsage] = [:]
    }
    public let byModel: [ModelPurposes]
    public let forwarded: [String:[ReviewHint]]
    public let inconclusive: Int
    public let purposes: [Purpose]
    public let codex: ActivityUsage
    public let groups: [Group]
    public let records, labelled: Int
    public init(_ board:Board, net:Bool, activities:[SessionActivity] = [], interval:DateInterval? = nil) {
        forwarded = Self.reviewHints(board,activities:activities,interval:interval)
        var bins = [Key:Group]()
        var known = 0
        var summary = PurposeSummary()
        for row in board.rows {
            if row.provider == .codex { summary.add(row) }
            let key = Key(provider:row.provider,label:row.model)
            var group = bins[key] ?? Group(id:key)
            group.records += 1
            group.total += row.total
            if let value = row.shown(net:net) { group.shown? += value }
            else { group.shown = nil }
            if row.model != nil { known += 1 }
            bins[key] = group
        }
        codex = summary.usage
        purposes = summary.purposes
        inconclusive = summary.inconclusive
        byModel = summary.byModel
        groups = bins.values.sorted {
            if $0.shown != $1.shown { return ($0.shown ?? -1) > ($1.shown ?? -1) }
            if $0.id.provider != $1.id.provider { return $0.id.provider.rawValue < $1.id.provider.rawValue }
            return ($0.id.label ?? "") < ($1.id.label ?? "")
        }
        records = board.rows.count
        labelled = known
    }
}
