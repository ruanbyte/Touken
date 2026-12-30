import SwiftUI

extension View {
    func probedAction(_ id:String,flag:String)->some View {
        accessibilityIdentifier(id)
        #if CANDIDATE_TEST
            .background {
                if ProcessInfo.processInfo.environment[flag]=="1" {
                    ActionProbe(id:id).accessibilityHidden(true)
                }
            }
        #endif
    }
}

#if CANDIDATE_TEST
// Anchors report the actual button position in isolated UI tests.
// All clicks still go through SwiftUI. The anchor never intercepts an event.
struct ActionProbe:NSViewRepresentable {
    final class Anchor:NSView {
        var id=""
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    let id:String
    func makeNSView(context:Context)->Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {view.id=id}
}
#endif

enum PreferencePane:Int,CaseIterable,Identifiable {
    // Declaration order drives the sidebar. Existing entry points use the stable IDs.
    case general=6,appearance=0,menu=1,notifications=7,accounts=2,subscriptions=3,data=4,updates=5
    var id:Int { rawValue }
    var title:String {
        switch self {
        case .general:return L("通用","General")
        case .appearance:return L("外观","Appearance")
        case .menu:return L("菜单栏","Menu Bar")
        case .notifications:return L("通知","Notifications")
        case .accounts:return L("工具与账户","Tools & Accounts")
        case .subscriptions:return L("订阅","Subscriptions")
        case .data:return L("数据管理","Data Management")
        case .updates:return L("软件更新","Software Update")
        }
    }
    var symbol:String {
        switch self {
        case .general:return "slider.horizontal.3"
        case .appearance:return "circle.lefthalf.filled"
        case .menu:return "menubar.rectangle"
        case .notifications:return "bell"
        case .accounts:return "person.crop.circle"
        case .subscriptions:return "calendar"
        case .data:return "externaldrive"
        case .updates:return "arrow.triangle.2.circlepath"
        }
    }
}

enum PreferenceLayout {
    static let detail:CGFloat = AppLanguage.isChinese ? 650:700
    static let sidebar:CGFloat = AppLanguage.isChinese ? 186:218
    static let width:CGFloat = sidebar + detail
    static let height:CGFloat = 585

    static func date(_ value:Date,locale:Locale = AppLanguage.locale)->String {
        value.formatted(.dateTime.year().month(.defaultDigits).day().locale(locale))
    }
}

extension View {
    func preferencesGroup(vertical:CGFloat=14) -> some View {
        padding(.horizontal,16).padding(.vertical,vertical)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(PreferenceBackground())
    }

    func preferenceScrolling() -> some View {
        scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible)
            .scrollIndicatorsFlash(onAppear:true)
    }

    func preferenceIdentifier(_ id:String)->some View {
        accessibilityIdentifier(id)
            #if FIRST_RUN_TEST
            .background(ButtonProbe(name:id))
            #endif
    }
}

// Keep explanatory copy outside the title row, so wrapping cannot move the control.
struct PreferenceRow<Control:View>:View {
    let title:String
    let control:Control
    let accessibilityTitle:String
    init(_ title:String,accessibilityTitle:String?=nil,@ViewBuilder control:()->Control) {
        self.title=title
        self.accessibilityTitle=accessibilityTitle ?? title
        self.control=control()
    }
    var body:some View {
        HStack(spacing:12) {
            Text(title).font(ToukenType.body.weight(.semibold)).accessibilityHidden(true)
            Spacer(minLength:0)
            control.labelsHidden().accessibilityLabel(accessibilityTitle)
        }
    }
}

struct PreferenceBackground:View {
    @Environment(\.colorSchemeContrast) private var contrast
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:ToukenLayout.groupRadius)
        shape.fill(Color.adaptive(0xffffff,0x25282e))
            .overlay {
                if contrast == .increased {shape.strokeBorder(Color.previewDetail,lineWidth:1)}
            }
            .allowsHitTesting(false)
    }
}

// Keep the stored tone and hue keys compatible with existing installations.
// A system-following accent is a policy, never a fixed blue color swatch.
enum AccentChoice:Equatable,Hashable {
    case standard,system,black,white,graphite,hue(Int)
    static let palette:[Self] = [.black,.graphite,.white,.standard,.hue(252),.hue(167),.hue(300),.hue(355),.hue(62)]
    var custom:Bool { self != .system && !Self.palette.contains(self) }
    var name:String {
        switch self {
        case .standard:return L("默认蓝","Blue")
        case .system:return L("系统强调色","System")
        case .black:return L("黑色","Black")
        case .graphite:return L("石墨灰","Graphite")
        case .white:return L("白色","White")
        case .hue(252):return L("靛蓝","Indigo")
        case .hue(167):return L("薄荷绿","Mint")
        case .hue(300):return L("紫色","Purple")
        case .hue(355):return L("玫瑰红","Rose")
        case .hue(62):return L("柠檬黄","Lemon")
        case .hue:return L("自定义","Custom")
        }
    }
    var color:Color {
        switch self {
        case .standard:return .adaptive(0x187bf1,0x54a5ff)
        case .system:return Color(nsColor:.controlAccentColor)
        case .black:return .black
        case .graphite:return Color(white:0.44)
        case .white:return .white
        case .hue(let degree):return Color(hue:Double(degree)/360,saturation:0.65,brightness:0.85)
        }
    }
}
extension PreviewUI {
    var accentChoice:AccentChoice {
        get {
            switch tone {
            case 1:return .system
            case 2:return .hue(Int(hue.rounded()))
            case 3:return .black
            case 4:return .white
            case 5:return .graphite
            default:return .standard
            }
        }
        set {
            switch newValue {
            case .standard:tone=0
            case .system:tone=1
            case .black:tone=3
            case .white:tone=4
            case .graphite:tone=5
            case .hue(let degree):hue=Double(degree);tone=2
            }
        }
    }
}
