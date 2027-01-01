import Foundation
import UsageCore

// Keep one reader alive through append, contradictory replay and replacement.
// A fresh scan must make the same role and grouping decisions at every step.
@main enum RoleDelta {
    static func main() throws {
        let home=Sample.fixtureRoot.appendingPathComponent("role-delta-"+UUID().uuidString)
        let logs=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:logs,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:home)}
        let main=logs.appendingPathComponent("rollout-main.jsonl")
        let worker=logs.appendingPathComponent("rollout-worker.jsonl")
        let copy=logs.appendingPathComponent("rollout-copy.jsonl")
        let parent=#"{"type":"session_meta","payload":{"id":"root","source":"cli"}}"#
        let child=#"{"type":"session_meta","payload":{"id":"worker","session_id":"root","parent_thread_id":"root","thread_source":"subagent","source":{"subagent":{"thread_spawn":{"parent_thread_id":"root"}}}}}"#
        func row(_ thread:String,_ tokens:Int,disputed:Bool=false)->String {
            let extra=disputed ? #""session_id":"other","#:""
            return #"{"type":"token_usage_record","timestamp":"2026-12-22T01:00:00Z","payload":{"thread_id":"\#(thread)","session_id":"root","response_id":"\#(thread)-\#(tokens)","model":"gpt-5","usage":{\#(extra)"input_tokens":\#(tokens-1),"output_tokens":1}}}"#
        }
        func write(_ file:URL,_ lines:[String],append:Bool=false)throws {
            let data=Data((lines.joined(separator:"\n")+"\n").utf8)
            if !append {try data.write(to:file,options:.atomic);return}
            let handle=try FileHandle(forWritingTo:file)
            defer {try? handle.close()}
            try handle.seekToEnd()
            try handle.write(contentsOf:data)
        }
        let reader=Reader(.codex,home:home)
        func check(_ expected:[Int:Bool?]) throws {
            let current=try reader.read(now:Sample.clock).reading
            let full=try Reader(.codex,home:home).read(now:Sample.clock,force:true).reading
            precondition(!current.issues.contains("ancestry") && !full.issues.contains("ancestry"))
            precondition(current.events==expected.count && current.events==full.events && current.total==full.total)
            let root=current.rows.first{$0.total==11}!.sessionKey!
            for (tokens,role) in expected {
                let actual=current.rows.first{$0.total==tokens}!
                let other=full.rows.first{$0.id==actual.id}!
                precondition(actual.primaryCall==true && actual.subagent==role && actual.subagent==other.subagent)
                precondition(actual.sessionRoot==other.sessionRoot && actual.sessionRoot==(role==true ? root:nil))
            }
        }
        // A header-only copy cannot prove a parent. Both copies must
        // carry a measured response before a worker can inherit this root.
        try write(main,[parent,row("root",10),row("root",11)])
        try write(worker,[child,row("worker",21)])
        try write(copy,[parent,row("root",10)])
        try check([10:false,11:false,21:true])
        try write(main,[row("root",12)],append:true)
        try write(worker,[row("worker",22)],append:true)
        try check([10:false,11:false,12:false,21:true,22:true])
        // An unchanged file already owns this response. A new contradictory
        // witness must revoke its role even though no usage row was inserted.
        try write(copy,[row("root",11,disputed:true)],append:true)
        try check([10:false,11:nil,12:false,21:true,22:true])
        // An existing claim can become invalid without changing claim count.
        try write(worker,[row("worker",21,disputed:true)],append:true)
        try check([10:false,11:nil,12:false,21:nil,22:true])
        try write(copy,[parent,row("root",11)])
        try write(worker,[child,row("worker",21),row("worker",22)])
        try check([10:false,11:false,12:false,21:true,22:true])
        print("PASS Codex appended role parity, cross-file conflicts, revoked worker and restored copies")

        let isolated=home.appendingPathComponent("checkpoint")
        let file=isolated.appendingPathComponent(".codex/sessions/rollout-checkpoint.jsonl")
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let history=isolated.appendingPathComponent("history")
        let sidecar=history.appendingPathComponent("Codex/display.json")
        let live=Reader(.codex,home:isolated,storage:history)
        try write(file,[parent,row("root",11)])
        _=try live.read(now:Sample.clock)
        func pending(_ tokens:Int,expected:Int)throws {
            try write(file,[row("root",tokens)],append:true)
            let reading=try live.read(now:Sample.clock).reading
            let index=try HistoryIndex.decode(Data(contentsOf:sidecar))
            precondition(reading.events==expected && index?.count==expected && index?.resume==nil && live.resumeDue != nil)
        }
        try pending(12,expected:2)
        live.checkpointIfDue(at:.infinity)
        let saved=try HistoryIndex.decode(Data(contentsOf:sidecar))
        precondition(saved?.resume != nil && saved?.count==2 && live.resumeDue==nil)
        // Another writer has published a format this reader cannot preserve.
        // A deferred checkpoint must never replace that file with its own copy.
        try pending(13,expected:3)
        let newer=Data(#"{"version":999,"newField":"keep"}"#.utf8)
        try newer.write(to:sidecar,options:.atomic)
        live.checkpointIfDue(at:.infinity)
        let preserved=try Data(contentsOf:sidecar)
        precondition(preserved==newer)
        print("PASS deferred checkpoint fills a current sidecar and preserves a replaced newer format")
    }
}
