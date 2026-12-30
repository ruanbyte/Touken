import Foundation
import UsageCore

// Offline fixtures. Large use deliberately belongs to the last ID in lexical
// order, so ordering missing values by ID would put the wrong item first.
@main enum AnalysisOrder {
    @MainActor static func main() throws {
        let day = Date(timeIntervalSince1970:1_798_041_599)
        let span = PeriodRange(index:0,end:day)
        func event(_ key:String,_ amount:Int,_ cached:Int?) throws -> Event {
            var data:[String:Any] = ["id":key,"provider":clients[0],"scope":"sample",
                                     "project":key,"model":key,"session":key,
                                     "date":day.timeIntervalSinceReferenceDate,"total":amount,
                                     "written":0,"output":0]
            if let cached {data["cached"]=cached}
            let entry=try JSONDecoder().decode(Entry.self,from:JSONSerialization.data(withJSONObject:data))
            return Event(row:MeasureRow(entry,DisplayNames()),client:0,day:0,minute:0)
        }
        let rows = try [event("a",10,5),event("z",100,0)]
        let ranks = RankData.build(rows:rows,projects:rows,models:rows,range:span,net:false)
        let model=Model(accounts:AccountCenter(nil,detect:{_ in nil}))
        let longRows=try rows+(1...6).map {try event("extra\($0)",$0,0)}
        let longRanks=RankData.build(rows:longRows,projects:longRows,models:longRows,range:span,net:false)
        precondition(longRanks.projects.groups.count>6 && longRanks.models.groups.count>6)
        func ranking(project:Bool)->RankingDisplay {
            PreviewAnalysis(model:model,rows:longRows,isProject:project,range:span,ranks:longRanks).display
        }
        model.ui.page = .project
        model.ui.filter.project = "z"
        ranking(project:true).order = .recent
        ranking(project:true).expanded = true
        model.openUsage(.activity)
        precondition(model.ui.page == .activity)
        model.returnToList()
        precondition(model.ui.page == .project && model.ui.filter.project == "z")
        precondition(ranking(project:true).order == .recent && ranking(project:true).expanded)
        precondition(ranking(project:false).order == .total && !ranking(project:false).expanded)
        model.ui.page = .model
        ranking(project:false).order = .cache
        ranking(project:false).expanded = true
        model.openUsage(.activity)
        model.returnToList()
        precondition(model.ui.page == .model && ranking(project:false).order == .cache && ranking(project:false).expanded)
        precondition(ranking(project:true).order == .recent)
        // The activity link drills into this row, independent of the current
        // selection, while retaining the other dimensions and the return path.
        model.ui.filter.client = 0
        model.ui.filter.model = "z"
        RankKind.model.openRecords("a",model:model)
        precondition(model.ui.page == .activity && model.ui.filter.model == "a")
        precondition(model.ui.filter.project == "z" && model.ui.filter.client == 0)
        model.returnToList()
        precondition(model.ui.page == .model && model.ui.filter.model == "z")
        precondition(ranking(project:false).order == .cache && ranking(project:false).expanded)
        model.ui.page = .project
        RankKind.project.openRecords("a",model:model)
        precondition(model.ui.page == .activity && model.ui.filter.project == "a")
        precondition(model.ui.filter.model == "z" && model.ui.filter.client == 0)
        model.returnToList()
        precondition(model.ui.page == .project && model.ui.filter.project == "z")
        precondition(ranking(project:true).order == .recent && ranking(project:true).expanded)
        model.ui.discardSensitive()
        precondition(!ranking(project:true).expanded && !ranking(project:false).expanded)
        print("PASS independent project/model sorting and expansion on view recreation, drill return and privacy reset")
        let empty = UsageSum([],net:false)
        var zero=empty
        zero.add(0)
        var unknown=empty
        unknown.add(nil)
        for list in [ranks.projects,ranks.models] {
            func order(_ choice:UsageOrder,_ base:[String:UsageSum])->UsageOrder {
                choice.resolved(list.groups,baseline:base,totals:\.totals,latest:\.latest)
            }
            for previous in [[:],["other":zero],["a":unknown],["z":empty]] {
                let actual=order(.growth,previous)
                precondition(actual == .total)
                let shown=actual.sorted(list.groups,baseline:previous,totals:\.totals,latest:\.latest)
                precondition(shown.first?.id=="z")
            }
            let matched=["a":zero]
            precondition(order(.growth,matched) == .growth)
            let shown=UsageOrder.growth.sorted(list.groups,baseline:matched,totals:\.totals,latest:\.latest)
            precondition(shown.first?.id=="a" && order(.cache,[:]) == .cache)
            precondition(order(.recent,[:]) == .recent && order(.perEvent,[:]) == .perEvent)
        }
        let sessions=try SessionLedger(rows,net:false)
        precondition(!sessions.canCompare(to:["other":zero]))
        precondition(sessions.canCompare(to:[sessions.groups[0].id:zero]))
        let missing=try SessionLedger([event("a",10,nil)],net:true)
        for choice in [UsageOrder.perEvent,.cache,.growth] {
            let actual=choice.resolved(missing.groups,baseline:[missing.groups[0].id:zero],totals:\.totals,latest:\.latest)
            precondition(actual == .total)
        }
        print("PASS project/model/session fallback, real zero vs missing, preserved valid rankings")
    }
}
