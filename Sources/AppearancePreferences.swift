import SwiftUI

struct AppearancePreferences:View {
    @Bindable var ui:PreviewUI
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var editingHue=false

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:16) {
                ForEach(0...2,id:\.self) { index in
                    let title=[L("跟随系统","Automatic"),L("浅色","Light"),L("深色","Dark")][index]
                    let active=ui.appearance==index
                    Button {ui.appearance=index} label:{
                        VStack(spacing:10) {
                            AppearanceThumbnail(mode:index,ui:ui)
                                .frame(height:84)
                                .clipShape(RoundedRectangle(cornerRadius:12))
                                .overlay {RoundedRectangle(cornerRadius:12).strokeBorder(.primary.opacity(0.13))}
                                .overlay {
                                    if active {RoundedRectangle(cornerRadius:15).inset(by:-3)
                                        .strokeBorder(Color.previewInk,lineWidth:2)}
                                }
                                .accessibilityHidden(true)
                            Text(title).font(ToukenType.body.weight(active ? .semibold:.regular))
                                .foregroundStyle(active ? Color.previewInk:Color.previewDetail)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(title)
                        .accessibilityIdentifier("appearance.mode.\(index)")
                        .accessibilityAddTraits(active ? .isSelected:[])
                }
            }.padding(.horizontal,3).padding(.top,4)

            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text(L("主题色","Accent color")).font(ToukenType.body.weight(.semibold))
                    if ui.accentChoice.custom {
                        Circle().fill(ui.accentChoice.color).frame(width:14,height:14)
                    }
                    Text(ui.accentChoice.name).foregroundStyle(Color.previewDetail)
                    Spacer()
                }
                HStack(spacing:8) {
                    ForEach(AccentChoice.palette,id:\.self) { item in swatch(item) }
                    Spacer(minLength:4)
                    Button { ui.accentChoice = .system } label:{
                        HStack(spacing:5) {
                            if ui.accentChoice == .system {Image(systemName:"checkmark").font(.caption.bold())}
                            Text(L("系统强调色","System"))
                        }.fixedSize().frame(width:102,height:30)
                    }.buttonStyle(PreviewHover(active:ui.accentChoice == .system,pill:true))
                        .background(.primary.opacity(0.05),in:Capsule())
                        .help(L("使用 macOS 的强调色，随系统设置变化","Use the accent color from macOS settings"))
                        .accessibilityAddTraits(ui.accentChoice == .system ? .isSelected:[])
                        .accessibilityIdentifier("accent.system")
                    Button {editingHue=true} label:{
                        Text(L("自定义…","Custom…")).fixedSize().frame(width:78,height:30)
                    }.buttonStyle(PreviewHover(active:ui.accentChoice.custom,pill:true))
                        .background(.primary.opacity(0.05),in:Capsule())
                        .accessibilityIdentifier("accent.custom")
                        .accessibilityAddTraits(ui.accentChoice.custom ? .isSelected:[])
                        .popover(isPresented:$editingHue) {
                            AccentEditor(ui:ui,isPresented:$editingHue)
                        }
                }
            }.preferencesGroup()

            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(L("剩余额度样式","Quota display")).font(ToukenType.body.weight(.semibold))
                    Spacer()
                    HStack(spacing:4) {
                        quotaStyle(true)
                        quotaStyle(false)
                    }.padding(3).background(.primary.opacity(0.06),in:Capsule())
                }
                Divider()
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(L("减少动态效果","Reduce motion")).font(ToukenType.body.weight(.semibold))
                        Text(reduce ? L("macOS 已开启此选项，应用会跟随系统。","Enabled in macOS. Touken follows this setting.") : L("减少页面切换和图表更新时的动画。","Use less animation when switching views or updating charts."))
                            .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                    Spacer()
                    Toggle(L("减少动态效果","Reduce motion"),isOn:Binding(get:{reduce || ui.reduce},set:{ui.reduce=$0}))
                        .disabled(reduce).labelsHidden().toggleStyle(.switch)
                }
            }.preferencesGroup()
        }
    }

    private func quotaStyle(_ ring:Bool)->some View {
        let selected=ui.quotaRings==ring
        let title=ring ? L("圆环","Rings"):L("进度条","Bars")
        return Button {
            withAnimation(ui.motion(reduce)){ui.quotaRings=ring}
        } label:{
            HStack(spacing:7) {
                if ring {
                    Circle().stroke(.secondary.opacity(0.3),lineWidth:3)
                        .overlay {Circle().trim(from:0,to:0.68).stroke(ui.chartTint,style:StrokeStyle(lineWidth:3,lineCap:.round)).rotationEffect(.degrees(-90))}
                        .frame(width:14,height:14)
                } else {
                    Capsule().fill(.secondary.opacity(0.3)).frame(width:24,height:6)
                        .overlay(alignment:.leading){Capsule().fill(ui.chartTint).frame(width:16,height:6)}
                }
                Text(title)
            }.padding(.horizontal,13).frame(height:30)
        }.buttonStyle(PreviewHover(active:selected,pill:true))
         .accessibilityAddTraits(selected ? .isSelected:[])
         .accessibilityLabel(title).accessibilityIdentifier(ring ? "quota.rings":"quota.bars")
    }
    private func swatch(_ item:AccentChoice)->some View {
        let selected=ui.accentChoice==item
        return Button { ui.accentChoice=item } label:{
            Circle().fill(item.color).frame(width:24,height:24)
                .overlay {Circle().strokeBorder(.primary.opacity(0.19))}
                .overlay {
                    if selected {
                        Image(systemName:"checkmark").font(.system(size:12,weight:.heavy))
                            .foregroundStyle([AccentChoice.white,.hue(62),.hue(167)].contains(item) ? Color.black:.white)
                    }
                }
                .padding(4)
                .overlay {if selected {Circle().strokeBorder(Color.previewInk,lineWidth:1.5)}}
                .contentShape(Circle())
        }.buttonStyle(.plain)
         .accessibilityLabel(item.name).help(item.name)
         .accessibilityAddTraits(selected ? .isSelected:[])
         .accessibilityIdentifier("accent."+item.name)
    }

}

private struct AccentEditor:View {
    let ui:PreviewUI
    @Binding var isPresented:Bool
    @State private var draftHue:Double
    init(ui:PreviewUI,isPresented:Binding<Bool>) {
        self.ui=ui
        self._isPresented=isPresented
        self._draftHue=State(initialValue:ui.hue)
    }
    private var degree:Int {Int(draftHue.rounded())}
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(L("自定义主题色","Custom Accent Color")).font(.headline)
                Spacer()
                Circle().fill(AccentChoice.hue(degree).color).frame(width:18,height:18)
                Text("\(degree)°").monospacedDigit()
            }
            ZStack {
                Capsule().fill(LinearGradient(colors:(0...36).map{Color(hue:Double($0)/36,saturation:0.65,brightness:0.85)},startPoint:.leading,endPoint:.trailing)).frame(height:10)
                Slider(value:$draftHue,in:0...359)
                    .tint(.clear).accessibilityLabel(L("色相","Hue")).accessibilityValue("\(degree)°")
            }
            HStack {
                Spacer()
                Button(L("取消","Cancel")){isPresented=false}.keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
                Button(L("使用此颜色","Use Color")){ui.accentChoice = .hue(degree);isPresented=false}
                    .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }.padding(18).frame(width:285)
    }
}

// Draw the actual dashboard silhouette so the preview conveys how the
// sidebar, data and selected accent respond to the two appearances.
private struct AppearanceThumbnail:View {
    let mode:Int
    let ui:PreviewUI
    var body:some View {
        ZStack {
            scene.environment(\.colorScheme,mode == 2 ? .dark:.light)
            if mode == 0 {
                scene.environment(\.colorScheme,.dark)
                    .mask {GeometryReader {g in Rectangle().offset(x:g.size.width/2)}}
            }
        }
    }
    private var scene:some View {
        HStack(spacing:10) {
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:3) {
                    ForEach(0..<3,id:\.self) {_ in Circle().fill(Color.previewDetail.opacity(0.52)).frame(width:4,height:4)}
                }.padding(.leading,3)
                Capsule().fill(ui.chartTint.opacity(0.28)).frame(height:9)
                ForEach([0.82,0.68,0.84],id:\.self) { f in
                    Capsule().fill(Color.previewDetail.opacity(0.4)).frame(width:29*f,height:3).padding(.leading,4)
                }
                Spacer(minLength:0)
            }.padding(6).frame(width:48).background(Color.previewSide,in:RoundedRectangle(cornerRadius:7))
            VStack(spacing:8) {
                HStack {
                    Capsule().fill(Color.previewInk).frame(width:29,height:5)
                    Spacer()
                    Capsule().fill(Color.previewDetail.opacity(0.20)).frame(width:20,height:7)
                }
                HStack(alignment:.bottom,spacing:5) {
                    ForEach([14,25,20,32,18,27,12],id:\.self) { h in
                        RoundedRectangle(cornerRadius:2).fill(ui.chartTint.opacity(h==32 ? 1:0.68)).frame(height:CGFloat(h))
                    }
                }
                Capsule().fill(Color.previewDetail.opacity(0.18)).frame(height:3)
            }.padding(.trailing,8)
        }.padding(6).background(Color.previewCanvas)
    }
}
