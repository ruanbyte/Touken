import Foundation
import UsageCore

@main enum SessionContext168 {
    static func main() throws {
        let decoder=JSONDecoder(), names=DisplayNames()
        decoder.dateDecodingStrategy = .secondsSince1970
        let epoch=1_790_000_000.0
        var number=0
        // Direct decoding lets us exercise invalid parts before any addition,
        // including sums that a normal ledger would reject on import.
        func event(_ session:String,_ second:Double,_ total:Int=75_000,read:Int?=0,write:Int?=0,
                   output:Int?=0,project:String="A",tool:Provider = .codex,archive:Bool=false,
                   cumulative:Bool=false)throws->Event {
            number+=1
            var fields:[String:Any]=["id":"sample-\(number)","provider":tool.rawValue,"scope":"fixture",
                "project":project,"session":session,"date":epoch+second,"total":total]
            if let read {fields["cached"]=read}
            if let write {fields["written"]=write}
            if let output {fields["output"]=output}
            if cumulative {fields["series"]="counter"}
            let entry=try decoder.decode(Entry.self,from:JSONSerialization.data(withJSONObject:fields))
            return Event(row:MeasureRow(entry,names,archiveTime:archive),
                         client:clients.firstIndex(of:tool.rawValue)!,day:0,minute:0)
        }

        let first=try event("edge",1,39_004,read:7,write:2,output:1_500)
        let second=try event("edge",2,39_004,read:3,write:2,output:1_500)
        let cache=try event("cached",3,750_000,read:750_000)
        let written=try event("written",4,60_000,write:60_000)
        let edges=try SessionContext(rows:[second,first,written,cache,
            event("below",5,75_008,read:9),event("ratio",6,78_001,output:3_001),
            event("large",7,10_000_000,read:9_000_000,output:500_000),
            event("fractional",8,78_034,read:9,output:3_001)])
        precondition(edges.checked==7 && edges.skipped==0 && edges.unassigned==0)
        precondition(edges.findings.map(\.session)==[cache.session!,written.session!,first.session!])
        let edge=edges.findings.last!
        precondition(edge.at==first.row.date && edge.weightedInput==75_000 && edge.output==3_000)
        precondition(edge.ordinaryInput==74_994 && edge.cacheRead==10 && edge.cacheWrite==4 && edge.excess==30_000)
        precondition(cache.amount(net:true)==0 && edges.findings[0].weightedInput==75_000 && edges.findings[0].output==0)
        precondition(SessionContext(rows:[second]).findings.isEmpty)
        print("PASS scoped rows, gross cache weights, exact 75K and 25:1, zero output and rank before start")

        let lower=try SessionContext(rows:[event("before",1,25_000),event("mixed",2,40_000,write:40_000),
            event("mixed",3,25_000,write:nil),event("after",4,100_000),event("small",5,74_999,write:nil)])
        precondition(lower.checked==4 && lower.findings.count==2 && lower.findings.allSatisfy{$0.growth==nil})
        let bound=lower.findings.last!
        precondition(bound.weightedInput==75_000 && bound.lowerBound && bound.cacheWrite==nil && bound.ordinaryInput==nil)
        let invalid=try SessionContext(rows:[event("read",0),event("read",1,read:nil),event("out",2,output:nil),
            event("archive",3,archive:true),event("counter",4,cumulative:true),
            event("parts",5,10,read:6,write:3,output:2),event("parts",6),event("negative",7,read:-1),
            event("oversize",8,Int.max),event("weight",9,450_359_962_737_050),
            event("sum",10,9_007_199_254_740_991,output:9_007_199_254_740_991),event("sum",11,1,output:1),
            event("—",12),event("",13)])
        precondition(invalid.checked==0 && invalid.skipped==9 && invalid.unassigned==2 && invalid.findings.isEmpty)
        let small=SessionContext(rows:[try event("small",20,10)])
        precondition(invalid.matchingCount==nil && small.matchingCount==0)
        print("PASS missing writes give only a lower bound, whole-session exclusions, unsafe sums and unassigned records")

        let now=try event("same",604_800)
        let other=try event("same",604_800,tool:.claude)
        let exact=try SessionContext(rows:[now,other,event("older",-1,1_000),event("prior",0,25_000),
            event("other",10,3_000,project:"B"),event("prior",20,50_000,tool:.claude)])
        precondition(exact.findings.map(\.session)==[other.session!,now.session!])
        precondition(exact.findings.map(\.growth)==[1.5,3])
        let blocked=try SessionContext(rows:[
            event("old",0,100),event("old",60,200),event("late",604_800.001),
            event("missing",604_801,read:nil),event("after",604_802),
            event("zero",604_803,101,output:101),event("afterZero",604_804),
            event("noProject",0,100,project:"—"),event("unknown",1,project:"—")])
        precondition(blocked.findings.count==4 && blocked.findings.allSatisfy{$0.growth==nil})
        let ambiguous=try SessionContext(rows:[event("prior",0,300),event("priorB",0,300,project:"B"),
            event("both",1,45_000),event("both",2,45_000,project:"B"),
            event("afterA",3),event("afterB",3,project:"B"),event("tie2",4),event("tie1",4),
            event("afterTie",5),event("recovered",6,150_000)])
        precondition(ambiguous.findings.count==7 && ambiguous.findings.compactMap(\.growth)==[2])
        precondition(ambiguous.findings[0].growth==2 && ambiguous.findings[4].session<ambiguous.findings[5].session)
        print("PASS adjacent session starts, tool isolation, seven-day limit, no jumping over unknowns, ties and mixed projects")

        let root=Sample.fixtureRoot.appendingPathComponent("session-context-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        try Sample.agentLog(at:root)
        let rows=try Reader(.codex,home:root).read(now:Sample.clock).reading.rows
        let events=rows.map{Event(row:$0,client:0,day:0,minute:0)}
        precondition(rows.count==6 && rows.filter{$0.subagent==true}.count==2)
        // The grouped conversation contains worker traffic. As with a mixed
        // Claude session, don't compare its input against a single thread.
        precondition(Set(events.compactMap(\.conversation)).count==2)
        let grouped=SessionContext(rows:events)
        precondition(grouped.checked==1 && grouped.skipped==1 && grouped.unassigned==0)
        var builder=SessionContext.Builder()
        for var event in events {event.individualThread=true;builder.record(event)}
        let roles=builder.finish()
        precondition(roles.checked==2 && roles.skipped==1 && roles.unassigned==0)
        let main=SessionContext(rows:events.filter{$0.row.subagent==false})
        precondition(main.checked==1 && main.skipped==0)
        print("PASS grouped workers excluded from high-input comparisons, individual main and unknown roles retained")
        try checkClaude(root)
    }

    private static func checkClaude(_ home:URL)throws {
        let log=home.appendingPathComponent(".claude/projects/test/agent-session.jsonl")
        try FileManager.default.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        let store=home.appendingPathComponent("history")
        let reader=Reader(.claude,home:home,storage:store)
        func usage(_ input:Int?=90_000,write:Int?=0,output:Int=100,total:Int=90_100)->[String:Any] {
            var fields:[String:Any]=["total_tokens":total,"cache_read_input_tokens":0,"output_tokens":output]
            if let input {fields["input_tokens"]=input}
            if let write {fields["cache_creation_input_tokens"]=write}
            return fields
        }
        func line(_ id:String,session:String?=nil,flag:Any?=nil,amount:[String:Any]?=nil,
                  advisor:[String:Any]?=nil,completion:Bool=false)throws->Data {
            var fields=amount ?? usage()
            if var advisor {advisor["type"]="advisor_message";advisor["model"]="claude-sonnet-4";fields["iterations"]=[advisor]}
            var message:[String:Any]=["role":"assistant","model":"claude-sonnet-4","id":"PRIVATE-"+id,"usage":fields,
                                      "content":[["type":"text","text":"PRIVATE-CONTENT"]]]
            if completion {message["stop_reason"]="end_turn"}
            var row:[String:Any]=["type":"assistant","sessionId":"PRIVATE-"+(session ?? id),
                                  "timestamp":completion ? "2026-03-01T00:00:01Z":"2026-03-01T00:00:00Z","message":message]
            if let flag {row["isSidechain"]=flag}
            return try JSONSerialization.data(withJSONObject:row)+Data([10])
        }
        func sample(corrected:Bool)throws->Data {
            let partial=corrected ? usage():usage(nil)
            var data=try line("main",flag:false)
            data+=try line("mixed")
            data+=try line("branch",session:"mixed",flag:!corrected,amount:usage(output:0,total:90_000))
            data+=try line("partial",amount:partial)
            data+=try line("advisor",advisor:partial)
            data+=try line("numeric",flag:1)
            data+=try line("bound",amount:usage(nil,write:nil))
            data+=try line("empty",amount:usage(nil,total:100))
            return data
        }
        try sample(corrected:false).write(to:log)
        let initial=try reader.read(now:Sample.clock).reading
        precondition(initial.events==9 && initial.incomplete==2)
        precondition(initial.rows.filter(\.claudeSidechain).map(\.output)==[0])
        // No flag on the final copy. The existing prefix gains output and
        // the additional advisor is first seen in the appended portion.
        let tail=try line("branch",session:"mixed",advisor:usage(),completion:true)+line("string",flag:"true")
        let handle=try FileHandle(forWritingTo:log)
        try handle.seekToEnd()
        try handle.write(contentsOf:tail)
        try handle.close()
        let fresh=try reader.read(now:Sample.clock).reading
        precondition(fresh.events==11 && fresh.total==901_100 && fresh.incomplete==2)
        precondition(fresh.rows.allSatisfy{$0.turnEvidence==nil && $0.subagent==nil})
        let branches=fresh.rows.filter(\.claudeSidechain), unknown=fresh.rows.filter(\.claudeInputUnverified)
        precondition(branches.count==2 && branches.contains{$0.primaryCall==true} && branches.contains{$0.primaryCall==false})
        precondition(unknown.count==2 && unknown.allSatisfy{$0.missing == .input} && unknown.contains{$0.primaryCall==false})
        let index=clients.firstIndex(of:Provider.claude.rawValue)!
        let events=fresh.rows.map{Event(row:$0,client:index,day:0,minute:0)}
        let review=SessionContext(rows:events)
        precondition(review.checked==5 && review.skipped==3 && review.findings.count==4)
        precondition(review.findings.filter(\.lowerBound).count==1)
        let export=ActivityExport(events:events,name:{_ in "Test"})
        let report=try JSONSerialization.jsonObject(with:export.data(.report)) as! [[String:Any]]
        precondition(report.filter{$0["claude_sidechain"] as? Bool == true}.count==2)
        precondition(report.filter{$0["unclassified_tokens"] as? Int==90_000 && $0["uncached_input_tokens"] is NSNull &&
            $0["cache_write_tokens"] as? Int==0}.count==2)
        let plain=try export.data(.json)
        precondition(!String(decoding:plain,as:UTF8.self).contains("claude_sidechain"))

        let backup=home.appendingPathComponent("sample.tphistory")
        let summary=try HistoryBackup163.save(base:store,to:backup)
        let saved=try History(base:store,provider:.claude).load(names:DisplayNames()).saved()
        precondition(summary.count==11)
        for bytes in [saved,try Data(contentsOf:backup)] {
            for word in ["PRIVATE-","isSidechain","claudeSidechain","claudeInputUnverified"] {
                precondition(bytes.range(of:Data(word.utf8))==nil)
            }
        }
        let restored=try Reader(.claude,home:home,storage:store).restore(now:Sample.clock)
        precondition(restored.total==fresh.total && restored.rows.allSatisfy{!$0.claudeSidechain && !$0.claudeInputUnverified})
        // Reopening the vault without the source must not silently price a
        // previously unclassified remainder as 90,000 ordinary input tokens.
        let book=LocalPricing.effective(custom:nil)!
        func checkPricing(_ reading:Reading) {
            let summary=book.value(reading.rows.map{Event(row:$0,client:index,day:0,minute:0)})
            precondition(summary.missingDetail==3 && summary.priced==8 && summary.equivalent==nil)
            precondition(Set(reading.rows.filter{$0.missing == .input}.map(\.id))==Set(unknown.map(\.id)))
        }
        checkPricing(fresh)
        checkPricing(restored)
        let destination=home.appendingPathComponent("new-mac")
        _=try HistoryBackup163.restore(base:destination,file:backup,approved:summary.digest,paused:[])
        try checkPricing(Reader(.claude,home:home,storage:destination).restore(now:Sample.clock))
        let corrected=try sample(corrected:true)+tail
        try corrected.write(to:log,options:.atomic)
        let update=try reader.read(now:Sample.clock)
        precondition(update.changed && update.reading.total==fresh.total && update.reading.incomplete==0)
        precondition(update.reading.rows.allSatisfy{!$0.claudeSidechain && !$0.claudeInputUnverified})
        let reopened=try Reader(.claude,home:home,storage:store).restore(now:Sample.clock)
        precondition(reopened.incomplete==0 && reopened.rows.allSatisfy{!$0.missing.contains(.input)})
        print("PASS Claude branch and unclassified assistant/advisor evidence, append, report, history and same-total correction")
    }
}
