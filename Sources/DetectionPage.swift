import SwiftUI

struct DetectionToolbar:View {
    @ObservedObject private var work:DetectionWorkspace
    @ObservedObject private var lib=DetectionLibrary.shared
    init(model:Model){_work=ObservedObject(wrappedValue:model.detection)}
    var body:some View{
        HStack(spacing:ToukenLayout.tight){
            Button{work.showLibrary.toggle()}label:{
                Label(lib.loading ? L("正在读取","Loading"):lib.busy ? L("正在下载","Downloading"):L("指纹库","Library"),systemImage:"cylinder")
                    .padding(.horizontal,10).frame(height:30)
            }.buttonStyle(PreviewHover(pill:true))
                .accessibilityIdentifier("detection.library")
                .popover(isPresented:$work.showLibrary,arrowEdge:.bottom){DetectionLibraryView()}
            Button{
                if work.history {work.backToSession()}
                else {work.prune();work.history=true}
            }label:{
                Label(work.history ? L("返回检测","Back to Test"):L("检测历史","History"),
                      systemImage:work.history ? "arrow.backward":"clock.arrow.circlepath")
                    .padding(.horizontal,10).frame(height:30)
            }.buttonStyle(PreviewHover(active:work.history,pill:true)).accessibilityIdentifier("detection.history")
        }.font(ToukenType.action)
    }
}

private struct DetectionLibraryView:View {
    @ObservedObject var lib=DetectionLibrary.shared
    @State private var removing=false
    var body:some View {
        VStack(alignment:.leading,spacing:ToukenLayout.group){
            Text(L("模型指纹库","Model Fingerprints")).font(ToukenType.section)
            if lib.loading {ProgressView(L("正在读取指纹库…","Loading fingerprints…")).controlSize(.small)}
            else if lib.ready {
                Text(L("可离线使用 · \(lib.count) 个候选","Available offline · \(lib.count) candidates"))
                LabeledContent(L("版本","Version"),value:lib.version)
                if !lib.builtAt.isEmpty {
                    LabeledContent(L("构建时间","Built"),value:lib.builtAt)
                }
                LabeledContent(L("本机占用","On disk"),value:ByteCountFormatter.string(fromByteCount:Int64(lib.bytes),countStyle:.file))
            }else{
                Text(L("首次下载约 8 MB。下载后即可离线比较回答。","Download about 8 MB once to compare replies offline."))
            }
            Text("registry.npmjs.org · lmfpd-data").textSelection(.enabled).font(ToukenType.detail)
                .foregroundStyle(Color.previewDetail)
            Divider()
            Toggle(L("使用时自动检查更新","Check for updates when in use"),isOn:$lib.autoUpdate).toggleStyle(.switch)
            Text(L("每天最多一次 · 回答留在本机 · 下轮生效","Once daily · Replies stay local · Updates apply next test"))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            if let date=lib.lastChecked {
                Text(L("上次检查 ","Last checked ")+date.formatted(date:.abbreviated,time:.shortened)).font(ToukenType.detail)
            }
            if !lib.message.isEmpty {Text(lib.message).font(ToukenType.detail)}
            if lib.loading {EmptyView()}else if lib.busy {
                ProgressView(value:lib.progress)
                Button(L("取消","Cancel")){lib.cancel()}.buttonStyle(PreviewAction())
            }else{
                HStack{
                    if lib.ready {
                        Button(L("删除指纹库","Remove Library"),role:.destructive){removing=true}
                            .buttonStyle(PreviewAction()).disabled(lib.locked)
                    }
                    Spacer()
                    Button(lib.ready ? L("检查更新","Check for Updates"):L("下载指纹库","Download Library")){
                        if lib.ready {lib.checkForUpdates()}else{lib.download()}
                    }.buttonStyle(PreviewAction(primary:true))
                }
                if lib.locked { Text(L("结束当前轮次后可删除。","End this test before removing the library.")).font(ToukenType.detail) }
            }
        }.font(ToukenType.body).frame(width:330).fixedSize(horizontal:false,vertical:true).padding(20)
        .alert(L("删除本机指纹库？","Remove the library from this Mac?"),isPresented:$removing){
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("删除","Remove"),role:.destructive){lib.remove()}
        }message:{Text(L("检测历史会保留。下次检测需重新下载。","History will be kept. You’ll need to download the library again to run a test."))}
    }
}

struct DetectionPage:View {
    let model:Model
    @ObservedObject private var work:DetectionWorkspace
    @ObservedObject private var s:DetectionSession
    @ObservedObject private var lib=DetectionLibrary.shared
    @State private var reset=false
    init(model:Model){
        self.model=model
        _work=ObservedObject(wrappedValue:model.detection)
        _s=ObservedObject(wrappedValue:model.detection.session)
    }
    private var showingResult:Bool{s.report != nil && work.current?.id==s.roundID}
    var body:some View{
        ScrollView {
            VStack(alignment:.leading,spacing:ToukenLayout.section){
                if !work.issue.isEmpty {Text(work.issue).foregroundStyle(Color.previewDetail)}
                if !work.history && (showingResult || s.busy) && !s.warning.isEmpty {warning}
                if work.history {
                    DetectionHistory(model:model,work:work)
                }else if showingResult, let result=work.current {
                    DetectionResult(model:model,work:work,summary:result,live:true)
                }else if s.busy{
                    HStack(spacing:12){
                        ProgressView().controlSize(.small)
                        Text(L("正在本机比较回答…","Comparing replies on this Mac…")).font(ToukenType.panelTitle)
                    }.frame(maxWidth:.infinity,minHeight:170)
                }else{
                    if lib.loading && !s.demo {
                        ProgressView(L("正在读取指纹库…","Loading fingerprints…")).controlSize(.small)
                    } else if !lib.ready && !s.demo {download}
                    else {
                        steps
                        if s.editor {editor} else {
                            flow
                            if !s.watching {options}
                            controls
                        }
                        if !s.warning.isEmpty {warning}
                        if let notice=s.skippedNotice {
                            Text(notice).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        }
                        if !s.editor {question}
                    }
                }
            }.padding(.vertical,ToukenLayout.section).padding(.trailing,4)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
        .font(ToukenType.body)
        .accessibilityIdentifier("detection.page")
        .onAppear {
            work.prune()
            if model.rules.allSuspended==nil && !model.readingBlocked{lib.entered()}
        }
        .alert(L("结束本轮检测？","End this test?"),isPresented:$reset){
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("结束","End Test"),role:.destructive){work.current=nil;s.clear()}
        }message:{Text(L("清除本轮回答，保留历史摘要。","Clears these replies and keeps saved summaries."))}
    }
    private var flow:some View {
        HStack(spacing:12){
            stage("paperplane",L("发送题目","Send the prompt"),L("同一模型，每题开新对话","New chat, same model"))
            arrow
            stage("doc.on.doc",L("复制完整回答","Copy the full reply"),
                  s.smart ? L("等提示后粘贴下一题","Wait, then paste the next prompt") : L("回到这里粘贴","Paste it here"))
            arrow
            stage("chart.bar.xaxis",L("查看排名","Review matches"),L("三题后在本机评分","After 3 replies"))
        }.padding(.vertical,6)
    }
    private var arrow:some View {
        Image(systemName:"arrow.right").foregroundStyle(.tertiary).accessibilityHidden(true)
    }
    private func stage(_ icon:String,_ title:String,_ detail:String)->some View {
        VStack(alignment:.leading,spacing:5){
            Label {Text(title)} icon:{Image(systemName:icon).foregroundStyle(model.ui.linkTint)}.font(ToukenType.action)
            Text(detail).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }
    private var download:some View {
        VStack(alignment:.leading,spacing:ToukenLayout.section){
            Text(L("手动检测","Manual Test")).font(ToukenType.section)
            flow
            Divider()
            Label(L("下载模型指纹库","Download model fingerprints"),systemImage:"cylinder").font(ToukenType.panelTitle)
            Text(L("约 8 MB · registry.npmjs.org · 回答仅在本机分析","About 8 MB from registry.npmjs.org · Replies stay on this Mac"))
                .foregroundStyle(Color.previewDetail)
            if !lib.message.isEmpty{Text(lib.message).font(ToukenType.detail)}
            if lib.busy{
                ProgressView(value:lib.progress)
                Button(L("取消下载","Cancel Download")){lib.cancel()}.buttonStyle(PreviewAction())
            }else{
                HStack(spacing:16){
                    Button(L("下载指纹库","Download Library")){lib.download()}.buttonStyle(PreviewAction(primary:true))
                        .accessibilityIdentifier("detection.download")
                    Toggle(L("自动检查更新","Check for updates automatically"),isOn:$lib.autoUpdate).controlSize(.small)
                }
            }
        }
    }
    private var steps:some View{
        HStack(spacing:10){
            Text(L("手动检测","Manual Test")).font(ToukenType.section)
            Spacer()
            ForEach(0..<3,id:\.self){i in
                let done=s.saved[i] != nil
                let label=Label(L("第 \(i+1) 题","Prompt \(i+1)"),systemImage:done ? "checkmark.circle.fill":"\(i+1).circle")
                        .font(ToukenType.action).padding(.horizontal,10).frame(height:30)
                if done && !s.watching && !s.editor {
                    Button{s.select(i)}label:{label}
                        .buttonStyle(PreviewHover(pill:true)).help(L("核对回答","Review reply"))
                } else {
                    label.foregroundStyle(s.current==i ? model.ui.linkTint:Color.previewDetail)
                        .background(s.current==i ? model.ui.chartTint.opacity(0.11):.clear,in:Capsule())
                        .accessibilityValue(done ? L("已收回答","Received"):s.current==i ? L("当前题目","Current prompt"):L("待完成","Pending"))
                }
                if i<2 {Rectangle().fill(.quaternary).frame(width:24,height:1)}
            }
            Spacer()
            if s.active {
                Button(L("结束检测","End Test")){reset=true}.buttonStyle(.link)
            } else if !s.target.isEmpty && !model.privacy {
                Text(s.target).lineLimit(1).frame(maxWidth:136,alignment:.trailing).help(s.target)
                    .font(ToukenType.unit).foregroundStyle(Color.previewDetail)
            } else {
                Label(L("本机分析","Local analysis"),systemImage:"lock").font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
        }
    }
    private var question:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{
                Text(L("第 \(s.current+1) 题","Prompt \(s.current+1)")).font(ToukenType.panelTitle)
                Text(L("\(s.language) · \(s.expected) 个数字","\(s.language) · \(s.expected) numbers"))
                    .font(ToukenType.unit).foregroundStyle(Color.previewDetail)
                Spacer()
                if s.sent {
                    Text(s.watching && s.promptVersion==nil ? s.hint :
                         s.smart && !s.watching ? L("已暂停","Paused"):L("已复制","Copied"))
                        .font(ToukenType.action).foregroundStyle(model.ui.linkTint)
                }
            }
            Text(s.prompt).textSelection(.enabled).font(.system(size:14)).lineSpacing(3)
                .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,minHeight:60,alignment:.topLeading)
                .accessibilityIdentifier("detection.prompt")
        }.padding(18).background(Color.previewPaper,in:RoundedRectangle(cornerRadius:ToukenLayout.groupRadius))
            .overlay(RoundedRectangle(cornerRadius:ToukenLayout.groupRadius).strokeBorder(.primary.opacity(0.09)))
    }
    @ViewBuilder private var controls:some View {
        if s.watching {
            HStack(spacing:14){
                Button(L("暂停并核对","Pause and Review")){s.stopSmart()}.buttonStyle(PreviewAction())
                Button(L("重新复制","Copy Again")){s.recopy()}.buttonStyle(.link)
                if s.canUndo {Button(L("撤销上题","Undo Last Reply")){s.undoLast()}.buttonStyle(.link)}
                Spacer()
                Toggle(L("换题提示音","Chime"),isOn:$s.soundOn).toggleStyle(.switch).controlSize(.small)
            }
        } else {actions}
    }
    private var actions:some View {
        HStack(spacing:14){
            if s.count==3{
                Button(L("重新分析","Analyze Again")){s.score()}.buttonStyle(PreviewAction(primary:true))
            }else if s.smart{
                Button(s.active ? L("继续并复制第 \(s.current+1) 题","Resume with Prompt \(s.current+1)"):L("开始并复制第一题","Start and Copy Prompt 1")){
                    s.startSmart()
                }.buttonStyle(PreviewAction(primary:true)).accessibilityIdentifier("detection.start")
            }else if s.sent{
                paste
                Button(L("重新复制","Copy Again")){s.copyPrompt()}.buttonStyle(PreviewAction())
            }else{
                Button(L("复制第 \(s.current+1) 题","Copy Prompt \(s.current+1)")){s.copyPrompt()}.buttonStyle(PreviewAction(primary:true))
            }
            if s.count<3 {
                if !s.sent || s.smart {paste}
                Button(L("手动输入","Enter Manually")){s.edit()}.buttonStyle(.link)
            }
            Spacer()
            if s.count>0 && s.count<3 {Button(L("先看排名","Preview Ranking")){s.score()}.buttonStyle(.link)}
        }
    }
    private var paste:some View {
        Button(L("粘贴回答","Paste Reply")){s.paste()}.buttonStyle(PreviewAction(primary:!s.smart && s.sent))
            .keyboardShortcut("v",modifiers:.command)
    }
    private var options:some View {
        VStack(alignment:.leading,spacing:8){
            Divider().padding(.bottom,4)
            HStack(spacing:18){
                Toggle(L("智能剪贴板","Smart Clipboard"),isOn:$s.smart)
                if s.smart {Toggle(L("换题提示音","Chime"),isOn:$s.soundOn)}
                Spacer()
                Toggle(L("摘要保留 30 天","Save summaries for 30 days"),isOn:$work.save)
            }.toggleStyle(.switch).controlSize(.small).font(ToukenType.body).foregroundStyle(.primary)
            Label(s.smart ? L("检测时检查新复制的文本，识别到前两题的回答后复制下一题。","Checks new clipboard text during the test. After replies 1 and 2, it copies the next prompt.") : L("仅在粘贴时读取回答。","Replies are read only when you paste."),systemImage:"doc.on.clipboard")
            Label(L("闲置 15 分钟后清除回答","Clears replies after 15 min of inactivity"),systemImage:"clock")
        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
    }
    private var editor:some View{
        VStack(alignment:.leading,spacing:12){
            Text(L("第 \(s.current+1) 题 · \(s.expected) 个数字","Prompt \(s.current+1) · \(s.expected) numbers")).font(ToukenType.panelTitle)
            TextEditor(text:$s.draft).font(.system(size:13,design:.monospaced)).frame(minHeight:120)
                .accessibilityLabel(L("数字回答","Numeric reply")).padding(6).overlay(RoundedRectangle(cornerRadius:8).stroke(.quaternary))
            HStack{
                Button(L("确认回答","Save Reply")){s.accept(s.draft)}.buttonStyle(PreviewAction(primary:true))
                Button(L("取消","Cancel")){s.cancelEdit()}.buttonStyle(PreviewAction())
                Spacer()
                if s.saved[s.current] != nil {
                    if s.count>1{
                        Menu(L("交换回答","Swap Replies")){
                            ForEach(0..<3,id:\.self){i in
                                if s.current != i && s.saved[i] != nil {
                                    Button(L("与第 \(i+1) 题交换","Swap with Prompt \(i+1)")){s.swap(s.current,i)}
                                }
                            }
                        }.fixedSize()
                    }
                    Button(L("撤回本题","Remove Reply")){s.retract(s.current)}.buttonStyle(.link)
                }
            }
        }
    }
    private var warning:some View {
        HStack{
            Image(systemName:"exclamationmark.circle")
            Text(s.warning)
            if let text=s.suspect {
                Button(L("仍采用","Use Anyway")){s.accept(text,confirmed:true)}.buttonStyle(PreviewAction())
            }
        }.foregroundStyle(Color.previewDetail)
    }
}
