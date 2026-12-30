import Foundation
import UsageCore
import CZstd

// Exercise the real scanner and ledger with isolated JSONL fixtures. No account,
// app preferences, connected data, shell commands or tool paths are accessed.
@main enum TurnCapture168 {
    private static let secret="PRIVATE-"+UUID().uuidString
    private static let stamp="2025-11-21T12:00:00Z"
    private static let header=#"{"type":"session_meta","payload":{"id":"\#(secret)"}}"#
    private static func line(_ type:String,_ contents:String, at:String=stamp)->String {
        #"{"timestamp":"\#(at)","type":"\#(type)","payload":{\#(contents)}}"#
    }
    private static func event(_ type:String,_ fields:String="")->String {
        line("event_msg",#""type":"\#(type)"\#(fields.isEmpty ? "" : ","+fields)"#)
    }
    private static func user(_ text:String)->String {
        event("user_message",#""message":"\#(text) \#(secret)""#)
    }
    private static func response(_ id:String,_ tokens:Int=11)->String {
        line("token_usage_record",#""thread_id":"\#(secret)","response_id":"\#(secret+id)","model":"gpt-5","usage":{"input_tokens":\#(tokens-1),"output_tokens":1}"#)
    }
    private static func read(_ id:String)->String {
        line("response_item",#""type":"function_call","call_id":"\#(secret+id)","name":"exec_command","arguments":"{\"cmd\":\"cat /private/\#(secret)\"}""#)
    }
    private static func result(_ id:String,_ code:Int,at:String=stamp)->String {
        line("response_item",#""type":"function_call_output","call_id":"\#(secret+id)","output":"Chunk ID: \#(secret)\nWall time: 1 second\nProcess exited with code \#(code)\nOutput:\nerror \#(secret)""#,at:at)
    }

    private final class Fixture {
        let provider:Provider, root:URL, file:URL
        let catalog=DisplayNames(),scanner=FolderScanner()
        var book=Ledger()
        var evidence:[TurnEvidence] {book.previewRows.sorted {$0.id<$1.id}.compactMap {catalog.turnEvidence($0)}}
        init(_ home:URL,_ tool:Provider,_ lines:[String]) throws {
            provider=tool
            root=home.appendingPathComponent(tool == .codex ? ".codex/sessions":".claude/projects")
            file=root.appendingPathComponent(tool == .codex ? "rollout-test.jsonl":"P/claude.jsonl")
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try write(lines,to:file)
        }
        func write(_ lines:[String],to url:URL) throws {
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:url)
        }
        func append(_ lines:[String]) throws {
            let handle=try FileHandle(forWritingTo:file)
            defer {try? handle.close()}
            try handle.seekToEnd()
            try handle.write(contentsOf:Data((lines.joined(separator:"\n")+"\n").utf8))
        }
        @discardableResult func scan(force:Bool=false,expectChange:Bool?=nil,
                                     policy:CollectionPolicy=CollectionPolicy())throws->FolderScan {
            let value=try catalog.collecting {
                try scanner.scan(root,provider:provider,force:force,policy:policy,includeCompressed:provider == .codex)
            }
            if let expectChange {precondition(catalog.callsChanged(in:book)==expectChange)}
            catalog.finishCalls()
            if let report=value.report {try book.merge(report,from:provider,origin:.folder)}
            let data=try book.saved()
            for forbidden in [secret,"/private/","turnSize","repeatedReads","toolSequence","shell:success",
                              "checkpointIndex","checkpointMs","turnMs","toolWaitMs","subagent","thread_spawn"] {
                precondition(data.range(of:Data(forbidden.utf8))==nil)
            }
            let restored=try Ledger.restore(data)
            let names=DisplayNames()
            names.setTurnCapture(true)
            precondition(restored.previewRows.allSatisfy {names.turnEvidence($0)==nil})
            return value
        }
    }

    private static func codex(_ home:URL)throws {
        let turn=#""turn_id":"\#(secret)""#
        let first=[header,event("task_started",turn),user("# AGENTS.md instructions fix"),
                   user("审阅"),line("response_item",#""type":"message","role":"user","content":[{"type":"input_text","text":"审阅"}]"#),
                   read("a"),result("a",1),response("1")]
        let f=try Fixture(home,.codex,first)
        try f.scan()
        precondition(f.book.count==1 && f.evidence.isEmpty)
        var enabled=true
        f.catalog.setTurnCapture(true) {enabled}
        try f.scan(force:true,expectChange:true)
        precondition(f.evidence.first?.task=="review" && f.evidence.first?.failures==1)
        let idle=try f.scan(expectChange:false)
        precondition(idle.bytesRead==0)
        let next=[result("a",1),read("b"),result("b",0),read("c"),result("c",1,at:"2025-11-21T11:59:59Z")]
        try f.append(next)
        try f.scan(expectChange:true)
        let a=f.evidence[0]
        precondition(a.turn==1 && a.turnSize==1 && a.retries==1 && a.failures==1 && a.reads==3 && a.repeatedReads==2)
        precondition(a.toolSequence=="shell:failure,shell:success,shell:unknown")
        precondition(a.latest==ISO8601DateFormatter().date(from:stamp) && a.earliest==a.latest?.addingTimeInterval(-1))
        // A contradictory mirror invalidates the retry and the first failure.
        let retry=event("stream_error",#""attempt":3,"will_retry":true"#)
        let last=[result("a",0),retry,retry,response("2"),event("task_complete",turn)]
        try f.append(last)
        try f.scan(expectChange:true)
        let notes=f.evidence
        precondition(notes.count==2 && notes.allSatisfy {$0.turnSize==2 && $0.turn==1 && $0.failures==0})
        precondition(notes.filter {$0.retries==1 && $0.reads==3 && $0.repeatedReads==2}.count==1)
        precondition(notes.compactMap(\.toolSequence)==["shell:unknown,shell:success,shell:unknown"])
        enabled=false
        precondition(f.evidence.isEmpty)
        enabled=true
        let copy=f.root.appendingPathComponent("rollout-copy.jsonl")
        try f.write(first+next+last,to:copy)
        try f.scan()
        precondition(f.book.count==2 && f.evidence==notes)
        let otherStart="2025-11-21T11:55:00Z",otherEnd="2025-11-21T12:05:00Z"
        var wider=first+next+last
        wider[3]=wider[3].replacingOccurrences(of:stamp,with:otherStart)
        wider[wider.count-1]=wider.last!.replacingOccurrences(of:stamp,with:otherEnd)
        try f.write(wider,to:copy)
        try f.scan(force:true,expectChange:true)
        let parsed=ISO8601DateFormatter()
        precondition(f.evidence.count==2 && f.evidence.allSatisfy {
            $0.earliest==parsed.date(from:otherStart) && $0.latest==parsed.date(from:otherEnd)
        })
        wider[3]=wider[3].replacingOccurrences(of:#""timestamp":"\#(otherStart)","#,with:"")
        try f.write(wider,to:copy)
        try f.scan(force:true,expectChange:true)
        precondition(f.evidence.count==2 && f.evidence.allSatisfy {$0.earliest==nil && $0.latest==nil})
        try f.write((first+next+last).filter {$0 != retry},to:copy)
        try f.scan(force:true,expectChange:true)
        precondition(f.book.count==2 && f.evidence.isEmpty)
        try f.write(first.map {$0.replacingOccurrences(of:"审阅",with:"调研")}+next+last,to:copy)
        try f.scan(force:true)
        precondition(f.book.count==2 && f.evidence.isEmpty)
        try FileManager.default.removeItem(at:copy)
        try f.append([user("Fix"),response("3"),"{",response("4"),user("测试"),response("5")])
        let final=try f.scan(force:true)
        precondition(final.issues.contains(.invalid) && f.book.count==5 && f.evidence.count==3)
        precondition(f.evidence.contains {$0.turn != 1 && $0.task=="test" && $0.reads==0})
        f.catalog.setTurnCapture(false)
        precondition(f.evidence.isEmpty)
        print("PASS Codex consent, append, idle, retry, contradictory mirror, replay, disputed classification, corrupt gap")
    }

    // Timestamps can be rounded to seconds. Neither a hashed row ID nor the
    // scanner's dictionary iteration order tells us which prompt came first.
    private static func tiedTurns(_ home:URL)throws {
        let lines=(1...24).flatMap { i in [user("开发"),response("tied-\(i)",i+10)] }
        let f=try Fixture(home,.codex,[header]+lines.prefix(24))
        f.catalog.setTurnCapture(true)
        try f.scan()
        func check(_ size:Int) {
            let rows=f.book.previewRows.sorted {$0.total<$1.total}
            precondition(rows.count==size)
            for (offset,row) in rows.enumerated() {
                precondition(f.catalog.turnEvidence(row)?.turn==offset+1,"source order at equal timestamps")
            }
        }
        check(12)
        try f.append(Array(lines.dropFirst(24)))
        try f.scan()
        check(24)
        let copy=f.root.appendingPathComponent("rollout-copy.jsonl")
        try f.write([header]+lines.suffix(16),to:copy)
        try f.scan(force:true)
        check(24)
        // Neither log covers the complete session. Only the overlap tells
        // us where the second fragment belongs, regardless of filename.
        let beginning=[header]+lines.prefix(36), end=[header]+lines.suffix(16)
        for reverse in [false,true] {
            try f.write(reverse ? end:beginning,to:f.file)
            try f.write(reverse ? beginning:end,to:copy)
            try f.scan(force:true)
            check(24)
        }
        try f.write([header]+lines.prefix(8),to:f.file)
        try f.write([header]+lines[6..<8]+lines[4..<6],to:copy)
        try f.scan(force:true)
        precondition(f.book.count==24 && f.evidence.count==2)
        precondition(f.evidence.map(\.turn).sorted()==[1,2])
        print("PASS same-second source order through append, active turn, overlapping fragments and conflicting order")
    }

    private static func title(_ home:URL)throws {
        let metadata=line("session_meta",#""id":"\#(secret)","thread_source":"thread_title""#)
        let f=try Fixture(home,.codex,[metadata,event("task_started",#""turn_id":"t""#),
                                       user("修复"),response("1"),event("task_complete",#""turn_id":"t""#)])
        f.catalog.setTurnCapture(true)
        try f.scan()
        precondition(f.book.count==1 && f.evidence.isEmpty)
        print("PASS automatic title usage preserved without human task attribution")
    }

    private static func tools(_ home:URL)throws {
        func begin(_ name:String,_ id:Int,_ at:String=stamp)->String {
            line("response_item",#""type":"custom_tool_call","name":"\#(name)","call_id":"\#(id)""#,at:at)
        }
        func done(_ id:Int,_ success:Bool)->String {
            line("response_item",#""type":"custom_tool_call_output","call_id":"\#(id)","success":\#(success)"#)
        }
        let calls=[begin("apply_patch",1),begin("WebSearch",2),begin("Agent",3),begin("Grep",4),
                   begin("view_image",5),begin(secret,6),done(4,true),done(3,false),
                   event("patch_apply_end",#""call_id":"1","success":true"#)]
        let base=[header,user("测试")]+calls+[response("a")]
        let f=try Fixture(home,.codex,base)
        f.catalog.setTurnCapture(true)
        try f.scan()
        precondition(f.evidence[0].toolSequence=="write:success,web:unknown,agent:failure,search:success,read:unknown,other:unknown")
        let copy=f.root.appendingPathComponent("rollout-other.jsonl")
        var changed=base
        changed.swapAt(2,3)
        try f.write(changed,to:copy)
        try f.scan(expectChange:true)
        precondition(f.evidence.count==1 && f.evidence[0].toolSequence==nil && f.evidence[0].failures==1)
        try f.append([user("调研"),begin("Write",7),begin("Glob",8,"2025-11-21T11:59:59Z"),response("b")])
        try f.append([user("测试")]+(1...128).map {begin("Read",$0)}+[response("c")])
        try f.append([user("修复")]+(1...129).map {begin("Edit",$0)}+[response("d")])
        try f.scan()
        precondition(f.evidence.count==4)
        let sequences=f.evidence.compactMap(\.toolSequence)
        precondition(sequences==[Array(repeating:"read:unknown",count:128).joined(separator:",")])
        print("PASS tool order, vocabulary, outcome, conflicting copies, backwards clock, 128-step bound")
    }

    private static func timing(_ home:URL)throws {
        func timed(_ value:String,_ ms:Int)->String {
            value.replacingOccurrences(of:stamp,with:"2025-11-21T12:00:"+String(format:"%02d.%03dZ",ms/1000,ms%1000))
        }
        let turn=#""turn_id":"clock""#
        let start=event("task_started",turn),done=timed(event("task_complete",turn + #","duration":"1.25s""#),1600)
        let first=timed(response("first"),125),second=timed(response("second"),950)
        let prefix=[header,start,first,timed(read("a"),250),timed(read("b"),400)]
        let suffix=[timed(result("a",0),600),timed(result("b",0),750),second,
                    timed(event("mcp_tool_call_end",#""duration":{"secs":0,"nanos":500000000}"#),1500),done]
        let f=try Fixture(home,.codex,prefix)
        var enabled=true
        f.catalog.setTurnCapture(true) {enabled}
        try f.scan()
        precondition(f.evidence.first?.checkpointIndex==1 && f.evidence.first?.turnMs==nil)
        try f.append(suffix)
        try f.scan(expectChange:true)
        let complete=f.evidence
        precondition(complete.count==2 && complete.compactMap(\.checkpointIndex).sorted()==[1,2])
        precondition(complete.compactMap(\.checkpointMs)==[825])
        precondition(complete.allSatisfy {$0.turnMs==1250 && $0.toolWaitMs==750})
        enabled=false
        precondition(f.evidence.isEmpty)
        enabled=true
        try f.scan(force:true,expectChange:false)
        precondition(f.evidence==complete)
        let copy=f.root.appendingPathComponent("rollout-copy.jsonl")
        try f.write(prefix+suffix,to:copy)
        try f.scan()
        precondition(f.evidence==complete)
        try f.write(prefix+suffix.dropLast()+[timed(event("task_complete",turn + #","duration_ms":1700"#),1700)],to:copy)
        try f.scan(force:true,expectChange:true)
        precondition(f.evidence.count==2 && f.evidence.allSatisfy {$0.turnMs==nil && $0.toolWaitMs==nil})
        try FileManager.default.removeItem(at:copy)
        func replace(_ rows:[String]) throws ->[TurnEvidence] {
            try f.write([header,start]+rows,to:f.file)
            try f.scan(force:true)
            precondition(f.book.count==2 && f.evidence.count==2)
            return f.evidence
        }
        let empty=try replace([first,first,second,done])
        precondition(empty.compactMap(\.checkpointMs)==[825] && empty.allSatisfy {$0.toolWaitMs==0})
        // A persisted response keeps its first timestamp. Exercise a different
        // clock in its own ledger, not as an edit to a previously read row.
        let nearby=try Fixture(home.appendingPathComponent("precision"),.codex,
                               [header,start,first,timed(response("second"),126),done])
        nearby.catalog.setTurnCapture(true)
        try nearby.scan()
        let adjacent=nearby.evidence
        precondition(nearby.book.count==2 && adjacent.count==2)
        precondition(adjacent.allSatisfy {$0.checkpointIndex==nil && $0.turnMs==1250})
        for bad in [#""turn_id":9"#,#""root_turn_id":{}"#,turn + #","root_turn_id":"foreign""#] {
            let invalid=second.replacingOccurrences(of:#""thread_id":"#,with:bad + #","thread_id":"#)
            try f.write([header,start,first,invalid,done],to:f.file)
            try f.scan(force:true)
            precondition(f.book.count==2 && f.evidence.isEmpty)
        }
        for incomplete in [read("lost"),result("orphan",0),event("exec_command_end",#""call_id":"gone""#),
                           line("response_item",#""type":"web_search_call""#),
                           event("mcp_tool_call_begin",#""call_id":"unreturned""#),
                           event("mcp_tool_call_end",#""duration":"1s""#)] {
            let rows=try replace([first,incomplete,second,done])
            precondition(rows.allSatisfy {$0.turnMs==1250 && $0.toolWaitMs==nil})
        }
        let backwards=try replace([second,first,done])
        precondition(backwards.allSatisfy {$0.checkpointIndex==nil && $0.checkpointMs==nil && $0.turnMs==1250})
        for invalid in ["0","true","-1","604800001","1e300","900","3000",#"1250,"duration":"1s""#] {
            let rows=try replace([first,second,timed(event("task_complete",turn + #","duration_ms":\#(invalid)"#),1600)])
            precondition(rows.compactMap(\.checkpointMs)==[825] && rows.allSatisfy {$0.turnMs==nil && $0.toolWaitMs==nil})
        }
        let aborted=try replace([first,second,timed(event("turn_aborted",turn),1600)])
        precondition(aborted.allSatisfy {$0.turnMs==nil && $0.checkpointIndex==nil})
        let approximate=first.replacingOccurrences(of:#""thread_id":"#,with:#""timestamp_source":"archive_page","thread_id":"#)
        let coarse=try replace([approximate,second,done])
        precondition(coarse.allSatisfy {$0.turnMs==nil && $0.checkpointIndex==nil})
        let child=line("session_meta",#""id":"\#(secret)","thread_source":"subagent""#)
        try f.write([child,start,first,second,done],to:f.file)
        try f.scan(force:true)
        precondition(f.evidence.count==2 && f.evidence.allSatisfy {$0.turnMs==nil && $0.checkpointIndex==nil})
        // Validate the same evidence through a compressed frame, then pause
        // collection over the second row. History must survive the gap.
        let data=Data(((prefix+suffix).joined(separator:"\n")+"\n").utf8)
        var archive=Data(count:ZSTD_compressBound(data.count))
        let n=data.withUnsafeBytes {src in archive.withUnsafeMutableBytes {dst in
            ZSTD_compress(dst.baseAddress,dst.count,src.baseAddress,src.count,1)
        }}
        precondition(ZSTD_isError(n)==0)
        try archive.prefix(n).write(to:f.file.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at:f.file)
        try f.scan(force:true)
        precondition(f.evidence==complete)
        let reopened=try Ledger.restore(f.book.saved())
        let catalog=DisplayNames()
        catalog.setTurnCapture(true)
        _=try catalog.collecting {try FolderScanner().scan(f.root,provider:.codex,includeCompressed:true)}
        let replayed=reopened.previewRows.sorted {$0.id<$1.id}.compactMap {catalog.turnEvidence($0)}
        precondition(replayed==complete)
        let origin=ISO8601DateFormatter().date(from:stamp)!
        var policy=CollectionPolicy()
        policy.pause(at:origin.addingTimeInterval(0.9))
        try policy.resume(at:origin.addingTimeInterval(1.0))
        try f.scan(policy:policy)
        precondition(f.book.count==2 && f.evidence.isEmpty)
        try f.scan(force:true)
        precondition(f.evidence==complete)
        print("PASS Codex subsecond timing, append, replay, duplicates, clock conflict, clipped union, duration, archive, pause")
    }

    private static func snapshots(_ home:URL)throws {
        let turn=#""turn_id":"\#(secret)""#
        func point(_ total:Int,_ last:Int?)->String {
            var info=#""total_token_usage":{"total_tokens":\#(total)}"#
            if let last {info += #","last_token_usage":{"total_tokens":\#(last)}"#}
            return event("token_count",#""info":{\#(info)}"#)
        }
        let f=try Fixture(home,.codex,[header,event("task_started",turn),user("开发"),read("legacy"),point(11,11)])
        f.catalog.setTurnCapture(true)
        try f.scan()
        precondition(f.book.count==1 && f.evidence.isEmpty)
        let second=point(13,2).replacingOccurrences(of:stamp,with:"2025-11-21T12:00:00.200Z")
        let done=event("task_complete",turn + #","duration_ms":500"#)
            .replacingOccurrences(of:stamp,with:"2025-11-21T12:00:00.500Z")
        try f.append([point(11,11),second,done])
        try f.scan(expectChange:true)
        precondition(f.evidence.count==2 && f.evidence.allSatisfy {$0.task=="feature" && $0.turnSize==2 && $0.toolSequence==nil})
        precondition(f.evidence.compactMap(\.checkpointMs)==[200] && f.evidence.allSatisfy {$0.turnMs==500 && $0.toolWaitMs==nil})
        precondition(f.book.previewRows.allSatisfy {$0.isCumulativeMeasurement && f.catalog.primaryCall($0)==nil})
        try f.append([event("task_started",turn),user("开发"),point(21,nil),event("task_complete",turn),
                      event("task_started",turn),user("修复"),point(31,4),event("task_complete",turn),
                      event("task_started",turn),user("修复"),point(41,10),event("task_complete",#""turn_id":"wrong""#)]
            .map {$0.replacingOccurrences(of:stamp,with:"2025-11-21T12:00:01Z")})
        try f.scan()
        precondition(f.book.count==5 && f.evidence.count==2)
        let delta=point(13,nil).replacingOccurrences(of:stamp,with:"2025-11-21T12:00:00.200Z")
        let base=[header,event("task_started",turn),user("开发"),point(11,11)]
        let fresh=try Fixture(home.appendingPathComponent("delta"),.codex,base+[delta,done])
        fresh.catalog.setTurnCapture(true)
        try fresh.scan()
        precondition(fresh.book.count==2 && fresh.evidence.count==2 && fresh.evidence.compactMap(\.checkpointMs)==[200])
        let conflict=delta.replacingOccurrences(of:#""info":{"#,with:#""info":{"session_id":"foreign","#)
        try fresh.write(base+[conflict,done],to:fresh.file)
        try fresh.scan(force:true)
        precondition(fresh.book.count==2 && fresh.evidence.isEmpty)
        print("PASS explicit last-use or same-turn baseline, matching scope, completed boundary, no call extrapolation")
    }

    private static func claude(_ home:URL)throws {
        func message(_ role:String,_ content:String,_ fields:String="",at:String=stamp)->String {
            #"{"type":"\#(role)","timestamp":"\#(at)","sessionId":"\#(secret)","message":{"role":"\#(role)","content":\#(content)\#(fields)}}"#
        }
        func tool(_ id:Int,offset:Int=0)->String {
            #"[{"type":"tool_use","name":"Read","id":"\#(secret)\#(id)","input":{"file_path":"/private/\#(secret)","offset":\#(offset)}}]"#
        }
        func assistant(_ id:Int,_ output:Int,_ content:String,advisor:Bool=false,at:String=stamp)->String {
            let stop=output==0 ? "null":#""tool_use""#
            let extra=advisor ? #","iterations":[{"type":"advisor_message","model":"claude-opus-4","total_tokens":3}]"#:""
            return message("assistant",content,#","id":"\#(secret)-\#(id)","model":"claude-sonnet-4","stop_reason":\#(stop),"usage":{"input_tokens":5,"cache_read_input_tokens":2,"cache_creation_input_tokens":3,"output_tokens":\#(output)\#(extra)}"#,at:at)
        }
        let start=message("user",#"[{"type":"text","text":"Debug \#(secret)"}]"#)
        let f=try Fixture(home,.claude,[start,assistant(1,0,tool(1))])
        f.catalog.setTurnCapture(true)
        try f.scan()
        precondition(f.book.count==1 && f.evidence.isEmpty)
        let failure=message("user",#"[{"type":"tool_result","tool_use_id":"\#(secret)1","is_error":true,"content":"\#(secret)"}]"#)
        let retry=#"{"type":"system","sessionId":"\#(secret)","timestamp":"\#(stamp)","subtype":"api_error","retryAttempt":1}"#
        try f.append([assistant(1,2,tool(1),at:"2025-11-21T12:00:01Z"),failure,failure,
                      assistant(2,1,tool(2)),assistant(3,1,tool(3,offset:42),advisor:true),
                      message("user",#""写文档""#),retry,retry,assistant(4,3,tool(4))])
        try f.scan()
        let all=f.evidence
        precondition(f.book.count==5 && f.book.previewRows.reduce(0){$0+$1.total}==50)
        precondition(all.count==5 && all.filter(\.auxiliary).count==1)
        let fix=all.filter {$0.task=="fix"}
        precondition(fix.count==4 && fix.allSatisfy {$0.turnSize==4})
        precondition(fix.compactMap(\.toolSequence)==["read:failure,read:unknown,read:unknown"])
        precondition(fix.allSatisfy {!$0.auxiliary || $0.toolSequence==nil})
        precondition(fix.allSatisfy {$0.earliest != nil && $0.latest==$0.earliest?.addingTimeInterval(1)})
        precondition(fix.filter {!$0.auxiliary && $0.reads==3 && $0.repeatedReads==1 && $0.retries==1 && $0.failures==1}.count==1)
        precondition(all.contains {$0.task=="docs" && $0.turn != fix[0].turn && $0.retries==1 && $0.reads==1 && $0.repeatedReads==0})
        try f.scan(force:true)
        precondition(f.evidence==all)
        func tagged(_ text:String,_ id:String,_ parent:String="")->String {
            let link=parent.isEmpty ? "" : #""parentUuid":"\#(parent)","#
            return #"{"uuid":"\#(id)",\#(link)"# + text.dropFirst()
        }
        let closed=assistant(5,1,"[]").replacingOccurrences(of:"tool_use",with:"end_turn")
        try f.append([
            tagged(message("user",#""分析""#),"U"),
            tagged(closed,"A","U"), retry, tagged(assistant(6,2,"[]"),"B","A"),
            tagged(message("user",#""开发""#),"V"),tagged(assistant(7,2,"[]"),"C","U"),
            #"{"type":"attachment","sessionId":"\#(secret)","uuid":"Q","timestamp":"\#(stamp)","attachment":{"type":"queued_command","commandMode":"prompt","prompt":"重构"}}"#,
            tagged(assistant(8,2,"[]"),"D","Q")])
        try f.scan()
        precondition(f.book.count==9 && f.evidence.count==7)
        precondition(f.evidence.contains {$0.task=="research" && $0.turnSize==1 && $0.retries==0})
        precondition(f.evidence.contains {$0.task=="refactor" && $0.turnSize==1})
        precondition(!f.evidence.contains {$0.task=="feature"})
        print("PASS Claude stream across appends, result deduplication, range-sensitive reads, advisor, explicit retries, private history")
    }

    private static func claudeTitles(_ home:URL)throws {
        let first="Initial fixture title",renamed="Revised fixture title"
        func title(_ text:String,owner:String=secret)->String {
            #"{"type":"ai-title","sessionId":"\#(owner)","aiTitle":"\#(text)"}"#
        }
        func reply(_ owner:String,worker:Bool=false)->String {
            #"{"type":"assistant","timestamp":"\#(stamp)","sessionId":"\#(owner)","isSidechain":\#(worker),"message":{"role":"assistant","id":"reply-\#(owner)","stop_reason":"end_turn","usage":{"input_tokens":7,"output_tokens":4,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
        }
        // A measured reply with no prompt cannot prove a turn, but can
        // identify an explicit title from the same file.
        let row=reply(secret)
        let f=try Fixture(home,.claude,[title(first),row])
        f.catalog.setTurnCapture(true)
        try f.scan()
        guard let session=f.book.previewRows.first?.session else {throw LocalError.invalid}
        func check(_ expected:String?,count:Int=1)throws {
            let values=try f.catalog.sessionTitles(.claude,home:home)
            precondition(values==(expected.map{[session:$0]} ?? [:]))
            precondition(session != secret && f.book.count==count && f.book.previewRows.allSatisfy{$0.total==11})
            let saved=try f.book.saved()
            for name in [first,renamed] {precondition(saved.range(of:Data(name.utf8))==nil)}
        }
        try check(nil)
        var allowed=true
        f.catalog.setTurnCapture(true,titles:true) {allowed}
        try f.scan(force:true)
        try check(first)
        precondition(f.evidence.isEmpty)
        let idle=try f.scan()
        precondition(idle.bytesRead==0)
        try check(first)
        try f.append([title("  Revised   fixture title  ")])
        try f.scan()
        try check(renamed)
        allowed=false
        try check(nil)
        allowed=true
        try f.append([title(" ")])
        try f.scan()
        try check(nil)
        try f.append([title(renamed)])
        try f.scan()
        try check(renamed)
        // Claude discovery accepts a UUID filename, not an arbitrary .jsonl.
        let copy=f.file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".jsonl")
        try f.write([title(first)],to:copy)
        let pair=try f.scan()
        precondition(pair.matched==2,"Both Claude files must participate in title resolution")
        try check(renamed) // The other file has no measured reply.
        try f.write([row],to:copy)
        try f.scan(force:true)
        try check(renamed) // No title record carries no opinion.
        try f.write([row,title(renamed)],to:copy)
        try f.scan(force:true)
        try check(renamed)
        try f.append([title("")])
        try f.scan()
        try check(nil) // Explicit removal overrides the other copy's old name.
        try f.append([title(renamed)])
        try f.scan()
        try check(renamed)
        try f.write([row,title(first)],to:copy)
        try f.scan(force:true)
        try check(nil)
        try FileManager.default.removeItem(at:copy)
        try f.scan()
        try check(renamed)
        try f.append([title(first,owner:"other")])
        try f.scan()
        try check(nil)
        let user = #"{"type":"user","sessionId":"\#(secret)","message":{"role":"user","content":"\#(secret)"}}"#
        let summary = #"{"type":"summary","sessionId":"\#(secret)","summary":"\#(secret)"}"#
        let unbound = #"{"type":"ai-title","aiTitle":"\#(first)"}"#
        for lines in [[user,row,summary,unbound],[reply(secret,worker:true),title(first)],[row,title(first,owner:"other")]] {
            try f.write(lines,to:f.file)
            try f.scan(force:true)
            try check(nil)
        }
        try f.write([row,title(first),reply("other")],to:f.file)
        try f.scan(force:true)
        try check(nil,count:2)
        try f.write([row,title(first)],to:f.file)
        try f.scan(force:true)
        try check(first,count:2)
        try FileManager.default.removeItem(at:f.file)
        try f.scan()
        try check(nil,count:2)
        print("PASS Claude opt-in titles, verified ownership, rename, revocation, conflicts, worker rejection and deletion")
    }

    private static func workerTitles(_ home:URL)throws {
        func header(_ outer:String,_ inner:String)->String {
            line("session_meta",#""id":"worker","session_id":"root","parent_thread_id":"root","thread_source":"subagent","agent_nickname":"\#(outer)","source":{"subagent":{"thread_spawn":{"parent_thread_id":"root","agent_nickname":"\#(inner)"}}}"#)
        }
        let call=line("token_usage_record",#""thread_id":"worker","session_id":"root","response_id":"worker-21","model":"gpt-5","usage":{"input_tokens":20,"output_tokens":1}"#)
        let f=try Fixture(home,.codex,[header("Ada","Ada"),call])
        try f.write([line("session_meta",#""id":"root","source":"cli""#),line("token_usage_record",#""thread_id":"root","session_id":"root","response_id":"root-11","model":"gpt-5","usage":{"input_tokens":10,"output_tokens":1}"#)],to:f.root.appendingPathComponent("rollout-parent.jsonl"))
        func check(_ expected:String?)throws {
            let names=try f.catalog.sessionTitles(.codex,home:home)
            guard f.book.count==2,let row=f.book.previewRows.first(where:{$0.total==21}) else {fatalError("rows: \(f.book.count)")}
            precondition(names==(expected.map{[row.session:$0]} ?? [:]),"Worker display name mismatch")
            let saved=try f.book.saved()
            precondition(saved.range(of:Data("Ada".utf8))==nil)
        }
        f.catalog.setTurnCapture(true)
        try f.scan()
        try check(nil)
        var allowed=true
        f.catalog.setTurnCapture(true,titles:true){allowed}
        try f.scan(force:true)
        try check("Ada")
        let index=home.appendingPathComponent(".codex/session_index.jsonl")
        try f.write([#"{"id":"worker","thread_name":"Explicit title"}"#],to:index)
        try check("Explicit title")
        try FileManager.default.removeItem(at:index)
        try check("Ada")
        let copy=f.root.appendingPathComponent("rollout-copy.jsonl")
        try f.write([header("Different","Different"),call],to:copy)
        try f.scan()
        try check(nil)
        try FileManager.default.removeItem(at:copy)
        for meta in [header("Ada","Different"),header("A\u{202e}da","A\u{202e}da")] {
            try f.write([meta,call],to:f.file)
            try f.scan(force:true)
            try check(nil)
        }
        try f.write([header("Ada","Ada"),call],to:f.file)
        try f.scan(force:true)
        try check("Ada")
        allowed=false
        try check(nil)
        print("PASS Codex worker names, privacy, precedence, conflicts and revocation")
    }
    private static func roles(_ home:URL)throws {
        let parent=line("session_meta",#""id":"root","source":"cli""#)
        let worker=line("session_meta",#""id":"worker","session_id":"root","parent_thread_id":"root","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"root"}}}"#)
        func call(_ thread:String,_ count:Int)->String {
            line("token_usage_record",#""thread_id":"\#(thread)","session_id":"root","response_id":"\#(thread)-\#(count)","model":"gpt-5","usage":{"input_tokens":\#(count-1),"output_tokens":1}"#)
        }
        let own=call("root",11),child=call("worker",21)
        let f=try Fixture(home,.codex,[parent,own])
        let file=f.root.appendingPathComponent("rollout-worker.jsonl")
        try f.write([worker,own,child],to:file)
        try f.scan()
        func role(_ n:Int)->Bool? {
            let entry=f.book.previewRows.first{$0.total==n}!
            precondition(f.catalog.primaryCall(entry)==true)
            return f.catalog.isSubagent(entry)
        }
        func rowForRole(_ n:Int,archive:Bool=false)->MeasureRow {
            MeasureRow(f.book.previewRows.first{$0.total==n}!,f.catalog,archiveTime:archive)
        }
        precondition(f.book.count==2 && role(11)==false && role(21)==true)
        precondition(rowForRole(11).sessionRoot==nil && rowForRole(21).sessionRoot==rowForRole(11).sessionKey && rowForRole(21).sessionRoot != nil)
        precondition(rowForRole(21,archive:true).sessionRoot==nil)
        let idle=try f.scan(expectChange:false)
        precondition(idle.bytesRead==0)
        try f.append([call("root",12)])
        try f.scan(expectChange:false)
        precondition(role(12)==false && role(21)==true)
        let history=try f.book.saved()
        let copy=try Ledger.restore(history)
        let reopened=DisplayNames()
        precondition(copy.previewRows.allSatisfy{reopened.isSubagent($0)==nil && MeasureRow($0,reopened).sessionRoot==nil})
        try FileManager.default.removeItem(at:f.file)
        try f.scan(expectChange:true)
        precondition(role(11)==nil && role(21)==nil)
        precondition(rowForRole(21).sessionRoot==nil)
        try f.write([parent,own,call("root",12)],to:f.file)
        try f.scan(expectChange:true)
        precondition(role(11)==false && role(21)==true)
        // Conflicting copies revoke only the affected session. Replacing
        // the copy by a compatible one must restore it even if totals match.
        let other=f.root.appendingPathComponent("rollout-alternate.jsonl")
        let missing=line("session_meta",#""id":"root""#)
        try f.write([missing,own],to:other)
        try f.scan(force:true,expectChange:true)
        precondition(role(11)==nil && role(12)==nil && role(21)==true)
        precondition(rowForRole(21).sessionRoot==nil)
        try f.write([parent.replacingOccurrences(of:"cli",with:"vscode"),own],to:other)
        try f.scan(force:true,expectChange:true)
        precondition(role(11)==false && role(12)==false && role(21)==true)
        let bad=own.replacingOccurrences(of:#""usage":{"#,with:#""usage":{"session_id":"other","#)
        try f.write([parent,bad],to:other)
        try f.scan(force:true,expectChange:true)
        precondition(role(11)==nil && role(12)==false && role(21)==true)
        try f.write([missing,own,parent],to:other)
        try f.scan(force:true,expectChange:true)
        precondition(role(11)==nil && role(12)==nil)
        try FileManager.default.removeItem(at:other)
        try FileManager.default.removeItem(at:file)
        try f.scan(force:true,expectChange:true)
        precondition(f.book.count==3 && role(11)==false && role(12)==false && role(21)==nil)
        try f.write([missing,own,call("root",12)],to:f.file)
        try f.scan(force:true,expectChange:true)
        precondition(f.book.previewRows.allSatisfy{f.catalog.isSubagent($0)==nil})
        for header in [
            line("session_meta",#""id":"root","source":"cli","thread_source":"subagent""#),
            line("session_meta",#""id":"root","source":"exec""#),
            line("session_meta",#""id":"root","source":"cli","thread_id":"other""#)
        ] {
            try f.write([header,own],to:f.file)
            try f.scan(force:true)
            precondition(role(11)==nil)
        }
        for detail in [#""archiveTime":true"#,#""response_id":"another""#] {
            try f.write([parent,own.replacingOccurrences(of:#""usage":{"#,with:#""usage":{\#(detail),"#)],to:f.file)
            try f.scan(force:true)
            precondition(role(11)==nil)
        }
        try f.write([parent,own],to:f.file)
        try f.scan(force:true,expectChange:true)
        precondition(role(11)==false)
        f.catalog.clearRoles()
        precondition(role(11)==nil && f.catalog.callsChanged(in:f.book))
        // A nested worker identifies its immediate parent and shares the
        // *root* session. Neither a missing link nor a forged root suffices.
        let chain=try Fixture(home.appendingPathComponent("nested"),.codex,[parent,own])
        let middle=chain.root.appendingPathComponent("rollout-middle.jsonl")
        let leaf=chain.root.appendingPathComponent("rollout-leaf.jsonl")
        try chain.write([worker,child],to:middle)
        let deep=line("session_meta",#""id":"leaf","session_id":"root","parent_thread_id":"worker","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"worker"}}}"#)
        let reply=call("leaf",31)
        try chain.write([deep,reply],to:leaf)
        try chain.scan()
        let row=chain.book.previewRows.first{$0.total==31}!
        precondition(chain.book.count==3 && chain.catalog.isSubagent(row)==true)
        let rootKey=MeasureRow(chain.book.previewRows.first{$0.total==11}!,chain.catalog).sessionKey!
        precondition(MeasureRow(row,chain.catalog).sessionRoot==rootKey)
        let userRoot=line("session_meta",#""id":"root","source":"vscode","thread_source":"user""#)
        try chain.write([userRoot,own],to:chain.file)
        try chain.scan(force:true,expectChange:true)
        precondition(MeasureRow(row,chain.catalog).sessionRoot==rootKey)
        try chain.write([deep.replacingOccurrences(of:"root",with:"fake"),reply],to:leaf)
        try chain.scan(expectChange:true)
        precondition(chain.book.count==3 && chain.catalog.isSubagent(row)==nil)
        try chain.write([deep,reply],to:leaf)
        try chain.scan(expectChange:true)
        precondition(chain.catalog.isSubagent(row)==true)
        try FileManager.default.removeItem(at:middle)
        try chain.scan(expectChange:true)
        precondition(chain.book.count==3 && chain.catalog.isSubagent(row)==nil)
        precondition(MeasureRow(row,chain.catalog).sessionRoot==nil)
        try chain.write([worker,child],to:middle)
        try chain.scan(expectChange:true)
        precondition(chain.catalog.isSubagent(row)==true)
        // Keep the leaf byte-for-byte unchanged while its parent's root
        // changes. A replay cursor alone must not preserve old permission.
        let alternate=chain.root.appendingPathComponent("rollout-another.jsonl")
        try chain.write([parent,own].map{$0.replacingOccurrences(of:"root",with:"other")},to:alternate)
        try chain.write([worker,child].map{$0.replacingOccurrences(of:"root",with:"other")},to:middle)
        try chain.scan(expectChange:true)
        precondition(chain.catalog.isSubagent(row)==nil && MeasureRow(row,chain.catalog).sessionRoot==nil)
        print("PASS verified worker roots, nested sessions, explicit user headers, conflict and ancestor revocation")
        print("PASS optional Codex roles, inherited replay, append, historical restart, contradictory header and usage, removal")
    }

    private static func pricingEvidence(_ home:URL)throws {
        let prices=LocalPricing.effective(custom:nil)!
        func value(_ rows:[Entry])->LocalPricing.Summary {
            prices.value(rows.map { row in
                Event(row:MeasureRow(row,DisplayNames()),client:clients.firstIndex(of:row.provider.rawValue)!,day:0,minute:0)
            })
        }
        func persisted(_ fixture:Fixture)throws->[Entry] {
            let directory=home.appendingPathComponent("vault-"+fixture.provider.rawValue)
            do {
                let vault=try LocalVault(directory:directory)
                _=try vault.load()
                try vault.save(fixture.book)
            }
            let restored=try LocalVault(directory:directory).load()
            return restored.previewRows.sorted {$0.total<$1.total}
        }
        func tier(_ name:String,_ extra:String="")->String {
            event("thread_settings_applied",#""thread_settings":{"service_tier":"\#(name)"}\#(extra)"#)
        }
        func call(_ count:Int)->String {
            response("tier-\(count)",count).replacingOccurrences(of:#""usage":{"#,
                with:#""usage":{"cached_input_tokens":0,"cache_write_input_tokens":0,"reasoning_output_tokens":1,"#)
        }
        let c=try Fixture(home,.codex,[header,tier("priority"),call(11)])
        try c.scan()
        try c.append([call(12),tier("flex"),call(13),event("thread_settings_applied"),call(14),
                      tier("fast",#","thread_id":"another""#),call(15),tier("ultrafast"),call(16),
                      tier("default"),call(17),tier(secret),call(18)])
        try c.scan()
        let rows=try persisted(c)
        // The one reasoning token is already included in output_tokens.
        precondition(rows.map(\.total)==Array(11...18))
        precondition(rows.map(\.pricingSpeed)==["fast","fast","flex",nil,nil,"ultrafast","standard",nil])
        let tiers=value(rows)
        precondition(tiers.fastCount==2 && tiers.flexCount==1 && tiers.unlistedSpeed==1 && tiers.unknownSpeed==3)
        precondition(abs(value(Array(rows.prefix(3))).equivalent!-0.000105)<1e-12)
        precondition(MeasureRow(rows[0],DisplayNames(),archiveTime:true).pricingSpeed==nil)
        let foreign=line("session_meta",#""id":"\#(secret)","thread_id":"another""#)
        let ambiguous=try Fixture(home.appendingPathComponent("foreign"),.codex,[foreign,tier("priority"),call(19)])
        try ambiguous.scan()
        precondition(ambiguous.book.count==1 && ambiguous.book.previewRows.first?.pricingSpeed==nil)

        func message(_ n:Int,_ split:String,_ speed:String="standard",time:String=stamp)->String {
            let stop=n == 0 ? "null":#""end_turn""#
            return #"{"type":"assistant","timestamp":"\#(time)","sessionId":"\#(secret)","message":{"role":"assistant","model":"claude-sonnet-4","id":"c-\#(max(n,1))","stop_reason":\#(stop),"usage":{"speed":"\#(speed)","input_tokens":5,"output_tokens":\#(n),"cache_read_input_tokens":2,"cache_creation_input_tokens":3\#(split)}}}"#
        }
        func durations(_ short:Int,_ long:Int)->String {
            #","cache_creation":{"ephemeral_5m_input_tokens":\#(short),"ephemeral_1h_input_tokens":\#(long)}"#
        }
        let a=try Fixture(home,.claude,[message(0,durations(1,2))])
        try a.scan()
        try a.append([message(1,durations(0,0),time:"2025-11-21T12:00:01Z"),
                      message(2,durations(3,0),"fast"),message(3,"",secret),
                      message(4,durations(2,1)),message(4,durations(1,2)),message(5,durations(1,3))])
        try a.scan()
        let writes=try persisted(a)
        precondition(writes.map(\.hourWrite)==[2,0,nil,nil] && writes.map(\.pricingSpeed)==["standard","fast",nil,"standard"])
        let cache=value(writes)
        precondition(cache.hourTokens==2 && cache.assumedShortTokens==6)
        precondition(abs(value([writes[0]]).equivalent!-0.00004635)<1e-12)
        print("PASS scoped tiers, cache duration, completion, conflicts, SQLite restart and actual estimates")
    }

    static func main() throws {
        // A precondition failure skips defer. Keep the fixture inside the
        // runner's private workspace so the parent still removes it.
        let home=Sample.fixtureRoot.appendingPathComponent("tp-turn-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? FileManager.default.removeItem(at:home)}
        try pricingEvidence(home.appendingPathComponent("prices"))
        try tiedTurns(home.appendingPathComponent("ties"))
        try codex(home)
        try title(home.appendingPathComponent("title"))
        try tools(home.appendingPathComponent("tools"))
        try timing(home.appendingPathComponent("timing"))
        try snapshots(home.appendingPathComponent("snap"))
        try roles(home.appendingPathComponent("roles"))
        try claude(home)
        try claudeTitles(home.appendingPathComponent("claude-titles"))
        try workerTitles(home.appendingPathComponent("worker-titles"))
    }
}
