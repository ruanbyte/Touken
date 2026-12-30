import Foundation
import UsageCore

// Real local Claude reader and prices, with only synthetic settings and logs.
@main enum ModelReview168 {
    static func main() throws {
        let fm=FileManager.default
        let home=Sample.fixtureRoot.appendingPathComponent("model-review-"+UUID().uuidString)
        defer {try? fm.removeItem(at:home)}
        let folder=home.appendingPathComponent(".claude/projects/P")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let project="/fixture/one/Repo",other="/fixture/two/Repo"
        let day=ModelReview.day,at=Date(timeIntervalSince1970:1769904000)
        let old="claude-opus-4",new="claude-sonnet-4"
        let formatter=ISO8601DateFormatter()
        func write(_ id:String,_ name:String,_ path:String,_ offset:Double,_ count:Int,retry:Bool=false)throws {
            var lines=[String]()
            for n in 0..<count {
                let time=at.addingTimeInterval(offset+Double(60*n))
                func emit(_ role:String,_ second:Double,_ fields:String) {
                    let stamp=formatter.string(from:time.addingTimeInterval(second))
                    lines.append(#"{"type":"\#(role)","timestamp":"\#(stamp)","sessionId":"\#(id)","cwd":"\#(path)",\#(fields)}"#)
                }
                emit("user",0,#""message":{"role":"user","content":"修复 PRIVATE"}"#)
                if retry && n==0 {emit("system",1,#""subtype":"api_error","retryAttempt":1"#)}
                let request="\(id)-\(n)"
                func assistant(_ suffix:String,_ stamp:Double,_ content:String,_ reason:String) {
                    emit("assistant",stamp,#""message":{"role":"assistant","id":"\#(request)-\#(suffix)","model":"\#(name)","content":\#(content),"stop_reason":"\#(reason)","usage":{"input_tokens":5,"cache_read_input_tokens":2,"cache_creation_input_tokens":3,"output_tokens":1}}"#)
                }
                assistant("call",2,#"[{"type":"tool_use","name":"Edit","id":"\#(request)","input":{"file_path":"file.swift"}}]"#,"tool_use")
                emit("user",3,#""message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(request)","is_error":false,"content":"ok"}]}"#)
                assistant("reply",4,"[]","end_turn")
            }
            try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:folder.appendingPathComponent(UUID().uuidString.lowercased()+".jsonl"))
        }
        for i in 0..<3 {
            try write("before-\(i)",old,project,-14*day+Double(i)*3600,i==2 ? 6:7)
            try write("after-\(i)",new,project,Double(i)*3600,i==2 ? 6:7,retry:i<2)
        }
        try write("other",new,other,day,1)
        try write("cross",new,project,-1,1)
        try write("late",new,project,30*day+1,1)
        let permit=TurnPermission()
        let scan=try Reader(.claude,home:home).read(analyzeTurns:true,permit:permit).reading
        precondition(scan.issues.isEmpty && scan.events==86,
                     "Claude fixture scan: \(scan.events)/86 events, issues \(scan.issues). Use a private local TMPDIR.")
        let events=Snapshot([Reading(tool:clients[0]),scan]).events
        precondition(events.count==86,"Each of 43 synthetic Claude edit turns must produce two real usage events")
        let key=ModelReview.key(project)
        let report=try ActivityExport(events:events,net:false,name:{$0==key ? "Example":"Other"}).data(.report)
        let objects=try JSONSerialization.jsonObject(with:report) as! [[String:Any]]
        let crossing=objects.compactMap{$0["turn_evidence"] as? [String:Any]}.filter{
            ($0["turnStart"] as? String)=="2026-01-31T23:59:59.000Z" && ($0["turnEnd"] as? String)=="2026-02-01T00:00:03.000Z"
        }
        precondition(crossing.count==2 && !String(decoding:report,as:UTF8.self).contains("PRIVATE"))
        let base=try LocalPricing.adding(to:nil,currency:"USD",model:old,since:"2020-01-01",input:0,cacheRead:0,cacheWrite:0,output:1_000_000)
        func study(_ price:Double?,_ days:Double=3,_ gap:Bool=false)throws->ModelReview {
            let book=try price.map{try LocalPricing.adding(to:base,currency:"USD",model:new,since:"2020-01-01",
                                                          input:0,cacheRead:0,cacheWrite:0,output:$0)} ?? base
            let source=CohortAnalysis(rows:events,net:false,pricing:book)
            return ModelReview(source,appliedAt:at,now:at.addingTimeInterval(days*day),incomplete:gap)
        }
        let sample=try study(1_000_000)
        precondition(Set(sample.projects)==[key,ModelReview.key(other)] && sample.models(key)==[new])
        func entry(_ review:ModelReview)->ModelReview.Entry {review.entries(project:key,model:new)[0]}
        let equal=entry(sample)
        precondition(equal.before.turns==20 && equal.after.turns==20 && equal.after.sessions==3)
        precondition(equal.before.model==old && equal.after.model==new && equal.status=="measured")
        precondition(equal.delta==0 && equal.after.clean==18 && equal.regression==true)
        let less=entry(try study(500_000,40)),more=entry(try study(1_500_000)),unknown=entry(try study(nil))
        precondition(less.after.turns==20 && less.delta==20 && more.delta == -20)
        precondition(unknown.delta==nil && unknown.regression==true)
        let pending=entry(try study(500_000,2.999)),gap=entry(try study(500_000,4,true))
        precondition(pending.status=="pending" && pending.delta==nil && gap.status=="incomplete" && gap.regression==nil)
        let small=sample.entries(project:ModelReview.key(other),model:new)[0]
        precondition(small.status=="small" && small.delta==nil)
        permit.revoke()
        precondition(!sample.authorized && sample.projects.isEmpty && sample.entries(project:key,model:new).isEmpty)
        print("PASS Claude model review, exact project, crossing and time bounds, zero, growth, incomplete data, quality and revocation")
    }
}
