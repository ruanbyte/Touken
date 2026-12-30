import AppKit
import CryptoKit
import Darwin
import Foundation
import SwiftUI
import UsageCore

// This format deliberately contains no SQLite pages, paths, CLI preferences,
// credentials, quota snapshots, scan cursors or executable restoration rules.
// The checksum detects damage, not authorship. Only open your own backups.
enum HistoryBackup163 {
    enum Failure:Error {
        case empty, invalid, oversized, exists, changed, rollback, legacyRestore
        case unexpectedStore(String)
    }
    struct Summary:Sendable {
        let created:Date, count:Int, tools:[String], digest:Data
    }
    struct Result:Sendable {
        var inserted=0, skipped=0, conflicts=0, unresolved=0, paused=0
    }
    private struct Record:Codable {
        let tool:String
        let ledger:Data
        let labels:[String:DisplayNames.Label]
        let archiveKeys:[String]
        let gap:GapHistory?
        let pricing:[String:PreviewPricing]?
    }
    private struct Envelope:Codable {
        let version:Int
        let created:Date
        let records:[Record]
    }
    private static let limit=256*1024*1024
    private static let prefix=Data("TokenPreview-History-1\n".utf8)
    private static let fm=FileManager.default

    private static func source(_ key:String)throws->Provider {
        guard let p=Provider.quickConnections.first(where:{$0.rawValue==key}) else {throw Failure.invalid}
        return p
    }
    private static func read(_ file:URL)throws->Data {
        guard file.isFileURL else {throw Failure.invalid}
        let fd=open(file.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else {throw Failure.invalid}
        defer {close(fd)}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_mode & S_IFMT == S_IFREG,st.st_nlink==1,
              st.st_size>prefix.count+32 else {throw Failure.invalid}
        guard st.st_size<=limit else {throw Failure.oversized}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let bytes=try handle.read(upToCount:Int(st.st_size)+1),bytes.count==st.st_size,
              bytes.starts(with:prefix),bytes.suffix(32).elementsEqual(SHA256.hash(data:bytes.dropLast(32)))
        else {throw Failure.invalid}
        return bytes
    }
    private static func validated(_ row:Record)throws->Ledger {
        let provider=try source(row.tool)
        let book=try Ledger.restore(row.ledger)
        // Apply the native source checks even for an empty destination and
        // before reconciliation can discard any of the incoming rows.
        try book.validateRestoreSource()
        guard book.count>0,!book.demo,book.exclusionCount==0,
              book.previewRows.allSatisfy({$0.provider==provider}),
              try book.saved()==row.ledger,
              row.archiveKeys.count<=book.count,
              (provider == .codex || (row.archiveKeys.isEmpty && row.gap == nil)),
              row.gap?.valid != false,book.acceptsPricing(row.pricing ?? [:]) else {throw Failure.invalid}
        let keys=Set(row.archiveKeys)
        guard keys.count==row.archiveKeys.count,
              keys.isSubset(of:Set(book.previewRows.map(\.id))) else {throw Failure.invalid}
        let names=DisplayNames()
        names.restore(row.labels,for:book)
        guard names.export(for:book)==row.labels else {throw Failure.invalid}
        return book
    }
    private static func decode(_ file:URL)throws->(Summary,Envelope) {
        let bytes=try read(file)
        let archive=try JSONDecoder().decode(Envelope.self,from:bytes.dropFirst(prefix.count).dropLast(32))
        let tools=archive.records.map(\.tool)
        guard archive.version==1 else {throw LocalError.unsupportedVersion}
        guard !tools.isEmpty,tools.count<=Provider.quickConnections.count,
              Set(tools).count==tools.count,archive.created.timeIntervalSince1970>=0,
              archive.created<=Date().addingTimeInterval(300) else {throw Failure.invalid}
        var total=0
        for row in archive.records {total+=try validated(row).count}
        return (Summary(created:archive.created,count:total,tools:tools,digest:Data(bytes.suffix(32))),archive)
    }
    static func inspect(_ file:URL)throws->Summary {try decode(file).0}

    // A directory swap changes the directory's timestamps, but leaves the
    // identities and change times of its files intact. Never open SQLite to
    // inspect an interrupted restore: even a read may checkpoint its WAL.
    private struct FileStamp:Codable,Equatable {
        let inode:ino_t, size:off_t, seconds:time_t, nanos:Int
        init(_ info:stat) {
            inode=info.st_ino
            size=info.st_size
            seconds=info.st_ctimespec.tv_sec
            nanos=info.st_ctimespec.tv_nsec
        }
    }
    private struct Vault:Codable,Equatable {
        let inode:ino_t
        var files=[String:FileStamp]()
    }
    private static func directory(_ dir:URL)throws->ino_t {
        let fd=open(dir.path,O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC|O_RDONLY)
        guard fd>=0 else {throw Failure.invalid}
        defer {close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode & 0o077==0 else {throw Failure.invalid}
        return info.st_ino
    }

    // Ensure no unrelated file, hard link or symlink is moved by a swap.
    private static func store(_ base:URL,_ provider:Provider,readingForBackup:Bool=false)throws->Vault? {
        let dir=base.appendingPathComponent(provider.rawValue,isDirectory:true)
        var st=stat()
        guard lstat(dir.path,&st)==0 else {
            if errno==ENOENT {return nil}
            throw Failure.invalid
        }
        guard st.st_mode & S_IFMT == S_IFDIR else {throw Failure.invalid}
        var allowed:Set<String>=["display.json","summaries-v2.sqlite","summaries-v2.sqlite-shm","summaries-v2.sqlite-wal","summaries-v2.sqlite-journal"]
        if provider == .codex {allowed.insert("archive-witnesses-v1.bin")}
        let files=try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
        var vault=Vault(inode:try directory(dir))
        for f in files {
            guard lstat(f.path,&st)==0,st.st_mode & S_IFMT == S_IFREG,
                  st.st_nlink==1,st.st_uid==geteuid() else {throw Failure.unexpectedStore(provider.rawValue)}
            // Ignore only a safe Finder file on a read-only export. Restore
            // swaps directories, so it must continue to reject extra files.
            if readingForBackup && f.lastPathComponent==".DS_Store" {continue}
            guard allowed.contains(f.lastPathComponent),st.st_mode & 0o022==0 else {throw Failure.unexpectedStore(provider.rawValue)}
            if f.lastPathComponent=="display.json",st.st_size>History.indexByteLimit {throw Failure.oversized}
            vault.files[f.lastPathComponent]=FileStamp(st)
        }
        guard files.contains(where:{$0.lastPathComponent=="summaries-v2.sqlite"}) else {
            if vault.files.isEmpty {return nil}
            throw Failure.invalid
        }
        return vault
    }
    static func save(base:URL,to file:URL)throws->Summary {
        guard try !hasPending(base) else {throw Failure.rollback}
        guard file.isFileURL,!file.deletingLastPathComponent().resolvingSymlinksInPath().path
            .appending("/").hasPrefix(base.resolvingSymlinksInPath().path+"/") else {throw Failure.invalid}
        var records=[Record]()
        var size=0
        for p in Provider.quickConnections where try store(base,p,readingForBackup:true) != nil {
            let history=try History(base:base,provider:p)
            let names=DisplayNames()
            let book=try history.load(names:names)
            guard book.count>0 else {continue}
            let data=try book.saved()
            size+=data.count
            guard size<=limit else {throw Failure.oversized}
            let health=history.index?.health ?? history.priorGapHealth
            let keys=health?.archiveTimeKeys ?? []
            let prices=book.previewPricing
            records.append(Record(tool:p.rawValue,ledger:data,labels:names.export(for:book),
                archiveKeys:book.previewRows.compactMap{keys.contains($0.id) ? $0.id:nil}.sorted(),gap:health?.gap,
                pricing:prices.isEmpty ? nil:prices))
        }
        guard !records.isEmpty else {throw Failure.empty}
        var bytes=prefix
        bytes.append(try JSONEncoder().encode(Envelope(version:1,created:Date(),records:records)))
        bytes.append(contentsOf:SHA256.hash(data:bytes))
        guard bytes.count<=limit else {throw Failure.oversized}
        let temp=file.deletingLastPathComponent().appendingPathComponent(".tp-"+UUID().uuidString)
        let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd>=0 else {throw Failure.invalid}
        defer {try? fm.removeItem(at:temp)}
        let out=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try out.write(contentsOf:bytes)
        try out.synchronize()
        try out.close()
        let summary=try inspect(temp)
        guard renamex_np(temp.path,file.path,UInt32(RENAME_EXCL))==0 else {
            throw errno==EEXIST ? Failure.exists:Failure.invalid
        }
        return summary
    }

    private struct Revision {
        let digest:Data
        let index:HistoryIndex?
        let pricing:[String:PreviewPricing]
        init(_ ledger:Ledger,_ store:History)throws {
            digest=Data(SHA256.hash(data:try ledger.saved()))
            index=store.index
            pricing=ledger.previewPricing
        }
        func check(_ base:URL,_ p:Provider)throws {
            let current=try History(base:base,provider:p)
            let book=try current.load(names:DisplayNames())
            guard index==current.index,pricing==book.previewPricing,digest.elementsEqual(SHA256.hash(data:try book.saved()))
            else {throw Failure.changed}
        }
    }
    private static func stage(_ record:Record,base:URL,staging:URL,result:inout Result)throws->Revision? {
        let p=try source(record.tool)
        var incoming=try validated(record)
        let current=try History(base:base,provider:p)
        let names=DisplayNames()
        let local=try current.load(names:names)
        let existing=names.export(for:local)
        if p == .cline {
            result.conflicts+=incoming.filterClineHistory(preserving:local)
            guard incoming.count>0 || incoming.conflictedCount>0 else {return nil}
        }
        var merged:Ledger
        if !local.hasState && local.count==0 && local.exclusionCount==0 {
            merged=incoming
            result.unresolved+=incoming.conflictedCount
        } else {
            // Only the engine can reconcile cumulative counters, conflicts,
            // database days and local exclusion markers correctly.
            let preview=try local.restoringHistory(incoming)
            result.conflicts+=preview.conflicts
            result.unresolved+=preview.unresolved
            result.skipped+=preview.skipped // Project exclusions are already part of this count.
            guard preview.added>0 else {return nil}
            merged=preview.ledger
            let next=Dictionary(uniqueKeysWithValues:merged.previewRows.map{($0.id,$0)})
            guard local.previewRows.allSatisfy({next[$0.id]==$0}) else {throw Failure.changed}
        }
        if let values=record.pricing {try merged.restorePricing(values,preserving:local)}
        names.restore(record.labels,for:merged)
        names.restore(existing,for:merged)
        var health=current.index?.health ?? current.priorGapHealth ?? Health()
        if p == .codex {
            var keys=health.archiveTimeKeys ?? []
            let localIDs=Set(local.previewRows.map(\.id))
            let ids=Set(merged.previewRows.map(\.id))
            keys.formUnion(Set(record.archiveKeys).intersection(ids).subtracting(localIDs))
            if !keys.isEmpty {health.archiveTimeKeys=keys}
            if let prior=record.gap {
                var gap=health.gap ?? GapHistory()
                gap.known.formUnion(prior.known)
                guard gap.known.count<=GapHistory.limit else {throw Failure.oversized}
                gap.missingEvidence=gap.missingEvidence || prior.missingEvidence
                health.gap=gap
                if health.pendingRows==0 {try health.reconcile(nil,prior:health,ledger:merged,now:Date())}
            }
        }
        // Never import a remote filesystem manifest or claim a successful read.
        health.issues.remove("absent")
        if health.files==0 {health.issues.insert("retained")}
        do {
            let candidate=try History(base:staging,provider:p)
            _=try candidate.load(names:DisplayNames())
            try candidate.commit(merged,merged:true,names:names,health:health,fingerprint:nil,quotaExpiry:nil,resume:nil)
        }
        let verify=try History(base:staging,provider:p)
        let labels=DisplayNames()
        let check=try verify.load(names:labels)
        guard try check.saved()==merged.saved(),check.previewPricing==merged.previewPricing,verify.index?.health==health,
              labels.export(for:check)==names.export(for:merged) else {throw Failure.invalid}
        result.inserted+=merged.count-local.count
        return try Revision(local,current)
    }
    private static let pendingName=".restore-pending"
    private static let journalName="transaction-v1"
    // Before transaction-v1, an interrupted sequence of swaps could leave
    // originals AND incoming vaults in .restore-<UUID>. There is no evidence
    // of which swaps ran. Inspect names only, never open SQLite or pick a side.
    private static func checkLegacyRestores(_ base:URL)throws {
        let fd=open(base.path,O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC|O_RDONLY)
        guard fd>=0 else {
            if errno==ENOENT {return}
            throw Failure.rollback
        }
        guard let entries=fdopendir(fd) else {close(fd);throw Failure.rollback}
        defer {closedir(entries)}
        let prefix=".restore-"
        while true {
            errno=0
            guard let item=readdir(entries) else {
                guard errno==0 else {throw Failure.rollback}
                return
            }
            let name=withUnsafeBytes(of:&item.pointee.d_name) {
                String(decoding:$0.prefix(Int(item.pointee.d_namlen)),as:UTF8.self)
            }
            guard name.hasPrefix(prefix),name.utf8.count==prefix.utf8.count+36,
                  UUID(uuidString:String(name.dropFirst(prefix.count))) != nil else {continue}
            let stage=openat(fd,name,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC|O_RDONLY)
            guard stage>=0 else {
                if errno==ENOENT || errno==ENOTDIR {continue}
                throw Failure.rollback
            }
            defer {close(stage)}
            // Journaled scratch directories are outside the pending name
            // before publication or after commit. Neither needs a rollback.
            var info=stat()
            if fstatat(stage,journalName,&info,AT_SYMLINK_NOFOLLOW)==0 {
                guard info.st_mode & S_IFMT == S_IFREG else {throw Failure.rollback}
                continue
            }
            guard errno==ENOENT else {throw Failure.rollback}
            for provider in Provider.quickConnections {
                let vault=openat(stage,provider.rawValue,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC|O_RDONLY)
                guard vault>=0 else {
                    if errno==ENOENT || errno==ENOTDIR {continue}
                    throw Failure.rollback
                }
                defer {close(vault)}
                if fstatat(vault,"summaries-v2.sqlite",&info,AT_SYMLINK_NOFOLLOW)==0 {
                    throw Failure.legacyRestore
                }
                guard errno==ENOENT else {throw Failure.rollback}
            }
        }
    }
    private static func hasPending(_ base:URL)throws->Bool {
        var info=stat()
        guard lstat(base.appendingPathComponent(pendingName).path,&info)==0 else {
            guard errno==ENOENT else {throw Failure.rollback}
            try checkLegacyRestores(base)
            return false
        }
        return true
    }
    private struct Exchange:Codable {
        let tool:String
        let original:Vault, replacement:Vault

        func swapped(_ base:URL,_ pending:URL,allowNewerOriginal:Bool=false)throws->Bool {
            let p=try source(tool)
            guard original.inode != replacement.inode,
                  let local=try store(base,p),let other=try store(pending,p) else {throw Failure.changed}
            if other==original && local==replacement {return true}
            // A writer may have added rows before we got to this tool. Its
            // original is already live, so leave it completely untouched.
            guard other==replacement,local.inode==original.inode,allowNewerOriginal || local==original
            else {throw Failure.changed}
            return false
        }
        func swap(_ base:URL,_ pending:URL,rollback:Bool)throws {
            guard try swapped(base,pending)==rollback,
                  renamex_np(pending.appendingPathComponent(tool).path,
                             base.appendingPathComponent(tool).path,UInt32(RENAME_SWAP))==0
            else {throw Failure.changed}
        }
    }
    private struct Journal:Codable {
        let parent:ino_t, staging:ino_t
        let entries:[Exchange]

        func validate(_ base:URL,_ pending:URL)throws {
            let tools=Set(entries.map(\.tool))
            guard !entries.isEmpty,entries.count<=Provider.quickConnections.count,tools.count==entries.count,
                  try directory(base)==parent,try directory(pending)==staging,
                  try Set(fm.contentsOfDirectory(atPath:pending.path))==tools.union([journalName])
            else {throw Failure.rollback}
        }
        func finish(_ base:URL,_ pending:URL,rollback:Bool)throws {
            try validate(base,pending)
            // Preflight the entire batch before reverting even one tool. A
            // second interruption during rollback is safe to retry.
            let swapped=try entries.filter {try $0.swapped(base,pending,allowNewerOriginal:rollback)}
            if rollback {
                for entry in swapped.reversed() {try entry.swap(base,pending,rollback:true)}
            } else if swapped.count != entries.count {throw Failure.changed}
            // Moving the complete directory out of the pending name commits
            // the batch atomically. Cleanup cannot expose half a transaction.
            let done=base.appendingPathComponent(".restore-"+UUID().uuidString,isDirectory:true)
            guard renamex_np(pending.path,done.path,UInt32(RENAME_EXCL))==0 else {throw Failure.rollback}
            try? fm.removeItem(at:done)
        }
    }

    // Run once before starting any readers. An unreadable or ambiguous
    // transaction must keep them stopped, including on subsequent launches.
    static func recoverInterruptedRestore(base:URL)throws->Bool {
        guard try hasPending(base) else {return false}
        let pending=base.appendingPathComponent(pendingName,isDirectory:true)
        do {
            _=try directory(base)
            _=try directory(pending)
            let fd=open(pending.appendingPathComponent(journalName).path,
                        O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK|O_EXLOCK)
            guard fd>=0 else {throw Failure.rollback}
            defer {close(fd)}
            var info=stat()
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
            let maxBytes=64*1024
            guard fstat(fd,&info)==0,info.st_mode & S_IFMT==S_IFREG,info.st_mode & 0o077==0,
                  info.st_uid==geteuid(),info.st_nlink==1,info.st_size>32,info.st_size<=maxBytes,
                  let bytes=try handle.read(upToCount:maxBytes+1),bytes.count==info.st_size,
                  bytes.suffix(32).elementsEqual(SHA256.hash(data:bytes.dropLast(32))) else {throw Failure.rollback}
            let journal=try JSONDecoder().decode(Journal.self,from:bytes.dropLast(32))
            try journal.finish(base,pending,rollback:true)
        } catch {throw Failure.rollback}
        try checkLegacyRestores(base)
        return true
    }

    static func restore(base:URL,file:URL,approved:Data,paused:Set<String>,
                        beforeSwap:(Int)throws->Void={_ in})throws->Result {
        guard try !hasPending(base) else {throw Failure.rollback}
        let (summary,archive)=try decode(file)
        guard summary.digest==approved else {throw Failure.changed}
        // A crash before the journal is written must not look like a legacy swap.
        let stageURL=base.appendingPathComponent(".restore-staging-"+UUID().uuidString,isDirectory:true)
        let pending=base.appendingPathComponent(pendingName,isDirectory:true)
        var published=false
        var result=Result()
        var ready=[(Provider,Revision)]()
        defer {if !published {try? fm.removeItem(at:stageURL)}}
        for record in archive.records {
            let p=try source(record.tool)
            if paused.contains(record.tool) {result.paused+=1;continue}
            _=try store(base,p)
            if let revision=try stage(record,base:base,staging:stageURL,result:&result) {
                ready.append((p,revision))
            }
        }
        guard !ready.isEmpty else {return result}
        let entries=try ready.map {p,revision -> Exchange in
            try revision.check(base,p)
            guard let original=try store(base,p),let replacement=try store(stageURL,p) else {throw Failure.changed}
            return Exchange(tool:p.rawValue,original:original,replacement:replacement)
        }
        let journal=try Journal(parent:directory(base),staging:directory(stageURL),entries:entries)
        var bytes=try JSONEncoder().encode(journal)
        bytes.append(contentsOf:SHA256.hash(data:bytes))
        // Keep the journal locked until the entire batch is resolved. A
        // second process must never roll back an active restore.
        let fd=open(stageURL.appendingPathComponent(journalName).path,
                    O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK|O_EXLOCK,0o600)
        guard fd>=0 else {throw Failure.invalid}
        defer {close(fd)}
        let out=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        try out.write(contentsOf:bytes)
        try out.synchronize()
        try journal.validate(base,stageURL)
        guard renamex_np(stageURL.path,pending.path,UInt32(RENAME_EXCL))==0 else {
            throw errno==EEXIST ? Failure.rollback:Failure.invalid
        }
        published=true
        do {
            for (step,entry) in entries.enumerated() {
                try beforeSwap(step)
                try entry.swap(base,pending,rollback:false)
            }
            try journal.finish(base,pending,rollback:false)
        } catch {
            do {try journal.finish(base,pending,rollback:true)} catch {throw Failure.rollback}
            throw error
        }
        return result
    }
}

struct HistoryBackupControls:View {
    let model:Model
    @State private var busy=false
    @State private var note=""
    private struct Approval:Identifiable {
        let file:URL
        let summary:HistoryBackup163.Summary
        var id:Data {summary.digest}
    }
    @State private var pending:Approval?

    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(L("本机用量历史","Local usage history")).font(ToukenType.body.weight(.semibold))
                if busy {ProgressView().controlSize(.small)}
                Spacer()
                if model.loading && !busy {
                    Text(L("读取完成后可用","Available after scanning")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
                Button(L("备份用量…","Back Up Usage…"),action:save)
                Button(L("从备份恢复…","Restore Backup…"),action:open)
            }
            Label(L("备份未加密，包含真实项目名、已排除的记录和已暂停工具的用量摘要。","Backups are unencrypted. They include real project names, excluded records, and usage summaries for paused tools."),systemImage:"lock.open")
                .font(ToukenType.body.weight(.medium)).fixedSize(horizontal:false,vertical:true)
            Text(L("备份不含对话、登录凭据和额度，也不保存项目分组、排除规则和订阅设置。换机恢复后，原先排除的记录可能重新显示。","Backups omit conversations, credentials, quotas, project groups, exclusions, and subscription settings. Excluded records may reappear if you restore on another Mac."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
            if !note.isEmpty {Text(note).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)}
        }.disabled(busy || model.clearing || model.loading || !model.connected)
            .alert(item:$pending) { approval in
                let s=approval.summary
                let total=L("备份共 \(s.count.formatted()) 条记录",AppLanguage.count(s.count.formatted(),"record")+" in backup")
                let details=approval.file.lastPathComponent+"\n"+localText(s.created,"yyyy/M/d HH:mm")+" · "+total+"\n"
                let notice=trackingNotice(s.tools)
                if let title=notice.blockingTitle {
                    return Alert(title:Text(title),
                        message:Text(details+notice.message),
                        dismissButton:.default(Text(L("好","OK"))))
                }
                let included=s.tools.filter{!model.paused.contains($0)}.joined(separator:L("、",", "))
                let skipped=notice.message.isEmpty ? "":"\n\n"+L("本次跳过","Skipping this time")+"\n"+notice.message
                return Alert(title:Text(L("从备份补充用量记录？","Add usage from this backup?")),
                    message:Text(details+L("可恢复 · ","Eligible for restore · ")+included+L("\n\n请只恢复你信任的备份。会保留本机记录和排除规则，跳过重复或冲突的记录。","\n\nRestore only backups you trust. Touken keeps local records and exclusions and skips duplicates and conflicts.")+skipped),
                    primaryButton:.default(Text(L("恢复","Restore"))){restore(approval)},
                    secondaryButton:.cancel(Text(L("取消","Cancel"))))
            }
    }

    struct TrackingNotice {
        let message:String
        var blockingTitle:String?
        var blocked:Bool {blockingTitle != nil}
    }

    func trackingNotice(_ tools:[String])->TrackingNotice {
        let stopped=tools.filter{model.paused.contains($0)}
        let separator=L("、",", ")
        // A restore swaps the whole batch only after every active store
        // passes validation. Do not offer a batch we already know will fail.
        let incompatible=model.snapshot.readings.filter {
            $0.unsupportedHistory && tools.contains($0.tool) && !model.paused.contains($0.tool)
        }.map(\.tool)
        if !incompatible.isEmpty {
            var message=incompatible.joined(separator:separator)+"\n\n"+Reading.incompatibleHistoryNotice
            if stopped.count+incompatible.count<tools.count {
                message+=L("\n\n如只恢复其他工具，请先在「工具与账户」中暂停上述工具的本机读取。","\n\nTo restore only the other tools, first pause tracking for the tools listed above in Tools & Accounts.")
            }
            return TrackingNotice(message:message,blockingTitle:L("本机历史版本不兼容","Incompatible Local History"))
        }
        guard !stopped.isEmpty else {return TrackingNotice(message:"")}
        let title=L("请先开启或恢复本机读取","Turn On Tracking to Restore Usage")
        if model.rules.allSuspended != nil {
            return TrackingNotice(message:stopped.joined(separator:separator)+L("\n\n所有读取已暂停。请先在「数据管理」中恢复读取，再到「工具与账户」确认需要恢复的工具已开启本机读取。","\n\nAll tracking is paused. Resume it in Data Management, then make sure the tools you want to restore are enabled in Tools & Accounts."),blockingTitle:title)
        }
        let protected=model.protectedPauses
        let off=stopped.filter{!protected.contains($0)},paused=stopped.filter{protected.contains($0)}
        var lines=[String]()
        if !off.isEmpty {lines.append(L("未开启本机读取 · ","Tracking off · ")+off.joined(separator:separator))}
        if !paused.isEmpty {lines.append(L("已暂停读取 · ","Paused · ")+paused.joined(separator:separator))}
        lines.append(L("如需恢复这些工具的用量，请先在「工具与账户」中开启或恢复本机读取。","To restore usage for these tools, start or resume tracking in Tools & Accounts."))
        return TrackingNotice(message:lines.joined(separator:"\n"),blockingTitle:stopped.count==tools.count ? title:nil)
    }

    func failure(_ error:Error)->String {
        switch error {
        case LocalError.unsupportedVersion:return Reading.incompatibleHistoryNotice
        case HistoryBackup163.Failure.unexpectedStore(let tool):return tool+L(" 历史目录中有额外文件、链接或非当前用户的文件。为保护原文件，已停止操作。","’s history folder contains extra files, links, or files owned by someone else. Touken stopped to protect your originals.")
        case HistoryBackup163.Failure.empty:return L("尚无可备份的历史记录。","No history to back up yet.")
        case HistoryBackup163.Failure.exists:return L("同名文件已存在。为保留旧备份，请换一个文件名。","A file with that name already exists. Choose a new name to keep your previous backup.")
        case HistoryBackup163.Failure.changed:return L("备份或本机历史已变化，请重新选择文件。","The backup or local history changed. Select the file again.")
        case HistoryBackup163.Failure.legacyRestore:return L("发现旧版恢复留下的数据库，无法确认哪些工具已恢复。请保留所有文件，先核对本机历史目录。","Touken found databases from an earlier restore but can’t tell which tools were restored. Keep all files and check your history folder first.")
        case HistoryBackup163.Failure.rollback:return L("恢复被中断，已保留原始数据库。请勿再次恢复，先检查本机历史目录。","Restore interrupted. Your original databases are intact. Check your history folder before attempting another restore.")
        case HistoryBackup163.Failure.oversized,LocalError.tooLarge:return L("超出安全大小限制，未完成操作。","This file exceeds the safe size limit. Touken stopped the operation.")
        default:return L("操作未完成。请检查文件格式、完整性、目录权限和可用空间。","Couldn’t finish. Check the file format, file integrity, folder permissions, and available disk space.")
        }
    }
    private func save() {
        let panel=NSSavePanel()
        panel.title=L("备份用量记录","Back Up Usage")
        panel.nameFieldStringValue="Touken-"+localText(Date(),"yyyyMMdd-HHmmss")+".tphistory"
        panel.message=L("备份未加密，包含真实项目名、已排除的记录和已暂停工具的用量摘要。请使用新文件名，已有备份不会被覆盖。","This unencrypted backup includes real project names, excluded records, and usage summaries for paused tools. Choose a new filename. Existing backups won’t be overwritten.")
        guard panel.runModal() == .OK,let file=panel.url else {return}
        busy=true;note=L("正在备份并校验…","Backing up and verifying…")
        Task { @MainActor in
            defer {busy=false}
            do {
                let s=try await model.withHistoryPaused {
                    try HistoryBackup163.save(base:History.location,to:file)
                }
                note=L("已备份并校验 ","Backed up and verified ")+s.count.formatted()+L(" 条记录 · ",s.count == 1 ? " record · ":" records · ")+file.lastPathComponent
            } catch {note=failure(error)}
        }
    }
    private func open() {
        let panel=NSOpenPanel()
        panel.title=L("选择 Touken 用量备份","Choose a Touken Usage Backup")
        panel.prompt=L("检查备份","Check Backup")
        panel.canChooseDirectories=false
        panel.allowsMultipleSelection=false
        panel.resolvesAliases=false
        guard panel.runModal() == .OK,let file=panel.url else {return}
        busy=true;note=L("正在检查备份…","Checking backup…")
        Task { @MainActor in
            defer {busy=false}
            do {
                let summary=try await Task.detached(priority:.utility){try HistoryBackup163.inspect(file)}.value
                note=""
                pending=Approval(file:file,summary:summary)
            } catch {note=failure(error)}
        }
    }
    private func restore(_ approval:Approval) {
        let notice=trackingNotice(approval.summary.tools)
        guard !notice.blocked else {note=notice.message;return}
        let paused=model.paused
        busy=true;note=L("正在恢复用量记录…","Restoring usage…")
        Task { @MainActor in
            defer {busy=false}
            do {
                let result=try await model.withHistoryPaused {
                    try HistoryBackup163.restore(base:History.location,file:approval.file,approved:approval.summary.digest,paused:paused)
                }
                var messages=[result.inserted==0 ? L("没有新增记录。","No new records."):L("已恢复 \(result.inserted.formatted()) 条记录。","Restored \(result.inserted.formatted()) record\(result.inserted == 1 ? "" : "s").")]
                if result.skipped>0 {messages.append(L("已跳过 \(result.skipped.formatted()) 条记录。","Skipped \(result.skipped.formatted()) record\(result.skipped == 1 ? "" : "s")."))}
                if result.conflicts>0 {messages.append(L("遇到 \(result.conflicts.formatted()) 项冲突，已保留本机记录。","Found \(result.conflicts.formatted()) conflict\(result.conflicts == 1 ? "" : "s"). Kept local records."))}
                if result.unresolved>0 {messages.append(L("备份中有 \(result.unresolved.formatted()) 项用量存在争议，未计入记录总数。","The record count excludes \(result.unresolved.formatted()) disputed usage \(result.unresolved == 1 ? "item" : "items") in the backup."))}
                if result.paused>0 {messages.append(L("已跳过 \(result.paused) 个未开启或已暂停读取的工具。","Skipped \(AppLanguage.count(String(result.paused),"tool")) with tracking off or paused."))}
                note=messages.joined(separator:L(""," "))
            } catch {note=failure(error)}
        }
    }
}
