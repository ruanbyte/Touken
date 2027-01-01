import SwiftUI
import Foundation
import UsageCore

let azure = Color(red:0.20,green:0.62,blue:1)
let amber = Color(red:1,green:0.62,blue:0.24)
let iris = Color(red:0.66,green:0.60,blue:1)
let clients = Provider.quickConnections.map(\.rawValue)
let sourceHints = [
    L("读取 ~/.codex 下的会话和归档日志。","Reads sessions and archived logs in ~/.codex."),
    L("读取 ~/.claude/projects 下的本机会话日志。","Reads local session logs in ~/.claude/projects."),
    L("仅读取编辑器保留的本机用量和项目索引。","Reads only usage and the project index stored by your editor."),
    L("只统计 ~/.gemini/tmp 中的旧版 Gemini CLI 会话。","Counts only legacy Gemini CLI sessions in ~/.gemini/tmp."),
    L("读取 Antigravity 和 Orca 会话数据库，或已有的 CodeBurn 状态栏日志。不支持单独的 .pb 文件。","Reads Antigravity and Orca session databases or existing CodeBurn status line logs. Standalone .pb files aren’t supported."),
    L("读取 ~/.local/share/opencode 下的数据库和 storage/message 消息文件。","Reads the database and storage/message files in ~/.local/share/opencode."),
    L("仅支持 Copilot CLI。需要 ~/.copilot/session-store.db 中保存的用量明细，不含编辑器补全。","Copilot CLI only. Requires usage details in ~/.copilot/session-store.db. Editor suggestions aren’t included."),
    L("读取 VS Code 系列编辑器的 Cline 任务、~/.cline/data/tasks 下的任务和 ~/.cline/data/sessions 下的 CLI 会话。","Reads Cline tasks in VS Code and compatible editors, tasks in ~/.cline/data/tasks, and CLI sessions in ~/.cline/data/sessions."),
    L("读取 ~/.local/share/kilo 下的数据库和 VS Code 系列编辑器任务记录。","Reads the database in ~/.local/share/kilo and tasks from VS Code and compatible editors.")
]
extension Reading {
    var absent:Bool { files == 0 && events == 0 && pendingRows == 0 && issues.allSatisfy { $0 == "absent" } && skipped + conflicts + uncertain == 0 }
    // A readable source can have no usable accounting fields. Keep access,
    // pending records and storage errors distinct from a skipped record.
    static let missingUsageExplanation=L("已找到本机记录，但无法确认 Token 数量，暂未计入统计。","Local records found, but token counts couldn’t be verified. They’re excluded from totals.")
    var missingUsageDetails:Bool {
        files > 0 && events == 0 && pendingRows == 0 && issues.contains("invalid") &&
            issues.allSatisfy { $0 == "invalid" || $0 == "missingCache" }
    }
    static var unverifiedHistoryLabel:String {L("历史待核实","History unverified")}
    static var incompatibleHistoryNotice:String {
        L("此版本的 Touken 无法读取该历史格式。请保留原文件，使用兼容版本的 Touken 打开。","This version of Touken can’t read this history format. Keep the original files and open them with a compatible version of Touken.")
    }
    var stateLabel:String {sourceStateLabel(unverified:false)}
    func sourceStateLabel(unverified:Bool)->String {
        if issues.contains("checking") {return L("正在读取","Reading")}
        if paused {return L("已暂停读取","Tracking paused")}
        if unsupportedHistory {return L("历史版本不兼容","Incompatible history version")}
        if issues.contains("storage") {return L("历史读写失败","Can’t access history")}
        if issues.contains("inaccessible") {return L("读取受限","Access restricted")}
        if issues.contains("capacity") {return L("超过读取上限","Scan limit reached")}
        if issues.contains("unsupported") {return L("格式不支持","Unsupported format")}
        if issues.contains("retained") {return L("仅显示已保存历史","Saved history only")}
        if absent { return L("未发现记录","No records found") }
        if issues.contains("appending") && !unavailable {return L("正在写入，稍后更新","Write in progress. Will retry shortly.")}
        if pendingRows > 0 {return L("待确认 ","Pending: ")+pendingRows.formatted()+L(" 条 · 未计入"," · Not counted")}
        if missingUsageDetails {return L("未获取到用量明细","Usage details unavailable")}
        if events == 0 {return partial ? L("未能读取用量","Couldn’t read usage") : L("暂无用量明细","No usage details yet")}
        if recoveryUnverified {return L("补录的用量待确认","Backfilled usage needs review")}
        if uncertain > 0 {return uncertain.formatted()+L(" 个归档待确认"," archives pending review")}
        if partial {return L("数据不完整","Incomplete data")}
        if retainedRows > 0 {return L("已保留 ","Saved records: ")+retainedRows.formatted()+L(" 条历史记录","")}
        return unverified ? Self.unverifiedHistoryLabel:L("已读取","Up to date")
    }
}
func color(_ c:Int) -> Color { [azure,amber,Color.mint,iris,.pink,.cyan,.green,.yellow,.indigo][c] }
func short(_ n:Int) -> String { abbreviated(n,lowerBound:false) }
func shortLowerBound(_ n:Int) -> String { "≥" + abbreviated(n,lowerBound:true) }
private func abbreviated(_ n:Int,lowerBound:Bool) -> String {
    let d = n >= 1_000_000_000 ? 1_000_000_000 : n >= 1_000_000 ? 1_000_000 : n >= 1000 ? 1000 : 1
    let digits = d == 1 ? 0 : n >= 100*d ? 1 : 2
    // Drop whole tokens before formatting. A rounded-up lower bound would
    // claim usage that the records with missing details may never add.
    let step = digits == 0 ? 1 : d / (digits == 1 ? 10 : 100)
    let value = Double(lowerBound ? n / step * step : n)/Double(d)
    let suffix = d == 1 ? "" : d == 1000 ? "K" : d == 1_000_000 ? "M" : "B"
    return value.formatted(.number.precision(.fractionLength(0...digits))) + suffix
}
var calendar:Calendar { var c = Calendar(identifier:.gregorian); c.timeZone = .autoupdatingCurrent; return c }
func stamp(_ day:Int,_ pattern:String,relativeTo date:Date = Date()) -> String {
    let f = DateFormatter()
    f.locale = AppLanguage.locale
    f.dateFormat = pattern
    return f.string(from:calendar.date(byAdding:.day,value:-day,to:date)!)
}
func clock(_ m:Int) -> String { String(format:"%02d:%02d",m/60,m%60) }
struct Event:Identifiable {
    let row:MeasureRow
    let client:Int, day:Int, minute:Int
    // Only the presentation key changes. Turns, exports, search and row
    // identifiers continue to refer to the thread which owned the request.
    var individualThread=false
    var conversation:String? {individualThread ? session:row.sessionRoot ?? session}
    func belongs(to key:String?)->Bool {key==nil || key==session || key==row.sessionRoot}
    var id:String { String(client)+":"+row.id }
    var model:String { row.model }
    var project:String { row.origin.key }
    var total:Int { row.total }
}
struct Stats {
    var totals = [String:Int]()
    var tools = Array(repeating:0,count:clients.count)
    var parts = [0,0,0,0]
    var missing:MissingParts = []
    var partCount:Int { parts[3] > 0 ? 4 : 3 }
    var labels:[String] {
        let input = !missing.intersection([.input,.read,.output]).isEmpty ? L("其余用量","Other usage") :
            missing.contains(.write) ? L("其余输入","Other input") : L("非缓存输入","Uncached input")
        return [input,L("缓存读取","Cache reads"),L("输出","Output"),L("缓存写入","Cache writes")]
    }
    func part(_ index:Int) -> String {
        let field:MissingParts = [[],.read,.output,.write][index]
        guard index != 0 && missing.contains(field) else {return short(parts[index])}
        return parts[index] > 0 ? shortLowerBound(parts[index]) : "—"
    }
    var total:Int { tools.reduce(0,+) }
    var projects:[String] { totals.keys.sorted { totals[$0]! == totals[$1]! ? $0 < $1 : totals[$0]! > totals[$1]! } }
    init(_ events:[Event]) {
        for e in events {
            totals[e.project,default:0] += e.total
            tools[e.client] += e.total
            missing.formUnion(e.row.missing)
            parts[0] += e.row.input
            parts[1] += e.row.read
            parts[2] += e.row.output
            parts[3] += e.row.write
        }
    }
}
let periods = [1,7,30,365]
struct Series {
    var buckets:[[Int]]
    var projects = [String:[Int]]()
    var count:Int { buckets.count }
    var maxValue:Int { buckets.map { $0.reduce(0,+) }.max() ?? 1 }
    let span:Int, offset:Int
    let reference:Date
    init(_ rows:[Event], _ span:Int, _ offset:Int,reference:Date = Date()) {
        self.reference = reference
        self.span = span
        self.offset = offset
        let size = span == 1 ? 96 : span == 365 ? 73 : span*4
        buckets = Array(repeating:Array(repeating:0,count:clients.count),count:size)
        for r in rows {
            let i = index(r)
            guard buckets.indices.contains(i) else {continue}
            buckets[i][r.client] += r.total
            projects[r.project,default:Array(repeating:0,count:size)][i] += r.total
        }
    }
    func index(_ r:Event) -> Int {
        ((offset+span-1-r.day)*1440+r.minute)*count/(1440*span)
    }
    func label(_ i:Int,full:Bool = false) -> String {
        let minute = i*1440*span/count
        let d = offset+span-1-minute/1440
        if span == 1 { return full ? clock(minute)+" – "+clock(minute+15) : clock(minute) }
        let pattern = full && calendar.component(.year,from:calendar.date(byAdding:.day,value:-(offset+span-1),to:reference)!) != calendar.component(.year,from:reference) ? "yyyy/M/d" : "M/d"
        return stamp(d,pattern,relativeTo:reference) + (full && span != 365 ? "  "+clock(minute%1440) : full ? " – "+stamp(d-4,pattern,relativeTo:reference) : "")
    }
}

struct Snapshot {
    let captured:Date
    private let zone:String
    private let dayStart:Date
    var readings = [Reading]()
    private var daily = [Int:[Event]]()
    private var days = [Int]()
    private var rawNames = [String:String]()
    var names = [String:String]()
    private(set) var projectedRows = 0
    var history:Int { readings.reduce(0) { $0+$1.total } }
    private(set) var today = 0
    var isEmpty:Bool {days.isEmpty}
    func sharesDay(with other:Snapshot)->Bool {zone==other.zone && dayStart==other.dayStart}
    var usesCurrentZone:Bool {zone==calendar.timeZone.identifier}
    var oldestDay:Int {days.last ?? 0}
    var oldestDate:Date {daily[oldestDay]?.last?.row.date ?? captured}
    private func collect(_ indices:[Int]) -> [Event] {
        var result = [Event]()
        result.reserveCapacity(indices.reduce(0) { $0 + (daily[$1]?.count ?? 0) })
        for index in indices {if let batch=daily[index] {result.append(contentsOf:batch)}}
        return result
    }
    var events:[Event] {collect(days)}
    func slice(_ first:Int,_ end:Int) -> [Event] {
        if first + 1 == end {return daily[first] ?? []}
        return collect(days.filter{$0 >= first && $0 < end})
    }
    // Calendar days are only the storage index. Filter the two partial
    // edges explicitly; the range may occupy one to three local days.
    func rollingRows(_ span:PeriodRange)->[Event] {
        precondition(span.isLast24Hours)
        let first=calendar.dateComponents([.day],from:span.lastDay,to:dayStart).day ?? 0
        return slice(first,first+span.days).filter {span.bounds.contains($0.row.date)}
    }
    var partial:Bool { readings.contains { $0.partial && !$0.absent && !$0.paused } }
    private static func newer(_ a:Event,_ b:Event) -> Bool {
        a.row.date == b.row.date ? a.id < b.id : a.row.date > b.row.date
    }
    init(_ readings:[Reading] = [],now:Date = Date(),previous:Snapshot? = nil) {
        captured = now
        self.readings = readings
        // A single projection can outlive a system time-zone change. Group
        // every row under the same fixed zone as the day index.
        var cal = calendar
        cal.timeZone = .current
        let start = cal.startOfDay(for:now)
        dayStart = start
        zone = cal.timeZone.identifier
        // Reuse untouched calendar days across a proven append. A retraction,
        // metadata refinement or changed civil day needs a fresh projection.
        var counts = Array(repeating:0,count:readings.count)
        if let old = previous, old.zone == zone, old.dayStart == start,
           old.readings.count == readings.count,
           readings.indices.allSatisfy({ i in
               let a = old.readings[i], b = readings[i]
               return a.tool == b.tool && (a.events == 0 ||
                 (a.revision == b.revision && a.events == b.events) ||
                 (a.revision == b.appendedTo && b.events > a.events))
           }) {
            counts = old.readings.map(\.events)
            daily = old.daily
            days = old.days
            rawNames = old.rawNames
            names = old.names
            today = old.today
        }
        var distances = [Int:Int](), pending = [Int:[Event]]()
        var newLabels = false
        for (client,r) in readings.enumerated() {
            for row in r.rows.dropFirst(counts[client]) {
                projectedRows += 1
                let t = cal.dateComponents([.year,.month,.day,.hour,.minute],from:row.date)
                let key = t.year! * 10000 + t.month! * 100 + t.day!
                let d:Int
                if let cached = distances[key] {d = cached}
                else {
                    d = cal.dateComponents([.day],from:cal.startOfDay(for:row.date),to:start).day!
                    distances[key] = d
                }
                if d == 0 {today += row.total}
                if rawNames[row.origin.key] != row.origin.name {
                    rawNames[row.origin.key] = row.origin.name
                    newLabels = true
                }
                pending[d,default:[]].append(Event(row:row,client:client,day:d,minute:t.hour!*60+t.minute!))
            }
        }
        for (day,var batch) in pending {
            batch.sort(by:Self.newer)
            if let existing = daily[day] {
                if Self.newer(batch.last!,existing.first!) {
                    batch.append(contentsOf:existing)
                } else {
                    batch.append(contentsOf:existing)
                    batch.sort(by:Self.newer)
                }
            }
            daily[day] = batch
        }
        if days.count != daily.count {days = daily.keys.sorted()}
        if newLabels {
            names = rawNames
            let groups = Dictionary(grouping:names.keys,by:{names[$0]!})
            for (name,keys) in groups where keys.count>1 {
                for (i,k) in keys.sorted().enumerated() { names[k] = name+" · "+String(i+1) }
            }
        }
    }
}

// Keep project labels, queries and record IDs out of saved window preferences.
struct Layout:Codable,Equatable {
    var period = 0
    var rollingOffset:Int?
    var end:DateComponents?
    var customDays:Int?
    var sidebar = true
    var inspector = true
    var privacy = false
}

struct SearchTerm {
    let field:Int?
    let text:String
    static func parse(_ input:String) -> [SearchTerm] {
        var parts = [String](), word = "", quoted = false
        for c in input {
            if c == "\"" || c == "“" || c == "”" { quoted.toggle() }
            else if c.isWhitespace && !quoted {
                if !word.isEmpty { parts.append(word); word = "" }
            } else {word.append(c)}
        }
        if !word.isEmpty {parts.append(word)}
        let fields = ["项目":0,"project":0,"工具":1,"tool":1,"模型":2,"model":2]
        return parts.map { term in
            if let split = term.firstIndex(where:{$0 == ":" || $0 == "："}),
               let index = fields[term[..<split].lowercased()] {
                let value = term[term.index(after:split)...]
                if !value.isEmpty {return SearchTerm(field:index,text:String(value))}
            }
            return SearchTerm(field:nil,text:term)
        }
    }
}

@Observable final class Model {
    let priceUpdates:PriceUpdates
    var estimateRevision:Int {ui.pricingRevision + priceUpdates.revision}
    @ObservationIgnored private let preferences:UserDefaults?
    @ObservationIgnored private var cachedPanel:Model?
    @ObservationIgnored private var zoneObserver:NSObjectProtocol?
    // The status menu and background readers must not initialize detection.
    @ObservationIgnored @MainActor private(set) var activeDetection:DetectionWorkspace?
    @MainActor var detection:DetectionWorkspace {
        if let activeDetection {return activeDetection}
        let workspace=DetectionWorkspace(preferences:preferences,ui:ui)
        workspace.onOpen={MenuController.shared.showDetection()}
        activeDetection=workspace
        return workspace
    }
    // Keys are already opaque project identifiers. Do not store display
    // names or paths. New arrivals do not renumber previous exports.
    private var numbers = [String:Int]()
    private func numberProjects() {
        guard privacy else {return}
        var last = numbers.values.max() ?? 0
        let new = snapshot.names.keys.filter{$0 != "-" && numbers[$0] == nil}.sorted()
        guard !new.isEmpty else {return}
        for key in new {last += 1; numbers[key] = last}
        preferences?.set(numbers,forKey:"privateProjectNumbers")
    }
    private func forgetRemovedProjects() {
        let keep = numbers.filter {snapshot.names[$0.key] != nil}
        if keep != numbers {
            numbers = keep
            cachedPanel?.numbers = keep
            preferences?.set(keep,forKey:"privateProjectNumbers")
        }
    }
    var sidebarVisible = true
    var wantsInspector = true
    var privacy = false {
        didSet {
            if privacy != oldValue {
                // Keep the dates as a plain range, without exposing renewal comparisons.
                if privacy { stopFollowingSubscription() }
                ui.discardSensitive(); detailID = nil
                search = ""
                numberProjects()
                cachedPanel?.numbers = numbers
                cachedPanel?.privacy = privacy
                // The app command can run with only the status item visible.
                saveLayout()
            }
        }
    }
    var rules=LocalRules()
    private(set) var historyBlocked=false
    private(set) var legacyRestoreBlocked=false
    var historyRecovered=false
    var readingBlocked:Bool {rules.unreadable || historyBlocked}

    // Run once before either the welcome screen or the saved reader can
    // open a vault. A failed rollback must not start a second writer.
    @MainActor func prepareHistory(at base:URL) {
        guard !readingBlocked,worker == nil else {return}
        do {historyRecovered=try HistoryBackup163.recoverInterruptedRestore(base:base)}
        catch HistoryBackup163.Failure.legacyRestore {blockHistory(legacy:true)}
        catch {blockHistory()}
    }
    @MainActor private func blockHistory(legacy:Bool=false) {
        teamSchedule.stop()
        legacyRestoreBlocked=legacy
        historyBlocked=true
        stop()
        accounts.suspendRequests()
        guided.stopAll()
        settings=false
        loading=false
        ui.discardSensitive()
        unmodified=nil
        snapshot=Snapshot()
    }
    @ObservationIgnored var unmodified:Snapshot?
    var localPreferences:UserDefaults? {preferences}
    let ui:PreviewUI
    let accounts:AccountCenter
    let spending:SpendMonitor
    let teamSchedule=TeamSchedule()
    private var turnPermit:TurnPermission?
    private var wantsTitles=true
    var analyzesTurns:Bool { turnPermit != nil }
    var showsSessionTitles:Bool {turnPermit?.titles==true}
    // Resolve at draw time so filter history, navigation and export metadata
    // retain the non-sensitive tag even after a privacy or permission change.
    func sessionFilterLabel(_ scope:SelectionScope)->String {
        guard let key=scope.session,showsSessionTitles,
              let name=clients.indices.lazy.compactMap({self.sessionName(key,client:$0)}).first
        else {return scope.sessionTitle}
        return name
    }
    func sessionName(_ key:String,client:Int)->String? {
        guard ui.report==nil else {return nil}
        return liveSessionName(key,client:client)
    }
    // A pinned report belongs to the main window. The menu continues to
    // display the live reading even while a report is open.
    func liveSessionName(_ key:String,client:Int)->String? {
        guard !privacy,!readingBlocked,!clearing,
              let permit=turnPermit,permit.titles,TurnPermission.supports(client),
              snapshot.readings.indices.contains(client),!paused.contains(clients[client]),
              !sync.unverified.contains(clients[client]) else {return nil}
        let reading=snapshot.readings[client]
        guard reading.tool==clients[client],!reading.unavailable else {return nil}
        return reading.sessionNames.name(key,tool:reading.tool,using:permit)
    }
    @MainActor func showSessionTitles(_ enabled:Bool) {
        guard analyzesTurns, !enabled || !privacy else {return}
        setTurnAnalysis(true,titles:enabled)
    }
    @MainActor func setTurnAnalysis(_ enabled:Bool,titles:Bool?=nil) {
        let capture=enabled && (titles ?? wantsTitles)
        guard enabled != analyzesTurns || capture != showsSessionTitles, !readingBlocked, !clearing else {return}
        turnPermit?.revoke()
        turnPermit=enabled ? TurnPermission(titles:capture):nil
        if !enabled {ui.gitInspection.clear()}
        ui.privacyEpoch += 1
        preferences?.set(enabled,forKey:TurnPermission.key)
        if let titles {
            wantsTitles=titles
            preferences?.set(titles,forKey:TurnPermission.titleKey)
        }
        guard let signals else {return}
        if !enabled && refreshPolicy == .manual {
            for i in signals.active where TurnPermission.supports(i) {
                waiting.remove(i)
                requested[i]=nil
            }
        }
        awaitCheck(signals.analyzeTurns(using:turnPermit))
    }
    let guided=GuidedSignIn()
    private(set) var refreshPolicy:RefreshPolicy = .smart
    init(preferences:UserDefaults? = nil, accounts:AccountCenter? = nil) {
        let stored=LocalRules(preferences)
        let titles=preferences?.object(forKey:TurnPermission.titleKey) as? Bool ?? true
        wantsTitles=titles
        if preferences?.bool(forKey:TurnPermission.key)==true {
            turnPermit=TurnPermission(titles:titles)
        }
        priceUpdates=PriceUpdates(preferences)
        spending=SpendMonitor(preferences)
        self.accounts = accounts ?? (stored.unreadable ? AccountCenter(nil,detect:{_ in nil}):AccountCenter(preferences))
        ui = PreviewUI(preferences)
        self.preferences = preferences
        rules=stored
        self.accounts.requestsPaused=readingBlocked || rules.allSuspended != nil
        refreshPolicy=RefreshPolicy.load(preferences)
        self.accounts.refreshPolicy=refreshPolicy
        if let preferences {
            paused=Set(preferences.stringArray(forKey:"pausedSources") ?? []).union(rules.pausedSince.keys)
            if readingBlocked || rules.allSuspended != nil {paused=Set(clients)}
            quota = !preferences.bool(forKey:"hideQuota")
        }
        keptOnPause = Set(preferences?.stringArray(forKey:"keptOnPause") ?? []).intersection(paused)
        // Pause All records its members in the rules. Individual pause dates
        // can outlive a cleared ledger, which is checked again on connection.
        if let group=rules.allSuspended {keptOnPause.formUnion(group.intersection(rules.pausedSince.keys))}
        if let map = preferences?.dictionary(forKey:"privateProjectNumbers") as? [String:Int],
           map.values.allSatisfy({$0 > 0 && $0 < 100_000_000}), Set(map.values).count == map.count {
            numbers = map
        }
        priceUpdates.owner=self
        zoneObserver=NotificationCenter.default.addObserver(forName:.NSSystemTimeZoneDidChange,object:nil,queue:.main) { [weak self] _ in
            self?.regroupLocalDays()
        }
        guard let data = preferences?.data(forKey:"windowLayout"),
              let saved = try? JSONDecoder().decode(Layout.self,from:data) else {return}
        if saved.period==PeriodRange.last24HoursIndex {
            period=saved.period
            if let off=saved.rollingOffset, (0...3_650_000).contains(off) { rollingOffset=off }
        } else if periods.indices.contains(saved.period) || saved.period == PeriodRange.allTimeIndex {period = saved.period}
        if periods.indices.contains(period), let end = saved.end, let date = calendar.date(from:end), date <= calendar.startOfDay(for:Date()) {
            if period == 2, let length = saved.customDays, PeriodRange.validLength(length,through:date) {
                customDays = length
                anchor = end
            } else if date < calendar.startOfDay(for:Date()) {anchor = end}
        }
        sidebarVisible = saved.sidebar
        wantsInspector = saved.inspector
        privacy = saved.privacy
    }
    deinit {
        if let zoneObserver {NotificationCenter.default.removeObserver(zoneObserver)}
    }
    // Calendar changes affect the in-memory index even when all readers are
    // idle. Keep the original cutoff and the already filtered set of records.
    private func regroupLocalDays() {
        guard connected,!readingBlocked,!snapshot.usesCurrentZone else {return}
        let local=Snapshot(snapshot.readings,now:snapshot.captured)
        if let raw=unmodified {
            unmodified=rules.hasProjection ? Snapshot(raw.readings,now:raw.captured):local
        }
        snapshot=local
    }
    var layout:Layout {
        Layout(period:period,rollingOffset:period==PeriodRange.last24HoursIndex ? rollingOffset:nil,end:anchor,customDays:customDays,sidebar:sidebarVisible,inspector:wantsInspector,privacy:privacy)
    }
    func saveLayout() {
        guard let preferences, let data = try? JSONEncoder().encode(layout) else {return}
        preferences.set(data,forKey:"windowLayout")
    }
    // Both menus share their own navigation, reusing the main reader's immutable
    // data. Opening or changing the menu never starts a second import.
    var panel:Model {
        if let cachedPanel {return cachedPanel}
        let p = Model()
        p.numbers = numbers
        p.refreshPolicy = refreshPolicy
        p.snapshot = snapshot
        p.sync = sync
        p.paused = paused
        p.waiting = waiting
        p.requested = requested
        p.privacy = privacy
        p.quota = quota
        cachedPanel = p
        return p
    }
    func revealFromPanel(_ project:String?) {
        preview = false
        guard let project else {return}
        range(panel.period,panel.offset)
        reset()
        filter(panel.client)
        select(project)
    }
    func hideInspector() {
        detailID = nil
        inspect = nil
        wantsInspector = false
    }

    var period = 0
    // A historical page is anchored to a local date, not "N days before
    // now". The current page deliberately follows midnight. Changing zones
    // retains the same calendar date, including on 23- and 25-hour days.
    private(set) var anchor:DateComponents?
    private var rollingOffset=0
    private(set) var customDays:Int?
    var offset:Int {
        if period == PeriodRange.last24HoursIndex {return rollingOffset}
        guard let anchor, let date = calendar.date(from:anchor) else {return 0}
        return max(0,calendar.dateComponents([.day],from:date,to:calendar.startOfDay(for:snapshot.captured)).day ?? 0)
    }
    var client:Int?
    var focus:String?
    var inspect:String? {didSet {if inspect != nil {wantsInspector = true}}}
    var activity = false; var preview = false; var settings = false
    var showingUpdatePanel = false
    var search = "" { didSet { if oldValue != search {detailID = nil} } }
    var detailID:String?
    var sync = SyncLog() {didSet {cachedPanel?.sync = sync}}
    var clearing = false
    var clearError = false
    var paused = Set(UserDefaults.standard.stringArray(forKey:"pausedSources") ?? []) {didSet {cachedPanel?.paused = paused}}
    private(set) var waiting = Set<Int>() {didSet {cachedPanel?.waiting = waiting}}
    private var requested = [Int:Date]() {didSet {cachedPanel?.requested = requested}}
    var stillChecking:Bool { client.map{waiting.contains($0)} ?? !waiting.isEmpty }
    func late(_ now:Date) -> Bool {
        let indices = client.map{[$0]} ?? availableTools
        return indices.contains { i in
            if let start = requested[i] {return now.timeIntervalSince(start) > 15}
            return sync.late(clients[i],at:now)
        }
    }
    var comparisonLabel:String {
        if period==PeriodRange.last24HoursIndex {return L("前 24 小时","Previous 24 hours")}
        return PeriodComparison.calendarLabel(periodRange,live:offset==0)
    }
    var filterTitle:String? {
        let labels = [client.map{clients[$0]},focus.map{name($0)}].compactMap{$0}
        return labels.isEmpty ? nil : labels.joined(separator:" · ")
    }
    var pinned:Int? { didSet { if oldValue != pinned {detailID = nil} } }
    var snapshot = Snapshot() {
        didSet {
            if let selection=ui.subscription,selection.followsToday {
                _=showSubscription(selection.schedule,client:selection.client,on:snapshot.captured)
            }
            if oldValue.readings.enumerated().contains(where:{ i,r in
                // A client filter narrows the visible rows, not the frozen
                // report. Removing it must never reveal a disabled source.
                let affected = ui.report == nil ? ui.filter.client : ui.report?.client
                if let affected, affected != i {return false}
                return !r.unavailable && (!snapshot.readings.indices.contains(i) || snapshot.readings[i].unavailable)
            }) { ui.discardSensitive(); detailID = nil; search = "" }
            numberProjects()
            if let p = cachedPanel {
                p.numbers = numbers
                p.snapshot = snapshot
                if let i = p.client, !p.availableTools.contains(i) {p.filter(nil)}
            }
        }
    }
    var loading = false
    var connected:Bool { !snapshot.readings.isEmpty }
    var span:Int { period >= 3 ? periodRange.days : (customDays ?? periods[period]) }
    var availableTools:[Int] {
        snapshot.readings.indices.filter { !snapshot.readings[$0].issues.contains("checking") && !snapshot.readings[$0].absent && !snapshot.readings[$0].paused }
    }
    var lastUpdate:String {
        if stillChecking {return L("读取中","Reading")}
        guard let time = (client.map{sync.checks[clients[$0]]} ?? sync.checked) else {return L("尚未读取","Not scanned yet")}
        return L("检查于 ","Checked ") + localText(time,"HH:mm:ss")
    }
    var title:String {
        if period==PeriodRange.last24HoursIndex {return periodRange.caption}
        if span == 1 { return stamp(offset,L("yyyy 年 M 月 d 日","MMM d, yyyy"),relativeTo:snapshot.captured) }
        let first = offset+span-1
        let start = calendar.date(byAdding:.day,value:-first,to:snapshot.captured)!
        let end = calendar.date(byAdding:.day,value:-offset,to:snapshot.captured)!
        let a = calendar.component(.year,from:start), b = calendar.component(.year,from:end)
        let year = calendar.component(.year,from:snapshot.captured)
        return stamp(first,a != year ? "yyyy/M/d" : "M/d",relativeTo:snapshot.captured)
            + " – " + stamp(offset,a != b ? "yyyy/M/d" : "M/d",relativeTo:snapshot.captured)
    }
    func hasData(_ i:Int) -> Bool { snapshot.readings.indices.contains(i) && snapshot.readings[i].events > 0 }
    // Evaluate the source's entire saved history before exclusions, not the
    // rows left by a day/project filter. An access failure is never evidence
    // that a source has no usage. Keep those failures visible.
    func isUsagePlaceholder(_ i:Int)->Bool {
        guard originalSnapshot.readings.indices.contains(i) else {return false}
        let r=originalSnapshot.readings[i]
        return r.events == 0 && r.pendingRows == 0 && r.uncertain == 0 && r.archiveDiagnostics.isEmpty &&
            r.conflicts == 0 && r.overlaps == 0 && !r.recoveryUnverified &&
            r.issues.allSatisfy { ["absent","invalid","missingCache","unsupported"].contains($0) }
    }
    var emptySelection:Bool { client.map { !hasData($0) } ?? snapshot.isEmpty }
    var affectedTools:[Int] {
        var indices = availableTools.filter { i in
            let r = snapshot.readings[i]
            return (client == nil ? !isUsagePlaceholder(i) : client == i) && !waiting.contains(i) &&
                (r.partial || r.pendingRows > 0 || r.recoveryUnverified)
        }
        // Keep the source selected in settings aligned with the status link.
        if let i = indices.firstIndex(where:{snapshot.readings[$0].unavailable}), i != 0 {
            let urgent = indices.remove(at:i)
            indices.insert(urgent,at:0)
        }
        return indices
    }
    // A typed tool constraint narrows the footer just like the sidebar.
    // A bare search term might instead name a project in any tool.
    private var statusTools:[Int] {
        let matches=matchingUsageTools
        if let client,ui.report?.client==nil,ui.filter.coverageClient==nil {return matches.filter{$0==client}}
        return matches
    }
    private var displayedTool:Int? {
        let tools=statusTools
        return tools.count==1 ? tools.first:nil
    }
    var pendingVerification:Int? {
        guard !sync.unverified.isEmpty else {return nil}
        return statusTools.first {
            snapshot.readings.indices.contains($0) && sync.unverified.contains(snapshot.readings[$0].tool)
        }
    }
    var lastSuccessfulRead:Date? {
        if pendingVerification != nil {return nil}
        return statusTools.compactMap{sync.successful[clients[$0]]}.max()
    }
    // Leave live progress, delays and read failures to SyncStatus.
    var dashboardRecordLabel:String? {
        guard connected,!readingBlocked,!stillChecking,!clearing,!late(Date()),paused.count<clients.count else {return nil}
        if let i=pendingVerification {
            return snapshot.readings[i].unavailable ? nil:Reading.unverifiedHistoryLabel
        }
        return L("本机记录","Local records")
    }
    func showDashboardSource() {
        let tools=statusTools
        ui.accountSelection=pendingVerification ?? (tools.count==1 ? tools.first:affectedTools.first{tools.contains($0)})
        ui.settingsTab=PreferencePane.accounts.rawValue
        settings=true
    }
    var status:String {
        if historyBlocked {return L("本机历史需要检查","Local history needs attention")}
        if readingBlocked {return L("本机规则无法读取","Can’t read local rules")}
        if clearing {return L("正在更新数据来源…","Updating sources…")}
        if stillChecking {return L("正在读取…","Reading…")}
        if !connected {return L("尚未连接","Not connected")}
        if paused.count == clients.count {
            return protectedPauses.isEmpty ? L("本机统计未开启","Local tracking is off"):L("本机读取已暂停","Local tracking paused")
        }
        if let i=pendingVerification,!snapshot.readings[i].unavailable {return clients[i]+L(" 的历史待核实，请重新读取"," history needs verification. Rescan to check.")}
        if let client=displayedTool, snapshot.readings.indices.contains(client) {
            let reading = snapshot.readings[client]
            if reading.archiveWarnings != nil && !sourceIncomplete {return L("本期已更新，部分归档需检查","Up to date. Some archives need review.")}
            if reading.events == 0 || reading.partial || reading.pendingRows > 0 || reading.recoveryUnverified || reading.retainedRows > 0 {
                return reading.stateLabel
            }
            if reading.tool == "Grok Build" { return L("编辑器日志","Editor logs") }
            return L("本机记录","Local records")
        }
        let issues = affectedTools
        if let first = issues.first {
            let reading = snapshot.readings[first]
            if issues.count == 1 && reading.archiveWarnings != nil && !sourceIncomplete {
                return reading.tool+L(" 的归档需检查"," archives need review")
            }
            if issues.count > 1 && !reading.unavailable {return L("\(issues.count) 个工具的记录不完整","Tools with incomplete records: \(issues.count)")}
            return reading.tool+" "+reading.stateLabel
        }
        if !paused.isEmpty {return L("部分工具已暂停","Some tools are paused")}
        if let saved = snapshot.readings.first(where:{$0.retainedRows > 0}) {
            return saved.tool+" "+saved.stateLabel
        }
        return snapshot.isEmpty ? L("暂无本机记录","No local records") : L("本机记录","Local records")
    }
    var quota = !UserDefaults.standard.bool(forKey:"hideQuota") {
        didSet { preferences?.set(!quota,forKey:"hideQuota"); cachedPanel?.quota = quota }
    }
    private var worker:Task<Void,Never>?
    private var closing:Task<Void,Never>?
    private var signals:LiveSources?
    private var generation = 0
    func restore() {
        if !readingBlocked && preferences?.bool(forKey:"readLocalUsage") == true && worker == nil { connect() }
    }
    @MainActor func chooseRefresh(_ policy:RefreshPolicy) {
        guard !clearing, policy != refreshPolicy else {return}
        refreshPolicy=policy
        cachedPanel?.refreshPolicy=policy
        preferences?.set(policy.rawValue,forKey:RefreshPolicy.key)
        sync.configure(policy)
        accounts.refreshPolicy=policy
        if let signals {
            let pending=signals.configure(policy)
            waiting=[]; requested=[:]
            awaitCheck(pending)
        }
    }
    enum SetupAuthorization {
        case local, selected([AccountOffer]), automatic
    }
    // Unchecked setup choices also live in pausedSources, but carry neither
    // retained history nor a pause interval that needs a gap decision.
    var protectedPauses:Set<String> {
        if readingBlocked || rules.allSuspended != nil {return Set(clients)}
        return keptOnPause.union(rules.pausedSince.keys)
    }
    @MainActor func startSetup(_ authorization:SetupAuthorization, sources:LiveSources?=nil,excludingLocal:Set<String>=[],selectingLocal:Set<String>=[],analyzeTurns:Bool=false) {
        guard !readingBlocked, worker == nil,!clearing else {return}
        // Only a fresh, explicit selection can undo an earlier setup opt-out.
        // Recheck the pause safeguards here even if the view is out of date.
        let selected=selectingLocal.intersection(clients).subtracting(protectedPauses)
        let next=paused.subtracting(selected).union(excludingLocal.intersection(clients))
        if next != paused {
            paused=next
            preferences?.set(paused.sorted(),forKey:"pausedSources")
        }
        // A previous launch may have ended between online consent and the
        // first local snapshot. The current welcome-page choice always wins.
        accounts.stop()
        switch authorization {
        case .local:break
        case .selected(let offers):accounts.connectAvailable(offers)
        case .automatic:accounts.setAutomaticConnections(true)
        }
        setTurnAnalysis(analyzeTurns && clients.indices.contains{TurnPermission.supports($0) && !paused.contains(clients[$0])})
        let readers=sources ?? LiveSources(paused:paused)
        if refreshPolicy == .manual {readers.recheck()}
        connect(using:readers)
    }
    func connect() { connect(using:LiveSources(paused:paused)) }
    func connect(using events:LiveSources) {
        guard !readingBlocked, !clearing, worker == nil else {return}
        events.excludeBeforeStart(paused)
        events.analyzeTurns(using:turnPermit)
        // Older setups marked every unchecked source as having kept data.
        // Reconcile against this connection's store, including users who
        // disconnected after collecting usage and now only want online quota.
        if rules.allSuspended == nil {
            let previous=keptOnPause
            for tool in paused where clients.contains(tool) {
                reconcilePausedHistory(tool,in:events)
            }
            if keptOnPause != previous {preferences?.set(keptOnPause.sorted(),forKey:"keptOnPause")}
        }
        loading = true
        let ticket = generation, prior = closing
        sync = preferences.map {SyncLog.restored($0)} ?? SyncLog()
        sync.configure(refreshPolicy)
        if refreshPolicy == .manual {sync.showSavedChecks()}
        events.configure(refreshPolicy)
        waiting = events.active
        requested = Dictionary(uniqueKeysWithValues:waiting.map {($0,Date())})
        signals = events
        worker = Task.detached(priority:.utility) { [weak self] in
            await prior?.value
            guard !Task.isCancelled else {return}
            await events.consume { [weak self] update in
                guard !Task.isCancelled else {return}
                await self?.publish(update,ticket:ticket)
            }
        }
    }
    #if CANDIDATE_TEST
    @ObservationIgnored var testQueryDelay:Duration?
    @ObservationIgnored var testBeforePublish:(@MainActor ()->Void)?
    #endif
    @MainActor private func publish(_ updates:[SourceUpdate],ticket:Int) async {
        guard let signals else {return}
        while ticket==generation && !Task.isCancelled {
            let valid=updates.filter { signals.current($0) && paused.contains($0.reading.tool)==$0.reading.paused }
            guard !valid.isEmpty else {return}
            let raw=originalSnapshot,visible=snapshot,frozen=rules,stopped=paused
            let next=await Task.detached(priority:.utility) {
                frozen.refreshed(valid,raw:raw,visible:visible,paused:stopped)
            }.value
            #if CANDIDATE_TEST
            testBeforePublish?()
            #endif
            guard ticket==generation,!Task.isCancelled else {return}
            // The user may have paused one source, changed rules or switched
            // to manual during projection. Retry only still-current updates.
            guard frozen==rules,stopped==paused,valid.allSatisfy(signals.current) else {continue}
            // A projection started before the zone notification must not
            // replace the regrouped days with an old index.
            if let (raw,visible)=next, !raw.usesCurrentZone || !visible.usesCurrentZone {continue}
            signals.accept(valid)
            commit(valid,next)
            return
        }
    }
    @MainActor private func commit(_ valid:[SourceUpdate],_ next:(Snapshot,Snapshot)?) {
        var log = sync, outstanding = waiting, times = requested
        for item in valid {
            if let time = item.checked {
                outstanding.remove(item.index)
                times[item.index] = nil
                log.record([item.reading],at:time)
            } else {
                log.reconcileSaved(item.reading)
                if refreshPolicy == .manual {
                    outstanding.remove(item.index)
                    times[item.index] = nil
                }
            }
        }
        if outstanding != waiting {waiting = outstanding; requested = times}
        loading = !waiting.isEmpty
        if let (raw,visible)=next {
            unmodified=raw
            apply(visible)
        }
        sync = log
        if let preferences {sync.persist(preferences)}
    }
    func apply(_ next:Snapshot) {
        guard !readingBlocked else {return}
        let first = !connected
        let oldDay = calendar.startOfDay(for:snapshot.captured)
        snapshot = next
        if oldDay != calendar.startOfDay(for:next.captured) && anchor == nil {
            pinned = nil; detailID = nil
        }
        if first {preferences?.set(true,forKey:"readLocalUsage")}
        // Cached tools finish in an arbitrary order. Choose a default project
        // only after all checks finish, preserving any explicit early choice.
        guard !loading else {return}
        if let key = focus, next.names[key] == nil {select(nil)}
        if wantsInspector && (inspect == nil || inspect.map({next.names[$0] == nil}) == true) {
            inspect = Stats(data()).projects.first
        }

    }
    private func stop() {
        generation += 1
        signals = nil
        waiting = []
        requested = [:]
        if let worker {
            worker.cancel()
            closing = worker
            self.worker = nil
        }
    }
    private(set) var keptOnPause = Set<String>()
    private func reconcilePausedHistory(_ tool:String,in sources:LiveSources) {
        // Missing storage is distinct from inaccessible storage. Keep the
        // management path available if a safe inspection was inconclusive.
        if (try? CacheControl.hasHistory(tool,in:sources)) == false {
            keptOnPause.remove(tool)
        } else {
            keptOnPause.insert(tool)
        }
    }
    @MainActor private func resumeMaintenance(_ indices:Set<Int>,using signals:LiveSources,keeping previous:[Int:Reading]=[:]) {
        guard !readingBlocked else {return}
        var pending=Set<Int>()
        for i in indices {
            if signals.resume(i,after:.maintenance(keeping:previous[i])) {pending.insert(i)}
            else {
                // A failed operation may have cancelled a manual check.
                // Its accepted view is still valid and no scan will follow.
                waiting.remove(i)
                requested[i]=nil
            }
        }
        awaitCheck(pending)
    }
    @MainActor func withHistoryPaused<T:Sendable>(_ work:@escaping @Sendable() throws -> T) async throws -> T {
        guard !readingBlocked,!clearing,connected,let signals else {throw LocalError.invalid}
        clearing=true
        let active=signals.active
        let previous=await signals.suspend(active)
        defer {clearing=false}
        do {
            let result=try await Task.detached(priority:.utility,operation:work).value
            resumeMaintenance(active,using:signals)
            return result
        }
        catch HistoryBackup163.Failure.legacyRestore {
            blockHistory(legacy:true)
            throw HistoryBackup163.Failure.legacyRestore
        }
        catch HistoryBackup163.Failure.rollback {
            blockHistory()
            throw HistoryBackup163.Failure.rollback
        }
        catch {
            resumeMaintenance(active,using:signals,keeping:previous)
            throw error
        }
    }
    @MainActor func pauseSource(_ i:Int) async {
        guard clients.indices.contains(i) else {return}
        await changeSource(clients[i],resume:false,keepHistory:true)
    }
    @MainActor func pauseEverything() async {
        guard !readingBlocked,!clearing,rules.allSuspended==nil,connected,let signals else {return}
        let names=Set(clients).subtracting(paused)
        let indices=Set(clients.indices.filter{names.contains(clients[$0])})
        let now=Date(), readings=originalSnapshot.readings
        // One preference write owns this whole operation, including the
        // current-second witnesses. No per-source pause writes can split it.
        guard updateRules({$0.beginAll(names,readings:readings,now:now)}) else {return}
        activeDetection?.pause()
        teamSchedule.stop()
        clearing=true
        defer {clearing=false}
        accounts.suspendRequests()
        guided.stopAll()
        keptOnPause.formUnion(names)
        hideSources(indices)
        await signals.suspend(indices)
    }
    @MainActor func resumeEverything(includeGap:Bool) async {
        let now=Date()
        guard !readingBlocked,!clearing,connected,let signals,let names=rules.allSuspended,
              includeGap || rules.canSkipPause(at:now) else {return}
        clearing=true
        defer {clearing=false}
        // Older versions duplicated this group's names into both individual
        // lists. Remove only that duplicate while allSuspended still protects
        // every source. On restart the single rules value is authoritative.
        preferences?.set(paused.subtracting(names).sorted(),forKey:"pausedSources")
        preferences?.set(keptOnPause.subtracting(names).sorted(),forKey:"keptOnPause")
        guard updateRules({$0.finishAll(includeGap:includeGap,now:now)}) else {return}
        keptOnPause.subtract(names)
        paused.subtract(names)
        let indices=Set(clients.indices.filter{names.contains(clients[$0])})
        awaitCheck(indices)
        for i in indices {signals.resume(i)}
        accounts.requestsPaused=false
        accounts.refreshDue()
    }
    private func hideSources(_ indices:Set<Int>) {
        guard !indices.isEmpty else {return}
        var readings=originalSnapshot.readings
        let epoch=ui.privacyEpoch
        if indices.contains(where:{snapshot.readings[$0].unavailable}) {ui.discardSensitive()}
        for i in indices {
            let tool=clients[i]
            paused.insert(tool)
            waiting.remove(i)
            requested[i]=nil
            sync.forget(tool)
            // Preserve a known compatibility warning without opening a paused
            // database or retaining any usage. Clearing drops the warning too.
            var hidden=Reading(tool:tool,issues:["paused"])
            if keptOnPause.contains(tool) && readings[i].unsupportedHistory {
                hidden.issues.append(Reading.unsupportedHistoryIssue)
            }
            readings[i]=hidden
        }
        loading = !waiting.isEmpty
        if let preferences {sync.persist(preferences)}
        let raw=Snapshot(readings)
        unmodified=raw
        snapshot=rules.project(raw)
        // A pending menu query for all tools may outlive a filter change.
        if ui.privacyEpoch==epoch {ui.privacyEpoch += 1}
        if let i=ui.filter.client,indices.contains(i) {ui.filter=SelectionScope()}
        if client.map(indices.contains)==true || focus.map({snapshot.names[$0]==nil})==true {select(nil)}
        if let id=detailID,!snapshot.events.contains(where:{$0.id==id}) {detailID=nil}
    }
    @MainActor func changeSource(_ tool:String, resume:Bool,keepHistory:Bool = false,includeGap:Bool = false,operation:UUID? = nil) async {
        guard !readingBlocked,rules.allSuspended==nil,!clearing, let i = clients.firstIndex(of:tool), let signals,
              connected, snapshot.readings.indices.contains(i) else {return}
        let alreadyPaused=paused.contains(tool)
        guard alreadyPaused == resume || (!resume && !keepHistory && keptOnPause.contains(tool)) else {return}
        clearing = true
        defer {clearing=false}
        if resume {
            let now=Date()
            if !includeGap,let start=rules.pausedSince[tool],start>=now {return}
            guard updateRules({$0.finishPause(tool,includeGap:includeGap,now:now,operation:operation)}) else {return}
            keptOnPause.remove(tool)
            paused.remove(tool)
            awaitCheck([i])
            signals.resume(i)
        } else {
            if keepHistory {
                let rows=originalSnapshot.readings[i].rows,now=Date()
                guard updateRules({$0.beginPause(tool,rows:rows,now:now)}) else {return}
            }
            // Stop the writer before clearing. A clear never starts a new gap.
            if teamSchedule.toolNames.contains(tool) {teamSchedule.stop()}
            let previous=await signals.suspend([i])
            do {
                if keepHistory {
                    reconcilePausedHistory(tool,in:signals)
                } else {
                    try await Task.detached {try CacheControl.clear(tool,in:signals)}.value
                    updateRules{$0.forgetPausedRows(tool)}
                    keptOnPause.remove(tool)
                }
                hideSources([i])
                if !keepHistory && keptOnPause.isEmpty {forgetRemovedProjects()}
            } catch {
                clearError = true
                if !alreadyPaused {resumeMaintenance([i],using:signals,keeping:previous)}
            }
        }
        preferences?.set(paused.sorted(),forKey:"pausedSources")
        preferences?.set(keptOnPause.sorted(),forKey:"keptOnPause")
    }
    private func awaitCheck(_ indices:Set<Int>) {
        waiting.formUnion(indices)
        for i in indices {requested[i] = Date()}
        loading = !waiting.isEmpty
    }
    func recount(_ index:Int? = nil) {
        guard !readingBlocked,!clearing else {return}
        guard let signals else {connect(); return}
        if let index, !signals.active.contains(index) {return}
        awaitCheck(index.map{[$0]} ?? signals.active)
        signals.recheck(index)
    }
    @MainActor func disconnect() {
        guard !readingBlocked,!clearing else {return}
        teamSchedule.stop()
        activeDetection?.pause()
        QuotaAlerts.shared.disconnectAll()
        accounts.stop()
        guided.stopAll()
        ui.discardSensitive(); ui.filter = SelectionScope(); ui.page = .overview
        ui.lastAccountTool = nil; ui.accountSelection = nil
        stop()
        sync = SyncLog()
        preferences?.removeObject(forKey:"readLocalUsage")
        turnPermit?.revoke()
        turnPermit=nil
        preferences?.removeObject(forKey:TurnPermission.key)
        wantsTitles=true
        preferences?.removeObject(forKey:TurnPermission.titleKey)
        settings = false; preview = false; loading = false
        cachedPanel = nil; unmodified=nil; snapshot = Snapshot(); range(0); select(nil)
    }
    func name(_ key:String) -> String {
        if privacy {return numbers[key].map {String(format:L("项目 %02d","Project %02d"),$0)} ?? L("未指定项目","Unassigned")}
        return snapshot.names[key] ?? L("未指定项目","Unassigned")
    }
    var filteringRecords:Bool {pinned != nil || !search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    func select(_ p:String?) {
        focus = p
        inspect = p
        detailID = nil
        if p == nil {client = nil; reset()}
    }
    func removeFocus() {
        if focus == nil {client = nil}
        focus = nil; inspect = nil; detailID = nil
    }
    func filter(_ c:Int?) {
        focus = nil; inspect = nil; client = c; detailID = nil
    }
    func showEvent(_ e:Event) { inspect = e.project; detailID = e.id }
    func drill(_ p:String) {
        focus = p; inspect = p; detailID = nil; activity = true
    }
    func matching(_ rows:[Event],series:Series) -> [Event] {
        let terms = SearchTerm.parse(search)
        guard pinned != nil || !terms.isEmpty else {return rows}
        return rows.filter { r in
            if let pinned, pinned != series.index(r) {return false}
            if terms.isEmpty {return true}
            let fields = [name(r.project),clients[r.client],r.model]
            return terms.allSatisfy { term in
                if let field = term.field {return fields[field].localizedCaseInsensitiveContains(term.text)}
                return fields.contains {$0.localizedCaseInsensitiveContains(term.text)}
            }
        }
    }
    func projectRows() -> [Event] {
        let rows = data(all:true)
        guard let client else {return rows}
        return rows.filter{$0.client == client}
    }
    func reset() { detailID = nil; pinned = nil; search = ""; activity = false }
    @discardableResult
    func showSubscription(_ schedule:RenewalSchedule,client:Int,on day:Date)->Bool {
        let c=calendar,today=c.startOfDay(for:snapshot.captured)
        guard !privacy,clients.indices.contains(client),let interval=schedule.cycle(on:min(day,today)),
              let last=c.date(byAdding:.day,value:-1,to:interval.upperBound) else {return false}
        let end=min(today,last)
        guard let length=c.dateComponents([.day],from:interval.lowerBound,to:end).day,
              (0..<366).contains(length) else {return false}
        let next=c.dateComponents([.year,.month,.day],from:end)
        // Keep the same civil dates as the custom range if the user removes
        // the subscription pill. Only the current cycle follows a new snapshot.
        let follows=interval.contains(today)
        if ui.subscription?.client==client,ui.subscription?.schedule==schedule,
           ui.subscription?.followsToday==follows,anchor==next,customDays==length+1 {return true}
        period=2;customDays=length+1;anchor=next
        ui.subscription=SubscriptionSelection(schedule:schedule,client:client,followsToday:follows)
        pinned=nil;detailID=nil
        return true
    }
    func range(_ idx:Int, _ off:Int = 0,customDays length:Int? = nil) {
        let lifetime=idx == PeriodRange.allTimeIndex
        let rolling=idx==PeriodRange.last24HoursIndex
        guard periods.indices.contains(idx) || lifetime || rolling,off >= 0 else {return}
        if rolling && off>3_650_000 {return}
        if idx == 2,let length {
            guard let last=calendar.date(byAdding:.day,value:-off,to:snapshot.captured),
                  PeriodRange.validLength(length,through:last) else {return}
        }
        ui.subscription=nil
        period = idx
        rollingOffset = rolling ? off:0
        customDays = idx == 2 ? length:nil
        // A custom interval has two fixed civil dates, including when it ends today.
        anchor = !lifetime && !rolling && (off > 0 || customDays != nil) ? calendar.date(byAdding:.day,value:-off,to:snapshot.captured).map {
            calendar.dateComponents([.year,.month,.day],from:$0)
        } : nil
        pinned = nil; detailID = nil
        if let key = inspect, !data().contains(where:{$0.project == key}) {inspect = nil}
    }
    func adjustedTotal() -> Int? {
        guard period != PeriodRange.allTimeIndex else {return nil}
        if stillChecking || late(Date()) || snapshot.readings.enumerated().contains(where:{ i,r in
            (client == nil || client == i) && !r.absent && !r.paused && (r.unavailable || r.partial || r.pendingRows > 0 || r.recoveryUnverified)
        }) {return nil}
        return data(prior:true).reduce(0){$0+$1.total}
    }
    func data(prior:Bool = false,all:Bool = false) -> [Event] {
        if prior && period == PeriodRange.allTimeIndex {return []}
        if period==PeriodRange.last24HoursIndex {
            let span=PeriodRange(index:period,end:snapshot.captured,rollingOffset:offset+(prior ? 1:0))
            return snapshot.rollingRows(span).filter { e in
                all || ((client == nil || e.client == client) && (focus == nil || e.project == focus))
            }
        }
        let c=client, p=focus
        let rows:[Event]
        if prior {
            let now=snapshot.captured
            guard let reference=try? CompareDates(periodRange,now:now).calendarWindows(at:now).reference else {return []}
            rows=PeriodComparison.candidates(reference,in:snapshot).filter{reference.includes($0.row.date)}
        } else {
            rows=Array(snapshot.slice(offset,offset+span))
        }
        if all || (c == nil && p == nil) {return rows}
        return rows.filter { (c == nil || $0.client == c) && (p == nil || $0.project == p) }
    }
}

// A single consumer serializes vault commits, day changes and wake-up reads.
// Never queue multiple periodic scans while parsing an unusually large file.
final class RefreshSignals {
    let updates:AsyncStream<Void>
    private let continuation:AsyncStream<Void>.Continuation
    func logChanged() {continuation.yield(())}
    var finishUpdates:@Sendable () -> Void {
        { [continuation] in continuation.finish() }
    }
    private var timer:DispatchSourceTimer?
    private var changes:LocalChanges?
    private var observers = [(NotificationCenter,NSObjectProtocol)]()
    init(clock:NotificationCenter = .default, workspace:NotificationCenter = NSWorkspace.shared.notificationCenter,
         interval:TimeInterval? = RefreshPolicy.smart.interval,paths:[String]=[]) {
        let (stream,sink) = AsyncStream.makeStream(of:Void.self,bufferingPolicy:.bufferingOldest(1))
        updates = stream
        continuation = sink
        sink.yield(())
        guard let interval else {return}
        let timer = DispatchSource.makeTimerSource(queue:.global(qos:.utility))
        self.timer=timer
        changes=LocalChanges(paths,sink:sink)
        timer.schedule(deadline:.now()+interval,repeating:interval)
        timer.setEventHandler {sink.yield(())}
        for (center,notification) in [(workspace,NSWorkspace.didWakeNotification),
            (clock,Notification.Name.NSCalendarDayChanged),(clock,.NSSystemClockDidChange),(clock,.NSSystemTimeZoneDidChange)] {
            let token = center.addObserver(forName:notification,object:nil,queue:nil) { _ in sink.yield(()) }
            observers.append((center,token))
        }
        timer.resume()
    }
    deinit {
        timer?.cancel()
        continuation.finish()
        for (center,token) in observers {center.removeObserver(token)}
    }
}

struct RefreshPicker:View {
    let model:Model
    var body:some View {
        Picker(L("刷新频率","Refresh"),selection:Binding(get:{model.refreshPolicy},set:{model.chooseRefresh($0)})) {
            ForEach(RefreshPolicy.allCases,id:\.self) {policy in
                Text(policy.title).tag(policy)
            }
        }
        .pickerStyle(.menu).controlSize(.small)
        .frame(width:AppLanguage.isChinese ? 147:206,alignment:.trailing)
        .disabled(model.clearing || model.loading)
        .accessibilityIdentifier("settings.refreshPolicy")
        .help(model.refreshPolicy.localLabel+L("。",". ")+model.refreshPolicy.onlineLabel+L("。","."))
    }
}

// Pure geometry for both launch restoration and disconnecting a monitor.
// Screen coordinates can be negative. The preferred screen wins ties.
enum WindowPlacement {
    static func fit(_ frame:CGRect,in displays:[CGRect],minimum:CGSize) -> CGRect {
        let screens = displays.filter {!$0.isEmpty && !$0.isInfinite}
        guard var target = screens.first, !frame.isEmpty, !frame.isInfinite else {return frame}
        func overlap(_ rect:CGRect) -> CGFloat {
            let common = rect.intersection(frame)
            return common.isNull ? 0 : common.width * common.height
        }
        for screen in screens.dropFirst() where overlap(screen) > overlap(target) {target = screen}
        let width = max(minimum.width,min(frame.width,target.width))
        let height = max(minimum.height,min(frame.height,target.height))
        let missing = overlap(target) == 0
        let x = missing ? target.midX-width/2 : frame.minX
        let top = missing ? target.midY+height/2 : frame.maxY
        // If minimum size exceeds a display, keep the title bar reachable.
        return CGRect(x:max(target.minX,min(x,target.maxX-width)),
                      y:min(target.maxY,max(target.minY+height,top))-height,
                      width:width,height:height)
    }
}
