import AppKit
import SwiftUI

extension Model {
    // A stale reading hides the rail, not the user's preference. Keep an
    // active switch operable even if quota visibility has been paused.
    var canToggleFloatingQuota:Bool {ui.floatingQuota || (connected && quota)}
    func toggleFloatingQuota() {
        guard canToggleFloatingQuota else {return}
        ui.floatingQuota.toggle()
    }
}

struct FloatingQuotaButton:View {
    let model:Model
    let showsTitle:Bool
    private var on:Bool {model.ui.floatingQuota}
    private var actionName:String {
        on ? L("关闭悬浮额度栏","Hide Floating Quota Bar"):L("显示悬浮额度栏","Show Floating Quota Bar")
    }
    private var hint:String {
        if !model.canToggleFloatingQuota {
            return model.connected ? L("请先开启「显示剩余额度」","Turn on Show remaining quota first")
                : L("请先连接工具","Connect a tool first")
        }
        let shortcut=actionName+"  ⇧⌘E"
        let status=MacMenuPreferences.shared.floatingStatus
        return on && status != .showing ? shortcut+" · "+status.label:shortcut
    }
    var body:some View {
        Button {model.toggleFloatingQuota()} label:{
            HStack(spacing:5) {
                Image(systemName:on ? "rectangle.on.rectangle.fill":"rectangle.on.rectangle")
                if showsTitle {Text(L("悬浮","Float")).font(ToukenType.detail.weight(.medium))}
            }
            .padding(.horizontal,showsTitle ? 9:0)
            .frame(minWidth:30,minHeight:showsTitle ? 26:30)
            .foregroundStyle(on ? model.ui.chartTint:Color.primary)
            .background {
                if on {PreviewSelection(pill:true)}
                else if showsTitle {Capsule().fill(Color.secondary.opacity(0.10))}
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PreviewHover(pill:true))
        .disabled(!model.canToggleFloatingQuota)
        .help(hint).accessibilityLabel(actionName)
        .accessibilityAddTraits(on ? .isSelected:[])
        .menuActionIdentifier(showsTitle ? "sidebar.floatingQuota":"menu.floatingQuota")
    }
}

// Screen coordinates are in points, including negative coordinates on an
// external display. Store the edge and relative position, not a display ID.
struct QuotaPlacement:Codable,Equatable {
    enum Edge:String,Codable {case left,right,top,bottom}
    static let key="floatingQuotaPosition"
    var edge:Edge = .right
    var offset:CGFloat = 0.5
    var anchor:CGPoint?
    var horizontal:Bool {edge == .top || edge == .bottom}
    static func load(_ prefs:UserDefaults?)->Self {
        guard let data=prefs?.data(forKey:key),data.count<1024,
              let value=try? JSONDecoder().decode(Self.self,from:data),(0...1).contains(value.offset) else {return Self()}
        return value
    }
    static func screen(_ point:CGPoint?,in screens:[CGRect])->CGRect? {
        let available=screens.filter{!$0.isInfinite && !$0.isEmpty}
        guard let point else {return available.first}
        func distance(_ rect:CGRect)->CGFloat {
            hypot(max(rect.minX-point.x,point.x-rect.maxX,0),max(rect.minY-point.y,point.y-rect.maxY,0))
        }
        return available.min{distance($0)<distance($1)}
    }
    static func snap(_ point:CGPoint,in frame:CGRect)->Self {
        let distances:[(Edge,CGFloat)]=[(.left,point.x-frame.minX),(.right,frame.maxX-point.x),
                                       (.bottom,point.y-frame.minY),(.top,frame.maxY-point.y)]
        var result=Self(edge:distances.min{$0.1<$1.1}!.0,anchor:point)
        let progress=result.horizontal ? (point.x-frame.minX)/frame.width:(point.y-frame.minY)/frame.height
        result.offset=min(1,max(0,progress))
        return result
    }
    func frame(in screen:CGRect,count:Int)->CGRect {
        let available=screen.insetBy(dx:8,dy:8)
        let length=min(CGFloat(max(1,count))*64+66,horizontal ? available.width:available.height)
        let size=horizontal ? CGSize(width:length,height:74):CGSize(width:74,height:length)
        let x=min(max(available.minX,screen.minX+offset*screen.width-size.width/2),available.maxX-size.width)
        let y=min(max(available.minY,screen.minY+offset*screen.height-size.height/2),available.maxY-size.height)
        return CGRect(origin:CGPoint(x:horizontal ? x:(edge == .left ? available.minX:available.maxX-size.width),
                                     y:horizontal ? (edge == .bottom ? available.minY:available.maxY-size.height):y),
                      size:size).integral
    }
    func detail(size:CGSize,index:Int,rail:CGRect,in screen:CGRect)->CGRect {
        let center=31+CGFloat(index)*64+32
        let point=CGPoint(x:horizontal ? rail.minX+center-size.width/2:(edge == .left ? rail.maxX+6:rail.minX-size.width-6),
                          y:horizontal ? (edge == .bottom ? rail.maxY+6:rail.minY-size.height-6):rail.maxY-center-size.height/2)
        return WindowPlacement.fit(CGRect(origin:point,size:size),in:[screen.insetBy(dx:4,dy:4)],minimum:.zero).integral
    }
}

private final class QuotaPanel:NSPanel {
    override var canBecomeKey:Bool {false}
    override var canBecomeMain:Bool {false}
    init(detail:Bool) {
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        title=detail ? L("额度详情","Quota Details"):L("悬浮额度栏","Floating Quota Bar")
        identifier=NSUserInterfaceItemIdentifier(detail ? "preview.quota.detail":"preview.quota.strip")
        isReleasedWhenClosed=false
        isRestorable=false
        isOpaque=false
        backgroundColor = .clear
        hasShadow=true
        level = .floating
        hidesOnDeactivate=false
        collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        isExcludedFromWindowsMenu=true
        animationBehavior = .none
        acceptsMouseMovedEvents = !detail
        ignoresMouseEvents=detail
    }
}
private final class QuotaHost<Content:View>:NSHostingView<Content> {
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
}

private struct StripHandle:NSViewRepresentable {
    let moved:(CGPoint)->Void
    let begin:()->Void
    final class Grip:NSView {
        var moved:(CGPoint)->Void={_ in}
        var begin:()->Void={}
        private var grab:CGPoint?
        private var didDrag=false
        override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
        override func resetCursorRects(){addCursorRect(bounds,cursor:.openHand)}
        override func mouseDown(with event:NSEvent) {
            grab=event.locationInWindow
            didDrag=false
        }
        override func mouseDragged(with event:NSEvent) {
            guard let grab,let window else {return}
            if !didDrag {
                guard hypot(event.locationInWindow.x-grab.x,event.locationInWindow.y-grab.y)>3 else {return}
                didDrag=true
                begin()
            }
            let p=window.convertPoint(toScreen:event.locationInWindow)
            window.setFrameOrigin(CGPoint(x:p.x-grab.x,y:p.y-grab.y))
        }
        override func mouseUp(with event:NSEvent) {
            guard grab != nil,let window else {return}
            grab=nil
            if didDrag {moved(window.convertPoint(toScreen:event.locationInWindow))}
        }
    }
    func makeNSView(context:Context)->Grip {Grip()}
    func updateNSView(_ view:Grip,context:Context){view.moved=moved;view.begin=begin}
}

private extension View {
    @ViewBuilder func stripBackground(_ solid:Bool,radius:CGFloat)->some View {
        let shape=RoundedRectangle(cornerRadius:radius,style:.continuous)
        if solid {background(Color.previewPaper,in:shape).overlay(shape.stroke(.primary.opacity(0.16)))}
        else {glassEffect(.regular,in:shape)}
    }
}

private struct QuotaStrip:View {
    let items:[FloatingReadings.Item],ui:PreviewUI,horizontal:Bool
    let open:(Int?)->Void,close:()->Void,hover:(Int,Bool)->Void
    let begin:()->Void,moved:(CGPoint)->Void
    @Environment(\.previewSolid) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var stack:AnyLayout {
        horizontal ? AnyLayout(HStackLayout(spacing:0)):AnyLayout(VStackLayout(spacing:0))
    }
    var body:some View {
        GeometryReader {geo in
            let slot=min(64,((horizontal ? geo.size.width:geo.size.height)-66)/CGFloat(max(items.count,1)))
            stack {
                Image(systemName:"line.3.horizontal").font(.system(size:13,weight:.semibold))
                    .rotationEffect(.degrees(horizontal ? 90:0)).foregroundStyle(Color.previewDetail)
                    .frame(width:horizontal ? 26:60,height:horizontal ? 60:26)
                    .overlay(StripHandle(moved:moved,begin:begin))
                    .help(L("拖至屏幕边缘停靠","Drag to a screen edge to dock")).accessibilityLabel(L("拖至屏幕边缘停靠","Drag to a screen edge to dock"))
                ForEach(items) {item in
                    Button {open(item.id)} label:{
                        indicator(item)
                            .frame(width:horizontal ? slot:62,height:horizontal ? 62:slot)
                            .contentShape(Rectangle())
                    }
                    .onHover {hover(item.id,$0)}
                    .accessibilityIdentifier("floating.tool.\(item.id)")
                    .accessibilityLabel(item.title+L("，",", ")+item.details.joined(separator:L("，",", ")))
                    .accessibilityHint(L("打开工具与账户","Open Tools & Accounts"))
                }
                Button(action:close) {
                    Image(systemName:"xmark").font(.system(size:11,weight:.bold))
                        .frame(width:30,height:30)
                }.buttonStyle(PreviewHover(pill:true)).help(L("关闭悬浮额度栏","Hide Floating Quota Bar"))
                    .accessibilityLabel(L("关闭悬浮额度栏","Hide Floating Quota Bar")).accessibilityIdentifier("floating.close")
            }.buttonStyle(PreviewHover())
                .frame(width:geo.size.width,height:geo.size.height)
                .stripBackground(solid,radius:23)
        }
    }
    private func indicator(_ item:FloatingReadings.Item)->some View {
        let threshold=item.macThreshold
        let low=item.fraction.map{QuotaEntry.isLow($0,threshold:threshold)} ?? false
        let empty=item.fraction==0
        let color=low ? QuotaEntry.lowInk:ui.chartTint
        return VStack(spacing:3) {
            ZStack {
                if let fraction=item.fraction {
                    if ui.quotaRings {
                        Circle().stroke(.primary.opacity(0.12),lineWidth:3)
                        Circle().trim(from:0,to:fraction).stroke(color,style:StrokeStyle(lineWidth:3,lineCap:.round))
                            .rotationEffect(.degrees(-90)).animation(ui.motion(reduce),value:fraction)
                    }
                }
                ToolMark(client:item.id,size:ToolSize.featured.rawValue)
            }.frame(width:32,height:32)
                .quotaWarning(low:low,empty:empty,x:7,y:-4)
            if !ui.quotaRings,let fraction=item.fraction {
                Capsule().fill(.primary.opacity(0.12)).frame(width:40,height:3)
                    .overlay(alignment:.leading){Capsule().fill(color).frame(width:40*fraction)}
            }
            Text(item.value).lineLimit(1).minimumScaleFactor(0.82)
                .font(ToukenType.detail.weight(.semibold)).monospacedDigit()
                .foregroundStyle(low ? QuotaEntry.lowInk:Color.primary).frame(maxWidth:58)
        }
    }
}

private struct QuotaBubble:View {
    let item:FloatingReadings.Item
    @Environment(\.previewSolid) private var solid
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                ToolMark(client:item.id,size:ToolSize.row.rawValue)
                Text(item.title).fontWeight(.semibold)
                Spacer()
                if let observed=item.observed {
                    let time=menuTime(observed,date:!calendar.isDateInToday(observed))
                    Text(L("在线 · "+time+" 更新","Online · "+time)).font(ToukenType.detail).monospacedDigit().foregroundStyle(Color.previewDetail)
                }
            }
            if ProviderAccess.Service(client:item.id) != nil {
                Text(L("单独授权，未核实是否与本机用量为同一账户。","Connected separately. Your local activity may be tied to another account."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            ForEach(item.details.indices,id:\.self) {i in
                Text(item.details[i]).font(ToukenType.detail).monospacedDigit().fixedSize(horizontal:false,vertical:true)
            }
        }.padding(14).frame(width:308,alignment:.leading).stripBackground(solid,radius:17)
    }
}

enum FloatingQuotaStatus {
    case paused, waiting, showing
    @MainActor static func enabled(_ model:Model)->Bool {
        model.ui.floatingQuota && model.quota && model.connected && !model.clearing &&
            !model.readingBlocked && !model.accounts.requestsPaused && model.rules.allSuspended==nil
    }
    var label:String {
        switch self {
        case .paused:return L("已暂停","Paused")
        case .waiting:return L("已开启，等待读数","On · Waiting for a reading")
        case .showing:return L("正在显示","Visible")
        }
    }
}

// One owner for both panels. The existing menu timer also invalidates the
// strip, including while the dashboard and its popover are closed.
@MainActor final class FloatingQuotaController {
    private var rail:QuotaPanel?
    private var bubble:QuotaPanel?
    private weak var source:Model?
    private var data:FloatingReadings?
    private var position=QuotaPlacement()
    private var hovered:Int?
    private var dragging=false
    private var screen:CGRect?
    private let navigate:(Int?)->Void
    init(navigate:@escaping (Int?)->Void) {self.navigate=navigate}
    func status(for model:Model)->FloatingQuotaStatus {
        guard FloatingQuotaStatus.enabled(model) else {return .paused}
        return source === model && rail?.isVisible == true ? .showing:.waiting
    }
    private func clearDetail() {
        hovered=nil
        bubble?.orderOut(nil)
        bubble?.contentView=nil
        bubble=nil
    }
    func hide() {
        clearDetail()
        rail?.orderOut(nil)
        rail?.contentView=nil
        rail=nil
        data=nil;screen=nil;dragging=false
    }
    private func close() {
        source?.ui.floatingQuota=false
        hide()
    }
    private func open(_ tool:Int?) {
        guard let source,source.ui.floatingQuota,source.quota else {return}
        clearDetail()
        navigate(tool)
    }
    @discardableResult func update(_ model:Model,now:Date)->Date? {
        guard FloatingQuotaStatus.enabled(model) else {
            if rail != nil {hide()}
            return nil
        }
        let readings=FloatingReadings(model:model,now:now)
        present(readings,model:model)
        return readings.deadline
    }
    func present(_ readings:FloatingReadings,model:Model) {
        guard !readings.items.isEmpty else {hide();return}
        if source !== model {
            hide()
            source=model
            position=QuotaPlacement.load(model.localPreferences)
        }
        guard let display=QuotaPlacement.screen(position.anchor,in:NSScreen.screens.map(\.visibleFrame)) else {hide();return}
        let panel=rail ?? QuotaPanel(detail:false)
        let frame=position.frame(in:display,count:readings.items.count)
        let appearance=model.ui.scheme.flatMap{NSAppearance(named:$0 == .dark ? .darkAqua:.aqua)}
        let changed=data != readings || display != screen || panel.contentView==nil ||
            panel.appearance?.name != appearance?.name
        panel.appearance=appearance
        if !dragging && panel.frame != frame {panel.setFrame(frame,display:false)}
        rail=panel;screen=display;data=readings
        if changed {
            clearDetail()
            let root=QuotaStrip(items:readings.items,ui:model.ui,horizontal:position.horizontal,
                open:{[weak self] in self?.open($0)},close:{[weak self] in self?.close()},
                hover:{[weak self] in self?.hover($0,inside:$1)},
                begin:{[weak self] in self?.clearDetail();self?.dragging=true},
                moved:{[weak self] in self?.dock(at:$0)})
            if let host=panel.contentView as? QuotaHost<QuotaStrip> {host.rootView=root}
            else {
                let host=QuotaHost(rootView:root)
                host.sizingOptions=[]
                panel.contentView=host
            }
            panel.invalidateShadow()
        }
        if !panel.isVisible {panel.orderFrontRegardless()}
    }
    private func dock(at point:CGPoint) {
        dragging=false
        guard let rail else {return}
        guard let source,let readings=data,
              let frame=QuotaPlacement.screen(point,in:NSScreen.screens.map(\.visibleFrame)) else {return}
        var next=QuotaPlacement.snap(point,in:frame)
        if next.horizontal==position.horizontal {
            let center=CGPoint(x:rail.frame.midX,y:rail.frame.midY)
            next.offset=next.horizontal ? (center.x-frame.minX)/frame.width:(center.y-frame.minY)/frame.height
            next.offset=min(1,max(0,next.offset))
        }
        position=next
        if let encoded=try? JSONEncoder().encode(position) {source.localPreferences?.set(encoded,forKey:QuotaPlacement.key)}
        screen=nil
        present(readings,model:source)
    }
    private func hover(_ id:Int,inside:Bool) {
        guard inside else {if hovered==id {clearDetail()};return}
        guard !dragging,let rail,let screen,let data,let index=data.items.firstIndex(where:{$0.id==id}) else {return}
        clearDetail()
        let item=data.items[index]
        let panel=QuotaPanel(detail:true)
        let host=QuotaHost(rootView:QuotaBubble(item:item))
        let size=host.fittingSize
        host.sizingOptions=[]
        panel.appearance=rail.appearance
        panel.setFrame(position.detail(size:size,index:index,rail:rail.frame,in:screen),display:false)
        panel.contentView=host
        hovered=id;bubble=panel
        panel.orderFrontRegardless()
    }
    #if CANDIDATE_TEST
    var window:NSPanel? {rail}
    var detail:NSPanel? {bubble}
    func inspect(_ tool:Int) {hover(tool,inside:true)}
    #endif
}
