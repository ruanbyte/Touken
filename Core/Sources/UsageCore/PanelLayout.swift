import Foundation

/// Only display choices belong here. In particular, never store the selected
/// day, a project, an account or any values from the current board.
public struct PanelLayout: Codable, Equatable, Sendable {
    public enum Slot: String, Codable, Sendable { case first, second }
    public enum Size: String, Codable, Sendable { case regular, compact }
    public enum TileSize: String, CaseIterable, Codable, Sendable { case small, medium, large }
    public enum Module: String, Codable, CaseIterable, Sendable { case subscription, cache, trend, projects, activity, task }

    public struct Profile: Codable, Equatable, Sendable {
        public var size: Size
        public private(set) var order: [Module]
        private var hidden = Set<Module>()
        // Only dashboards store overrides. Older profiles omit this key.
        private var tileSizes: [String: TileSize]?

        fileprivate init(size: Size, order: [Module]) {
            self.size = size
            self.order = order
        }

        public var visible: [Module] { order.filter(isVisible) }
        public func isVisible(_ module: Module) -> Bool { !hidden.contains(module) }

        public func tileSize(_ module: Module) -> TileSize {
            tileSizes?[module.rawValue] ?? .medium
        }

        public mutating func setTileSize(_ module: Module, _ size: TileSize) {
            var overrides = tileSizes ?? [:]
            overrides[module.rawValue] = size == .medium ? nil : size
            tileSizes = overrides.isEmpty ? nil : overrides
        }

        public func rows(hasData: Bool, hasTask: Bool = false, hasSubscription: Bool = false) -> [[Module]] {
            var rows = [[Module]]()
            for module in visible {
                // Task availability spans dates. Filter before pairing small tiles.
                switch module {
                case .subscription: guard hasSubscription else { continue }
                case .task: guard hasTask else { continue }
                case .projects, .activity: guard hasData else { continue }
                case .cache, .trend: break
                }
                if tileSize(module) == .small, let last = rows.last,
                   last.count == 1, tileSize(last[0]) == .small {
                    rows[rows.count - 1].append(module)
                } else {
                    rows.append([module])
                }
            }
            return rows
        }

        fileprivate var panelOnly: Profile {
            var panel = self
            panel.tileSizes = nil
            return panel
        }

        public mutating func setVisible(_ module: Module, _ visible: Bool) {
            if visible { hidden.remove(module) }
            else { hidden.insert(module) }
        }

        /// Hidden modules keep their place. Only adjacent moves are allowed.
        public mutating func move(_ module: Module, by offset: Int) {
            guard offset == -1 || offset == 1, let index = order.firstIndex(of: module),
                  order.indices.contains(index + offset) else { return }
            order.swapAt(index, index + offset)
        }

        // Manual panel moves reorder one group without moving the positions
        // of the other group in the underlying, unpinned layout.
        fileprivate mutating func reorder(_ module: Module, to destination: Module, in group: [Module]) {
            guard let start = group.firstIndex(of: module), let end = group.firstIndex(of: destination) else { return }
            var moved = group
            moved.insert(moved.remove(at: start), at: end)
            for (slot, item) in zip(order.indices.filter({ group.contains(order[$0]) }), moved) {
                order[slot] = item
            }
        }

        // The old usage module contained both views. Apply its display choices
        // to both, including when the saved manual panel is currently dormant.
        fileprivate mutating func upgrade(from version: Int) throws {
            if version == 0 { try splitUsage() }
            if version < 6 { try splitTask() }
            guard version < 7 else { return }
            guard order.count == 5, Set(order) == [.cache, .trend, .projects, .activity, .task],
                  !hidden.contains(.subscription), tileSizes?[Module.subscription.rawValue] == nil, validSizes else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid pre-subscription module list"))
            }
            // Forecasts used to appear above the usage numbers. Preserve the
            // original visibility for each profile, even a dormant manual panel.
            order.insert(.subscription, at: 0)
            setVisible(.subscription, isVisible(.cache))
            setTileSize(.subscription, tileSize(.cache))
        }

        private mutating func splitTask() throws {
            guard order.count == 4, Set(order) == [.cache, .trend, .projects, .activity],
                  !hidden.contains(.task), tileSizes?[Module.task.rawValue] == nil, validSizes else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid pre-task module list"))
            }
            // Keep the original module and its position. Do not surprise users
            // who hid activity by revealing their task on upgrade.
            order.append(.task)
            setVisible(.task, isVisible(.activity))
            setTileSize(.task, tileSize(.activity))
        }

        private mutating func splitUsage() throws {
            guard order.count == 3, Set(order) == [.cache, .projects, .activity],
                  let index = order.firstIndex(of: .cache), !hidden.contains(.trend),
                  tileSizes?[Module.trend.rawValue] == nil, validSizes else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid legacy module list"))
            }
            order.insert(.trend, at: index + 1)
            setVisible(.trend, isVisible(.cache))
            setTileSize(.trend, tileSize(.cache))
        }

        fileprivate var valid: Bool {
            order.count == Module.allCases.count && Set(order) == Set(Module.allCases) && validSizes
        }

        private var validSizes: Bool {
            guard let tileSizes else { return true }
            return !tileSizes.isEmpty && tileSizes.allSatisfy {
                Module(rawValue: $0.key) != nil && $0.value != .medium
            }
        }

        fileprivate var validPanel: Bool { tileSizes == nil && valid }
    }

    // first and second remain the effective panels for the built-in slots.
    // A saved override survives a temporary switch back to following.
    fileprivate struct Link: Codable, Equatable, Sendable {
        var dashboard: Profile
        var independent: Profile?
        var following = true
        // Panel-only priority. Never reorder the source profile just to pin a row.
        var pins: [Module]?

        private var validPins: Bool {
            guard let pins else { return true }
            return !pins.isEmpty && Set(pins).count == pins.count
        }

        mutating func upgrade(from version: Int) throws {
            guard version >= 5 || pins == nil, version >= 6 || pins?.contains(.task) != true,
                  version >= 7 || pins?.contains(.subscription) != true else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unexpected legacy pins"))
            }
            try dashboard.upgrade(from: version)
            try independent?.upgrade(from: version)
        }

        func resolved(size:Size) -> Profile {
            var result = (following ? dashboard : (independent ?? dashboard)).panelOnly
            result.size = size
            return result
        }
        func valid(for panel:Profile) -> Bool {
            validPins && dashboard.valid && independent?.validPanel != false && (following || independent != nil) &&
                resolved(size:panel.size) == panel
        }
    }

    public struct Personal: Identifiable, Codable, Equatable, Sendable {
        public let id: UUID
        public fileprivate(set) var name: String
        fileprivate let base: Slot
        fileprivate var link: Link
        fileprivate var size: Size
        // A full v2 library can also have two customized built-in slots.
        // Only those two imports may exceed the ordinary creation limit.
        fileprivate var overflowImport: Bool?
    }
    public enum NameError: Error { case invalid, duplicate, missing, full }
    public static let limit = 24
    public private(set) var personal = [Personal]()
    public private(set) var selectedID: UUID?
    private var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return personal.firstIndex { $0.id == selectedID }
    }
    public var selectedName: String? { selectedIndex.map { personal[$0].name } }
    public var active = Slot.first {
        didSet { selectedID = nil }
    }

    private static func normalized(_ name:String) -> String {
        name.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
    }
    private func checkedName(_ raw:String, except id:UUID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 24, name.utf8.count <= 96,
              name.rangeOfCharacter(from:.controlCharacters.union(.newlines)) == nil else {
            throw NameError.invalid
        }
        let key = Self.normalized(name)
        guard !["概览","项目","overview","projects"].contains(key),
              !personal.contains(where:{ $0.id != id && Self.normalized($0.name) == key }) else {
            throw NameError.duplicate
        }
        return name
    }

    public mutating func duplicate(named name:String) throws {
        guard personal.count < Self.limit else { throw NameError.full }
        let copy = Personal(id:UUID(),name:try checkedName(name),base:active,link:link,size:current.size)
        personal.append(copy)
        selectedID = copy.id
    }

    public mutating func renameSelected(to name:String) throws {
        guard let index = selectedIndex else { throw NameError.missing }
        let validated = try checkedName(name,except:selectedID)
        personal[index].name = validated
    }

    public mutating func deleteSelected() throws {
        guard let index = selectedIndex else { throw NameError.missing }
        selectedID = nil
        personal.remove(at:index)
    }

    public mutating func select(_ id:UUID) throws {
        guard let item = personal.first(where:{ $0.id == id }) else { throw NameError.missing }
        active = item.base
        selectedID = id
    }

    public mutating func selectNext() {
        if let index = selectedIndex {
            if index+1 < personal.count { try? select(personal[index+1].id) }
            else { active = .first }
        } else if active == .first {
            active = .second
        } else if let next = personal.first {
            try? select(next.id)
        } else {
            active = .first
        }
    }
    private static let overview = Profile(size:.regular,order:Module.allCases)
    private static let projects = Profile(size:.compact,order:[.subscription,.projects,.activity,.cache,.trend,.task])
    private var first = Self.overview
    private var second = Self.projects
    private var firstLink = Link(dashboard:Self.overview)
    private var secondLink = Link(dashboard:Self.projects)

    public init() {}

    private var link: Link {
        get {
            if let index = selectedIndex { return personal[index].link }
            return active == .first ? firstLink : secondLink
        }
        set {
            if let index = selectedIndex { personal[index].link = newValue }
            else if active == .first {
                firstLink = newValue
                first = newValue.resolved(size:first.size)
            } else {
                secondLink = newValue
                second = newValue.resolved(size:second.size)
            }
        }
    }

    public var dashboard: Profile {
        get { link.dashboard }
        set { link.dashboard = newValue }
    }

    /// Pins change only panel priority. Visibility and order still come from
    /// the linked dashboard or the last independently saved panel.
    public var panelOrder: [Module] {
        let base = current.order
        guard let pins = link.pins else { return base }
        return base.filter(pins.contains) + base.filter { !pins.contains($0) }
    }

    public var visiblePanelModules: [Module] { panelOrder.filter(current.isVisible) }
    public func isPinned(_ module: Module) -> Bool { link.pins?.contains(module) == true }

    public mutating func togglePin(_ module: Module) {
        var selected = Set(link.pins ?? [])
        if selected.remove(module) == nil {
            guard current.isVisible(module) else { return }
            selected.insert(module)
        }
        link.pins = selected.isEmpty ? nil : Module.allCases.filter(selected.contains)
    }

    private func group(containing module: Module) -> [Module] {
        let pinned = isPinned(module)
        return current.order.filter { isPinned($0) == pinned }
    }

    private func neighbor(of module: Module, by offset: Int) -> Module? {
        let items = group(containing: module)
        guard offset == -1 || offset == 1, let index = items.firstIndex(of: module),
              items.indices.contains(index + offset) else { return nil }
        return items[index + offset]
    }

    public func canMovePanel(_ module: Module, by offset: Int) -> Bool {
        neighbor(of: module, by: offset) != nil
    }

    public mutating func movePanel(_ module: Module, by offset: Int) {
        guard let target = neighbor(of: module, by: offset) else { return }
        movePanel(module, to: target)
    }

    @discardableResult
    public mutating func movePanel(_ module: Module, to destination: Module) -> Bool {
        guard module != destination, isPinned(module) == isPinned(destination) else { return false }
        let items = group(containing: module)
        current.reorder(module, to: destination, in: items)
        return true
    }

    public var followsDashboard: Bool {
        get { link.following }
        set {
            var state = link
            if !newValue && state.independent == nil { state.independent = current }
            state.following = newValue
            link = state
        }
    }

    public var current: Profile {
        get {
            if let index = selectedIndex { return link.resolved(size:personal[index].size) }
            return active == .first ? first : second
        }
        set {
            let panel = newValue.panelOnly
            var resized = current
            resized.size = panel.size
            if let index = selectedIndex { personal[index].size = resized.size }
            else if active == .first { first = resized } else { second = resized }
            // Resizing the panel alone deliberately keeps its link intact.
            if resized != panel {
                var state = link
                state.independent = panel
                state.following = false
                link = state
            }
        }
    }

    private var preset: Profile { active == .first ? Self.overview : Self.projects }
    public var isDefault: Bool { followsDashboard && link.pins == nil && link.independent == nil && current.size == preset.size }
    public var dashboardIsDefault: Bool { dashboard == preset }
    public var selectedMatchesPreset: Bool { dashboardIsDefault && isDefault }
    public mutating func resetDashboard() { dashboard = preset }
    public mutating func resetCurrent() {
        link = Link(dashboard:dashboard)
        current.size = preset.size
    }

    private var changedPresets: [Slot] {
        var slots = [Slot]()
        if firstLink != Link(dashboard:Self.overview) || first.size != Self.overview.size { slots.append(.first) }
        if secondLink != Link(dashboard:Self.projects) || second.size != Self.projects.size { slots.append(.second) }
        return slots
    }

    /// Convert a draft's changed presets into editable copies before publishing it.
    /// A full library must reject the entire draft, including any earlier slot.
    public func protectingPresets(english: Bool) throws -> Self {
        let changed = changedPresets
        guard changed.isEmpty || personal.count + changed.count <= Self.limit else { throw NameError.full }
        return movingPresets(changed, english:english)
    }

    private func movingPresets(_ slots: [Slot], english: Bool) -> Self {
        var result = self
        for slot in slots {
            let overview = slot == .first
            let title = overview ? (english ? "My Overview" : "我的概览") : (english ? "My Projects" : "我的项目")
            var name = title
            var suffix = 2
            while result.personal.contains(where:{ Self.normalized($0.name) == Self.normalized(name) }) {
                name = title + " " + String(suffix)
                suffix += 1
            }
            let copy = Personal(id:UUID(),name:name,base:slot,link:overview ? firstLink : secondLink,
                                size:overview ? first.size : second.size,
                                overflowImport:result.personal.count >= Self.limit ? true : nil)
            result.personal.append(copy)
            if selectedID == nil && active == slot { result.selectedID = copy.id }
            if overview {
                result.first = Self.overview
                result.firstLink = Link(dashboard:Self.overview)
            } else {
                result.second = Self.projects
                result.secondLink = Link(dashboard:Self.projects)
            }
        }
        return result
    }

    private static let storageKey = CodingUserInfoKey(rawValue:"panelLayout.storageKey")!
    private var format = 7
    private enum CodingKeys: CodingKey { case format, active, first, second, firstLink, secondLink, personal, selectedID }

    public init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        let key = decoder.userInfo[Self.storageKey] as? String
        let legacy = !values.contains(.format)
        let version = legacy ? 0 : try values.decode(Int.self,forKey:.format)
        let expected: Bool
        switch key {
        case Self.subscriptionKey: expected = version == format
        case Self.taskKey: expected = version == 6
        case Self.pinKey: expected = version == 5
        case Self.trendKey: expected = version == 4
        case Self.protectedKey, Self.libraryKey, Self.key: expected = legacy
        default: expected = legacy || version == 4 || version == 5 || version == 6 || version == format
        }
        guard expected else {
            throw DecodingError.dataCorruptedError(forKey:.format,in:values,debugDescription:"Unsupported layout format")
        }
        if !legacy || key == Self.protectedKey {
            guard values.contains(.firstLink), values.contains(.secondLink), values.contains(.personal) else {
                throw DecodingError.dataCorruptedError(forKey:.format,in:values,debugDescription:"Incomplete layout")
            }
        }
        active = try values.decode(Slot.self,forKey:.active)
        first = try values.decode(Profile.self,forKey:.first)
        second = try values.decode(Profile.self,forKey:.second)
        try first.upgrade(from: version)
        try second.upgrade(from: version)
        func read(_ key:CodingKeys, _ panel:Profile, _ preset:Profile) throws -> Link {
            guard panel.validPanel else { throw DecodingError.dataCorruptedError(forKey:key,in:values,debugDescription:"Invalid panel profile") }
            if values.contains(key) {
                var state = try values.decode(Link.self,forKey:key)
                try state.upgrade(from: version)
                guard state.valid(for:panel) else {
                    throw DecodingError.dataCorruptedError(forKey:key,in:values,debugDescription:"Inconsistent panel layout")
                }
                return state
            }
            // v1 had no dashboard. Preserve manual panel ordering and visibility.
            let state = Link(dashboard:preset)
            if state.resolved(size:panel.size) == panel { return state }
            return Link(dashboard:preset,independent:panel,following:false)
        }
        firstLink = try read(.firstLink,first,Self.overview)
        secondLink = try read(.secondLink,second,Self.projects)
        if legacy && !values.contains(.personal) {
            personal = []
        } else {
            personal = try values.decode([Personal].self,forKey:.personal)
            for i in personal.indices { try personal[i].link.upgrade(from: version) }
        }
        selectedID = try values.decodeIfPresent(UUID.self,forKey:.selectedID)
        let overflow = personal.filter { $0.overflowImport == true }
        guard personal.count <= Self.limit + overflow.count, Set(overflow.map(\.base)).count == overflow.count,
              Set(personal.map(\.id)).count == personal.count,
              selectedID == nil || personal.contains(where:{ $0.id == selectedID && $0.base == active }) else {
            throw DecodingError.dataCorruptedError(forKey:.personal,in:values,debugDescription:"Invalid layout selection")
        }
        for item in personal {
            guard (try? checkedName(item.name,except:item.id)) == item.name,
                  item.link.valid(for:item.link.resolved(size:item.size)) else {
                throw DecodingError.dataCorruptedError(forKey:.personal,in:values,debugDescription:"Invalid personal layout")
            }
        }
    }

    // The caller injects an isolated preferences domain, or nil for no storage.
    private static let key = "panelLayout.v1"
    private static let libraryKey = "panelLayout.v2"
    private static let protectedKey = "panelLayout.v3"
    private static let trendKey = "panelLayout.v4"
    private static let pinKey = "panelLayout.v5"
    private static let taskKey = "panelLayout.v6"
    private static let subscriptionKey = "panelLayout.v7"

    private static func decode(_ data: Data, key: String) throws -> Self {
        let decoder = JSONDecoder()
        decoder.userInfo[storageKey] = key
        return try decoder.decode(Self.self, from:data)
    }

    /// Keep the old keys untouched for downgrades. Reopening uses the same IDs
    /// even if the user has since changed languages or removed an imported copy.
    public static func loadForApp(from preferences: UserDefaults?, english: Bool) -> Self {
        guard let preferences else { return Self() }
        for key in [subscriptionKey, taskKey, pinKey, trendKey, protectedKey] where preferences.object(forKey:key) != nil {
            guard let data = preferences.data(forKey:key), data.count <= 65536,
                  let layout = try? decode(data,key:key),
                  layout.changedPresets.isEmpty else { return Self() }
            if key != subscriptionKey { layout.saveForApp(to:preferences) }
            return layout
        }
        guard let old = legacyLayout(from:preferences, requireLegacyFormat:true) else { return Self() }
        let upgraded = old.movingPresets(old.changedPresets,english:english)
        upgraded.saveForApp(to:preferences)
        return upgraded
    }

    @discardableResult public func saveForApp(to preferences: UserDefaults?) -> Bool {
        guard let preferences, changedPresets.isEmpty,
              let data = try? JSONEncoder().encode(self), data.count <= 65536 else { return false }
        preferences.set(data,forKey:Self.subscriptionKey)
        return true
    }

    public static func load(from preferences: UserDefaults?) -> Self {
        legacyLayout(from:preferences, requireLegacyFormat:false) ?? Self()
    }

    private static func legacyLayout(from preferences: UserDefaults?, requireLegacyFormat: Bool) -> Self? {
        let upgraded = preferences?.object(forKey:libraryKey) != nil
        guard let data = preferences?.data(forKey:upgraded ? libraryKey : key),
              data.count <= (upgraded ? 32768 : 2048),
              let layout = try? decode(data,key:requireLegacyFormat ? (upgraded ? libraryKey : key) : ""),
              layout.personal.count <= Self.limit, layout.first.valid, layout.second.valid else { return nil }
        return layout
    }
}
