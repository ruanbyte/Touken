import Foundation
import UsageCore
import CZstd

// A checkpoint is never an amount. An invalid measurement remains a warning
// unless an independently recorded predecessor and continuation prove it redundant.
@main enum CheckpointsRC3 {
    static func main() throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("checkpoints-"+UUID().uuidString)
        let dir=root.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let file=dir.appendingPathComponent("rollout-session.jsonl.zst")
        let db=root.appendingPathComponent("store")
        let meta = #"{"type":"session_meta","timestamp":"2025-03-02T00:00:00Z","payload":{"timestamp":"2025-03-02T00:00:00Z","id":"unit","session_id":"unit","source":"cli"}}"#
        func point(_ slot:Int,_ sum:Int,_ amount:Int,_ reported:Int?=nil,extra:String="")->String {
            func fields(_ v:Int,_ override:Int?=nil)->String {
                let units=v/10
                return #"{"input_tokens":\#(v-units),"cached_input_tokens":\#(2*units),"cache_write_input_tokens":0,"output_tokens":\#(units),"reasoning_output_tokens":\#(units),"total_tokens":\#(override ?? v)}"#
            }
            return #"{"type":"event_msg","timestamp":"2025-03-02T00:00:0\#(slot)Z","payload":{\#(extra)"type":"token_count","info":{"total_token_usage":\#(fields(sum)),"last_token_usage":\#(fields(amount,reported))}}}"#
        }
        func write(_ rows:[String]) throws {
            let data=Data((([meta]+rows).joined(separator:"\n")+"\n").utf8)
            var compressed=Data(count:ZSTD_compressBound(data.count))
            let n=data.withUnsafeBytes { src in compressed.withUnsafeMutableBytes { dst in
                ZSTD_compress(dst.baseAddress,dst.count,src.baseAddress,src.count,1)
            }}
            precondition(ZSTD_isError(n)==0)
            try compressed.prefix(n).write(to:file,options:.atomic)
        }
        let first=point(1,100,100), marker=point(2,100,0,65), next=point(3,130,30)
        let compact = #"{"type":"compacted","timestamp":"2025-03-02T00:00:01Z","payload":{}}"#
        try write([first,compact,marker,next])
        let reader=Reader(.codex,home:root,storage:db)
        func verify(_ r:Reading) {
            precondition(r.total==130 && r.events==2 && r.skipped==0 && r.issues.isEmpty,"unexpected counts \(r.total) \(r.events) \(r.skipped) \(r.issues)")
        }
        try verify(reader.read().reading)
        try verify(reader.read().reading)
        try verify(Reader(.codex,home:root,storage:db).read().reading)
        try verify(reader.read(force:true).reading)
        let changed=marker.replacingOccurrences(of:#""cached_input_tokens":20"#,with:#""cached_input_tokens":19"#)
        let bad:[([String],String)] = [
            ([first,marker,next],"no compaction"),([first,marker],"no successor"),([marker,next],"no predecessor"),
            ([first,changed,next],"counter mismatch"),
            ([first,point(2,100,0,65,extra:#""thread_id":"other","#),next],"foreign owner"),
            ([first,point(0,100,0,65),next],"time reversal"),
            ([first,marker,point(3,140,30)],"unexplained delta"),
            ([first,marker,marker,next],"repeated marker"),
            ([first,marker,next,"{"],"broken log"),
            ([first,point(2,100,10,65),next],"nonzero components")
        ]
        for (rows,reason) in bad {
            var fixture=rows
            if reason != "no compaction" {fixture.insert(compact,at:rows[0]==first ? 1:0)}
            try write(fixture)
            let r=try Reader(.codex,home:root).read().reading
            precondition(r.skipped>0 && r.issues.contains("invalid"),"accepted "+reason)
        }
        print("PASS zero extra tokens, idle, re-open, force, and \(bad.count) ambiguous or malformed logs kept visible")
    }
}
