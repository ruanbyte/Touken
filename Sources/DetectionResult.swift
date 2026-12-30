import SwiftUI

struct DetectionResult:View {
    let model:Model
    @ObservedObject var work:DetectionWorkspace
    let summary:DetectionSummary
    let live:Bool
    @State private var deleting=false
    @State private var confirm=false
    private var session:DetectionSession {work.session}
    private var sample:Bool {live && session.demo}
    private var other:DetectionSummary? {
        work.records.first{$0.id==work.comparison && $0.id != summary.id}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:ToukenLayout.section){
            HStack {
                if !live {
                    Button(L("所有检测记录","All Tests")){work.selected=nil;work.comparison=nil}.buttonStyle(.link)
                }
                Text(sample && session.staticExample ? L("固定示例报告","Saved example"):sample ? L("示例结果","Example result"):L("手动检测","Manual test"))
                    .foregroundStyle(Color.previewDetail)
                Text(summary.date.formatted(date:.abbreviated,time:.shortened)).font(ToukenType.unit)
                Spacer()
                Text(L("已收 \(summary.count)/3","\(summary.count) of 3 replies")).foregroundStyle(Color.previewDetail)
            }
            if let notice=live ? session.skippedNotice:nil {
                Text(notice).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            }
            if let best=summary.best{
                VStack(alignment:.leading,spacing:6){
                    Text(L("本次回答最像","Closest match")).foregroundStyle(Color.previewDetail)
                    Text(best).font(.system(size:28,weight:.semibold)).textSelection(.enabled)
                    if !summary.target.isEmpty && !sample {
                        Text(L("记录中的模型 · ","Recorded model · ")+summary.target)
                    }
                }
                ranks(summary)
            }else{
                Text(L("没有可比较的结果","No match available")).font(ToukenType.section)
                Text(L("请检查数字是否完整，或重新获取回答。","Check for missing numbers or try another reply."))
            }
            Text(summary.count<3 ? L("初步排名，完成三题后查看最终结果。","Preliminary ranking · Finish all three prompts for the full result."):L("按回答相似度排名，无法确认模型身份。","Similarity alone can’t confirm which model replied."))
                .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            if live {
                HStack{
                    if let next=session.saved.firstIndex(where:{$0==nil}){
                        Button(L("继续第 \(next+1) 题","Continue with Prompt \(next+1)")){session.select(next)}
                            .buttonStyle(PreviewAction(primary:true))
                    }else{
                        Button(sample ? L("开始手动检测","Start a Manual Test"):L("换题再测","New Test")){
                            work.current=nil;work.comparison=nil;session.clear()
                        }.buttonStyle(PreviewAction(primary:true))
                    }
                    Menu(L("修改回答","Edit Reply")){
                        ForEach(0..<3,id:\.self){i in
                            if session.saved[i] != nil {
                                Button(L("第 \(i+1) 题","Prompt \(i+1)")){session.select(i)}
                            }
                        }
                    }.fixedSize()
                    Spacer()
                    Button(L("结束本轮","End Test")){confirm=true}.buttonStyle(.link)
                }
            }
            Divider()
            DisclosureGroup(L("检测依据","About this result")){
                VStack(alignment:.leading,spacing:6){
                    if !sample && !summary.source.isEmpty && !model.privacy{
                        Text(L("来源 · ","Source · ")+summary.source)
                    }
                    Text(sample && session.staticExample ? L("离线练习使用预置结果。","This practice run uses a saved example."):L("指纹库版本 · ","Library version · ")+summary.version)
                    Text(sample ? L("未调用模型，不消耗额度。","No requests were sent and no credits were used."):L("仅依据回答评分，不核实路由和费用。","Only replies are scored. Routing and costs aren’t verified."))
                }.font(ToukenType.detail).foregroundStyle(Color.previewDetail).frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
            }
            if !sample && work.records.contains(where:{$0.id != summary.id}){
                HStack {
                    Menu(L("选择记录对比","Compare with…")){
                        ForEach(work.records.filter{$0.id != summary.id}){record in
                            Button(record.date.formatted(date:.abbreviated,time:.standard)+" · "+(record.best ?? "—")){work.comparison=record.id}
                        }
                    }.fixedSize()
                    if let other {
                        Text(other.date.formatted(date:.abbreviated,time:.shortened))
                        Spacer()
                        Button(L("收起对比","Close Comparison")){work.comparison=nil}.buttonStyle(.link)
                    }
                }
                if let other{
                    Text(L("手动记录的测试条件可能不同。","Conditions may differ between manual tests.")).foregroundStyle(Color.previewDetail)
                    ranks(other)
                }
            }
            if !live {
                Button(L("删除这条记录","Delete This Test"),role:.destructive){deleting=true}.buttonStyle(PreviewAction())
            }
        }
        .alert(L("删除检测摘要？","Delete this summary?"),isPresented:$deleting){
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("删除","Delete"),role:.destructive){work.delete(summary.id)}
        } message:{
            if session.hasUnfinishedWork && summary.id==session.roundID {
                Text(L("可继续本轮检测，本轮摘要不会再保存。","You can finish this test. Its summary won’t be saved again."))
            }
        }.messageForEndTest(isPresented:$confirm){work.current=nil;work.comparison=nil;session.clear()}
    }
    private func ranks(_ item:DetectionSummary)->some View {
        VStack(spacing:10){
            HStack{
                Text(L("候选模型","Candidate"))
                Spacer()
                Text(item.calibrated ? L("库内置信度","Confidence within library"):L("仅排名","Ranking only"))
            }.font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            ForEach(Array(item.report.results.prefix(3).enumerated()),id:\.offset){idx,candidate in
                HStack(spacing:12){
                    Text("\(idx+1)").font(ToukenType.unit).foregroundStyle(Color.previewDetail)
                    Text(candidate.display_name).font(idx==0 ? ToukenType.panelTitle:ToukenType.body).textSelection(.enabled)
                    Spacer()
                    if item.calibrated,let p=candidate.probability,p.isFinite,(0...1).contains(p){
                        GeometryReader{g in
                            Capsule().fill(.primary.opacity(0.07)).overlay(alignment:.leading){
                                Capsule().fill(model.ui.chartTint.opacity(idx==0 ? 1:0.55)).frame(width:g.size.width*p)
                            }
                        }.frame(maxWidth:240).frame(height:7).accessibilityHidden(true)
                        Text(p>0.999 ? ">99.9%":p<0.001 ? "<0.1%":p.formatted(.percent.precision(.fractionLength(1))))
                            .monospacedDigit().frame(width:66,alignment:.trailing)
                    }
                }.frame(minHeight:23)
            }
        }
    }
}

private extension View {
    func messageForEndTest(isPresented:Binding<Bool>,action:@escaping ()->Void)->some View {
        alert(L("结束本轮并清除回答？","End this test and clear the replies?"),isPresented:isPresented){
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("结束","End Test"),role:.destructive,action:action)
        }
    }
}

struct DetectionHistory:View{
    let model:Model
    @ObservedObject var work:DetectionWorkspace
    @State private var clear=false
    var body:some View{
        if let summary=work.records.first(where:{$0.id==work.selected}){
            DetectionResult(model:model,work:work,summary:summary,live:false)
        }else{
            HStack{
                Text(L("最近 30 天","Last 30 days")).font(ToukenType.section)
                Spacer()
                if !work.records.isEmpty || !work.issue.isEmpty{
                    Button(L("清空检测历史","Clear Test History"),role:.destructive){clear=true}
                }
            }
            if work.records.isEmpty {
                Text(L("暂无检测记录。历史只保存摘要。","No tests yet. Only summaries are saved."))
                    .foregroundStyle(Color.previewDetail)
            }
            ForEach(work.records){summary in
                Button{work.selected=summary.id;work.comparison=nil}label:{
                    HStack(spacing:14){
                        VStack(alignment:.leading,spacing:5){
                            Text(summary.best ?? "—").font(ToukenType.panelTitle)
                            Text([model.privacy ? "":summary.source,summary.target,summary.date.formatted(date:.abbreviated,time:.shortened)].filter{!$0.isEmpty}.joined(separator:" · "))
                                .foregroundStyle(Color.previewDetail).font(ToukenType.detail)
                        }
                        Spacer()
                        Text("\(summary.count)/3").font(ToukenType.unit)
                        Image(systemName:"chevron.right").foregroundStyle(Color.previewDetail)
                    }.padding(10)
                }.buttonStyle(PreviewHover())
            }
            Divider()
                .alert(L("清空所有检测摘要？","Clear all test summaries?"),isPresented:$clear){
                    Button(L("取消","Cancel"),role:.cancel){}
                    Button(L("清空","Clear"),role:.destructive){work.delete(nil)}
                }message:{Text(L("保留未完成的回答、用量记录和指纹库。","Unfinished replies, usage records and the library will be kept."))}
        }
    }
}
