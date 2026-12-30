import SwiftUI

// The header and every rule share column widths, also inside a phone editor.
private enum AlertColumns {
    static let threshold:CGFloat=155
    static let enabled:CGFloat=66
    static var header:some View {
        HStack(spacing:12) {
            Text(L("平台","Platform"))
            Spacer()
            Text(L("剩余额度低至","Alert at or below")).frame(width:threshold,alignment:.leading)
            Text(L("启用","Enabled")).frame(width:enabled,alignment:.trailing)
        }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
    }
}

struct NotificationPreferences:View {
    let model:Model
    var connections:PhoneConnections
    var alerts:QuotaAlerts
    @State private var editors:Set<PhoneChannel>
    @State private var unavailable:Bool
    @State private var lastLevel=5
    private var prefs:MacMenuPreferences {.shared}

    init(model:Model,connections:PhoneConnections?=nil,alerts:QuotaAlerts?=nil,
         editors:Set<PhoneChannel>=[],unavailable:Bool=false) {
        self.model=model
        self.connections=connections ?? .shared
        self.alerts=alerts ?? .shared
        _editors=State(initialValue:editors)
        _unavailable=State(initialValue:unavailable)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if !model.quota {
                HStack {
                    note(L("已隐藏额度，Mac 和手机提醒均已暂停。","Quotas are hidden. Mac and phone alerts are paused."))
                    Spacer()
                    Button(L("前往菜单栏设置","Open Menu Bar Settings")) {
                        model.leaveSettings(.pane(.menu))
                    }.buttonStyle(.link).foregroundStyle(model.ui.linkTint)
                        .disabled(model.settingsBusy)
                        .preferenceIdentifier("notifications.openMenu")
                }
            }
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(L("Mac 通知","Mac Notifications")).font(ToukenType.body.weight(.semibold))
                    Spacer()
                    note(L("每项额度每个周期最多提醒一次","One alert per quota per cycle"))
                }
                AlertColumns.header
                HStack(spacing:12) {
                    Text(L("默认","Default"))
                    Spacer()
                    Picker("",selection:Binding(get:{prefs.threshold>0 ? prefs.threshold:lastLevel},set:{n in
                        prefs.setThreshold(n)
                    })) {
                        ForEach(AlertRules.levels,id:\.self) {value in Text("\(value)%").tag(value)}
                    }.labelsHidden().frame(width:AlertColumns.threshold,alignment:.leading)
                        .accessibilityLabel(L("Mac 默认提醒比例","Default Mac alert threshold"))
                        .preferenceIdentifier("preferences.threshold")
                        .disabled(prefs.authorizing || !model.quota || prefs.threshold==0)
                    Toggle("",isOn:Binding(get:{prefs.threshold>0},set:{on in
                        if !on {lastLevel=prefs.threshold}
                        prefs.setThreshold(on ? lastLevel:0)
                    })).toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .accessibilityLabel(L("这台 Mac 上的低额度提醒","Low quota alerts on this Mac"))
                        .disabled(prefs.authorizing || (!model.quota && prefs.threshold==0))
                        .frame(width:AlertColumns.enabled,alignment:.trailing)
                }
                if let error=prefs.alertError {
                    Text(error).fixedSize(horizontal:false,vertical:true)
                    if let url=URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        Link(L("打开系统通知设置","Open Notification Settings"),destination:url)
                    }
                }
                if prefs.threshold>0 {
                    AlertSettings(model:model,channel:nil,connections:connections,alerts:alerts)
                } else {
                    note(L("打开默认开关后，可按平台调整提醒。","Turn on the default rule to customize alerts by platform."))
                }
            }.preferencesGroup(vertical:12)
            PhoneAlertPreferences(model:model,editors:$editors,connections:connections,alerts:alerts)
                .preferencesGroup(vertical:12)
            TimelineView(.periodic(from:.now,by:10)) { t in
                unavailablePlatforms(t.date)
            }
        }
        .onAppear {prefs.readStatus()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in prefs.readStatus() }
    }

    private func note(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private func unavailablePlatforms(_ now:Date)->some View {
        let known=Set(AlertItem.current(model,now).map{$0.value.client})
        let missing=clients.indices.prefix(9).filter{!known.contains($0)}
        if !missing.isEmpty {
            VStack(alignment:.leading,spacing:8) {
                DisclosureGroup(isExpanded:$unavailable) {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(missing,id:\.self) { i in
                            Divider()
                            HStack(alignment:.firstTextBaseline,spacing:12) {
                                Text(i==5 ? "OpenCode Go":clients[i]).frame(width:164,alignment:.leading)
                                note(reason(i,now))
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.padding(.top,4).frame(maxWidth:.infinity,alignment:.leading)
                } label:{
                    Text(L("暂不可提醒的平台","Unavailable Platforms")+" (\(missing.count))")
                        .font(ToukenType.body.weight(.semibold))
                }
            }.preferencesGroup(vertical:11)
        }
    }
    private func reason(_ i:Int,_ now:Date)->String {
        switch i {
        case 1:return L("状态栏无法核实账户，仅供查看","Status line account unverified · View only")
        case 3:return L("请在 CLI 手动查看额度","Check quota manually in the CLI")
        case 5:return model.accounts.providers.state(.go).status(now)
        case 7:return L("请在实际服务商处查看","Check with your provider")
        case 8:return L("仅有积分余额，无法计算比例","Credits only · No percentage available")
        default:
            guard let t=SubscriptionTool(rawValue:i) else {return L("暂无可用额度","No quota available")}
            let state=model.accounts.state(t)
            return state.menuReadingProblem(at:now) ?? state.status(now)
        }
    }
}

struct PhoneAlertPreferences:View {
    let model:Model
    @Binding var editors:Set<PhoneChannel>
    private let connections:PhoneConnections
    private let alerts:QuotaAlerts
    init(model:Model,editors:Binding<Set<PhoneChannel>> = .constant([]),connections:PhoneConnections?=nil,alerts:QuotaAlerts?=nil) {
        self.model=model
        self._editors=editors
        self.connections=connections ?? .shared
        self.alerts=alerts ?? .shared
    }
    @State private var connecting:PhoneChannel?
    @State private var rebuilding=false
    @State private var rebuildFailed=false
    @State private var retiring:PhoneChannel?
    private func active(_ c:PhoneChannel)->Bool {
        let r=alerts.rules(c)
        return r.enabled && r.target != nil && r.target==connections.reference(c)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(L("手机通知","Phone Notifications")).font(ToukenType.body.weight(.semibold))
            VStack(alignment:.leading,spacing:10) {
                if alerts.saveFailed {
                    Text(L("无法读取或保存提醒设置，手机提醒已暂停。","Touken can’t read or save alert settings. Phone alerts are paused."))
                    Button(L("重建提醒设置…","Rebuild Alert Settings…")) {rebuilding=true}
                        .accessibilityIdentifier("phone.rebuild")
                    if rebuildFailed {
                        Text(L("重建失败。请检查磁盘空间和读写权限后重试。","Couldn’t rebuild settings. Check free space and file permissions, then try again."))
                            .foregroundStyle(.red)
                    }
                    Divider()
                }
                ForEach(connections.retiredConnections,id:\.self) { c in
                    let state=connections.state(c)
                    Text(c.title+L(" 已停用，可清理旧凭据。"," is disabled. You can remove its old credential."))
                    if state.busy {
                        ProgressView(L("正在移除凭据…","Removing credential…")).controlSize(.small)
                    } else {
                        if let error=state.error {Text(error).foregroundStyle(.red)}
                        Button(connections.needsRemoval(c) ? L("重试移除…","Retry Removal…"):L("移除旧凭据…","Remove Old Credential…")) {retiring=c}
                            .accessibilityIdentifier("phone.retired."+c.rawValue)
                            .alert(L("移除 ","Remove ")+c.title+L(" 旧凭据？"," credential?"),isPresented:Binding(
                                get:{retiring == c},set:{if !$0 {retiring=nil}})) {
                                Button(L("取消","Cancel"),role:.cancel) {}
                                Button(L("移除","Remove"),role:.destructive) {connections.disconnect(c)}
                            } message:{
                                Text(L("只移除此渠道的本机钥匙串凭据。其他连接不受影响。","Only this channel’s credential will be removed from Keychain. Other connections won’t change."))
                            }
                    }
                    Divider()
                }
                ForEach(PhoneChannel.available,id:\.self) { c in
                    Divider()
                    let connected=connections.reference(c) != nil
                    HStack(spacing:12) {
                        Text(c.title).frame(width:150,alignment:.leading)
                        Text(connectionStatus(c)).font(ToukenType.detail)
                            .foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:0)
                        Button(connected || connections.needsRemoval(c) ? L("测试与管理…","Test & Manage…"):L("连接…","Connect…")) {connecting=c}
                            .buttonStyle(.link).foregroundStyle(model.ui.linkTint).fixedSize()
                            .accessibilityLabel(c.title+" · "+connectionStatus(c)+L(" · 管理连接"," · Manage connection"))
                        if connected && !alerts.saveFailed {
                            let pending=model.ui.pendingPhoneRules.contains(c)
                            Button(editors.contains(c) ? L("收起","Hide Rules"):pending ? L("继续编辑","Resume Editing"):L("提醒规则","Edit Rules")) {
                                if editors.contains(c) {editors.remove(c)} else {editors.insert(c)}
                            }.controlSize(.small).fixedSize()
                                .accessibilityLabel(c.title+" · "+L("提醒规则","Alert rules"))
                                .accessibilityValue((editors.contains(c) ? L("已展开","Expanded"):L("已收起","Collapsed")) + (pending ? L(" · 待确认"," · Pending changes"):""))
                                .preferenceIdentifier("phone.rules."+c.rawValue)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if connected && !alerts.saveFailed {
                        AlertSettings(model:model,channel:c,connections:connections,alerts:alerts,expanded:editors.contains(c))
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.preferenceIdentifier("preferences.phoneAlerts")
        .sheet(item:$connecting) {PhoneConnectionView(channel:$0)}
        .alert(L("重建提醒设置？","Rebuild alert settings?"),isPresented:$rebuilding) {
            Button(L("取消","Cancel"),role:.cancel) {}
            Button(L("重建并关闭手机提醒","Rebuild & Turn Off Phone Alerts"),role:.destructive) {
                rebuildFailed = !alerts.rebuildSettings()
            }
        } message:{
            Text(L("保留已验证的连接，清除手机提醒规则。请重新选择额度、预览并开启。损坏的文件会留存副本，无法读取的 Mac 自定义规则将恢复默认。","Verified connections will stay in place. To resume phone alerts, select quotas again, review the preview and enable each channel. Touken will keep a copy of any damaged file and reset unreadable Mac overrides to their defaults."))
        }
    }
    private func connectionStatus(_ c:PhoneChannel)->String {
        if connections.needsRemoval(c){return L("待清理 · 请重试移除","Removal pending · Retry")}
        if alerts.saveFailed && connections.reference(c) != nil {return L("已连接，提醒已暂停","Connected · Alerts paused")}
        if connections.inaccessible(c){return L("发送已暂停 · 请重新测试","Paused · Retest connection")}
        if connections.reference(c)==nil {return L("未连接","Not connected")}
        if active(c) && (model.privacy || !model.quota || model.accounts.requestsPaused || !model.connected) {return L("已暂停","Paused")}
        return active(c) ? L("提醒已开启","Alerts on"):L("已连接，提醒未开启","Connected · Alerts off")
    }
}

extension PhoneChannel:Identifiable {var id:String {rawValue}}

struct AlertSettings:View {
    let model:Model
    let channel:PhoneChannel?
    @State private var confirm=false
    @State private var loaded=false
    @State private var draft=AlertRules()
    private let alerts:QuotaAlerts
    private let connections:PhoneConnections
    let expanded:Bool
    init(model:Model,channel:PhoneChannel?,connections:PhoneConnections?=nil,alerts:QuotaAlerts?=nil,expanded:Bool=true) {
        self.expanded=expanded
        self.model=model
        self.channel=channel
        self.alerts=alerts ?? .shared
        self.connections=connections ?? .shared
    }
    private var mac:MacMenuPreferences {.shared}
    private var dirty:Bool {
        // Reverification advances the delivery cutoff without editing any
        // choices. Keep actual unsaved edits intact in the open editor.
        var saved=alerts.rules(channel)
        saved.since=draft.since
        return draft != saved
    }
    private var title:String {channel?.title ?? "Mac"}
    private var target:UUID? {channel.flatMap{connections.reference($0)}}
    private var isActive:Bool {channel.map{alerts.rules($0).enabled} ?? (mac.threshold>0)}
    private func markPending(_ pending:Bool) {
        guard let channel,model.ui.pendingPhoneRules.contains(channel) != pending else {return}
        if pending {model.ui.pendingPhoneRules.insert(channel)}
        else {model.ui.pendingPhoneRules.remove(channel)}
    }
    private func load() {
        draft=alerts.rules(channel)
        confirm=false
        markPending(false)
    }
    var body:some View {
        // Keep each channel mounted while folded so a hidden draft still
        // protects navigation and observes a changed or revoked destination.
        VStack(spacing:0) {
            if expanded {
                TimelineView(.periodic(from:.now,by:10)) { t in content(t.date) }
            }
        }
            .font(ToukenType.body).frame(maxWidth:.infinity,alignment:.leading)
            .disabled(alerts.saveFailed)
            .onAppear{if !loaded {load();loaded=true} else {markPending(dirty)}}
            .onDisappear {markPending(false)}
            .onChange(of:alerts.saveFailed){load()}
            .onChange(of:target){load()}
            .onChange(of:isActive) {
                // A rejected delivery or Turn Off changes the live switch,
                // not the user's pending choices for this same destination.
                if let channel,!isActive,let target,draft.target==target,alerts.rules(channel).target==target {
                    confirm=false
                    draft.enabled=false
                } else {load()}
            }
            .onChange(of:draft) {
                if channel != nil {markPending(dirty)}
                else if dirty {alerts.configure(draft,for:nil)}
            }
    }
    private func levels()->some View {
        ForEach(AlertRules.levels,id:\.self){level in
            Text("\(level)%").tag(level)
        }
    }
    private func delivery(_ result:String)->String {
        switch result {
        case "accepted":return L("服务已受理","Service accepted")
        case "unknown":return L("结果未知，本周期不重发","Unconfirmed · No automatic resend")
        case "limited":return L("服务限流，稍后再试","Service rate limited")
        case "invalid":return L("请重新连接","Reconnect required")
        default:return L("发送失败","Delivery failed")
        }
    }
    private func content(_ now:Date)->some View {
        let items=AlertItem.current(model,now)
        let available=items.filter{$0.value.reset != nil}
        let chosen=available.filter{draft.selected.contains($0.id) && draft.overrides[$0.value.client] != 0}
        let indices=clients.indices.prefix(9)
        let known=indices.filter{i in items.contains{$0.value.client==i}}
        return VStack(alignment:.leading,spacing:10) {
            if alerts.saveFailed {
                Text(L("无法保存对 Mac 提醒规则的更改。请在「手机通知」中重建提醒设置。","Changes to Mac alert rules can’t be saved. Rebuild alert settings under Phone Notifications."))
                    .fixedSize(horizontal:false,vertical:true)
            }
            if let c=channel {
                if model.privacy || !model.quota || model.accounts.requestsPaused || !model.connected {
                    Text(L("手机提醒已暂停，恢复后等待新读数。","Phone alerts paused until a fresh reading is available."))
                }
                if model.refreshPolicy.onlineInterval == nil {
                    Text(L("手动更新额度后才会检查提醒。","Alerts are checked after a manual refresh."))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
                if let result=alerts.ledger(c).outcome,let time=alerts.ledger(c).last {
                    Text(delivery(result)+" · "+menuTime(time,date:true)).font(ToukenType.detail)
                }
                let detailsLabel=L("显示额度详情","Show quota details")
                PreferenceRow(detailsLabel,accessibilityTitle:title+" · "+detailsLabel) {
                    Toggle("",isOn:$draft.details).toggleStyle(.switch)
                }
                if !available.isEmpty {
                    Button(L("选中当前可提醒项","Select eligible quotas")) {
                        draft.selected.formUnion(available.filter{!$0.explicit}.map(\.id))
                    }.buttonStyle(.link).foregroundStyle(model.ui.linkTint)
                    if available.contains(where:{$0.explicit}) {
                        Text(L("按需消费上限和 OpenCode Go 需单独勾选。","Select on-demand limits and OpenCode Go individually.")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    }
                }
                AlertColumns.header
                HStack(spacing:12) {
                    Text(L("默认","Default"))
                    Spacer(minLength:0)
                    Picker("",selection:$draft.level){levels()}
                        .labelsHidden().frame(width:AlertColumns.threshold,alignment:.leading)
                        .accessibilityLabel(title+L(" · 默认提醒比例"," · Default threshold"))
                    Color.clear.frame(width:AlertColumns.enabled,height:1)
                }
            }
            if !known.isEmpty {
                ForEach(known,id:\.self) {i in platform(i,items.filter{$0.value.client==i},now)}
            }
            if let c=channel {
                if dirty && isActive {Text(L("确认前仍按原设置发送。","Current settings apply until you confirm.")).font(ToukenType.detail)}
                HStack {
                    if isActive {
                        Button(L("关闭提醒","Turn Off")) {
                            var rule=alerts.rules(c)
                            rule.enabled=false
                            alerts.configure(rule,for:c)
                        }.controlSize(.small).accessibilityLabel(c.title+L(" · 关闭提醒"," · Turn off alerts"))
                    }
                    Text(L("已选 \(chosen.count) 项","\(chosen.count) selected")).foregroundStyle(Color.previewDetail)
                    Spacer()
                    if dirty {Button(L("取消更改","Cancel Changes")){load()}}
                    Button(isActive ? L("预览更改…","Review Changes…"):L("预览并开启…","Review & Enable…")) {
                        draft.target=target;confirm=true
                    }.disabled(chosen.isEmpty || alerts.saveFailed || connections.inaccessible(c))
                }
            }
        }.sheet(isPresented:$confirm) {review(chosen)}
    }
    private func review(_ chosen:[AlertItem])->some View {
        let time=Date()
        let sample=AllowanceValue(client:2,period:L("周额度","Weekly quota"),remaining:0.04,reset:time+86400,observed:time,minutes:10080,verifiedAccount:true)
        let detail=AlertMessage([AlertItem(value:sample,started:time,explicit:false)],details:true,channel:channel)
        let example=detail.title+"\n"+detail.body
        let simple=AlertMessage([],details:false,channel:channel)
        let others=PhoneChannel.available.filter{$0 != channel && alerts.rules($0).enabled}
        return VStack(alignment:.leading,spacing:14){
            Text(title+" · "+L("确认发送范围","Review delivery")).font(ToukenType.body.weight(.semibold))
            Label(L("示例通知 · 不代表当前额度","Sample alert · Fictional quota"),systemImage:"text.bubble")
                .font(ToukenType.body.weight(.semibold))
            Text(draft.details ? example:simple.title+"\n"+simple.body).preferencesGroup(vertical:10)
            Text(L("仅发送至刚核实的接收端。服务方可看到所选内容，锁屏也可能显示。","Sent to the verified destination. The provider can read these messages, and they may appear on your lock screen."))
            if channel == .wechat {Text(L("服务号卡片显示标题，点开查看正文。","Tap the service account card to read the full message."))}
            ScrollView {
                VStack(alignment:.leading) {ForEach(chosen) { item in
                    Text(item.name+" · \(draft.overrides[item.value.client] ?? draft.level)%")
                }}.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:105)
            let missing=draft.selected.subtracting(chosen.map(\.id))
            if !missing.isEmpty {
                Text(L("保留 \(missing.count) 个暂停项目，仅在原账户和规则重新有效后提醒。","Keeping \(missing.count) paused selections for their original accounts and rules."))
                Button(L("移除暂停项目","Remove Paused Selections")) {draft.selected.subtract(missing)}
            }
            if !others.isEmpty {Text(L("其他已开启渠道可能同步收到提醒 · ","Also enabled · ")+others.map(\.title).joined(separator:", "))}
            HStack {
                Spacer()
                Button(L("返回","Back")){confirm=false}.keyboardShortcut(.cancelAction)
                Button(L("开启此渠道","Enable Channel")){
                    let current=AlertItem.current(model,Date()).filter{$0.value.reset != nil && draft.selected.contains($0.id) && draft.overrides[$0.value.client] != 0}
                    guard Set(current.map(\.id))==Set(chosen.map(\.id)) else {confirm=false;return}
                    draft.enabled=true
                    alerts.configure(draft,for:channel)
                    load()
                }.disabled(chosen.isEmpty || target==nil || target != draft.target || alerts.saveFailed)
                .buttonStyle(.borderedProminent)
            }
        }.font(ToukenType.body).padding(20).frame(width:460)
    }
    private func platform(_ i:Int,_ rows:[AlertItem],_ now:Date)->some View {
        let label=i==5 ? "OpenCode Go":clients[i]
        let available=rows.filter{$0.value.reset != nil}
        return VStack(alignment:.leading,spacing:5) {
            Divider()
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:2) {
                    Text(label)
                    if rows.count==1 {Text(rows[0].value.period).font(ToukenType.detail).foregroundStyle(Color.previewDetail)}
                }
                Spacer(minLength:0)
                if !available.isEmpty {
                    Picker("",selection:Binding(get:{draft.overrides[i] ?? -1},set:{draft.overrides[i]=$0 == -1 ? nil:$0})) {
                        Text(L("跟随默认","Use default")).tag(-1)
                        Text(L("关闭平台","Platform off")).tag(0)
                        levels()
                    }.labelsHidden().frame(width:AlertColumns.threshold,alignment:.leading)
                        .accessibilityLabel(title+" · "+label+L(" · 提醒比例"," · Threshold"))
                    Group {
                        if rows.count==1 {selection(rows[0],now)}
                        else {Color.clear.frame(height:1)}
                    }.frame(width:AlertColumns.enabled,alignment:.trailing)
                }
            }
            ForEach(rows) {item in
                if item.value.reset == nil {
                    Text(item.value.period+L(" · 无重置时间，仅供查看"," · No reset time, view only"))
                        .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                } else if rows.count>1 {
                    HStack {
                        Text(item.value.period).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                        Spacer()
                        selection(item,now)
                    }.padding(.leading,12)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func selection(_ item:AlertItem,_ now:Date)->some View {
        let client=item.value.client
        let optIn=channel != nil || client==5
        let binding=Binding<Bool>(get:{
            draft.overrides[client] != 0 && (optIn ? draft.selected.contains(item.id):!draft.excluded.contains(item.id))
        },set:{on in
            if on {draft.selected.insert(item.id);draft.excluded.remove(item.id)}
            else {draft.selected.remove(item.id);if !optIn {draft.excluded.insert(item.id)}}
        })
        return Toggle("",isOn:binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(draft.overrides[client]==0)
            .accessibilityLabel(title+" · "+item.name)
            .accessibilityHint(quotaLabel(item,now)).help(quotaLabel(item,now))
    }
    private func quotaLabel(_ item:AlertItem,_ now:Date)->String {
        let level=draft.overrides[item.value.client] ?? (channel == nil ? mac.threshold:draft.level)
        let threshold=level>0 ? L("提醒比例 \(level)%","Threshold \(level)%"):L("平台已关闭","Platform off")
        return [title,item.name,QuotaEntry.remainingText(item.value.remaining),threshold,status(item,now)].joined(separator:" · ")
    }
    private func status(_ item:AlertItem,_ now:Date)->String {
        let v=item.value
        let stamp=menuTime(v.observed,date:true)+" · "
        if !isActive {return stamp+L("未开启","Off")}
        let level:Int
        if let c=channel {
            level=alerts.rules(c).threshold(v)
            if let entry=alerts.ledger(c).entries[item.id] {
                switch entry.status {
                case .pending:return stamp+L("发送中","Sending")
                case .unknown:return stamp+delivery("unknown")
                case .accepted:return stamp+delivery("accepted")
                }
            }
        } else {
            level=alerts.macThreshold(v,defaultValue:mac.threshold)
            if mac.hasAlerted(v,at:now){return stamp+L("本周期已提醒","Alerted this cycle")}
        }
        return stamp+(level==0 ? L("未开启","Off"):L("剩余 \(level)% 时提醒","Alert at \(level)% left"))
    }
}
