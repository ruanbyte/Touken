import Foundation

// Historical comparisons for a reversible trial. A successful write and a
// lack of observed retries do not establish task completion or quality.
struct ModelAdvice {
    struct Side:Equatable {
        let model:String
        let turns:Int, sessions:Int, priced:Int, clean:Int
        let average:Double?, context:Double?, last:Date
        fileprivate var cleanRate:Double {Double(clean)/Double(turns)}

        fileprivate init(_ model:String,_ samples:[CohortAnalysis.Sample]) {
            self.model=model
            turns=samples.count
            sessions=Set(samples.map{$0.id.session}).count
            clean=samples.filter{$0.retries==0 && $0.failures==0}.count
            last=samples.map(\.start).max()!
            let prices=samples.compactMap(\.cost).sorted()
            priced=prices.count
            let mean=prices.reduce(0,+)/Double(turns)
            average=priced==turns && mean.isFinite ? mean:nil
            let volumes=samples.compactMap(\.context).sorted()
            context=volumes.count==turns ?
                (Double(volumes[(turns-1)/2])+Double(volumes[turns/2]))/2:nil
        }

        fileprivate static func moreCommon(_ a:Self,_ b:Self)->Bool {
            if a.turns != b.turns {return a.turns>b.turns}
            if a.average != b.average {return (a.average ?? -1)>(b.average ?? -1)}
            return a.model.utf8.lexicographicallyPrecedes(b.model.utf8)
        }
    }

    struct Entry:Equatable {
        let project:String, client:Int, task:String
        let current:Side, candidate:Side, status:String
        let difference:Double?

        // Gates run in this order. Among alternatives prefer one that
        // passed more gates before comparing price and observed reliability.
        private static let order=["incomplete","small","stale","price","volume","cost","reliability","trial"]
        fileprivate init(_ key:Group,_ current:Side,_ candidate:Side,partial:Bool,cutoff:Date) {
            project=key.project;client=key.client;task=key.task
            self.current=current;self.candidate=candidate
            if let a=current.average,let b=candidate.average,a>0,(b/a).isFinite {difference=1-b/a}
            else {difference=nil}
            if partial {status="incomplete"}
            else if min(current.turns,candidate.turns)<30 || min(current.sessions,candidate.sessions)<3 {status="small"}
            else if min(current.last,candidate.last)<cutoff {status="stale"}
            else if difference==nil {status="price"}
            else if let a=current.context,let b=candidate.context,min(a,b)*2>=max(a,b) {
                let tolerance=key.task=="fix" ? 0.0:0.03
                if difference!<0.4-1e-12 {status="cost"}
                else if candidate.cleanRate+tolerance+1e-12<current.cleanRate {status="reliability"}
                else {status="trial"}
            } else {status="volume"}
        }

        fileprivate static func preferred(_ a:Self,_ b:Self)->Bool {
            if a.status != b.status {return order.firstIndex(of:a.status)!>order.firstIndex(of:b.status)!}
            if a.difference != b.difference {return (a.difference ?? -.infinity)>(b.difference ?? -.infinity)}
            if a.client != b.client {return a.client<b.client}
            if a.project != b.project {return a.project.utf8.lexicographicallyPrecedes(b.project.utf8)}
            if a.task != b.task {return a.task.utf8.lexicographicallyPrecedes(b.task.utf8)}
            if a.candidate.cleanRate != b.candidate.cleanRate {return a.candidate.cleanRate>b.candidate.cleanRate}
            return a.candidate.model.utf8.lexicographicallyPrecedes(b.candidate.model.utf8)
        }
    }

    fileprivate struct Group:Hashable {
        let client:Int, project:String, task:String
    }
    private typealias Sample=CohortAnalysis.Sample
    private let data:CohortAnalysis
    let selectedModel:String?
    private let results:[Entry], rejected:Int
    private let evidence:[Group:[String:[Sample]]]
    var entries:[Entry] {data.authorized ? results:[]}
    var skipped:Int {data.authorized ? rejected:0}

    func samples(for entry:Entry,model:String)->[CohortAnalysis.Sample] {
        guard data.authorized,results.contains(entry) else {return []}
        let key=Group(client:entry.client,project:entry.project,task:entry.task)
        return evidence[key]?[model] ?? []
    }

    init(_ data:CohortAnalysis,incomplete:Bool=false,now:Date=Date(),incompleteClients:Set<Int>=[],selectedModel:String?=nil) {
        self.data=data
        self.selectedModel=selectedModel
        var groups=[Group:[String:[Sample]]](), invalid=0
        let unknown:Set<String>=["","-","—","(unknown)","unknown","未知项目","未识别项目","无项目","未归类","未指定项目","No project","Unassigned","Unknown project"]
        for sample in data.adviceSamples {
            if Task.isCancelled {break}
            // A user grouping can merge unrelated repositories under one
            // name. Auxiliary charges from a different model also preclude
            // attributing a full turn to the model under consideration.
            guard TurnPermission.supports(sample.client),data.adviceModelKeys[sample.model] != nil,
                  !unknown.contains(sample.project.trimmingCharacters(in:.whitespacesAndNewlines)),
                  sample.group.rows.allSatisfy({e in
                      e.client==sample.client && e.project==sample.project && e.row.displayGroup==nil &&
                      e.model==sample.model && e.row.subagent != true && !e.row.claudeSidechain && e.row.date<=now
                  }) else {invalid+=1;continue}
            let key=Group(client:sample.client,project:sample.project,task:sample.task)
            groups[key,default:[:]][sample.model,default:[]].append(sample)
        }
        var pairs=[Entry](), accepted=[Group:[String:[Sample]]]()
        let cutoff=now.addingTimeInterval(-14*86400)
        for (key,models) in groups where models.count>=2 {
            if Task.isCancelled {break}
            let sides=models.map{Side($0.key,$0.value)}.sorted(by:Side.moreCommon)
            let partial=incomplete || incompleteClients.contains(key.client)
            // A widened project scope supplies alternatives only. Never
            // substitute a different baseline or a task the selection lacks.
            guard let current=sides.first(where:{selectedModel == nil || $0.model == selectedModel}) else {continue}
            let options=sides.lazy.filter {
                data.adviceModelKeys[$0.model] != data.adviceModelKeys[current.model]
            }.map {Entry(key,current,$0,partial:partial,cutoff:cutoff)}
            guard let best=options.min(by:Entry.preferred) else {continue}
            pairs.append(best)
            accepted[key]=[current.model:models[current.model]!,best.candidate.model:models[best.candidate.model]!]
        }
        let valid=data.authorized && !Task.isCancelled
        rejected=valid ? invalid:0
        results=valid ? pairs.sorted(by:Entry.preferred):[]
        evidence=valid ? accepted:[:]
    }
}
