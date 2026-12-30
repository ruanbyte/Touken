import SwiftUI
import Darwin

// A report is a local observation. Never join a manually entered name to a usage record.
struct DetectionSummary: Codable, Identifiable {
    let id:UUID
    let date:Date
    let source:String
    let target:String
    let count:Int
    let version:String
    let report:DetectionReport

    var best:String? {
        guard ["scored","partial"].contains(report.decision) else{return nil}
        return report.results.first?.display_name
    }
    var calibrated:Bool {
        count==3 && report.decision=="scored" && report.probability_status=="reference_calibrated"
    }
    static func label(_ raw:String)->String {
        let name=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard name.count<=80,!name.contains("@"),!name.contains("://"),!name.hasPrefix("/"),
              !name.hasPrefix("~"),!name.lowercased().contains("sk-"),
              name.rangeOfCharacter(from:.controlCharacters)==nil else{return ""}
        return name
    }
}

@MainActor final class DetectionWorkspace:ObservableObject {
    let session:DetectionSession
    var onOpen:()->Void={}
    private let preferences:UserDefaults?
    private let file:URL?
    private var expiry:Timer?
    private static let retention:TimeInterval=30*86400
    private static let historyLimit=8*1024*1024
    private enum HistoryIssue:Error {case oversized}
    private static func historyMessage(_ error:Error)->String {
        if case HistoryIssue.oversized=error {
            return L("检测摘要超过 8 MB，已保留原文件并暂停保存。请先备份，再清理检测历史。","Test summaries exceed 8 MB. The original file is intact and saving is paused. Back it up before clearing test history.")
        }
        return L("无法读写检测历史。请检查文件内容、权限和可用空间。","Can’t access test history. Check the file, permissions, and available space.")
    }
    static func historyFile(nextTo folder:URL)->URL {
        folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent+".detections.json",isDirectory:false)
    }

    // Expiry cannot depend on reopening the detection page. Until that
    // page owns the store, keep just a deadline, no clipboard or engine.
    static func maintainHistory(for model:Model,nextTo folder:URL) {
        guard model.activeDetection==nil,
              let records=try? load(historyFile(nextTo:folder)) else{return}
        _=deadline(records) { [weak model] in
            if let model {maintainHistory(for:model,nextTo:folder)}
        }
    }
    private static func deadline(_ records:[DetectionSummary],action:@escaping @MainActor ()->Void)->Timer? {
        guard let first=records.map(\.date).min() else{return nil}
        let timer=Timer(fire:first.addingTimeInterval(retention),interval:0,repeats:false) {_ in
            MainActor.assumeIsolated {action()}
        }
        RunLoop.main.add(timer,forMode:.common)
        return timer
    }
    private static func load(_ file:URL,editing:((inout [DetectionSummary])->Void)?=nil)throws->[DetectionSummary] {
        let fd=open(file.path,O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC)
        if fd<0 && errno==ENOENT {
            var records=[DetectionSummary]()
            editing?(&records)
            if !records.isEmpty {try store(records,at:file)}
            return records
        }
        guard fd>=0 else {throw CocoaError(.fileReadNoPermission)}
        defer {close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT==S_IFREG,
              info.st_uid==geteuid(),info.st_nlink==1,info.st_size>0 else {throw CocoaError(.fileReadNoPermission)}
        guard info.st_size<=historyLimit else {throw HistoryIssue.oversized}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data=try handle.read(upToCount:Int(info.st_size)+1),
              data.count==info.st_size else {throw CocoaError(.fileReadUnknown)}
        let records=try JSONDecoder().decode([DetectionSummary].self,from:data)
        let cutoff=Date().addingTimeInterval(-retention)
        var current=records.filter{$0.date>cutoff}
        editing?(&current)
        if editing != nil || current.count != records.count {
            var check=stat()
            guard lstat(file.path,&check)==0,check.st_dev==info.st_dev,check.st_ino==info.st_ino,
                  check.st_ctimespec.tv_sec==info.st_ctimespec.tv_sec,
                  check.st_ctimespec.tv_nsec==info.st_ctimespec.tv_nsec else{throw CocoaError(.fileReadUnknown)}
            try store(current,at:file)
        }
        return current
    }
    private static func store(_ records:[DetectionSummary],at file:URL)throws {
        if records.isEmpty {
            // Only remove this file. Never recurse into an unexpected directory.
            guard unlink(file.path)==0 || errno==ENOENT else{throw CocoaError(.fileWriteNoPermission)}
        } else {
            let data=try JSONEncoder().encode(records)
            guard data.count<=historyLimit else {throw HistoryIssue.oversized}
            let temp=file.deletingLastPathComponent().appendingPathComponent(".touken-"+UUID().uuidString)
            let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW_ANY|O_CLOEXEC,0o600)
            guard fd>=0 else{throw CocoaError(.fileWriteNoPermission)}
            defer {close(fd);unlink(temp.path)}
            let out=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
            try out.write(contentsOf:data)
            try out.synchronize()
            guard rename(temp.path,file.path)==0 else{throw CocoaError(.fileWriteUnknown)}
        }
    }
    @Published var showLibrary=false
    @Published var history=false
    @Published var selected:UUID?
    @Published var comparison:UUID?
    @Published var current:DetectionSummary?
    // Re-scoring a partial report must not recreate a deleted history item.
    private var deletedRound:UUID?
    @Published private(set) var records=[DetectionSummary]()
    @Published var issue=""
    @Published var save:Bool {
        didSet { preferences?.set(save,forKey:"modelDetection.saveSummary") }
    }
    init(preferences:UserDefaults?,ui:PreviewUI,board:NSPasteboard = .general,store:URL?=nil){
        self.preferences=preferences
        save=preferences?.object(forKey:"modelDetection.saveSummary") as? Bool ?? true
        session=DetectionSession(board,preferences:preferences,ui:ui)
        #if CANDIDATE_TEST
        file=store
        #else
        file=preferences == nil ? nil : Self.historyFile(nextTo:History.location)
        #endif
        session.openPage={ [weak self] in
            self?.backToSession()
            self?.onOpen()
        }
        session.onReport={ [weak self] report in self?.received(report) }
        if let file {
            do {
                records=try Self.load(file)
                scheduleExpiry()
            } catch {issue=Self.historyMessage(error)}
        }
    }
    func prepare(source:String,target:String){
        backToSession()
        guard !session.active else {
            session.warning=L("已保留进行中的检测。请先结束本轮，再从记录开始。","A test is already in progress. End it before starting from a record.")
            return
        }
        session.fresh(demo:false)
        session.source=DetectionSummary.label(source)
        session.target=DetectionSummary.label(target)
    }
    func pause(){
        session.stopSmart()
        DetectionLibrary.shared.cancel()
    }
    func erase(){
        pause()
        current=nil
        session.clear()
        delete(nil)
        DetectionLibrary.shared.wipe()
    }
    func backToSession(){
        history=false;selected=nil;comparison=nil
    }
    private func scheduleExpiry(){
        expiry?.invalidate()
        expiry=Self.deadline(records) { [weak self] in self?.prune() }
    }
    func prune(){
        let cutoff=Date().addingTimeInterval(-Self.retention)
        guard records.contains(where:{$0.date<=cutoff}) else{return}
        records.removeAll{$0.date<=cutoff}
        // The store could have been replaced while the timer was asleep.
        // Validate the current file, never publish an old in-memory copy.
        if let file {
            do {records=try Self.load(file)}
            catch {issue=Self.historyMessage(error)}
        }
        scheduleExpiry()
    }
    func delete(_ id:UUID?){
        let round=session.roundID
        let savedRound=(id==nil || id==round) && records.contains{$0.id==round}
        guard editHistory(clear:id==nil,{$0.removeAll{$0.id==id}}) else{return}
        if id==nil || id==selected {selected=nil}
        if id==nil || id==comparison {comparison=nil}
        if savedRound {
            deletedRound=round
            if !session.hasUnfinishedWork && current?.id==round && session.report != nil {
                current=nil
                session.clear()
            }
        }
    }
    func received(_ report:DetectionReport){
        let s=session
        let top=DetectionReport(decision:report.decision,results:Array(report.results.prefix(3)),probability_status:report.probability_status)
        let summary=DetectionSummary(id:s.roundID,date:Date(),source:DetectionSummary.label(s.source),
            target:DetectionSummary.label(s.target),count:s.count,version:DetectionLibrary.shared.version,report:top)
        current=summary
        guard !s.demo,save,summary.best != nil,issue.isEmpty,deletedRound != summary.id else{return}
        editHistory { rows in
            rows.removeAll{$0.id==summary.id}
            rows.insert(summary,at:0)
        }
    }
    @discardableResult private func editHistory(clear:Bool=false,_ edit:@escaping (inout [DetectionSummary])->Void)->Bool {
        do {
            if clear {
                // An explicit reset can remove a broken history. Ordinary
                // saves and single deletions must merge the latest valid file.
                if let file {try Self.store([],at:file)}
                records=[]
            } else if let file {
                records=try Self.load(file,editing:edit)
            } else {
                edit(&records)
            }
            scheduleExpiry()
            issue=""
            return true
        } catch {issue=Self.historyMessage(error);return false}
    }
}
