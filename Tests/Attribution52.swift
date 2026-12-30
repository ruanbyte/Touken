import AppKit
import SwiftUI
import UsageCore

// All amounts are synthetic. TOUKEN_ATTRIBUTION_UI=1 also exercises the
// production links with AXPress targeted exclusively at this test process.
@main @MainActor enum Attribution52 {
    // Only the parent fixture is queried. AXHelp supplies the native tooltip
    // and AXDescription/Title/Value cover the SwiftUI accessibility labels.
    static func inspectWindow() {
        let app = AXUIElementCreateApplication(getppid())
        var labels = [String](), help = [String](), ids = Set<String>()
        func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e,key as CFString,&result) == .success else { return nil }
            return result
        }
        func frame(_ e:AXUIElement) -> CGRect? {
            var origin=CGPoint.zero,size=CGSize.zero
            guard let p=value(e,"AXPosition"),let s=value(e,"AXSize"),
                  AXValueGetValue(p as! AXValue,.cgPoint,&origin), AXValueGetValue(s as! AXValue,.cgSize,&size)
            else {return nil}
            return CGRect(origin:origin,size:size)
        }
        var status:CGRect?
        func walk(_ e: AXUIElement) {
            if (value(e,"AXIdentifier") as? String)=="dashboard.status" {status=frame(e)}
            for key in ["AXTitle","AXDescription","AXValue","AXHelp","AXIdentifier","AXRoleDescription"] {
                guard let text = value(e,key) as? String, !text.isEmpty else { continue }
                if key == "AXHelp" { help.append(text) }
                else if key == "AXIdentifier" { ids.insert(text) }
                else { labels.append(text) }
            }
            for child in value(e,"AXChildren") as? [AXUIElement] ?? [] { walk(child) }
        }
        let windows=value(app,"AXWindows") as? [AXUIElement] ?? []
        for window in windows { walk(window) }
        guard let status,windows.contains(where:{frame($0)?.contains(status)==true}) else {
            print("FAIL clipped footer",status as Any,windows.compactMap(frame));exit(1)
        }
        let all = (labels + help + Array(ids)).joined(separator:"\n")
        let expected = CommandLine.arguments[2], alias = CommandLine.arguments[3]
        guard !help.isEmpty, !labels.isEmpty, ids.contains(expected) else {
            print("FAIL AX target", expected, labels.count, help.count, ids.sorted()); exit(1)
        }
        if !alias.isEmpty {
            for name in ["Quartz", "Clover", "Workspace Canary"] where all.contains(name) {
                print("FAIL project name in private label, tooltip or identifier",expected); exit(1)
            }
            if expected == "attribution.project.1" {
                guard labels.contains(where: { $0.contains(alias) }), help.contains(where: { $0.contains(alias) }) else {
                    print("FAIL missing privacy alias in visible project and tooltip"); exit(1)
                }
            }
        } else if expected == "attribution.project.1" {
            guard labels.contains(where: { $0.contains("Quartz") }), help.contains(where: { $0.contains("Quartz") }) else {
                print("FAIL positive control, project not found in visible label and tooltip"); exit(1)
            }
        }
        if expected == "attribution.session.0", ids.contains("attribution.model.0") {
            print("FAIL repeated model chart"); exit(1)
        }
        print("PASS AX",expected,"labels",labels.count,"tooltips",help.count,"private",!alias.isEmpty)
        exit(0)
    }

    static func checkWindow(_ identifier: String, _ model: Model) async throws {
        let task = Process()
        task.executableURL = Bundle.main.executableURL
        task.arguments = ["--attribution-window",identifier,model.privacy ? model.name("p2") : ""]
        try task.run()
        for _ in 0..<200 where task.isRunning { try await Task.sleep(for:.milliseconds(50)) }
        if task.isRunning { task.terminate(); throw CocoaError(.validationMissingMandatoryProperty) }
        guard task.terminationStatus == 0 else { throw CocoaError(.validationMissingMandatoryProperty) }
    }

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--attribution-window" { inspectWindow() }
        let interactive = ProcessInfo.processInfo.environment["TOUKEN_ATTRIBUTION_UI"] == "1"
        if interactive { NSApplication.shared.setActivationPolicy(.accessory) }
        Task { @MainActor in
            do { try await run(interactive); exit(0) }
            catch { print("FAIL Attribution52", error); exit(1) }
        }
        if interactive { NSApp.run() } else { dispatchMain() }
    }

    static func run(_ interactive: Bool) async throws {
        let accounts = AccountCenter(nil, detect: { _ in nil }, login: { _,_,_ in fatalError() }, fetch: { _,_ in fatalError() })
        let model = Model(accounts: accounts)
        let ui = model.ui
        ui.reduce = true
        ui.net = true
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 16))!
        var readings = clients.map { Reading(tool: $0, files: 1) }
        let names = DisplayNames()
        func add(_ day: Int, _ project: String, _ engine: String?, _ total: Int, output: Int = 0,
                 session: String? = nil, cached: Int? = 0, archive: Bool = false) throws {
            let id = "row-\(readings[0].events)"
            let date = now.addingTimeInterval(-Double(day * 86400 + 60 * (readings[0].events + 1)))
            var raw: [String: Any] = ["id": id, "provider": clients[0], "scope": "sample", "project": project,
                "date": date.timeIntervalSinceReferenceDate, "total": total + (cached ?? 0), "written": 0,
                "session": session ?? id, "output": output]
            if let cached { raw["cached"] = cached }
            if let engine { raw["model"] = engine }
            let entry = try JSONDecoder().decode(Entry.self, from: JSONSerialization.data(withJSONObject: raw))
            readings[0].rows.append(MeasureRow(entry, names, archiveTime: archive))
            readings[0].total += entry.total
        }
        func query() throws -> PreviewQuery {
            try PreviewQuery(key: QueryKey(model), snapshot: model.snapshot, offset: model.offset, report: nil, names: model.visibleNames)
        }
        let engines = ["Astra", "Opus", "Sonnet"]
        let projects = ["p1", "p2", "p3"]
        let previous = [[3050,350,650], [450,500,330], [600,150,420]]
        let current = [[2800,400,600], [400,1800,300], [600,200,400]]
        let outputs = [[200,150,150], [50,650,100], [50,100,100]]
        for p in projects.indices {
            for m in engines.indices {
                try add(1, projects[p], engines[m], previous[p][m] * 1000,
                        output: p == 0 && m == 0 ? 150_000 : 100_000, cached: 5_500_000)
                let split = p == 1 && m == 1
                try add(0, projects[p], engines[m], current[p][m] * 1000 - (split ? 150_000 : 0),
                        output: outputs[p][m] * 1000, session: m == 1 ? "multi-project" : nil, cached: 4_620_000)
                if split { try add(0, "p2", "Opus", 150_000, session: "second", cached: 4_620_000) }
            }
        }
        var snapshot = Snapshot(readings, now: now)
        snapshot.names = ["p1": "Workspace Canary", "p2": "Quartz", "p3": "Clover"]
        model.snapshot = snapshot
        model.range(0)
        let original = try query()
        let comparison = original.visibleComparison(model)!
        let data = original.attribution
        let changes = data.changes(comparison)
        precondition(original.count.total == 7_500_000 && comparison.totals.amount.value == 6_500_000)
        precondition(original.ranks.totals.inputWithWrite.value == 5_950_000 && original.ranks.totals.output.value == 1_550_000)
        precondition(comparison.totals.inputWithWrite.value == 5_550_000 && comparison.totals.output.value == 950_000)
        precondition(original.ranks.totals.read.value == 46_200_000 && comparison.totals.read.value == 49_500_000)
        precondition(changes.map(\.id) == ["Opus","Astra","Sonnet"])
        precondition(changes.compactMap(\.delta) == [1_400_000,-300_000,-100_000])
        precondition(changes.compactMap(\.delta).reduce(0,+) == 1_000_000)
        precondition(changes[0].rate == "+140%" && AttributionChange.rate(now: 8_990_000, before: 1_430_000) == "529%")
        let axis = AttributionAxis(changes)
        precondition(axis.position(-300_000) < axis.zero && axis.zero < axis.position(1_400_000))
        precondition(abs((axis.position(1_400_000) - axis.zero) / (axis.zero - axis.position(-100_000)) - 14) < 0.000001)
        let job = data.projects[1]
        precondition(job.id == "p2" && job.totals.amount.value == 2_500_000 && job.topModel(incomplete: false) == "Opus")
        let slots = data.legend()
        precondition(slots == engines.map(UsageAttribution.Slot.model))
        for (i, project) in data.projects.enumerated() {
            let parts = project.segments(slots, incomplete: false)
            precondition(parts == current[i].map { $0 * 1000 })
            let item = project.changes(comparison).first { $0.id == "Opus" }!
            precondition(item.delta == (i == 1 ? 1_300_000 : 50_000))
            precondition(project.segments(slots, incomplete: true).isEmpty)
        }
        let opus = job.changes(comparison)[0]
        precondition(opus.id == "Opus" && opus.now?.total == 1_800_000 && opus.before?.total == 500_000)
        precondition(job.models["Opus"]!.total * 100 / job.denominator(incomplete: false)! == 72)
        print("PASS 6.50M → 7.50M, Opus +1.40M, Quartz 72% / +1.30M, raw sum and common axis")

        func impact(_ q:PreviewQuery,_ project:Bool) throws -> ImpactData {
            let focus=ImpactFocus.resolve(model:model,query:q,isProject:project)
            return try ImpactData(query:q,focus:focus,comparison:q.attributionComparison(model),snapshot:model.snapshot)
        }
        let modelImpact = try impact(original,false)
        precondition(modelImpact.current.total == 2_400_000 && modelImpact.baseline?.total == 1_000_000)
        precondition(modelImpact.drivers.first?.delta == 1_300_000 && modelImpact.sessionValues == [150_000,2_250_000])
        ui.projectRanking.inspection.inspect(project:"p2")
        let projectImpact = try impact(original,true)
        precondition(projectImpact.current.total == 2_500_000 && projectImpact.baseline?.total == 1_280_000)
        precondition(projectImpact.drivers.first?.id == "Opus" && projectImpact.drivers.first?.delta == 1_300_000)
        ui.projectRanking.inspection.engine = "Opus"
        let intersection = try impact(original,true)
        precondition(intersection.current.total == 1_800_000 && intersection.baseline?.total == 500_000)
        precondition(intersection.median == 900_000 && intersection.coverage.first?.count == 2)
        ui.projectRanking.inspection = RankInspection()
        print("PASS inspected model, project and intersection use distinct totals, drivers, median and coverage")

        for hidden in [false, true] {
            model.privacy = hidden
            ui.page = .model
            ui.filter.client = 0
            let origin = ui.filter
            let q = try query()
            for isProject in [false, true] {
                ui.page = isProject ? .project : .model
                let f = ImpactFocus.resolve(model:model,query:q,isProject:isProject)
                let item = try impact(q,isProject).drivers[0]
                model.openUsage(.activity, project:isProject ? f.project : item.id, engine:isProject ? item.id : f.engine)
                let detail = try query()
                precondition(detail.count == item.now && detail.matches.count == item.now?.count)
                model.returnToList()
                precondition(ui.filter == origin && ui.page == (isProject ? .project : .model))
            }
            ui.page = .model
            q.attribution.inspectProjects(for: "Opus", comparison: q.visibleComparison(model), model: model)
            precondition(ui.page == .project && ui.filter == origin)
            let choice = ui.projectRanking.inspection
            precondition(choice.engine == "Opus" && choice.project == "p2")
            let mix = try query()
            precondition(mix.attribution.projects[1].segments(slots, incomplete: false) == [400_000,1_800_000,300_000])
            let peak = intersection.sessions.first { $0.now?.total == 1_650_000 }!
            model.viewSessionRecords(peak.id,title:sessionTag(peak.id),project:choice.project,engine:choice.engine)
            let checked = try query()
            precondition(checked.matches.count == 1 && checked.count.total == 1_650_000)
            model.returnToList()
            precondition(ui.page == .project && ui.filter == origin)
            model.openUsage(.sessions, project: choice.project, engine: choice.engine)
            let sessions = try query()
            precondition(sessions.count.total == 1_800_000 && sessions.analytics.groups.count == 2)
            precondition(sessions.attribution.showsSessions && sessions.attribution.projects.count == 1)
            let first = sessions.attribution.projects[0].distribution.sessions[0]
            precondition(first.sum.total == 1_650_000)
            model.viewSessionRecords(first.id, title: sessionTag(first.id), project: choice.project)
            let record = try query()
            precondition(record.matches.count == 1 && record.count.total == 1_650_000)
            model.returnToList()
            precondition(ui.page == .sessions && ui.filter.project == "p2" && ui.filter.model == "Opus")
            model.returnToList()
            precondition(ui.page == .project && ui.filter == origin && ui.projectRanking.inspection.engine == "Opus")
            model.openUsage(.activity, project: choice.project, engine: choice.engine)
            let records = try query()
            precondition(records.matches.count == 2 && records.count.total == 1_800_000)
            let exported = try ActivityExport(events: records.matches, name: model.name).data(.report)
            let text = String(decoding: exported, as: UTF8.self)
            precondition(text.contains("Quartz") != hidden && model.name("p2").contains("Quartz") != hidden)
            model.returnToList()
            model.returnToList()
            precondition(ui.page == .model && ui.filter == origin)
            model.selectModel("Opus")
            let filtered = try query()
            precondition(filtered.attribution.showsSessions && filtered.attribution.changes(filtered.visibleComparison(model)).count == 1)
            precondition(filtered.attribution.projects.map(\.distribution.sessions.count) == [2,1,1])
            precondition(filtered.attribution.sessionAxisMaximum == 100)
            let projectChanges = filtered.attribution.projectChanges(filtered.visibleComparison(model))
            precondition(projectChanges.compactMap(\.delta) == [1_300_000, 50_000, 50_000])
            precondition(projectChanges.first?.id == "p2")
            let one = filtered.attribution.projects[0]
            precondition(one.id == "p2" && one.distribution.sessions[0].sum.total == 1_650_000)
            model.selectModel("Opus")
            let restored = try query()
            precondition(restored.attribution.legend() == slots && !restored.attribution.showsSessions)
        }
        model.privacy = false
        precondition(ui.projectRanking.inspection.project == nil && ui.modelRanking.inspection.engine == nil)
        ui.filter = SelectionScope()
        ui.page = .overview
        print("PASS highlight vs filter, exact cross-project scope, return and anonymous export")
        if interactive { try await exercise(model) }

        ui.page = .model
        ui.filter = SelectionScope()
        readings = clients.map { Reading(tool: $0, files: 1) }
        for i in 0..<8 {
            try add(1, "p", "M\(i)", i == 0 ? 0 : 1000)
            try add(0, "p", "M\(i)", [77,923,1000,1499,501,1000,1005,995][i])
        }
        try add(0, "p", nil, 100)
        try add(0, "p", "Current", 10_000)
        try add(1, "p", "Earlier", 10_000)
        try add(0, "zero", "M3", 0)
        model.snapshot = Snapshot(readings, now: now)
        let many = try query()
        let baseline = many.visibleComparison(model)!
        let all = many.attribution.changes(baseline)
        precondition(baseline.models.count == 3 && all.count == 11)
        precondition(all.compactMap(\.delta).count == 8 && all.compactMap(\.delta).reduce(0,+) == 0)
        precondition(all.first { $0.id == "Current" }!.delta == nil && all.first { $0.id == "Earlier" }!.now == nil)
        ui.modelRanking.inspection.engine = "Earlier"
        let previousOnly = try impact(many,false)
        precondition(previousOnly.current.count == 0 && previousOnly.baseline?.total == 10_000)
        ui.modelRanking.inspection.engine = "Current"
        let selectedCurrent = try impact(many,false)
        precondition(selectedCurrent.current.total == 10_000 && selectedCurrent.baseline == nil)
        ui.modelRanking.inspection.engine = "M0"
        let measuredZero = try impact(many,false)
        precondition(measuredZero.baseline?.total == 0 && measuredZero.drivers.first?.delta == 77)
        ui.modelRanking.inspection = RankInspection()
        let zero = all.first { $0.id == "M0" }!
        precondition(zero.delta == 77 && zero.rate == nil && all.first { $0.id == "M2" }!.delta == 0)
        let palette = many.attribution.legend(highlight: "M4")
        let values = many.attribution.projects[0].segments(palette, incomplete: false)
        precondition(palette.contains(.other) && palette.contains(.model("M4")) && palette.last == .model("—"))
        precondition(values.last == 100 && values.reduce(0, +) == many.count.total)
        precondition(many.attribution.projects.last!.denominator(incomplete: false) == nil)
        precondition(!UsageAttribution.reported("—") && UsageAttribution.reported("grok-4.3"))
        let unnamed = RankKind.modelLabel("—")
        precondition(unnamed == L("未注明模型","Model not specified") && unnamed == RankKind.modelLabel(""))
        precondition(RankKind.model.explanation("—") == RankKind.unspecifiedDetail)
        precondition(RankKind.unspecifiedDetail.contains(L("已计入总量","included in your total")))
        precondition(RankKind.modelLabel("grok-4.3") == "grok-4.3")
        let donut = many.ranks.models.modelDonutGroups(selected: "M0")
        precondition(donut.count == 5 && donut.prefix(4).contains { $0.id == "—" })
        precondition(donut.last?.id == "M0" && Set(donut.map(\.id)).count == donut.count)
        print("PASS model name explanation, unreported usage kept out of other models and selected row retained")
        print("PASS all 11 names, recorded zero, unchanged, offsetting, one-sided and unknown models, long legend")

        readings = clients.map { Reading(tool: $0, files: 1) }
        try add(0, "p", "M", 10, session: "—")
        model.snapshot = Snapshot(readings, now: now)
        let currentOnly = try query()
        precondition(currentOnly.attribution.changes(currentOnly.visibleComparison(model))[0].delta == nil)
        precondition(currentOnly.attribution.projects[0].distribution.missing.total == 10)
        try add(1, "p", "M", 100, cached: nil)
        model.snapshot = Snapshot(readings, now: now)
        let partial = try query()
        precondition(partial.attribution.changes(partial.visibleComparison(model))[0].delta == nil)
        try add(0, "p", "N", 50, cached: nil)
        try add(1, "p", "N", 60, archive: true)
        model.snapshot = Snapshot(readings, now: now)
        let incomplete = try query()
        precondition(incomplete.visibleComparison(model) == nil)
        precondition(incomplete.attribution.projects[0].segments(incomplete.attribution.legend(), incomplete: false).isEmpty)
        print("PASS missing prior, missing session, archive time and incomplete totals")

        readings = clients.map { Reading(tool: $0, files: 1) }
        for i in 0..<976 { try add(0, "p", "M", i == 0 ? 100 : 75) }
        model.snapshot = Snapshot(readings, now: now)
        model.range(3)
        let annualUsage = try query().attribution
        precondition(annualUsage.sessionAxisMaximum == 4)
        let annual = annualUsage.projects[0]
        let distribution = annual.distribution
        precondition(distribution.sessions.count == 976)
        let largest = distribution.sessions[0]
        precondition(largest.sum.total * 100 < annual.denominator(incomplete: false)!)
        precondition(distribution.relativeUsage(largest) == 1)
        precondition(distribution.relativeUsage(distribution.sessions[1]) == 0.75)
        print("PASS 976 sessions, shares below 1%, relative widths 100% and 75%")
    }

    static func exercise(_ model: Model) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1398, height: 851),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Overview(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func capture(_ name: String) throws {
            host.layoutSubtreeIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            let url = Sample.out.appendingPathComponent("attribution-" + name + ".png")
            try image.representation(using: .png, properties: [:])!.write(to: url)
            try Sample.composite(window, "attribution-" + name)
        }
        let ui = model.ui
        for hidden in [false,true] {
            ui.page = .overview
            ui.filter = SelectionScope()
            model.privacy = hidden
            window.appearance = NSAppearance(named: hidden ? .darkAqua : .aqua)
            window.setContentSize(hidden ? NSSize(width:1000,height:593) : NSSize(width:1398,height:851))
            try await Task.sleep(for: .milliseconds(650))
            func review(_ name: String, _ marker: String) async throws {
                try capture((hidden ? "private-" : "") + name)
                try await checkWindow(marker, model)
            }
            let date = model.periodRange
            try await review("overview","ranking.models")
            try await Sample.activate("ranking.models")
            try await Sample.activate("attribution.model.0")
            precondition(ui.page == .model && ui.modelRanking.inspection.engine == "Opus")
            try await review("models","attribution.model.0")
            try await Sample.activate("attribution.projects")
            precondition(ui.page == .project && !ui.filter.active && ui.projectRanking.inspection.project == "p2")
            try await Sample.activate("attribution.project.1")
            try await review("projects","attribution.project.1")
            try await Sample.activate("attribution.sessions")
            precondition(ui.page == .sessions && ui.filter.project == "p2" && ui.filter.model == "Opus")
            try await review("sessions","sessions.activity")
            try await Sample.activate("sessions.activity")
            precondition(ui.page == .activity && ui.filter.session != nil && ui.filter.project == "p2" && ui.filter.model == "Opus")
            try await review("session-records","records.backToSessions")
            try await Sample.activate("records.backToSessions")
            precondition(ui.page == .sessions && ui.filter.project == "p2" && ui.filter.session == nil)
            try await Sample.activate("analysis.returnToActivity")
            precondition(ui.page == .project && !ui.filter.active && ui.projectRanking.inspection.engine == "Opus")
            try await Sample.activate("attribution.records")
            precondition(ui.page == .activity && ui.filter.project == "p2" && ui.filter.model == "Opus")
            try await review("records","analysis.returnToActivity")
            let q = try await model.queryTask(QueryKey(model)).value
            precondition(q.matches.count == 2 && q.count.total == 1_800_000)
            let report = try ActivityExport(events: q.matches,name: model.name).data(.report)
            let text = String(decoding: report, as: UTF8.self)
            precondition(text.contains("Quartz") != hidden && text.contains(model.name("p2")))
            try await Sample.activate("analysis.returnToActivity")
            try await Sample.activate("attribution.filter")
            precondition(ui.filter.model == "Opus" && ui.filter.project == nil)
            try await review("filtered","attribution.project.0")
            model.selectModel("Opus")
            try await Task.sleep(for: .milliseconds(490))
            try await Sample.activate("attribution.part.0")
            precondition(!ui.filter.active && ui.projectRanking.inspection.engine == nil)
            try await Sample.activate("analysis.returnToActivity")
            precondition(ui.page == .model && !ui.filter.active && ui.modelRanking.inspection.engine == "Opus")
            try await Sample.activate("analysis.returnToActivity")
            precondition(ui.page == .overview && !ui.filter.active && date == model.periodRange)
            model.selectModel("Opus")
            model.selectProject("p2")
            ui.page = .model
            try await Task.sleep(for: .milliseconds(550))
            try await review("single-model","attribution.session.0")
            try await Sample.activate("attribution.session.0")
            let exact = try await model.queryTask(QueryKey(model)).value
            precondition(ui.page == .activity && exact.matches.count == 1 && exact.count.total == 1_650_000)
            try await Sample.activate("analysis.returnToActivity")
            precondition(ui.page == .model && ui.filter.project == "p2" && ui.filter.model == "Opus")
            ui.page = .project
            try await Task.sleep(for: .milliseconds(550))
            try await review("single-project","attribution.session.0")
            print("PASS native Overview → Models → Projects → Sessions → Records and back, export and single-scope sessions. Privacy",hidden)
        }
        model.privacy = false
    }
}
