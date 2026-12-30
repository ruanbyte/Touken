import Foundation

// Deliberately not Codable. The scanner, history and resume image never store
// this projection. Timing is local to a proven Codex turn, never a session.
public struct TurnEvidence: Equatable, Sendable {
    public let turn, turnSize: Int
    public let task: String
    public let retries, failures, reads, repeatedReads: Int
    public let auxiliary: Bool
    public let earliest, latest:Date?
    public let toolSequence:String?
    public let checkpointIndex, checkpointMs, turnMs, toolWaitMs:Int?
}

private enum TaskCode: String {
    case fix, review, refactor, test, docs, research, feature, other
    private static let patterns: [(Self,String)] = [
        (.fix, #"修复|修正|排错|排查|解决故障|\b(fix|debug|troubleshoot|repair)\b"#),
        (.review, #"审查|评审|审计|审阅|\b(review|audit)\b"#),
        (.refactor, #"重构|整理代码|\brefactor\b"#),
        (.test, #"测试|回归|验收|\b(tests?|verify|validate)\b"#),
        (.docs, #"文档|说明书|写说明|教程|\b(document|documentation|docs|readme|tutorial)\b"#),
        (.research, #"调研|调查|分析|研究|解释|比较|了解|\b(research|investigate|analyze|compare|explain)\b"#),
        (.feature, #"开发|实现|增加|新增|添加|构建|创建|\b(implement|build|create|add|develop)\b"#)
    ]
    static func classify(_ content:Any?, block:String) -> Self? {
        func category(_ value:Any?) -> Self? {
            guard let text = value as? String else {return nil}
            let head = String(decoding:text.utf16.prefix(4096),as:UTF16.self).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !head.isEmpty, !["# AGENTS.md instructions","<environment_context>","<permissions instructions>",
                "<system-reminder>","<local-command-","<ide_"].contains(where:head.hasPrefix) else {return nil}
            return patterns.first { head.range(of:$0.1,options:[.regularExpression,.caseInsensitive]) != nil }?.0 ?? .other
        }
        if let blocks=content as? [Any] {
            for case let item as ImportObject in blocks where item.field("type")==block {
                if let task=category(item["text"]) {return task}
            }
            return nil
        }
        return category(content)
    }
}

private func token(_ value:Any?) -> String? {
    guard let text=value as? String, text.utf8.count<=2048, text.utf16.count<=512,
          !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return nil}
    return text
}

private func integer(_ value:Any?) -> Int? {
    guard let n=value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else {return nil}
    return Int(n.stringValue)
}

private func flag(_ value:Any?) -> Bool? {
    guard let n=value as? NSNumber, CFGetTypeID(n)==CFBooleanGetTypeID() else {return nil}
    return n.boolValue
}

private struct Counts: Equatable {
    var retries=0, failures=0, reads=0, repeatedReads=0
}

// Only equality witnesses live across appends. Never retain the arguments,
// tool ID, path, output or original turn ID. Each new turn drops the table.
private struct Operations {
    // Keep this vocabulary aligned with Helpers/insights/index.mjs. Tool
    // names, including names of third-party extensions, never leave begin().
    enum Kind:String {
        case read, write, shell, search, web, agent, other
        init(_ name:String) {
            switch name {
            case "Read","read_file","readFile","view_image":self = .read
            case "Write","Edit","MultiEdit","write_file","apply_patch":self = .write
            case "Bash","exec_command","shell","shell_command":self = .shell
            case "Glob","Grep","grep_files","list_dir","search_files":self = .search
            case "WebSearch","WebFetch","web_search","web_fetch":self = .web
            case "Agent","Task","spawn_agent","multi_agent_v1.spawn_agent","followup_task":self = .agent
            default:self = .other
            }
        }
    }
    enum Result { case pending, success, failed, conflict }
    struct Call {
        let at:Date?, kind:Kind
        var ended:Date?
        var result=Result.pending
        var retried=false
        var label:String {
            let outcome=result == .failed ? "failure":result == .success ? "success":"unknown"
            return kind.rawValue+":"+outcome
        }
    }
    private var calls=[String:Call](), last=[String:String](), events=Set<String>()
    private var starts=[String]()
    private var ordered=true
    var counts=Counts()
    var overflow=false
    var sequence:String? {
        guard ordered,!starts.isEmpty,starts.count==calls.count else {return nil}
        return starts.compactMap {calls[$0]?.label}.joined(separator:",")
    }

    private func operation(_ tool:Any?, _ input:Any?) -> (String,Bool)? {
        guard let name=token(tool) else {return nil}
        let fields:ImportObject
        if let text=input as? String {
            guard text.utf8.count<=4096, let object=try? ImportBatch.decode(text) else {return nil}
            fields=object
        } else if let object=input as? ImportObject {fields=object}
        else {return nil}
        // Tool options are untrusted. Bound recursion before re-encoding a
        // parsed object, independently of the enclosing usage measurement.
        var budget=4096
        func bounded(_ item:Any,_ depth:Int) -> Bool {
            budget -= 1
            guard depth<24, budget>=0 else {return false}
            if let s=item as? String {budget -= s.utf8.count}
            if let obj=item as? ImportObject {
                for (key,value) in obj {
                    budget -= key.utf8.count
                    if !bounded(value,depth+1) {return false}
                }
            } else if let a=item as? [Any] {
                for value in a where !bounded(value,depth+1) {return false}
            }
            return budget>=0
        }
        guard bounded(fields,0),let args=try? JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys]),
              args.count<=4096 else {return nil}
        let path=fields.field("file_path") ?? fields.field("path") ?? fields.field("filePath")
        let command=fields.field("command") ?? fields.field("cmd") ?? ""
        let read=(["Read","read_file","readFile"].contains(name) && path != nil) ||
            (["exec_command","shell_command","Bash"].contains(name) &&
             command.range(of:#"^\s*(cat|head|tail|sed\s+-n)\s+[^&|;<>$`\r\n]+\z"#,options:.regularExpression) != nil)
        return (Ledger.key(name,args.base64EncodedString()),read)
    }

    mutating func begin(_ raw:Any?,_ name:Any?,_ input:Any?,_ line:ImportObject) {
        guard let id=token(raw),let name=token(name) else {ordered=false;return}
        let call=Ledger.key(id),kind=Kind(name)
        if let old=calls[call] {
            if old.kind != kind {ordered=false}
            return
        }
        guard calls.count<1024 else {overflow=true;return}
        let start=token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)}
        if ordered,starts.count<128,let start,start >= (starts.last.flatMap {calls[$0]?.at} ?? start) {
            starts.append(call)
        } else {ordered=false}
        calls[call]=Call(at:start,kind:kind)
        guard let (op,read)=operation(name,input) else {return}
        let prior=last.updateValue(call,forKey:op)
        if let prior,calls[prior]?.result == .failed,let end=calls[prior]?.ended,let start,end<=start {
            calls[prior]?.retried=true
            counts.retries+=1
        }
        if read {
            counts.reads+=1
            if prior != nil {counts.repeatedReads+=1}
        }
    }

    private func outcome(_ result:ImportObject,shell:Bool)->Result {
        var failure=flag(result["is_error"])==true || flag(result["success"])==false || result.field("status")=="failed"
        var success=flag(result["is_error"])==false || flag(result["success"])==true
        func note(_ code:Int) {
            if code==0 {success=true} else {failure=true}
        }
        if let code=integer(result["exit_code"]) {note(code)}
        if shell,let output=result["output"] as? String {
            let head=String(decoding:output.utf16.prefix(512),as:UTF16.self)
            // Only a shell's structured prefix can prove an exit status.
            let pattern=#"^(?:Chunk ID: [^\n]+\n)?(?:Wall time: [^\n]+\n)?(?:Process exited with code|Exit code:) -?[0-9]{1,10}\r?\n"#
            if let prefix=head.range(of:pattern,options:.regularExpression),
               let digits=head[prefix].split(whereSeparator:\.isWhitespace).last,let code=Int(digits) {note(code)}
        }
        if failure && success {return .conflict}
        return failure ? .failed : success ? .success : .pending
    }

    mutating func end(_ raw:Any?,_ result:ImportObject,_ line:ImportObject) {
        guard let id=token(raw) else {return}
        let call=Ledger.key(id)
        guard let prior=calls[call],prior.result != .conflict,let start=prior.at,
              let stamp=token(line["timestamp"]),let end=try? ImportBatch.timestamp(stamp),end>=start else {return}
        let next=outcome(result,shell:prior.kind == .shell)
        guard next != .pending,next != prior.result else {return}
        if next == .conflict || prior.result != .pending {
            if prior.result == .failed {counts.failures-=1}
            if prior.retried {counts.retries-=1}
            calls[call]?.result = .conflict
        } else {
            if next == .failed {counts.failures+=1}
            calls[call]?.result=next
            calls[call]?.ended=end
        }
    }

    mutating func event(_ line:ImportObject, attempt:Any?=nil, failure:Bool=false) {
        guard let at=token(line["timestamp"]), (try? ImportBatch.timestamp(at)) != nil else {return}
        guard events.count<1024 else {overflow=true;return}
        let key=Ledger.key(failure ? "error":"retry",at,integer(attempt).map(String.init) ?? "")
        guard events.insert(key).inserted else {return}
        if failure {counts.failures+=1} else {counts.retries+=1}
    }
}

// Use the fractional timestamps validated by ImportBatch, before formatting
// for display or export. Bounds on durations also precede integer conversion.
private let maxTimingMs=604_800_000
private func milliseconds(_ date:Date) -> Int {
    Int((date.timeIntervalSince1970*1000).rounded())
}

private func durationMs(_ p:ImportObject) -> Int? {
    func number(_ raw:Any?) -> Double? {
        guard let n=raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID() else {return nil}
        return n.doubleValue
    }
    let value:Double
    if let raw=p["duration_ms"] {
        guard let n=number(raw) else {return nil}
        value=n
    } else if let parts=p.object("duration") {
        guard let seconds=integer(parts["secs"]),seconds>=0,
              let nanos=integer(parts["nanos"]),(0..<1_000_000_000).contains(nanos) else {return nil}
        value=Double(seconds)*1000+Double(nanos)/1_000_000
    } else if let raw=token(p["duration"]),raw.utf8.count<=64 {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.range(of:#"^[0-9]+(?:\.[0-9]+)?(?:ms|s)?\z"#,options:.regularExpression) != nil else {return nil}
        let unit=text.hasSuffix("ms") ? 2:text.hasSuffix("s") ? 1:0
        guard let n=Double(text.dropLast(unit)) else {return nil}
        value=unit==1 ? n*1000:n
    } else {return nil}
    guard value>=0.5,value<=Double(maxTimingMs) else {return nil}
    let ms=Int(value.rounded())
    if p["duration_ms"] != nil,let other=p["duration"],durationMs(["duration":other]) != ms {return nil}
    return ms
}

private struct ToolClock {
    private struct Call {
        let start:Int, custom:Bool
        var end:Int?
    }
    private var calls=[String:Call]()
    private var pendingMCP=Set<String>()
    private var intervals=[Range<Int>]()
    private var incomplete=false

    mutating func observe(_ p:ImportObject,at date:Date?,kind:String) {
        guard !incomplete,let date else {incomplete=true;return}
        let at=milliseconds(date)
        if kind=="mcp_tool_call_end" {
            guard intervals.count<1024,let duration=durationMs(p) else {incomplete=true;return}
            intervals.append((at-duration)..<at)
            if let raw=token(p["call_id"]) {pendingMCP.remove(Ledger.key(raw))}
            return
        }
        guard let raw=token(p["call_id"]) else {incomplete=true;return}
        let id=Ledger.key(raw)
        let custom=kind.hasPrefix("custom_")
        switch kind {
        case "mcp_tool_call_begin":
            guard pendingMCP.count<1024 else {incomplete=true;return}
            pendingMCP.insert(id)
        case "function_call","custom_tool_call":
            if let old=calls[id] {
                if old.start != at || old.custom != custom {incomplete=true}
                return
            }
            guard calls.count<1024 else {incomplete=true;return}
            calls[id]=Call(start:at,custom:custom)
        case "function_call_output","custom_tool_call_output":
            guard let call=calls[id],at>call.start,at-call.start<=maxTimingMs,call.custom==custom,
                  call.end==nil || call.end==at else {incomplete=true;return}
            calls[id]?.end=at
        case "exec_command_begin","exec_command_end","patch_apply_begin","patch_apply_end":
            // A mirror can confirm a call, but is not its response item.
            if calls[id]==nil {incomplete=true}
        default:incomplete=true
        }
    }

    func wait(start:Int,duration:Int) -> Int? {
        guard !incomplete,pendingMCP.isEmpty else {return nil}
        var spans=intervals
        for call in calls.values {
            guard let end=call.end else {return nil}
            spans.append(call.start..<end)
        }
        var until=start, total=0
        for span in spans.sorted(by:{$0.lowerBound<$1.lowerBound}) {
            let lo=max(until,span.lowerBound),hi=min(start+duration,span.upperBound)
            if lo<hi {total+=hi-lo;until=hi}
        }
        return total==0 && !spans.isEmpty ? nil:total
    }
}

private struct Timing:Equatable {
    struct Point:Equatable {
        let index:Int, elapsed:Int?
    }
    let start:Int
    var last:Int?, end:Int?, duration:Int?, wait:Int?
    var points=[String:Point]()
    var ordered=true
    var needsCompletion=false

    mutating func record(_ id:String,at date:Date) {
        let now=milliseconds(date)
        let delta=last.map {now-$0}
        // Rounded millisecond timestamps one tick apart may represent a
        // submillisecond interval across a rounding boundary.
        if now<start || delta.map({$0<=1 || $0>maxTimingMs})==true {ordered=false}
        last=max(last ?? now,now)
        guard ordered else {return}
        points[id]=Point(index:points.count+1,elapsed:delta)
    }

    mutating func close(_ p:ImportObject,at date:Date,tools:ToolClock) {
        let completed=milliseconds(date)
        // Whole-second boundaries may differ from the precise provider
        // clock. Never accept a duration that omits a measured checkpoint.
        guard completed>=start,let ms=durationMs(p),abs(completed-start-ms)<=1000,
              let last,last<=min(completed,start+ms) else {return}
        end=completed
        duration=ms
        wait=tools.wait(start:start,duration:ms)
    }
}

private struct Claim: Equatable {
    let date:Date, total:Int, auxiliary:Bool, confirmed:Bool
}

// Excluding only the timestamp of a measurement could expose an earlier
// prompt or failed attempt from an excluded interval. Preserve outer bounds
// for local filtering, with no claim of coverage when a timestamp is missing.
private struct Bounds {
    var earliest:Date?, latest:Date?
    var missing=false
    mutating func include(_ date:Date?) {
        guard let date else {missing=true;return}
        earliest=min(earliest ?? date,date)
        latest=max(latest ?? date,date)
    }
    mutating func include(_ line:ImportObject) {
        include(token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)})
    }
    mutating func include(_ other:Bounds) {
        include(other.earliest)
        include(other.latest)
        if other.missing {missing=true}
    }
}

private struct Group {
    var proof:String?
    var previous:String?
    var first:Date? {rows.values.lazy.map(\.date).min()}
    var task:TaskCode?
    var session:String?
    var rows=[String:Claim]()
    var counts=Counts()
    var bounds=Bounds()
    var requiresEnd=false
    var sequence:String?
    var timing:Timing?
}

// Claude appends ai-title records independently of turns. A worker can
// share its parent's sessionId, so any sidechain marker disqualifies the
// file. Only the ledger alias and a cleaned title survive a checkpoint.
private struct ClaudeTitle {
    private var owner:String?
    private var name:String?
    private var hasUpdate=false
    private var measured=false
    private var disputed=false

    private mutating func accept(_ session:String)->Bool {
        guard !disputed else {return false}
        guard owner==nil || owner==session else {reject();return false}
        owner=session
        return true
    }
    private mutating func reject() {
        disputed=true
        name=nil
    }
    mutating func observe(_ line:ImportObject) {
        guard !disputed else {return}
        if line["isSidechain"] != nil && flag(line["isSidechain"]) != false {reject();return}
        guard line.field("type")=="ai-title",line["aiTitle"] != nil,let id=token(line["sessionId"]),id != "—",
              accept(PreviewSessionTitle.alias(id,provider:.claude)) else {return}
        // An empty or unsafe replacement must not resurrect an older title.
        hasUpdate=true
        name=PreviewSessionTitle.clean(line["aiTitle"] as? String)
    }
    mutating func witness(_ session:String) {
        if accept(session) {measured=true}
    }
    // No record has no effect on another copy. A verified update with
    // no usable name suppresses stale names in all copies of the session.
    var value:(String,String?)? {
        guard measured,!disputed,hasUpdate,let owner else {return nil}
        return (owner,name)
    }
}

// A file's state is a value during parsing. The immutable checkpoint is
// published with the native cursor only after the descriptor and (where
// applicable) the compressed frame have passed all integrity checks.
final class TurnCheckpoint {
    let state:TurnCursor
    let version=UUID()
    fileprivate let visible:Group?
    init(_ state:TurnCursor) {self.state=state;visible=state.visible}
}

struct TurnCursor {
    fileprivate var groups=[String:[Group]]()
    private var current:Group?
    private var started:Date?
    private var operations=Operations()
    private var tools=ToolClock()
    private var claudeSession:String?
    fileprivate private(set) var claudeTitle:ClaudeTitle?
    private var claudeRow=false, prefix=false, closing=false
    private var pending=Set<String>()
    private var validRange=false
    private var suppressed=false
    fileprivate private(set) var count=0

    private mutating func start(_ id:String?=nil, at:Date?=nil) {
        finish()
        current=Group(proof:id)
        started=at
        suppressed=false
    }

    mutating func gap() {
        current=nil
        started=nil
        operations=Operations()
        tools=ToolClock()
        pending.removeAll()
        suppressed=true
    }

    mutating func endLine(skipped:Bool) {
        if skipped {gap()}
        else if closing {finish()}
        closing=false
    }

    fileprivate var visible:Group? {
        guard var group=current,let session=group.session,pending.isEmpty,!group.requiresEnd,!group.rows.isEmpty,!operations.overflow else {return nil}
        if let prior=groups[session]?.last,prior.first==group.first {
            group.previous=prior.rows.keys.min()
        }
        group.counts=operations.counts
        if group.timing?.needsCompletion==true {group.timing=nil}
        if group.rows.values.allSatisfy({$0.confirmed || $0.auxiliary}) {
            group.sequence=operations.sequence
        }
        return group
    }

    private mutating func finish() {
        if let group=visible,let session=group.session {
            groups[session,default:[]].append(group)
        }
        current=nil
        started=nil
        operations=Operations()
        tools=ToolClock()
        pending.removeAll()
    }

    mutating func codex(_ line:ImportObject,_ p:ImportObject, owned:Bool, baseline:Bool, mainThread:Bool) {
        guard owned else {gap();return}
        let event=line.field("type")=="event_msg", item=line.field("type")=="response_item"
        let kind=p.field("type")
        let proof=token(p["turn_id"]).map {Ledger.key($0)}
        if mainThread {
            for key in ["turn_id","root_turn_id"] {
                if let raw=p[key],!(raw is NSNull) {
                    guard let id=token(raw),id.utf8.count<=256 else {gap();return}
                }
            }
            if let root=token(p["root_turn_id"]), Ledger.key(root) != (proof ?? current?.proof) {gap();return}
        }
        let inferred=line["timestamp_source"] as? String=="archive_page" || p["timestamp_source"] as? String=="archive_page" ||
            flag(line["archiveTime"])==true || flag(p["archiveTime"])==true
        validRange=false
        if item,let proof,let currentID=current?.proof,proof != currentID {return}
        if event, kind=="task_started" {
            let date=token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)}
            start(proof,at:proof==nil ? nil:date)
            if mainThread,!inferred,let started {current?.timing=Timing(start:milliseconds(started))}
            current?.bounds.include(date)
            return
        }
        if inferred {current?.timing=nil}
        if event,kind=="task_complete" || kind=="turn_aborted" {
            if let expected=current?.proof,let proof,expected != proof {gap();return}
            current?.bounds.include(line)
            if let started,let proof,current?.proof==proof,let stamp=line.field("timestamp"),
               let end=try? ImportBatch.timestamp(stamp),end>=started,
               current?.rows.values.allSatisfy({$0.date>=started && $0.date<=end})==true {
                current?.requiresEnd=false
                if kind=="task_complete" {
                    current?.timing?.needsCompletion=false
                    current?.timing?.close(p,at:end,tools:tools)
                } else {current?.timing=nil}
            } else {
                current?.timing=nil
            }
            finish()
            return
        }
        if let proof,event || line.field("type")=="turn_context" || line.field("type")=="token_usage_record" {
            if let prior=current?.proof, prior != proof {start(proof)}
            else if current==nil,!suppressed {start(proof)}
            else {current?.proof=proof}
            current?.bounds.include(line)
        }
        var task:TaskCode?
        if event,kind=="user_message" {task=TaskCode.classify(p["message"],block:"input_text")}
        if item,kind=="message",p.field("role")=="user" {task=TaskCode.classify(p["content"],block:"input_text")}
        if let task {
            if current==nil || (started==nil && current?.rows.isEmpty==false && proof==nil) {start()}
            if current?.task==nil {current?.task=task}
            current?.bounds.include(line)
        }
        guard current != nil else {return}
        if current?.timing != nil,let kind,
           (item && (kind.hasSuffix("_call") || kind.hasSuffix("_call_output"))) ||
            (event && ["mcp_tool_call_begin","mcp_tool_call_end","exec_command_begin","exec_command_end",
                       "patch_apply_begin","patch_apply_end"].contains(kind)) {
            let date=token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)}
            tools.observe(p,at:date,kind:kind)
            if event {current?.bounds.include(date)}
        }
        if item,kind=="function_call" || kind=="custom_tool_call" {
            current?.bounds.include(line)
            operations.begin(p["call_id"],p["name"],p["arguments"],line)
        }
        if (item && (kind=="function_call_output" || kind=="custom_tool_call_output")) ||
            (event && (kind=="exec_command_end" || kind=="patch_apply_end")) {
            current?.bounds.include(line)
            operations.end(p["call_id"],p,line)
        }
        if event,kind=="error" {
            current?.bounds.include(line)
            operations.event(line,failure:true)
        }
        if event,kind=="retry" || kind=="stream_error" && flag(p["will_retry"])==true {
            current?.bounds.include(line)
            operations.event(line,attempt:p["attempt"])
        }
        if event,kind=="token_count",let info=p.object("info") {
            // requiresEnd is set only after linking a cumulative measurement
            // in this very turn. Never borrow a baseline from another task.
            validRange=baseline && started != nil && current?.proof != nil &&
                (info.object("last_token_usage") != nil || current?.requiresEnd==true)
        }
    }

    mutating func claude(_ line:ImportObject,prompt:PromptTurn?,previous:String?,captureTitle:Bool=false) {
        if captureTitle {
            if claudeTitle==nil {claudeTitle=ClaudeTitle()}
            claudeTitle?.observe(line)
        } else {claudeTitle=nil}
        claudeRow=false
        guard line["isSidechain"] as? Bool != true else {return}
        guard let session=token(line["sessionId"]) else {
            if line.field("type")=="assistant" || line.field("type")=="user" {gap()}
            return
        }
        let owner=Ledger.key(session)
        if claudeSession != owner {finish();claudeSession=owner}
        let type=line.field("type"),message=line.object("message"),content=message?["content"]
        let blocks=content as? [Any] ?? []
        guard line["isMeta"] as? Bool != true,line["isCompactSummary"] as? Bool != true else {return}
        if type=="attachment",let prompt,previous != prompt.key,
           let queued=line.object("attachment"),queued.field("type")=="queued_command" {
            start(prompt.key,at:prompt.start)
            current?.task=TaskCode.classify(queued["prompt"],block:"text")
            current?.bounds.include(prompt.start)
            return
        }
        if type=="user",message?.field("role")=="user",
           (line.object("origin")?.field("kind") ?? "human")=="human",
           !blocks.contains(where:{($0 as? ImportObject)?.field("type")=="tool_result"}),
           let task=TaskCode.classify(content,block:"text") {
            // When UUIDs are present, defer to the scanner's validated
            // prompt/attachment/stream ancestry. Never bridge a broken link.
            if line["uuid"] != nil && prompt==nil {gap();return}
            start(prompt?.key,at:prompt?.start ?? token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)})
            current?.task=task
            current?.bounds.include(started)
            return
        }
        guard current != nil else {return}
        if type=="system",line.field("subtype")=="api_retry" ||
            (line.field("subtype")=="api_error" && (integer(line["retryAttempt"]) ?? 0)>0) {
            current?.bounds.include(line)
            operations.event(line,attempt:line["retryAttempt"] ?? line["attempt"])
        }
        guard type=="user" || type=="assistant",message?.field("role")==type else {return}
        let result=blocks.contains(where:{($0 as? ImportObject)?.field("type")=="tool_result"})
        guard type=="assistant" || result else {return}
        if let proof=current?.proof {
            guard proof==prompt?.key else {gap();return}
        } else if line.field("parentUuid") != nil {gap();return}
        let date=token(line["timestamp"]).flatMap {try? ImportBatch.timestamp($0)}
        if let started,let date,date<started {gap();return}
        current?.bounds.include(date)
        if type=="assistant" {
            claudeRow=true
            let stop=message?.field("stop_reason")
            prefix=stop==nil
            closing=stop=="end_turn"
        }
        for case let block as ImportObject in blocks {
            if type=="assistant",block.field("type")=="tool_use" {
                operations.begin(block["id"],block["name"],block["input"],line)
            }
            if type=="user",block.field("type")=="tool_result" {operations.end(block["tool_use_id"],block,line)}
        }
    }

    mutating func link(_ row:Usage,provider:Provider,key:[String]) {
        // A measured main reply can verify a title even without a complete
        // prompt chain. Advisor iterations alone cannot.
        let forTurn=current != nil && (provider != .claude || claudeRow)
        let forTitle=provider == .claude && claudeTitle != nil && key.count==1 && row.total>0
        guard forTurn || forTitle else {return}
        guard row.session != "—" else {if forTurn {gap()};return}
        let session=Ledger.alias(Ledger.key(provider.rawValue,"—",row.session),"S")
        if forTitle {claudeTitle?.witness(session)}
        guard forTurn else {return}
        if row.cumulative != nil {
            guard validRange else {gap();return}
            current?.requiresEnd=true
        }
        if let prior=current?.session,prior != session {gap();return}
        current?.session=session
        current?.bounds.include(row.date)
        let id=Ledger.key(provider.rawValue,"—",row.id)
        let auxiliary=provider == .claude && key.count==3 && key.first=="advisor"
        let confirmed=provider == .codex ? key.first=="response" && row.cumulative==nil :
            key.count==1 && (row.output ?? 0)>0
        let claim=Claim(date:row.date,total:row.total,auxiliary:auxiliary,confirmed:confirmed)
        if let prior=current?.rows[id] {
            if prior.total==row.total {
                if prior.date != row.date {current?.timing?.ordered=false}
                return
            }
            guard row.claudeCompletion && prior.date==row.date else {gap();return}
        } else {
            guard count<50_000 else {gap();return}
            count+=1
            if provider == .codex {
                if !confirmed {current?.timing?.needsCompletion=true}
                current?.timing?.record(id,at:row.date)
            }
        }
        if provider == .claude,!claim.auxiliary {
            if prefix,row.output==0 {pending.insert(id)}
            if row.claudeCompletion {pending.remove(id)}
        }
        current?.rows[id]=claim
    }
}

// Resolve only sessions with a changed file. Duplicate files are observations
// of the same events. Disputed labels, counts or membership invalidate the
// attribution, never the underlying token count. Take the union of the times
// of otherwise consistent copies to prevent bypassing a local exclusion.
final class TurnIndex {
    let allowed:() -> Bool
    var capturesTitles=false {
        didSet {if !capturesTitles {sessionTitles.removeAll()}}
    }
    private(set) var sessionTitles=[String:String]()
    private struct Value:Equatable {
        let claim:Claim
        let evidence:TurnEvidence
    }
    private var bySession=[String:[String:Value]]()
    private var versions=[String:Set<UUID>]()
    var changed=Set<String>()
    init(allowed:@escaping () -> Bool) {self.allowed=allowed}

    func evidence(_ row:Entry)->TurnEvidence? {
        guard allowed(),row.scope=="—",let value=bySession[row.session]?[row.id],
              value.claim.total==row.total,value.claim.date==row.date else {return nil}
        return value.evidence
    }

    func update(_ files:[TurnCheckpoint]) {
        var parts=[String:[[Group]]](), stamps=[String:Set<UUID>]()
        var titles=[String:String](),conflicts=Set<String>()
        for file in files {
            if capturesTitles,let (owner,name)=file.state.claudeTitle?.value {
                if let name,titles[owner]==nil || titles[owner]==name {titles[owner]=name}
                else {conflicts.insert(owner)}
            }
            guard file.state.count>0 else {continue}
            for (session,groups) in file.state.groups {
                parts[session,default:[]].append(groups)
                stamps[session,default:[]].insert(file.version)
            }
            if let group=file.visible, let session=group.session {
                parts[session,default:[]].append([group])
                stamps[session,default:[]].insert(file.version)
            }
        }
        // Rebuild from the currently verified files so deletion or a
        // conflicting copy cannot leave behind a stale title.
        for owner in conflicts {titles[owner]=nil}
        sessionTitles=capturesTitles && allowed() ? titles:[:]
        for session in Set(versions.keys).union(stamps.keys) where stamps[session] != versions[session] {
            let old=bySession[session] ?? [:]
            let fresh=resolve(parts[session] ?? [])
            for (id,value) in old where fresh[id] != value {changed.insert(id)}
            for id in fresh.keys where old[id]==nil {changed.insert(id)}
            bySession[session]=fresh.isEmpty ? nil:fresh
        }
        versions=stamps
    }

    private func resolve(_ parts:[[Group]]) -> [String:Value] {
        var groups=[String:Group](), owners=[String:String](), proofs=[String:String]()
        var links=[String:Set<String>]()
        var disputed=Set<String>()
        for part in parts {
            for group in part {
                guard let key=group.rows.keys.min() else {continue}
                if let previous=group.previous,previous != key {
                    links[previous,default:[]].insert(key)
                }
                if let proof=group.proof,let owner=proofs.updateValue(key,forKey:proof),owner != key {
                    disputed.insert(owner)
                    disputed.insert(key)
                }
                for id in group.rows.keys {
                    if let owner=owners.updateValue(key,forKey:id),owner != key {
                        disputed.insert(owner)
                        disputed.insert(key)
                    }
                }
                guard var prior=groups[key] else {groups[key]=group;continue}
                guard prior.rows.keys==group.rows.keys,prior.counts==group.counts,
                      prior.proof==nil || group.proof==nil || prior.proof==group.proof,
                      prior.task==nil || group.task==nil || prior.task==group.task else {
                    disputed.insert(key)
                    continue
                }
                prior.proof=prior.proof ?? group.proof
                prior.task=prior.task ?? group.task
                prior.bounds.include(group.bounds)
                if prior.sequence != group.sequence {prior.sequence=nil}
                if prior.timing != group.timing {prior.timing=nil}
                for (id,row) in group.rows {
                    guard let first=prior.rows[id],first.total==row.total,first.auxiliary==row.auxiliary else {
                        disputed.insert(key);continue
                    }
                    if row.date<first.date {prior.rows[id]=row}
                }
                groups[key]=prior
            }
        }
        // Same-second fragments may overlap without any complete copy.
        // Follow observed edges (ABC + CD -> ABCD). Do not infer the order
        // of a cycle or any groups that depend on it. Usage is unaffected.
        var incoming=[String:Int](), position=[String:Int]()
        for (key,next) in links {
            guard let date=groups[key]?.first else {continue}
            for id in next where groups[id]?.first==date {incoming[id,default:0]+=1}
        }
        var ready=links.keys.filter {incoming[$0]==nil}
        while let key=ready.popLast() {
            guard let next=links[key],let date=groups[key]?.first else {continue}
            for id in next where groups[id]?.first==date {
                position[id]=max(position[id] ?? 0,(position[key] ?? 0)+1)
                incoming[id,default:0]-=1
                if incoming[id]==0 {ready.append(id)}
            }
        }
        var result=[String:Value]()
        let ordered=groups.compactMap { key,group -> (Date,Int,String)? in
            guard !disputed.contains(key),(incoming[key] ?? 0)==0,let date=group.first else {return nil}
            return (date,position[key] ?? 0,key)
        }.sorted(by:<)
        var number=0
        for (_,_,key) in ordered {
            guard let group=groups[key],let owner=group.rows.filter({!$0.value.auxiliary}).keys.min() else {continue}
            number+=1
            for (id,row) in group.rows {
                let c=id==owner ? group.counts:Counts()
                let point=group.timing?.ordered==true ? group.timing?.points[id]:nil
                let evidence=TurnEvidence(turn:number,turnSize:group.rows.count,task:(group.task ?? .other).rawValue,
                    retries:c.retries,failures:c.failures,reads:c.reads,repeatedReads:c.repeatedReads,auxiliary:row.auxiliary,
                    earliest:group.bounds.missing ? nil:group.bounds.earliest,latest:group.bounds.missing ? nil:group.bounds.latest,
                    toolSequence:id==owner ? group.sequence:nil,
                    checkpointIndex:point?.index,checkpointMs:point?.elapsed,
                    turnMs:group.timing?.duration,toolWaitMs:group.timing?.wait)
                result[id]=Value(claim:row,evidence:evidence)
            }
        }
        return result
    }
}
