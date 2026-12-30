import Foundation

/// Physical key plus standard modifiers. No text stream or event payload is retained.
public struct PanelShortcut: Codable, Equatable, Sendable {
    public struct Modifiers: OptionSet, Codable, Sendable {
        public let rawValue: UInt8
        public init(rawValue:UInt8) { self.rawValue = rawValue }
        public static let command = Self(rawValue:1)
        public static let control = Self(rawValue:2)
        public static let option = Self(rawValue:4)
        public static let shift = Self(rawValue:8)
    }
    public enum Invalid:Error { case unsupported, modifiers, reserved }

    public let code: UInt16
    public let modifiers: Modifiers
    public let key: String

    private static let codes: Set<UInt16> = [
        0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,16,17,18,19,20,21,22,23,25,26,28,29,
        31,32,34,35,37,38,40,45,46
    ]
    private static let special: [UInt16:String] = [
        49:"␣",123:"←",124:"→",125:"↓",126:"↑",122:"F1",120:"F2",99:"F3",118:"F4",
        96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",
        105:"F13",107:"F14",113:"F15",106:"F16",64:"F17",79:"F18",80:"F19",90:"F20"
    ]

    public init(code:UInt16, modifiers:Modifiers, character:String) throws {
        guard modifiers.rawValue < 16, !modifiers.isDisjoint(with:[.command,.control]),
              modifiers.rawValue.nonzeroBitCount >= 2 else { throw Invalid.modifiers }
        let key:String
        if let symbol = Self.special[code] { key = symbol }
        else {
            guard Self.codes.contains(code), character.utf8.count == 1,
                  let byte = character.utf8.first, (65...90).contains(byte) ||
                  (97...122).contains(byte) || (48...57).contains(byte) else { throw Invalid.unsupported }
            key = character.uppercased()
        }
        // Protect our own commands and common system shortcuts even when
        // another app has not reserved them through the hot key API.
        if (modifiers == [.command,.shift] && ["L","W","Q","Z","3","4","5","6"].contains(key)) ||
           (modifiers == [.command,.control] && ["Q","F","␣"].contains(key)) ||
           (modifiers == [.command,.option] && ["W","H","M","D","␣"].contains(key)) {
            throw Invalid.reserved
        }
        self.code = code
        self.modifiers = modifiers
        self.key = key
    }

    public var needsLayout:Bool { Self.codes.contains(code) }

    public var title:String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "") +
        (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + key
    }

    private enum CodingKeys:String,CodingKey { case code,modifiers,key }
    public init(from decoder:Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        let code = try data.decode(UInt16.self,forKey:.code)
        let key = try data.decode(String.self,forKey:.key)
        try self.init(code:code,modifiers:data.decode(Modifiers.self,forKey:.modifiers),character:key)
        guard self.key == key else { throw Invalid.unsupported }
    }
}

public struct ShortcutPreference: Codable, Equatable, Sendable {
    public private(set) var last: PanelShortcut?
    public private(set) var enabled = false
    public var requested:PanelShortcut? { enabled ? last : nil }

    public init() {}
    public mutating func choose(_ value:PanelShortcut?) {
        if let value { last = value }
        enabled = value != nil
    }

    private static let key = "shortcut.panel.v1"
    public static func load(_ defaults:UserDefaults?) -> Self {
        guard let data = defaults?.data(forKey:key), data.count <= 512,
              let state = try? JSONDecoder().decode(Self.self,from:data),
              !state.enabled || state.last != nil else { return Self() }
        return state
    }
    public func save(_ defaults:UserDefaults?) {
        if let defaults, let data = try? JSONEncoder().encode(self) { defaults.set(data,forKey:Self.key) }
    }
}
