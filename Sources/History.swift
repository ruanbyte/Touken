import Foundation
import Darwin
import UsageCore

// Only observed, missing-parent records can become recoveries. Hold at
// most the scanner's archive row budget, using anonymized fingerprints.
struct GapHistory:Codable,Equatable {
    static let limit = 50_000
    var known = Set<PreviewGapProof>()
    var from:Date?, through:Date?, at:Date?
    var rows = 0, tokens = 0
    var missingEvidence = false, unverified = false

    var valid:Bool {
        known.count <= Self.limit && known.allSatisfy(\.valid) &&
        (0...known.count).contains(rows) && (0...50_000_000_000_000_000).contains(tokens) &&
        (from == nil) == (through == nil) && (from ?? .distantPast) <= (through ?? .distantFuture)
    }
}

// The ledger is authoritative. Losing the optional index forces verification,
// never a reset. No log text, paths, quota values or scanner cursors go in it.
struct HistoryIndex:Codable,Equatable {
    static let currentVersion=1
    // Recheck manifests saved before per-archive evidence was collected.
    static let currentCodexRules=15906
    var codexRules:Int?
    let version:Int
    let tool:String
    let updated:Date?
    let count:Int
    let labels:[String:DisplayNames.Label]
    let health:Health
    let fingerprint:String?
    let quotaExpiry:Date?
    var resume:PreviewResume?

    // A damaged cache can be rebuilt. An explicit newer format may contain
    // metadata this reader cannot preserve, even if its other fields changed.
    static func decode(_ data:Data) throws -> HistoryIndex? {
        struct Header:Decodable {let version:Int}
        let decoder=JSONDecoder()
        let saved=try? decoder.decode(HistoryIndex.self,from:data)
        let version=saved?.version ?? (try? decoder.decode(Header.self,from:data).version)
        if let version,version>currentVersion {throw LocalError.unsupportedVersion}
        return version==currentVersion ? saved:nil
    }
}

final class History {
    static let indexByteLimit=16*1024*1024
    static func directoryName(for identifier:String?)->String {
        switch identifier {
        case "local.interaction.tokenpreview.live": return "Token Preview"
        case nil, "local.interaction.tokenpreview.validation": return "Token Preview Validation"
        default: return "Token Preview - "+String((identifier ?? "").prefix(128).map {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_"
        })
        }
    }
    enum StoreIssue:Error { case legacyStore }
    static var location:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent(directoryName(for:Bundle.main.bundleIdentifier),isDirectory:true)
    }
    private let vault:LocalVault
    private let sidecar:URL
    private let provider:Provider
    private(set) var index:HistoryIndex?
    private var persistedEvidence:Data?
    private(set) var priorGapHealth:Health?

    init(base:URL,provider:Provider) throws {
        self.provider = provider
        let dir = base.appendingPathComponent(provider.rawValue,isDirectory:true)
        for folder in [base,dir] {
            // Nine workers may reach the same new base directory together.
            // mkdir applies the requested mode at creation, before another
            // reader can see it. Existing paths still pass every check below.
            if mkdir(folder.path,0o700) != 0, errno != EEXIST {
                guard errno == ENOENT else {throw LocalError.notPermitted}
                try FileManager.default.createDirectory(at:folder.deletingLastPathComponent(),
                    withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                guard mkdir(folder.path,0o700) == 0 || errno == EEXIST else {throw LocalError.notPermitted}
            }
            let fd = open(folder.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
            guard fd >= 0 else { throw LocalError.notPermitted }
            defer {close(fd)}
            var info = stat()
            guard fstat(fd,&info)==0, info.st_uid==geteuid(), info.st_mode & 0o077 == 0 else {
                throw LocalError.notPermitted
            }
        }
        // Preview has never had a v1 JSON store. Do not auto-migrate unknown files.
        for name in ["summaries-v1.json","summaries-v2.sqlite","summaries-v2.sqlite-wal",
                     "summaries-v2.sqlite-shm","display.json"] {
            var info = stat()
            if lstat(dir.appendingPathComponent(name).path,&info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_nlink == 1 else {throw LocalError.notPermitted}
                if name == "summaries-v1.json" {throw StoreIssue.legacyStore}
            } else if errno != ENOENT {throw LocalError.notPermitted}
        }
        sidecar = dir.appendingPathComponent("display.json")
        let database = dir.appendingPathComponent("summaries-v2.sqlite")
        guard FileManager.default.fileExists(atPath:database.path) || !FileManager.default.fileExists(atPath:sidecar.path)
        else {throw LocalError.invalid}
        vault = try LocalVault(directory:dir)
    }

    // This optional cache carries no path, identifier or user text. It is
    // read only in the Codex vault and checked against the separate
    // manifest before use. A missing, oversized or damaged copy is a miss.
    private var archiveURL:URL {
        sidecar.deletingLastPathComponent().appendingPathComponent("archive-witnesses-v1.bin")
    }
    private func readEvidence() -> Data? {
        guard provider == .codex else {return nil}
        let fd = open(archiveURL.path,O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {return nil}
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        defer {close(fd)}
        var info = stat()
        let limit = 6 * 1024 * 1024
        guard fstat(fd,&info) == 0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(),info.st_nlink == 1,info.st_mode & 0o077 == 0,
              info.st_size > 0,info.st_size <= limit,
              let bytes = try? file.read(upToCount:limit+1),bytes.count == info.st_size else {return nil}
        return bytes
    }

    private func writeEvidence(_ data:Data) {
        guard provider == .codex,data.count <= 6 * 1024 * 1024 else {return}
        var info = stat()
        if lstat(archiveURL.path,&info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG,info.st_uid == geteuid(),info.st_nlink == 1 else {return}
        } else if errno != ENOENT {return}
        do {
            try data.write(to:archiveURL,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:archiveURL.path)
            persistedEvidence = data
        } catch {
            // Never block the authoritative ledger on an optional acceleration.
        }
    }

    private func readIndex() throws -> HistoryIndex? {
        // Only a missing index or a fully read, damaged v1 cache may be
        // rebuilt. A failed/partial read could hide a newer format.
        let fd=open(sidecar.path,O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC)
        if fd<0 && errno==ENOENT {return nil}
        guard fd>=0 else {throw LocalError.notPermitted}
        defer {close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid==geteuid(),info.st_nlink==1 else {throw LocalError.notPermitted}
        guard info.st_size<=Self.indexByteLimit else {throw LocalError.tooLarge}
        if info.st_size==0 {return nil}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data=try file.read(upToCount:Int(info.st_size)+1),data.count==info.st_size
        else {throw LocalError.invalid}
        return try HistoryIndex.decode(data)
    }

    func load(names:DisplayNames) throws -> Ledger {
        let ledger = try vault.load()
        guard !ledger.demo, ledger.previewRows.allSatisfy({$0.provider == provider}) else {throw LocalError.invalid}
        if let saved = try readIndex(),
           saved.tool == provider.rawValue, saved.health.gap?.valid != false,
           saved.health.archiveDiagnostics?.allSatisfy(\.valid) != false,
           saved.health.retained?.valid(count:saved.count) != false {
            names.restore(saved.labels,for:ledger)
            if saved.updated == ledger.updated, saved.count == ledger.count {
                index = saved
                if saved.resume != nil {
                    persistedEvidence = readEvidence()
                    index?.resume?.archiveEvidence = persistedEvidence
                }
            }
            else if provider == .codex {
                // The ledger may have committed just before an interruption.
                // Never reuse this stale manifest, only its prior claims.
                priorGapHealth = saved.health
            }
        }
        return ledger
    }

    func commit(_ next:Ledger, merged:Bool, names:DisplayNames, health:Health, fingerprint:String?, quotaExpiry:Date?,resume:PreviewResume?) throws {
        let rules=provider == .codex ? HistoryIndex.currentCodexRules:nil
        if !merged, let index, index.codexRules == rules, index.health == health, index.fingerprint == fingerprint, index.quotaExpiry == quotaExpiry,
           resume == nil || index.resume != nil {return}
        let latest = HistoryIndex(codexRules:rules,version:HistoryIndex.currentVersion,tool:provider.rawValue,updated:next.updated,count:next.count,
                                  labels:names.export(for:next),health:health,fingerprint:fingerprint,quotaExpiry:quotaExpiry,resume:resume)
        guard next.hasState || health.gap != nil,latest != index else {
            if merged {try vault.save(next)}
            return
        }
        try persist(latest,ledger:merged ? next:nil)
    }

    // Attach only to the exact revision already committed by this writer.
    // Never rewrite SQLite or advance a manifest during optional maintenance.
    func checkpoint(_ resume:PreviewResume,manifest:String,ledger:Ledger) throws {
        guard let pending = index, pending.resume == nil, pending.fingerprint == manifest,
              pending.updated == ledger.updated, pending.count == ledger.count else {return}
        var latest = pending
        latest.resume = resume
        try persist(latest,ledger:nil,checkpoint:pending)
    }

    private func persist(_ value:HistoryIndex,ledger:Ledger?,checkpoint:HistoryIndex? = nil) throws {
        var latest = value
        var persistent = latest
        persistent.resume?.archiveEvidence = nil
        var data = try JSONEncoder().encode(persistent)
        if latest.resume != nil && data.count > Self.indexByteLimit {
            latest.resume = nil
            data = try JSONEncoder().encode(latest)
        }
        // Never advance SQLite to a revision whose required display metadata
        // this same reader would drop on the next launch.
        guard data.count<=Self.indexByteLimit else {throw LocalError.tooLarge}
        if let checkpoint {
            // The sidecar or the SQLite revision may have changed while
            // the worker waited. Verify both before replacing any evidence.
            _ = try vault.expanded()
            guard try readIndex() == checkpoint else {return}
        }
        if let ledger {try vault.save(ledger)}
        if let evidence = latest.resume?.archiveEvidence,evidence != persistedEvidence {
            writeEvidence(evidence)
        }
        try data.write(to:sidecar,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:sidecar.path)
        index = latest
    }
}
