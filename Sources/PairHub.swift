import SwiftUI
import UniformTypeIdentifiers

struct PairHub:View {
    let model:Model
    let setup:ClaudeSetup?
    let close:()->Void
    var invitationLocation:((Bool)->URL?)?
    private struct Selection {
        let folder:URL,name:String?,identity:String?
    }
    private enum Route {
        case home, form(Bool), invited(Selection,URL), detail(Selection), transfer(Selection,String,PairTransfer)
    }
    @State private var route=Route.home
    @State private var folders=[URL]()
    @State private var notice:String?
    @State private var device=""
    @State private var busy=false
    @State private var closed=false
    @FocusState private var naming:Bool
    private var available:Bool {
        !model.readingBlocked && !model.clearing && model.rules.allSuspended==nil
    }
    var body:some View {
        VStack(spacing:0) {
            switch route {
            case .home:home
            case .form(let create):form(create)
            case .invited(let selection,let invitation):invited(selection,invitation)
            case .detail(let selection):detail(selection)
            case .transfer(let selection,let role,let job):
                PairTransferView(role:role,tools:job.tools,begin:{job.begin($0)},start:{job.start($0,$1)},
                                 stop:{job.stop()},close:{_ in job.stop();route = .detail(selection)},
                                 currentTools:{model.pairTools})
                    .id(ObjectIdentifier(job))
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of:available){if !available {endTransfer()}}
        .onDisappear {closed=true;endTransfer()}
    }

    private var home:some View {
        VStack(alignment:.leading,spacing:15) {
            Label(L("个人设备","Personal devices"),systemImage:"desktopcomputer.and.macbook").font(.title2.bold())
            Text(L("在两台自己的设备之间核对重复记录，查看合计用量。","Combine usage from two of your devices and check for duplicates.")).foregroundStyle(Color.previewDetail)
            VStack(spacing:0) {
                choice(L("创建邀请","Create Invitation"),L("在这台 Mac 上接收同步","Receive a sync on this Mac"),"envelope.badge","pair.create"){showForm(true)}
                Divider().padding(.leading,43)
                choice(L("加入配对","Join Pairing"),L("打开另一台设备发来的邀请","Open an invitation from your other device"),"envelope.open","pair.join"){showForm(false)}
            }.preferencesGroup()
            if !folders.isEmpty {
                Text(L("本机配对记录","Devices paired with this Mac")).font(.headline)
                ScrollView {
                    VStack(spacing:2) {
                        ForEach(Array(folders.enumerated()),id:\.element) {index,url in
                            let name=model.privacy ? L("设备 \(index+1)","Device \(index+1)"):url.lastPathComponent
                            Button {route = .detail(Selection(folder:url,name:name,identity:nil))} label:{
                                HStack {
                                    Image(systemName:"desktopcomputer").foregroundStyle(Color.previewDetail)
                                    Text(name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Image(systemName:"chevron.right").foregroundStyle(Color.previewDetail)
                                }.padding(9).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("pair.record.\(index)")
                        }
                    }
                }.frame(height:CGFloat(min(3,folders.count))*38).scrollBounceBehavior(.basedOnSize)
            }
            if let notice {Text(notice).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)}
            HStack {
                Button(L("打开配对文件夹…","Open Pairing Folder…")){browse()}.accessibilityIdentifier("pair.open")
                Spacer()
                Button(L("完成","Done"),action:close).keyboardShortcut(.cancelAction).buttonStyle(PreviewAction())
            }
        }.padding(22).frame(width:500).onAppear {reload()}
    }
    private func choice(_ title:String,_ hint:String,_ icon:String,_ id:String,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack(spacing:12) {
                Image(systemName:icon).font(.title2).frame(width:28)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).fontWeight(.medium)
                    Text(hint).font(.callout).foregroundStyle(Color.previewDetail)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(Color.previewDetail)
            }.padding(.vertical,10).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }
    private func form(_ create:Bool)->some View {
        VStack(alignment:.leading,spacing:16) {
            Label(create ? L("创建邀请","Create Invitation"):L("加入配对","Join Pairing"),systemImage:create ? "envelope.badge":"envelope.open")
                .font(.title2.bold())
            Text(create ? L("保存一份邀请文件，在另一台设备上选择「加入配对」。","Save the invitation file, then choose Join Pairing on your other device."):L("选择另一台设备给你的邀请文件。请只使用自己创建的邀请。","Choose the invitation file from your other device. Only use invitations you created yourself."))
            VStack(alignment:.leading,spacing:7) {
                Text(L("另一台设备的名称","Other device’s name")).font(.headline)
                TextField(L("例如 MacBook Air","For example, MacBook Air"),text:$device).textFieldStyle(.roundedBorder).controlSize(.large)
                    .focused($naming).accessibilityIdentifier("pair.device")
                Text(L("名称仅保留在这台 Mac，最多 32 个字符。","This name stays on this Mac. Use up to 32 characters.")).font(.callout).foregroundStyle(Color.previewDetail)
            }
            Text(L("邀请文件含配对密钥。只通过可信的私密方式传递，不要放在共享或云同步文件夹。配对后仍需手动确认才会同步。","This file contains a pairing key. Share it privately over a trusted channel. Keep it out of shared folders and cloud storage. You’ll still confirm each sync after pairing."))
                .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if let notice {Label(notice,systemImage:"exclamationmark.triangle").fixedSize(horizontal:false,vertical:true)}
            HStack {
                if busy {ProgressView().controlSize(.small)}
                Spacer()
                Button(L("取消","Cancel")){notice=nil;route = .home}.keyboardShortcut(.cancelAction)
                Button(create ? L("保存邀请…","Save Invitation…"):L("选择邀请…","Choose Invitation…")){selectInvitation(create)}
                    .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
                    .accessibilityIdentifier("pair.enroll").disabled(!PairLibrary.valid(device))
            }
        }.disabled(busy).padding(22).frame(width:480).onAppear {naming=true}
    }
    private func invited(_ selection:Selection,_ url:URL)->some View {
        VStack(alignment:.leading,spacing:16) {
            Label(L("邀请已保存","Invitation saved"),systemImage:"checkmark.circle").font(.title2.bold())
            Text(L("把邀请文件传到另一台设备，在那里选择「加入配对」。两台设备完成配对后，请删除各处的邀请文件副本。","Transfer the invitation file to your other device and choose Join Pairing there. Delete every copy of the invitation once both devices are paired."))
            Text(L("接下来，在这台 Mac 上选择「同步一次」，核对用量后开始接收。","Next, choose Sync Once on this Mac, review usage, then start receiving."))
                .foregroundStyle(Color.previewDetail)
            HStack {
                Button(L("在访达中显示","Show in Finder")){NSWorkspace.shared.activateFileViewerSelecting([url])}
                Spacer()
                Button(L("查看配对","View Pairing")){route = .detail(selection)}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }.padding(22).frame(width:460)
    }
    private func detail(_ selection:Selection)->some View {
        let setup=setup
        return PairView(folder:selection.folder,access:{folder,confirm in
            guard let setup else {return PairReading(state:.unavailable)}
            let reading=await setup.pairReading(folder,confirm)
            if let pinned=selection.identity,reading.state == .paired,pinned != reading.identity {
                return PairReading(state:.changed)
            }
            return reading
        },close:{route = .home},sync:available ? {reading in
            guard let setup,let identity=reading.identity,let role=reading.role,available else {return}
            let job=PairTransfer(setup:setup,folder:selection.folder,identity:identity,role:role,tools:model.pairTools)
            let current=Selection(folder:selection.folder,name:selection.name,identity:identity)
            route = .transfer(current,role,job)
        }:nil,device:selection.name)
    }
    private func endTransfer() {
        if case .transfer(let current,_,let job)=route {job.stop();route = .detail(current)}
    }
    private func showForm(_ create:Bool) {
        notice=nil
        let used=Set(folders.map(\.lastPathComponent))
        device=(1...(used.count+1)).lazy.map{L("设备 \($0)","Device \($0)")}.first{!used.contains($0)} ?? ""
        route = .form(create)
    }
    private func reload() {
        folders=[]
        guard let setup else {notice=L("无法访问配对工具。","Can’t access the pairing tool.");return}
        do {folders=try PairLibrary(home:setup.home).folders()}
        catch {notice=L("无法读取本机配对目录，请检查访问权限。","Can’t read the pairing folder on this Mac. Check its permissions.")}
    }
    private func browse() {
        let panel=NSOpenPanel()
        panel.canChooseFiles=false
        panel.canChooseDirectories=true
        panel.canCreateDirectories=false
        panel.allowsMultipleSelection=false
        panel.resolvesAliases=false
        panel.prompt=L("查看配对","View Pairing")
        panel.message=L("选择创建或加入配对时使用的本机文件夹，里面应有 peer.sqlite。","Choose the local folder you used to create or join this pairing. It should contain peer.sqlite.")
        guard panel.runModal() == .OK,let url=panel.url,!closed else {return}
        route = .detail(Selection(folder:url,name:nil,identity:nil))
    }
    private func selectInvitation(_ create:Bool) {
        guard !busy,!closed,let setup,PairLibrary.valid(device) else {return}
        guard !folders.contains(where:{$0.lastPathComponent.localizedCaseInsensitiveCompare(device) == .orderedSame}) else {
            notice=L("此设备名称已有配对记录，请换个名称。","A device with that name is already paired. Choose another name.");return
        }
        let url:URL
        if let invitationLocation {
            guard let choice=invitationLocation(create) else {return}
            url=choice
        } else if create {
            let panel=NSSavePanel()
            panel.title=L("保存私人邀请","Save Private Invitation")
            panel.message=L("请选择本机位置，使用新文件名。","Choose a new filename and a location on this Mac.")
            panel.nameFieldStringValue="Touken \(UUID().uuidString.prefix(6)).tpinvite"
            panel.allowedContentTypes=[UTType(filenameExtension:"tpinvite") ?? .data]
            panel.isExtensionHidden=false
            panel.canSelectHiddenExtension=false
            guard panel.runModal() == .OK,let choice=panel.url else {return}
            url=choice
        } else {
            let panel=NSOpenPanel()
            panel.prompt=L("加入配对","Join Pairing")
            panel.message=L("选择自己的 Touken 邀请文件（.tpinvite 或 .key）。","Choose your own Touken invitation file (.tpinvite or .key).")
            panel.canChooseDirectories=false
            panel.resolvesAliases=false
            panel.allowedContentTypes=["tpinvite","key"].compactMap{UTType(filenameExtension:$0)}
            guard panel.runModal() == .OK,let choice=panel.url else {return}
            url=choice
        }
        guard !closed else {return}
        busy=true
        notice=nil
        let library=PairLibrary(home:setup.home),name=device
        Task { @MainActor in
            let result=await library.add(name,invitation:url,create:create,setup:setup)
            busy=false
            guard !closed else {return}
            if let issue=result.issue {notice=issue;return}
            let selection=Selection(folder:library.root.appendingPathComponent(name,isDirectory:true),
                                    name:model.privacy ? nil:name,identity:result.identity)
            route=create ? .invited(selection,url):.detail(selection)
        }
    }
}
