import SwiftUI
import UsageCore

// Only the renewal rule travels with a selected period. Prices stay in the
// subscription preferences. Always compute the next boundary from the original day.
struct RenewalSchedule:Hashable {
    let month:Int, day:Int, monthly:Bool
    func cycle(on now:Date)->Range<Date>? {
        let c=calendar, today=c.startOfDay(for:now)
        let first=DateComponents(year:c.component(.year,from:today),
                                 month:monthly ? c.component(.month,from:today):month,day:1)
        guard let base=c.date(from:first) else {return nil}
        func boundary(_ offset:Int)->Date? {
            guard let monthStart=c.date(byAdding:.month,value:offset*(monthly ? 1:12),to:base),
                  let last=c.range(of:.day,in:.month,for:monthStart)?.last else {return nil}
            var target=c.dateComponents([.year,.month],from:monthStart)
            target.day=min(day,last)
            return c.date(from:target).map{c.startOfDay(for:$0)}
        }
        guard let current=boundary(0) else {return nil}
        let offset=current<=today ? 0 : -1
        guard let start=boundary(offset),let end=boundary(offset+1),start<=today,today<end else {return nil}
        return start..<end
    }
}

struct SubscriptionSelection {
    let id=UUID()
    let schedule:RenewalSchedule, client:Int, followsToday:Bool
}

struct PeriodRange:Hashable {
    // Retain the civil context of filters kept in navigation history.
    let zone=calendar.timeZone.identifier
    // Persist this mode rather than freezing the number of days on first use.
    static let allTimeIndex=4
    static let last24HoursIndex=5
    static let rollingDuration:TimeInterval=86_400
    var isLast24Hours:Bool {index == Self.last24HoursIndex}
    let rollingOffset:Int
    func sameSelection(as other:Self)->Bool {
        isLast24Hours && other.isLast24Hours ? rollingOffset==other.rollingOffset : self==other
    }
    var isAllTime:Bool {index == Self.allTimeIndex}
    // Validate untrusted layout values before doing calendar arithmetic.
    static func validLength(_ days:Int,through end:Date)->Bool {
        guard days>0,let beginning=calendar.date(from:DateComponents(year:1,month:1,day:1)),
              let limit=calendar.dateComponents([.day],from:beginning,to:end).day else {return false}
        return days<=limit+1
    }
    let index:Int, start:Date, endExclusive:Date, days:Int
    let customDays:Int?
    var isCustom:Bool {customDays != nil}
    var bounds:Range<Date> { start..<endExclusive }
    var lastDay:Date {
        if isLast24Hours {return calendar.startOfDay(for:Date(timeIntervalSinceReferenceDate:endExclusive.timeIntervalSinceReferenceDate.nextDown))}
        return calendar.date(byAdding:.day,value:-1,to:endExclusive)!
    }
    var shortCaption:String {
        if isLast24Hours {return rollingOffset==0 ? RecentRange.last24Hours.localizedTitle:L("24 小时","24 hours")}
        return isAllTime ? L("全部时间","All Time") : isCustom ? L("自选 \(days) 天","Custom · \(AppLanguage.count(String(days),"day"))") : [L("当日","Day"),L("7 天","7 days"),L("30 天","30 days"),L("当年","Year")][index]}
    init(index:Int,end:Date,customDays:Int? = nil,oldestDay:Int=0,rollingOffset:Int=0) {
        let c = calendar, last = c.startOfDay(for:end)
        self.index = index
        self.customDays = index == 2 ? customDays.flatMap{ Self.validLength($0,through:last) ? $0:nil }:nil
        self.rollingOffset = index == Self.last24HoursIndex ? rollingOffset:0
        if index == Self.last24HoursIndex {
            // A capture includes a measurement exactly at its cutoff. Adjacent
            // elapsed-time windows share one exclusive edge, even across DST.
            let cutoff=end.timeIntervalSinceReferenceDate.nextUp
            endExclusive=Date(timeIntervalSinceReferenceDate:cutoff-Double(rollingOffset)*Self.rollingDuration)
            start=endExclusive.addingTimeInterval(-Self.rollingDuration)
            let final=Date(timeIntervalSinceReferenceDate:endExclusive.timeIntervalSinceReferenceDate.nextDown)
            days=1+(c.dateComponents([.day],from:c.startOfDay(for:start),to:c.startOfDay(for:final)).day ?? 0)
            return
        }
        endExclusive = c.date(byAdding:.day,value:1,to:last)!
        switch index {
        case Self.allTimeIndex: start=c.date(byAdding:.day,value:-max(0,oldestDay),to:last)!
        case 3: start=c.dateInterval(of:.year,for:last)!.start
        default: start=c.date(byAdding:.day,value:1-(self.customDays ?? periods[index]),to:last)!
        }
        days = c.dateComponents([.day],from:start,to:endExclusive).day!
    }
    func toolbarCaption(compact:Bool)->String {
        if index==3 {return localText(start,L("yyyy 年","yyyy"))}
        if isLast24Hours {
            let pattern=compact ? "M/d HH:mm":"MM/dd HH:mm"
            let end=Date(timeIntervalSinceReferenceDate:endExclusive.timeIntervalSinceReferenceDate.nextDown)
            return localText(start,pattern)+" – "+localText(end,pattern)
        }
        let template=compact ? "yMd":"yMMMd"
        if days==1 {return usageDate(start,template)}
        let crossesYear = !calendar.isDate(start,equalTo:lastDay,toGranularity:.year)
        let left=usageDate(start,crossesYear ? template:(compact ? "Md":"MMMd"))
        return left+" – "+usageDate(lastDay,template)
    }
    var caption:String {
        if isLast24Hours {return toolbarCaption(compact:false)}
        if index==3 {return usageDate(start,"MMMd")+" – "+usageDate(lastDay,"yMMMd")}
        return days==1 ? usageDate(start,"yMMMEd"):toolbarCaption(compact:false)
    }
}

func usageDateFormatter(_ template:String,calendar c:Calendar=calendar,locale:Locale=AppLanguage.locale)->DateFormatter {
    let formatter=DateFormatter()
    formatter.locale=locale
    formatter.calendar=c
    formatter.timeZone=c.timeZone
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter
}
// The application locale is fixed until relaunch. Keep these hot formats
// immutable and follow system time-zone changes without retaining user data.
private enum RowDateFormats {
    static let day=usageDateFormatter("Md")
    static let yearDay=usageDateFormatter("yMd")
    static let clock:DateFormatter = {
        let f=DateFormatter()
        f.locale=AppLanguage.locale
        f.timeZone = .autoupdatingCurrent
        f.dateFormat="HH:mm"
        return f
    }()
}
func usageDate(_ date:Date,_ template:String)->String {
    switch template {
    case "Md":return RowDateFormats.day.string(from:date)
    case "yMd":return RowDateFormats.yearDay.string(from:date)
    default:return usageDateFormatter(template).string(from:date)
    }
}
func localText(_ d:Date, _ format:String)->String {
    if format=="HH:mm" {return RowDateFormats.clock.string(from:d)}
    let f = DateFormatter()
    f.locale = AppLanguage.locale
    f.dateFormat = format
    return f.string(from:d)
}
// Use the user's region for month/day order, and a compact 24-hour clock for data.
func usageStamp(_ date:Date,reference:Date,includeDay:Bool,includeYear:Bool=false)->String {
    let year=includeYear || !calendar.isDate(date,equalTo:reference,toGranularity:.year)
    let time=localText(date,"HH:mm")
    guard includeDay || year else {return time}
    return usageDate(date,year ? "yMd":"Md")+" "+time
}
extension Event {
    var session:String? {row.sessionKey}
    func amount(net:Bool)->Int? {
        guard row.total >= 0 else {return nil}
        if !net {return row.total}
        guard !row.missing.contains(.read),row.read >= 0,row.read <= row.total else {return nil}
        return row.total-row.read
    }
}
// The same setting applies to all displays and the exported display_tokens column.
// A write is still counted in both modes.
enum UsageBasis {
    static func title(_ net:Bool) -> String { net ? L("不含缓存读取","Exclude cache reads") : L("含缓存读取","Include cache reads") }
    static let help = L("选择「不含缓存读取」时，缓存写入仍计入用量。主窗口和菜单栏会同步切换。","Cache writes still count when you exclude cache reads. This setting applies to both the main window and the menu bar.")
}
struct UsageSum:Equatable {
    private(set) var total = 0, known = 0, count = 0
    var complete:Bool {known == count && count > 0}
    var display:String {known == 0 ? "—" : complete ? short(total) : shortLowerBound(total)}
    var exact:String {
        if count == 0 {return L("无记录","No records")}
        if known == 0 {return L("缺少用量明细","Missing usage details")}
        return complete ? AppLanguage.tokens(total) : L("至少 \(total.formatted()) tokens · \(known)/\(count) 条有明细","At least \(AppLanguage.tokens(total)) · Details for \(known) of \(count)")
    }
    mutating func add(_ value:Int?) {
        count += 1
        if let value {total += value;known += 1}
    }
    init(_ rows:[Event],net:Bool) {
        count = rows.count
        for r in rows {if let n = r.amount(net:net){total += n; known += 1}}
    }
    mutating func merge(_ value:UsageSum) {
        total += value.total
        known += value.known
        count += value.count
    }
    init(totals:RankTotals) {
        count=totals.count
        known=totals.amount.known
        total=totals.amount.value
    }
}
func usagePercent(_ n:Int,_ total:Int)->String {
    guard total>0,n>=0,n<=total else {return "—"}
    if n==0 {return "0%"}
    if n==total {return "100%"}
    let pct = Double(n)/Double(total)*100
    if pct<0.01 {return "<0.01%"}
    if pct>=99.995 {return ">99.99%"}
    return String(format:"%.2f%%",pct)
}

// Absence of a worker marker never establishes a main conversation.
enum AgentRole:String,CaseIterable,Identifiable {
    case main="Codex 主会话",subagent="Codex 子代理",unknown="未识别"
    var localizedTitle:String {
        switch self {
        case .main:return L(rawValue,"Codex main session")
        case .subagent:return L(rawValue,"Codex subagent")
        case .unknown:return L(rawValue,"Unknown")
        }
    }
    var id:Self {self}
    var code:String {
        switch self {case .main:return "main"; case .subagent:return "subagent"; case .unknown:return "unknown"}
    }
    init(_ event:Event) {
        guard let worker=event.row.subagent else {self = .unknown;return}
        self=worker ? .subagent:.main
    }
    var explanation:String {
        switch self {
        case .main:return L("由 Codex 主会话直接发起的调用。","Calls made directly by the main Codex session.")
        case .subagent:return L("由 Codex 子代理自己发起的调用，复制的父会话记录不计入。","Calls made by Codex subagents. Copied records from parent sessions are excluded.")
        case .unknown:return L("包括无法核实归属的 Codex 记录和其他工具的用量。","Includes Codex activity with no verified role and usage from other tools.")
        }
    }
}
struct SelectionScope:Hashable {
    var client:Int?, project:String?, model:String?, session:String?
    var agent:AgentRole?
    // A session chip may contain formatted local times. Its stable tag is
    // still valid after travel, even when the original rows aren't in view.
    private var storedSessionTitle = ""
    private var sessionTitleZone:String?
    var sessionTitle:String {
        get {
            if let session,let sessionTitleZone,sessionTitleZone != calendar.timeZone.identifier {return sessionTag(session)}
            return storedSessionTitle
        }
        set {
            storedSessionTitle=newValue
            sessionTitleZone=newValue.isEmpty ? nil:calendar.timeZone.identifier
        }
    }
    // Session timelines omit archive-page dates. Keep that rule attached to
    // the interval so removing or restoring the chip changes both together.
    struct TimeSelection:Hashable {
        var bounds:Range<Date>
        let title:String, origin:PeriodRange?
        // A click on a pinned report may be in a different zone from its origin.
        let titleZone=calendar.timeZone.identifier
        let loggedOnly:Bool
        func contains(_ event:Event)->Bool {
            (!loggedOnly || !event.row.archiveTime) && bounds.contains(event.row.date)
        }
    }
    var timeSelection:TimeSelection?
    var time:Range<Date>? {
        get {timeSelection?.bounds}
        set {timeSelection=newValue.map{TimeSelection(bounds:$0,title:"",origin:nil,loggedOnly:false)}}
    }
    init(client:Int?=nil,project:String?=nil,model:String?=nil,session:String?=nil,time:Range<Date>?=nil,agent:AgentRole?=nil) {
        self.client=client
        self.project=project
        self.model=model
        self.session=session
        self.agent=agent
        self.time=time
    }
    // A known role is itself a Codex constraint. Unknown spans every tool.
    var roleClient:Int? {
        guard agent == .main || agent == .subagent else {return nil}
        return clients.firstIndex(of:Provider.codex.rawValue)
    }
    var coverageClient:Int? {client ?? roleClient}
    var timeOrigin:PeriodRange? {timeSelection?.origin}
    var timeZoneChanged:Bool {
        guard let origin=timeOrigin else {return false}
        return origin.zone != calendar.timeZone.identifier
    }
    var timeTitle:String {
        guard let selection=timeSelection else {return ""}
        let time=selection.bounds
        let label=selection.titleZone == calendar.timeZone.identifier ? selection.title :
            PeriodComparison.Window(start:time.lowerBound,end:time.upperBound,partial:false).overviewCaption
        return selection.loggedOnly ? label+L(" · 仅实际时间"," · Logged times only") : label
    }
    var conditionCount:Int {
        [client != nil, project != nil, model != nil, session != nil, time != nil, agent != nil].filter{$0}.count
    }
    var active:Bool {conditionCount>0}
    // The tool list drops only its own filter. Text search applies to the list of records.
    func toolCaption(period:PeriodRange,fixed:Bool)->String {
        let label = fixed ? L("固定记录","Pinned records") : time == nil ? period.shortCaption : L("所选时段","Selected period")
        return project != nil || model != nil || session != nil || agent != nil ? label+L(" · 已筛选"," · Filtered") : label
    }
    // Filtering to agents or a particular worker reveals individual threads.
    func presenting(_ event:Event)->Event {
        var e=event
        e.individualThread = agent == .subagent || (session != nil && session==event.session)
        return e
    }
    func contains(_ e:Event)->Bool {
        (client == nil || client == e.client) && (project == nil || project == e.project) &&
        (model == nil || model == e.model) && e.belongs(to:session) &&
        (agent == nil || agent == AgentRole(e)) && (timeSelection?.contains(e) ?? true)
    }
    // Trends and comparisons supply their own dates but must still use
    // the same timestamp evidence as the selected session interval.
    func replacingTimeBounds(_ bounds:Range<Date>)->Self {
        var result=self
        result.timeSelection?.bounds=bounds
        return result
    }
    mutating func toggleTime(_ interval:Range<Date>,title:String,origin:PeriodRange) {
        timeSelection = time == interval ? nil : TimeSelection(bounds:interval,title:title,origin:origin,loggedOnly:false)
    }
    mutating func clearTime() {timeSelection=nil}
}
enum PreviewPage:String, CaseIterable {
    static let sidebarPages:[Self]=[.overview,.model,.project,.sessions,.detection]
    var sidebarPage:Self { self == .activity ? .sessions:self }
    case overview = "用量概览", activity = "活动记录", model = "模型分析", project = "项目分析", sessions = "会话分析", detection = "模型检测"
    var localizedTitle:String {
        switch self {
        case .overview:return L(rawValue,"Overview")
        case .activity:return L("全部记录","All Records")
        case .model:return L(rawValue,"Models")
        case .project:return L(rawValue,"Projects")
        case .sessions:return L(rawValue,"Sessions")
        case .detection:return L(rawValue,"Model Detection")
        }
    }
    var icon:String {
        switch self {
        case .overview:return "chart.bar.fill"
        case .activity:return "clock.arrow.circlepath"
        case .model:return "cube"
        case .project:return "folder"
        case .sessions:return "text.bubble"
        case .detection:return "viewfinder"
        }
    }
}
struct FocusedReport {
    let id = UUID()
    let captured:Date, rows:[Event], bounds:Range<Date>, sourceTitle:String
    // Event times stay fixed. The caption and exported scope must follow the
    // same local clock as the rows, even after refreshing a pinned report.
    var title:String {
        guard period.zone != calendar.timeZone.identifier else {return sourceTitle}
        let tool=client.map{clients[$0]} ?? L("全部工具","All tools")
        let interval=PeriodComparison.Window(start:bounds.lowerBound,end:bounds.upperBound,partial:false).overviewCaption
        var label=tool+" · "+interval
        if let session {label+=L(" · 会话 "," · Session ")+sessionTag(session)}
        switch sessionFilter {
        case .all:break
        case .missing:label+=L(" · 缺少会话信息"," · No session info")
        case .recentUsage:label+=L(" · 有用量的会话"," · Active sessions")
        }
        return label
    }
    let client:Int?, session:String?
    let period:PeriodRange
    enum SessionFilter {
        case all, missing, recentUsage
        func accepts(_ event:Event)->Bool {
            switch self {
            case .all:return true
            case .missing:return event.session == nil
            case .recentUsage:return MenuInsights.qualifies(event)
            }
        }
    }
    let sessionFilter:SessionFilter
    let previous:NavigationState
}
struct PlotCursor:Equatable {
    let heat:Bool
    let interval:Range<Date>
}

struct NavigationState {
    let id=UUID()
    var page:PreviewPage, filter:SelectionScope, search:String, scroll:CGFloat, searchFocused:Bool
    // Use the same fixed civil date as the date picker. A nil anchor follows today.
    let endDay:DateComponents?, period:Int, customDays:Int?
    var rollingOffset:Int=0
    var subscriptionID:UUID?
    var recordID:String? = nil
    var parent:DrillReturn? = nil
    var plotCursor:PlotCursor?
    var activityOrder:ActivityOrder = .latest
    var sessions=SessionListState()

    // The row can move while analysis is open (new records or a basis change).
    // Use the old scroll offset only if the record has left the results.
    func recordTarget(in matches:[Event])->String? {
        guard page == .activity,let recordID,matches.contains(where:{$0.id==recordID}) else {return nil}
        return recordID
    }
}
struct SessionListState {
    var order = UsageOrder.total
    var inputOnly=false
    var limit=30
    var expanded:String? {
        didSet {if expanded != oldValue {hourLimit=6}}
    }
    var hourLimit=6
    var timeline:Range<Date>?
    var recordFocus:String?
}
// A drill-down removes the ranking view. Keep only display choices here,
// never project names, row IDs or a second copy of the active filters.
@Observable final class RankingDisplay {
    var inspection = RankInspection()
    var order = UsageOrder.total
    var expanded = false
    var showsBreakdown = false
}
@Observable final class PreviewUI {
    @ObservationIgnored private let prefs:UserDefaults?
    var accountSelection:Int?
    var lastAccountTool:Int?
    var settingsTab = PreferencePane.general.rawValue
    var pendingPhoneRules=Set<PhoneChannel>()
    var settingsDeparture:SettingsDeparture?
    var openDetectionLibrary=false
    var editingSubscription:Int?
    var reviewingSubscription:Int?
    var managingRates=false
    var showingSpending=false
    var choosingExportProject=false
    var managingPair=false
    var teamClient:TeamClient? {
        didSet {if oldValue !== teamClient {oldValue?.stop()}}
    }
    var comparisonDraft:PeriodRange?
    var comparing=false
    var comparingTasks=false
    var advisingModels=false
    let instructionInspection=InstructionInspection()
    var checkingInstructions=false
    let extensionInspection=ExtensionInspection()
    var checkingExtensions=false
    let gitInspection=GitInspection()
    var checkingGit=false
    var editingSpending=false
    var didEnter = false
    var sessions=SessionListState()
    var sessionOrder:UsageOrder {get {sessions.order} set {sessions.order=newValue}}
    var activityOrder = ActivityOrder.latest
    let projectRanking = RankingDisplay()
    let modelRanking = RankingDisplay()
    var sessionLimit:Int {get {sessions.limit} set {sessions.limit=newValue}}
    var expandedSession:String? {get {sessions.expanded} set {sessions.expanded=newValue}}
    var drillBack:DrillReturn?
    var markedRecord:String?
    // The sheet and external navigation observe the same selected event.
    // A record remains read-only and does not count as an unsaved editor.
    var recordDetail:Event? {
        didSet {if recordDetail != nil {cancelPendingPage()}}
    }
    var page:PreviewPage = .overview {
        didSet {
            // A direct navigation (Find, drill-down or Back) supersedes a click.
            cancelPendingPage()
        }
    }
    private var pendingPage:PreviewPage?
    @ObservationIgnored private var pageTask:Task<Void,Never>?
    var selectedPage:PreviewPage {pendingPage ?? page}

    func cancelPendingPage() {
        guard pendingPage != nil else {return}
        pageTask?.cancel()
        pageTask=nil
        pendingPage=nil
    }

    @MainActor func selectPage(_ destination:PreviewPage, commit:@escaping @MainActor ()->Void) {
        cancelPendingPage()
        guard destination != page else {return}
        pendingPage=destination
        // Let the sidebar or segmented control draw the selection for one
        // frame before laying out thousands of records on the main thread.
        pageTask=Task { @MainActor in
            do {try await Task.sleep(for:.milliseconds(16))} catch {return}
            guard !Task.isCancelled, pendingPage==destination else {return}
            pageTask=nil
            pendingPage=nil
            commit()
        }
    }
    // Only a temporary tool filter can suspend a cycle. An explicit stop,
    // a date selection or opening another cycle invalidates it for every visit.
    @ObservationIgnored private(set) var suspendedSubscription:SubscriptionSelection?
    var subscription:SubscriptionSelection? {
        didSet {suspendedSubscription=nil}
    }
    var filter = SelectionScope() {
        didSet {
            // A fixed menu report owns a temporary filter. Keep the original
            // subscription on return, but detach on an explicit tool change.
            if report == nil,let subscription,filter.client != subscription.client {
                self.subscription=nil
                if drillBack != nil {suspendedSubscription=subscription}
            }
        }
    }
    var reportChanged = false
    var report:FocusedReport? {didSet {reportChanged = false}}
    @ObservationIgnored var scroll:CGFloat = 0
    @ObservationIgnored var searchFocused = false
    var pendingReturn:NavigationState?
    var pendingPlot:PlotCursor?
    // Local view preference only. Preserve the chosen representation on drill-back.
    var overviewCalendar=false
    var pricingRevision = 0
    var privacyEpoch = 0
    var net:Bool {didSet{prefs?.set(net,forKey:"excludeCacheRead")}}
    var ring:Bool {didSet{prefs?.set(ring,forKey:"modelRing")}}
    var quotaRings:Bool {didSet{prefs?.set(quotaRings,forKey:"quotaRings")}}
    var reduce:Bool {didSet{prefs?.set(reduce,forKey:"reduceMotion")}}
    var language:AppLanguage {
        didSet {if let prefs,language != oldValue {language.save(in:prefs)}}
    }
    var appearance:Int {didSet{prefs?.set(appearance,forKey:"appearanceMode")}}
    var tone:Int {didSet{prefs?.set(tone,forKey:"tintMode")}}
    var hue:Double {didSet{prefs?.set(hue,forKey:"hue")}}
    var floatingQuota:Bool {didSet{prefs?.set(floatingQuota,forKey:"showFloatingQuota")}}
    var barStyle:Int {didSet{prefs?.set(barStyle,forKey:"barStyle")}}
    // No preference follows all connected tools. An explicitly empty list
    // means the user wants only the All and More controls.
    private(set) var savedMenuSlots:[Int]?
    var slots:[Int] {
        get {savedMenuSlots ?? []}
        set {
            var ids=[Int]()
            for i in newValue where clients.indices.contains(i) && !ids.contains(i) {ids.append(i)}
            savedMenuSlots=ids
            prefs?.set(ids.map{clients[$0]},forKey:"toolSlots")
        }
    }
    func followConnectedMenuTools() {
        savedMenuSlots=nil
        prefs?.removeObject(forKey:"toolSlots")
    }
    init(_ store:UserDefaults?) {
        prefs = store
        net = store?.bool(forKey:"excludeCacheRead") ?? false
        ring = store?.bool(forKey:"modelRing") ?? false
        quotaRings = store?.object(forKey:"quotaRings") as? Bool ?? true
        reduce = store?.bool(forKey:"reduceMotion") ?? false
        language = store === UserDefaults.standard ? AppLanguage.startupSelection : .system
        appearance = store?.integer(forKey:"appearanceMode") ?? 0
        tone = store?.integer(forKey:"tintMode") ?? 0
        let savedHue = store?.object(forKey:"hue") as? Double ?? 167
        hue = (0...359).contains(savedHue) ? savedHue : 167
        floatingQuota = store?.bool(forKey:"showFloatingQuota") ?? false
        let saved = store?.object(forKey:"barStyle") as? Int ?? 4
        barStyle = MenuLabel.options.indices.contains(saved) ? saved:4
        if let keys=store?.stringArray(forKey:"toolSlots") {
            var ids=[Int]()
            for key in keys {
                if let i=clients.firstIndex(of:key),!ids.contains(i) {ids.append(i)}
            }
            savedMenuSlots=ids
        }
    }
    var basis:String { UsageBasis.title(net) }
    var scheme:ColorScheme? {appearance == 1 ? .light : appearance == 2 ? .dark : nil}
    var tint:Color {
        if tone == 0 {return .primary}
        if tone == 5 {return .adaptive(0x616975,0xc2c8d2)}
        if tone == 3 || tone == 4 {
            // Preserve contrast on black and white backgrounds, including system appearance switches.
            let black=tone==3
            return Color(nsColor:NSColor(name:nil) { appearance in
                let dark=appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                return NSColor(white:black ? (dark ? 0.68:0) : (dark ? 1:0.41),alpha:1)
            })
        }
        if tone == 1 {return Color(nsColor:.controlAccentColor)}
        let value = hue/360
        return Color(nsColor:NSColor(name:nil) { appearance in
            let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let brightHue = value > 0.11 && value < 0.51
            return NSColor(hue:value,saturation:dark ? 0.53:0.78,brightness:dark ? 0.96 : (brightHue ? 0.46:0.73),alpha:1)
        })
    }
    func discardSensitive() {
        recordDetail=nil
        projectRanking.inspection=RankInspection()
        modelRanking.inspection=RankInspection()
        sessions.recordFocus=nil
        choosingExportProject=false
        managingPair=false
        teamClient=nil
        checkingInstructions=false
        instructionInspection.clear()
        checkingExtensions=false
        extensionInspection.clear()
        checkingGit=false
        gitInspection.clear()
        comparingTasks=false
        advisingModels=false
        activityOrder = .latest
        privacyEpoch += 1
        suspendedSubscription=nil
        projectRanking.expanded=false; modelRanking.expanded=false
        drillBack=nil; markedRecord=nil; expandedSession=nil; sessions.inputOnly=false
        if let report {page = report.previous.page; filter = report.previous.filter}
        report = nil; scroll = 0; pendingReturn = nil; pendingPlot=nil; searchFocused = false
    }
}

struct AllowanceValue {
    var alertID = ""
    // Only a local row number, never a binding or workspace identifier,
    // can enter SwiftUI scroll targets and accessibility identifiers.
    private var baseKey:String {"\(client)-\(minutes)-\(period)"}
    var key:String {occurrence==0 ? baseKey:baseKey+"-\(occurrence)"}
    var occurrence=0
    let client:Int,period:String,remaining:Double,reset:Date?,observed:Date,minutes:Int
    let verifiedAccount:Bool
}

// A provider's account/workspace binding and meter identify one allowance.
// An app name, a local subscription selection or a matching percentage never
// proves that two clients have the same entitlement.
struct VerifiedAllowance {
    struct Source {
        let issuer:SubscriptionTool
        let client:Int
        let state:OnlineState
        init(_ issuer:SubscriptionTool,state:OnlineState,client:Int?=nil) {
            self.issuer=issuer;self.state=state;self.client=client ?? issuer.id
        }
    }
    struct Key:Hashable {
        let issuer:SubscriptionTool,account:String,meter:OnlineWindow.Meter
    }
    let key:Key
    private(set) var value:AllowanceValue

    // Resolve ties and freshness before applying the display filter. A newer
    // reset or conflicting observation must never uncover an old balance.
    static func current(_ sources:[Source],at date:Date,client:Int?=nil)->[Self] {
        struct Sample {
            let client:Int,observed:Date,window:OnlineWindow
        }
        var samples=[Key:[Sample]]()
        for source in sources {
            let state=source.state
            guard state.verifiedAccount,let account=state.identity,
                  let report=state.activeReply(at:date) else {continue}
            for w in report.windows {
                let key=Key(issuer:source.issuer,account:account,meter:w.meter)
                samples[key,default:[]].append(Sample(client:source.client,observed:report.observed,window:w))
            }
        }
        var result=[Self]()
        func latest(_ rows:[Sample])->Sample? {
            guard let time=rows.map(\.observed).max() else {return nil}
            let ties=rows.filter{$0.observed==time}
            guard let chosen=ties.min(by:{($0.client,$0.window.label)<($1.client,$1.window.label)}),
                  chosen.window.current(observed:time,at:date),
                  ties.allSatisfy({$0.window.remaining==chosen.window.remaining && $0.window.reset==chosen.window.reset})
            else {return nil}
            return chosen
        }
        for (key,rows) in samples {
            guard let best=latest(rows) else {continue}
            let w=best.window
            // A fresher reading from another client does not restore expired
            // membership. Check each client's most recent proof independently.
            let members=Dictionary(grouping:rows,by:\.client).values.compactMap(latest).map(\.client)
            guard let display=members.filter({client==nil || client==$0}).min() else {continue}
            var value=AllowanceValue(client:display,period:w.label,remaining:w.remaining,reset:w.reset,
                                     observed:best.observed,minutes:w.minutes,verifiedAccount:true)
            value.alertID=alertDigest(key.issuer.executable,key.account,key.meter.identifier)
            result.append(Self(key:key,value:value))
        }
        result.sort {
            let a=$0.value,b=$1.value
            if a.remaining != b.remaining {return a.remaining < b.remaining}
            if a.reset != b.reset {return (a.reset ?? .distantFuture)<(b.reset ?? .distantFuture)}
            if a.client != b.client {return a.client < b.client}
            if a.minutes != b.minutes {return a.minutes < b.minutes}
            if a.period != b.period {return a.period < b.period}
            return ($0.key.issuer.id,$0.key.account,$0.key.meter.identifier) <
                   ($1.key.issuer.id,$1.key.account,$1.key.meter.identifier)
        }
        var identifiers=Set<String>()
        for i in result.indices {
            while !identifiers.insert(result[i].value.key).inserted {result[i].value.occurrence+=1}
        }
        return result
    }
}
enum ToolScopeNotice:String {
    case outside="范围外", restricted="读取受限", missingDetails="缺少明细", unavailable="用量待核实"
    var localizedTitle:String {
        switch self {
        case .outside:return L(rawValue,"Out of range")
        case .restricted:return L(rawValue,"Access restricted")
        case .missingDetails:return L(rawValue,"No details")
        case .unavailable:return L(rawValue,"Unverified")
        }
    }
    var explanation:String {
        switch self {
        case .outside:return L("不在当前固定记录范围内","Outside the pinned selection")
        case .restricted:return L("读取受限，无法确认此范围是否有记录","Access is restricted. Records in this range can’t be verified.")
        case .missingDetails:return L("已找到本机记录，但未获取到用量明细","Local records found without usage details")
        case .unavailable:return L("暂时无法确认本机用量，请查看「工具与账户」","Can’t verify local usage. See Tools & Accounts.")
        }
    }
}
extension Model {
    func toolScopeNotice(for tool:Int,amount:UsageSum?)->ToolScopeNotice? {
        if let fixed=ui.report?.client,fixed != tool {return .outside}
        guard amount?.count == 0,snapshot.readings.indices.contains(tool) else {return nil}
        let reading=snapshot.readings[tool]
        guard reading.unavailable && !reading.absent && !reading.paused else {return nil}
        if reading.missingUsageDetails {return .missingDetails}
        return reading.issues.contains("inaccessible") ? .restricted:.unavailable
    }
    // Only an official live response may be displayed. A local usage log
    // cannot establish who owns a balance, even just after it was written.
    func quotaDetails(at date:Date,tool:SubscriptionTool)->[AllowanceValue] {
        guard quota,!accounts.requestsPaused else {return []}
        let state=accounts.state(tool)
        if state.verifiedAccount {return allowances(at:date,client:tool.id)}
        guard let report=state.reply else {return []}
        return state.validWindows(date).map { window in
            AllowanceValue(client:tool.id,period:window.label,remaining:window.remaining,
                           reset:window.reset,observed:report.observed,minutes:window.minutes,
                           verifiedAccount:state.verifiedAccount)
        }
    }
    // The overview, menu and forecasts all require a matching account.
    func verifiedAllowances(at date:Date,client:Int?=nil)->[VerifiedAllowance] {
        guard quota,!accounts.requestsPaused else {return []}
        let sources=SubscriptionTool.allCases.map { VerifiedAllowance.Source($0,state:accounts.state($0)) }
        return VerifiedAllowance.current(sources,at:date,client:client)
    }
    func allowances(at date:Date,client:Int?)->[AllowanceValue] {
        verifiedAllowances(at:date,client:client).map(\.value)
    }
    func quotaSource(_ i:Int)->String {
        if let t=SubscriptionTool(rawValue:i),accounts.state(t).enabled {
            return L("来自 ","From ")+t.host + (accounts.state(t).verifiedAccount ? L(" · 已核对账户"," · Verified account"):L(" · 账户未核实"," · Unverified account"))
        }
        return L("未连接官方额度","No provider connected")
    }
    var quotaTools:[Int] {
        Array(Set(availableTools + SubscriptionTool.allCases.filter {
            let s=accounts.state($0)
            return s.enabled || s.path != nil
        }.map(\.id) + ProviderAccess.Service.allCases.filter{accounts.providers.state($0).connected}.map(\.client))).sorted()
    }
    func quotaHint(_ i:Int,_ now:Date)->String {
        if i == GuidedTool.claude.rawValue {return L("状态栏额度仅在工具详情中显示","Status line quotas appear only in tool details")}
        if let service=ProviderAccess.Service(client:i) {
            return accounts.providers.state(service).connected ? service.heading:L("单独连接"+service.heading,"Connect "+service.heading+" separately")
        }
        if i==GuidedTool.cline.rawValue || i==GuidedTool.legacy.rawValue {return L("在工具中查看","Check in the tool")}
        guard let t=SubscriptionTool(rawValue:i) else {return L("仅统计本机用量","Local usage only")}
        let s=accounts.state(t)
        if s.canOffer {return L("启用在线查询","Enable Online Checks")}
        return s.status(now)
    }
    var subscriptionLabel:String? {
        guard !privacy,ui.report==nil,let selection=ui.subscription else {return nil}
        return selection.followsToday ? L("本期订阅","Current billing cycle"):L("往期订阅","Past billing cycle")
    }
    func stopFollowingSubscription() { ui.subscription=nil }

    var periodRange:PeriodRange {
        if period==PeriodRange.last24HoursIndex {
            return PeriodRange(index:period,end:snapshot.captured,rollingOffset:offset)
        }
        return PeriodRange(index:period,end:calendar.date(byAdding:.day,value:-offset,to:snapshot.captured)!,customDays:customDays,oldestDay:snapshot.oldestDay)
    }
    var usageBounds:Range<Date> {
        let window = ui.report?.bounds ?? periodRange.bounds
        return ui.filter.time?.clamped(to:window) ?? window
    }
    var selectionHasExclusions:Bool {hasExclusions(in:usageBounds)}
    private func hasExclusions(in bounds:Range<Date>)->Bool {
        guard !rules.exclusions.isEmpty else {return false}
        guard !bounds.isEmpty else {return false}
        let selected=matchingUsageTools
        return rules.exclusions.contains { rule in
            rule.coverageStart<bounds.upperBound && rule.end>bounds.lowerBound &&
            selected.contains { rule.tool==nil || rule.tool==clients[$0] }
        }
    }
    private var selectedCoverage:(tools:[Int], bounds:Range<Date>) {
        let bounds = usageBounds
        let client=ui.filter.coverageClient ?? ui.report?.client
        let matching=ui.page == .activity && (!search.isEmpty || ui.filter.agent != nil) ? matchingUsageTools:nil
        let tools=coverageTools(client:client,bounds:bounds).filter { matching?.contains($0) ?? true }
        return (tools,bounds)
    }
    var sourceIncomplete:Bool { !selectedCoverage.tools.isEmpty }
    var hasUndatedWarnings:Bool {
        selectedCoverage.tools.contains { i in
            let r=snapshot.readings[i]
            return r.archiveWarnings == nil && (r.uncertain>r.pendingFiles || r.issues.contains("invalid"))
        }
    }
    var usageCoverageNotes:[(tool:Int,detail:String)] {
        let selection=selectedCoverage
        return selection.tools.map { ($0,snapshot.readings[$0].coverageDetail(in:selection.bounds)) }
    }
    func usageCoverageNotes(client:Int?,bounds:Range<Date>)->[(tool:Int,detail:String)] {
        coverageTools(client:client,bounds:bounds).map { ($0,snapshot.readings[$0].coverageDetail(in:bounds)) }
    }
    // Keep the attribution of missing history when comparing or exporting
    // multiple tools. A gap in one reader shouldn't disqualify another.
    func analysisGaps(in range:Range<Date>,includingPaused:Bool=true)->Set<Int> {
        guard !range.isEmpty else {return []}
        return Set(clients.indices.filter { i in
            hasCoverageGap(i,in:range,strict:true) || (includingPaused && paused.contains(clients[i])) ||
            rules.exclusions.contains {
                ($0.tool==nil || $0.tool==clients[i]) && $0.coverageStart<range.upperBound && $0.end>range.lowerBound
            }
        })
    }
    func sourceIncomplete(client:Int?,bounds:Range<Date>)->Bool {
        !coverageTools(client:client,bounds:bounds).isEmpty
    }
    // Export retains a stricter interval than the interactive display. Surface
    // each reason independently so a user exclusion never masks a failed scan.
    func exportCoverageExplanation(_ gaps:Set<Int>,in range:Range<Date>?=nil)->String {
        guard !gaps.isEmpty else {return ""}
        var notes=[String]()
        let bounds=range ?? usageBounds
        if hasExclusions(in:bounds) {notes.append(L("已排除你指定的时段。","Your excluded intervals are omitted."))}
        if gaps.contains(where:{sync.unverified.contains(clients[$0])}) {
            notes.append(L("部分工具的本机历史尚未核实，仅导出已保存的记录。","Some local history is unverified. Only saved records are included."))
        }
        if gaps.contains(where:{paused.contains(clients[$0])}) {
            notes.append(L("已暂停的工具仅含保留记录。","Paused tools include retained records only."))
        }
        let missing=gaps.filter {hasCoverageGap($0,in:bounds,strict:true)}
        let archives=missing.filter {i in
            let r=snapshot.readings[i]
            return !r.archiveDiagnostics.isEmpty || r.archiveWarnings != nil || r.recoveryUnverified
        }
        if !archives.isEmpty {notes.append(L("历史归档待核实，仅导出已读记录。","Historical archives are unverified. Only readable records are included."))}
        if notes.isEmpty || missing.contains(where:{!archives.contains($0) || snapshot.readings[$0].unavailable}) {
            notes.append(ActivityExport.coverageNotice(incomplete:true).trimmingCharacters(in:.newlines))
        }
        return notes.joined(separator:" ")+"\n"
    }
    private func coverageTools(client:Int?,bounds:Range<Date>)->[Int] {
        guard !bounds.isEmpty else {return []}
        return snapshot.readings.indices.filter { i in
            (client == nil ? !isUsagePlaceholder(i) : client == i) && hasCoverageGap(i,in:bounds)
        }
    }
    private func hasCoverageGap(_ i:Int,in bounds:Range<Date>,strict:Bool=false)->Bool {
        guard snapshot.readings.indices.contains(i) else {return false}
        let r=snapshot.readings[i]
        if r.paused || r.absent {return false}
        // Pending dates bound only the confirmed missing-parent subset.
        // Independent warnings need their own scanner evidence.
        var pending=false
        if r.pendingRows > 0 {
            guard let first=r.pendingFrom,let last=r.pendingThrough,first<=last else {return true}
            pending = first<bounds.upperBound && last>=bounds.lowerBound
        }
        if i == 0, !r.recoveryUnverified, !r.unavailable, r.conflicts == 0, r.overlaps == 0,
           !strict || !r.archiveDiagnostics.contains(where:{$0.reason == .review}),
           let span = r.archiveWarnings,
           r.issues.allSatisfy({ ["invalid","ancestry","missingCache"].contains($0) }) {
            // The scanner only publishes the envelope if every gap is dated.
            // A pair of archives on Monday and Friday does not affect Wednesday.
            // Export and team analyses retain their conservative envelope.
            if !strict, !r.archiveDiagnostics.isEmpty, r.archiveDiagnostics.allSatisfy({$0.span != nil}) {
                return r.archiveDiagnostics.contains {$0.mayAffect(bounds)}
            }
            if span.upperBound < bounds.lowerBound || span.lowerBound >= bounds.upperBound {return pending}
        }
        let datedFiles = r.pendingRows > 0 ? r.pendingFiles : 0
        return pending || r.recoveryUnverified || r.unavailable || r.skipped+r.conflicts+r.overlaps>0 || r.uncertain>datedFiles ||
            r.issues.contains(where:{ !["absent","missingCache"].contains($0) })
    }
    func selectTool(_ client:Int) { ui.filter.client = ui.filter.client == client ? nil:client }
    func selectModel(_ key:String) { ui.filter.model = ui.filter.model == key ? nil:key }
    func selectAgent(_ role:AgentRole) {ui.filter.agent = ui.filter.agent == role ? nil:role}
    func selectProject(_ key:String) { ui.filter.project = ui.filter.project == key ? nil:key }
    func selectTime(_ interval:Range<Date>,title:String) {
        let origin = ui.report?.period ?? periodRange
        ui.filter.toggleTime(interval,title:title,origin:origin)
    }
    var needsTimeReturn:Bool {
        guard ui.report == nil, let time = ui.filter.time else {return false}
        let range = periodRange
        // A re-zoned day may extend into tomorrow. The date picker stops at
        // the capture day. Keep the original filter for later captures.
        let available=calendar.dateInterval(of:.day,for:snapshot.captured)?.end ?? time.upperBound
        return time.lowerBound < available &&
            (time.lowerBound < range.start || min(time.upperBound,available) > range.endExclusive)
    }
    func restoreSelectedTime() {
        guard needsTimeReturn, let time = ui.filter.time else {return}
        // A monthly bar, a calendar cell and an hour can all share the same
        // lower bound. Restore the parent window, including its original end.
        let origin = ui.filter.timeOrigin
        if origin?.isLast24Hours == true || ui.filter.timeZoneChanged {
            // A rolling or re-zoned selection can fall outside its original
            // calendar day. Restore the local dates containing the exact range.
            let last=Date(timeIntervalSinceReferenceDate:time.upperBound.timeIntervalSinceReferenceDate.nextDown)
            _=showInterval(from:time.lowerBound,through:last)
            return
        }
        let last = (origin?.endExclusive ?? time.upperBound).addingTimeInterval(-1)
        let index = origin?.index ?? (calendar.isDate(time.lowerBound,inSameDayAs:last) ? 0:3)
        let off = calendar.dateComponents([.day],from:calendar.startOfDay(for:last),
                                          to:calendar.startOfDay(for:snapshot.captured)).day ?? 0
        range(index,max(0,off),customDays:origin?.customDays)
    }
    func selectSession(_ key:String,title:String){
        ui.filter.session = ui.filter.session == key ? nil:key
        ui.filter.sessionTitle = ui.filter.session == nil ? "":title
    }
    func jump(rows:[Event],bounds:Range<Date>,client:Int?,title:String,session:String? = nil,captured:Date? = nil,
              origin:PeriodRange? = nil,sessionFilter:FocusedReport.SessionFilter = .all) {
        let previous = ui.report?.previous ?? navigationOrigin
        ui.drillBack=nil; ui.markedRecord=nil
        let reportPeriod = origin ?? PeriodRange(index:0,end:bounds.upperBound.addingTimeInterval(-1))
        ui.report = FocusedReport(captured:captured ?? snapshot.captured,rows:sessionFilter == .all ? rows:rows.filter(sessionFilter.accepts),
                                  bounds:bounds,sourceTitle:title,client:client,session:session,period:reportPeriod,
                                  sessionFilter:sessionFilter,previous:previous)
        // A pinned list owns its own filters. The previous list, including its
        // expansion and order, was captured before clearing anything above.
        ui.sessions = SessionListState()
        ui.page = .activity; ui.filter = SelectionScope()
        search = ""; ui.scroll = 0; ui.pendingReturn = nil; detailID = nil; settings = false
    }
    func revealRecentUsage(_ d:MenuDataset) {
        let q=d.query
        let bounds=d.insights.recentBounds
        let name=q.client.map{clients[$0]} ?? L("全部工具","All tools")
        jump(rows:d.insights.recent,bounds:bounds,client:q.client,
             title:name+" · "+activityTimes(bounds.lowerBound,q.capture,includeDate:true)+L(" 有用量的会话"," active sessions"),
             captured:q.capture,origin:d.period,sessionFilter:.recentUsage)
        ui.page = .sessions
    }
    func returnFromReport() {
        guard let old = ui.report?.previous else {return}
        ui.report = nil
        let c=calendar
        let today=c.startOfDay(for:snapshot.captured)
        let end=old.endDay.flatMap{c.date(from:$0)} ?? today
        let delta=c.dateComponents([.day],from:end,to:today).day ?? 0
        // A menu detour doesn't replace the dates of a suspended cycle.
        if ui.subscription == nil,ui.suspendedSubscription == nil || periodRange != PeriodRange(index:old.period,end:end,customDays:old.customDays) {
            range(old.period,old.period == PeriodRange.last24HoursIndex ? old.rollingOffset:max(0,delta),customDays:old.customDays)
        }
        restoreNavigation(old)
    }
}
extension Model {
    func updateReport(_ old:FocusedReport) {
        let frozen = snapshot
        Task { @MainActor in
            let rows = await Task.detached {
                old.candidates(in:frozen).filter{old.includes($0,at:frozen.captured)}
            }.value
            guard ui.report?.id == old.id else {return}
            ui.drillBack=nil; ui.markedRecord=nil; ui.pendingReturn=nil
            ui.report = FocusedReport(captured:frozen.captured,rows:rows,bounds:old.bounds,sourceTitle:old.sourceTitle,client:old.client,
                                      session:old.session,period:old.period,sessionFilter:old.sessionFilter,previous:old.previous)
        }
    }
}

extension Snapshot {
    // A slightly fast source clock can put rows ahead of the capture time.
    // Invalidate cached results exactly when those rows become eligible, even
    // if there was no append. Today's slice is sorted newest first and shared.
    var futureRowCount:Int {futureRowCount(at:captured)}
    func futureRowCount(at cutoff:Date)->Int {
        let rows = slice(0,1)
        guard let first = rows.first, first.row.date > cutoff else {return 0}
        var low = 1, high = rows.count
        while low < high {
            let mid = low + (high-low)/2
            if rows[mid].row.date > cutoff {low = mid+1} else {high = mid}
        }
        return low
    }
}

struct ReportCheck:Hashable {
    let id:UUID?
    let revisions:[UUID]
    let day:Date?, futureRows:Int
    init(_ model:Model) {
        id=model.ui.report?.id
        day = id == nil ? nil : calendar.startOfDay(for:model.snapshot.captured)
        futureRows = id == nil ? 0 : model.snapshot.futureRowCount
        revisions=id==nil ? [] : model.snapshot.readings.map(\.revision)
    }
}
private extension MeasureRow {
    // A rescan can refine the same charge without changing its ID or total.
    // Compare only evidence used by this report, its estimates and exports.
    func matchesReportRow(_ other:MeasureRow)->Bool {
        guard id==other.id, date==other.date, origin.key==other.origin.key,
              (displayGroup==nil)==(other.displayGroup==nil), model==other.model, sessionKey==other.sessionKey, sessionRoot==other.sessionRoot,
              total==other.total, read==other.read, write==other.write, output==other.output, missing==other.missing,
              archiveTime==other.archiveTime, cumulative==other.cumulative, primaryCall==other.primaryCall,
              subagent==other.subagent, claudeSidechain==other.claudeSidechain,
              billingRoute==other.billingRoute, pricingSpeed==other.pricingSpeed, hourWrite==other.hourWrite
        else {return false}
        return turnEvidence==other.turnEvidence
    }
}
extension FocusedReport {
    // Menu and snapshot preserve the same date/ID order. A correction or
    // removal is just as important as an append, even when IDs are stable.
    func hasChanges(in frozen:Snapshot) -> Bool {
        var index = 0
        for event in candidates(in:frozen) {
            if Task.isCancelled {return false}
            guard includes(event,at:frozen.captured) else {continue}
            guard index < rows.count else {return true}
            let old = rows[index]
            guard old.client==event.client, old.row.matchesReportRow(event.row) else {return true}
            index += 1
        }
        return index != rows.count
    }
    func candidates(in frozen:Snapshot) -> [Event] {
        let c=calendar, day=c.startOfDay(for:frozen.captured)
        let last=Date(timeIntervalSinceReferenceDate:bounds.upperBound.timeIntervalSinceReferenceDate.nextDown)
        let a=c.dateComponents([.day],from:c.startOfDay(for:last),to:day).day ?? 0
        let b=c.dateComponents([.day],from:c.startOfDay(for:bounds.lowerBound),to:day).day ?? 0
        return frozen.slice(max(0,a),b+1)
    }
    func includes(_ event:Event,at capture:Date)->Bool {
        bounds.contains(event.row.date) && event.row.date<=capture &&
        (client == nil || client == event.client) && event.belongs(to:session) &&
        sessionFilter.accepts(event)
    }
}

extension PreviewArchiveDiagnostic {
    var reasonLabel:String {
        switch reason {
        case .inaccessible: return L("无法打开归档","Couldn’t open archive")
        case .unsupported: return L("不支持这种压缩格式","Unsupported compression")
        case .capacity: return L("超过安全读取上限","Scan limit reached")
        case .invalid: return L("无法解析归档或用量记录","Couldn’t parse archive or usage record")
        case .ancestry: return L("无法核实与原会话的关系","Couldn’t verify the original session")
        case .review: return L("审核会话带有历史记录，无法排除重复用量","Review session includes history that may duplicate usage")
        }
    }
    func mayAffect(_ bounds:Range<Date>)->Bool {
        guard let span else {return true}
        return span.lowerBound < bounds.upperBound && span.upperBound >= bounds.lowerBound
    }
    static func dates(_ span:ClosedRange<Date>?)->String {
        guard let span else {return L("日期未知","Dates unknown")}
        let start=localText(span.lowerBound,"yyyy/M/d"),end=localText(span.upperBound,"yyyy/M/d")
        return start == end ? start:start+" – "+end
    }
    var dateLabel:String {Self.dates(span)}
}

private extension Reading {
    func coverageDetail(in bounds:Range<Date>)->String {
        let affected=archiveDiagnostics.filter {$0.mayAffect(bounds)}
        if !affected.isEmpty {
            var reasons=[String]()
            for item in affected where !reasons.contains(item.reasonLabel) {reasons.append(item.reasonLabel)}
            let spans=affected.compactMap(\.span)
            var dates=[String]()
            if let first=spans.map(\.lowerBound).min(),let last=spans.map(\.upperBound).max() {
                dates.append(PreviewArchiveDiagnostic.dates(first...last))
            }
            if spans.count != affected.count {dates.append(PreviewArchiveDiagnostic.dates(nil))}
            return reasons.joined(separator:L("、",", "))+" · "+dates.joined(separator:L("、",", "))
        }
        if unavailable || recoveryUnverified {return stateLabel}
        if let span=archiveWarnings {
            return L("部分归档未计入","Some archives excluded")+" · "+PreviewArchiveDiagnostic.dates(span)
        }
        if pendingRows>0, let start=pendingFrom, let end=pendingThrough, start<=end,
           start<bounds.upperBound && end>=bounds.lowerBound {
            return L("缺少原会话","Original session missing")+" · "+PreviewArchiveDiagnostic.dates(start...end)
        }
        let reason:String
        if issues.contains("ancestry") || uncertain>0 {reason=L("无法核实与原会话的关系","Couldn’t verify the original session")}
        else if conflicts+overlaps>0 {reason=L("记录可能重复","Possible duplicate records")}
        else if issues.contains("invalid") || skipped>0 {reason=L("部分记录无法解析","Some records couldn’t be parsed")}
        else {reason=stateLabel}
        return reason+" · "+PreviewArchiveDiagnostic.dates(nil)
    }
}
