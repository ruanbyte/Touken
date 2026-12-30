import SwiftUI
import AppKit
import UsageCore

// Shared reading sizes. Keep status item metrics and axis labels independent.
enum ToukenType {
    static let page = Font.system(size:22,weight:.bold)
    static let section = Font.system(size:17,weight:.semibold)
    static let panelTitle = Font.system(size:15,weight:.semibold)
    static let body = Font.system(size:13)
    static let action = Font.system(size:13,weight:.medium)
    static let detail = Font.system(size:12)
    static let unit = detail.monospacedDigit()
    static func amountSize(total:Bool,compact:Bool)->CGFloat {
        total ? (compact ? 32:38) : (compact ? 25:30)
    }
}
enum ToukenLayout {
    static let tight:CGFloat=4, related:CGFloat=8, group:CGFloat=12, section:CGFloat=16, major:CGFloat=24
    static let rowRadius:CGFloat=10, groupRadius:CGFloat=14, sidebarRadius:CGFloat=12
}
enum ToukenMotion {
    static let hover=Animation.easeOut(duration:0.10)
    static let disclosure=Animation.easeOut(duration:0.18)
    static let page=Animation.easeOut(duration:0.22)
}
extension EnvironmentValues {
    @Entry var toukenReduceMotion = false
}

@MainActor func copyValue(_ text:String) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text,forType:.string)
}

extension View {
    @MainActor func exactTokens(_ value:Int,label:String = L("用量","Usage"),lowerBound:Bool = false) -> some View {
        let prefix = lowerBound ? "≥" : ""
        let exact = prefix + value.formatted()
        let copy = prefix + String(value)
        let spoken=prefix+AppLanguage.tokens(value)
        return self.help(label+" "+spoken+L(" · 右键复制"," · Right-click to copy"))
            .contextMenu {
                Button(L("复制 ","Copy ")+exact) { copyValue(copy) }
            }
            .accessibilityValue(spoken)
            .accessibilityAction(named:L("复制","Copy ")+label) {copyValue(copy)}
    }
}


extension Color {
    // Data labels also sit on the darker sidebar and selected rows.
    static let previewDetail = Color(nsColor:NSColor(name:nil) { appearance in
        switch appearance.bestMatch(from:[.accessibilityHighContrastDarkAqua,.accessibilityHighContrastAqua,.darkAqua,.aqua]) {
        case .accessibilityHighContrastDarkAqua: return .white
        case .accessibilityHighContrastAqua: return .black
        case .darkAqua: return NSColor(srgbRed:0.72,green:0.73,blue:0.75,alpha:1)
        default: return NSColor(srgbRed:0.34,green:0.35,blue:0.37,alpha:1)
        }
    })
    static let previewPaper = Color(nsColor:NSColor(name:nil) { a in
        a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(srgbRed:0.126,green:0.137,blue:0.161,alpha:1) : .white
    })
    static let previewInk = adaptive(0x191c21,0xf3f5f7)
    static let previewCanvas = adaptive(0xfcfdff,0x1a1c20)
    static let previewSide = adaptive(0xe6edf7,0x293241)
    static func adaptive(_ light:Int,_ dark:Int)->Color {
        Color(nsColor:NSColor(name:nil){ a in
            let value=a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark:light
            return NSColor(srgbRed:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,blue:CGFloat(value&255)/255,alpha:1)
        })
    }
}

// A token's category never changes with the user's interface accent.
// The input component includes cache writes. A missing split is not zero.
enum PreviewPart:CaseIterable,Identifiable {
    case input,output,cache
    var id:Self { self }
    static func included(net:Bool)->[Self] {net ? [.input,.output]:allCases}
    var title:String {
        switch self {case .input:return L("输入","Input");case .cache:return L("缓存读取","Cache reads");case .output:return L("输出","Output")}
    }
    var color:Color {
        switch self {
        case .input:return .adaptive(0x327ce2,0x579fff)
        case .cache:return .adaptive(0x108775,0x4ecdb3)
        case .output:return .adaptive(0x925bcc,0xc197fa)
        }
    }
    func value(_ totals:RankTotals)->RankPart {
        switch self {case .input:return totals.inputWithWrite;case .cache:return totals.read;case .output:return totals.output}
    }
}
// Overlay one physical pixel at measured boundaries. Never reserve layout
// space or paint over the only pixel of a very small component.
struct CompositionDividers:View {
    let sizes:[CGFloat]
    let axis:Axis
    @Environment(\.displayScale) private var scale
    static func edges(_ sizes:[CGFloat],scale:CGFloat)->[CGFloat] {
        let visible=sizes.filter{$0>0}
        var end:CGFloat=0
        return zip(visible,visible.dropFirst()).compactMap {before,after in
            end+=before
            guard min(before,after)*scale>=3 else {return nil}
            return (end*scale).rounded()/scale
        }
    }
    var body:some View {
        GeometryReader {box in
            Path {path in
                for edge in Self.edges(sizes,scale:scale) {
                    path.addRect(axis == .horizontal
                        ? CGRect(x:edge,y:0,width:1/scale,height:box.size.height)
                        : CGRect(x:0,y:edge,width:box.size.width,height:1/scale))
                }
            }.fill(Color(white:0.065),style:FillStyle(antialiased:false))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

// A proportional strip may only describe a complete breakdown. An unknown
// component is not an empty segment, even when the overall total is known.
struct UsageCompositionStrip:View {
    let totals:RankTotals
    let net:Bool
    var height:CGFloat = 5
    static func segments(_ totals:RankTotals,net:Bool)->[PreviewPart] {
        let amount=net ? totals.netAmount:totals.raw
        let parts=PreviewPart.included(net:net)
        guard amount.value>0,amount.known==totals.count,
              parts.allSatisfy({$0.value(totals).known==totals.count}),
              parts.reduce(0,{$0+$1.value(totals).value}) == amount.value else {return []}
        return parts
    }
    // A measured denominator can contain records with no component split.
    // Keep the uncovered portion neutral. Never normalize a subtotal to 100%.
    static func measured(_ totals:RankTotals,net:Bool)->[PreviewPart] {
        let amount=net ? totals.netAmount:totals.raw
        guard amount.value>0,amount.known==totals.count else {return []}
        let parts=PreviewPart.included(net:net).filter{$0.value(totals).value>0}
        return parts.reduce(0,{$0+$1.value(totals).value})<=amount.value ? parts:[]
    }
    var body:some View {
        let parts=Self.measured(totals,net:net)
        let amount=net ? totals.netAmount.value:totals.raw.value
        GeometryReader { geometry in
            let perToken=geometry.size.width/CGFloat(max(amount,1))
            ZStack(alignment:.leading) {
                Color.secondary.opacity(0.23)
                HStack(spacing:0) {
                    ForEach(parts) {part in
                        part.color.frame(width:perToken*CGFloat(part.value(totals).value))
                    }
                }.overlay {
                    CompositionDividers(sizes:parts.map{perToken*CGFloat($0.value(totals).value)},axis:.horizontal)
                }
            }.clipShape(Capsule())
        }.frame(height:height).allowsHitTesting(false).accessibilityHidden(true)
    }
}

private let linkColorSpace=NSColorSpace(cgColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)!

extension PreviewUI {
    var chartTint:Color {tone == 0 ? .adaptive(0x187bf1,0x54a5ff):tint}
    // Small actions share one contrast floor, including on the tinted menu.
    // Keep the selected accent when legible. Never recolor data to fix text.
    var linkTint:Color {
        guard tone != 0 else {return .adaptive(0x065fc3,0x77b7ff)}
        let accent=NSColor(tint)
        return Color(nsColor:NSColor(name:nil) { appearance in
            let dark=appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            var rgb:NSColor?
            appearance.performAsCurrentDrawingAppearance {rgb=accent.usingColorSpace(linkColorSpace)}
            if let c=rgb {
                let light=0.2126*c.redComponent+0.7152*c.greenComponent+0.0722*c.blueComponent
                if dark ? light >= 0.37 : light <= 0.13 {return c}
            }
            return dark ? .white : NSColor(white:0.14,alpha:1)
        })
    }
    func motion(_ systemReduced:Bool)->Animation? {
        reduce || systemReduced ? nil:ToukenMotion.page
    }
}
// The system setting is read-only. Exercise our solid backgrounds in
// window probes without ever changing this Mac's accessibility preferences.
extension EnvironmentValues {
    #if CANDIDATE_TEST
    @Entry var previewForceSolid = false
    #endif
    var previewSolid: Bool {
        #if CANDIDATE_TEST
        if previewForceSolid { return true }
        #endif
        return accessibilityReduceTransparency
    }
}

struct PreviewWash:View {
    @Environment(\.previewSolid) private var solid
    var body:some View {
        if solid { Color.previewPaper }
        else {
            LinearGradient(colors:[.previewSide,.adaptive(0xd8e8f3,0x223342),.adaptive(0xe5e4f6,0x323043)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }
    }
}
enum PreviewContour {
    static let side=RoundedRectangle(cornerRadius:ToukenLayout.sidebarRadius,style:.continuous)
    static let row=RoundedRectangle(cornerRadius:ToukenLayout.rowRadius,style:.continuous)
    static let inset:CGFloat=6
    static let width:CGFloat=228
    static func shape(pill:Bool)->RoundedRectangle {pill ? RoundedRectangle(cornerRadius:100,style:.continuous):row}
}
struct PreviewSelection:View {
    var pill=false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.previewSolid) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    var body:some View {
        let dark=scheme == .dark
        let strong=solid || contrast == .increased
        let shape=PreviewContour.shape(pill:pill)
        shape.fill(strong ? Color.adaptive(0xffffff,0x4b505b):.white.opacity(dark ? 0.14:0.77))
            .overlay {shape.strokeBorder(strong ? Color.previewDetail:.primary.opacity(0.09),lineWidth:strong ? 1:0.5)}
            .allowsHitTesting(false)
    }
}
// Keep the system material in normal windows. The same opaque branch is
// exercised by the isolated reduced-transparency window test.
private struct PreviewMaterial:ViewModifier {
    var sidebar:Bool
    var interactive:Bool
    @Environment(\.previewSolid) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content:Content)->some View {
        if sidebar {
            if solid {content.background(Color.previewSide,in:PreviewContour.side)}
            else {content.glassEffect(.regular,in:PreviewContour.side)}
        } else if solid || contrast == .increased {
            content.background(Color.adaptive(0xe6ebf2,0x343840),in:Capsule())
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(Color.previewDetail,lineWidth:1).allowsHitTesting(false)
                    }
                }
        } else {
            content.glassEffect(interactive ? .regular.interactive():.regular,in:Capsule())
        }
    }
}
extension View {
    func previewMaterial(sidebar:Bool=false,interactive:Bool=true)->some View {
        modifier(PreviewMaterial(sidebar:sidebar,interactive:interactive))
    }
    func previewCard()->some View { background(Color.previewCanvas) }
    func previewGlassGroup()->some View {
        buttonStyle(PreviewHover(pill:true)).foregroundStyle(Color.previewInk).previewMaterial(interactive:false)
    }
}
// Navigation uses glass. Form actions share the same geometry across sheets.
struct PreviewAction:ButtonStyle {
    var primary=false
    var destructive=false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration)->some View {
        let shape=RoundedRectangle(cornerRadius:9,style:.continuous)
        let danger=destructive || configuration.role == .destructive
        let prominent=primary && !danger
        let foreground:Color=prominent ? .white:danger ? .adaptive(0xb22820,0xff8980):.previewInk
        let background:Color=prominent ? .adaptive(0x1264cd,0x1665cd):.primary.opacity(0.065)
        return configuration.label.font(ToukenType.action).foregroundStyle(foreground)
            .padding(.horizontal,14).frame(minWidth:72,minHeight:32)
            .background(background,in:shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(prominent ? 0:0.11),lineWidth:0.75))
            .overlay(shape.fill(.primary.opacity(configuration.isPressed ? 0.12:0)))
            .contentShape(shape).opacity(enabled ? 1:0.46)
    }
}
struct PreviewAppearanceButton:View {
    let ui:PreviewUI
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        let dark=(ui.scheme ?? scheme) == .dark
        let name=dark ? L("切换到浅色","Switch to Light Mode"):L("切换到深色","Switch to Dark Mode")
        Button {
            withAnimation(ui.motion(reduce)) {ui.appearance=dark ? 1:2}
        } label:{
            Image(systemName:dark ? "sun.max":"moon").font(.system(size:16,weight:.medium))
                .contentTransition(reduce || ui.reduce ? .identity:.symbolEffect(.replace)).frame(width:30,height:30)
        }.buttonStyle(PreviewHover(pill:true)).accessibilityLabel(name)
         .help(name+"  ⇧⌘L\n"+L("右键恢复跟随系统","Right-click to follow the system appearance"))
         .accessibilityIdentifier("appearance.toggle")
         .contextMenu { Button(L("跟随系统","Automatic")){ui.appearance=0}.disabled(ui.appearance==0) }
         .accessibilityAction(named:L("跟随系统","Automatic")){ui.appearance=0}
    }
}

// A deliberate choice, common to the window and the menu bar. No new preference.
struct UsageBasisMenu:View {
    @Bindable var ui:PreviewUI
    let compact:Bool
    var iconOnly=false
    private var hint:String {L("同时应用于主窗口和菜单栏","Applies to the main window and menu bar")}
    var body:some View {
        let menu=Menu {
            Text(hint)
            Picker(L("用量统计","Token count"),selection:$ui.net) {
                Text(UsageBasis.title(false)).tag(false)
                Text(UsageBasis.title(true)).tag(true)
            }.pickerStyle(.inline)
            Divider()
            Text(L("两种方式均计入缓存写入","Both include cache writes"))
        } label:{
            HStack(spacing:compact ? 4:7) {
                if !compact {Image(systemName:"slider.horizontal.3").accessibilityHidden(true)}
                if !iconOnly {Text(ui.basis)}
                Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold)).accessibilityHidden(true)
            }
            .font(compact ? ToukenType.detail.weight(.medium):ToukenType.action)
            .foregroundStyle(compact ? Color.previewDetail:.previewInk).fixedSize()
            .padding(.horizontal,compact ? 6:12).frame(height:compact ? 26:36).contentShape(Capsule())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
         .help(iconOnly ? ui.basis+"\n"+UsageBasis.help:UsageBasis.help).accessibilityLabel(L("用量统计","Token count"))
         .accessibilityValue(ui.basis).accessibilityHint(UsageBasis.help)
         .accessibilityIdentifier(compact ? "menu.basis":"usage.basis")
        if compact {menu} else {menu.previewMaterial()}
    }
}
enum ToukenBrand {
    static let name = "Touken"
    // Same 32-unit silhouette as the monochrome vector. Draw in AppKit's
    // non-flipped coordinates and leave the eye transparent on either theme.
    static func drawMenuMark(midY:CGFloat) {
        let mark = NSBezierPath()
        func p(_ x:CGFloat, _ y:CGFloat) -> NSPoint {
            NSPoint(x:x/2, y:midY + 8 - y/2)
        }
        mark.windingRule = .evenOdd
        mark.move(to:p(3,29))
        mark.line(to:p(3,13))
        mark.curve(to:p(14,3),controlPoint1:p(3,6.3),controlPoint2:p(7.4,3))
        mark.line(to:p(16.3,3))
        mark.curve(to:p(16.1,16.5),controlPoint1:p(15,7),controlPoint2:p(15,12))
        mark.line(to:p(21.8,29))
        mark.close()
        mark.appendOval(in:NSRect(origin:p(7,15.65),size:NSSize(width:3.15,height:3.15)))
        mark.move(to:p(18.8,3))
        mark.curve(to:p(31,15.1),controlPoint1:p(27,3),controlPoint2:p(31,7.2))
        mark.curve(to:p(30,20),controlPoint1:p(31,16.77),controlPoint2:p(30.67,18.4))
        mark.curve(to:p(23.3,15.5),controlPoint1:p(28.47,17),controlPoint2:p(26.23,15.5))
        mark.line(to:p(18.7,15.5))
        mark.curve(to:p(18.8,3),controlPoint1:p(17.63,11.57),controlPoint2:p(17.67,7.4))
        mark.close()
        NSColor.black.setFill()
        mark.fill()
    }
    static let icon: NSImage = {
        if let url=Bundle.main.url(forResource:name,withExtension:"icns"),
           let image=NSImage(contentsOf:url) { return image }
        // Command-line fixtures have no .app resources.
        let mark=NSImage(size:NSSize(width:16,height:16),flipped:false) { rect in
            drawMenuMark(midY:rect.midY)
            return true
        }
        mark.isTemplate=true
        return mark
    }()
}

struct Mark:View {
    var size:CGFloat=33
    var body:some View {
        Image(nsImage:ToukenBrand.icon).resizable().interpolation(.high)
            .frame(width:size,height:size).accessibilityHidden(true)
    }
}
enum ToolSize:CGFloat {
    case compact=16, row=18, featured=20, title=24
}

struct ToolMark:View {
    let client:Int
    var size:CGFloat = ToolSize.row.rawValue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    private struct Artwork {
        let light:NSImage?
        let dark:NSImage?
        let mode:Image.TemplateRenderingMode
        let scale:CGFloat
        init(_ name:String, darkName:String?=nil, format:String="svg", mode:Image.TemplateRenderingMode = .original, scale:CGFloat=1) {
            func load(_ file:String)->NSImage? {
                Bundle.main.url(forResource:file,withExtension:format,subdirectory:"marks")
                    .flatMap {NSImage(contentsOf:$0)}
            }
            light=load(name)
            dark=darkName.map(load) ?? light
            self.mode=mode
            self.scale=scale
        }
    }
    // Tool identity is independent of local installation and reader permissions.
    // Compensate for the transparent margins in the original vector canvases.
    private static let artwork:[Provider:Artwork]=[
        .codex:Artwork("codex",mode:.template,scale:1.22),
        .claude:Artwork("claude",scale:0.98),
        .grokBuild:Artwork("grok",mode:.template),
        .gemini:Artwork("gemini"),
        .antigravity:Artwork("antigravity",format:"png",scale:1.24),
        .opencode:Artwork("opencode-light",darkName:"opencode-dark"),
        .copilot:Artwork("copilot",mode:.template,scale:0.98),
        .cline:Artwork("cline",mode:.template,scale:0.90),
        .kilo:Artwork("kilo-light",darkName:"kilo-dark")
    ]

    static func provider(_ index:Int)->Provider? {
        if index==ToolDiscovery.geminiID {return .gemini}
        guard Provider.quickConnections.indices.contains(index) else {return nil}
        return Provider.quickConnections[index]
    }

    static func bundled(_ tool:Provider,dark:Bool)->NSImage? {
        dark ? artwork[tool]?.dark : artwork[tool]?.light
    }

    var body:some View {
        Group {
            if let tool=Self.provider(client),let mark=Self.artwork[tool],
               let image=Self.bundled(tool,dark:scheme == .dark) {
                // OpenCode's 4:5 artwork uses a four-pixel grid at its minimum size.
                let pixels=max(4,(size*displayScale/5).rounded(.down))
                let side=tool == .opencode ? pixels*5/displayScale : size
                Image(nsImage:image).renderingMode(mark.mode).resizable().interpolation(.high)
                    .scaledToFit().frame(width:side,height:side).scaleEffect(mark.scale)
                    .foregroundStyle(scheme == .dark ? Color.white : Color.black)
            } else {
                Image(systemName:"app").font(.system(size:size*0.84,weight:.medium))
            }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}
struct PreviewHover:ButtonStyle {
    var active=false
    var tint:Color = .primary
    var pill=false
    var readableWhenDisabled=false
    func makeBody(configuration:Configuration)->some View {
        HoverBody(label:configuration.label,pressed:configuration.isPressed,active:active,pill:pill,readableWhenDisabled:readableWhenDisabled)
    }
    private struct HoverBody:View {
        let label:ButtonStyleConfiguration.Label
        let pressed:Bool,active:Bool,pill:Bool,readableWhenDisabled:Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.toukenReduceMotion) private var localReduced
        @State private var over=false
        var body:some View {
            label.foregroundStyle(Color.previewInk).contentShape(Rectangle())
                .background {
                    if active { PreviewSelection(pill:pill) }
                    PreviewContour.shape(pill:pill).fill(.primary.opacity(!enabled ? 0:pressed ? 0.11:over ? 0.06:0))
                        .animation(reduced || localReduced ? nil:ToukenMotion.hover,value:over)
                }
                .opacity(enabled || readableWhenDisabled ? 1:0.42)
                .onHover {over=$0}
        }
    }
}

extension View {
    @MainActor @ViewBuilder func copyAmount(_ amount:Int?,lower:Bool=false) -> some View {
        if let amount {
            let value = (lower ? "≥":"") + String(amount)
            self.contextMenu {Button(L("复制 ","Copy ")+value) {copyValue(value)}}
                .accessibilityAction(named:L("复制用量","Copy Usage")){copyValue(value)}
        } else {self}
    }
}
