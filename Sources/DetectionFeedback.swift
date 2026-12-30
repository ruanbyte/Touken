import SwiftUI
import AppKit

private struct DetectionMini:View {
    @ObservedObject var s:DetectionSession
    let ui:PreviewUI?
    @Environment(\.colorScheme) private var systemScheme
    private var green:Color { .adaptive(0x017466,0x63ddc9) }
    private var shape:RoundedRectangle {RoundedRectangle(cornerRadius:ToukenLayout.groupRadius,style:.continuous)}

    var body:some View {
        VStack(alignment:.leading,spacing:ToukenLayout.related) {
            HStack(spacing:ToukenLayout.tight) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:22,height:22).accessibilityHidden(true)
                Text(s.watching ? L("智能剪贴板","Smart Clipboard") : L("模型检测","Model Detection"))
                    .font(ToukenType.action)
                if s.demo {Text(L("示例","Demo")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
                Spacer(minLength:0)
                if s.watching {
                    let name=s.soundOn ? L("关闭换题提示音","Mute prompt chime"):L("开启换题提示音","Enable prompt chime")
                    Button {s.soundOn.toggle()} label:{
                        Image(systemName:s.soundOn ? "speaker.wave.2":"speaker.slash").frame(width:26,height:26)
                    }.help(name).accessibilityLabel(name)
                }
                Text("\(s.watching ? s.current+1:s.count) / 3").font(ToukenType.unit)
                Button {s.stopSmart()} label:{Image(systemName:"xmark").frame(width:26,height:26)}
                    .help(L("关闭浮窗并停止识别","Close and stop watching"))
                    .accessibilityLabel(L("关闭浮窗并停止识别","Close and stop watching"))
            }.buttonStyle(PreviewHover(pill:true))
            HStack(spacing:ToukenLayout.tight){
                ForEach(0..<3,id:\.self){i in
                    Capsule().fill(s.saved[i] != nil ? green:(s.current==i ? green.opacity(0.4):Color.secondary.opacity(0.15))).frame(height:4)
                }
            }.accessibilityHidden(true)
            if let result=s.report {
                if result.decision=="scored",let model=result.results.first?.display_name {
                    Text(L("最像 \(model)","Closest match · \(model)")).lineLimit(1).help(model).font(ToukenType.panelTitle)
                }else{
                    Text(L("没有可比较的结果","No match available")).font(ToukenType.panelTitle)
                }
                Text(L("已停止识别 · 仅供参考","Clipboard paused · Estimate only")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                Button(L("查看详细结果","View results")){s.pauseAndOpen()}.buttonStyle(PreviewAction())
            } else if s.busy {
                HStack{ProgressView().controlSize(.small);Text(L("已收齐，正在本机分析…","All replies received. Analyzing…"))}
            } else if !s.watching {
                Text(s.warning).font(ToukenType.body)
                Button(L("查看详情","Review")){s.pauseAndOpen()}.buttonStyle(PreviewAction())
            } else {
                controls
            }
        }
        .padding(.horizontal,ToukenLayout.section).padding(.vertical,ToukenLayout.group)
        .frame(width:AppLanguage.isChinese ? 316:358,height:158,alignment:.topLeading)
        .font(ToukenType.body).foregroundStyle(Color.previewInk)
        .background(Color.previewPaper,in:shape)
        .overlay(shape.strokeBorder(Color.previewDetail.opacity(0.24)).allowsHitTesting(false))
        .environment(\.colorScheme,ui?.scheme ?? systemScheme)
        .environment(\.toukenReduceMotion,ui?.reduce ?? false)
        .accessibilityIdentifier("detection.mini")
    }

    private var controls:some View {
        let ready=s.promptVersion != nil
        return VStack(alignment:.leading,spacing:ToukenLayout.related){
            HStack(spacing:ToukenLayout.related){
                Image(systemName:ready ? "checkmark.circle.fill":"exclamationmark.circle.fill")
                    .foregroundStyle(ready ? green:Color.adaptive(0x985500,0xffbd68))
                Text(ready ? L("第 \(s.current+1) 题已复制","Prompt \(s.current+1) copied"):s.hint)
                    .font(ToukenType.panelTitle).lineLimit(1).minimumScaleFactor(0.8)
                if ready {
                    Spacer()
                    Text(L("⌘V 粘贴","⌘V to paste")).font(ToukenType.action).foregroundStyle(green)
                }
            }.frame(height:24).accessibilityElement(children:.combine)
            Text(ready ? L("\(s.language) · 复制完整回答","\(s.language) · Copy the full reply") :
                    L("请复制完整回答，或重新复制第 \(s.current+1) 题。","Copy the full reply or copy prompt \(s.current+1) again."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            HStack(spacing:ToukenLayout.tight){
                Button {s.recopy()} label:{
                    Text(L("再复制题目","Copy again")).padding(.horizontal,6).frame(height:28)
                }
                if s.canUndo {
                    Button {s.undoLast();s.openPage()} label:{
                        Text(L("撤销上题","Undo reply")).padding(.horizontal,6).frame(height:28)
                    }
                }
                Spacer(minLength:0)
                Button {s.pauseAndOpen()} label:{
                    Text(L("暂停并展开","Pause and open")).padding(.horizontal,6).frame(height:28)
                }
            }.font(ToukenType.action).buttonStyle(PreviewHover())
        }
    }
}

private struct DetectionReadyCard:View {
    let previous:Int?
    let question:Int
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:ToukenLayout.groupRadius,style:.continuous)
        return VStack(spacing:ToukenLayout.related){
            HStack(spacing:6){
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.mint)
                Text(previous.map{L("已收到第 \($0) 题回答","Reply \($0) received")} ?? L("剪贴板已更新","Clipboard updated"))
                    .font(ToukenType.action).foregroundStyle(.white.opacity(0.9))
            }
            Text(L("第 \(question) 题已复制","Prompt \(question) copied")).font(ToukenType.page)
            HStack(spacing:ToukenLayout.related){
                Text("⌘ V").font(.system(size:14,weight:.semibold,design:.rounded))
                    .padding(.horizontal,8).padding(.vertical,3)
                    .background(.mint.opacity(0.14),in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).stroke(.mint.opacity(0.45)))
                Text(L("粘贴题目","Paste prompt")).font(ToukenType.action)
            }.foregroundStyle(.mint)
        }
        .foregroundStyle(.white)
        .frame(width:248,height:130)
        .background(Color(red:0.07,green:0.17,blue:0.17),in:shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.2)))
        .accessibilityElement(children:.combine)
        .accessibilityIdentifier("detection.promptReady")
    }
}

private final class DetectionMiniPanel:NSPanel {
    weak var session:DetectionSession?
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
    override func cancelOperation(_ sender:Any?) {session?.pauseAndOpen()}
}

@MainActor final class DetectionFeedback {
    private let test:Bool
    private weak var ui:PreviewUI?
    private lazy var chime=Bundle.main.resourceURL.flatMap{
        NSSound(contentsOf:$0.appendingPathComponent("DetectionAssets/Ready.wav"),byReference:false)
    }
    private var timeout:Timer?
    private var panel:NSPanel?
    private var mini:DetectionMiniPanel?
    private var screenObserver:NSObjectProtocol?
    private var hideObserver:NSObjectProtocol?
    var visible:Bool {test || mini?.isVisible==true}

    init(ui:PreviewUI?,test:Bool) {
        self.ui=ui;self.test=test
    }
    func dismiss(){
        timeout?.invalidate();timeout=nil
        panel?.orderOut(nil);panel=nil
    }
    func close(){
        dismiss()
        mini?.orderOut(nil);mini?.contentView=nil;mini=nil
        if let screenObserver {NotificationCenter.default.removeObserver(screenObserver);self.screenObserver=nil}
        if let hideObserver {NotificationCenter.default.removeObserver(hideObserver);self.hideObserver=nil}
    }
    private func configure(_ w:NSPanel) {
        w.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        w.backgroundColor = .clear;w.isOpaque=false;w.hasShadow=true
        w.hidesOnDeactivate=false;w.isReleasedWhenClosed=false;w.animationBehavior = .none
        if test {w.alphaValue=0}
    }
    private func place(_ w:NSPanel) {
        guard let area=(NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame else{return}
        w.setFrameTopLeftPoint(NSPoint(x:area.maxX-w.frame.width-16,y:area.maxY-16))
    }
    func present(_ session:DetectionSession) {
        close()
        let view=NSHostingView(rootView:DetectionMini(s:session,ui:ui))
        let w=DetectionMiniPanel(contentRect:NSRect(origin:.zero,size:view.fittingSize),
                                 styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        configure(w)
        w.title=L("模型检测进度","Model detection progress")
        w.level = .floating;w.isFloatingPanel=true;w.isMovableByWindowBackground=true
        w.session=session;w.contentView=view
        mini=w
        place(w)
        w.orderFrontRegardless()
        screenObserver=NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let w=self?.mini,!NSScreen.screens.contains(where:{$0.visibleFrame.contains(w.frame)}) {self?.place(w)}
            }
        }
        hideObserver=NotificationCenter.default.addObserver(forName:NSApplication.willHideNotification,object:nil,queue:.main) { [weak session] _ in
            MainActor.assumeIsolated {session?.stopSmart()}
        }
    }
    func show(previous:Int?,question:Int,sound:Bool){
        dismiss()
        let screen=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)}
        guard let area=(screen ?? mini?.screen ?? NSScreen.main)?.visibleFrame else{return}
        let frame=NSRect(x:area.midX-124,y:area.minY+max(26,area.height*0.13),width:248,height:130).integral
        let w=NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        configure(w)
        w.contentView=NSHostingView(rootView:DetectionReadyCard(previous:previous,question:question))
        w.level = .statusBar;w.ignoresMouseEvents=true
        panel=w
        let fade = !test && ui?.reduce != true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        w.alphaValue=fade || test ? 0:1
        w.orderFrontRegardless()
        if fade {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration=0.12
                w.animator().alphaValue=1
            }
        }
        if !test {
            if sound {chime?.stop();chime?.play()}
            NSAccessibility.post(element:w,notification:.announcementRequested,userInfo:[
                .announcement:L("第 \(question) 题已复制。按 Command V 粘贴。","Prompt \(question) copied. Press Command V to paste."),
                .priority:NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
        let timer=Timer(timeInterval:3,repeats:false){[weak self] _ in
            MainActor.assumeIsolated{self?.dismiss()}
        }
        timeout=timer
        RunLoop.main.add(timer,forMode:.common)
    }
}
