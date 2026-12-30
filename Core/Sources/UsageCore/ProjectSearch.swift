import Foundation

/// Search a single immutable day using only its existing display identifiers.
/// Paging affects the list, never the totals or percentages of the board.
public enum ProjectSearch {
    public static let pageSize = 12

    public struct Page<Item> {
        public let items: [Item]
        public let total: Int
        public let offset: Int
        public var hasNext: Bool { offset + items.count < total }
    }

    public struct Project: Identifiable {
        public let ranking: Ranking
        public var id: String { ranking.id }
        public fileprivate(set) var providers = Set<Provider>()
        public fileprivate(set) var number: Int?
    }

    public struct Session: Identifiable {
        public let latest: Entry
        public var id: String { latest.id }
        public fileprivate(set) var count = 0
        public fileprivate(set) var shown: Int? = 0
    }

    private struct SessionKey: Hashable {
        let project, session: String
    }

    private static func term(_ query: String, _ privacy: Bool) -> String {
        privacy ? "" : query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Only the positions of hits are retained. Materialize the visible page
    /// from the very same snapshot, even if the history changes during search.
    public struct Results<Item> {
        fileprivate let total: Int
        fileprivate let item: (Int) -> Item

        public func page(_ requested: Int = 0, overview: Bool = false) -> Page<Item> {
            let limit = overview ? 4 : pageSize
            let last = max(0, total - 1) / limit
            let offset = overview ? 0 : min(max(0, requested), last) * limit
            let items = (offset..<min(offset + limit, total)).map(item)
            return Page(items: items, total: total, offset: offset)
        }
    }

    private static func positions(count: Int, text: String, check: () throws -> Void,
                                  matches: (Int) -> Bool) rethrows -> [Int]? {
        guard !text.isEmpty else { return nil }
        var hits = [Int]()
        for index in 0..<count {
            if index.isMultiple(of: 512) { try check() }
            if matches(index) { hits.append(index) }
        }
        return hits
    }

    public static func matchingProjects(in board: Board, groups: ProjectGroups, query: String,
                                        privacy: Bool, check: () throws -> Void) rethrows -> Results<Project> {
        let text = term(query, privacy)
        let hits = try positions(count: board.projects.count, text: text, check: check) { index in
            let id = board.projects[index].id
            if id.lowercased().contains(text) { return true }
            let name = id == "—" ? "未分配 Unassigned" : groups.displayName(id)
            return (name != id && name.lowercased().contains(text)) ||
                groups.category(id)?.lowercased().contains(text) == true
        }
        return Results(total: hits?.count ?? board.projects.count) { position in
            let ranking = board.projects[hits?[position] ?? position]
            var item = Project(ranking: ranking)
            if let number = board.projectNumbers[ranking.id] {
                let mask = board.projectProviders[number - 1]
                for provider in Provider.allCases where mask & provider.searchBit != 0 {
                    item.providers.insert(provider)
                }
                if privacy { item.number = number }
            }
            return item
        }
    }

    public static func projects(in board: Board, groups: ProjectGroups, query: String = "",
                                privacy: Bool, page: Int = 0, overview: Bool = false) -> Page<Project> {
        matchingProjects(in: board, groups: groups, query: query, privacy: privacy, check: {})
            .page(page, overview: overview)
    }

    /// Built only when sessions are requested. The temporary dictionary is
    /// released after aggregation. No second copy of the day's entries.
    public struct SessionIndex {
        private struct Summary {
            let latest: Int
            var count = 0
            var shown: Int? = 0
        }

        public let boardID: UUID
        public let net: Bool
        private let rows: [Entry]
        private let summaries: [Summary]

        public init(in board: Board, net: Bool, check: () throws -> Void) rethrows {
            boardID = board.searchID
            self.net = net
            rows = board.rows
            // The recent list contains distinct session IDs. Only a single
            // project AND one distinct ID can reuse the board totals safely.
            if board.projects.count == 1, board.recent.count == 1 {
                try check()
                summaries = [Summary(latest: 0, count: rows.count, shown: net ? board.net : board.total)]
                return
            }
            var slots = [SessionKey: Int]()
            var values = [Summary]()
            // Newest first. Never combine unlinked records across projects.
            for (offset, row) in board.rows.enumerated() {
                if offset.isMultiple(of: 512) { try check() }
                let key = SessionKey(project: row.project, session: row.session)
                let index: Int
                if let previous = slots[key] {
                    index = previous
                } else {
                    index = values.count
                    slots[key] = index
                    values.append(Summary(latest: offset))
                }
                values[index].count += 1
                if let n = row.shown(net: net) { values[index].shown? += n }
                else { values[index].shown = nil }
            }
            summaries = values
        }

        public func matching(query: String, privacy: Bool, check: () throws -> Void) rethrows -> Results<Session> {
            let text = term(query, privacy)
            let hits = try positions(count: summaries.count, text: text, check: check) { index in
                let session = rows[summaries[index].latest].session
                let name = session == "—" ? "未关联会话的记录 Unlinked records" : session
                return name.lowercased().contains(text)
            }
            return Results(total: hits?.count ?? summaries.count) { position in
                let summary = summaries[hits?[position] ?? position]
                return Session(latest: rows[summary.latest], count: summary.count, shown: summary.shown)
            }
        }
    }

    public static func sessions(in board: Board, query: String = "", net: Bool,
                                privacy: Bool, page: Int = 0) -> Page<Session> {
        SessionIndex(in: board, net: net, check: {})
            .matching(query: query, privacy: privacy, check: {}).page(page)
    }
}

extension Provider {
    var searchBit: UInt64 {
        switch self {
        case .codex: 1
        case .claude: 2
        case .cursor: 4
        case .gemini: 8
        case .antigravity: 16
        case .opencode: 32
        case .cline: 64
        case .kilo: 128
        case .ibmBob: 256
        case .pi: 512
        case .omp: 1024
        case .copilot: 2048
        case .grokBuild: 4096
        }
    }
}
