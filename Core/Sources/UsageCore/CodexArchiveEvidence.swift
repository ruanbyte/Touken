import Foundation

/// Old subagent logs have no response IDs. A matching input, output and
/// cache signature can disprove ownership. It can never prove it by itself.
struct CodexMeasurement: Hashable {
    let input, output, cached, written: Int

    init(_ fields:ImportObject) throws {
        guard let input = try fields.countValue("input_tokens"),
              let output = try fields.countValue("output_tokens") else { throw ImportIssue.invalid }
        self.input = input
        self.output = output
        cached = try fields.countValue("cached_input_tokens") ?? 0
        written = try fields.countValue("cache_write_input_tokens") ?? 0
    }

    fileprivate init(_ counter:CodexArchivePoint.Counter) {
        output = counter.counts.output ?? 0
        input = counter.counts.total - output
        cached = counter.counts.cached ?? 0
        written = counter.counts.written ?? 0
    }
}

/// A complete legacy measurement. Reasoning is already included in output.
struct CodexArchivePoint: Equatable {
    struct Counter: Equatable {
        let counts:ImportCounts
        let reasoning:Int
        init(_ fields:ImportObject) throws {
            try fields.checkMeasured()
            let value = try CodexMeasurement(fields)
            guard let total = try fields.countValue("total_tokens"),
                  total == value.input + value.output,
                  let reasoning = try fields.countValue("reasoning_output_tokens"),
                  reasoning <= value.output, try fields.countValue("cached_input_tokens") != nil else {
                throw ImportIssue.invalid
            }
            self.reasoning = reasoning
            counts = try ImportCounts(total,cached:value.cached,written:fields.countValue("cache_write_input_tokens"),output:value.output)
        }
    }

    let current,last:Counter

    init(current:ImportObject,last:ImportObject) throws {
        self.current = try Counter(current)
        self.last = try Counter(last)
    }

    func continues(_ previous:CodexArchivePoint?) -> Bool {
        if let previous, (previous.current.counts.written == nil) != (current.counts.written == nil) {
            return false
        }
        return current.reasoning - (previous?.current.reasoning ?? 0) == last.reasoning &&
            (try? current.counts.delta(from:previous?.current.counts)) == last.counts
    }
}

/// Some older logs restate the preceding cumulative values with zero
/// components and a nonzero last total. This is never usage. It can only
/// identify the start of a copied segment when the parent has the same
/// restatement at the same checkpoint.
private struct CodexRestatement: Equatable {
    let counter:CodexArchivePoint.Counter
    let reported:Int
    init?(current:ImportObject,last:ImportObject) {
        guard let total = try? last.countValue("total_tokens"), total > 0,
              (try? last.checkMeasured()) != nil,
              ["input_tokens","cached_input_tokens","cache_write_input_tokens","output_tokens",
               "reasoning_output_tokens"].allSatisfy({ (try? last.countValue($0)) == 0 }),
              let value = try? CodexArchivePoint.Counter(current) else { return nil }
        counter = value
        reported = total
    }
}

/// Retain only numerical witnesses. An endpoint map lets a fork start in the
/// middle of a parent's history. Every retained endpoint costs a witness slot.
struct CodexWitnesses {
    struct Records {
        fileprivate var amounts = Set<CodexMeasurement>()
        fileprivate var markers = [Int:CodexRestatement]()
        fileprivate var history = [Int:(index:Int,point:CodexArchivePoint)]()
        var count:Int { max(amounts.count,history.count) }
        var signatures:Set<CodexMeasurement> { amounts }
    }
    private(set) var values = Records()
    fileprivate var mayMatchHistory = true
    private var observedAt:Date?
    var incomplete = false
    var exhausted = false

    mutating func observe(_ line:ImportObject, reader:FolderReader) {
        guard !exhausted, let type = line["type"] as? String,
              type == "token_usage_record" || type == "event_msg", let payload = line.object("payload") else { return }
        let fields:ImportObject?
        var point:CodexArchivePoint?
        switch type {
        case "token_usage_record":
            fields = payload.object("usage")
            mayMatchHistory = false
        case "event_msg" where payload["type"] as? String == "token_count":
            guard let raw = payload["info"], !(raw is NSNull) else { return }
            guard let info = raw as? ImportObject else { incomplete = true; return }
            fields = info.object("last_token_usage")
            if mayMatchHistory {
                if let last = fields, let total = info.object("total_token_usage"),
                   let date = try? ImportBatch.timestamp(line.required("timestamp")),
                   observedAt.map({ date >= $0 }) ?? true,
                   (try? line.checkMeasured()) != nil, (try? payload.checkMeasured()) != nil,
                   (try? info.checkMeasured()) != nil {
                    observedAt = date
                    if let marker = CodexRestatement(current:total,last:last) {
                        let key = marker.counter.counts.total
                        guard let prior = values.history[key], prior.index == values.history.count - 1,
                              prior.point.current == marker.counter,
                              values.markers[key].map({ $0 == marker }) ?? true
                        else { mayMatchHistory = false; return }
                        values.markers[key] = marker
                        return
                    }
                    point = try? CodexArchivePoint(current:total,last:last)
                }
                if point == nil { mayMatchHistory = false }
            }
        default: return
        }
        guard let fields, let value = try? CodexMeasurement(fields) else { incomplete = true; return }
        let before = values.count
        if let point {
            let key = point.current.counts.total
            if let existing = values.history[key] {
                if existing.point != point || existing.index != values.history.count - 1 { mayMatchHistory = false }
            } else {
                guard values.history.count < before || reader.remainingWitnesses > 0 else { exhausted = true; return }
                values.history[key] = (values.history.count,point)
            }
        }
        if !values.amounts.contains(value) {
            guard values.amounts.count < before || reader.remainingWitnesses > 0 else { exhausted = true; return }
            values.amounts.insert(value)
        }
        reader.remainingWitnesses -= values.count - before
    }

    fileprivate func position(of marker:CodexRestatement) -> Int? {
        let key = marker.counter.counts.total
        guard mayMatchHistory, values.markers[key] == marker else { return nil }
        return values.history[key]?.index
    }

    func position(of point:CodexArchivePoint) -> Int? {
        guard mayMatchHistory, let record = values.history[point.current.counts.total],
              record.point == point else { return nil }
        return record.index
    }
}

struct CodexArchiveChain {
    private struct Entry: Equatable {
        let point:CodexArchivePoint
        let date:Date
    }
    private var anchor:CodexRestatement?
    private var entries = [Entry]()
    private var byTotal = [Int:Int]()
    var invalid = false
    var emitted = false
    var count:Int { entries.count }

    mutating func accept(_ line:ImportObject, header:CodexHeader) throws {
        guard let type = line.field("type"), type != "session_meta", type != "token_usage_record" else {
            throw ImportIssue.invalid
        }
        guard type == "event_msg", let payload = line.object("payload"), payload.field("type") == "token_count",
              let raw = payload["info"], !(raw is NSNull) else { return }
        guard let info = raw as? ImportObject, let last = info.object("last_token_usage"),
              let current = info.object("total_token_usage"), let start = header.created else { throw ImportIssue.invalid }
        for source in [line,payload,info,last,current] {
            try source.checkMeasured()
            if source["thread_id"] != nil, source.field("thread_id") != header.id { throw ImportIssue.invalid }
            if source["session_id"] != nil, source.field("session_id") != (header.envelope ?? header.id) { throw ImportIssue.invalid }
            guard source["response_id"] == nil else { throw ImportIssue.invalid }
        }
        if header.inheritsContext, entries.isEmpty, anchor == nil,
           let marker = CodexRestatement(current:current,last:last) {
            guard try ImportBatch.timestamp(line.required("timestamp")) >= start else { throw ImportIssue.invalid }
            anchor = marker
            return
        }
        let entry = try Entry(point:CodexArchivePoint(current:current,last:last),date:ImportBatch.timestamp(line.required("timestamp")))
        let total = entry.point.current.counts.total
        guard entry.date >= start else { throw ImportIssue.invalid }
        if let index = byTotal[total] {
            guard entries[index].point == entry.point,
                  !header.inheritsContext || index == entries.count - 1 else { throw ImportIssue.invalid }
            return
        }
        let previous = entries.last
        // Only an exact match in the direct parent's ordered history can
        // excuse a nonzero starting counter. Defer that decision until all
        // files (including other copies of this child) have been read.
        guard entry.date >= (previous?.date ?? start),
              header.inheritsContext || entry.point.continues(previous?.point) else { throw ImportIssue.invalid }
        byTotal[total] = entries.count
        entries.append(entry)
    }

    func isPrefix(of longer:Self) -> Bool { anchor == longer.anchor && longer.entries.starts(with:entries) }

    /// Verify a single transition from copied history to independent work.
    /// An ordinary spawn cannot use this exception. With no fork marker its
    /// entire chain must start at zero and be unique, as before.
    func firstOwned(header:CodexHeader, parents:[CodexWitnesses], shared:Set<CodexMeasurement>) throws -> Int? {
        guard header.inheritsContext else {
            return entries.contains { shared.contains(CodexMeasurement($0.point.last)) } ? nil : 0
        }
        guard header.archiveSubagent, header.spawnParent == header.parent, !parents.isEmpty else { return nil }
        var first:Int?
        var priorPositions = [Int?](repeating:nil,count:parents.count)
        if let anchor {
            for (slot,parent) in parents.enumerated() {
                guard let index = parent.position(of:anchor) else { return nil }
                priorPositions[slot] = index
            }
        }
        for (index,entry) in entries.enumerated() {
            try Task.checkCancellation()
            if shared.contains(CodexMeasurement(entry.point.last)) {
                guard first == nil else { return nil }
                for (slot,parent) in parents.enumerated() {
                    guard let position = parent.position(of:entry.point),
                          priorPositions[slot].map({ $0 + 1 == position }) ?? true else { return nil }
                    priorPositions[slot] = position
                }
            } else {
                guard index > 0, entry.point.continues(entries[index-1].point) else { return nil }
                if first == nil { first = index }
            }
        }
        return first
    }

    func append(to batch:inout ImportBatch, header:CodexHeader, from first:Int) throws {
        for entry in entries.dropFirst(first) {
            try Task.checkCancellation()
            let cumulative = entry.point.current.counts
            let last = entry.point.last.counts
            batch.add(last,date:entry.date,key:["snapshot",header.id,String(cumulative.total)],
                      session:header.id,project:header.project,model:nil,
                      cumulative:cumulative.range(for:last),created:header.created)
        }
    }
}

/// A compressed legacy root can interleave two independent continuations of
/// one checkpoint. Keep the ordinary parser's choices intact. Only restore
/// records it rejected if *every* point fits one of two exact sequences.
struct CodexParallelHistory {
    private var rejected = [Int:Date]()
    private var failures = 0
    private var unchanged = 0
    private var invalid = false

    mutating func reject(_ line:ImportObject, header:CodexHeader) {
        guard !invalid else { return }
        guard line.field("type") == "event_msg", let payload = line.object("payload"),
              payload.field("type") == "token_count", let info = payload.object("info"),
              let current = info.object("total_token_usage"), let last = info.object("last_token_usage"),
              let total = try? current.countValue("total_tokens"),
              let date = try? ImportBatch.timestamp(line.required("timestamp")),
              let start = header.created, date >= start, failures < 50_000 else { invalid = true; return }
        for field in [line,payload,info,current,last] {
            guard field["response_id"] == nil,
                  field["thread_id"] == nil || field.field("thread_id") == header.id,
                  field["session_id"] == nil || field.field("session_id") == header.id
            else { invalid = true; return }
        }
        if CodexRestatement(current:current,last:last) != nil {
            unchanged += 1
            return
        }
        failures += 1
        if rejected[total] == nil { rejected[total] = date }
    }

    func recover(_ witnesses:CodexWitnesses, header:CodexHeader, batch:inout ImportBatch, limit:Int) throws {
        let history = witnesses.values.history
        guard !invalid, rejected.count >= 2, failures + unchanged == batch.skipped,
              !witnesses.exhausted, !witnesses.incomplete, witnesses.mayMatchHistory,
              history.count == batch.recordCount + rejected.count, history.count <= limit,
              witnesses.values.signatures.count == history.count,
              header.hasExplicitID, header.parent == nil, let start = header.created else { return }
        var primary:CodexArchivePoint?
        var secondary:CodexArchivePoint?
        var alternate = [(CodexArchivePoint,Date)]()
        var lastDate = start
        var resumed = false
        for item in history.values.sorted(by:{ $0.index < $1.index }) {
            try Task.checkCancellation()
            let point = item.point
            if let date = rejected[point.current.counts.total] {
                let predecessor = point.current.counts.total - point.last.counts.total
                guard let anchor = history[predecessor], anchor.index < item.index,
                      primary != nil, anchor.point != primary, date >= lastDate,
                      point.continues(secondary ?? anchor.point) else { return }
                lastDate = date
                secondary = point
                alternate.append((point,date))
                resumed = false
            } else {
                guard point.continues(primary) else { return }
                primary = point
                resumed = secondary != nil
            }
        }
        guard resumed, alternate.count == rejected.count else { return }
        // Only the rejected observations above are reclassified. The policy
        // still applies to each snapshot exactly as it did on the main path.
        batch.skipped -= failures
        batch.duplicates += failures - alternate.count
        for (point,date) in alternate {
            let current = point.current.counts, last = point.last.counts
            batch.add(last,date:date,key:["snapshot",header.id,String(current.total)],
                      session:header.id,project:header.project,model:nil,
                      cumulative:current.range(for:last),created:start,parallelCodex:true)
        }
    }
}
