// Current paginated Guardian reviews use an inherited history prefix and
// then ordinary, explicitly owned response records. Only recognize the
// two observed prefix formats. Never treat a checkpoint as a new request.
// Preserve the original header, parent graph and response ownership checks
// in CodexHeader and Rollout. This adapter is for folder scans only.
private struct ReviewHistory {
    let header:CodexHeader
    let length:Int
    var position=1

    init(_ line:ImportObject) throws {
        guard var meta=line.object("payload"),meta.field("history_mode")=="paginated",
              let id=meta.field("id"),UUID(uuidString:id) != nil,
              let parent=meta.field("parent_thread_id"),UUID(uuidString:parent) != nil,
              let n=try meta.countValue("subagent_history_start_ordinal"),n==2 || n==5
        else {throw ImportIssue.invalid}
        var normalized=line
        meta.removeValue(forKey:"subagent_history_start_ordinal")
        normalized["payload"]=meta
        header=try CodexHeader(normalized)
        guard header.reviewSource,header.created != nil,header.envelope==parent else {throw ImportIssue.invalid}
        length=n
    }

    mutating func inherited(_ line:ImportObject) throws -> Bool {
        guard position<length else {return false}
        guard let payload=line.object("payload"),let type=line.field("type"),
              let stamp=try? ImportBatch.timestamp(line.required("timestamp")),
              let created=header.created,stamp>=created else {throw ImportIssue.invalid}
        let kind=payload.field("type")
        switch (length,position+1) {
        case (2,2) where type=="response_item" && kind=="compaction": break
        case (5,2) where type=="compacted":
            guard let copy=payload.object("latest_token_usage_record"),
                  let owner=copy.field("thread_id"),owner != header.id,
                  copy.field("session_id")==header.envelope else {throw ImportIssue.invalid}
        case (5,3) where type=="world_state": break
        case (5,4) where type=="turn_context": break
        case (5,5) where type=="event_msg" && kind=="token_count": break
        default: throw ImportIssue.invalid
        }
        position+=1
        return true
    }
}

// Only paginated legacy Guardian archives with their own session identity
// qualify. Nothing in this path creates model, task, or account attribution.
private struct GuardianProof {
    private let thread:String
    private let ordinal:Int
    private var lineNumber = 1
    private var last:Date
    private var turn = ""
    private var started:Date?
    private var response:Date?
    private var completed = 0
    private var turns = Set<Data>()
    private var valid = true

    init?(_ line:ImportObject, header:CodexHeader) {
        guard header.archiveSubagent, header.spawnParent == nil, header.envelope == nil,
              let meta=line.object("payload"), meta.field("session_id")==header.id,
              meta.object("source")?.object("subagent")?.field("other")=="guardian",
              meta.field("history_mode")=="paginated", UUID(uuidString:header.id) != nil,
              let parent=header.parent, UUID(uuidString:parent) != nil,
              (meta.field("forked_from_id")==nil) != (meta.field("parent_thread_id")==nil),
              let expected=try? meta.countValue("subagent_history_start_ordinal"),
              expected==12 || (expected>=22 && (expected-13)%9==0),
              let date=header.created, let timestamp=try? ImportBatch.timestamp(line.required("timestamp")),
              (0...1).contains(timestamp.timeIntervalSince(date)) else {return nil}
        thread=header.id
        ordinal=expected
        last=timestamp
    }

    // The first turn has two preamble messages; reused sessions have one
    // developer message between the first and second turn. Reject extensions
    // of this dialect rather than guessing where a copied segment ends.
    mutating func observe(_ line:ImportObject) {
        guard valid else {return}
        do { try check(line) } catch { valid=false }
    }

    private mutating func check(_ line:ImportObject) throws {
        lineNumber+=1
        let time=try ImportBatch.timestamp(line.required("timestamp"))
        guard lineNumber<=ordinal, time>=last, let payload=line.object("payload") else {throw ImportIssue.invalid}
        let type=line.field("type")
        let kind=payload.field("type")
        func message(_ role:String) -> Bool {
            type=="response_item" && kind=="message" && payload.field("role")==role
        }
        func event(_ name:String) -> Bool { type=="event_msg" && kind==name }
        for item:ImportObject in [line,payload] {
            if item["thread_id"] != nil, item.field("thread_id") != thread {throw ImportIssue.invalid}
            if item["session_id"] != nil, item.field("session_id") != thread {throw ImportIssue.invalid}
            if item["response_id"] != nil {throw ImportIssue.invalid}
        }
        // Normalize subsequent turns to the first turn's field positions.
        let index = lineNumber <= 13 ? lineNumber : (lineNumber-14)%9
        let step = lineNumber <= 13 ? index : (index == 0 ? 2 : index+4)
        switch step {
        case 2:
            guard event("task_started"), let id=payload.field("turn_id"),UUID(uuidString:id) != nil,
                  turns.insert(ReviewTurns.digest(id)).inserted,
                  try payload.countValue("started_at")==Int(time.timeIntervalSince1970) else {throw ImportIssue.invalid}
            started=time; turn=id
        case 3,13:
            guard message("developer") else {throw ImportIssue.invalid}
        case 4,6:
            guard message("user") else {throw ImportIssue.invalid}
        case 5:
            guard type=="turn_context", payload.field("turn_id")==turn else {throw ImportIssue.invalid}
        case 7,9:
            guard event("item_completed"), payload.field("turn_id")==turn, payload.field("thread_id")==thread,
                  let item=payload.object("item"), item.field("type")==((step==7) ? "UserMessage":"AgentMessage"),
                  item.field("id") != nil, let ms=payload["completed_at_ms"] as? NSNumber,
                  Int64(ms.stringValue)==Int64((time.timeIntervalSince1970*1000).rounded()) else {throw ImportIssue.invalid}
            if step==9 {response=time}
        case 8:
            guard type=="response_item",kind=="reasoning" else {throw ImportIssue.invalid}
        case 10:
            guard message("assistant"),payload.field("phase")=="final_answer" else {throw ImportIssue.invalid}
        case 11:
            guard event("token_count"), let response,time.timeIntervalSince(response)<=1,
                  let info=payload.object("info"),let raw=info.object("last_token_usage"),
                  let total=info.object("total_token_usage"),
                  try raw.countValue("cache_write_input_tokens") != nil,
                  try total.countValue("cache_write_input_tokens") != nil,
                  (try raw.countValue("total_tokens") ?? 0)>0,
                  [info,raw,total].allSatisfy({$0["turn_id"]==nil || $0.field("turn_id")==turn})
            else {throw ImportIssue.invalid}
        case 12:
            guard event("task_complete"),payload.field("turn_id")==turn,let started,
                  time.timeIntervalSince(last)<=1, time>started,
                  try payload.countValue("completed_at")==Int(time.timeIntervalSince1970),
                  let elapsed=try payload.countValue("duration_ms"),elapsed>0,
                  abs(Double(elapsed)-time.timeIntervalSince(started)*1000)<=1000 else {throw ImportIssue.invalid}
            self.started=nil; response=nil;completed+=1
        default: throw ImportIssue.invalid
        }
        guard [line,payload].allSatisfy({ $0["turn_id"]==nil || $0.field("turn_id")==turn }) else {throw ImportIssue.invalid}
        last=time
    }

    func complete(_ count:Int, seen:Set<Data>) -> Bool {
        valid && lineNumber==ordinal && count>0 && completed==count && turns==seen
    }
}

// Only one-way turn witnesses are retained across reads. Message item IDs
// are local counters, not globally unique identifiers.
private struct ReviewTurns:Codable {
    var ids = Set<Data>()
    var overflow = false
    static func digest(_ raw:String) -> Data {
        Data(SHA256.hash(data:Data(("guardian-turn\u{0}"+raw.lowercased()).utf8)).prefix(16))
    }
    mutating func observe(_ line:ImportObject, reader:FolderReader) {
        guard !overflow else {return}
        if let id=line["turn_id"] as? String { note(id,reader) }
        if let id=line.object("payload")?["turn_id"] as? String { note(id,reader) }
    }
    private mutating func note(_ id:String, _ reader:FolderReader) {
        guard id.utf8.count<=256 else {overflow=true;return}
        let key=Self.digest(id)
        guard !ids.contains(key) else {return}
        guard reader.remainingReviewTurns>0 else {overflow=true;return}
        reader.remainingReviewTurns-=1
        ids.insert(key)
    }
}

extension FolderScanner {
    /// Ephemeral read-only view, released on success, idle and failure.
    public func previewGuardianLedger(_ ledger:Ledger) {
        reviewLedger=ledger
    }
}

private extension FolderState {
    func confirmedReviews(_ next:[String:Progress], sources:[String:[Progress]], shared:Set<CodexMeasurement>,
                          reader:FolderReader) throws -> Set<String> {
        guard let ledger=reviewLedger,!ledger.isWindow,ledger.conflictedCount==0,!indexLimited,reader.excludedFolders==0,
              reader.issues.isDisjoint(with:[.capacity,.appending,.inaccessible,.unfinished]) else {return []}
        var candidates=[String:Progress]()
        var owners=[Data:String]()
        for c in next.values {
            guard let h=c.header, h.archiveSubagent, let parent=h.parent,
                  sources[h.id]?.count==1, let chain=c.archiveChain,
                  !chain.invalid, !c.stopped, c.consumed, c.offset==c.stamp.size,
                  !c.witnesses.incomplete, c.witnesses.values.signatures.count==chain.count,
                  c.witnesses.values.signatures.isDisjoint(with:shared) else {continue}
            if h.spawnParent != nil {
                guard chain.hasCheckpoint,!h.inheritsContext,let roots=sources[parent],roots.count==1,
                      let root=roots.first?.header,root.project==h.project,root.parent==nil,
                      let turn=c.compactSpawn?.verifiedTurn(chain.count,seen:c.reviewTurns.ids) else {continue}
                owners[turn]=h.id
            } else {
                guard sources[parent]==nil,c.guardian?.complete(chain.count,seen:c.reviewTurns.ids)==true else {continue}
                for t in c.reviewTurns.ids {owners[t]=h.id}
            }
            candidates[h.id]=c
        }
        guard !candidates.isEmpty else {return []}
        var reject=Set<String>()
        for c in next.values {
            guard !c.reviewTurns.overflow, !c.stopped, c.consumed, c.offset==c.stamp.size,
                  let id=c.header?.id else {return []}
            for t in c.reviewTurns.ids {
                if let owner=owners[t],owner != id {
                    reject.insert(owner)
                    reject.insert(id)
                }
            }
        }
        // Existing, no-longer-readable sources can still own the same
        // measurement. Only an exact original row may pass again on replay.
        var byAmount=[CodexMeasurement:(String,PreviewGapProof)]()
        for (id,c) in candidates where !reject.contains(id) {
            guard let h=c.header,let chain=c.archiveChain else {return []}
            // Already-emitted chains still participate in all live file
            // collision checks. They do not propose another ledger write.
            if chain.emitted {continue}
            var b=ImportBatch(provider:.codex)
            try chain.append(to:&b,header:h,from:0)
            guard let rows=try? b.finish().rows,rows.count==chain.count else {return []}
            for row in rows {
                let amount=CodexMeasurement(reviewTotal:row.total,cached:row.cached,written:row.written,output:row.output)
                let proof=PreviewGapProof(row)
                if !proof.mayReplay(in:ledger) {reject.insert(id)}
                byAmount[amount]=(id,proof)
            }
        }
        if byAmount.isEmpty {return Set(candidates.keys).subtracting(reject)}
        for row in ledger.facts.values where row.provider == .codex {
            try Task.checkCancellation()
            let amount=CodexMeasurement(reviewTotal:row.total,cached:row.cached,written:row.written,output:row.output)
            if let (id,proof)=byAmount[amount], !proof.matchesReview(row) { reject.insert(id) }
        }
        return Set(candidates.keys).subtracting(reject)
    }
}

private extension CodexMeasurement {
    init(reviewTotal:Int,cached:Int?,written:Int?,output:Int?) {
        self.input=reviewTotal-(output ?? 0); self.output=output ?? 0
        self.cached=cached ?? 0; self.written=written ?? 0
    }
}
private extension PreviewGapProof {
    var spawnKey:String {key}
    func mayReplay(in ledger:Ledger) -> Bool {
        !ledger.blocked.contains(key) && (ledger.facts[key] == nil || recovered(in:ledger) != nil)
    }
    func matchesReview(_ row:Entry) -> Bool {
        guard key==row.id,let series=row.series else {return false}
        return measurement==Self.digest(key,series,row.date,row.total,row.cached,row.written,row.output)
    }
}

// Once a child is in the durable ledger, rediscovering its direct parent
// must not add the same timestamp and counters a second time. Do not compare
// unrelated sessions, and leave the original ancestry warning visible.
private struct ParentMeasurement:Hashable {
    let session:String
    let millisecond:Int64
    let amount:CodexMeasurement
    init(_ row:Usage, session:String) {
        self.session=session
        millisecond=Int64((row.date.timeIntervalSince1970*1000).rounded())
        amount=CodexMeasurement(reviewTotal:row.total,cached:row.cached,written:row.written,output:row.output)
    }
}
private extension FolderState {
    func reconcileReturningParents(_ original:ParseReport, files:[String:Progress],
                                   ledger:Ledger,reader:FolderReader) throws -> ParseReport {
        var protected=Set<ParentMeasurement>()
        for c in files.values where c.archiveRejected {
            guard let h=c.header, let parent=h.parent, let chain=c.archiveChain,
                  !chain.invalid, !c.stopped, c.consumed, c.offset==c.stamp.size,
                  c.guardian?.complete(chain.count,seen:c.reviewTurns.ids)==true else {continue}
            var b=ImportBatch(provider:.codex)
            let session=b.sessionAlias(parent)
            try chain.append(to:&b,header:h,from:0)
            guard let rows=try? b.finish().rows,rows.count==chain.count else {continue}
            for row in rows where PreviewGapProof(row).recovered(in:ledger) != nil {
                protected.insert(ParentMeasurement(row,session:session))
            }
        }
        guard !protected.isEmpty else {return original}
        var report=original
        report.rows.removeAll { protected.contains(ParentMeasurement($0,session:$0.session)) }
        if report.rows.count != original.rows.count {
            reader.issues.insert(.ancestry)
            report.duplicates += original.rows.count-report.rows.count
        }
        return report
    }
}

// Paginated thread_spawn logs may start AFTER compaction. The nonzero
// checkpoint is evidence only and never becomes a row. Reuse the normal
// archive parser for every measurement, including the first delta.
private extension CodexArchivePoint {
    func continuesAfter(_ checkpoint:Counter) -> Bool {
        current.counts.written != nil && checkpoint.counts.written != nil &&
        current.reasoning - checkpoint.reasoning == last.reasoning &&
        (try? current.counts.delta(from:checkpoint.counts)) == last.counts
    }
}

private struct CompactSpawn {
    private let thread:String, page:Date, length:Int
    private var line=1, measurements=0
    private var real="", wrapper=""
    private var valid=true

    init?(_ row:ImportObject,header:CodexHeader) {
        guard header.archiveSubagent, !header.inheritsContext, header.envelope == nil,
              let parent=header.spawnParent, parent==header.parent, UUID(uuidString:parent) != nil,
              UUID(uuidString:header.id) != nil, let meta=row.object("payload"),
              meta.field("session_id")==header.id, meta.field("history_mode")=="paginated",
              meta.field("parent_thread_id")==parent, meta["forked_from_id"]==nil,
              let n=try? meta.countValue("subagent_history_start_ordinal"),n>=11,
              let created=header.created, let stamp=try? ImportBatch.timestamp(row.required("timestamp")),
              (0...1).contains(stamp.timeIntervalSince(created)) else {return nil}
        thread=header.id;length=n;page=stamp
    }

    mutating func observe(_ row:ImportObject) {
        guard valid else {return}
        do {try check(row)} catch {valid=false}
    }

    private mutating func check(_ row:ImportObject) throws {
        line+=1
        guard line<=length,try ImportBatch.timestamp(row.required("timestamp"))==page,
              let p=row.object("payload"),let type=row.field("type") else {throw ImportIssue.invalid}
        let kind=p.field("type")
        func event(_ name:String)->Bool {type=="event_msg" && kind==name}
        for obj in [row,p] {
            guard obj["thread_id"]==nil || obj.field("thread_id")==thread,
                  obj["session_id"]==nil || obj.field("session_id")==thread,
                  obj["response_id"]==nil else {throw ImportIssue.invalid}
        }
        let seconds=Int(page.timeIntervalSince1970)
        switch line {
        case 2:
            guard type=="compacted",p["latest_token_usage_record"] is NSNull ||
                  p["latest_token_usage_record"]==nil else {throw ImportIssue.invalid}
        case 3:
            guard type=="turn_context",let id=p.field("turn_id"),UUID(uuidString:id) != nil else {throw ImportIssue.invalid}
            real=id
        case 4:
            guard event("token_count") else {throw ImportIssue.invalid}
        case 5:
            guard event("task_started"),let id=p.field("turn_id"),id != real,
                  try p.countValue("started_at")==seconds else {throw ImportIssue.invalid}
            wrapper=id
        case length-1:
            guard event("task_complete"),p.field("turn_id")==real,
                  let end=try p.countValue("completed_at"),end>=seconds,
                  let elapsed=try p.countValue("duration_ms"),elapsed>0,
                  abs(Double(end-seconds)-Double(elapsed)/1000)<=1,
                  end<=Int(Date().timeIntervalSince1970)+300 else {throw ImportIssue.invalid}
        case length:
            guard event("task_complete"),p.field("turn_id")==wrapper,
                  try p.countValue("completed_at")==seconds else {throw ImportIssue.invalid}
        default:
            if event("item_completed") {
                guard p.field("thread_id")==thread,p.field("turn_id")==wrapper,
                      let item=p.object("item"),item.field("id") != nil,
                      item.field("type")==((line==6) ? "ContextCompaction":"AgentMessage"),
                      let ms=p["completed_at_ms"] as? NSNumber,
                      Int64(ms.stringValue)==Int64((page.timeIntervalSince1970*1000).rounded())
                else {throw ImportIssue.invalid}
            } else if event("token_count") {measurements+=1}
            else if type != "response_item" {throw ImportIssue.invalid}
        }
        guard line != 6 || event("item_completed"),line != length-2 || event("token_count"),
              line != length-3 || (type=="response_item" && kind=="message" &&
                  p.field("role")=="assistant" && p.field("phase")=="final_answer"),
              line != length-4 || event("item_completed") else {throw ImportIssue.invalid}
        let expected=line==3 || line==length-1 ? real:wrapper
        for obj in [row,p] where obj["turn_id"] != nil {
            guard obj.field("turn_id")==expected else {throw ImportIssue.invalid}
        }
    }

    // The page writer repeats a synthetic wrapper across unrelated threads.
    // Only the real turn (context plus closure) is a unique ownership key.
    // Persist raw event timestamps, never interpolate request timings.
    func verifiedTurn(_ count:Int,seen:Set<Data>)->Data? {
        let key=ReviewTurns.digest(real)
        guard valid, length==line, measurements==count,count>0,
              seen==Set([key,ReviewTurns.digest(wrapper)]) else {return nil}
        return key
    }
}

extension FolderScanner {
    /// Names only rows actually emitted and matched in this ledger. A page
    /// stamp cannot tell us the request time within a compacted turn.
    public func previewSpawnKeys(in ledger:Ledger) throws -> Set<String> {
        var keys=Set<String>()
        guard previous.provider == .codex else {return keys}
        for c in previous.progress where !c.archiveRejected {
            try Task.checkCancellation()
            guard let h=c.header,h.spawnParent != nil,!h.inheritsContext,
                  let chain=c.archiveChain,chain.hasCheckpoint,chain.emitted,!chain.invalid,
                  c.compactSpawn?.verifiedTurn(chain.count,seen:c.reviewTurns.ids) != nil else {continue}
            var batch=ImportBatch(provider:.codex)
            try chain.append(to:&batch,header:h,from:0)
            guard let rows=try? batch.finish().rows,rows.count==chain.count else {continue}
            for row in rows {
                let proof=PreviewGapProof(row)
                if proof.recovered(in:ledger) != nil {keys.insert(proof.spawnKey)}
            }
        }
        return keys
    }
}
