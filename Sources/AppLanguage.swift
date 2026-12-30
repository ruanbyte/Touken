import Foundation

/// Match the app's menu, alerts, date controls and Sparkle for the lifetime of
/// the process. AppleLanguages is written only to Touken's own preference domain.
enum AppLanguage:String, CaseIterable {
    case system, english="en", chinese="zh-Hans"

    static func resolve(_ selection:Self, preferred:[String])->Self {
        if selection != .system { return selection }
        for tag in preferred {
            switch tag.lowercased().split(whereSeparator:{$0=="-" || $0=="_"}).first {
            case "zh":return .chinese
            case "en":return .english
            default:continue
            }
        }
        return .english
    }

    static func selection(in store:UserDefaults,domain:String)->Self {
        guard let languages=store.persistentDomain(forName:domain)?["AppleLanguages"] as? [String],
              let first=languages.first else {return .system}
        return resolve(.system,preferred:[first])
    }

    func save(in store:UserDefaults) {
        if self == .system {store.removeObject(forKey:"AppleLanguages")}
        else {store.set([rawValue],forKey:"AppleLanguages")}
    }

    static let startupSelection:Self = Bundle.main.bundleIdentifier.map {
        selection(in:.standard,domain:$0)
    } ?? .system
    static let active:Self = {
        #if CANDIDATE_TEST
        if let override=ProcessInfo.processInfo.environment["TOUKEN_LANGUAGE"],let choice=Self(rawValue:override) {
            return resolve(choice,preferred:Locale.preferredLanguages)
        }
        #endif
        return resolve(startupSelection,preferred:Locale.preferredLanguages)
    }()
    static var isChinese:Bool {active == .chinese}
    static let locale = Locale(identifier:(isChinese ? "zh_":"en_")+(Locale.current.region?.identifier ?? (isChinese ? "CN":"US")))
    static var environment:[String:String] {["TOUKEN_LANGUAGE":active.rawValue]}
    var label:String {
        switch self {
        case .system:return L("跟随系统","System Default")
        case .english:return "English"
        case .chinese:return "简体中文"
        }
    }
}

/// Evaluate only the selected expression. Interpolation stays type-checked,
/// and each language can change word order or inflect a count independently.
@inline(__always)
func L(_ zh:@autoclosure ()->String,_ en:@autoclosure ()->String)->String {
    AppLanguage.isChinese ? zh():en()
}

extension AppLanguage {
    static func tokenUnit(_ count:Int)->String {
        !isChinese && count == 1 ? "token" : "tokens"
    }

    static func tokens(_ count:Int)->String {
        count.formatted()+" "+tokenUnit(count)
    }

    /// Keep already formatted counts (including grouping separators) intact.
    static func count(_ value:String,_ singular:String) -> String {
        value+" "+singular+(value == "1" ? "":"s")
    }
}
