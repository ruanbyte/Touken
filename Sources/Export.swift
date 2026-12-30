import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

// Freeze only visible events and their current labels. The event array is
// shared copy-on-write until the exporter releases this snapshot.
struct ActivityExport:Sendable {
    enum Format:String,Sendable {
        case csv,json,report
        func suggestedName(singleProject:Bool)->String {
            if singleProject {return "Touken-Project.json"}
            return self == .report ? "Touken-Sessions.json":"Touken-Usage."+rawValue
        }
    }
    private let net:Bool?
    private let incompleteClients:Set<Int>
    private let events:[Event]
    private let labels:[String:String]
    var count:Int {events.count}
    static func coverageNotice(incomplete:Bool)->String {
        incomplete ? L("部分来源的用量可能不完整，仅导出已读记录。\n","Some sources may be incomplete. Only readable records will be exported.\n") : ""
    }
    private static let columns = ["timestamp_utc","project","tool","model","model_source",
                                  "total_tokens","uncached_input_tokens","cache_read_tokens",
                                  "cache_write_tokens","output_tokens","unclassified_tokens"]

    init(events:[Event],net:Bool?=nil,incomplete:Bool=false,incompleteClients:Set<Int>=[],name:(String)->String) {
        self.incompleteClients=incomplete ? Set(clients.indices):incompleteClients
        self.net=net
        self.events = events
        var names = [String:String]()
        for event in events where names[event.project] == nil {
            let value = name(event.project)
            names[event.project] = value.isEmpty || value.contains("/") ? L("未指定项目","Unassigned") : value
        }
        labels = names
    }

    // Quoting protects commas and double quotes. A leading apostrophe keeps
    // spreadsheet apps from evaluating untrusted folder names as formulas.
    private static func csv(_ value:String) -> String {
        let text = value.components(separatedBy:.controlCharacters).joined(separator:" ")
        let first = text.precomposedStringWithCompatibilityMapping.unicodeScalars.first {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .format
        }
        let guardPrefix = first.map { "=+-@".unicodeScalars.contains($0) } == true ? "'" : ""
        return "\"" + guardPrefix + text.replacingOccurrences(of:"\"",with:"\"\"") + "\""
    }

    // Small in-memory clients and the streaming writer use the same encoder.
    func data(_ format:Format) throws -> Data {
        var result = Data()
        try encode(format) { block,_ in result.append(block) }
        return result
    }

    private func encode(_ format:Format, write:(Data,Int) throws -> Void) throws {
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let csv = format == .csv
        let unknown = csv ? "" : "null"
        // Repeated tool/model/project names are common. Bound the cache even
        // if a different folder appears on every line.
        var quoted = [String:String]()
        func quote(_ text:String) throws -> String {
            if let value = quoted[text] { return value }
            let value = csv ? Self.csv(text) : String(decoding:try JSONEncoder().encode(text),as:UTF8.self)
            if quoted.count < 512 { quoted[text] = value }
            return value
        }
        let includeTimeSource = events.contains { $0.row.archiveTime }
        let includeCumulative = events.contains { $0.row.cumulative }
        let columns = Self.columns + (includeTimeSource ? ["timestamp_source"] : []) +
            (includeCumulative ? ["cumulative"] : []) + (net == nil ? []:["basis","display_tokens"])
        var buffer = csv ? columns.joined(separator:",")+"\r\n" : "["
        // Only this file can link its rows. Do not serialize the underlying
        // session key, account scope or a stable fingerprint of either.
        var sessionNumbers = [String:Int]()
        // An exported name can represent several unrelated project keys.
        // Do not let a reader infer a cross-project trend from the name.
        var ambiguous=[Int:Set<String>]()
        if format == .report {
            var first=[Int:[String:String]]()
            for event in events {
                try Task.checkCancellation()
                guard let label=labels[event.project] else {continue}
                if let key=first[event.client]?[label] {
                    if key != event.project {ambiguous[event.client,default:[]].insert(label)}
                } else {first[event.client,default:[:]][label]=event.project}
            }
        }
        let selection=format == .report ? TurnSelection(events):nil
        let turns=selection?.ordinals ?? [:]
        var timings=[TurnSelection.Key:TurnTiming]()
        for group in selection?.groups ?? [] {timings[group.id]=group.timing}
        let orders=Set(selection?.groups.compactMap { $0.sequence != nil && !$0.sequenceMissing ? $0.id:nil } ?? [])
        for start in stride(from:0,to:count,by:1024) {
            let end = min(start+1024,count)
            try Task.checkCancellation()
            try autoreleasepool {
                for index in start..<end {
                    let event = events[index], row = event.row
                    let stamp = time.string(from:row.date)
                    let timeSource = row.archiveTime ? "archive_page":"logged"
                    let project = try quote(labels[event.project] ?? L("未指定项目","Unassigned"))
                    let tool = try quote(clients[event.client])
                    let selected = row.modelIsSelection
                    let name = row.model
                    let known = !name.isEmpty && name != "—"
                    let model = known ? try quote(name) : unknown
                    let source = known ? (selected ? "\"selected\"" : "\"logged\"") : unknown
                    // The residual is ordinary input only if all other parts were measured.
                    let classified=row.missing.isEmpty
                    let input = classified ? String(row.input) : unknown
                    let read = row.missing.contains(.read) ? unknown : String(row.read)
                    let written = row.missing.contains(.write) ? unknown : String(row.write)
                    let output = row.missing.contains(.output) ? unknown : String(row.output)
                    let rest = classified ? 0 : row.input
                    let basis = net == true ? "excluding_cache_read" : "total"
                    let display = event.amount(net:net ?? false).map(String.init) ?? unknown
                    if csv {
                        buffer += "\"\(stamp)\",\(project),\(tool),\(model),\(source),\(row.total),\(input),\(read),\(written),\(output),\(rest)"
                        if includeTimeSource {buffer += ","+timeSource}
                        if includeCumulative {buffer += row.cumulative ? ",true":",false"}
                        if net != nil {buffer += ","+basis+","+display}
                        buffer += "\r\n"
                    } else {
                        // Keys are constant, names are JSON-encoded, dates are UTC,
                        // and the remaining values are integers or the literal null.
                        if index > 0 { buffer += "," }
                        var provenance = includeTimeSource ? #""timestamp_source":"\#(timeSource)","# : ""
                        if row.cumulative {provenance += #""cumulative":true,"#}
                        if format == .report,incompleteClients.contains(event.client) {provenance += #""coverage_incomplete":true,"#}
                        if format == .report, row.displayGroup != nil || ambiguous[event.client]?.contains(labels[event.project] ?? L("未指定项目","Unassigned"))==true {
                            provenance += #""project_ambiguous":true,"#
                        }
                        // Export only the recognized route in the analysis report.
                        // A private subscription rule is not evidence from the reader.
                        if row.billingRoute == .conflict {
                            provenance += #""billingConflict":true,"#
                        } else if format == .report,let route=row.billingRoute {
                            provenance += #""route":"\#(route.rawValue)","#
                        }
                        if format == .report,row.claudeSidechain {provenance += #""claude_sidechain":true,"#}
                        if format == .report,let primary=row.primaryCall {
                            let evidence=primary ? (clients[event.client]=="Codex" ? "codex_response":"claude_message"):"claude_advisor"
                            provenance += #""call_evidence":"\#(evidence)","#
                            if let worker=row.subagent {
                                provenance += #""subagent":\#(worker ? "true":"false"),"#
                            }
                        }
                        if format == .report, let key = row.sessionKey {
                            if sessionNumbers[key] == nil { sessionNumbers[key] = sessionNumbers.count + 1 }
                            if let number = sessionNumbers[key] {
                                provenance += L(#""session_alias":"会话 \#(number)","#,#""session_alias":"Session \#(number)","#)
                                if let t=row.turnEvidence,let ordinal=turns[.init(session:key,ordinal:t.turn)] {
                                    let task=try quote(t.task)
                                    if let order=t.toolSequence,orders.contains(.init(session:key,ordinal:t.turn)) {
                                        let safe=try quote(order)
                                        provenance += #""tool_sequence":\#(safe),"#
                                    }
                                    var timeFields=""
                                    // A Claude turn can start before a model change even if
                                    // every billed response arrived after it.
                                    if clients[event.client]=="Claude Code",let lo=t.earliest,let hi=t.latest,
                                       lo<=row.date && row.date<=hi {
                                        timeFields += #","turnStart":"\#(time.string(from:lo))","turnEnd":"\#(time.string(from:hi))""#
                                    }
                                    if let timing=timings[.init(session:key,ordinal:t.turn)] {
                                        if timing.ordered,let i=t.checkpointIndex {
                                            timeFields += #","checkpointIndex":\#(i)"#
                                            if let ms=t.checkpointMs {timeFields += #","checkpointMs":\#(ms)"#}
                                        }
                                        if let ms=timing.turnMs {timeFields += #","turnMs":\#(ms)"#}
                                        if let ms=timing.toolWaitMs {timeFields += #","toolWaitMs":\#(ms)"#}
                                    }
                                    provenance += #""turn_evidence":{"turn":\#(ordinal),"turnSize":\#(t.turnSize),"task":\#(task),"failures":\#(t.failures),"retries":\#(t.retries),"reads":\#(t.reads),"repeatedReads":\#(t.repeatedReads)\#(timeFields)},"#
                                }
                            }
                        }
                        if net != nil {provenance += #""basis":"\#(basis)","display_tokens":\#(display),"#}
                        buffer += #"{\#(provenance)"cache_read_tokens":\#(read),"cache_write_tokens":\#(written),"model":\#(model),"model_source":\#(source),"output_tokens":\#(output),"project":\#(project),"timestamp_utc":"\#(stamp)","tool":\#(tool),"total_tokens":\#(row.total),"uncached_input_tokens":\#(input),"unclassified_tokens":\#(rest)}"#
                    }
                }
                if !csv && end == count { buffer += "]" }
                try write(Data(buffer.utf8),end)
                buffer.removeAll(keepingCapacity:true)
            }
        }
        if count == 0 { try write(Data((csv ? buffer : "[]").utf8),0) }
    }

    func prepare(_ format:Format,to target:URL,progress:(Int) throws -> Void = {_ in}) throws -> PendingExport {
        try Task.checkCancellation()
        let pending = try PendingExport(target)
        let file = pending.file
        defer { try? file.close() }
        try encode(format) { block,completed in
            try Task.checkCancellation()
            try file.write(contentsOf:block)
            try progress(completed)
        }
        try Task.checkCancellation()
        try file.synchronize()
        try file.close()
        try Task.checkCancellation()
        return pending
    }
}

// Keep staged output beside the selected file so publication is one rename.
// Never truncate or delete the existing destination during the write.
final class PendingExport:Sendable {
    private struct Stamp:Equatable {
        let device:dev_t, inode:ino_t, size:off_t, seconds:Int, nanos:Int
        static func read(_ path:String) throws -> Stamp? {
            var info = stat()
            guard lstat(path,&info) == 0 else {
                if errno == ENOENT {return nil}
                throw CocoaError(.fileReadUnknown)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {throw CocoaError(.fileWriteNoPermission)}
            return Stamp(device:info.st_dev,inode:info.st_ino,size:info.st_size,
                         seconds:info.st_ctimespec.tv_sec,nanos:info.st_ctimespec.tv_nsec)
        }
    }
    private let path:String, temporary:String
    private let original:Stamp?
    private let device:dev_t, inode:ino_t
    fileprivate let file:FileHandle
    fileprivate init(_ target:URL) throws {
        guard target.isFileURL, !target.hasDirectoryPath else {throw CocoaError(.fileWriteInvalidFileName)}
        path = target.path
        original = try Stamp.read(path)
        temporary = target.deletingLastPathComponent().appendingPathComponent(".token-preview-\(UUID().uuidString).tmp").path
        let fd = Darwin.open(temporary,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0 else {throw CocoaError(.fileWriteUnknown)}
        file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var info = stat()
        guard fstat(fd,&info) == 0 else {
            _ = unlink(temporary)
            throw CocoaError(.fileWriteUnknown)
        }
        device = info.st_dev
        inode = info.st_ino
    }

    private var ownsTemporary:Bool {
        guard let stamp = try? Stamp.read(temporary) else {return false}
        return stamp.device == device && stamp.inode == inode
    }
    deinit { if ownsTemporary { _ = unlink(temporary) } }

    // Serialized with Cancel and privacy changes on the main actor.
    @MainActor func publish() throws {
        try Task.checkCancellation()
        guard ownsTemporary, try Stamp.read(path) == original else {throw CocoaError(.fileWriteFileExists)}
        let result = original == nil ? renamex_np(temporary,path,UInt32(RENAME_EXCL)) : rename(temporary,path)
        guard result == 0 else {throw CocoaError(.fileWriteUnknown)}
    }
}

@MainActor @Observable final class ExportJob {
    static let shared = ExportJob()
    @ObservationIgnored private var worker:Task<PendingExport,Error>?
    @ObservationIgnored private var ticket = UUID()
    private(set) var active = false
    private(set) var percent = 0
    private(set) var cancelling = false
    private(set) var completion:String?
    var failed = false

    func dismissCompletion() { completion = nil }

    func cancel() {
        dismissCompletion()
        guard active else {return}
        cancelling = true
        worker?.cancel()
    }

    @discardableResult
    func start(_ snapshot:ActivityExport,format:ActivityExport.Format,to url:URL,
               allowed:@escaping @MainActor () -> Bool) -> Bool {
        guard !active, allowed() else {return false}
        dismissCompletion()
        active = true
        failed = false
        cancelling = false
        percent = 0
        let id = UUID()
        ticket = id
        let job = Task.detached(priority:.utility) {
            var last = 0
            return try snapshot.prepare(format,to:url) { completed in
                let progress = min(99,completed * 100 / max(1,snapshot.count))
                if progress > last {
                    last = progress
                    Task { @MainActor in
                        if self.active && self.ticket == id { self.percent = max(self.percent,progress) }
                    }
                }
            }
        }
        worker = job
        Task {
            defer { active = false; worker = nil; cancelling = false }
            do {
                let file = try await job.value
                guard !job.isCancelled, allowed() else {throw CancellationError()}
                try file.publish()
                percent = 100
                reportSuccess(snapshot.count, id:id)
            } catch is CancellationError { }
            catch { if !job.isCancelled {failed = true} }
        }
        return true
    }

    private func reportSuccess(_ count:Int,id:UUID) {
        completion = L("已导出 \(count.formatted()) 条记录","Exported \(AppLanguage.count(count.formatted(),"record"))")
        // A previous export's timer must never dismiss a later success.
        Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(2500))
            if let self, self.ticket == id { self.dismissCompletion() }
        }
    }
}

struct ExportMenu:View {
    // The export can outlive its toolbar. Check the same permission at the
    // picker, after the save panel, and just before replacing a destination.
    struct Permission {
        let epoch:Int
        let privacy:Bool
        init(_ model:Model) {
            epoch=model.ui.privacyEpoch
            privacy=model.privacy
        }
        func valid(_ model:Model)->Bool {
            !model.readingBlocked && model.connected && !model.clearing &&
            epoch==model.ui.privacyEpoch && privacy==model.privacy
        }
    }
    private struct Selection:Identifiable {
        let id=UUID()
        let rows:[Event]
        let origin:QueryKey
        let permission:Permission
    }
    let model:Model
    let query:PreviewQuery?
    let compact:Bool
    let filtered:Bool
    init(model:Model,query:PreviewQuery?,compact:Bool=false) {
        self.model=model
        self.query=query
        self.compact=compact
        filtered=model.ui.page == .sessions && model.ui.sessions.inputOnly
    }
    private var events:[Event] {query?.matches ?? []}
    private var allTitle:String {
        L("本期全部 · \(events.count.formatted()) 条记录","All in range · \(AppLanguage.count(events.count.formatted(),"record"))")
    }
    // Only collect the subset on an export action. A zero-row subset is
    // never interchangeable with an unfiltered export.
    func exportRows(all:Bool=false)->[Event] {
        guard !all && filtered else {return events}
        return query?.analytics.inputRecords(in:events) ?? []
    }
    var scopeSummary:String {
        guard query != nil else {return L("正在更新记录…","Updating records…")}
        let privacy=model.privacy ? L("项目名已隐藏","Project names hidden"):L("含显示的项目名","Visible project names included")
        let scope=filtered ? (query?.analytics.inputSelectionTitle ?? L("正在读取…","Loading…")) : L("当前范围 \(events.count.formatted()) 条记录",AppLanguage.count(events.count.formatted(),"record")+" in range")
        return scope+" · "+privacy
    }
    @State private var job = ExportJob.shared
    @State private var choosing:Selection?
    @State private var selected:Selection?
    @State private var scopeChanged=false
    var body:some View {
        HStack(spacing:0) {
            if job.active {
                Button {job.cancel()} label:{
                    HStack(spacing:4) {
                        Text(job.cancelling ? L("取消中","Canceling") : "\(job.percent)%").font(.caption.monospacedDigit())
                        Image(systemName:"xmark.circle.fill")
                    }
                }.buttonStyle(.plain).disabled(job.cancelling).fixedSize().help(L("取消导出","Cancel Export"))
                .accessibilityLabel(L("取消导出","Cancel Export")).accessibilityValue("\(job.percent)%")
                .accessibilityIdentifier("export-cancel")
            } else {
                let action = (compact ? L("更多操作与导出 · ","More actions and export · "):L("导出 · ","Export · "))+scopeSummary+(filtered && query != nil ? "\n"+allTitle:"")
                Menu {
                    Text(scopeSummary)
                    Divider()
                    formats(all:false)
                        .disabled(events.isEmpty || (filtered && query?.analytics.inputRecordCount==0))
                    if filtered && query != nil {
                        Divider()
                        Menu(allTitle) {formats(all:true)}.disabled(events.isEmpty)
                            .accessibilityIdentifier("export-all")
                    }
                    if compact {
                        Divider()
                        Button {MenuController.shared.toggle()} label:{Label(L("菜单栏面板","Menu Bar Panel"),systemImage:"menubar.rectangle")}
                            .accessibilityIdentifier("toolbar.menuPanel")
                        if !model.sidebarVisible {
                            Picker(L("外观","Appearance"),selection:Binding(get:{model.ui.appearance},set:{model.ui.appearance=$0})) {
                                Text(L("跟随系统","Automatic")).tag(0)
                                Text(L("浅色","Light")).tag(1)
                                Text(L("深色","Dark")).tag(2)
                            }
                        }
                    }
                } label:{
                    Image(systemName:compact ? "ellipsis.circle":job.completion == nil ? "square.and.arrow.up":"checkmark")
                        .font(.system(size:15,weight:job.completion == nil ? .regular:.semibold))
                        .offset(y:job.completion == nil ? -1:0)
                        .frame(width:31,height:31).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(!compact && events.isEmpty)
                .accessibilityLabel(action)
                .accessibilityValue(job.completion ?? "")
                .accessibilityIdentifier("activity-export")
                .help(job.completion.map { $0 + "\n" + action } ?? action)
            }
        }
        .onChange(of:job.completion) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .sheet(item:$choosing,onDismiss:finishChoosing) { scope in
            EditorExportPicker(model:model,events:scope.rows,origin:scope.origin,cancel:{choosing=nil}) { rows in
                guard choosing?.id==scope.id,model.ui.choosingExportProject else {return}
                guard scope.permission.valid(model),let key=rows.first?.project,
                      rows.allSatisfy({$0.project==key && $0.row.displayGroup==nil}) else {
                    choosing=nil
                    return
                }
                selected=Selection(rows:rows,origin:scope.origin,permission:scope.permission)
                choosing=nil
            }
        }
        .onChange(of:model.ui.privacyEpoch) {cancelChoice();job.cancel()}
        .onChange(of:model.privacy) {cancelChoice();job.cancel()}
        .onDisappear {
            // A pending picker belongs to this menu. Once Save is confirmed,
            // the shared job owns the snapshot and rechecks it before publishing.
            cancelChoice()
            if model.readingBlocked || !model.connected || model.clearing {job.cancel()}
        }
        .alert(L("导出范围已变化","The export range changed"),isPresented:$scopeChanged) {
            Button(L("好","OK"),role:.cancel) {}
        } message:{
            Text(L("请核对当前范围，然后重新选择要导出的记录。","Check the current range, then select the records to export again."))
        }
        .alert(L("未能导出记录","Couldn’t export records"),isPresented:$job.failed) {
            Button(L("好","OK"),role:.cancel) {}
        } message:{
            Text(L("请确认保存位置可写，且目标文件未被其他程序更改，然后重试。","Check that you can write to this folder and that another app hasn’t changed the file. Then try again."))
        }
    }

    @ViewBuilder private func formats(all:Bool)->some View {
        let prefix=all ? "export-all-":"export-"
        Button(L("导出 CSV 表格…","Export CSV Spreadsheet…")) {save(.csv,all:all)}.accessibilityIdentifier(prefix+"csv")
        Button(L("导出 JSON 数据…","Export JSON Data…")) {save(.json,all:all)}.accessibilityIdentifier(prefix+"json")
        Button(L("导出会话分析 JSON（含会话编号）…","Export Session Analysis JSON with IDs…")) {save(.report,all:all)}.accessibilityIdentifier(prefix+"report")
        Divider()
        Button(L("导出单个项目…","Export a Single Project…")) {
            let rows=exportRows(all:all)
            guard let query,!rows.isEmpty,!job.active,!model.settingsLocked else {return}
            guard query.key.matchesExportScope(model) else {scopeChanged=true;return}
            selected=nil
            choosing=Selection(rows:rows,origin:query.key,permission:Permission(model))
            model.ui.choosingExportProject=true
        }.accessibilityIdentifier(prefix+"editor")
    }
    private func cancelChoice() {
        selected=nil;choosing=nil
        model.ui.choosingExportProject=false
    }
    private func finishChoosing() {
        defer {selected=nil;model.ui.choosingExportProject=false}
        guard model.ui.choosingExportProject,let selected,selected.permission.valid(model) else {return}
        save(.report,project:selected.rows,origin:selected.origin)
    }
    @MainActor private func save(_ format:ActivityExport.Format,project:[Event]?=nil,all:Bool=false,origin:QueryKey?=nil) {
        guard !job.active else {return}
        job.dismissCompletion()
        let permission=Permission(model)
        guard permission.valid(model) else {return}
        // The calendar may change while the picker is dismissing. Once Save
        // is shown its date and bytes are fixed; only permission can expire.
        guard let key=origin ?? query?.key,key.matchesExportScope(model) else {scopeChanged=true;return}
        let (panel,snapshot)=preparedExport(format,project:project,all:all,origin:key)
        guard snapshot.count>0 else {return}
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else {return}
        guard job.start(snapshot,format:format,to:url,allowed:{permission.valid(model)})
        else { job.failed = true; return }
    }

    @MainActor func coverageGaps(for events:[Event],in bounds:Range<Date>?=nil)->Set<Int> {
        let range=bounds ?? model.usageBounds
        guard !range.isEmpty else {return []}
        // A failed or excluded source may have no rows in the export. A
        // deliberately paused source matters only for its retained history.
        let gaps=model.analysisGaps(in:range,includingPaused:false)
        return Set(model.matchingUsageTools.filter { i in
            gaps.contains(i) || model.sync.unverified.contains(clients[i]) ||
            (model.paused.contains(clients[i]) && events.contains{$0.client==i})
        })
    }
    // The panel and the bytes always describe one immutable selection.
    @MainActor func preparedExport(_ format:ActivityExport.Format,project:[Event]?=nil,all:Bool=false,origin:QueryKey?=nil) -> (NSSavePanel,ActivityExport) {
        let events=project ?? exportRows(all:all)
        let privacy=model.privacy
        let period=origin?.period ?? query?.key.period ?? model.periodRange
        let range=model.ui.report?.bounds ?? period.bounds
        let bounds=model.ui.filter.time?.clamped(to:range) ?? range
        let gaps=coverageGaps(for:events,in:bounds)
        let snapshot = ActivityExport(events:events,net:model.ui.net,incompleteClients:gaps,name:model.name)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .json]
        panel.nameFieldStringValue = format.suggestedName(singleProject:project != nil)
        panel.canCreateDirectories = true
        panel.title = L("导出记录","Export Records")
        if project != nil {
            panel.title=L("导出单个项目","Export a Single Project")
            panel.prompt=L("导出","Export")
        }
        let scope = privacy ? L("项目名已隐藏","Project names hidden") : L("含当前显示的项目名","Includes visible project names")
        let interval = model.ui.report?.title ?? period.caption
        let sum = UsageSum(events,net:model.ui.net)
        let coverage = model.exportCoverageExplanation(gaps,in:bounds)
        let f=model.ui.filter
        let labels=[f.client.map{clients[$0]},f.project.map{model.name($0)},f.model.map{RankKind.model.name($0,model:model)},
                    f.agent?.localizedTitle,f.session == nil ? nil:f.sessionTitle,f.time == nil ? nil:f.timeTitle,
                    model.ui.page == .activity && !model.search.isEmpty ? L("含搜索条件","Includes search filters"):nil].compactMap{$0}
        let summary=labels.isEmpty ? "" : " · "+labels.joined(separator:" / ")
        let fields = model.ui.net ? L("display_tokens 已扣除缓存读取，文件同时保留原始总量和缓存明细。","The display_tokens field excludes cache reads. The original totals and cache details are included. ") : L("display_tokens 为原始总量，包含缓存读取和写入。","The display_tokens field includes cache reads and writes. ")
        let roles = format == .report && events.contains(where:{$0.row.subagent != nil}) ? L("含已核实的 Codex 代理归属。","Includes verified Codex agent roles. "):""
        let routes = format == .report && events.contains(where:{$0.row.billingRoute != nil}) ? L("含可识别的计费渠道，不含手动标记。","Includes detected billing sources, excluding manual overrides. "):""
        let sessions = format == .report ? (routes+roles+(model.analyzesTurns ? L("含可核实的轮次、任务类型和重试等统计。","Includes verified turn, task, and retry statistics. "):"")+L("每条记录可按文件内的会话编号分组。无编号的记录仍会保留，不含对话原文。\n","Group records by their file-local session IDs. Records without IDs are kept. Chat text is never included.\n")) : ""
        let editor=project?.first.map{L("仅导出「","Exporting only “")+model.name($0.project)+L("」的会话统计（JSON）。\n","” as a JSON file with session statistics.\n")} ?? ""
        let listReminder = project == nil && filtered ? (all ? allTitle : (query?.analytics.inputSelectionTitle ?? ""))+"\n":""
        panel.message = editor + coverage + listReminder + interval + summary + L("\n将导出 \(events.count.formatted()) 条记录，\(scope)。\n","\nExporting \(AppLanguage.count(events.count.formatted(),"record")). \(scope).\n") + sessions +
            model.ui.basis + " · " + sum.exact + "\n" + fields + L("时间使用 UTC，缺失值留空或标为 null。","Times are in UTC. Missing values are blank or null.")
        return (panel,snapshot)
    }
}
