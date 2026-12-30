import Foundation

// A population is built only from the current selection. A model, date or
// project filter can remove one call from a turn. TurnSelection rejects that
// fragment before it can be mistaken for a single-model observation.
struct CohortAnalysis {
    enum Metric:String,CaseIterable {case input,output,context}
    struct Distribution {
        let count:Int
        let min:Double, median:Double, p90:Double, max:Double, mean:Double

        fileprivate static func percentile(_ sorted:[Double],_ percent:Int)->Double {
            // Match the portable formula. Rounding the index itself can
            // move an entire set of equal prices across a bucket edge.
            let pos=(sorted.count-1)*percent, i=pos/100, fraction=pos%100
            if fraction==0 {return sorted[i]}
            return sorted[i]+(sorted[i+1]-sorted[i])*(Double(fraction)/100)
        }
        fileprivate init?(sorted:[Double]) {
            guard let first=sorted.first,let last=sorted.last else {return nil}
            count=sorted.count;min=first;max=last
            median=Self.percentile(sorted,50)
            p90=Self.percentile(sorted,90)
            mean=sorted.reduce(0,+)/Double(count)
        }
    }
    struct Histogram {
        // Edges separate adjacent buckets, with no upper bound on the last.
        let edges:[Double], counts:[Int]
        init(sorted:[Double]) {
            guard !sorted.isEmpty else {edges=[];counts=[];return}
            let top=Distribution.percentile(sorted,95)
            guard top>0 else {edges=[];counts=[sorted.count];return}
            let boundaries=(1..<8).map{top*Double($0)/8}
            var buckets=Array(repeating:0,count:8), index=0
            for amount in sorted {
                while index<boundaries.count && amount>=boundaries[index] {index+=1}
                buckets[index]+=1
            }
            edges=boundaries;counts=buckets
        }
    }
    struct Sample:Identifiable {
        let group:TurnSelection.Group, start:Date
        let model:String, project:String, client:Int, ordinal:Int, tokens:Int
        let input:Int?, output:Int?, context:Int?, cost:Double?
        var multipleProjects:Bool { group.rows.contains{$0.row.primaryCall==true && $0.project != project} }
        var id:TurnSelection.Key {group.id}
        var task:String {group.task}
        var retries:Int {group.retries}
        var failures:Int {group.failures}
        fileprivate func volume(_ metric:Metric)->Int? {
            switch metric {
            case .input:input
            case .output:output
            case .context:context
            }
        }
    }
    struct Side {
        let model:String, samples:[Sample]
        let sessions:Int, retries:Int, retriedTurns:Int, failures:Int
        let cost:Distribution?, tokens:Distribution?, input:Distribution?, output:Distribution?, context:Distribution?
        let histogram:Histogram
        var turns:Int {samples.count}
        var pricedTurns:Int {cost?.count ?? 0}
        var unpriced:Int {turns-pricedTurns}
        var retryRate:Double? {turns==0 ? nil:Double(retriedTurns)/Double(turns)}
        var noRetryRate:Double? {turns==0 ? nil:Double(turns-retriedTurns)/Double(turns)}

        init(_ name:String,_ values:[Sample]) {
            model=name;samples=values
            sessions=Set(values.map{$0.id.session}).count
            retries=values.reduce(0){$0+$1.retries}
            failures=values.reduce(0){$0+$1.failures}
            retriedTurns=values.reduce(0){$0+($1.retries>0 ? 1:0)}
            let prices=values.compactMap(\.cost).sorted()
            histogram=Histogram(sorted:prices)
            cost=Distribution(sorted:prices)
            tokens=Distribution(sorted:values.map{Double($0.tokens)}.sorted())
            func stats(_ metric:Metric)->Distribution? {
                Distribution(sorted:values.compactMap{$0.volume(metric).map(Double.init)}.sorted())
            }
            input=stats(.input);output=stats(.output);context=stats(.context)
        }
    }
    struct Comparison {
        let left:Side, right:Side
        let excluded:[String:Int], unassigned:Int
        let mixedCost:Double?, mixedPricedTurns:Int
    }

    private struct Candidate {
        let model:String, task:String, edit:Bool
        // Only the regular comparison needs the selected display amount.
        // Keep gross evidence for an edit even when net usage is unknown.
        let measurable:Bool
        let sample:Sample?
    }
    private let candidates:[Candidate]
    private struct Mixed {
        let task:String, edit:Bool, cost:Double?
    }
    private let mixed:[Mixed]

    // The mixed amount describes only the selected kind of work. There is no
    // single model to apply an A/B token range to, so stop before that step.
    private static func account(_ rows:[Mixed],task:String?,edits:Bool,counts:inout [String:Int])->(Double?,Int) {
        var sum=0.0, known=0, included=0
        for row in rows {
            if let task,row.task != task {
                counts[row.task=="other" ? "unclassified":"otherTask",default:0]+=1
                continue
            }
            if edits && !row.edit {counts["noEdit",default:0]+=1;continue}
            included+=1
            if let cost=row.cost {known+=1;sum+=cost}
        }
        counts["mixed"]=included
        return (known>0 && known==included ? sum:nil,known)
    }
    // Each reader lifetime has its own revocable grant. Check all grants,
    // including those of incomplete turns, once each on every UI refresh.
    private let permissions:[TurnPermission]
    private let available:[String], categories:[String]
    let adviceModelKeys:[String:String]
    private let skipped:[String:Int], noTurn:Int, mixedValue:Double?, mixedKnown:Int
    let net:Bool, currency:String?
    var authorized:Bool {permissions.allSatisfy(\.active)}
    var adviceSamples:[Sample] {authorized ? candidates.filter(\.edit).compactMap(\.sample):[]}
    var models:[String] {authorized ? available:[]}
    var tasks:[String] {authorized ? categories:[]}
    var excluded:[String:Int] {authorized ? skipped:[:]}
    var unassigned:Int {authorized ? noTurn:0}
    var mixedCost:Double? {authorized ? mixedValue:nil}
    var mixedPricedTurns:Int {authorized ? mixedKnown:0}

    init(rows:[Event],net:Bool,pricing:LocalPricing?) {
        self.net=net
        currency=pricing?.currency
        var keys=Set<TurnSelection.Key>(), grants=[ObjectIdentifier:TurnPermission](), unassigned=0
        for row in rows {
            if let permit=row.row.analysisPermission {grants[ObjectIdentifier(permit)]=permit}
            guard let session=row.session, let note=row.row.turnEvidence else {unassigned+=1;continue}
            keys.insert(.init(session:session,ordinal:note.turn))
        }
        permissions=Array(grants.values);noTurn=unassigned
        let turns=TurnSelection(rows,net:net), numbers=turns.ordinals
        var counts=["partial":keys.count-turns.groups.count,"archiveTime":0,"cumulative":0,"call":0,"unknown":0,
                    "mixed":0,"unclassified":0,"otherTask":0,"noEdit":0,"otherModel":0,"detail":0,"missingVolume":0,"outside":0]
        var observations=[Candidate](), mixedRows=[Mixed]()
        for group in turns.groups {
            if Task.isCancelled {break}
            let entries=group.rows
            if entries.contains(where:{$0.row.archiveTime}) {counts["archiveTime",default:0]+=1;continue}
            if entries.contains(where:{$0.row.cumulative}) {counts["cumulative",default:0]+=1;continue}
            let primary=entries.filter{$0.row.primaryCall==true}
            guard let first=primary.min(by:{$0.row.date<$1.row.date}),entries.allSatisfy({ item in
                guard let call=item.row.primaryCall,let note=item.row.turnEvidence else {return false}
                return call != note.auxiliary
            }) else {counts["call",default:0]+=1;continue}
            guard primary.allSatisfy({!$0.model.isEmpty && $0.model != "—" && !$0.row.modelIsSelection}) else {
                counts["unknown",default:0]+=1;continue
            }
            let edit = !group.sequenceMissing && group.sequence?.split(separator:",").contains("write:success")==true
            guard primary.allSatisfy({$0.model==first.model}) else {
                mixedRows.append(Mixed(task:group.task,edit:edit,cost:pricing?.value(entries).equivalent))
                continue
            }
            guard group.task != "other" else {counts["unclassified",default:0]+=1;continue}
            // A different model's advisor line belongs neither to this
            // model's cost nor its input volume. Keep it in the drill-down.
            let own=entries.filter{$0.model==first.model}
            let usage=UsageSum(own,net:net)
            var sample:Sample?
            if usage.complete || edit,let ordinal=numbers[group.id] {
                let input=own.allSatisfy{$0.row.missing.isEmpty} ? own.reduce(0){$0+$1.row.input}:nil
                let output=own.contains{$0.row.missing.contains(.output)} ? nil:own.reduce(0){$0+$1.row.output}
                let context=input.map{n in own.reduce(n){$0+$1.row.read}}
                sample=Sample(group:group,start:first.row.date,model:first.model,project:first.project,client:first.client,
                              ordinal:ordinal,tokens:usage.complete ? usage.total:UsageSum(own,net:false).total,
                              input:input,output:output,context:context,
                              cost:pricing?.value(own).equivalent)
            }
            observations.append(Candidate(model:first.model,task:group.task,edit:edit,measurable:usage.complete,sample:sample))
        }
        if Task.isCancelled || !permissions.allSatisfy(\.active) {observations.removeAll();mixedRows.removeAll()}
        available=Set(observations.map(\.model)).sorted()
        adviceModelKeys=Dictionary(uniqueKeysWithValues:available.compactMap { name in
            LocalPricing.canonicalModel(name,in:pricing).map{(name,$0)}
        })
        categories=Set(observations.map(\.task)).sorted()
        candidates=observations
        mixed=mixedRows
        (mixedValue,mixedKnown)=Self.account(mixedRows,task:nil,edits:false,counts:&counts)
        skipped=counts
    }

    func compare(_ a:String,_ b:String,task:String?=nil,edits:Bool=false,metric:Metric = .output,
                 minimum:Int?=nil,maximum:Int?=nil)->Comparison? {
        guard authorized,!a.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !b.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,a != b,
              (minimum ?? 0)>=0,(maximum ?? Int.max)>=(minimum ?? 0) else {return nil}
        if let task,task=="other" || TurnSelection.Group.labels[task]==nil {return nil}
        var exclusions=skipped,left=[Sample](),right=[Sample]()
        for row in candidates {
            if Task.isCancelled {return nil}
            if let task,row.task != task {exclusions["otherTask",default:0]+=1;continue}
            if edits && !row.edit {exclusions["noEdit",default:0]+=1;continue}
            if row.model != a && row.model != b {exclusions["otherModel",default:0]+=1;continue}
            guard row.measurable,let sample=row.sample else {exclusions["detail",default:0]+=1;continue}
            if minimum != nil || maximum != nil {
                guard let n=sample.volume(metric) else {exclusions["missingVolume",default:0]+=1;continue}
                if n<(minimum ?? 0) || n>(maximum ?? Int.max) {exclusions["outside",default:0]+=1;continue}
            }
            if row.model==a {left.append(sample)} else {right.append(sample)}
        }
        let (amount,priced)=Self.account(mixed,task:task,edits:edits,counts:&exclusions)
        let result=Comparison(left:Side(a,left),right:Side(b,right),excluded:exclusions,
                              unassigned:noTurn,mixedCost:amount,mixedPricedTurns:priced)
        return authorized ? result:nil
    }
}
