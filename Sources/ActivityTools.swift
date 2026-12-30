import SwiftUI

// Sorting is confined to the activity list and its export. Charts and reports
// always consume the original time-ordered events, including for an empty query.
enum ActivityOrder:CaseIterable,Hashable {
    case latest,earliest,largest,smallest
    var byTime:Bool {self == .latest || self == .earliest}
    var ascending:Bool {self == .earliest || self == .smallest}
    var description:String {
        switch self {
        case .latest:return L("最新在前","Newest first")
        case .earliest:return L("最早在前","Oldest first")
        case .largest:return L("用量从高到低","Highest usage first")
        case .smallest:return L("用量从低到高","Lowest usage first")
        }
    }
    func toggling(time:Bool)->Self {
        if time {return self == .latest ? .earliest:.latest}
        return self == .largest ? .smallest:.largest
    }
    func arrange(_ rows:[Event],net:Bool) throws -> [Event] {
        try Task.checkCancellation()
        guard rows.count>1, self != .latest else {return rows}
        // The source is newest first, including the slices from the menu.
        if self == .earliest {return Array(rows.reversed())}
        // Sort small keys instead of moving whole events on each comparison.
        // Equal values stay newest first. A missing value is never a zero.
        let keys=try rows.indices.map { i -> (index:Int,value:Int?) in
            if i.isMultiple(of:1024) {try Task.checkCancellation()}
            return (i,rows[i].amount(net:net))
        }
        let asc=ascending
        var comparisons=0
        let ordered=try keys.sorted { a,b in
            comparisons+=1
            if comparisons.isMultiple(of:8192) {try Task.checkCancellation()}
            guard let x=a.value else {return false}
            guard let y=b.value else {return true}
            return asc ? x<y : x>y
        }
        try Task.checkCancellation()
        return ordered.map {rows[$0.index]}
    }
}

struct ActivityFilters:View {
    let model:Model
    let result:PreviewQuery?
    @State private var open=false
    var body:some View {
        let n=model.ui.filter.conditionCount
        Button {open.toggle()} label:{
            HStack(spacing:6) {
                Image(systemName:n==0 ? "line.3.horizontal.decrease.circle":"line.3.horizontal.decrease.circle.fill")
                    .font(.system(size:15)).foregroundStyle(n==0 ? Color.previewInk:model.ui.chartTint)
                Text(n==0 ? L("筛选","Filter"):L("筛选 \(n)","Filter \(n)")).fontWeight(.medium)
            }.padding(.horizontal,13).frame(height:36).contentShape(Capsule())
        }.buttonStyle(.plain).previewMaterial()
            .disabled(result==nil && n==0)
            .accessibilityIdentifier("activity.filters")
            .accessibilityLabel(L("筛选记录","Filter records")).accessibilityValue(L("已选 \(n) 项","\(n) selected"))
            .popover(isPresented:$open,arrowEdge:.bottom) {
                ActivityFilterList(model:model,result:result)
            }
            .onChange(of:model.ui.privacyEpoch) {open=false}
            .onChange(of:model.ui.report?.id) {open=false}
    }
}

private struct ActivityFilterList:View {
    let model:Model
    let result:PreviewQuery?
    @Environment(\.dismiss) private var dismiss
    @State private var text=""
    private var ui:PreviewUI {model.ui}

    var body:some View {
        let scope=ui.filter
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text(L("筛选记录","Filter records")).font(.title3.bold())
                Spacer()
                Button(L("清除筛选","Clear Filters")){ ui.filter=SelectionScope() }.buttonStyle(.link).disabled(!scope.active)
            }
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Color.previewDetail)
                TextField(L("搜索筛选项","Find a filter"),text:$text).textFieldStyle(.plain)
                if !text.isEmpty {
                    Button {text=""} label:{Image(systemName:"xmark.circle.fill")}
                        .buttonStyle(.plain).accessibilityLabel(L("清空关键词","Clear search"))
                }
            }.padding(.horizontal,10).frame(height:32).background(.primary.opacity(0.07),in:PreviewContour.row)
            if let result,result.key.epoch == ui.privacyEpoch,result.key.reportID == ui.report?.id {
                let otherTools=ui.report?.client == nil ? []:model.availableTools
                let tools=Set(result.toolSums.keys).union(otherTools).sorted().filter{accepts(clients[$0])}
                let agents=result.agentChoices.filter{accepts($0.localizedTitle)}
                let projects=result.ranks.projects.groups.filter{accepts(model.name($0.id))}
                let models=result.ranks.models.groups.filter{RankKind.modelSearchLabels($0.id).contains(where:accepts)}
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:2) {
                        if text.isEmpty && (scope.session != nil || scope.time != nil) {
                            header(L("当前范围","Current range"))
                            if scope.time != nil {line(scope.timeTitle,true){ui.filter.clearTime()}}
                            if scope.session != nil {line(model.sessionFilterLabel(scope),true){ui.filter.session=nil;ui.filter.sessionTitle=""}}
                        }
                        if !tools.isEmpty {
                            header(L("工具","Tool"))
                            ForEach(tools,id:\.self) { i in
                                let notice=model.toolScopeNotice(for:i,amount:result.toolSums[i] ?? UsageSum([],net:ui.net))
                                line(clients[i],scope.client==i,notice:notice) {
                                    model.selectTool(i)
                                    if notice == .outside {dismiss()}
                                }
                            }
                        }
                        if !agents.isEmpty {
                            header(L("代理归属","Agent"))
                            ForEach(agents) {role in
                                line(role.localizedTitle,scope.agent==role){model.selectAgent(role)}
                                    .help(role.explanation)
                            }
                        }
                        if !projects.isEmpty {
                            header(L("项目","Project"))
                            ForEach(projects) { group in
                                line(model.name(group.id),scope.project==group.id){model.selectProject(group.id)}
                            }
                        }
                        if !models.isEmpty {
                            header(L("模型","Model"))
                            ForEach(models) { group in
                                line(RankKind.modelLabel(group.id),scope.model==group.id){model.selectModel(group.id)}
                            }
                        }
                        if tools.isEmpty && projects.isEmpty && models.isEmpty && agents.isEmpty {
                            Text(text.isEmpty ? L("此范围没有其他可选项","No other options in this range"):L("没有匹配的选项","No matches")).foregroundStyle(Color.previewDetail)
                                .frame(maxWidth:.infinity).padding(.vertical,22)
                        }
                    }.padding(.trailing,4)
                }.scrollBounceBehavior(.basedOnSize).id(text)
                .disabled(result.key.scope != scope)
            } else {ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)}
            Divider()
            HStack {
                if let result,result.key.scope==scope {
                    Text(L("匹配 \(result.matches.count.formatted()) 条记录","Matches: \(result.matches.count.formatted())")).monospacedDigit().foregroundStyle(Color.previewDetail)
                }
                Spacer()
                Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
            }
        }.padding(16).frame(width:326,height:418)
    }
    private func accepts(_ name:String)->Bool {text.isEmpty || name.localizedCaseInsensitiveContains(text)}
    private func header(_ title:String)->some View {
        Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.previewDetail)
            .padding(.horizontal,9).padding(.top,7).padding(.bottom,3)
    }
    private func line(_ name:String,_ selected:Bool,notice:ToolScopeNotice? = nil,action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack(spacing:8) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let notice {Text(notice.localizedTitle).foregroundStyle(Color.previewDetail)}
                if selected {Image(systemName:"checkmark").font(.system(size:12,weight:.semibold))}
            }.padding(.horizontal,9).frame(height:30)
        }.buttonStyle(PreviewHover(active:selected)).help(notice.map{name+" · "+$0.explanation} ?? name)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
}
