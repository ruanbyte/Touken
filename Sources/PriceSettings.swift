import SwiftUI

// Read a bounded window on the same snapshot as Usage. A missing model,
// timestamp or token breakdown cannot be repaired by adding a price.
struct RecentPriceModels:Sendable {
    struct Missing:Identifiable,Sendable {
        let id:String
        var count:Int
        var first:Date
    }
    let models:[String]
    let missing:[Missing]
    init(snapshot:Snapshot,custom:LocalPricing?,table:LocalPricing?) throws {
        var names=[String:String](), gaps=[String:Missing]()
        for event in snapshot.slice(0,30) {
            try Task.checkCancellation()
            let row=event.row
            guard row.date<=snapshot.captured,!row.cumulative,!row.archiveTime,
                  row.missing.isEmpty,
                  let id=names[row.model] ?? LocalPricing.canonicalModel(row.model,in:custom) else {continue}
            names[row.model]=id
            guard let table else {continue}
            var result=LocalPricing.Summary()
            table.add(row,to:&result)
            if result.missingRate>0 {
                var gap=gaps[id] ?? Missing(id:id,count:0,first:row.date)
                gap.count+=1
                gap.first=min(gap.first,row.date)
                gaps[id]=gap
            }
        }
        models=Set(names.values).sorted()
        missing=gaps.values.sorted { $0.count == $1.count ? $0.id<$1.id:$0.count>$1.count }
    }
}

struct PriceSettings:View {
    let model:Model
    let close:()->Void
    private var updates:PriceUpdates {model.priceUpdates}
    // A fresh record can change the 30-day list without invalidating a draft.
    // Idle checks change the capture time but usually not the eligible rows.
    struct LoadKey:Equatable,Sendable {
        let source:RateModelSource
        private let revisions:[UUID],day:Date,zone:String,future:Int
        init(_ model:Model) {
            let snapshot=model.snapshot
            source=RateModelSource(model,includeReference:true)
            revisions=snapshot.readings.compactMap{$0.rows.isEmpty ? nil:$0.revision}
            day=calendar.startOfDay(for:snapshot.captured)
            zone=calendar.timeZone.identifier
            future=snapshot.futureRowCount
        }
    }
    private var loadKey:LoadKey? {
        guard editor==nil,!confirmRestore else {return nil}
        return LoadKey(model)
    }
    private struct Rates {
        let key:LoadKey
        let stored:SavedRates
        let recent:RecentPriceModels
        let available:Bool
    }
    private struct Editor:Identifiable {
        let id=UUID()
        let rates:Rates
        let adding:RecentPriceModels.Missing?
    }
    @State private var rates:Rates?
    @State private var editor:Editor?
    @State private var interrupted=false
    @State private var expanded=false
    @State private var confirmRestore=false

    var body:some View {
        if !model.privacy {
            content
        }
    }

    private var content:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("API 等值费用","API Estimates")).font(.system(size:19,weight:.bold))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    display
                    reference
                    custom
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.preferenceScrolling()
            HStack {
                if interrupted {note(RateManagement.interruption)}
                Spacer()
                Button(L("完成","Done"),action:close).keyboardShortcut(.defaultAction)
                    .buttonStyle(PreviewAction(primary:true)).accessibilityIdentifier("prices.done")
            }
        }
        .padding(20).frame(width:590,height:510)
        .background(Color.adaptive(0xf4f5f8,0x1a1c20))
        .dismissOnEscape(enabled:editor==nil && !confirmRestore,action:close)
        .task(id:loadKey) {await load()}
        .alert(L("改用内置参考价？","Use bundled reference prices?"),isPresented:$confirmRestore) {
            Button(L("取消","Cancel"),role:.cancel){}
            Button(L("使用内置价格","Use Bundled Prices")) {
                if !model.privacy {updates.restoreBundled()}
            }
        } message:{
            Text(L("将关闭自动更新，并用内置价格重新估算用量。已下载的价格历史和自定义单价会保留。","Automatic updates will turn off. Touken will recalculate estimates using bundled prices and keep downloaded price history and custom rates."))
        }
        .sheet(item:$editor) {item in
            RateManagement(model:model,rates:item.rates.stored,currency:"USD",models:item.rates.recent.models,
                start:item.adding?.first ?? SpendWindow.windows(Date()).last?.bounds.lowerBound ?? Date(),
                addingModel:item.adding?.id,source:item.rates.key.source,invalidated:{interrupted=true},
                close:{editor=nil}).interactiveDismissDisabled()
        }
    }

    private func note(_ value:String)->some View {
        Text(value).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            .fixedSize(horizontal:false,vertical:true)
    }
    private var display:some View {
        VStack(alignment:.leading,spacing:8) {
            PreferenceRow(L("在用量和菜单栏中显示估价","Show estimates in Usage and the menu bar")) {
                Toggle("",isOn:Binding(get:{updates.enabled},set:{updates.setEnabled($0)}))
                    .toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("prices.enabled")
            }
            Divider()
            PreferenceRow(L("显示币种","Display currency")) {
                if let code=updates.customCurrency,code != "USD" {
                    Text(code).monospacedDigit().accessibilityValue(code)
                } else {
                    Picker("",selection:Binding(get:{updates.currency},set:{updates.select($0)})) {
                        ForEach(PriceUpdates.currencies,id:\.self){code in Text(code).tag(code)}
                    }.frame(width:110).disabled(updates.busy).accessibilityIdentifier("prices.currency")
                }
            }
            if let code=updates.customCurrency,code != "USD" {
                note(L("当前仅使用自定义的 \(code) 价表，不换汇。","Only your \(code) rates apply. No currency conversion."))
            } else if updates.currency != "USD" {
                if let quote=updates.quote,quote.code==updates.currency {
                    note(quote.detail)
                } else if updates.permitted {
                    note(L("暂无对应汇率，暂以美元显示。点「立即更新」获取汇率。","Showing USD until a rate is available. Choose Update Now to fetch it."))
                } else {
                    note(L("汇率不可用时，估价以美元显示。","Estimates use USD when no exchange rate is available."))
                }
            }
        }.preferencesGroup(vertical:11)
    }

    private var reference:some View {
        VStack(alignment:.leading,spacing:8) {
            PreferenceRow(L("自动更新价格和汇率","Automatically update prices and exchange rates")) {
                Toggle("",isOn:Binding(get:{updates.automatic},set:{updates.setAutomatic($0)}))
                    .toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("prices.automatic")
            }
            note(L("启用后每天检查 LiteLLM 公开价表，换汇时向 Frankfurter 查询汇率。不发送用量、模型列表或会话内容。","Checks LiteLLM prices daily when enabled and requests exchange rates from Frankfurter as needed. Usage, model names and chats stay on this Mac."))
            Divider()
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:3) {
                    if let date=updates.checked,!updates.useBundled {
                        Text(L("上次检查 ","Last checked ")+PreferenceLayout.date(date)+" "+localText(date,"HH:mm"))
                            .font(ToukenType.action)
                    } else if let day=LocalPricing.bundledDate {
                        Text(L("内置参考价 · ","Bundled prices · ")+day).font(ToukenType.action)
                    } else {
                        note(L("内置价表不可用","Bundled prices unavailable"))
                    }
                    if !updates.permitted {
                        note(updates.enabled ? L("恢复用量读取后可更新。","Resume usage tracking to update prices."):L("显示估价已关闭，联网更新已暂停。","Estimates are hidden and online updates are paused."))
                    } else if let status=updates.status {note(status)}
                }
                Spacer(minLength:0)
                if updates.busy {ProgressView().controlSize(.small)}
                Button(L("立即更新","Update Now")){updates.refresh()}
                    .fixedSize().disabled(updates.busy || !updates.permitted).accessibilityIdentifier("prices.refresh")
            }
            if updates.checked != nil {
                HStack {
                    let count=updates.changeCount.formatted()
                    note(L("已保留 \(count) 次价格变动。首次观测日期可能与官方生效日期不同。","Saved \(AppLanguage.count(count,"price change")). Dates reflect when Touken first saw each change, which may differ from its effective date."))
                    Spacer(minLength:0)
                    Button(updates.useBundled ? L("恢复价格历史","Use Price History"):L("使用内置价格…","Use Bundled Prices…")) {
                        if updates.useBundled {updates.resumeHistory()} else {confirmRestore=true}
                    }.fixedSize().disabled(updates.busy).accessibilityIdentifier("prices.restore")
                }
            }
        }.preferencesGroup(vertical:11)
    }

    @ViewBuilder private var custom:some View {
        if let rates,rates.key.source==RateModelSource(model,includeReference:true) {
            if rates.stored.needsRecovery {
                RateRecoveryView(model:model)
            } else {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text(L("自定义单价","Custom rates")).font(ToukenType.body.weight(.semibold))
                        if let book=rates.stored.book {
                            note(String(book.rateCount)+" · "+book.currency)
                        }
                        Spacer()
                        Button(rates.stored.book == nil ? L("添加单价…","Add Rate…"):L("管理单价…","Manage Rates…")) {
                            edit(rates)
                        }.accessibilityIdentifier("prices.rates")
                    }
                    note(L("自定义单价优先。预算和订阅分析只使用自定义单价，不受显示币种影响。","Custom rates take priority. Budgets and subscription reports use only custom rates, regardless of display currency."))
                    if rates.available {
                        Divider()
                        let missing=rates.recent.missing
                        let count=String(missing.count)
                        DisclosureGroup(L("近 30 天缺少单价的模型（\(count)）","Models missing rates in the last 30 days (\(count))"),isExpanded:$expanded) {
                            VStack(alignment:.leading,spacing:8) {
                                note(L("仅列出模型和用量明细明确、可手动补价的记录。","Includes only records with a known model and a complete token breakdown that can be priced manually."))
                                ForEach(missing) {item in
                                    HStack {
                                        Text(item.id).lineLimit(1).truncationMode(.middle).help(item.id)
                                        Spacer()
                                        note(L("\(item.count) 条记录",AppLanguage.count(item.count.formatted(),"record")))
                                        Button(L("添加单价…","Add Rate…")){edit(rates,item)}
                                            .accessibilityLabel(L("添加单价 ","Add rate for ")+item.id)
                                    }
                                }
                            }.padding(.top,6)
                        }.accessibilityIdentifier("prices.unpriced")
                    }
                }.preferencesGroup(vertical:11)
            }
        } else {ProgressView().controlSize(.small)}
    }

    private func edit(_ rates:Rates,_ adding:RecentPriceModels.Missing?=nil) {
        guard !model.privacy,rates.key.source==RateModelSource(model,includeReference:true) else {return}
        interrupted=false
        editor=Editor(rates:rates,adding:adding)
    }
    private func load() async {
        guard !model.privacy,let key=loadKey,key != rates?.key else {return}
        let snapshot=model.snapshot, prices=updates.source
        let worker=Task.detached(priority:.utility) {
            let stored=SavedRates(prices.custom)
            let table=prices.table()
            return try Rates(key:key,stored:stored,
                recent:RecentPriceModels(snapshot:snapshot,custom:stored.book,table:table),available:table != nil)
        }
        let result=await withTaskCancellationHandler(operation:{try? await worker.value},onCancel:{worker.cancel()})
        guard !Task.isCancelled,!model.privacy,key==loadKey else {return}
        rates=result
    }
}
