import Foundation

/// Only explicit choices are persisted. A transient match belongs to the
/// current process, never a list of apps, timestamps or activity history.
public struct PanelScope: Equatable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable { case all, locked, follow }
    public static let supported: [Provider] = [.codex, .cursor, .grokBuild, .antigravity]
    public var mode: Mode = .all
    public var lockedSource: Provider?
    public var fallback: Provider?
    public var fixed: Provider? {
        get { mode == .locked ? lockedSource : fallback }
        set {
            if mode == .locked { lockedSource = newValue }
            else { fallback = newValue }
        }
    }
    public var enabled: Set<Provider> = []

    public init() {}

    public var observes: Bool {
        mode == .follow && !enabled.isDisjoint(with: Self.supported)
    }

    public func match(bundleID: String?) -> Provider? {
        guard observes else { return nil }
        let provider: Provider
        switch bundleID {
        case "com.openai.codex": provider = .codex
        case "com.todesktop.230313mzl4w4u92":
            // Both clients use the same identifier. Follow the explicit choice.
            provider = enabled.contains(.grokBuild) ? .grokBuild : .cursor
        case "com.google.antigravity", "com.google.antigravity-ide": provider = .antigravity
        default: return nil
        }
        return enabled.contains(provider) ? provider : nil
    }

    public func resolved(match: Provider?) -> Provider? {
        switch mode {
        case .all: return nil
        case .locked: return fixed
        case .follow:
            guard let match, enabled.contains(match), Self.supported.contains(match) else { return fixed }
            return match
        }
    }

    private static let key = "panelScope.v1"
    public func save(to preferences: UserDefaults?) {
        guard let preferences, let data = try? JSONEncoder().encode(self) else { return }
        preferences.set(data, forKey:Self.key)
    }
    public static func load(from preferences: UserDefaults?) -> Self {
        guard let data = preferences?.data(forKey:key), data.count <= 1024,
              let value = try? JSONDecoder().decode(Self.self,from:data) else { return Self() }
        return value
    }
}

extension Board {
    /// Reuse the sorted, grouped rows of this day. Never invalidate the open
    /// dashboard or re-read the vault when the active app changes.
    public func scoped(to provider: Provider) -> Board {
        // A single-tool day can share its sorted array, but the coverage,
        // source flags and search identity still belong to the selection.
        let selected = rows.allSatisfy { $0.provider == provider } ? rows : rows.filter { $0.provider == provider }
        return Board(rows:selected,
              sources:sources.filter { $0.id == provider }, excluding:excluding,
              excludedTools:excludedTools.filter { $0 == provider })
    }
}

extension PanelScope {
    /// A direct choice changes the menu only. Keep the last lock and the
    /// foreground fallback independent so switching back is reversible.
    public mutating func select(_ tool: Provider?) {
        if let tool {
            lockedSource = tool
            mode = .locked
        } else {
            mode = .all
        }
    }
}

/// Keep the same order in both windows. Sort once on entry, never under
/// the pointer when a background import adds a newly active tool.
public struct ToolList: Equatable, Sendable {
    public enum Group: CaseIterable, Sendable { case connected, recorded, other }
    public let groups: [Group:[Provider]]
    public var order: [Provider] { Group.allCases.flatMap { groups[$0] ?? [] } }

    public init(connected: [Provider], recorded: [Provider], privacy: Bool) {
        var result = [Group:[Provider]]()
        for tool in Provider.allCases {
            let group: Group
            if !privacy && connected.contains(tool) { group = .connected }
            else if !privacy && recorded.contains(tool) { group = .recorded }
            else { group = .other }
            result[group,default:[]].append(tool)
        }
        groups = result
    }
}
