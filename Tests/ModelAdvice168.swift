import Foundation
import UsageCore

// Keep the full path from a local log to a suggestion in the regression suite.
@main enum ModelAdvice168 {
    static func main() throws {
        let home=Sample.fixtureRoot.appendingPathComponent("model-advice-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:home)}
        let dir=home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let names=["gpt-5","gpt-5-mini","gpt-5.4","gpt-5.6"]
        // All models get 30 fixes in three sessions. The third has a retry,
        // the fourth used more than twice as much input, the second exactly twice.
        func log(_ m:Int,_ i:Int,_ path:String,_ prompt:String,_ count:Int)throws {
            let id="s-\(m)-\(i)"
            var lines=[#"{"type":"session_meta","payload":{"id":"\#(id)","source":"cli","cwd":"\#(path)"}}"#]
            for n in 0..<count {
                let turn="\(id)-\(n)"
                func emit(_ kind:String,_ body:String) {
                    let t=String(format:"2026-01-12T%02d:%02d:00Z",i,n)
                    lines.append(#"{"type":"\#(kind)","timestamp":"\#(t)","payload":{\#(body)}}"#)
                }
                emit("event_msg",#""type":"task_started","turn_id":"\#(turn)""#)
                emit("event_msg",#""type":"user_message","message":"\#(prompt) PRIVATE""#)
                emit("response_item",#""type":"custom_tool_call","name":"apply_patch","call_id":"w\#(turn)""#)
                emit("event_msg",#""type":"patch_apply_end","call_id":"w\#(turn)","success":true"#)
                if m==2 && n==0 && (i==0 || i==4) {emit("event_msg",#""type":"retry","attempt":1"#)}
                let amount=[100,200,120,201][m]
                emit("token_usage_record",#""response_id":"r\#(turn)","thread_id":"\#(id)","model":"\#(names[m])","usage":{"input_tokens":\#(amount),"cached_input_tokens":10,"cache_write_input_tokens":0,"output_tokens":100}"#)
                emit("event_msg",#""type":"task_complete","turn_id":"\#(turn)""#)
            }
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:dir.appendingPathComponent("rollout-\(id).jsonl"))
        }
        for m in names.indices {
            for i in 0..<3 {try log(m,i,"/test/one/Same","修复",10)}
            if m<2 {try log(m,3,"/test/two/Same","修复",30)}
            if m==0 || m==2 {
                for i in 4...6 {try log(m,i,"/test/one/Same","新增",i==4 ? 12:11)}
            }
        }
        let permit=TurnPermission()
        let reading=try Reader(.codex,home:home).read(analyzeTurns:true,permit:permit).reading
        // A sync service can change file metadata mid-scan. Surface rejected
        // inputs separately from incorrect advice, without retrying a failure.
        precondition(reading.issues.isEmpty && reading.events==248,
                     "Codex fixture scan: \(reading.events)/248 events, issues \(reading.issues). Use a private local TMPDIR.")
        let rows=Snapshot([reading]).events
        precondition(rows.count==248)
        let now=rows.map(\.row.date).max()!
        func prices(_ rates:[Double])throws->LocalPricing {
            var book:LocalPricing?
            for (m,r) in rates.enumerated() {
                book=try LocalPricing.adding(to:book,currency:"USD",model:names[m],since:"2020-01-01",
                    input:0,cacheRead:0,cacheWrite:0,output:r)
            }
            return book!
        }
        let book=try prices([20,12,6,2])
        let study=CohortAnalysis(rows:rows,net:true,pricing:book)
        let advice=ModelAdvice(study,now:now)
        precondition(advice.entries.map(\.status)==["trial","trial","small"] && advice.skipped==0)
        let feature=advice.entries[0],fix=advice.entries[1],small=advice.entries[2]
        precondition(feature.task=="feature" && feature.candidate.clean==33 && feature.current.turns==34)
        precondition(feature.candidate.model==names[2] && abs(feature.difference!-0.7)<1e-12)
        precondition(fix.task=="fix" && fix.current.model==names[0] && fix.candidate.model==names[1])
        precondition(fix.current.sessions==3 && fix.current.turns==30 && fix.current.priced==30)
        precondition(fix.current.clean==30 && fix.current.context==100 && fix.candidate.context==200)
        precondition(abs(fix.difference!-0.4)<1e-12 && abs(fix.current.average!-0.002)<1e-12)
        precondition(small.current.turns==30 && small.current.sessions==1 && small.project != fix.project)
        precondition(small.task=="fix" && feature.project==fix.project)
        let samples=advice.samples(for:fix,model:names[1])
        precondition(samples.count==30 && samples.allSatisfy{$0.task=="fix" && $0.project==fix.project && $0.model==names[1]})
        precondition(advice.samples(for:fix,model:names[2]).isEmpty)
        print("PASS eligible writes, same-name projects, three sessions, price and context boundaries, ranked candidates")
        let focused=ModelAdvice(study,now:now,selectedModel:names[3])
        precondition(focused.entries.count==1 && focused.entries[0].task=="fix")
        precondition(focused.entries[0].current.model==names[3] && focused.entries[0].candidate.model != names[3])
        precondition(focused.entries[0].status != "trial" && focused.samples(for:focused.entries[0],model:names[3]).count==30)
        precondition(ModelAdvice(study,now:now,selectedModel:"missing").entries.isEmpty)
        precondition(ModelAdvice(study,now:now,selectedModel:names[0]).entries==advice.entries)
        print("PASS selected baseline, unrelated tasks omitted, missing model never substituted")

        let fixRows=rows.filter{$0.project==fix.project && $0.row.turnEvidence?.task=="fix"}
        func pair(_ index:Int,_ price:LocalPricing?,at:Date?=nil,cut:Bool=false)->ModelAdvice.Entry {
            let events=fixRows.filter{$0.model==names[0] || $0.model==names[index]}
            let data=CohortAnalysis(rows:cut ? Array(events.dropLast()):events,net:false,pricing:price)
            return ModelAdvice(data,now:at ?? now).entries[0]
        }
        precondition(pair(2,book).status=="reliability" && pair(3,book).status=="volume")
        let high=try prices([20,12.1]), partial=try prices([20]), zero=try prices([0,0])
        precondition(pair(1,high).status=="cost" && pair(1,nil).status=="price")
        precondition(pair(1,partial).candidate.average==nil && pair(1,partial).candidate.priced==0)
        precondition(pair(1,zero).difference==nil && pair(1,zero).status=="price")
        precondition(pair(1,book,cut:true).status=="small")
        let limit=fix.current.last.addingTimeInterval(14*86400)
        precondition(pair(1,book,at:limit).status=="trial" && pair(1,book,at:limit.addingTimeInterval(1)).status=="stale")
        let incomplete=ModelAdvice(study,incomplete:true,now:now)
        precondition(ModelAdvice(study,now:now,incompleteClients:[1]).entries==advice.entries)
        precondition(ModelAdvice(study,now:now,incompleteClients:[0]).entries==incomplete.entries)
        precondition(incomplete.entries.count==3 && incomplete.entries.allSatisfy{$0.status=="incomplete"})
        print("PASS fix reliability, volume, missing rates, price floor, sample size, 14-day boundary and partial coverage")

        let grouped=rows.map { event -> Event in
            var row=event.row
            row.displayGroup=Origin(key:"manual",name:"Group")
            return Event(row:row,client:event.client,day:event.day,minute:event.minute)
        }
        let merged=ModelAdvice(CohortAnalysis(rows:grouped,net:false,pricing:book),now:now)
        let future=ModelAdvice(study,now:rows.map(\.row.date).min()!.addingTimeInterval(-1))
        precondition(merged.entries.isEmpty && merged.skipped==rows.count)
        precondition(future.entries.isEmpty && future.skipped==rows.count)
        permit.revoke()
        precondition(advice.entries.isEmpty && merged.skipped==0 && future.skipped==0)
        precondition(advice.samples(for:fix,model:names[1]).isEmpty)
        precondition(ModelAdvice(study,now:now).entries.isEmpty)
        print("PASS grouped aliases and future rows excluded, revoking analysis clears existing model suggestions")
    }
}
