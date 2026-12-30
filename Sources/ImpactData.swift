import Foundation

extension RankInspection {
    func choice<Row:Identifiable>(_ rows:[Row], byProject:Bool) -> Row? where Row.ID == String {
        let key = byProject ? project : engine
        return rows.first { $0.id == key } ?? rows.first
    }
}

extension UsageAttribution {
    func singleModelChart(_ changes:[AttributionChange]) -> Bool {
        showsSessions && changes.count == 1 && !projects.isEmpty
    }
}

// Inspection never changes the denominator of the chart above. It only
// narrows the explanation below it and the records opened from there.
struct ImpactFocus:Hashable {
    let project,engine:String?
    let byModel:Bool
    func accepts(_ e:Event)->Bool {
        (project == nil || project == e.project) && (engine == nil || engine == e.model)
    }
    static func resolve(model:Model,query:PreviewQuery,isProject:Bool)->Self {
        let view = (isProject ? model.ui.projectRanking : model.ui.modelRanking).inspection
        let data = query.attribution, scope = query.key.scope
        var project = scope.project, engine = scope.model
        if !view.table {
            if isProject,let row = view.choice(data.projects,byProject:true) {
                project = row.id
                if !data.showsSessions,let key = view.engine,row.models[key] != nil { engine = key }
            } else if !isProject {
                let comparison = query.attributionComparison(model)
                let changes = data.changes(comparison)
                if data.singleModelChart(changes) {
                    engine = data.models.first?.id
                    project = data.projects.count == 1 ? data.projects.first?.id :
                        view.choice(data.projectChanges(comparison),byProject:true)?.id
                } else if let row = view.choice(changes,byProject:false) {
                    engine = row.id
                }
            }
        }
        return Self(project:project,engine:engine,byModel:isProject)
    }
}

struct ImpactData {
    let current,measured:UsageSum
    let baseline:UsageSum?
    let sessions,drivers:[AttributionChange]
    let coverage:[ToolCoverage]
    let median:Double?
    struct Activity {
        let client:Int,date:Date,archive:Bool
    }
    let sessionActivity:[String:Activity]
    let sessionValues:[Int]
    static let bandLabels = ["<1K","1K–10K","10K–100K","100K–1M","≥1M"]
    let bands:[Int]
    let timed:Bool

    // The calendar query already applied all filters to the current rows.
    // The prior period uses the translated clock window and the same facets.
    private struct Side {
        var total = UsageSum([],net:false)
        var drivers = [String:UsageSum]()
        var sessions = [String:UsageSum]()
        mutating func add(_ e:Event,byModel:Bool,amount:Int?) {
            total.add(amount)
            drivers[byModel ? e.model : e.project,default:UsageSum([],net:false)].add(amount)
            if let id = e.conversation { sessions[id,default:UsageSum([],net:false)].add(amount) }
        }
    }

    init(query:PreviewQuery,focus:ImpactFocus,comparison:PeriodComparison?,snapshot:Snapshot) throws {
        let useTime = comparison?.timed != nil
        var now = Side(), old = Side(), exact = Side(), previous = Side()
        var tools = [Int:ToolCoverage](), activity = [String:Activity]()
        func note(_ event:Event) {
            guard let id=event.conversation else {return}
            if let old=activity[id],old.date>=event.row.date {return}
            activity[id]=Activity(client:event.client,date:event.row.date,archive:event.row.archiveTime)
        }
        for e in query.rows {
            try Task.checkCancellation()
            guard focus.accepts(e) else { continue }
            let n = e.amount(net:query.key.net)
            now.add(e,byModel:focus.byModel,amount:n)
            if useTime && !e.row.archiveTime { exact.add(e,byModel:focus.byModel,amount:n) }
            note(e)
            tools[e.client,default:ToolCoverage(id:e.client)].record(e)
        }
        if let c = comparison,c.totals.count > 0 {
            let scope = query.key.scope.replacingTimeBounds(c.prior.bounds)
            for e in PeriodComparison.candidates(c.prior,in:snapshot) {
                try Task.checkCancellation()
                guard c.prior.includes(e.row.date),scope.contains(e),focus.accepts(e) else { continue }
                let n = e.amount(net:query.key.net)
                let row=scope.presenting(e)
                old.add(row,byModel:focus.byModel,amount:n)
                if useTime && !e.row.archiveTime { previous.add(row,byModel:focus.byModel,amount:n) }
                note(row)
            }
        }
        current = now.total
        timed = useTime
        measured = useTime ? exact.total : current
        let base = useTime ? previous.total : old.total
        baseline = base.count > 0 ? base : nil
        coverage = tools.values.sorted { $0.id < $1.id }
        drivers = AttributionChange.rows(now.drivers,old.drivers,byChange:true,
            timed:useTime ? (exact.drivers,previous.drivers) : nil)
        try Task.checkCancellation()
        sessions = AttributionChange.rows(now.sessions,old.sessions,byChange:true,
            timed:useTime ? (exact.sessions,previous.sessions) : nil)
        sessionActivity = activity
        let values = now.sessions.values.compactMap { $0.complete ? $0.total : nil }.sorted()
        sessionValues = values
        var counts = Array(repeating:0,count:Self.bandLabels.count)
        for n in values {
            let i = n < 1_000 ? 0 : n < 10_000 ? 1 : n < 100_000 ? 2 : n < 1_000_000 ? 3 : 4
            counts[i] += 1
        }
        bands = counts
        if values.isEmpty { median = nil }
        else { median = Double(values[(values.count-1)/2])/2 + Double(values[values.count/2])/2 }
    }
}
