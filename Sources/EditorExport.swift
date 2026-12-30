import SwiftUI

extension QueryKey {
    // A refresh can append rows without changing what the user selected.
    // Keep the original cut-off for a moving 24-hour window.
    func matchesExportScope(_ model:Model)->Bool {
        let ui=model.ui
        return epoch==ui.privacyEpoch && zone==calendar.timeZone.identifier &&
            reportID==ui.report?.id && period.sameSelection(as:ui.report?.period ?? model.periodRange) &&
            scope==ui.filter && net==ui.net && search==(ui.page == .activity ? model.search:"")
    }
}

// The UI sees a visible name and a local row number only. Never use the
// rendered name to join events, including when two directories look alike.
struct EditorProjectIndex {
    struct Item:Identifiable {
        let id:Int, name:String, tools:String, latest:Date, count:Int
        var duplicate:Int?
        var title:String {duplicate.map{name+L(" · 同名项目 \($0)"," · Same name \($0)")} ?? name}
    }
    private struct Group {
        var latest:Date
        var clients=Set<Int>()
        var indices=[Int]()
    }
    private let events:[Event],keys:[String],positions:[[Int]]
    let items:[Item],skipped:Int

    init(events:[Event],names:[String:String]) throws {
        var groups=[String:Group](),blocked=Set(["","-","—"])
        for (i,event) in events.enumerated() {
            if i.isMultiple(of:1024) {try Task.checkCancellation()}
            let key=event.project
            guard !blocked.contains(key) else {continue}
            guard event.row.displayGroup==nil else {
                blocked.insert(key);groups[key]=nil;continue
            }
            if groups[key]==nil {
                guard let label=names[key],label != L("未指定项目","Unassigned"),
                      !label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      !label.contains("/"),!label.contains("\\"),
                      !label.unicodeScalars.contains(where:{$0.properties.isBidiControl || $0.properties.generalCategory == .control})
                else {blocked.insert(key);continue}
                groups[key]=Group(latest:event.row.date)
            }
            groups[key]!.indices.append(i)
            groups[key]!.clients.insert(event.client)
            if event.row.date>groups[key]!.latest {groups[key]!.latest=event.row.date}
        }
        let order=groups.keys.sorted {a,b in
            let x=groups[a]!.latest,y=groups[b]!.latest
            return x==y ? a<b:x>y
        }
        var labels=[String:Int](),result=[Item](),total=0
        for (i,key) in order.enumerated() {
            try Task.checkCancellation()
            let group=groups[key]!, name=names[key]!
            let sources=group.clients.sorted().map{clients[$0]}.joined(separator:L("、",", "))
            result.append(Item(id:i,name:name,tools:sources,latest:group.latest,count:group.indices.count))
            labels[name,default:0]+=1
            total+=group.indices.count
        }
        var seen=[String:Int]()
        for i in result.indices {
            let name=result[i].name
            if labels[name,default:0]>1 {
                seen[name,default:0]+=1
                result[i].duplicate=seen[name]
            }
        }
        self.events=events;keys=order;positions=order.map{groups[$0]!.indices}
        items=result;skipped=events.count-total
    }
    func matching(_ text:String)->[Item] {
        let term=text.trimmingCharacters(in:.whitespacesAndNewlines)
        return term.isEmpty ? items:items.filter{$0.title.localizedStandardContains(term)}
    }
    func rows(_ id:Int)->[Event] {
        guard positions.indices.contains(id) else {return []}
        return positions[id].map{events[$0]}
    }
    func unchanged(_ id:Int,model:Model)->Bool {
        keys.indices.contains(id) && model.name(keys[id])==items[id].name
    }
}

struct EditorExportPicker:View {
    let model:Model,events:[Event]
    let origin:QueryKey
    let cancel:()->Void,choose:([Event])->Void
    @State private var index:EditorProjectIndex?
    @State private var epoch:Int?
    @State private var search=""
    @State private var selected:Int?
    @State private var pending:Int?
    @State private var changed=false

    init(model:Model,events:[Event],origin:QueryKey?=nil,cancel:@escaping ()->Void,choose:@escaping ([Event])->Void) {
        self.model=model
        self.events=events
        self.origin=origin ?? QueryKey(model)
        self.cancel=cancel
        self.choose=choose
    }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label(L("导出单个项目","Export a Single Project"),systemImage:"folder").font(.title2.bold())
            Text(model.privacy ? L("仅导出当前筛选中的一个项目，文件中保留项目代称。","Exports one filtered project under its alias."):L("仅导出当前筛选中的一个项目，不含文件夹路径和对话原文。","Exports one filtered project without folder paths or conversation text."))
                .foregroundStyle(Color.previewDetail)
            if let index,epoch==model.ui.privacyEpoch {
                content(index)
            } else {
                ProgressView(L("正在整理项目…","Preparing projects…")).frame(maxWidth:.infinity,minHeight:320)
            }
        }
        .padding(22).frame(width:510)
        .task {
            let rows=events,names=model.visibleNames,token=model.ui.privacyEpoch
            let worker=Task.detached(priority:.userInitiated){try EditorProjectIndex(events:rows,names:names)}
            let loaded=await withTaskCancellationHandler(operation:{try? await worker.value},onCancel:{worker.cancel()})
            guard !Task.isCancelled,token==model.ui.privacyEpoch,let loaded else {return}
            index=loaded;epoch=token
            if loaded.items.count==1 {selected=loaded.items.first?.id}
        }
        .onChange(of:model.ui.privacyEpoch){index=nil;search="";pending=nil;cancel()}
        .task(id:pending) {
            guard let id=pending,let index else {return}
            let rows=await Task.detached(priority:.userInitiated){index.rows(id)}.value
            guard !Task.isCancelled,pending==id,epoch==model.ui.privacyEpoch else {return}
            guard origin.matchesExportScope(model) else {pending=nil;return}
            guard !rows.isEmpty,model.connected,!model.clearing,!model.readingBlocked,index.unchanged(id,model:model) else {
                pending=nil;changed=true;return
            }
            choose(rows)
        }
    }

    @ViewBuilder private func content(_ index:EditorProjectIndex)->some View {
        let matches=index.matching(search)
        let choice=matches.first{$0.id==selected}
        let stale = !origin.matchesExportScope(model)
        TextField(model.privacy ? L("查找项目代称","Find an alias"):L("查找项目","Find a project"),text:$search)
            .textFieldStyle(.roundedBorder).controlSize(.large)
            .accessibilityIdentifier("editor.search").disabled(index.items.isEmpty || pending != nil || stale)
            .onChange(of:search){selected=nil}
        if matches.isEmpty {
            ContentUnavailableView(index.items.isEmpty ? L("没有可单独导出的项目","No individual projects to export"):L("没有匹配的项目","No matching projects"),
                                   systemImage:"folder.badge.questionmark")
                .frame(height:232)
        } else {
            List(matches,selection:$selected) {item in
                HStack(spacing:10) {
                    Image(systemName:"folder").font(.title3).accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(item.tools+" · "+menuTime(item.latest,date:true)).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Text(L("\(item.count.formatted()) 条",AppLanguage.count(item.count.formatted(),"record"))).monospacedDigit()
                }.padding(.vertical,4).contentShape(Rectangle()).tag(item.id)
                    .accessibilityElement(children:.combine).help(item.title+" · "+item.tools)
            }.listStyle(.inset).frame(height:232).disabled(pending != nil || stale)
                .clipShape(RoundedRectangle(cornerRadius:10))
        }
        if index.skipped>0 {
            Text(L("已略过 \(index.skipped.formatted()) 条项目组或无法确认单一项目的记录。","Skipped \(AppLanguage.count(index.skipped.formatted(),"record")) from groups or without a single verified project."))
                .font(.callout).foregroundStyle(Color.previewDetail)
        }
        if stale {
            Text(L("导出范围已变化。请关闭窗口，核对范围后重新选择项目。","The export range changed. Close this window, check the range, and choose the project again."))
                .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("editor.rangeChanged")
        } else if changed {Text(L("项目已变化，请关闭后重新选择。","The project changed. Close this window and select it again."))}
        HStack(spacing:10) {
            Text(L("会话分析 JSON","Session Analysis JSON")).foregroundStyle(Color.previewDetail)
            Spacer()
            Button(stale || changed ? L("关闭","Close"):L("取消","Cancel")){pending=nil;cancel()}.keyboardShortcut(.cancelAction)
            Button(L("继续…","Continue…")){pending=choice?.id}
                .keyboardShortcut(.defaultAction).buttonStyle(PreviewAction(primary:true))
                .disabled(choice==nil || pending != nil || changed || stale)
                .accessibilityIdentifier("editor.continue")
        }
    }
}
