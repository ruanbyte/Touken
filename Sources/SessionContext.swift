import Foundation
import UsageCore

// CodeBurn 0.9.29 context-heavy session heuristic, applied only to the
// selected records. Displaying net usage never changes the evidence here.
struct SessionContext {
    struct Finding {
        let session:String, client:Int, at:Date
        let output:Int, cacheRead:Int, cacheWrite:Int?, ordinaryInput:Int?
        var lowerBound:Bool {cacheWrite == nil}
        fileprivate(set) var growth:Double?
        fileprivate let units:Int
        var weightedInput:Double {Double(units)/20}
        // For ordering only. This does not estimate recoverable tokens.
        fileprivate var rank:Int {units - 15*20*output}
        var excess:Double {Double(rank)/20}
    }
    let checked:Int, skipped:Int, unassigned:Int
    let findings:[Finding]
    // No eligible sessions is different from checking sessions and finding none.
    var matchingCount:Int? {checked>0 ? findings.count:nil}

    private static let toolOrder=Provider.quickConnections.map{String(describing:$0)}
    private struct Key:Hashable {let client:Int, session:String}
    private struct Project:Hashable {let client:Int, name:String}
    private struct Totals {
        // Keep intermediate sums exact on the portable client too.
        static let limit=9_007_199_254_740_991
        var at:Date
        var projects=Set<String>()
        var valid=true, writesKnown=true
        var total=0, read=0, write=0, output=0

        mutating func record(_ event:Event) {
            let row=event.row
            at=min(at,row.date)
            projects.insert(event.project)
            guard valid, !row.archiveTime, !row.cumulative, row.subagent != true, !row.claudeSidechain,
                  row.missing.intersection([.input,.read,.output]).isEmpty,
                  row.total>=0, row.total<=Self.limit-total,
                  row.read>=0, row.read<=row.total,
                  row.output>=0, row.output<=row.total-row.read,
                  row.write>=0, row.write<=row.total-row.read-row.output else {valid=false;return}
            total+=row.total;read+=row.read;write+=row.write;output+=row.output
            if row.missing.contains(.write) {writesKnown=false}
        }

        var units:Int? {
            guard valid else {return nil}
            // In twentieths, read counts 2, ordinary input 20 and write
            // 25. Unknown writes earn no extra 5 but stay in the residual.
            // Every part is bounded by total, so 25 * limit fits in Int64.
            let value=(total-read-output)*20 + read*2 + write*5
            return value<=Self.limit ? value:nil
        }
    }

    // Even sessions that cannot be evaluated occupy a position in the
    // timeline. A mixed session blocks comparisons in every touched project.
    private struct Start {
        let milliseconds:Double, units:Int?, finding:Int?
    }

    struct Builder {
        private var sessions=[Key:Totals](), missing=0

        mutating func record(_ event:Event) {
            guard let id=event.conversation else {missing+=1;return}
            let key=Key(client:event.client,session:id)
            sessions[key,default:Totals(at:event.row.date)].record(event)
        }

        func finish()->SessionContext {SessionContext(sessions:sessions,missing:missing)}
    }

    init(rows:[Event]) {
        var builder=Builder()
        for event in rows {builder.record(event)}
        self=builder.finish()
    }

    private init(sessions:[Key:Totals],missing:Int) {
        var results=[Finding](), timelines=[Project:[Start]](), invalid=0
        var indices=[Key:Int]()
        for (key,s) in sessions {
            guard let units=s.units else {invalid+=1;continue}
            guard units>=75_000*20, units/(25*20)>=max(s.output,1) else {continue}
            if s.writesKnown, s.projects.count==1, let name=s.projects.first, name != "-", !name.isEmpty {
                indices[key]=results.count
                timelines[Project(client:key.client,name:name)]=[]
            }
            results.append(Finding(session:key.session,client:key.client,at:s.at,
                output:s.output,cacheRead:s.read,cacheWrite:s.writesKnown ? s.write:nil,
                ordinaryInput:s.writesKnown ? s.total-s.read-s.output-s.write:nil,units:units))
        }
        // Only build histories for projects with a comparable finding.
        if !timelines.isEmpty {
            for (key,s) in sessions {
                let exact=s.projects.count==1 && s.writesKnown
                let start=Start(milliseconds:(s.at.timeIntervalSince1970*1000).rounded(),
                                units:exact ? s.units:nil,finding:indices[key])
                for name in s.projects {
                    timelines[Project(client:key.client,name:name)]?.append(start)
                }
            }
        }
        for timeline in timelines.values where timeline.count>1 {
            let starts=timeline.sorted{$0.milliseconds<$1.milliseconds}
            for i in 1..<starts.count {
                let prior=starts[i-1], current=starts[i]
                guard let index=current.finding, let base=prior.units, base>0,
                      prior.milliseconds<current.milliseconds,
                      i==1 || starts[i-2].milliseconds != prior.milliseconds,
                      i+1==starts.count || starts[i+1].milliseconds != current.milliseconds,
                      current.milliseconds-prior.milliseconds<=604_800_000 else {continue}
                results[index].growth=Double(results[index].units)/Double(base)
            }
        }
        checked=sessions.count-invalid;skipped=invalid;unassigned=missing
        findings=results.sorted {
            if $0.rank != $1.rank {return $0.rank>$1.rank}
            if $0.at != $1.at {return $0.at<$1.at}
            if $0.client != $1.client {return Self.toolOrder[$0.client]<Self.toolOrder[$1.client]}
            return $0.session<$1.session
        }
    }
}
