
// Only the scanner can issue a candidate. The event descriptor cannot read
// log contents and never points at a path supplied by a filesystem event.
public struct PreviewLogFile {
    fileprivate let root:URL, identity:FolderIdentity, file:FolderFile
    public var id:String {"\(file.stamp.device):\(file.stamp.inode)"}

    public func watch(on queue:DispatchQueue,catchUp:(()->Void)?=nil,
                      changed:@escaping ()->Void)->DispatchSourceFileSystemObject? {
        let flags=O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        let dir=open(root.path,O_DIRECTORY | O_RDONLY | flags)
        guard dir>=0 else {return nil}
        defer {close(dir)}
        var info=stat()
        guard fstat(dir,&info)==0,FolderIdentity(dir,info)==identity else {return nil}
        let fd=openat(dir,file.path,O_EVTONLY | flags)
        guard fd>=0 else {return nil}
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1,
              info.st_dev==file.stamp.device,info.st_ino==file.stamp.inode else {close(fd);return nil}
        let source=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
            eventMask:[.write,.extend,.delete,.rename,.revoke,.link],queue:queue)
        source.setCancelHandler {close(fd)}
        source.setEventHandler(handler:changed)
        // Resume starts registration asynchronously. Check the scan stamp
        // only once the kernel is listening for all subsequent writes.
        source.setRegistrationHandler { [stamp=file.stamp] in
            var current=stat()
            if fstat(fd,&current)==0,FolderFile.Stamp(current) != stamp {(catchUp ?? changed)()}
        }
        source.resume()
        return source
    }
}

// Keep the same bounded order during discovery and after a completed read.
// Path traversal order is unrelated to when an editor last wrote the log.
struct PreviewRecentLogs {
    static let limit=4
    private(set) var files=[FolderFile]()
    mutating func consider(_ file:FolderFile) {
        guard file.path.hasSuffix(".jsonl"), !file.path.utf8.contains(0) else {return}
        func newer(than b:FolderFile)->Bool {
            let x=file.stamp.modified,y=b.stamp.modified
            return (x.tv_sec,x.tv_nsec,file.path) > (y.tv_sec,y.tv_nsec,b.path)
        }
        if files.count==Self.limit,let last=files.last,!newer(than:last) {return}
        guard !file.path.hasPrefix("/"),!file.path.split(separator:"/").contains(".."),
              !files.contains(where:{$0.stamp.device==file.stamp.device && $0.stamp.inode==file.stamp.inode}) else {return}
        if files.count==Self.limit {files.removeLast()}
        files.insert(file,at:files.firstIndex(where:newer) ?? files.count)
    }
}

// Compiled in the FolderScanner file to read its committed cursor stamps.
// No transcript, path list or parser state is serialized.
extension FolderScanner {
    private static func recentLogs(_ files:some Sequence<FolderFile>,root:URL,identity:FolderIdentity)->[PreviewLogFile] {
        var recent=PreviewRecentLogs()
        for file in files {recent.consider(file)}
        return recent.files.map{PreviewLogFile(root:root,identity:identity,file:$0)}
    }

    private func previewPartialLogs(_ reader:FolderReader)->[FolderFile]? {
        guard previous.provider == .codex || previous.provider == .claude,
              !previous.issues.isDisjoint(with:[.inaccessible,.capacity,.appending]) else {return nil}
        // A failed read can preserve an obsolete cursor, even if the new
        // file was too large to open. Exclude it before filling watch slots.
        let opening=reader.previewGrowing.files
        var recent=PreviewRecentLogs()
        for file in reader.files {
            guard let slot=previous.files[file.path],previous.progress[slot].stamp==file.stamp else {continue}
            recent.consider(file)
        }
        // Proven growth gets a registration catch-up even without a cursor.
        return Array((opening+recent.files).prefix(PreviewRecentLogs.limit))
    }

    public func previewRecentLogs(in root:URL)->[PreviewLogFile] {
        guard let identity,previous.provider == .codex || previous.provider == .claude else {return []}
        guard let files=previewPartial else {
            return Self.recentLogs(previous.files.lazy.map { FolderFile(path:$0.key,stamp:self.previous.progress[$0.value].stamp) },
                                   root:root,identity:identity)
        }
        // Recheck at most four candidates without reading their contents.
        guard let reader=try? FolderReader(root,provider:previous.provider),reader.identity==identity else {return []}
        return files.compactMap { file in
            do {try reader.withFile(file) {_ in ()}}
            catch is PreviewFileGrowth {} // Same readable file, still growing.
            catch {return nil}
            return PreviewLogFile(root:root,identity:identity,file:file)
        }
    }
    private static func previewDigest(_ items:[FolderFile]) -> String {
        var digest = SHA256()
        for item in items.sorted(by:{ $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            let s = item.stamp
            digest.update(data:Data("\(item.path.utf8.count):\(item.path):\(s.device):\(s.inode):\(s.size):\(s.modified.tv_sec):\(s.modified.tv_nsec):\(s.changed.tv_sec):\(s.changed.tv_nsec)\n".utf8))
        }
        return Data(digest.finalize()).base64EncodedString()
    }

    public var previewFingerprint:String? {
        guard previous.idlePartial != nil, !previous.indexLimited,
              previous.provider == .codex || previous.provider == .claude,
              previous.issues.isDisjoint(with:[.capacity,.unfinished,.inaccessible,.appending]) else {return nil}
        return Self.previewDigest(previous.files.map { FolderFile(path:$0.key,stamp:previous.progress[$0.value].stamp) })
    }

    public static func previewMatches(_ expected:String, url:URL, provider:Provider, archive:URL?,
                                      quotaExpiry:Date?, sample:inout CodexSessionQuota?, bytes:inout Int,
                                      recent:(([PreviewLogFile])->Void)?=nil) throws -> Bool {
        guard provider == .codex || provider == .claude else {return false}
        let reader = try FolderReader(url,exclusions:[],provider:provider,includeCompressed:provider == .codex)
        if let archive {
            try reader.attachArchive(archive,identity:FolderIdentity.read(archive),rules:[])
        }
        try reader.discover(provider) { _ in false }
        guard !reader.partial, previewDigest(reader.files) == expected else {return false}
        recent?(recentLogs(reader.files,root:url,identity:reader.identity))
        // A recent quota is not stored in history. Re-read its exact timestamp
        // only after validating the whole source manifest. Anything ambiguous,
        // rotated, compressed or beyond the tail budget takes the normal path.
        do {
            return try previewQuota(reader,provider:provider,quotaExpiry:quotaExpiry,sample:&sample,bytes:&bytes)
        } catch is PreviewFileGrowth {
            // Manifest changed while recovering a quota. Fall through to
            // normal discovery, which revalidates the full log and its cursor.
            return false
        }
    }

    private static func previewQuota(_ reader:FolderReader,provider:Provider,quotaExpiry:Date?,
                                     sample:inout CodexSessionQuota?,bytes:inout Int) throws -> Bool {
        let now = Date()
        guard provider == .codex, sample == nil, let expiry = quotaExpiry, expiry > now else {return true}
        defer { bytes += reader.bytesRead }
        let marker = Data(#""rate_limits""#.utf8)
        for file in reader.files.filter({!$0.compressed}).sorted(by:{$0.stamp.modified.tv_sec > $1.stamp.modified.tv_sec}).prefix(4) {
            let match = try reader.withFile(file) { fd -> CodexSessionQuota? in
                let size = file.stamp.size
                let start = max(0,size - 512*1024)
                let data = try reader.read(fd,at:start,count:size-start)
                let records = data.split(separator:10,omittingEmptySubsequences:false).dropLast()
                for row in records.dropFirst(start > 0 ? 1 : 0).reversed() {
                    guard row.range(of:marker) != nil, let line = try? JSONSerialization.jsonObject(with:row) as? ImportObject,
                          let time = try? ImportBatch.timestamp(line.required("timestamp")),
                          time.addingTimeInterval(300) == expiry else {continue}
                    var session:String?
                    _ = try reader.lines(fd,from:0,to:min(size,FolderReader.lineLimit+1),header:true) { header in
                        if let header, let object = try JSONSerialization.jsonObject(with:header) as? ImportObject {
                            let meta = try CodexHeader(object)
                            guard meta.parent == nil,meta.spawnParent == nil else {return false}
                            session = meta.id
                        }
                        return false
                    }
                    guard let session else {return nil}
                    return CodexSessionQuota.sample(line,bytes:Data(row),session:session,now:now,batch:ImportBatch(provider:.codex))
                }
                return nil
            }
            if let match, match.report != nil {sample = match; return true}
        }
        return false
    }
}

// Both components are one-way digests. No raw response, session ID,
// directory or per-record timestamp is persisted in the display index.
public struct PreviewGapProof:Hashable,Codable {
    private let key:String
    private let measurement:String

    private static func digest(_ key:String, _ series:String, _ date:Date, _ total:Int,
                               _ cached:Int?, _ written:Int?, _ output:Int?) -> String {
        Ledger.key("codex-gap-1",key,series,String(date.timeIntervalSinceReferenceDate.bitPattern),
                   String(total),String(cached ?? -1),String(written ?? -1),String(output ?? -1))
    }
    fileprivate init(_ row:Usage) {
        key = Ledger.key(Provider.codex.rawValue,"—",row.id)
        let series = Ledger.key("cumulative",Provider.codex.rawValue,"—",row.session)
        measurement = Self.digest(key,series,row.date,row.total,row.cached,row.written,row.output)
    }
    public var valid:Bool { Ledger.keyOK(key) && Ledger.keyOK(measurement) }
    public func recovered(in ledger:Ledger) -> Int? {
        guard let row = ledger.facts[key], row.provider == .codex, let series = row.series,
              Self.digest(key,series,row.date,row.total,row.cached,row.written,row.output) == measurement
        else {return nil}
        return row.total
    }
}

public struct PreviewPending {
    public fileprivate(set) var files = 0, tokens = 0
    public fileprivate(set) var claims = Set<PreviewGapProof>()
    public fileprivate(set) var from:Date?, through:Date?
}

// Report the size of the missing-parent subset, without admitting any of
// those readings to the verified ledger. Exclude replays, ambiguous copies,
// incomplete chains and sessions already retained before a parent vanished.
extension FolderScanner {
    public func previewPending(in ledger:Ledger) throws -> PreviewPending? {
        guard previous.provider == .codex, previous.idlePartial != nil, !previous.indexLimited,
              previous.issues.isDisjoint(with:[.capacity,.inaccessible,.unfinished,.appending]) else {return nil}
        var pending = PreviewPending()
        guard previous.unverifiedArchives > 0 else {return pending}
        let groups = Dictionary(grouping:previous.progress.compactMap { $0.header?.id },by:{$0})
        for item in previous.progress where item.archiveRejected && !item.stopped && item.consumed {
            try Task.checkCancellation()
            guard let header = item.header, let parent = header.parent, groups[parent] == nil,
                  groups[header.id]?.count == 1, let chain = item.archiveChain,
                  !chain.invalid, !chain.emitted, chain.count > 0, item.offset == item.stamp.size else {continue}
            var batch = ImportBatch(provider:.codex)
            try chain.append(to:&batch,header:header,from:0)
            guard let report = try? batch.finish(), report.rows.count == chain.count,
                  report.rows.first?.cumulative?.before == 0,
                  report.rows.allSatisfy({ledger.facts[Ledger.key(Provider.codex.rawValue,"—",$0.id)] == nil}) else {continue}
            var total = 0
            for row in report.rows {
                guard row.cumulative?.before == total else {total = -1; break}
                total += row.total
            }
            guard total == report.rows.last?.cumulative?.after else {continue}
            pending.files += 1
            for row in report.rows {
                try Task.checkCancellation()
                let proof = PreviewGapProof(row)
                guard pending.claims.insert(proof).inserted else {continue}
                pending.tokens += row.total
                pending.from = min(pending.from ?? row.date,row.date)
                pending.through = max(pending.through ?? row.date,row.date)
            }
        }
        return pending
    }
}

// Only complete legacy *roots* qualify. Reconstruct the exact numerical
// witnesses used by firstOwned, never an "accepted child" decision. Children
// still pass through resolveArchives with the live set of competing owners.
private struct LegacyRoot:Codable {
    let stamp:String
    let baseline:[Int]
    let history:[[Int]]
    let signatures:[[Int]]
    let indexed, mayMatch, invalid:Bool
    let skipped:Int
    let dates:ArchiveDates

    init?(cursor c:Progress, stamp:String) {
        guard c.header?.parent == nil,c.header?.spawnParent == nil,c.archiveChain == nil,
              !c.stopped,c.consumed,c.offset == c.stamp.size,c.signalIssues.isEmpty,
              c.issues.isSubset(of:[.invalid]),!c.witnesses.exhausted,!c.witnesses.incomplete,
              let root = c.rollout,root.usedLegacy,!root.responseMode,let last = root.baseline else {return nil}
        self.stamp = stamp
        indexed = c.indexed
        mayMatch = c.witnesses.mayMatchHistory
        invalid = c.issues.contains(.invalid)
        dates = c.dates
        skipped = c.skipped
        func fields(_ c:ImportCounts) -> [Int] {[c.total,c.cached ?? -1,c.written ?? -1,c.output ?? -1]}
        baseline = fields(last)
        let records = c.witnesses.values
        history = records.history.values.sorted {$0.index < $1.index}.map { record in
            let p = record.point
            let marker = records.markers[p.current.counts.total]?.reported ?? 0
            var row = fields(p.current.counts)
            row.append(p.current.reasoning)
            row += fields(p.last.counts)
            row += [p.last.reasoning,marker]
            return row
        }
        signatures = records.signatures.map { [$0.input,$0.output,$0.cached,$0.written] }
    }

    func counts(_ a:[Int], _ i:Int = 0) throws -> ImportCounts {
        guard a.count >= i+4, a[i...i+3].allSatisfy({(-1...ImportCounts.limit).contains($0)}) else {
            throw LocalError.invalid
        }
        func field(_ n:Int) -> Int? {a[i+n] == -1 ? nil : a[i+n]}
        return try ImportCounts(a[i],cached:field(1),written:field(2),output:field(3))
    }
}

private extension CodexWitnesses {
    mutating func restore(_ root:LegacyRoot, reader:FolderReader) throws {
        let size = max(root.history.count,root.signatures.count)
        guard size <= reader.remainingWitnesses else {throw LocalError.tooLarge}
        reader.remainingWitnesses -= size
        mayMatchHistory = root.mayMatch
        for row in root.signatures {
            guard row.count == 4, row.allSatisfy({(0...ImportCounts.limit).contains($0)}) else {throw LocalError.invalid}
            let fields:ImportObject = ["input_tokens":row[0],"output_tokens":row[1],
                                       "cached_input_tokens":row[2],"cache_write_input_tokens":row[3]]
            guard try values.amounts.insert(CodexMeasurement(fields)).inserted else {throw LocalError.invalid}
        }
        for row in root.history {
            try Task.checkCancellation()
            guard row.count == 11,(0...ImportCounts.limit).contains(row[10]) else {throw LocalError.invalid}
            func fields(_ index:Int) throws -> ImportObject {
                let c = try root.counts(row,index)
                guard let output = c.output, let cached = c.cached, (0...output).contains(row[index+4]) else {
                    throw LocalError.invalid
                }
                var result:ImportObject = ["total_tokens":c.total,"input_tokens":c.total-output,
                    "output_tokens":output,"cached_input_tokens":cached,"reasoning_output_tokens":row[index+4]]
                result["cache_write_input_tokens"] = c.written
                return result
            }
            let current = try fields(0), last = try fields(5)
            let point = try CodexArchivePoint(current:current,last:last)
            guard values.history[row[0]] == nil,values.amounts.contains(CodexMeasurement(point.last)) else {
                throw LocalError.invalid
            }
            values.history[row[0]] = (values.history.count,point)
            if row[10] > 0 {
                let marker:ImportObject = ["total_tokens":row[10],"input_tokens":0,"output_tokens":0,
                     "cached_input_tokens":0,"cache_write_input_tokens":0,"reasoning_output_tokens":0]
                guard let value = CodexRestatement(current:current,last:marker) else {throw LocalError.invalid}
                values.markers[row[0]] = value
            }
        }
    }
}

// A digest names a specific version of a file, never a path to open.
// Modern Codex families are indivisible. The original headers come from
// this scan, while every response and its owner must still be in the vault.
// Created only from our own encoding or a validated seed. Keep these
// immutable bytes tied to their archive stamp even between checkpoints.
public struct PreviewArchiveProof {
    fileprivate let key:String
    fileprivate let digest:Data
    fileprivate let bytes:Data
}

public struct PreviewResume:Codable,Equatable {
    fileprivate struct File:Codable {
        let stamp:String
        let incomplete:Bool
        let measurements:[[Int]]
    }
    fileprivate struct Family:Codable {
        let members:[File]
        let indexed:Bool
        // ImportBatch response hashes (not upstream request identifiers).
        let responses:[String]
    }
    fileprivate struct Image:Codable {
        let format:Int
        let provider:Provider
        let manifest:String
        let groups:[Family]
        var archiveKey:String?
        var archiveDigest:Data?
    }
    // The vault and display index can outlive this optional, disposable
    // numerical evidence. History keeps it out of frequent live writes.
    public var archiveEvidence:Data?
    fileprivate let data:Data
    fileprivate let digest:Data
}

private extension FolderState {
    mutating func stage(_ file:FolderFile, _ cursor:Progress) {
        files[file.path] = progress.count
        progress.append(cursor)
    }

    // A second copy changes the native parallel-history rules. Inspect all
    // remaining headers before trusting any saved root, never just its own.
    mutating func restoreRoots(_ roots:[LegacyRoot],available:[String:FolderFile],reader:FolderReader) throws {
        guard roots.count <= available.count else {return}
        var headers = [String:Progress]()
        var seen = Set<String>(), duplicates = Set<String>()
        for file in reader.files {
            try Task.checkCancellation()
            guard reader.bytesRead < FolderReader.budget / 8 else {return}
            let cursor = try saved(file.path) ?? prepare(file,.codex,reader)
            if let id = cursor.header?.id,!seen.insert(id).inserted {duplicates.insert(id)}
            if files[file.path] == nil {headers[file.path] = cursor}
        }
        for root in roots {
            try Task.checkCancellation()
            guard let file = available[root.stamp],file.compressed,var cursor = headers[file.path],
                  let h = cursor.header,!duplicates.contains(h.id),h.parent == nil,h.spawnParent == nil,
                  cursor.issues.isEmpty,(0...500_000).contains(root.skipped) else {continue}
            var rollout = Rollout(h,verifiedRoot:nil,created:h.created)
            rollout.usedLegacy = true
            rollout.baseline = try root.counts(root.baseline)
            cursor.rollout = rollout
            cursor.indexed = root.indexed
            cursor.dates = root.dates
            cursor.skipped = root.skipped
            cursor.consumed = true
            cursor.offset = file.stamp.size
            if root.invalid {cursor.issues.insert(.invalid)}
            try cursor.witnesses.restore(root,reader:reader)
            headers[file.path] = cursor
        }
        // Header-only cursors remain unconsumed. The real scan charges the
        // restored witnesses and rechecks every stamp, chain and live owner.
        for file in reader.files {
            if let cursor = headers[file.path] {stage(file,cursor)}
        }
    }

    // No boundary or partial parser state is restored. If a skipped file
    // grows later, prepare() must start it again at the actual first line.
    mutating func restore(_ family:PreviewResume.Family, available:[String:FolderFile],
                          reader:FolderReader, ledger:Ledger, provider:Provider) throws {
        guard !family.members.isEmpty, family.members.allSatisfy({available[$0.stamp] != nil}) else {return}
        var fresh = [(FolderFile,Progress)]()
        var batch = ImportBatch(provider:provider)
        var owners = [String:(String,String)]()
        var root:String?
        var ids = Set<String>()
        for member in family.members {
            try Task.checkCancellation()
            guard let file = available[member.stamp],files[file.path] == nil else {throw LocalError.invalid}
            var cursor = Progress(stamp:file.stamp)
            if provider == .codex {
                guard reader.bytesRead < FolderReader.budget / 8 else {return}
                cursor = try prepare(file,provider,reader)
                guard let h = cursor.header, cursor.issues.isEmpty, ids.insert(h.id).inserted else {return}
                if h.parent == nil {
                    guard root == nil else {return}
                    root = h.id
                }
                let session = batch.sessionAlias(h.id)
                let project = h.project.map { "P-" + batch.hash(["P",$0]).prefix(16) } ?? "—"
                let key = Ledger.alias(Ledger.key(provider.rawValue,"—",session),"S")
                guard owners[key] == nil else {return}
                owners[key] = (session,project)
                for item in member.measurements {
                    guard item.count == 4, item.allSatisfy({(0...ImportCounts.limit).contains($0)}) else {throw LocalError.invalid}
                    let fields:ImportObject = ["input_tokens":item[0],"output_tokens":item[1],
                                               "cached_input_tokens":item[2],"cache_write_input_tokens":item[3]]
                    cursor.witnesses.observe(["type":"token_usage_record","payload":["usage":fields]],reader:reader)
                    guard !cursor.witnesses.exhausted else {throw LocalError.tooLarge}
                }
                cursor.witnesses.incomplete = member.incomplete
            }
            cursor.offset = file.stamp.size
            cursor.boundary = nil
            cursor.consumed = true
            cursor.indexed = family.indexed
            fresh.append((file,cursor))
        }
        if provider == .codex {
            guard let root else {return}
            for i in fresh.indices {
                guard let h = fresh[i].1.header,
                      h.parent.map({family.indexed && ids.contains($0)}) ?? true else {return}
                var rollout = Rollout(h,verifiedRoot:h.parent == nil ? nil : root,created:h.created)
                rollout.responseMode = true
                fresh[i].1.rollout = rollout
            }
            if family.indexed {
                guard responses[root] == nil, !family.responses.isEmpty,
                      family.responses.count <= indexLimit-indexCount else {return}
                var evidence = [String:Usage]()
                for id in family.responses {
                    try Task.checkCancellation()
                    guard let item = ledger.facts[Ledger.key(provider.rawValue,"—",id)],
                          item.provider == .codex, item.scope == "—", item.series == nil,
                          let (session,project) = owners[item.session], Ledger.alias(project,"P") == item.project,
                          evidence[id] == nil else {return}
                    var row = Usage(id:id,date:item.date,project:project,session:session,model:item.model,
                                    total:item.total,cached:item.cached,written:item.written,output:item.output)
                    row.responseLabel = item.modelLabelRejected ? .rejected : .eligible
                    row.pricing = item.pricing
                    row.attribution = item.attribution
                    evidence[id] = row
                }
                responses[root] = evidence
                indexCount += evidence.count
            }
        }
        for (file,cursor) in fresh {stage(file,cursor)}
    }
}

extension FolderScanner {
    public func previewResume(manifest:String,ledger:Ledger,proof:inout PreviewArchiveProof?) throws -> PreviewResume? {
        guard let provider = previous.provider, provider == .codex || provider == .claude,
              previous.idlePartial != nil, !previous.indexLimited, ledger.conflictedCount == 0 else {return nil}
        var groups = [String:[PreviewResume.File]](), blocked = Set<String>()
        for (path,slot) in previous.files {
            try Task.checkCancellation()
            let c = previous.progress[slot]
            let group = provider == .codex ? (c.rollout?.verifiedRoot ?? c.header?.id) : path
            guard let group else {continue}
            guard c.consumed,!c.stopped,c.offset == c.stamp.size,c.issues.isEmpty,c.signalIssues.isEmpty,
                  c.skipped == 0,!c.witnesses.exhausted,
                  provider == .claude || (c.verified && c.archiveChain == nil &&
                  c.indexed == (previous.responses[group] != nil)) else {
                blocked.insert(group)
                continue
            }
            let stamp = Self.previewDigest([FolderFile(path:path,stamp:c.stamp)])
            let figures = c.witnesses.values.signatures.map { [$0.input,$0.output,$0.cached,$0.written] }
            groups[group,default:[]].append(.init(stamp:stamp,incomplete:c.witnesses.incomplete,measurements:figures))
        }
        var families = [PreviewResume.Family]()
        for (id,members) in groups where !blocked.contains(id) {
            guard let responses = previous.responses[id] else {
                if members.count == 1 {families.append(.init(members:members,indexed:false,responses:[]))}
                continue
            }
            // Only skip a tree whose complete evidence is equivalent to its
            // persisted facts. Never promote a refined or disputed response.
            var eligible = !responses.isEmpty
            for (key,row) in responses {
                guard let fact = ledger.facts[Ledger.key(provider.rawValue,"—",key)],
                      fact.project == Ledger.alias(row.project,"P"),
                      fact.session == Ledger.alias(Ledger.key(provider.rawValue,"—",row.session),"S"),
                      fact.date == row.date, fact.total == row.total, fact.cached == row.cached,
                      fact.output == row.output, fact.written == row.written, fact.model == row.model,
                      fact.attribution == row.attribution, row.responseLabel != nil,
                      fact.modelLabelRejected == (row.responseLabel == .rejected) else {eligible = false;break}
            }
            if eligible {families.append(.init(members:members,indexed:true,responses:Array(responses.keys)))}
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var image = PreviewResume.Image(format:1,provider:provider,manifest:manifest,groups:families)
        var evidence:Data?
        if provider == .codex {
            let archives = previous.files.compactMap { path,slot in
                path.hasSuffix(".jsonl.zst") ? FolderFile(path:path,stamp:previous.progress[slot].stamp) : nil
            }
            if !archives.isEmpty {
                let key = Self.previewDigest(archives)
                if proof?.key != key {
                    proof = nil
                    var roots = [LegacyRoot]()
                    for file in archives {
                        try Task.checkCancellation()
                        guard let slot = previous.files[file.path] else {continue}
                        if let root = LegacyRoot(cursor:previous.progress[slot],stamp:Self.previewDigest([file])) {
                            roots.append(root)
                        }
                    }
                    if !roots.isEmpty {
                        let bytes = try encoder.encode(roots)
                        if bytes.count <= 6 * 1024 * 1024 {
                            proof = PreviewArchiveProof(key:key,digest:Data(SHA256.hash(data:bytes)),bytes:bytes)
                        }
                    }
                }
                evidence = proof?.bytes
                image.archiveKey = proof?.key
                image.archiveDigest = proof?.digest
            } else {proof = nil}
        }
        guard !families.isEmpty || evidence != nil else {return nil}
        let data = try encoder.encode(image)
        guard data.count <= 6 * 1024 * 1024 else {return nil}
        return PreviewResume(archiveEvidence:evidence,data:data,digest:Data(SHA256.hash(data:data)))
    }

    public func previewSeed(_ cache:PreviewResume, proof:inout PreviewArchiveProof?, manifest:String, ledger:Ledger, url:URL, provider:Provider,
                            archive:URL?,quotaExpiry:Date?, sample:inout CodexSessionQuota?, bytes:inout Int) throws {
        guard previous.provider == nil, provider == .codex || provider == .claude,
              cache.data.count <= 6 * 1024 * 1024, Data(SHA256.hash(data:cache.data)) == cache.digest,
              let image = try? PropertyListDecoder().decode(PreviewResume.Image.self,from:cache.data),
              image.format == 1,image.provider == provider,image.manifest == manifest else {return}
        let reader = try FolderReader(url,provider:provider,includeCompressed:provider == .codex)
        let aid = try archive.map {try FolderIdentity.read($0)}
        if let archive,let aid {try reader.attachArchive(archive,identity:aid,rules:[])}
        try reader.discover(provider) {_ in false}
        guard !reader.partial,reader.files.count <= 4096 else {return}
        var quotaBytes = 0
        defer {bytes += reader.bytesRead}
        sample = nil
        // A busy log may have pushed the previous quota out of its tail.
        // Reuse independent usage evidence even then. The reader will accept
        // only a validated sample at least as recent from the changed scan.
        _ = try Self.previewQuota(reader,provider:provider,quotaExpiry:quotaExpiry,sample:&sample,bytes:&quotaBytes)
        var available = [String:FolderFile]()
        for file in reader.files {
            guard available.updateValue(file,forKey:Self.previewDigest([file])) == nil else {return}
        }
        var seed = FolderState()
        seed.provider = provider
        seed.includeCompressed = provider == .codex
        seed.archiveIdentity = aid
        for family in image.groups {
            try Task.checkCancellation()
            try seed.restore(family,available:available,reader:reader,ledger:ledger,provider:provider)
        }
        if provider == .codex,let bytes = cache.archiveEvidence,bytes.count <= 6 * 1024 * 1024,
           let key = image.archiveKey, key == Self.previewDigest(reader.files.filter(\.compressed)),
           let digest = image.archiveDigest, digest == Data(SHA256.hash(data:bytes)),
           let roots = try? PropertyListDecoder().decode([LegacyRoot].self,from:bytes) {
            try seed.restoreRoots(roots,available:available,reader:reader)
            proof = PreviewArchiveProof(key:key,digest:digest,bytes:bytes)
        }
        // Keep idlePartial nil. The native scanner must re-enumerate, compare
        // stamps and rebuild the live parent graph before using this seed.
        identity = reader.identity
        previous = seed
    }
}

// Recover evidence only for rows the ledger itself withheld. If the count
// differs (e.g. another exclusion won), don't guess from a net change.
public extension Ledger {
    func previewKiloOmissions(_ report:ParseReport) -> [Usage]? {
        guard databaseOverlapCount > 0 else {return []}
        let days = databaseDays(oppositeTo:report.databaseSnapshot)
        let withheld = report.rows.filter {
            days.contains(Self.databaseDay($0.date,provider:.kilo,scope:"—"))
        }
        return withheld.count == databaseOverlapCount ? withheld : nil
    }
}
public extension Entry {
    var previewDatabase:Bool {databaseSnapshot == true}
}

// Only compare whole sessions. A truncated session or an unreadable header
// is not evidence of a disappeared source. Match the two aliases used by
// ImportBatch and Ledger, without persisting another list of identifiers.
extension FolderScanner {
    public func previewCodexSessions() throws -> Set<String>? {
        guard previous.provider == .codex, previous.idlePartial != nil, !previous.indexLimited,
              previous.issues.isDisjoint(with:[.capacity,.inaccessible,.unfinished,.appending,.excluded]) else {return nil}
        var visible=Set<String>()
        var batch=ImportBatch(provider:.codex)
        for slot in previous.files.values {
            try Task.checkCancellation()
            guard let h=previous.progress[slot].header else {return nil}
            let session=batch.sessionAlias(h.id)
            visible.insert(Ledger.alias(Ledger.key(Provider.codex.rawValue,"—",session),"S"))
        }
        return visible
    }
}

// Bound only fully read Codex records. A file stamp, name or
// session start is never proof of when a rejected measurement occurred.
private struct ArchiveDates: Codable {
    var confirmed=0
    var first: Date?, last: Date?
    var unknown = false
    var skipped = 0
    // Unknown Guardian history layouts remain diagnostic-only. A validated
    // ReviewHistory may enter the ordinary parent and response checks.
    static func isReviewWithHistory(_ line:ImportObject)->Bool {
        guard line.field("type")=="session_meta",let meta=line.object("payload"),
              meta.field("thread_source")=="guardian_review",
              meta.object("source")?.object("subagent")?.field("other")=="guardian",
              let id=meta.field("id"),let parent=meta.field("parent_thread_id"),id != parent,
              meta.field("session_id")==parent,let ordinal=try? meta.countValue("subagent_history_start_ordinal"),
              ordinal>0 else {return false}
        return true
    }
    static func reviewDates(_ reader:FolderReader,fd:Int32,size:Int,compressed:Bool) throws -> Self {
        guard size<=16*1024*1024 else {return Self(unknown:true)}
        // FolderReader skips the already examined header during compressed
        // body reads. It must still verify the frame trailer before scoping.
        var dates=Self(),header = !compressed
        do {
            let end=try reader.lines(fd,from:0,to:size,compressed:compressed) { data in
                try Task.checkCancellation()
                guard let data,let line=(try? JSONSerialization.jsonObject(with:data)) as? ImportObject,
                      let type=line.field("type") else {throw ImportIssue.invalid}
                if header {
                    guard isReviewWithHistory(line) else {throw ImportIssue.invalid}
                    header=false
                    return true
                }
                guard type != "session_meta",type != "event_msg" || line.object("payload")?.field("type") != nil
                else {throw ImportIssue.invalid}
                dates.include(line)
                return !dates.unknown
            }
            if end != size {dates.unknown=true}
        } catch is CancellationError {throw CancellationError()}
        catch {dates.unknown=true}
        return dates
    }
    mutating func include(_ line: ImportObject, rejected: Int = 0) {
        skipped += rejected
        guard rejected > 0 || line.field("type") == "token_usage_record" ||
              line.object("payload")?.field("type") == "token_count" else {return}
        guard let date = try? ImportBatch.timestamp(line.required("timestamp")) else {
            unknown = true
            return
        }
        first = min(date, first ?? date)
        last = max(date, last ?? date)
    }
}

// Only a short opaque reference crosses the scanner boundary. A file name
// can contain a session ID or an arbitrary label supplied by another app.
public struct PreviewArchiveDiagnostic:Codable,Equatable,Identifiable {
    public enum Reason:String,Codable { case inaccessible, unsupported, capacity, invalid, ancestry, review }
    public let id:String
    public let reason:Reason
    public let span:ClosedRange<Date>?

    fileprivate init(_ path:String, _ reason:Reason, _ span:ClosedRange<Date>? = nil) {
        id=SHA256.hash(data:Data(path.utf8)).prefix(6).map{String(format:"%02X",$0)}.joined()
        self.reason=reason
        self.span=span
    }
    public var valid:Bool {
        id.utf8.count == 12 && id.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }
}

private extension Progress {
    var archiveSpan:ClosedRange<Date>? {
        guard header != nil, consumed, !stopped, offset == stamp.size,
              !witnesses.incomplete, signalIssues.isEmpty, issues.isSubset(of:[.invalid]),
              skipped == dates.skipped, skipped > 0 || issues.isEmpty, !dates.unknown,
              let start=dates.first, let end=dates.last, start<=end else {return nil}
        return start...end
    }
}

extension FolderScanner {
    // Individual findings remain useful even when an independent failure
    // prevents narrowing the coverage warning to a set of known dates.
    public func previewArchiveReview(skipped:Int, uncertain:Int) ->
        (details:[PreviewArchiveDiagnostic], span:ClosedRange<Date>?) {
        guard previous.provider == .codex, previous.includeCompressed else {return ([],nil)}
        var details=previous.failedArchives.map { PreviewArchiveDiagnostic($0.key,$0.value) }
        var scoped = details.isEmpty && previous.idlePartial != nil && !previous.indexLimited &&
            !previous.unscopedWarning && previous.skipped == skipped && previous.unverifiedArchives == uncertain &&
            previous.issues.isSubset(of:[.ancestry,.invalid,.missingCache])
        var lo = Date.distantFuture, hi = Date.distantPast
        var archives = 0, failures = 0, reviews = 0, compressedReviews = 0
        for (path,slot) in previous.files {
            let c = previous.progress[slot]
            if !c.signalIssues.isEmpty {scoped=false}
            let compressed=path.hasSuffix(".jsonl.zst")
            if c.rejectedReview {
                guard previous.failedArchives[path] == nil else {scoped=false;continue}
                // The scanner also counts an unreadable compressed header
                // among unverified archives. It is still just one finding.
                if compressed && c.header == nil {compressedReviews+=1}
                let dates=c.dates
                var span:ClosedRange<Date>?
                if !dates.unknown,let a=dates.first,let b=dates.last,a<=b,c.issues==[.invalid] {
                    span=a...b
                    lo=min(lo,a);hi=max(hi,b);reviews+=1
                } else {scoped=false}
                details.append(PreviewArchiveDiagnostic(path,.review,span))
                continue
            }
            let unresolved=compressed && (c.header == nil || c.stopped || (!c.consumed && c.header?.parent != nil))
            guard unresolved || c.archiveRejected || c.skipped > 0 || !c.issues.isEmpty else {continue}
            // A failed re-open may have left an older cursor. Never report
            // its timestamps or count the same archive twice.
            guard compressed, previous.failedArchives[path] == nil else {scoped=false;continue}
            let reason:PreviewArchiveDiagnostic.Reason
            if c.issues.contains(.capacity) {reason = .capacity}
            else if c.header == nil || c.stopped || c.archiveChain?.invalid == true ||
                c.issues.contains(.invalid) || c.skipped > 0 {reason = .invalid}
            else {reason = .ancestry}
            let span=c.archiveSpan
            details.append(PreviewArchiveDiagnostic(path,reason,span))
            guard let span else {scoped=false;continue}
            if c.archiveRejected {archives += 1}
            failures += c.skipped
            lo = min(lo,span.lowerBound)
            hi = max(hi,span.upperBound)
        }
        details.sort {$0.id<$1.id}
        guard scoped, archives+compressedReviews == uncertain, failures == skipped, lo <= hi,
              !previous.issues.contains(.invalid) || failures > 0 || reviews > 0,
              !previous.issues.contains(.ancestry) || archives > 0 else {return (details,nil)}
        return (details,lo...hi)
    }
}

// A compacted transcript can repeat its last checkpoint with a positive
// reported total and five zero components. Do not change rollout parsing or
// bridge any gap. Only reclassify after the full file and parallel branches
// have passed their existing checks.
private struct CompactionCheckpoints {
    private var compactedAt:Date?
    private var candidates=0
    mutating func observe(_ line:ImportObject,header:CodexHeader) {
        if line["type"] as? String == "compacted" {
            compactedAt=nil
            guard let p=line.object("payload"),let start=header.created,
                  let date=try? ImportBatch.timestamp(line.required("timestamp")),date>=start,
                  scoped([line,p],owner:header.id) else {return}
            compactedAt=date
            return
        }
        guard let date=compactedAt, line["type"] as? String == "event_msg",
              let p=line.object("payload"), p["type"] as? String == "token_count",
              let info=p.object("info") else {return}
        compactedAt=nil
        guard let current=info.object("total_token_usage"),let last=info.object("last_token_usage"),
              let stamp=try? ImportBatch.timestamp(line.required("timestamp")),stamp>=date,
              scoped([line,p,info,current,last],owner:header.id),
              current.count==6,last.count==6,CodexRestatement(current:current,last:last) != nil else {return}
        candidates+=1
    }

    private func scoped(_ fields:[ImportObject],owner:String) -> Bool {
        fields.allSatisfy { f in
            (f["thread_id"]==nil || f.field("thread_id")==owner) &&
            (f["session_id"]==nil || f.field("session_id")==owner) &&
            f["response_id"]==nil && (try? f.checkMeasured()) != nil
        }
    }

    func resolve(_ witnesses:CodexWitnesses,header:CodexHeader,parallel:CodexParallelHistory,
                 batch:inout ImportBatch) -> Int {
        let data=witnesses.values
        guard candidates>0, header.hasExplicitID, header.parent==nil, header.envelope==nil,
              !witnesses.exhausted,!witnesses.incomplete,witnesses.mayMatchHistory,
              data.markers.count==candidates, data.history.count==batch.recordCount,
              parallel.confirmedRestatements==candidates,batch.skipped==candidates else {return 0}
        var confirmed=0
        for record in data.history.values where record.index>0 {
            let point=record.point
            let key=point.current.counts.total-point.last.counts.total
            guard let marker=data.markers[key],let prior=data.history[key],
                  marker.counter==prior.point.current,prior.index+1==record.index,
                  point.continues(prior.point) else {continue}
            confirmed+=1
        }
        guard confirmed==candidates else {return 0}
        batch.skipped-=confirmed
        batch.duplicates+=confirmed
        return confirmed
    }
}

private extension CodexParallelHistory {
    var confirmedRestatements:Int {invalid ? 0 : unchanged}
}

extension FolderScanner {
    public var previewConfirmedCheckpoints:Int {
        previous.progress.reduce(0){$0+$1.dates.confirmed}
    }
}
