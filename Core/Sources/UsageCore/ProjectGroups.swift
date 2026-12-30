import Foundation

/// A member points directly to its primary directory. Labels are never lookup keys.
/// Keep member labels intact while grouped so detaching restores their prior values.
public struct ProjectGroups: Codable, Equatable, Sendable {
    public enum Issue: Error { case invalidLabel, duplicateName, invalidMembership }

    private var parents: [String: String] = [:]
    private var names: [String: String] = [:]
    private var categories: [String: String] = [:]

    public init() {}

    public func resolve(_ project: String) -> String { parents[project] ?? project }
    public func directoryName(_ project: String) -> String { names[project] ?? project }
    public func displayName(_ project: String) -> String { directoryName(resolve(project)) }
    public func category(_ project: String) -> String? { categories[resolve(project)] }
    public func members(of project: String) -> Set<String> {
        let primary = resolve(project)
        return Set(parents.compactMap { $0.value == primary ? $0.key : nil }).union([primary])
    }

    /// Clear obsolete labels too. Losing the primary restores each surviving directory.
    public mutating func retain(_ surviving: Set<String>) {
        parents = parents.filter { surviving.contains($0.key) && surviving.contains($0.value) }
        names = names.filter { surviving.contains($0.key) }
        categories = categories.filter { surviving.contains($0.key) }
    }

    /// Replace one group's membership and labels atomically. Empty text clears a label.
    /// Only independent directories can join. Never silently take members of another group.
    public mutating func update(project: String, members: Set<String>, name: String, category: String) throws {
        let demo = Self.samples.contains(project)
        let otherRoots = Set(parents.values).subtracting([project])
        guard members.contains(project), resolve(project) == project,
              members.isDisjoint(with: otherRoots),
              members.allSatisfy({ key in
                  (demo ? Self.samples.contains(key) : Self.isID(key)) &&
                  (parents[key] == nil || parents[key] == project)
              }) else { throw Issue.invalidMembership }

        let title = try Self.label(name)
        let kind = try Self.label(category)
        if let title, names.contains(where: { $0.key != project && $0.value.lowercased() == title.lowercased() }) {
            throw Issue.duplicateName
        }
        var next = self
        next.parents = parents.filter { $0.value != project }
        for key in members where key != project { next.parents[key] = project }
        next.names[project] = title
        next.categories[project] = kind
        try next.validate(demo: demo)
        self = next
    }

    private static let samples: Set<String> = ["Northstar", "Paper Trail"]
    private static func isID(_ key: String) -> Bool {
        key.utf8.count == 12 && key.hasPrefix("P-") &&
            key.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    private static func label(_ input: String) throws -> String? {
        let value = input.trimmingCharacters(in: CharacterSet(charactersIn: " ")).precomposedStringWithCanonicalMapping
        if value.isEmpty { return nil }
        let lower = value.lowercased()
        guard value.unicodeScalars.count <= 24, !lower.hasPrefix("p-"), !lower.hasPrefix("s-"),
              !["未分配", "unassigned", "未分类", "uncategorized"].contains(lower),
              !samples.contains(where: { $0.lowercased() == lower }) else { throw Issue.invalidLabel }
        var hasText = false
        for scalar in value.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber:
                hasText = true
            default:
                guard scalar == " " || scalar == "-" || scalar == "_" else { throw Issue.invalidLabel }
            }
        }
        guard hasText else { throw Issue.invalidLabel }
        return value
    }

    private func validate(demo: Bool) throws {
        let keys = Set(parents.keys).union(parents.values).union(names.keys).union(categories.keys)
        guard keys.count <= 500_000, keys.allSatisfy({ demo ? Self.samples.contains($0) : Self.isID($0) }),
              Set(parents.keys).isDisjoint(with: parents.values),
              Set(names.values.map { $0.lowercased() }).count == names.count else { throw Issue.invalidMembership }
        for value in Array(names.values) + categories.values {
            guard try Self.label(value) == value else { throw Issue.invalidLabel }
        }
    }

    private enum CodingKeys: CodingKey { case parents, names, categories }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        parents = try values.decode([String: String].self, forKey: .parents)
        names = try values.decode([String: String].self, forKey: .names)
        categories = try values.decode([String: String].self, forKey: .categories)
        try validate(demo: false)
    }

    public func encode(to encoder: Encoder) throws {
        // Demo labels may be edited in memory but never enter a local archive.
        try validate(demo: false)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(parents, forKey: .parents)
        try values.encode(names, forKey: .names)
        try values.encode(categories, forKey: .categories)
    }
}
