import Foundation

/// Only display preferences. Readings, tool matches and quota grants never enter defaults.
public struct MenuBarLayout: Codable, Equatable, Sendable {
    public enum Metric: String, CaseIterable, Codable, Sendable {
        case usage, input, output, cache, estimate, remaining, reset
        public var demoOnly: Bool { self == .estimate }
    }
    public enum Width: Int, CaseIterable, Codable, Sendable {
        case compact = 150, standard = 180, wide = 240
    }
    public var width: Width = .standard
    public private(set) var metrics: [Metric] = [.usage]
    public init() {}

    public mutating func set(_ metric: Metric, enabled: Bool) {
        if enabled {
            if !metrics.contains(metric) { metrics.append(metric) }
        } else { metrics.removeAll { $0 == metric } }
    }

    public mutating func move(_ metric: Metric, by change: Int) {
        guard change == 1 || change == -1, let i = metrics.firstIndex(of:metric),
              metrics.indices.contains(i+change) else { return }
        metrics.swapAt(i,i+change)
    }

    /// Truncate only the tail, so a shorter item never leapfrogs a higher priority.
    public func visible(via fits: (ArraySlice<Metric>) -> Bool) -> ArraySlice<Metric> {
        var result = metrics[...]
        while result.count > 1 && !fits(result) { result = result.dropLast() }
        return result
    }

    private static let key = "menuBarLayout.v1"
    private var validForLocalData: Bool {
        Set(metrics).count == metrics.count && !metrics.contains(where: \.demoOnly)
    }
    public func save(to defaults: UserDefaults?) {
        guard let defaults, validForLocalData, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data,forKey:Self.key)
    }
    public static func load(from defaults: UserDefaults?) -> Self {
        guard let data = defaults?.data(forKey:key), data.count <= 512,
              let result = try? JSONDecoder().decode(Self.self,from:data), result.validForLocalData else { return Self() }
        return result
    }
}
