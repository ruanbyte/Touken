import Foundation

public enum ActivityStatus:String,Codable,Sendable {
    case started, completed, interrupted, failed, unknown
}

public struct ActivityUsage: Equatable, Sendable {
    public private(set) var count = 0
    public private(set) var total:Int?, cached:Int?, output:Int?
    public func shown(net:Bool) -> Int? {
        guard let total else { return nil }
        return net ? cached.map { total-$0 } : total
    }
    mutating func add(_ row:Entry) {
        combine(ActivityUsage(count:1,total:row.total,cached:row.cached,output:row.output))
    }
    mutating func combine(_ part:Self) {
        guard part.count > 0 else { return }
        if count == 0 { self = part; return }
        count += part.count
        total = total.flatMap { t in part.total.map { t+$0 } }
        cached = cached.flatMap { t in part.cached.map { t+$0 } }
        output = output.flatMap { t in part.output.map { t+$0 } }
    }
}

public struct ActivityTurn: Identifiable, Sendable {
    public let id:String
    public let start,end:Date?
    public let last:Date
    public let state:ActivityStatus
    public let models:[String]
    public let usage:ActivityUsage
    public let purposes:[ModelBreakdown.Purpose]
    public let inconclusive:Int
    public let incomplete:Bool
    public let hasSubagentNotice:Bool
    let reviews:[String:Date]
    public var reviewLabels:[String] { reviews.keys.sorted() }
    public let reviewAfterEnd:Bool
    public let hasFinalMessage, hasToolExchange:Bool
    public let observedUserInputs:Int?
    // Share the already bounded, validated ledger keys with this snapshot.
    // No raw response identifier or additional persisted field.
    fileprivate let links:[String:Date]
}

public struct SessionActivity: Identifiable, Sendable {
    public let provider:Provider
    public var moreSessionsAvailable = false
    public var spansProjectDirectories = false
    public let id,project:String
    public let parent:String?
    public let last,first:Date
    // A terminal marker may be on a later day than the last accepted response.
    public let latestUsage:Date?
    public let latestProject:String?
    // All retained dates for this session alone, independent of the turn limit.
    let ownSummary:ModelBreakdown.PurposeSummary
    public var usage:ActivityUsage { ownSummary.usage }
    public var byModel:[ModelBreakdown.ModelPurposes] { ownSummary.byModel }
    public var inconclusive:Int { ownSummary.inconclusive }
    public let turns:[ActivityTurn]
    public let family:ActivityUsage?
    public let children:[String]
    public let descendantCount:Int
    public let descendantUsage:ActivityUsage?
    public let incomplete:Bool

    /// Exact membership in a retained turn. A marker in that turn does not
    /// identify which one of its responses produced the marker.
    public func turn(containing row:Entry) -> ActivityTurn? {
        guard row.provider == provider, row.session == id, row.session != "—",
              row.series == nil, row.attribution != .ambiguous else { return nil }
        return turns.first { $0.links[row.id] == row.date }
    }

    public func canBreakDown(net:Bool) -> Bool {
        guard !incomplete, let own = usage.shown(net:net),
              let nested = descendantUsage?.shown(net:net), let total = family?.shown(net:net) else { return false }
        return own + nested == total
    }
}

/// Only the newest three rounds per session survive. References point to
/// canonical ledger entries. Neither reported usage nor model is duplicated.
struct TurnBook:Codable,Equatable {
    struct Round:Codable,Equatable {
        var start:Date?
        var end:Date?
        var terminal:ActivityStatus?
        var last:Date
        var replies:[String:Date] = [:]
        var damaged = false
        // Optional for exact re-encoding of older archives. The timestamp
        // lets day deletion and collection gaps cover this input separately.
        var noticeAt:Date?
        // Latest observation per allowlisted label, bounded independently
        // of response volume. Not a bill, ownership link or turn timestamp.
        var reviews:[String:Date]?
        var output:TurnOutput?
        // Store separately so a v5 reader never encounters a TurnOutput
        // with neither of the two fields that it understands.
        var inputs:[TurnOutput.Pair]?
        mutating func accept(_ kind:TurnSignal.Kind, date:Date, response:String?) {
            switch kind {
            case .review: return
            case .started:
                if let start, start != date { damaged = true }
                start = min(start ?? date,date)
            case .completed,.failed,.interrupted:
                let status:ActivityStatus = kind == .completed ? .completed : kind == .failed ? .failed : .interrupted
                if let terminal, terminal != status || end != date { damaged = true }
                terminal = status
                end = max(end ?? date,date)
            case .response:
                guard let response else { damaged = true; return }
                guard replies[response] == nil else { return }
                if replies.count < 256 { replies[response] = date }
                else { damaged = true }
            }
            last = max(last,date)
        }
        var state:ActivityStatus {
            guard !damaged, start.map({ $0 <= (end ?? last) }) ?? true,
                  replies.values.allSatisfy({ $0 >= (start ?? $0) && $0 <= (end ?? last) })
            else { return .unknown }
            return terminal ?? (start == nil ? .unknown : .started)
        }
    }
    struct Session:Codable,Equatable {
        // Older archives omit the source and carry only Codex activity.
        var source:Provider?
        var provider:Provider { source ?? .codex }
        var project:String
        var parent:String?
        var ambiguous = false
        var rounds:[String:Round] = [:]
        var last:Date { rounds.values.map(\.last).max() ?? .distantPast }
        var latest:[String] {
            rounds.keys.sorted { a,b in
                let x = rounds[a]!, y = rounds[b]!
                let lhs = x.start ?? x.last, rhs = y.start ?? y.last
                return lhs == rhs ? a < b : lhs > rhs
            }
        }
    }
    var hasGeminiTurns:Bool { sessions.values.contains { $0.source == .gemini } }
    var hasClaudeTurns:Bool { sessions.values.contains { $0.source == .claude } }
    private(set) var sessions:[String:Session] = [:]
    private(set) var limited = false
    // Keep optional task metadata separate from the 500k authoritative facts budget.
    // JSONEncoder.sortedKeys only sorts object keys. Synthesized Set coding
    // changed the array order across decodes, breaking the strict backup
    // round-trip check. New sets write sorted keys. Preserve an older writer's
    // permutation until the next edit, while still rejecting duplicate keys.
    @propertyWrapper private struct RedactionKeys: Codable, Equatable {
        private var original: [String]?
        var wrappedValue: Set<String> { didSet { original = nil } }

        init(wrappedValue: Set<String>) { self.wrappedValue = wrappedValue }

        init(from decoder: Decoder) throws {
            let values = try [String](from: decoder)
            guard values.count <= TurnBook.redactionLimit else { throw LocalError.invalid }
            wrappedValue = Set(values)
            guard wrappedValue.count == values.count else { throw LocalError.invalid }
            if values != values.sorted() { original = values }
        }

        func encode(to encoder: Encoder) throws {
            try (original ?? wrappedValue.sorted()).encode(to: encoder)
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.wrappedValue == rhs.wrappedValue }
    }

    @RedactionKeys private var redactions = Set<String>()
    private var clearedThrough:Date?
    // Older marker-only turns may already have fallen out of the three-turn
    // window. Keep only a scope digest and the deletion time, never an alias.
    private var markerCutoffs:[String:Date]?
    private var suspended = false
    private static let redactionLimit = 8192
    static func demo(rows:[String:Entry]) -> TurnBook {
        var result = TurnBook()
        for session in ["Timeline","Search"] {
            var item = Session(project:"Northstar",parent:session == "Search" ? "Timeline" : nil)
            for offset in 0...2 {
                let entries = rows.values.filter { $0.session == session && $0.id.hasPrefix("sample-\(offset)-") }
                guard let first = entries.map(\.date).min(),let last = entries.map(\.date).max() else { continue }
                var r = Round(start:first.addingTimeInterval(-30),end:last,terminal:.completed,last:last)
                for row in entries { r.replies[row.id] = row.date }
                if session == "Timeline" && offset == 0 {
                    r.noticeAt = first.addingTimeInterval(-1)
                    let pair = TurnOutput.Pair(first:first,last:last)
                    r.output = TurnOutput(message:pair,tool:pair)
                    r.inputs = [pair,pair,pair]
                }
                if session == "Timeline" && offset == 1 { r.reviews = ["gpt-5.6-luna":last.addingTimeInterval(2)] }
                item.rounds["demo-\(session)-\(offset)"] = r
            }
            result.sessions[session] = item
        }
        return result
    }
    var links:Set<String> { Set(sessions.values.flatMap { $0.rounds.values.flatMap { $0.replies.keys } }) }
    var hasNotices:Bool { sessions.values.contains { $0.rounds.values.contains { $0.noticeAt != nil } } }
    var hasMultipleInputs:Bool { sessions.values.contains { $0.rounds.values.contains { $0.inputs != nil } } }
    var hasOutputs:Bool { sessions.values.contains { $0.rounds.values.contains { $0.output != nil } } }
    var hasReviews:Bool { sessions.values.contains { $0.rounds.values.contains { $0.reviews != nil } } }
    static let sessionLimit = 1024, linkLimit = 16384
    var valid:Bool {
        func validDate(_ date:Date) -> Bool { (0...253402300799).contains(date.timeIntervalSince1970) }
        var remaining = Self.linkLimit
        guard sessions.count <= Self.sessionLimit, redactions.count + (markerCutoffs?.count ?? 0) <= Self.redactionLimit,
              markerCutoffs?.allSatisfy({ Ledger.keyOK($0.key) && validDate($0.value) }) ?? true,
              redactions.allSatisfy(Ledger.keyOK), clearedThrough.map(validDate) ?? true,
              !suspended || (limited && sessions.isEmpty) else { return false }
        for (key,s) in sessions {
            guard s.source == nil || (s.provider.usesPromptTurns && s.parent == nil),
                  s.parent.flatMap({ sessions[$0]?.source }) == nil,
                  key != "—", Ledger.aliasOK(key,"S-"), Ledger.aliasOK(s.project,"P-"),
                  s.parent.map({ $0 != "—" && $0 != key && Ledger.aliasOK($0,"S-") }) ?? true,
                  (1...3).contains(s.rounds.count), redactions.isDisjoint(with:s.rounds.keys) else { return false }
            for (id,r) in s.rounds {
                remaining -= r.replies.count
                if let notice = r.noticeAt {
                    guard validDate(notice), let start = r.start, start <= notice,
                          r.replies.values.contains(where: { notice <= $0 }) else { return false }
                }
                if let inputs = r.inputs {
                    guard let start = r.start, let end = r.end, !r.replies.isEmpty, r.state == .completed,
                          (2...TurnOutput.inputLimit).contains(inputs.count),
                          inputs.allSatisfy({ validDate($0.first) && validDate($0.last) && start <= $0.first &&
                              $0.first <= $0.last && $0.last <= end }) else { return false }
                }
                if let output = r.output {
                    guard let start = r.start, let end = r.end, !r.replies.isEmpty, r.state == .completed,
                          output.filtered({ validDate($0) && start <= $0 && $0 <= end }) == output else { return false }
                }
                if let labels = r.reviews {
                    guard let start = r.start, !r.replies.isEmpty, !labels.isEmpty,
                          labels.allSatisfy({ (key,stamp) in
                              (key == "—" || TurnSignal.reviewModels.contains(key)) && validDate(stamp) && stamp >= start
                          }) else { return false }
                }
                guard remaining >= 0, Ledger.keyOK(id), r.replies.count <= 256,
                      (r.terminal == nil) == (r.end == nil),
                      r.terminal.map({ [.failed,.completed,.interrupted].contains($0) }) ?? true,
                      validDate(r.last), [r.start,r.end].compactMap({$0}).allSatisfy({ validDate($0) && $0 <= r.last }),
                      r.replies.allSatisfy({ Ledger.keyOK($0.key) && validDate($0.value) && $0.value <= r.last })
                else { return false }
            }
        }
        return true
    }
    var explicitExclusionCount: Int { redactions.count }

    // Only import specific deleted turns and detached owner keys. A foreign
    // clock cutoff or suspension could silence unrelated local tasks.
    mutating func mergeExclusions(from other: TurnBook) throws -> Int {
        guard !suspended, !other.redactions.isEmpty else { return 0 }
        var incoming = other.redactions.subtracting(redactions)
        guard !incoming.isEmpty else { return 0 }
        let count = incoming.count
        for (id, session) in sessions {
            incoming.subtract(session.rounds.keys)
            incoming.remove(Ledger.key("parent",id))
            if let parent = session.parent { incoming.remove(Ledger.key("parent",parent)) }
        }
        guard redactions.count + incoming.count + (markerCutoffs?.count ?? 0) <= Self.redactionLimit
        else { throw LocalError.tooLarge }
        if !incoming.isEmpty { redactions.formUnion(incoming) }
        return count - incoming.count
    }

    mutating func ingest(_ events:[TurnSignal],provider:Provider = .codex,scope:String,blocked:Set<String>,excludedProjects:Set<String> = [],excluded:(Date)->Bool) {
        guard !events.isEmpty, !suspended else { return }
        var aliases:[String:String] = [:]
        func name(_ alias:String) -> String {
            if let value = aliases[alias] { return value }
            let value = Ledger.alias(Ledger.key(provider.rawValue,scope,alias),"S")
            aliases[alias] = value
            return value
        }
        // Decide exclusions before trimming. A rejected start must never evict a valid round.
        var rejected = Set<String>(), linked = Set<String>()
        var prepared:[(TurnSignal,String,String,String?)] = []
        var reviews:[(TurnSignal,String,String,String)] = []
        for e in events where e.session != "—" {
            if !excludedProjects.isEmpty && excludedProjects.contains(Ledger.alias(e.project,"P")) { continue }
            let session = name(e.session)
            let key = Ledger.key("turn",scope,session,e.turn)
            if redactions.contains(key) || rejected.contains(key) { continue }
            if case .review(let model) = e.kind {
                if e.parent == nil, !excluded(e.date), model == "—" || TurnSignal.reviewModels.contains(model) {
                    reviews.append((e,session,key,model))
                }
                continue
            }
            let response:String?
            if case .response(let raw) = e.kind { response = Ledger.key(provider.rawValue,scope,raw) }
            else { response = nil }
            if excluded(e.date) || response.map(blocked.contains) == true {
                rejected.insert(key)
                sessions[session]?.rounds.removeValue(forKey:key)
                if sessions[session]?.rounds.isEmpty == true { sessions.removeValue(forKey:session) }
                continue
            }
            if response != nil, clearedThrough != nil || markerCutoffs != nil { linked.insert(key) }
            prepared.append((e,session,key,response))
        }
        for (e,session,key,response) in prepared where !rejected.contains(key) {
            if !linked.contains(key), sessions[session]?.rounds[key] == nil {
                if let clearedThrough, e.date <= clearedThrough { continue }
                if let markerCutoffs {
                    if let stop = markerCutoffs[Ledger.key("markers",session)], e.date <= stop { continue }
                    if let stop = markerCutoffs[Ledger.dayKey(provider,e.date)], e.date <= stop { continue }
                }
            }
            var parent = e.parent.map(name)
            // A child can arrive after its parent was erased, even when
            // there was no child to detach at deletion time.
            let detached = parent.map {
                redactions.contains(Ledger.key("parent",$0)) ||
                (sessions[$0] == nil && markerCutoffs?[Ledger.key("markers",$0)] != nil)
            } ?? false
            if detached { parent = nil }
            let project = Ledger.alias(e.project,"P")
            var s = sessions.removeValue(forKey:session) ?? Session(source:provider == .codex ? nil : provider,project:project,parent:parent)
            let mergedProject = provider.replayProject(s.project,project)
            if let mergedProject { s.project = mergedProject }
            if detached || s.parent != parent || parent == session || mergedProject == nil {
                s.ambiguous = true
                s.parent = nil
            }
            var round = s.rounds.removeValue(forKey:key) ?? Round(last:e.date)
            round.accept(e.kind,date:e.date,response:response)
            // A later archive can supply context for a previously imported
            // response. It cannot revive a deleted marker or another session.
            if let notice = e.noticeAt, let response, round.replies[response] == e.date,
               let start = round.start, start <= notice, notice <= e.date,
               !s.ambiguous, s.parent == nil, !excluded(notice),
               clearedThrough.map({ notice > $0 }) ?? true,
               markerCutoffs?[Ledger.key("markers",session)].map({ notice > $0 }) ?? true,
               markerCutoffs?[Ledger.dayKey(provider,notice)].map({ notice > $0 }) ?? true {
                round.noticeAt = min(round.noticeAt ?? notice,notice)
            }
            if (round.output != nil || round.inputs != nil) && round.state != .completed {
                round.inputs = nil
                round.output = nil
            } else if e.kind == .completed, let output = e.output, round.state == .completed, let start = round.start,
                      let witness = output.witness, !s.ambiguous, s.parent == nil,
                      round.replies[Ledger.key(provider.rawValue,scope,witness.row)] == witness.stamp {
                let sessionStop = markerCutoffs?[Ledger.key("markers",session)]
                let accepted = output.filtered { stamp in
                    start <= stamp && stamp <= e.date && !excluded(stamp) &&
                    (clearedThrough.map { stamp > $0 } ?? true) && (sessionStop.map { stamp > $0 } ?? true) &&
                    (markerCutoffs?[Ledger.dayKey(provider,stamp)].map { stamp > $0 } ?? true)
                }
                if var accepted {
                    accepted.witness = nil
                    if let inputs = accepted.inputs, inputs.count > (round.inputs?.count ?? 0) {
                        round.inputs = inputs
                    }
                    accepted.inputs = nil
                    if !accepted.empty { round.output = accepted.merging(round.output) }
                }
            }
            s.rounds[key] = round
            if s.rounds.count > 3 { s.rounds.removeValue(forKey:s.latest.last!) }
            sessions[session] = s
            if sessions.count > 2*Self.sessionLimit { trim() }
        }
        // These signals may arrive after completion or before a response in
        // the batch. Never create a turn, change ordering, or reject a round
        // because the review itself is excluded.
        for (event,session,key,label) in reviews where !rejected.contains(key) {
            let stamp = event.date
            guard sessions[session]?.parent == nil, sessions[session]?.ambiguous == false,
                  sessions[session]?.project == Ledger.alias(event.project,"P"),
                  let round = sessions[session]?.rounds[key], !round.damaged, !round.replies.isEmpty,
                  let start = round.start, start <= stamp,
                  clearedThrough.map({ stamp > $0 }) ?? true,
                  markerCutoffs?[Ledger.key("markers",session)].map({ stamp > $0 }) ?? true,
                  markerCutoffs?[Ledger.dayKey(provider,stamp)].map({ stamp > $0 }) ?? true,
                  round.reviews?[label].map({ $0 < stamp }) ?? true else { continue }
            var labels = round.reviews ?? [:]
            labels[label] = stamp
            sessions[session]?.rounds[key]?.reviews = labels
        }
        trim()
    }

    private mutating func trim() {
        var remaining = Self.linkLimit
        let order = sessions.keys.sorted {
            let x = sessions[$0]!.last, y = sessions[$1]!.last
            return x == y ? $0 < $1 : x > y
        }
        for (i,key) in order.enumerated() {
            if i >= Self.sessionLimit { sessions.removeValue(forKey:key); limited = true; continue }
            var s = sessions[key]!
            for id in s.latest {
                let n = s.rounds[id]!.replies.count
                if n > remaining {
                    s.rounds[id]?.replies = [:]
                    s.rounds[id]?.noticeAt = nil
                    s.rounds[id]?.reviews = nil
                    s.rounds[id]?.output = nil
                    s.rounds[id]?.inputs = nil
                    s.rounds[id]?.damaged = true
                    limited = true
                } else { remaining -= n }
            }
            sessions[key] = s
        }
    }

    private mutating func suppressMarkers(_ key:String,through date:Date) {
        if markerCutoffs == nil { markerCutoffs = [:] }
        if (markerCutoffs?.count ?? 0) <= Self.redactionLimit { markerCutoffs?[key] = date }
    }

    mutating func erase(_ scope:EraseScope, removed:[Entry], groups:ProjectGroups) {
        // Suspension has already discarded all optional metadata. Keep the
        // limited flag valid so subsequent ledger erases can still commit.
        guard !suspended else { return }
        let now = Date()
        switch scope {
        case .all:
            clearedThrough = now
            markerCutoffs = nil
        case .provider(.codex):
            clearedThrough = now
        case .provider(let p) where p.usesPromptTurns:
            break // These providers emit no standalone markers. Response deletions block replay.
        case .provider: return
        case .session(let id):
            if sessions[id] != nil || removed.contains(where: { $0.provider == .codex }) {
                suppressMarkers(Ledger.key("markers",id),through:now)
            }
        case .project(let id), .excludeProject(let id):
            let affected = Set(removed.filter { $0.provider == .codex }.map(\.session))
                .union(sessions.compactMap { groups.resolve($0.value.project) == id ? $0.key : nil })
            for name in affected { suppressMarkers(Ledger.key("markers",name),through:now) }
        case .day(let day,let p),.excludeDay(let day,let p):
            if p == nil || p == .codex { suppressMarkers(Ledger.dayKey(.codex,day),through:now) }
        }
        var detached = Set<String>()
        let ids = Set(removed.map(\.id))
        for (key,var s) in sessions {
            for (id,r) in s.rounds {
                let selected:Bool
                switch scope {
                case .all: selected = true
                case .provider(let p): selected = p == s.provider
                case .session(let name): selected = key == name
                case .project(let project), .excludeProject(let project): selected = groups.resolve(s.project) == project
                case .day(let day,let p),.excludeDay(let day,let p):
                    let stamps = [r.start,r.end,r.last,r.noticeAt].compactMap({$0}) + (r.reviews.map { Array($0.values) } ?? [])
                    let inputDates = (r.inputs ?? []).flatMap { [$0.first,$0.last] }
                    selected = (p == nil || p == s.provider) && (stamps + (r.output?.dates ?? []) + inputDates).contains {
                        Calendar.current.isDate($0,inSameDayAs:day)
                    }
                }
                if selected || !ids.isDisjoint(with:r.replies.keys) {
                    redactions.insert(id)
                    s.rounds.removeValue(forKey:id)
                }
            }
            if s.rounds.isEmpty {
                sessions.removeValue(forKey:key)
                detached.insert(key)
            }
            else { sessions[key] = s }
        }
        // A late child may be the first reference to its erased owner.
        // Record the exclusion even when no child exists to detach yet.
        for owner in detached { redactions.insert(Ledger.key("parent", owner)) }
        for (key,s) in sessions {
            if let parent = s.parent, detached.contains(parent) {
                sessions[key]?.parent = nil
                sessions[key]?.ambiguous = true
            }
        }
        if sessions.isEmpty { limited = false }
        if redactions.count + (markerCutoffs?.count ?? 0) > Self.redactionLimit {
            // Prefer missing task details to resurrecting an erased record.
            sessions.removeAll()
            redactions.removeAll()
            markerCutoffs = nil
            suspended = true
            limited = true
        }
    }
}

/// Derived while reading authoritative facts, including those outside the
/// visible week. Only known sessions and recent response rows need storage.
struct ActivityIndex {
    struct Span {
        var summary = ModelBreakdown.PurposeSummary()
        var usage:ActivityUsage { summary.usage }
        var first:Date?, last:Date?
        var project:String?
        var spansDirectories = false
        private var knownDirectory:String?
        mutating func add(_ row:Entry) {
            if row.provider == .claude, row.project != "—" {
                if let knownDirectory { spansDirectories = spansDirectories || knownDirectory != row.project }
                else { knownDirectory = row.project }
            }
            summary.add(row)
            first = min(first ?? row.date,row.date)
            if last == nil || row.date > last! || (row.date == last && row.project < (project ?? row.project)) {
                last = row.date
                project = row.project
            }
        }
    }
    // Usage-only sources have stable sessions but no reliable turn markers.
    // Keep complete spans rather than evicting a session and later showing a
    // partial lifetime total. Never write these derived summaries into backups.
    private(set) var usageOnly:[Provider:[String:Span]] = [:]
    private(set) var overflow = Set<Provider>()
    private var wanted = Set<String>()
    private var sessions = Set<String>()
    private var seen = Set<String>()
    private var saturated = false
    private(set) var spans:[String:Span] = [:]
    private(set) var replies:[String:Entry] = [:]

    init(_ book:TurnBook = TurnBook()) {
        wanted = book.links
        sessions = Set(book.sessions.keys)
    }
    mutating func follow(_ book:TurnBook) -> Bool {
        let updated = Set(book.sessions.keys)
        let added = updated.subtracting(sessions)
        guard added.isEmpty || (!saturated && seen.isDisjoint(with:added)) else { return false }
        sessions = updated
        wanted = book.links
        spans = spans.filter { updated.contains($0.key) }
        replies = replies.filter { wanted.contains($0.key) }
        return true
    }
    mutating func bind(_ row:Entry) {
        if wanted.contains(row.id) { replies[row.id] = row }
    }
    mutating func add(_ row:Entry) {
        guard row.provider.supportsTasks, row.session != "—" else { return }
        if !row.provider.supportsTurns {
            let provider = row.provider
            if (usageOnly[provider]?.count ?? 0) >= TurnBook.sessionLimit && usageOnly[provider]?[row.session] == nil {
                overflow.insert(provider)
                return
            }
            usageOnly[provider,default:[:]][row.session,default:Span()].add(row)
            return
        }
        if seen.count < 65_536 { seen.insert(row.session) } else { saturated = true }
        guard sessions.contains(row.session) else { return }
        spans[row.session,default:Span()].add(row)
        bind(row)
    }
}

extension Ledger {
    public var activityLimited:Bool { activity.limited }
    public func taskSummaries() -> [SessionActivity] {
        let records = activity.sessions
        var index:ActivityIndex
        if let history { index = history.activity }
        else {
            index = ActivityIndex(activity)
            for row in facts.values { index.add(row) }
        }
        var parents:[String:String] = [:], children:[String:[String]] = [:]
        var ambiguous = Set<String>()
        for (id,s) in records {
            // Claude sessions have no parent graph. A working-directory change
            // does not invalidate exact per-response IDs within the same session.
            // Preserve all scope, time, missing-row and duplicate-claim checks.
            let multiDirectory = s.provider == .claude && s.parent == nil && index.spans[id]?.spansDirectories == true
            if s.ambiguous && !multiDirectory { ambiguous.insert(id) }
            guard let direct = s.parent else { continue }
            var key:String? = direct, path:Set<String> = [id]
            while let p = key {
                guard path.insert(p).inserted, path.count <= 33, let owner = records[p], !owner.ambiguous
                else { ambiguous.insert(id); break }
                key = owner.parent
            }
            if !ambiguous.contains(id) {
                parents[id] = direct
                children[direct,default:[]].append(id)
            }
        }
        let disputed = Set(disputes.values)
        var claimed = Set<String>(), repeated = Set<String>()
        for (id,s) in records {
            for r in s.rounds.values {
                for response in r.replies.keys where index.replies[response]?.session == id {
                    if !claimed.insert(response).inserted { repeated.insert(response) }
                }
            }
        }
        // Resolve each turn once so a child's missing round propagates to
        // every ancestor, even when the child has other measured rounds.
        var turnsBySession = [String:[ActivityTurn]]()
        var gaps = ambiguous
        for (id,s) in records {
            let rounds = s.latest.map { key -> ActivityTurn in
                let r = s.rounds[key]!
                var models = Set<String>(), summary = ModelBreakdown.PurposeSummary()
                var gap = r.damaged
                for (reply,stamp) in r.replies {
                    guard let row = index.replies[reply], row.session == id, row.provider == s.provider,
                          row.date == stamp, !repeated.contains(reply) else { gap = true; continue }
                    summary.add(row)
                    if let model = row.model { models.insert(model) }
                }
                let canShow = !gap && r.state != .unknown && s.parent == nil && !s.ambiguous && summary.usage.count > 0
                let reviews = canShow ? r.reviews : nil
                return ActivityTurn(id:key,start:r.start,end:r.end,last:r.last,
                    state:gap ? .unknown : r.state,models:models.sorted(),usage:summary.usage,
                    purposes:summary.purposes,inconclusive:summary.inconclusive,
                    incomplete:gap || r.state == .unknown || r.start == nil || summary.usage.count == 0,
                    hasSubagentNotice:r.noticeAt != nil && canShow,
                    reviews:reviews ?? [:],
                    reviewAfterEnd:r.end.map { end in reviews?.values.contains { $0 > end } == true } ?? false,
                    hasFinalMessage:canShow && r.output?.message != nil,
                    hasToolExchange:canShow && r.output?.tool != nil,
                    observedUserInputs:canShow ? r.inputs?.count : nil,
                    links:!gap && r.state != .unknown && r.start != nil && !ambiguous.contains(id) ? r.replies : [:])
            }
            turnsBySession[id] = rounds
            if rounds.contains(where:\.incomplete) { gaps.insert(id) }
        }
        func summary(_ id:String,_ s:TurnBook.Session) -> SessionActivity {
            let span = index.spans[id] ?? ActivityIndex.Span()
            let rounds = turnsBySession[id] ?? []
            let start = rounds.compactMap(\.start).min() ?? s.last
            var descendants = ActivityUsage(), descendantCount = 0, queue = children[id] ?? []
            var gap = activity.limited || health[s.provider]?.incomplete == true || disputed.contains(s.provider) || gaps.contains(id)
            while let child = queue.popLast() {
                let part = index.spans[child]?.usage ?? ActivityUsage()
                descendants.combine(part)
                descendantCount += 1
                if part.count == 0 || gaps.contains(child) { gap = true }
                queue.append(contentsOf:children[child] ?? [])
            }
            var family = span.usage
            family.combine(descendants)
            let project = span.spansDirectories ? span.project ?? s.project : s.project
            return SessionActivity(provider:s.provider,spansProjectDirectories:span.spansDirectories,
                id:id,project:groups.resolve(project),parent:parents[id],
                last:max(s.last,span.last ?? s.last),first:min(start,span.first ?? start),
                latestUsage:span.last,latestProject:span.project.map(groups.resolve),ownSummary:span.summary,
                turns:rounds,family:children[id] == nil ? nil : family,
                children:(children[id] ?? []).sorted(),descendantCount:descendantCount,
                descendantUsage:descendantCount == 0 ? nil : descendants,incomplete:gap)
        }
        var result = records.map(summary)
        for (provider,sessions) in index.usageOnly {
            let partial = health[provider]?.incomplete == true || disputed.contains(provider)
            for (id,span) in sessions {
                guard let first = span.first, let last = span.last, let raw = span.project else { continue }
                let project = groups.resolve(raw)
                result.append(SessionActivity(provider:provider,moreSessionsAvailable:index.overflow.contains(provider),
                    id:id,project:project,parent:nil,last:last,first:first,latestUsage:last,latestProject:project,
                    ownSummary:span.summary,turns:[],family:nil,children:[],descendantCount:0,
                    descendantUsage:nil,incomplete:partial))
            }
        }
        return result.sorted { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
    }
}
