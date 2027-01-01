import Foundation
import Darwin
import CoreServices
import AppKit
import UsageCore

enum RefreshPolicy:String,CaseIterable {
    case smart, minute, five, fifteen, thirty, manual
    static let key="refreshPolicy"
    static func load(_ prefs:UserDefaults?) -> Self {
        prefs?.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .smart
    }
    var interval:TimeInterval? {
        switch self {
        case .smart: return 120 // Safety check for missed events or a newly installed source.
        case .minute: return 60
        case .five: return 300
        case .fifteen: return 900
        case .thirty: return 1800
        case .manual: return nil
        }
    }
    var onlineInterval:TimeInterval? {interval.map{max(120,$0)}}
    var title:String {
        if self == .smart {return L("智能刷新","Smart refresh")}
        if let interval {return L("每 \(Int(interval/60)) 分钟","Every \(Int(interval/60)) min")}
        return L("仅手动","Manual only")
    }
    var onlineFrequency:String? {onlineInterval.map{L("每 \(Int($0/60)) 分钟","Every \(Int($0/60)) min")}}
    var onlineLabel:String {onlineFrequency.map{L($0+"查询一次额度","Touken checks quotas "+$0.lowercased())} ?? L("额度需手动刷新","Refresh quotas manually")}
    var quotaVisibilityHint:String? {
        guard let seconds=onlineInterval else {
            return L("读数满 5 分钟或重置后隐藏。请手动更新额度，读数中断会影响剩余时长估算。",
                     "Readings disappear after 5 minutes or at reset. Refresh manually. Gaps can prevent time estimates.")
        }
        guard seconds>OnlineWindow.validity else {return nil}
        let gap=Int((seconds-OnlineWindow.validity)/60)
        return L("读数满 5 分钟或重置后隐藏。按此频率，每次查询前可能有约 \(gap) 分钟看不到额度，也可能无法估算剩余时长。",
                 "Readings disappear after 5 minutes or at reset. This leaves about \(gap) minutes without a reading between checks and can prevent time estimates.")
    }
    var localLabel:String {
        switch self {
        case .smart: return L("本机记录变化时自动更新，每 2 分钟再检查一次","Refresh when local records change and check again every two minutes")
        case .manual: return L("点击「重新读取」更新本机记录","Click Rescan to refresh local records")
        case .minute: return L("每分钟检查一次本机记录","Check local records every minute")
        default: return L(title+"检查一次本机记录","Touken checks local records "+title.lowercased())
        }
    }
}

// One stream for each active reader. Never inspect or retain paths from
// event payloads. The normal reader validates and opens only its own roots.
final class LocalChanges {
    private final class Sink {
        let updates:AsyncStream<Void>.Continuation
        init(_ updates:AsyncStream<Void>.Continuation) {self.updates=updates}
    }
    private let stream:FSEventStreamRef
    init?(_ paths:[String],sink:AsyncStream<Void>.Continuation) {
        guard !paths.isEmpty else {return nil}
        let target=Sink(sink)
        var context=FSEventStreamContext(version:0,info:Unmanaged.passUnretained(target).toOpaque(),
            retain:{ ptr in
                guard let ptr else {return nil}
                return UnsafeRawPointer(Unmanaged<Sink>.fromOpaque(ptr).retain().toOpaque())
            },release:{ ptr in if let ptr {Unmanaged<Sink>.fromOpaque(ptr).release()} },copyDescription:nil)
        let flags=kFSEventStreamCreateFlagFileEvents
        let created=withExtendedLifetime(target) {
            FSEventStreamCreate(nil,{ _,ctx,_,_,_,_ in
                if let ctx {Unmanaged<Sink>.fromOpaque(ctx).takeUnretainedValue().updates.yield(())}
            },&context,paths as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,FSEventStreamCreateFlags(flags))
        }
        guard let created else {return nil}
        FSEventStreamSetDispatchQueue(created,DispatchQueue.global(qos:.utility))
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream=created
    }
    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

// Directory events can arrive only when a long-running writer closes its
// log. Watch a bounded set of verified files and coalesce bursts without
// postponing an already scheduled read. These events never carry log data.
private final class OpenLogChanges {
    private static let queue=DispatchQueue(label:"Touken.logChanges",qos:.utility)
    private weak var channel:RefreshSignals?
    private var sources=[String:DispatchSourceFileSystemObject]()
    private var scheduled=false
    init(_ channel:RefreshSignals) {self.channel=channel}
    deinit {for source in sources.values {source.cancel()}}

    func replace(with files:[PreviewLogFile]) {
        Self.queue.async { [weak self] in
            guard let self else {return}
            let current=Set(files.map(\.id))
            for id in sources.keys where !current.contains(id) {
                sources.removeValue(forKey:id)?.cancel()
            }
            for file in files where sources[file.id] == nil {
                let id=file.id
                sources[id]=file.watch(on:Self.queue,catchUp:{ [weak self] in self?.schedule() }) { [weak self] in
                    self?.changed(id)
                }
            }
        }
    }
    private func changed(_ id:String) {
        if let source=sources[id],!source.data.isDisjoint(with:[.delete,.rename,.link,.revoke]) {
            sources.removeValue(forKey:id)?.cancel()
        }
        schedule()
    }
    private func schedule() {
        guard !scheduled else {return}
        scheduled=true
        Self.queue.asyncAfter(deadline:.now()+1.5) { [weak self] in
            self?.scheduled=false
            self?.channel?.logChanged()
        }
    }
}

extension Reading {
    var paused:Bool { issues.contains("paused") }
    var unavailable:Bool {
        paused || absent || files == 0 || (events == 0 && issues.contains("invalid")) ||
        !Set(issues).isDisjoint(with:["storage","retained","inaccessible","capacity","unsupported","unfinished"])
    }
}

struct SyncLog {
    private var lateAfter:TimeInterval = 15
    mutating func configure(_ policy:RefreshPolicy) {
        lateAfter=policy.interval.map{$0+15} ?? .infinity
    }
    mutating func showSavedChecks() {
        checks=successful
        checked=successful.values.max()
    }
    private(set) var checked:Date?
    private(set) var successful = [String:Date]()
    private(set) var unverified = Set<String>()

    // A cancelled read can already have committed the ledger. Keep those
    // rows, but never attach an earlier successful check to a newer write.
    mutating func reconcileSaved(_ reading: Reading) {
        guard !reading.paused, reading.events > 0 || reading.restoredWrite != nil else {return}
        if let write=reading.restoredWrite, let success=successful[reading.tool], write<=success {return}
        forget(reading.tool)
        checked=checks.values.max()
        unverified.insert(reading.tool)
    }
    private(set) var recovered = [String:Date]()
    private var interrupted = Set<String>()
    private(set) var checks = [String:Date]()
    static func restored(_ preferences:UserDefaults = .standard) -> SyncLog {
        var log = SyncLog()
        if let saved = preferences.dictionary(forKey:"sourceLastSuccess") as? [String:Date] {
            log.successful = saved.filter {clients.contains($0.key) && $0.value <= Date()}
        }
        return log
    }
    func persist(_ preferences:UserDefaults = .standard) {
        if preferences.dictionary(forKey:"sourceLastSuccess") as? [String:Date] != successful {
            preferences.set(successful,forKey:"sourceLastSuccess")
        }
    }
    func late(_ tool:String,at now:Date) -> Bool {
        checks[tool].map {now.timeIntervalSince($0) > lateAfter} ?? false
    }

    mutating func record(_ readings:[Reading], at time:Date) {
        for r in readings {
            if r.paused { forget(r.tool); continue }
            // A force read skips restore. If it surfaces a newer ledger on
            // failure, invalidate the stale success but keep this attempt.
            if r.unavailable && r.restoredWrite != nil {reconcileSaved(r)}
            checks[r.tool] = time
            if r.unavailable {
                if !r.absent || successful[r.tool] != nil {interrupted.insert(r.tool)}
            } else {
                if interrupted.remove(r.tool) != nil {recovered[r.tool] = time}
                unverified.remove(r.tool)
                successful[r.tool] = time
            }
        }
        checked = time
    }
    mutating func forget(_ tool:String) {
        unverified.remove(tool)
        checks[tool] = nil
        successful[tool] = nil
        recovered[tool] = nil
        interrupted.remove(tool)
    }
    func delayed(at now:Date) -> Bool {
        guard let checked else {return false}
        return now.timeIntervalSince(checked) > lateAfter
    }
}

// A reversible, whole-provider move after the sole writer exits. Reject
// unexpected content, hard links and symlinks instead of moving user files.
enum CacheControl {
    // Only inspect the app's own directory entries. Never open a paused
    // ledger or the original tool logs to decide whether to offer clearing.
    private static func files(_ tool:String,in base:URL) throws -> [URL] {
        guard clients.contains(tool) else {throw LocalError.invalid}
        let dir = base.appendingPathComponent(tool,isDirectory:true)
        for folder in [base,dir] {
            let fd = open(folder.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
            if fd < 0 && errno == ENOENT {return []}
            guard fd >= 0 else {throw LocalError.notPermitted}
            defer {close(fd)}
            var info = stat()
            guard fstat(fd,&info)==0, info.st_uid==geteuid(), info.st_mode & 0o077 == 0
            else {throw LocalError.notPermitted}
        }
        return try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
    }
    static func hasHistory(_ tool:String,in sources:LiveSources) throws -> Bool {
        try !files(tool,in:sources.storage).isEmpty
    }
    static func clear(_ tool:String, in base:URL,
                      move:(URL)throws->Void = { try FileManager.default.trashItem(at:$0,resultingItemURL:nil) }) throws {
        let contents=try files(tool,in:base)
        guard !contents.isEmpty else {return}
        var allowed:Set<String> = ["display.json","summaries-v2.sqlite","summaries-v2.sqlite-wal","summaries-v2.sqlite-shm","summaries-v2.sqlite-journal"]
        if tool == "Codex" {allowed.insert("archive-witnesses-v1.bin")}
        for item in contents {
            var info = stat()
            guard allowed.contains(item.lastPathComponent), lstat(item.path,&info)==0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1
            else {throw LocalError.notPermitted}
        }
        try move(base.appendingPathComponent(tool,isDirectory:true))
    }
    static func clear(_ tool:String,in sources:LiveSources) throws {
        try clear(tool,in:sources.storage)
    }
}

// One single-writer reader per tool. Only a tiny immutable update crosses
// from each worker. The consumer owns the reconciled snapshot and UI order.
struct SourceUpdate {
    let epoch:Int
    let index:Int
    let reading:Reading
    let changed:Bool
    let checked:Date?
    let forced:Bool
}

// Every source has a separate cancellation boundary. Replacement waits for
// the previous writer of that same ledger, never for unrelated providers.
final class LiveSources {
    private struct Slot {
        var paused:Bool
        var epoch = 0
        var task:Task<Void,Never>?
        // A forced recheck replaces the reader. Keep the last accepted rows
        // available if the new reader cannot open its ledger.
        var latest:Reading?
    }
    private let lock = NSLock()
    private var slots:[Slot]
    private var pending = [SourceUpdate]()
    private let wake = AsyncStream.makeStream(of:Void.self,bufferingPolicy:.bufferingNewest(1))
    private let home:URL
    fileprivate let storage:URL
    private let overrideInterval:TimeInterval?
    private var policy:RefreshPolicy = .smart
    private var running = false
    private var turnPermit:TurnPermission?
    // Changing authorization retires in-flight updates exactly like pausing
    // their sources. It never enables a paused source or another provider.
    @discardableResult func analyzeTurns(using permit:TurnPermission?) -> Set<Int> {
        lock.withLock {
            guard turnPermit !== permit else {return []}
            turnPermit=permit
            var changed=Set<Int>()
            guard running else {return changed}
            for i in slots.indices where !slots[i].paused && TurnPermission.supports(i) {
                slots[i].epoch += 1
                slots[i].task?.cancel()
                let needsPreview = slots[i].latest == nil
                if permit != nil || policy != .manual || needsPreview {
                    start(i,force:permit != nil,restore:needsPreview)
                    changed.insert(i)
                }
            }
            return changed
        }
    }
    private var intercept:(@Sendable (Int) async -> Void)?
    init(home:URL = FileManager.default.homeDirectoryForCurrentUser,storage:URL = History.location,
         paused:Set<String>,interval:TimeInterval? = nil) {
        self.home = home
        self.storage = storage
        self.overrideInterval = interval
        slots = clients.map { Slot(paused:paused.contains($0)) }
    }
    func excludeBeforeStart(_ tools:Set<String>) {
        lock.withLock {
            precondition(!running)
            for i in slots.indices where tools.contains(clients[i]) {slots[i].paused=true}
        }
    }
    var active:Set<Int> {lock.withLock {Set(slots.indices.filter{!slots[$0].paused})}}
    func current(_ event:SourceUpdate) -> Bool {
        lock.withLock {slots[event.index].epoch == event.epoch}
    }
    private func prior(_ i:Int,epoch:Int) -> Reading? {
        lock.withLock {slots[i].epoch == epoch ? slots[i].latest : nil}
    }
    private func enqueue(_ update:SourceUpdate) {
        lock.withLock {
            guard running, slots[update.index].epoch == update.epoch else {return}
            pending.append(update)
            wake.continuation.yield(())
        }
    }
    func accept(_ batch:[SourceUpdate]) {
        lock.withLock {
            for item in batch where slots[item.index].epoch == item.epoch {
                slots[item.index].latest = item.reading.paused ? nil : item.reading
            }
        }
    }
    // Called under lock. No worker owns a second reader while the previous
    // one can still touch this source's storage.
    private func start(_ i:Int,force:Bool,restore:Bool=true) {
        let old = slots[i].task, epoch = slots[i].epoch
        let provider = Provider.quickConnections[i]
        slots[i].task = Task.detached(priority:.utility) { [weak self,home,storage,policy,overrideInterval,intercept,turnPermit] in
            await old?.value
            guard !Task.isCancelled else {return}
            let reader = Reader(provider,home:home,storage:storage)
            var forced = force
            if !force && restore {
                let saved:Reading
                do {saved = try reader.restore(now:Date())}
                catch {saved = reader.failed(error)}
                if policy == .manual || saved.events > 0 || saved.pendingRows > 0 {
                    self?.enqueue(SourceUpdate(epoch:epoch,index:i,reading:saved,changed:true,checked:nil,forced:false))
                }
                if policy == .manual {return}
            }
            var roots=[String]()
            if policy == .smart && overrideInterval == nil {
                roots=Reader.directories(provider,home:home,presenceOnly:true)
                if provider == .codex && turnPermit?.titles==true {roots.append(".codex/session_index.jsonl")}
                if provider == .grokBuild {roots.append("Library/Application Support/Cursor/User/globalStorage")}
            }
            let channel=RefreshSignals(interval:policy == .manual ? nil : overrideInterval ?? policy.interval,
                                       paths:roots.map{home.appendingPathComponent($0).path})
            reader.trackOpenLogs = !roots.isEmpty && (provider == .codex || provider == .claude)
            let changes=reader.trackOpenLogs ? OpenLogChanges(channel):nil
            // The timer only wakes the existing serial worker. Never run
            // a second scanner or writer against a live ledger.
            var maintenance:Task<Void,Never>?
            let finished = DispatchSemaphore(value:0)
            var exitObserver:NSObjectProtocol?
            if provider == .codex && policy == .smart {
                exitObserver = NotificationCenter.default.addObserver(
                    forName:NSApplication.willTerminateNotification,object:nil,queue:nil
                ) { [finish = channel.finishUpdates] _ in
                    finish()
                    _ = finished.wait(timeout:.now()+1.5)
                }
            }
            defer {
                maintenance?.cancel()
                finished.signal()
                if let exitObserver {NotificationCenter.default.removeObserver(exitObserver)}
                withExtendedLifetime(channel) {}
            }
            for await _ in channel.updates {
                if Task.isCancelled {break}
                await intercept?(i)
                if Task.isCancelled {break}
                let value:Reading, changed:Bool
                do {
                    let result = try autoreleasepool {
                        try reader.read(now:Date(),force:forced,analyzeTurns:turnPermit != nil,permit:turnPermit)
                    }
                    value = result.reading
                    changed = result.changed
                    changes?.replace(with:reader.activeLogs)
                } catch is CancellationError {break}
                catch {
                    changes?.replace(with:[])
                    value = reader.failed(error,prior:self?.prior(i,epoch:epoch)); changed = true
                }
                if Task.isCancelled {break}
                self?.enqueue(SourceUpdate(epoch:epoch,index:i,reading:value,changed:changed,checked:Date(),forced:forced))
                if policy == .manual {break}
                forced = false
                maintenance?.cancel()
                reader.checkpointIfDue(at:policy == .smart ? ProcessInfo.processInfo.systemUptime : .infinity)
                if let due = reader.resumeDue {
                    maintenance = Task { [weak channel] in
                        let delay = max(0,due - ProcessInfo.processInfo.systemUptime)
                        do {try await Task.sleep(for:.seconds(delay))} catch {return}
                        if !Task.isCancelled {channel?.logChanged()}
                    }
                }
            }
            if !Task.isCancelled {reader.checkpointIfDue(at:.infinity)}
        }
    }
    @discardableResult func configure(_ selection:RefreshPolicy) -> Set<Int> {
        lock.withLock {
            guard policy != selection else {return []}
            policy=selection
            var pending=Set<Int>()
            for i in slots.indices where !slots[i].paused {
                // An initial or post-restore preview belongs to the local
                // history, independent of the scan policy. Never reload a
                // cancelled scan over a snapshot already accepted by the UI.
                let needsPreview = slots[i].latest == nil
                if running {
                    slots[i].epoch += 1
                    slots[i].task?.cancel()
                }
                if policy != .manual || needsPreview {
                    pending.insert(i)
                    if running {start(i,force:false,restore:needsPreview)}
                }
            }
            return pending
        }
    }
    func recheck(_ index:Int? = nil) {
        lock.withLock {
            for i in slots.indices where !slots[i].paused && (index == nil || i == index) {
                slots[i].epoch += 1
                slots[i].task?.cancel()
                if running {start(i,force:true)}
            }
        }
    }
    func suspend(_ i:Int) async {_ = await suspend([i])}
    // Return only accepted readings, never cancelled work. A failed change
    // can preserve them without retaining any rows in a paused slot.
    @discardableResult func suspend(_ indices:Set<Int>) async -> [Int:Reading] {
        var accepted=[Int:Reading]()
        let tasks = lock.withLock {
            indices.compactMap {i in
                slots[i].epoch += 1
                slots[i].paused = true
                accepted[i] = slots[i].latest
                slots[i].latest = nil
                slots[i].task?.cancel()
                return slots[i].task
            }
        }
        for task in tasks {await task.value}
        return accepted
    }
    func confirmPause(_ i:Int) {
        let epoch = lock.withLock {slots[i].epoch}
        enqueue(SourceUpdate(epoch:epoch,index:i,reading:Reading(tool:clients[i],issues:["paused"]),
                             changed:true,checked:nil,forced:false))
    }
    enum Restart {
        case requested
        case maintenance(keeping:Reading?)
    }
    // Only an explicit resume forces a scan. The return value tells the
    // model whether a new preview or check will complete its loading state.
    @discardableResult func resume(_ i:Int,after restart:Restart = .requested)->Bool {
        lock.withLock {
            guard slots[i].paused else {return false}
            slots[i].paused = false
            slots[i].epoch += 1
            switch restart {
            case .requested:
                if running {start(i,force:true)}
            case .maintenance(let prior):
                slots[i].latest=prior
                if prior != nil && policy == .manual {return false}
                if running {start(i,force:false,restore:prior==nil)}
            }
            return true
        }
    }
    static func nextFrame(_ state:[Reading],previous:Snapshot,batch:[SourceUpdate]) -> Snapshot? {
        if previous.readings.isEmpty || batch.contains(where:{$0.changed}) {
            return Snapshot(state,previous:previous)
        }
        // A manual restore has no check time. A frozen menu report keeps
        // its own cutoff even while the main dashboard moves forward.
        guard let checked = batch.compactMap({$0.reading.unavailable ? nil : $0.checked}).max() else {return nil}
        return previous.afterIdleCheck(at:checked)
    }
    static func merging(_ batch:[SourceUpdate],into previous:Snapshot,paused:Set<String>)->Snapshot? {
        var state=previous.readings
        if state.count != clients.count {
            state=clients.map {Reading(tool:$0,issues:[paused.contains($0) ? "paused":"checking"])}
        }
        for item in batch {state[item.index]=item.reading}
        return nextFrame(state,previous:previous,batch:batch)
    }
    // The consumer owns the last accepted frame. A cancelled projection must
    // not become the baseline for another tool's later manual refresh.
    func consume(beforeRead:(@Sendable (Int) async -> Void)? = nil,
                 deliver:([SourceUpdate]) async -> Void) async {
        let enabled = lock.withLock {
            intercept = beforeRead
            running = true
            let enabled = Set(slots.indices.filter{!slots[$0].paused})
            for i in enabled {start(i,force:slots[i].epoch != 0)}
            return enabled
        }
        if enabled.isEmpty {confirmPause(0)}
        for await _ in wake.stream {
            if Task.isCancelled {break}
            // Bound the batch window even if one provider never responds.
            do {try await Task.sleep(for:.milliseconds(55))} catch {break}
            let batch = lock.withLock {
                defer {pending.removeAll(keepingCapacity:true)}
                return pending.filter {slots[$0.index].epoch == $0.epoch}
            }
            guard !batch.isEmpty else {continue}
            if Task.isCancelled {break}
            await deliver(batch)
        }
        let tasks = lock.withLock {
            running = false
            let tasks = slots.compactMap(\.task)
            for t in tasks {t.cancel()}
            return tasks
        }
        for task in tasks {await task.value}
        wake.continuation.finish()
    }
    func run(previous:Snapshot, beforeRead:(@Sendable (Int) async -> Void)? = nil,
             deliver:@escaping ([SourceUpdate],Snapshot?) async -> Void) async {
        var frame=previous
        await consume(beforeRead:beforeRead) { batch in
            let enabled=active
            let paused=Set(clients.indices.filter{!enabled.contains($0)}.map{clients[$0]})
            let next=Self.merging(batch,into:frame,paused:paused)
            if let next {frame=next}
            accept(batch)
            await deliver(batch,next)
        }
    }
}
