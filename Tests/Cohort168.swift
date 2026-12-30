import Foundation
import UsageCore

// Exercise the native reader, not just an already aggregated table. Neither
// the app's data nor a network provider is involved.
@main enum Cohort168 {
    static func main() throws {
        let boundary=CohortAnalysis.Histogram(sorted:Array(repeating:1.0,count:19)+[141])
        precondition(boundary.edges.first==1 && boundary.counts==[0,19,0,0,0,0,0,1])
        let home=Sample.fixtureRoot.appendingPathComponent("cohorts-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        let dir=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var lines=[#"{"type":"session_meta","payload":{"id":"first","source":"cli"}}"#]
        for (index,n) in [1,2,4,8,16,32,64].enumerated() {
            let task=index==6 ? "你好":"修复"
            let model=index<4 ? "gpt-5":"gpt-5.6"
            func log(_ type:String,_ body:String) {
                lines.append(#"{"type":"\#(type)","timestamp":"2026-01-12T05:0\#(index):00Z","payload":{\#(body)}}"#)
            }
            log("event_msg",#""type":"task_started","turn_id":"turn-\#(index)""#)
            log("event_msg",#""type":"user_message","message":"\#(task) PRIVATE""#)
            if index<3 {
                log("response_item",#""type":"custom_tool_call","name":"apply_patch","call_id":"w\#(index)""#)
                log("event_msg",#""type":"patch_apply_end","call_id":"w\#(index)","success":\#(index<2)"#)
            }
            if index==1 {log("event_msg",#""type":"retry","attempt":1"#)}
            let read=index==5 ? "":#""cached_input_tokens":3,"#
            log("token_usage_record",#""response_id":"r\#(index)","model":"\#(model)","usage":{"input_tokens":11,\#(read)"cache_write_input_tokens":1,"output_tokens":\#(n)}"#)
            log("event_msg",#""type":"task_complete","turn_id":"turn-\#(index)""#)
        }
        try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:dir.appendingPathComponent("rollout-samples.jsonl"))
        let permit=TurnPermission()
        let scan=try Reader(.codex,home:home).read(analyzeTurns:true,permit:permit).reading
        let rows=Snapshot([scan]).events
        precondition(rows.count==7)
        let rates=try LocalPricing.adding(to:nil,currency:"USD",model:"gpt-5",since:"2020-01-01",
                                          input:0,cacheRead:0,cacheWrite:0,output:1_000_000)
        let cohort=CohortAnalysis(rows:rows,net:false,pricing:rates)
        let a="gpt-5", b="gpt-5.6"
        precondition(cohort.models==[a,b] && cohort.tasks==["fix"] && cohort.authorized)
        let result=cohort.compare(a,b)!
        let left=result.left, right=result.right
        precondition(left.turns==4 && left.sessions==1 && left.retriedTurns==1)
        precondition(left.retryRate==0.25 && left.noRetryRate==0.75)
        precondition(left.cost?.median==3 && left.cost?.mean==3.75 && abs(left.cost!.p90-6.8)<1e-10)
        precondition(left.histogram.counts.count==8 && left.histogram.counts.reduce(0,+)==4 && left.histogram.counts.last==1)
        precondition(left.input?.median==7 && left.output?.p90==left.cost?.p90 && left.context?.median==10)
        precondition(right.turns==2 && right.cost==nil && right.unpriced==2 && right.output?.count==2)
        precondition(right.input?.count==1 && right.context?.count==1)
        precondition(result.excluded["unclassified"]==1)
        let cut=cohort.compare(a,b,task:"fix",metric:.output,minimum:2,maximum:4)!
        precondition(cut.left.turns==2 && cut.left.samples.map(\.ordinal)==[2,3] && cut.left.retryRate==0.5)
        precondition(cut.excluded["outside"]==4 && cut.right.turns==0 && cut.right.retryRate==nil)
        let band=cohort.compare(a,b,metric:.context,minimum:10,maximum:10)!
        precondition(band.left.turns==4 && band.right.turns==1 && band.excluded["missingVolume"]==1)
        let edits=cohort.compare(a,b,edits:true)!
        precondition(edits.left.turns==2 && edits.right.turns==0 && edits.excluded["noEdit"]==4)
        precondition(cohort.compare(a,a)==nil && cohort.compare(a,b,minimum:9,maximum:1)==nil)
        let net=CohortAnalysis(rows:rows,net:true,pricing:rates).compare(a,b)!
        precondition(net.left.tokens?.median==left.tokens!.median-3 && net.left.cost?.median==3)
        precondition(net.excluded["detail"]==1 && net.right.turns==1)
        try advisors(home,rows)
        permit.revoke()
        precondition(!cohort.authorized && cohort.compare(a,b)==nil && cohort.tasks.isEmpty)
        let stale=CohortAnalysis(rows:rows,net:false,pricing:rates)
        precondition(!stale.authorized && stale.compare(a,b)==nil && stale.models.isEmpty)
        print("PASS model cohorts, linear P90, price coverage, volume band, write confirmation, permit revocation")
        try mixed(home.appendingPathComponent("mixed"))
    }

    private static func advisors(_ home:URL,_ codex:[Event])throws {
        let dir=home.appendingPathComponent(".claude/projects/ex")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let log="""
        {"type":"user","sessionId":"claude","timestamp":"2026-01-13T00:00:00Z","message":{"role":"user","content":"Fix PRIVATE"}}
        {"type":"assistant","sessionId":"claude","timestamp":"2026-01-13T00:01:00Z","message":{"role":"assistant","id":"response","model":"claude-sonnet-4","content":[],"stop_reason":"end_turn","usage":{"input_tokens":5,"cache_read_input_tokens":2,"cache_creation_input_tokens":3,"output_tokens":1,"iterations":[{"type":"advisor_message","model":"claude-sonnet-4","input_tokens":4,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":1},{"type":"advisor_message","model":"claude-opus-4","input_tokens":12,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":1}]}}}

        """
        // Use a real reader filename. Arbitrary JSONL files are intentionally ignored.
        try Data(log.utf8).write(to:dir.appendingPathComponent("claude.jsonl"))
        let permit=TurnPermission(), sonnet="claude-sonnet-4",opus="claude-opus-4"
        let scan=try Reader(.claude,home:home).read(analyzeTurns:true,permit:permit).reading
        let rows=Snapshot([Reading(tool:clients[0]),scan]).events
        precondition(rows.count==3 && rows.filter{$0.row.primaryCall==false}.count==2)
        let rates=try LocalPricing.adding(to:nil,currency:"USD",model:sonnet,since:"2020-01-01",
                                          input:0,cacheRead:0,cacheWrite:0,output:1_000_000)
        let all=CohortAnalysis(rows:codex+rows,net:false,pricing:rates)
        let pair=all.compare(sonnet,opus)!
        precondition(pair.left.turns==1 && pair.right.turns==0 && pair.excluded["mixed"]==0)
        precondition(pair.left.tokens?.mean==16 && pair.left.cost?.median==2 && pair.left.context?.median==11)
        let partial=CohortAnalysis(rows:codex+rows.filter{$0.model==sonnet},net:false,pricing:nil)
        precondition(partial.excluded["partial"]==1)
        permit.revoke()
        precondition(!all.authorized && !partial.authorized && partial.models.isEmpty && all.compare(sonnet,opus)==nil)
        let refreshed=try Reader(.claude,home:home).read(analyzeTurns:true,permit:TurnPermission()).reading
        precondition(CohortAnalysis(rows:Snapshot([refreshed]).events,net:false,pricing:nil).models==[sonnet])
        precondition(!all.authorized)
        print("PASS same-model advisor included once, other advisor excluded, partial and full grants revoked")
    }

    private static func mixed(_ home:URL)throws {
        try Sample.turnLog(at:home)
        let rows=Snapshot([try Reader(.codex,home:home).read(analyzeTurns:true).reading]).events
        let a="gpt-5", b="gpt-5.6"
        let unpriced=CohortAnalysis(rows:rows,net:false,pricing:nil)
        let report=unpriced.compare(a,b)!
        precondition(report.unassigned==1 && report.excluded["mixed"]==1 && report.mixedCost==nil)
        precondition(report.left.turns==0 && report.right.turns==4 && report.right.samples.first?.ordinal==2)
        let fragment=CohortAnalysis(rows:rows.filter{$0.model==b},net:false,pricing:nil).compare(a,b)!
        precondition(fragment.excluded["partial"]==1 && fragment.right.turns==4 && fragment.right.retries==0)
        let selected=unpriced.compare(a,b,task:"docs")!
        precondition(selected.right.turns==1 && selected.excluded["otherTask"]==4 && selected.excluded["mixed"]==0)
        var rates:LocalPricing?
        for name in [a,b] {
            rates=try LocalPricing.adding(to:rates,currency:"USD",model:name,since:"2020-01-01",
                                          input:0,cacheRead:0,cacheWrite:0,output:0)
        }
        let priced=CohortAnalysis(rows:rows,net:false,pricing:rates)
        let free=priced.compare(a,b)!
        precondition(free.right.cost?.count==4 && free.right.histogram.counts==[4])
        precondition(free.mixedPricedTurns==1 && free.mixedCost==0)
        let same=priced.compare(a,b,task:"fix")!,other=priced.compare(a,b,task:"review")!
        precondition(same.excluded["mixed"]==1 && same.mixedCost==0)
        precondition(other.excluded["mixed"]==0 && other.mixedPricedTurns==0 && other.mixedCost==nil)
        let edits=priced.compare(a,b,task:"fix",edits:true)!
        precondition(edits.excluded["noEdit"]==1 && edits.excluded["mixed"]==0 && edits.mixedCost==nil)
        print("PASS mixed turns and scoped fragments excluded once, missing cost distinct from zero")
    }
}
