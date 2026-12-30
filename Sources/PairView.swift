import SwiftUI

// Keep the original pair pinned even after a transient read error. An open
// confirmation must never move to a replacement database in the same folder.
struct PairDetails {
    private(set) var reading:PairReading?
    private(set) var changed=false
    private var identity:String?
    private(set) var confirming=false
    private(set) var removing:String?
    private(set) var removalFailed=false

    var paired:Bool {reading?.state == .paired && !changed}
    var stopped:Bool {changed || reading?.state == .revoked}
    mutating func accept(_ result:PairReading) {
        guard !stopped else {return}
        let writing=removing != nil
        removing=nil
        removalFailed=writing && result.state != .revoked
        if result.state == .changed || (result.state == .paired &&
            (result.identity?.isEmpty != false || (identity != nil && identity != result.identity))) {
            changed=true
            reading=nil
            confirming=false
            return
        }
        if result.state == .paired {identity=result.identity}
        else {confirming=false}
        reading=result
    }
    mutating func confirm() {
        guard paired,removing==nil else {return}
        confirming=true
    }
    mutating func cancel() {confirming=false}
    mutating func commit() {
        guard confirming,paired,removing==nil else {return}
        confirming=false
        removing=identity
    }
    var notice:String? {
        guard let s=reading?.summary else {return nil}
        if s.needsResync==true {return L("两端需重新同步，才能核对重复用量。","Sync both devices again to check for duplicates.")}
        if let n=s.conflicts,n>0 {return L("有 \(n.formatted()) 条记录在两端不一致，暂时无法合计。","Conflicting records across devices · \(n.formatted()). Combined usage is unavailable.")}
        if s.incomplete==true {return L("部分来源或日期缺少记录，仅显示已读取的用量。","Some sources or dates have missing records. Only available usage is shown.")}
        if s.total==nil {return L("部分记录无法去重，暂时无法合计。","Can’t verify all duplicates. Combined usage is unavailable.")}
        return nil
    }
}

struct PairView:View {
    let folder:URL
    let access:@Sendable (URL,String?) async -> PairReading
    let close:()->Void
    var sync:((PairReading)->Void)?
    var device:String?
    @State private var details=PairDetails()
    @State private var revision=0
    @State private var closed=false
    @FocusState private var cancelFocused:Bool

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label(device ?? L("设备配对","Device Pairing"),systemImage:"desktopcomputer.and.macbook").font(.title2.bold())
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if details.paired,let role=details.reading?.role,["server","client"].contains(role) {
                    Text(role=="server" ? L("本机为接收端","This Mac receives"):L("本机为发起端","This Mac initiates"))
                        .foregroundStyle(Color.previewDetail)
                }
            }
            if details.confirming {
                confirmation
            } else {
                content.frame(maxWidth:.infinity,minHeight:196,alignment:.leading)
                HStack(spacing:12) {
                    if details.paired {
                        Button(L("解除本机配对…","Unpair This Mac…")){details.confirm()}
                            .accessibilityIdentifier("pair.review")
                    }
                    Spacer()
                    if details.paired,let reading=details.reading,let sync {
                        Button(L("同步一次…","Sync Once…")){sync(reading)}.accessibilityIdentifier("pair.sync")
                    }
                    if !details.stopped && details.reading != nil {
                        Button(details.paired ? L("刷新","Refresh"):L("重试","Retry")){refresh()}
                            .accessibilityIdentifier("pair.refresh")
                    }
                    Button(sync==nil && device==nil ? L("完成","Done"):L("返回","Back")){finish()}.buttonStyle(PreviewAction())
                        .keyboardShortcut(.defaultAction).accessibilityIdentifier("pair.done")
                }.disabled(details.removing != nil)
            }
        }
        .padding(22).frame(width:490)
        .interactiveDismissDisabled(details.removing != nil || details.confirming)
        .onExitCommand {
            if details.confirming {details.cancel()} else {finish()}
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in refresh()}
        .onDisappear {closed=true;details=PairDetails()}
        .task(id:revision) { [revision] in
            while !closed && !details.stopped && !Task.isCancelled && self.revision==revision {
                let result=await access(folder,details.removing)
                guard !closed,!Task.isCancelled,self.revision==revision else {return}
                details.accept(result)
                guard details.paired else {return}
                do {try await Task.sleep(for:.seconds(8))} catch {return}
            }
        }
    }
    private func refresh() {
        if !closed && !details.stopped && details.removing==nil {revision+=1}
    }
    private func finish() {
        guard !closed,details.removing==nil else {return}
        closed=true
        close()
    }

    @ViewBuilder private var content:some View {
        if details.removing != nil {
            ProgressView(L("正在解除本机配对…","Unpairing this Mac…")).frame(maxWidth:.infinity)
        } else if details.changed {
            message(L("配对已变化","Pairing changed"),L("为避免操作其他设备，已停止读取。请关闭后重新选择配对目录。","Touken stopped reading to avoid using another device’s data. Close this window and select the pairing folder again."))
        } else if let reading=details.reading {
            switch reading.state {
            case .paired:
                VStack(alignment:.leading,spacing:10) {
                    if details.removalFailed {
                        Label(L("未能解除配对，请刷新后重试。","Couldn’t unpair this Mac. Refresh and try again."),systemImage:"exclamationmark.triangle")
                    }
                    if reading.failed==true {
                        Label(reading.summary==nil ? L("同步失败","Sync failed"):L("同步失败，保留上次成功的结果","Sync failed. Showing the last successful results."),systemImage:"exclamationmark.triangle")
                            .fontWeight(.medium)
                    }
                    if let s=reading.summary {
                        HStack {
                            Text(L("上次同步  ","Last sync · ")+syncTime(reading.lastSync))
                            Spacer()
                            Text(L("Token · 含缓存读取","Tokens · Includes cache reads"))
                        }.foregroundStyle(Color.previewDetail).font(.callout)
                        VStack(spacing:9) {
                            amount(L("本机","This Mac"),s.local)
                            amount(L("另一台设备","Other device"),s.other)
                            amount(L("重复用量","Duplicates"),s.overlap)
                            Divider()
                            amount(L("去重合计","Combined total without duplicates"),s.total).font(.headline)
                            if s.total==nil,let verified=s.verified {
                                amount(L("可核实小计","Verified subtotal"),verified)
                            }
                        }.preferencesGroup()
                        if let notice=details.notice {Text(notice).foregroundStyle(Color.previewDetail)}
                    } else {
                        message(reading.role=="server" ? L("已创建邀请，尚无同步记录","Invitation created · No sync yet"):L("已加入配对，尚无同步记录","Paired · No sync yet"),
                                reading.role=="server" ? L("在另一台设备上打开邀请。然后在这台 Mac 上选择「同步一次」，核对用量后开始接收。","Open the invitation on your other device. On this Mac, choose Sync Once, review your usage, then start receiving."):L("请先在另一台设备上开始接收，再在这台 Mac 上选择「同步一次」并输入对方显示的地址。","Start receiving on the other device. On this Mac, choose Sync Once and enter the address shown on the other device."))
                    }
                }
            case .revoked:
                message(L("本机已解除配对","This Mac is unpaired"),L("本机的配对密钥和汇总已清除，原始用量记录保留。请在另一台设备上单独解除配对。","Pairing keys and summaries were removed from this Mac. Your original usage records are intact. Unpair the other device separately."))
            case .runtime:
                message(L("无法运行配对工具","Can’t run the pairing tool"),L("请确认已安装官方签名的 Node.js 24.2 或更高版本，然后重试。","Install an officially signed build of Node.js 24.2 or later and try again."))
            case .changed,.unavailable:
                message(details.removalFailed ? L("无法确认是否已解除配对","Couldn’t confirm unpairing"):L("无法读取配对","Can’t read this pairing"),
                        L("请选择已有的配对目录，并确认只有当前用户可以访问该目录和配对文件。","Choose an existing pairing folder. Make sure only your user account can access the folder and its files."))
            }
        } else {
            ProgressView(L("正在读取配对…","Reading pairing details…")).frame(maxWidth:.infinity)
        }
    }
    private func syncTime(_ text:String?)->String {
        guard let text,let date=try? Date(text,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:text.contains("."))) else {return L("时间未知","Time unknown")}
        return localText(date,"yyyy/M/d HH:mm:ss")
    }
    private func amount(_ title:String,_ number:Int?)->some View {
        HStack {
            Text(title)
            Spacer()
            Text(number?.formatted() ?? L("未知","Unknown")).monospacedDigit()
        }.accessibilityElement(children:.combine)
    }
    private func message(_ title:String,_ subtitle:String)->some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.headline)
            Text(subtitle).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
        }.preferencesGroup()
    }
    @ViewBuilder private var confirmation:some View {
        message(L("解除本机配对？","Unpair this Mac?"),L("本机会停止同步，删除配对密钥和本机汇总，保留原始用量记录。\n\n另一台设备仍保留已收到的数据，需要在那台设备上单独解除。再次同步需重新配对。","This stops sync and deletes the pairing key and summaries from this Mac. Original usage records stay intact.\n\nThe other device keeps the data it received. Unpair it separately. To sync again, pair both devices again."))
            .frame(minHeight:196)
        HStack(spacing:12) {
            Spacer()
            Button(L("取消","Cancel"),role:.cancel){details.cancel()}
                .keyboardShortcut(.defaultAction).focused($cancelFocused)
                .onAppear {cancelFocused=true}
                .accessibilityIdentifier("pair.cancel")
            Button(L("解除本机配对","Unpair This Mac"),role:.destructive) {
                guard details.confirming else {return}
                details.commit()
                revision+=1
            }.accessibilityIdentifier("pair.revoke")
        }.frame(height:32)
    }
}
