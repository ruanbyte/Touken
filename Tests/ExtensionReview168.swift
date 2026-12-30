import Darwin
import Foundation

@main enum ExtensionReview168 {
    static func main() async throws {
        let fm=FileManager.default
        let root=Sample.fixtureRoot.appendingPathComponent("extensions-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:root)}
        let from=Date(timeIntervalSince1970:1_767_225_600)
        let until=from.addingTimeInterval(86400)
        func path(_ name:String)->URL {root.appendingPathComponent(name)}
        func write(_ name:String,_ data:Data)throws {
            let file=path(name)
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:file,options:.atomic)
        }
        func text(_ name:String,_ s:String)throws {try write(name,Data(s.utf8))}
        func json(_ o:Any)throws->Data {try JSONSerialization.data(withJSONObject:o)+Data([10])}
        let user=".claude/", work="第一组/sample", other="第二组/sample", logs=".claude/projects/example/"
        let cwd=path(work).path
        func tool(_ id:String,_ name:String,_ fields:[String:Any]=[:])->[String:Any] {
            ["type":"tool_use","name":name,"id":id,"input":fields]
        }
        func record(_ id:String,_ content:Any=[],_ at:String="2026-01-01T00:00:00Z",
                    role:String="assistant",uuid:String?=nil,dir:String?=nil)throws->Data {
            var obj:[String:Any]=["type":role,"timestamp":at,"sessionId":id,"cwd":dir ?? cwd,
                "message":["role":role,"content":content,"id":"PRIVATE-MESSAGE"]]
            if let uuid {obj["uuid"]=uuid}
            return try json(obj)
        }
        func scan(_ folder:String?=nil)throws->ExtensionReview {
            try ExtensionReview.scan(home:root,directory:folder.map(path),from:from,until:until)
        }
        let empty=try scan()
        precondition(empty.entries.isEmpty && empty.sessions==0 && !empty.partial)
        let canceled=Task {
            withUnsafeCurrentTask{$0?.cancel()}
            return try scan()
        }
        do {_=try await canceled.value; preconditionFailure("cancellation")}
        catch is CancellationError {}
        try write(".claude.json",json(["mcpServers":["docs.api":["env":["KEY":"PRIVATE-TOKEN"]]],
            "projects":[cwd:["mcpServers":["local":["command":"PRIVATE-EXEC"]]]]]))
        try text(user+"agents/nested/unused.md","---\nname: 'writer'\ndescription: PRIVATE\n---\n")
        try text(user+"skills/alias/SKILL.md","\u{feff}---\r\nname: review\r\n---\r\nPRIVATE-CONTENT")
        try text(user+"commands/frontend/test.md","PRIVATE-COMMAND")
        let before=try scan()
        precondition(before.entries.count==4 && before.entries.allSatisfy{$0.status=="unknown"})
        let main=try record("one",[
            tool("a","mcp__docs_api__find",["payload":"PRIVATE-TEXT"]),
            tool("b","Skill",["skill":"review"]),
            ["type":"text","text":"PRIVATE-ANSWER"]])
        let slash=try record("two","<command-name>/frontend:test</command-name> PRIVATE-CONTENT",role:"user",uuid:"xyz")
        let later=try record("one",[tool("a","mcp__docs_api__find")],"2026-01-01T00:01:00.004Z")
        let users=try record("two","try /writer",role:"user")+record("two","/tmp/PRIVATE",role:"user")
        let data=try main+slash+record("two")+record("three")+later+users
        try write(logs+"main.jsonl",data)
        try write(logs+"mirror.jsonl",main+slash)
        let report=try scan()
        precondition(report.sessions==3 && report.skipped==0 && !report.partial)
        precondition(report.entries.map(\.name)==["writer","frontend:test","docs.api","review"])
        precondition(report.entries.map(\.status)==["unseen","used","used","used"])
        precondition(report.entries.map(\.calls)==[0,1,1,1])
        precondition(report.entries.map(\.last)==[nil,from,from,from])
        precondition(!String(describing:report).contains("PRIVATE"))
        print("PASS explicit commands, agent and skill aliases, nested commands, MCP normalization, duplicate copies, no raw content")
        try write(logs+"alias.jsonl",record("one",[tool("alias","Skill",["skill":NSNull(),"name":"review"])]))
        let alias=try scan()
        precondition(!alias.partial && alias.entries.first{$0.name=="review"}?.calls==2)
        try fm.removeItem(at:path(logs+"alias.jsonl"))
        for flag in ["isMeta","isCompactSummary"] {
            let synthetic=try json(["type":"user","sessionId":"one","timestamp":"2026-01-01T00:00:00Z",
                                    "cwd":cwd,"message":["role":"user","content":"/frontend:test"],flag:true])
            try write(logs+"synthetic.jsonl",synthetic)
            let explicit=try scan()
            precondition(!explicit.partial && explicit.entries.first{$0.name=="frontend:test"}?.calls==1)
        }
        try fm.removeItem(at:path(logs+"synthetic.jsonl"))
        print("PASS null skill alias fallback and exclusion of meta and summary commands")
        let limited=try ExtensionReview.scan(home:root,from:from,until:until,coverageGap:true)
        precondition(limited.partial && limited.skipped==0 && limited.sessions==3)
        precondition(limited.entries.map(\.status)==["unknown","used","used","used"])
        print("PASS an excluded interval without any recorded messages blocks negative claims without inflating skipped rows")

        let subagent=try record("one",[tool("z","Task",["subagent_type":"writer"])],"2026-01-01T23:59:59.987Z")
        let excluded=try record("out",[tool("q","Agent",["subagent_type":"writer"])],"2026-01-02T00:00:00Z")
        try write(logs+"one/subagents/agent-x.jsonl",subagent+excluded)
        let boundary=try scan()
        let writer=boundary.entries.first!
        precondition(boundary.sessions==3 && writer.calls==1)
        precondition(abs(writer.last!.timeIntervalSince(until)+0.013)<0.00001)
        let hidden=try ExtensionReview.scan(home:root,from:from,until:until,visible:{$0==from})
        precondition(hidden.entries[0].calls==0 && hidden.sessions==3)
        let narrow=try ExtensionReview.scan(home:root,from:from.addingTimeInterval(60),until:until)
        precondition(narrow.sessions==1 && narrow.entries.map(\.status)==["used","unknown","used","unknown"])
        print("PASS half-open date window, millisecond timestamps, excluded intervals and subagent evidence")

        try text(work+"/.claude/skills/github/SKILL.md","PRIVATE")
        try text(work+"/.claude/agents/w.md","---\nname: writer\n---\n")
        try text(work+"/.claude/commands/github.md","")
        try text(work+"/.claude/commands/audit.md","")
        try text(work+"/.claude/agents/unnamed.md","PRIVATE")
        try text(work+"/.mcp.json",#"{"mcpServers":{"build.jobs":{},"build_jobs":{},"unique":{}}}"#)
        try text(other+"/.claude/commands/audit.md","")
        let nested=try record("four",[tool("a","mcp__unique__a"),tool("d","mcp__local__b"),tool("e","Agent",["subagent_type":"writer"])],dir:cwd+"/inner")
        let different=try record("five",dir:path(other).path)+record("five","/audit",role:"user",dir:path(other).path)
        let sibling=try record("six",[tool("a","Skill",["name":"audit"])],dir:cwd+"-copy")
        try write(logs+"nested.jsonl",nested+different+sibling)
        let project=try scan(work)
        precondition(!project.partial && project.sessions==4)
        precondition(project.entries.count==9)
        for item in project.entries {
            switch item.name {
            case "local","unique":precondition(item.status=="used" && item.calls==1)
            case "audit":precondition(item.status=="unseen")
            case "unnamed":precondition(item.status=="unknown")
            default:precondition(item.status=="ambiguous" && item.calls==0 && item.last==nil)
            }
        }
        let second=try scan(other)
        precondition(second.sessions==1 && second.entries.count==1 && second.entries[0].calls==1)
        print("PASS project identity, descendants and sibling boundary, local MCP and ambiguous names, insufficient evidence")

        try write(logs+"foreign.jsonl",record("other",[],"invalid",dir:path(other).path))
        let isolated=try scan(work)
        precondition(!isolated.partial && isolated.skipped==0 && isolated.entries.first{$0.name=="audit"}?.status=="unseen")
        try fm.removeItem(at:path(logs+"foreign.jsonl"))
        let original=try Data(contentsOf:path(".claude.json"))
        try write(".claude.json",json(["mcpServers":["docs.api":[:]],"projects":[
            path(other).path:["mcpServers":["docs_api":[:],"otherPrivate":[:]]]]]))
        let shared=try scan()
        let services=shared.entries.filter{$0.kind=="mcp"}
        precondition(services.count==1 && services[0].name=="docs.api" && services[0].status=="ambiguous")
        precondition(services[0].calls==0 && services[0].last==nil && !shared.partial)
        precondition(!String(describing:shared).contains("otherPrivate"))
        try write(".claude.json",original)
        let unlisted=try record("one",[tool("a","mcp__otherPrivate__read")])
        try write(logs+"conflicting.jsonl",unlisted+unlisted)
        let uncertain=try scan()
        precondition(uncertain.partial && uncertain.skipped==1 && uncertain.entries.first{$0.name=="docs.api"}?.calls==0)
        precondition(!String(describing:uncertain).contains("otherPrivate"))
        try fm.removeItem(at:path(logs+"conflicting.jsonl"))
        print("PASS cross-scope shadows, anonymous id conflicts, unrelated malformed timestamps")

        let conflict=try record("one",[tool("a","Agent",["subagent_type":"writer"])])
        try write(logs+"collision.jsonl",conflict+Data("{bad}\n".utf8)+Data([0xff,10]))
        let partial=try scan()
        precondition(partial.partial && partial.skipped>=3 && partial.entries.first{$0.name=="docs.api"}?.status=="unknown")
        // Global mode keeps both the subagent call and the nested project's
        // call. Neither shares the conflicting session + tool use id.
        precondition(partial.entries.first{$0.name=="writer"}?.calls==2)
        let unsafe=try scan(work)
        precondition(unsafe.partial && unsafe.entries.first{$0.name=="audit"}?.status=="unknown")
        print("PASS conflicting tool use id, invalid JSON, invalid encoding, unaffected positive evidence")

        try fm.removeItem(at:path(logs+"collision.jsonl"))
        try text("outside.txt","PRIVATE")
        try fm.createSymbolicLink(at:path(user+"commands/link.md"),withDestinationURL:path("outside.txt"))
        try fm.linkItem(at:path("outside.txt"),to:path(user+"agents/hard.md"))
        try fm.createSymbolicLink(at:path(logs+"outside.jsonl"),withDestinationURL:path("outside.txt"))
        precondition(mkfifo(path(logs+"pipe.jsonl").path,0o600)==0)
        try write(logs+"oversize.jsonl",Data(repeating:32,count:8*1024*1024+1)+Data([10]))
        let protected=try scan()
        precondition(protected.partial && protected.skipped>=5)
        precondition(protected.entries.allSatisfy{!["link","hard","outside"].contains($0.name)})
        print("PASS symlinks, hard links, FIFO and oversized records never treated as evidence")
        try text(user+"commands/ghp_PRIVATE.md","")
        try text(user+"commands/probe.md","")
        try text(user+"agents/duplicate.md","---\nname: writer\n---\n")
        try text(user+"agents/invalid.md","---\nname: PRIVATE\n")
        let fake=try record("fake",[tool("x","Skill",["name":"probe"])],"2026-01-01T01:00:00Zinvalid")
        let quoted=try record("fake",[["type":"tool_result"],["type":"text","text":"/probe"]],role:"user")
        let direct=try record("four","  /probe arguments",role:"user")
        try write(logs+"additional.jsonl",fake+quoted+direct+direct)
        let secured=try scan()
        precondition(!String(describing:secured).contains("PRIVATE"))
        precondition(secured.entries.filter{$0.name=="writer"}.map(\.status)==["ambiguous"])
        precondition(secured.entries.first{$0.name=="probe"}?.calls==1)
        print("PASS duplicate and credential-like names, malformed metadata, invalid timestamps and slash provenance")
        try text(".claude.json",#"{"mcpServers":{"first":{},"first__extra":{},"second":{},"second_":{}}}"#)
        try write(logs+"ambiguous.jsonl",record("one",[tool("zero","mcp__first__extra__run"),tool("last","mcp__second___run")]))
        let mcp=try scan().entries.filter{$0.kind=="mcp"}
        precondition(mcp.count==4 && mcp.allSatisfy{$0.status=="ambiguous" && $0.calls==0 && $0.last==nil})
        print("PASS a separator inside an MCP identifier cannot inflate a prefix match")
        try text(".claude.json",#"{"mcpServers":{"a b":{},"a_b":{},"c_d":{},"test":{},"test__ bad":{},"other":{},"other💡x":{}}}"#)
        try write(logs+"ambiguous.jsonl",record("one",[tool("a","mcp__a_b__read"),tool("b","mcp__c/d__run")]))
        let shadowed=try scan().entries.filter{$0.kind=="mcp"}
        precondition(shadowed.map(\.status)==["ambiguous","unknown","ambiguous","ambiguous"] && shadowed.allSatisfy{$0.calls==0})
        print("PASS hidden MCP names cannot shadow configured services")
    }
}
