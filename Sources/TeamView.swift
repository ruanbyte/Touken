import SwiftUI

struct TeamReceipt {
    let title:String?,dates:[String],canResolve:Bool
    init(_ item:TeamReply) {
        dates=item.uncertain ?? []
        canResolve=item.mode?.isEmpty != false
        title=item.sent.map {sent in
            sent==0 ? L("暂无已确认送达的用量","No deliveries confirmed yet"):
                L("累计送达 \(sent.formatted()) 天的用量","Delivered \(sent.formatted()) day\(sent == 1 ? "" : "s") of usage")
        }
    }
}

enum TeamReview {
    static let utc:Calendar={
        var calendar=Calendar(identifier:.gregorian)
        calendar.timeZone=TimeZone(secondsFromGMT:0)!
        return calendar
    }()
    static func offset(_ date:Date,_ days:Int)->Date {
        utc.startOfDay(for:date).addingTimeInterval(Double(days)*86400)
    }
    static func key(_ date:Date)->String {String(date.ISO8601Format().prefix(10))}
    static func midnight(_ day:String?)->Date? {
        guard let day,let value=date(day+"T00:00:00Z"),key(value)==day else {return nil}
        return value
    }
    static func matches(_ reply:TeamReply,_ period:TeamPeriod?)->Bool {
        switch period {
        case nil:return reply.every==nil && reply.resend != true
        case .automatic(let minutes):return reply.every==minutes && reply.resend != true
        case .history(let from,let until,let resend):
            return reply.every==nil && reply.from==from && reply.until==until && (reply.resend==true)==resend
        }
    }
    static let fields=[(L("用量合计","Total tokens"),"ai.total_tokens"),(L("输入","Input"),"ai.input_tokens"),(L("输出","Output"),"ai.output_tokens"),
        (L("缓存读取","Cache reads"),"ai.cache_read_tokens"),(L("缓存写入","Cache writes"),"ai.cache_write_tokens"),(L("未分类","Unclassified"),"ai.unclassified_tokens"),
        (L("用量记录","Usage records"),"ai.record_count"),(L("调用次数","Calls"),"ai.call_count")]
    static func date(_ raw:String?)->Date? {
        guard let raw else {return nil}
        return try? Date(raw,strategy:Date.ISO8601FormatStyle(includingFractionalSeconds:raw.contains(".")))
    }
    static func validURL(_ raw:String)->Bool {
        guard let url=URLComponents(string:raw),let host=url.host,!host.isEmpty,
              url.user==nil,url.password==nil,url.query==nil,url.fragment==nil,
              !raw.contains(where:{$0.isWhitespace || $0=="\\" || $0=="@"}) else {return false}
        #if CANDIDATE_TEST
        if url.scheme=="http" && host=="127.0.0.1" {return true}
        #endif
        return url.scheme=="https"
    }
    static func blocked(_ p:TeamReply,at now:Date,period:TeamPeriod?=nil)->String? {
        if p.incomplete != false {
            let names=(p.incompleteTools ?? []).compactMap{PairProgress.providers[$0]?.rawValue}
            let source=names.isEmpty ? L("部分来源","Some sources"):names.joined(separator:L("、",", "))
            return source+L(" 的记录不完整。请补全后重新预览。"," · Incomplete records. Fill in the gaps and preview again.")
        }
        guard matches(p,period),let first=midnight(p.from),let until=midnight(p.until),
              first<until,first>=offset(now,-180),until<=offset(now,0),let days=p.days else {
            return L("日期或发送方式与选择不符，请重新预览。","The dates or delivery method don’t match your selection. Preview again.")
        }
        if (period==nil || p.every != nil) && (until != offset(now,0) || first != offset(until,-7)) {
            return L("UTC 日期已变化，请重新预览。","A new UTC day has started. Preview again.")
        }
        if let minutes=p.every {
            guard [60,1440].contains(minutes),p.localSources?.isEmpty==false else {return L("请重新核对定时来源和间隔。","Review your sources and schedule again.")}
        } else if days.isEmpty {
            return p.resend==true ? L("所选日期没有可重发的已送达记录。","No previously delivered data to resend for these dates."):L("所选日期没有待发送的记录。","No pending data for these dates.")
        }
        guard days.count<=180,Set(days.map(\.date)).count==days.count,
              days.allSatisfy({day in
                  guard let date=midnight(day.date),date>=first,date<until else {return false}
                  return day.numbers["ai.total_tokens"] != nil && day.numbers["ai.record_count"] != nil &&
                  day.numbers.allSatisfy{entry in entry.value>=0 && fields.contains{$0.1==entry.key}}
              }),let to=p.destination,validURL(to),let issuer=p.issuer,validURL(issuer),
              p.authorization.map(validURL) == true else {return L("未能核对接收方或数据范围，请重新预览。","Can’t verify the recipient or the data to send. Preview again.")}
        return expiration(p,at:now)
    }
    static func expiration(_ p:TeamReply,at now:Date)->String? {
        guard p.confirm?.isEmpty==false,let limit=date(p.expires),limit>now else {return L("本次确认已失效，请重新预览。","This confirmation has expired. Preview again.")}
        return nil
    }
}

struct TeamView:View {
    let tools:[String]
    let run:(TeamCommand)->AsyncStream<TeamReply>
    let stop:()->Void
    let close:()->Void
    var scheduler:TeamSchedule?=nil
    var startSchedule:((String)->Void)?=nil
    var currentTools:(@MainActor ()->[String])?=nil

    private enum Page:Hashable {case home,sources,review,logout,resolve(String)}
    private enum Mode:Hashable {case recent,automatic,history}
    @State private var mode=Mode.recent
    @State private var minutes=60
    @State private var first=TeamReview.offset(.now,-7)
    @State private var last=TeamReview.offset(.now,-1)
    @State private var resend=false
    @State private var confirmedResend=false
    @State private var block:String?
    @State private var page=Page.home
    @State private var status:TeamReply?
    @State private var preview:TeamReply?
    @State private var activity=""
    @State private var task:Task<Void,Never>?
    @State private var closed=false
    @State private var error:String?
    @State private var address=""
    @State private var useFile=false
    @State private var file:SelectedSnapshot?
    @State private var selected=Set<String>()
    @State private var activeSource:PairSource?
    @State private var day:String?
    private var scope:SyncToolScope {SyncToolScope(tools,current:currentTools?())}
    private var available:[String] {scope.tools}
    private var picked:[String] {available.filter{selected.contains($0)}}
    private var endpoint:String {address.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var fileSource:Bool {mode != .automatic && useFile}
    private var canPreview:Bool {fileSource ? file != nil:!picked.isEmpty}
    private var busy:Bool {task != nil}
    private var active:Bool {scheduler?.active==true}
    private var stopping:Bool {scheduler?.stopping==true}
    private var period:TeamPeriod? {
        switch mode {
        case .recent:return nil
        case .automatic:return .automatic(minutes)
        case .history:return .history(from:TeamReview.key(first),until:TeamReview.key(TeamReview.offset(last,1)),resend:resend)
        }
    }
    private var height:CGFloat {
        if active {return 244}
        switch page {
        case .review:return 444
        case .sources:return mode == .history ? 442:386
        default:return 244
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(L("团队同步","Team Sync"),systemImage:"person.2").font(.title2.bold())
                Spacer()
                if active {Text(L("定时发送","Scheduled")).foregroundStyle(Color.previewDetail)}
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if active,let scheduler {
                        scheduleStatus(scheduler)
                    } else if busy {
                        ProgressView(activity).frame(maxWidth:.infinity,minHeight:188)
                        if page == .review {hint(L("停止后请重新查看接收结果。已送达的数据无法收回。","Check the delivery status after stopping. You can’t recall data that’s already arrived."))}
                    } else if let error {
                        Label(L("未完成操作","Action incomplete"),systemImage:"exclamationmark.triangle").font(.headline)
                        Text(error).fixedSize(horizontal:false,vertical:true)
                        if page == .review {hint(L("再次发送前，请先核实接收结果。","Confirm delivery before sending again."))}
                    } else {
                        switch page {
                        case .home:
                            if let message=scheduler?.message {hint(message)}
                            if let status {home(status)}
                        case .sources:sources
                        case .review:if let preview {review(preview)}
                        case .logout:
                            Text(L("退出团队服务？","Sign out of team sync?")).font(.headline)
                            hint(L("将停用本机的团队同步，保留已发送和待核实的日期。已发送的数据无法收回。以后可用原地址重新启用。","This turns off team sync on this Mac. Touken keeps track of delivered and unconfirmed dates. You can reconnect at the same address later. Data already sent can’t be recalled."))
                        case .resolve(let date):
                            Text(L("核实 ","Confirm delivery for ")+date+L("（UTC）的接收结果"," (UTC)")).font(.headline)
                            hint(L("请先向团队管理员确认。标记为已收到会阻止重复发送，标记为未收到会允许再次发送。若仍不确定，请返回并保留待核实状态。","Check with your team admin first. Marking a day as received prevents duplicates. Marking it as missing allows a retry. If you’re unsure, go back and leave it unconfirmed."))
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
            }.frame(height:height).scrollBounceBehavior(.basedOnSize).id(page)
            Divider()
            HStack(spacing:12) {
                Button(busy ? L("停止并关闭","Stop & Close"):(scheduler?.phase ?? .idle).closeLabel){finish()}.keyboardShortcut(.cancelAction)
                    .probedAction("team.close",flag:"TP_TEAM_UI")
                Spacer()
                if active {
                    Button(stopping ? L("正在结束同步…","Stopping sync…"):L("停止定时发送","Stop Schedule")){scheduler?.stop()}
                        .disabled(stopping).accessibilityIdentifier("team.stopSchedule")
                } else if !busy {
                    if error != nil {Button(L("重新查看状态","Check Status")){submit(.status)}}
                    else {actions}
                }
            }.frame(height:32)
        }.padding(22).frame(width:610)
        .interactiveDismissDisabled(busy)
        .onAppear {if status==nil && !closed && !busy && !active {submit(.status)}}
        .onChange(of:active) {
            if !active && !closed {page = .home;submit(.status)}
        }
        .onChange(of:available) {
            guard scope.allows(activeSource) else {finish();return}
            selected.formIntersection(available)
        }
        .onDisappear {if !closed {cancel()}}
    }

    private func cancel() {
        closed=true
        task?.cancel()
        task=nil
        stop()
    }
    private func finish() {
        guard !closed else {return}
        cancel()
        close()
    }
    private func submit(_ command:TeamCommand) {
        guard !closed,!busy,!active else {return}
        error=nil
        switch command {
        case .status:activity=L("正在读取本机状态…","Checking local status…")
        case .setup:activity=L("正在核对服务配置…","Checking service settings…")
        case .preview(let source),.plan(let source,_):
            activeSource=source
            activity=L("正在本机核对用量…","Checking usage on this Mac…")
        case .schedule:return
        case .push:
            guard activeSource != nil else {return}
            activity=L("正在准备登录和发送…","Preparing to sign in and send…")
        case .resolve:activity=L("正在记录接收结果…","Saving delivery status…")
        case .logout:activity=L("正在退出…","Signing out…")
        }
        task=Task { @MainActor in
            guard !Task.isCancelled,!closed else {return}
            guard scope.allows(activeSource) else {finish();return}
            for await reply in run(command) {
                guard !Task.isCancelled,!closed else {return}
                if reply.state=="login" {activity=L("请在浏览器中登录，授权后将发送本次汇总。","Sign in through your browser. Touken will send this summary once you authorize it.");continue}
                task=nil
                preview=nil
                switch reply.state {
                case "idle","status","sent":
                    activeSource=nil
                    status=reply
                    address=reply.url ?? address
                    page = .home
                case "preview":
                    switch command {
                    case .preview,.plan:break
                    default:error=L("未能核对本次操作。","Couldn’t verify this action.");return
                    }
                    block=TeamReview.blocked(reply,at:.now,period:period)
                    if case .tools(let ids)=activeSource,reply.localSources?.sorted() != ids.sorted() {
                        block=L("实际读取的工具与所选范围不符，请重新预览。","The tools scanned don’t match your selection. Preview again.")
                    }
                    confirmedResend=false
                    preview=reply
                    day=reply.days?.first?.date
                    page = .review
                default:
                    activeSource=nil
                    error=reply.message ?? L("未能完成操作。请检查服务地址和本机访问权限。","Couldn’t complete this action. Check the service URL and file permissions on this Mac.")
                }
                return
            }
            guard !Task.isCancelled,!closed else {return}
            task=nil
            preview=nil
            activeSource=nil
            error=L("未收到完整的操作结果。","The service returned an incomplete response.")
        }
    }

    @ViewBuilder private var actions:some View {
        switch page {
        case .home:
            if let status {
                if status.enabled==true {
                    Button(L("退出服务…","Sign Out…")){page = .logout}.accessibilityIdentifier("team.logout")
                    Button(L("刷新","Refresh")){submit(.status)}
                    if (status.uncertain ?? []).isEmpty && status.mode?.isEmpty != false {
                        Button(L("准备发送…","Prepare to Send…")){mode = .recent;resend=false;page = .sources}.buttonStyle(PreviewAction())
                            .probedAction("team.sources",flag:"TP_TEAM_UI")
                    }
                } else {
                    Button(status.url==nil ? L("核对并启用","Verify & Enable"):L("重新启用","Enable Again")){submit(.setup(endpoint))}
                        .disabled(!TeamReview.validURL(endpoint)).buttonStyle(PreviewAction())
                        .accessibilityIdentifier("team.setup")
                }
            }
        case .sources:
            Button(L("返回","Back")){page = .home}
            Button(L("预览每日用量","Preview Daily Usage")){
                let source:PairSource
                if fileSource,let file {source = .file(file.url)}
                else if !fileSource,!picked.isEmpty,picked.count==selected.count {source = .tools(picked)}
                else {return}
                if let period {submit(.plan(source,period))}
                else {submit(.preview(source))}
            }.disabled(!canPreview).buttonStyle(PreviewAction()).probedAction("team.preview",flag:"TP_TEAM_UI")
        case .review:
            Button(L("重新选择","Change Selection")){stop();activeSource=nil;preview=nil;page = .sources}
                .probedAction("team.change",flag:"TP_TEAM_UI")
            if let preview {
                TimelineView(.periodic(from:.now,by:1)) {time in
                    if block==nil && TeamReview.expiration(preview,at:time.date)==nil {
                        Button(preview.every != nil ? L("登录并启用定时发送","Sign In & Schedule"):preview.resend==true ? L("登录并重发","Sign In & Resend"):L("登录并发送一次","Sign In & Send Once")) {
                            guard let current=self.preview,block==nil,TeamReview.expiration(current,at:.now)==nil,
                                  current.resend != true || confirmedResend,!busy,!closed,!active,
                                  let token=current.confirm,let source=activeSource else {return}
                            guard scope.allows(source) else {finish();return}
                            if current.every != nil,let startSchedule {
                                self.preview=nil
                                activeSource=nil
                                page = .home
                                startSchedule(token)
                            } else if current.every==nil {submit(.push(token))}
                        }.disabled((preview.resend==true && !confirmedResend) || (preview.every != nil && startSchedule==nil))
                            .buttonStyle(PreviewAction()).probedAction("team.push",flag:"TP_TEAM_UI")
                    }
                }
            }
        case .resolve(let date):
            Button(L("返回","Back")){page = .home}
            Button(L("确认未收到","Mark as Missing")){submit(.resolve(date,false))}.accessibilityIdentifier("team.missing")
            Button(L("确认已收到","Mark as Received")){submit(.resolve(date,true))}.accessibilityIdentifier("team.received")
        case .logout:
            Button(L("取消","Cancel")){page = .home}
            Button(L("退出服务","Sign Out"),role:.destructive){submit(.logout)}.accessibilityIdentifier("team.exit")
        }
    }

    @ViewBuilder private func scheduleStatus(_ schedule:TeamSchedule)->some View {
        let latest=schedule.latest
        Label(schedule.phase.title,systemImage:schedule.phase == .login ? "safari":"clock")
            .font(.headline).accessibilityIdentifier("team.schedule.state")
        hint(schedule.phase.explanation)
        VStack(alignment:.leading,spacing:8) {
            if let url=schedule.destination {line(L("接收地址","Destination"),url)}
            if let every=schedule.every {line(L("检查间隔","Check for new data"),every==60 ? L("每小时","Hourly"):L("每天","Daily"))}
            line(L("最近送达","Last delivery"),schedule.deliveryText)
            let next=schedule.phase == .enabled ? TeamReview.date(latest?.nextCheck):nil
            line(L("下次检查","Next check"),next.map{localText($0,"yyyy/M/d HH:mm:ss")} ?? "—")
        }.preferencesGroup()
        if let wait=TeamReview.date(latest?.retryAfter),wait>Date() {
            hint(L("团队服务暂时限流，最早可在 ","The team service is rate limiting requests. Try again after ")+localText(wait,"yyyy/M/d HH:mm:ss")+L(" 后重试。","."))
        }
    }
    @ViewBuilder private func home(_ item:TeamReply)->some View {
        if item.enabled != true {
            if let url=item.url {
                Text(L("已停用团队同步","Team sync is off")).font(.headline)
                line(L("原服务","Previous service"),url)
            } else {
                Text(L("连接团队服务","Connect to your team")).font(.headline)
                TextField(L("团队管理员提供的 HTTPS 服务地址","HTTPS URL from your team admin"),text:$address)
                    .textFieldStyle(.roundedBorder).controlSize(.large).accessibilityIdentifier("team.url")
                if !endpoint.isEmpty && !TeamReview.validURL(endpoint) {
                    hint(L("请填写 HTTPS 地址，不含账号、查询参数或片段。","Enter an HTTPS URL without credentials, query parameters, or a fragment."))
                }
            }
            hint(L("请先确认团队支持按日接收用量。启用时只读取团队和登录服务的配置，不会登录或发送用量。","Confirm that your team accepts daily usage summaries. Setup reads the team and sign-in settings only. It won’t sign you in or send usage data."))
        } else {
            recipients(item).frame(maxWidth:.infinity,alignment:.leading).preferencesGroup()
        }
        let receipt=TeamReceipt(item)
        if let title=receipt.title {
            HStack {
                if item.sent==0 {Text(title).font(.headline)}
                else {Label(title,systemImage:"checkmark.circle").font(.headline)}
                Spacer()
                if let date=TeamReview.date(item.lastSync) {hint(L("最近送达 ","Last delivered ")+localText(date,"yyyy/M/d HH:mm"))}
            }
        }
        if item.revocation=="unsupported" || item.revocation=="unconfirmed" {
            hint(L("未确认远端授权是否已撤销，请到登录服务查看并撤销。","Couldn’t confirm that access was revoked. Check the sign-in provider and revoke access there."))
        }
        if let until=TeamReview.date(item.retryAfter),until>Date() {
            hint(L("服务暂时限流，请在 ","The service is rate limiting requests. Preview again after ")+localText(until,"yyyy/M/d HH:mm:ss")+L(" 后重新预览。","."))
        }
        if !receipt.canResolve {
            hint(L("已有同步正在进行或未正常结束。请先停止同步。如已中断，可退出服务后用原地址重新启用。","A sync is running or didn’t stop cleanly. Stop it first. If it was interrupted, sign out and reconnect at the same address."))
        }
        if !receipt.dates.isEmpty {
            Label(L("以下日期的接收结果不明，不会自动重发。","Delivery is unconfirmed for these dates. Touken won’t resend them automatically."),systemImage:"exclamationmark.triangle")
            ForEach(receipt.dates,id:\.self){date in
                HStack {
                    Text(date+"  UTC").monospacedDigit()
                    Spacer()
                    if receipt.canResolve {
                        Button(L("核实结果…","Confirm Delivery…")){page = .resolve(date)}.accessibilityIdentifier("team.resolve."+date)
                    }
                }
            }
        } else if item.enabled==true && receipt.canResolve {
            if item.result=="failed" || item.result?.hasPrefix("HTTP ")==true {hint(L("上次发送未完成，请检查服务状态。","The last delivery didn’t finish. Check the service status."))}
            hint(L("发送前可以预览每天的用量。当天的汇总一旦送达，就不能追加或覆盖。","Preview each day before sending. Once delivered, a daily summary can’t be changed or replaced."))
        }
    }
    private var sources:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker(L("发送方式","Send"),selection:$mode) {
                    Text(L("最近 7 天","Last 7 Days")).tag(Mode.recent)
                    Text(L("定时发送","Scheduled")).tag(Mode.automatic)
                    Text(L("历史日期","Date Range")).tag(Mode.history)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().probedAction("team.period",flag:"TP_TEAM_UI")
                Spacer()
                if mode == .automatic {
                    Picker(L("检查间隔","Check for new data"),selection:$minutes) {
                        Text(L("每小时","Hourly")).tag(60)
                        Text(L("每天","Daily")).tag(1440)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("team.interval")
                } else {
                }
            }
            switch mode {
            case .recent:hint(L("仅发送最近 7 个完整 UTC 日中未送达的用量。","Send only undelivered usage from the last seven full UTC days."))
            case .automatic:
                hint(L("先核对最近 7 个完整 UTC 日，之后在后台重新读取所选工具，发送新结束日期的汇总。","Check the last seven full UTC days, then rescan selected tools in the background and send each day’s summary after midnight UTC."))
            case .history:history
            }
            if fileSource {
                SnapshotPicker(file:$file)
                hint(L("请使用包含当天全部用量的本机快照。不要使用筛选后的导出或多台设备的合计。","Choose a snapshot with all of that day’s usage. Avoid filtered exports or totals from multiple devices."))
            } else {
                if !available.isEmpty {
                    HStack {
                        Text(L("请勾选所有需要计入的工具","Select all tools to include"))
                        Spacer()
                        Button(picked.count==available.count ? L("取消全选","Deselect All"):L("全选","Select All")) {
                            selected=picked.count==available.count ? []:Set(available)
                        }.buttonStyle(.link).probedAction("team.all",flag:"TP_TEAM_UI")
                    }
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:3),spacing:10) {
                        ForEach(available,id:\.self){id in
                            Toggle(PairProgress.providers[id]?.rawValue ?? id,isOn:Binding(
                                get:{selected.contains(id)},set:{if $0 {selected.insert(id)} else {selected.remove(id)}}))
                                .toggleStyle(.checkbox).accessibilityIdentifier("team."+id)
                        }
                    }.preferencesGroup()
                } else {Text(L("暂无可选工具","No tools available"))}
                hint(L("按所选工具的本机日志统计，忽略主窗口筛选。已暂停、未接入或有排除时段的工具不在列表中。","Reads local logs for selected tools, ignoring dashboard filters. Paused or disconnected tools and tools with excluded periods are unavailable."))
            }
            hint(mode == .history && resend ? L("只重发已送达且数字未改变的日期，避免重复计入。","Only resend days with unchanged totals to avoid double counting."):L("同一天送达后不能追加其他工具。预览不会发送用量。","After delivery, you can’t add tools to that day. Previewing won’t send any data."))
        }
    }
    private var history:some View {
        let earliest=TeamReview.offset(.now,-180),yesterday=TeamReview.offset(.now,-1)
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                DatePicker(L("从","From"),selection:$first,in:earliest...yesterday,displayedComponents:.date)
                    .onChange(of:first){if first>last {last=first}}
                DatePicker(L("至","To"),selection:$last,in:earliest...yesterday,displayedComponents:.date)
                    .onChange(of:last){if last<first {first=last}}
                Spacer()
                Text(L("UTC · 含首尾两天","UTC · Both dates included")).foregroundStyle(Color.previewDetail)
            }.datePickerStyle(.field).environment(\.calendar,TeamReview.utc).environment(\.timeZone,TeamReview.utc.timeZone)
            HStack {
                Picker(L("发送范围","Include"),selection:$resend) {
                    Text(L("仅未送达","Unsent Only")).tag(false)
                    Text(L("重发已送达","Resend Delivered")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().probedAction("team.historyMode",flag:"TP_TEAM_UI")
                Spacer()
                hint(L("可选最近 180 个完整 UTC 日","Choose from the last 180 full UTC days"))
            }
        }.preferencesGroup()
    }
    @ViewBuilder private func review(_ item:TeamReply)->some View {
        recipients(item)
        let rows=item.days ?? []
        if let from=item.from,let until=TeamReview.midnight(item.until) {
            let range=from+L(" 至 "," to ")+TeamReview.key(TeamReview.offset(until,-1))+L("（UTC）"," (UTC)")
            Text((item.every != nil ? L("首次检查  ","First check · "):item.resend==true ? L("重发已送达  ","Resend · "):L("仅未送达  ","Unsent only · "))+range).font(.headline)
        }
        if let minutes=item.every {
            let prefix=rows.isEmpty ? L("本次暂无待发记录。","Nothing to send. "):""
            hint(prefix+(minutes==60 ? L("每小时","Hourly"):L("每天","Daily"))+L("在后台重读以下工具并发送新结束的 UTC 日。关闭设置后继续，停止或退出应用后需重新授权。"," · Touken will rescan these tools in the background and send a summary after each UTC day ends. Closing Settings keeps sync running. If you stop sync or quit Touken, you’ll need to authorize it again."))
        }
        if fileSource,let file {SnapshotName(file:file)}
        if let names=item.localSources?.compactMap({PairProgress.providers[$0]?.rawValue}),!names.isEmpty {
            hint(L("本机来源  ","Local sources · ")+names.joined(separator:L("、",", ")))
        }
        TimelineView(.periodic(from:.now,by:1)) {time in
            if let warning=block ?? TeamReview.expiration(item,at:time.date) {
                Label(warning,systemImage:"exclamationmark.triangle").fixedSize(horizontal:false,vertical:true)
            }
        }
        if !rows.isEmpty || item.every != nil {
            hint(L("接收方可识别登录身份，并收到设备编号和每日追踪编号。用量中不含工具名、项目或对话原文。","The recipient can identify your account and receives a device ID and a daily tracking ID. Summaries exclude tool names, projects, and conversation text."))
        }
        if item.resend==true && block==nil {
            Toggle(L("我已确认接收端可按编号去重，或已清空这些日期的数据","I’ve confirmed the destination can skip duplicate IDs or has cleared the data for these dates"),isOn:$confirmedResend)
                .toggleStyle(.checkbox).probedAction("team.acknowledge",flag:"TP_TEAM_UI")
        }
        if !rows.isEmpty {
            Text(L("\(rows.count) 天的用量（UTC）· 选择日期查看明细，合计含缓存读取","\(rows.count) day\(rows.count == 1 ? "" : "s") (UTC) · Select a date for details. Totals include cache reads.")).font(.headline)
            HStack(alignment:.top,spacing:16) {
                List(rows,id:\.date,selection:$day) {row in
                    Text(row.date).monospacedDigit().tag(row.date)
                }.listStyle(.plain).scrollContentBackground(.hidden).frame(width:138,height:160)
                    .accessibilityLabel(L("选择 UTC 日期查看当天明细","Select a UTC date for details"))
                if let row=rows.first(where:{$0.date==day}) ?? rows.first {
                    VStack(spacing:4) {
                        ForEach(TeamReview.fields,id:\.1){label,key in
                            HStack {
                                Text(label)
                                Spacer()
                                Text(row.numbers[key]?.formatted() ?? L("不发送","Omitted")).monospacedDigit()
                            }.accessibilityElement(children:.combine)
                        }
                    }
                }
            }.preferencesGroup()
        }
    }
    private func recipients(_ item:TeamReply)->some View {
        VStack(alignment:.leading,spacing:6) {
            line(L("接收地址","Destination"),item.destination ?? L("未提供","Unavailable"))
            line(L("登录服务","Sign-in service"),item.issuer ?? L("未提供","Unavailable"))
            if let url=item.authorization {line(L("授权地址","Authorization URL"),url)}
        }
    }
    private func line(_ label:String,_ text:String)->some View {
        HStack(alignment:.firstTextBaseline,spacing:12) {
            Text(label).foregroundStyle(Color.previewDetail)
            Text(verbatim:text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func hint(_ text:String)->some View {
        Text(text).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
    }
}
