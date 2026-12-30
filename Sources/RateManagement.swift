import SwiftUI
import UniformTypeIdentifiers

// Hold the exact bytes the editor opened. Decoding normalizes imported JSON,
// so re-encoding a valid table would not reliably detect intervening changes.
struct SavedRates:Sendable {
    fileprivate let bytes:Data?
    let book:LocalPricing?
    var needsRecovery:Bool {bytes != nil && book==nil}
    init(_ bytes:Data?) {
        self.bytes=bytes
        book=bytes.flatMap{try? LocalPricing(data:$0)}
    }
}

// The decoder uses empty Data for every unexpected preference type. Compare
// the actual stored value before committing, including e.g. 1 versus true.
fileprivate enum RatePreference:Equatable,Sendable {
    case bytes(Data?),other(Data)

    init?(_ preferences:UserDefaults) {
        guard let value=preferences.object(forKey:LocalPricing.preferenceKey) else {self = .bytes(nil);return}
        if let bytes=value as? Data {self = .bytes(bytes);return}
        guard let encoded=try? PropertyListSerialization.data(fromPropertyList:value,format:.binary,options:0) else {return nil}
        self = .other(encoded)
    }
}

extension Model {
    @MainActor @discardableResult func savePricing(_ table:LocalPricing?,replacing original:SavedRates?=nil)->Bool {
        let source=original ?? SavedRates(LocalPricing.savedRates(in:localPreferences))
        guard !source.needsRecovery else {return false}
        return commitPricing(table,replacing:.bytes(source.bytes))
    }

    // Only an explicit recovery can replace unreadable rates. Notify the
    // menu and budgets after the preference contains the requested value.
    @MainActor fileprivate func commitPricing(_ table:LocalPricing?,replacing original:RatePreference)->Bool {
        guard !privacy,let prefs=localPreferences,RatePreference(prefs)==original else {return false}
        let key=LocalPricing.preferenceKey
        if let table {prefs.set(table.data,forKey:key)} else {prefs.removeObject(forKey:key)}
        guard LocalPricing.savedRates(in:prefs)==table?.data else {return false}
        priceUpdates.customChanged(table?.currency)
        ui.pricingRevision+=1
        spending.changed(self)
        return true
    }
}

// Staging never modifies the unreadable preference. Confirmation uses the
// checked replacement and retires if the original changes in the meantime.
struct RateReplacement:Identifiable {
    let id=UUID()
    let table:LocalPricing
    private let epoch:Int,revision:Int
    private let original:RatePreference

    @MainActor init(file:URL,model:Model) async throws {
        guard !model.privacy,let prefs=model.localPreferences,let saved=RatePreference(prefs),saved != .bytes(nil) else {throw CancellationError()}
        original=saved
        epoch=model.ui.privacyEpoch
        revision=model.ui.pricingRevision
        table=try await Task.detached(priority:.userInitiated){
            if case .bytes(let data)=saved,!SavedRates(data).needsRecovery {throw CocoaError(.fileReadCorruptFile)}
            return try LocalPricing.read(file)
        }.value
        try Task.checkCancellation()
    }

    @MainActor func confirm(_ model:Model)->Bool {
        guard model.ui.privacyEpoch==epoch,model.ui.pricingRevision==revision else {return false}
        return model.commitPricing(table,replacing:original)
    }
}

struct RateRecoveryView:View {
    let model:Model
    @State private var choosing=false
    @State private var selection:URL?
    @State private var replacement:RateReplacement?
    @State private var notice:String?

    var body:some View {
        HStack(spacing:12) {
            Label(notice ?? L("无法读取本机价表。确认替换前会保留原数据。","Can’t read the saved rates. Originals stay in place until you confirm replacement."),systemImage:"exclamationmark.triangle")
                .fixedSize(horizontal:false,vertical:true)
            Spacer()
            if selection != nil {ProgressView().controlSize(.small)}
            Button(L("重新导入价表…","Reimport Rates…")){choosing=true}
                .fixedSize().disabled(selection != nil || model.privacy)
                .accessibilityIdentifier("spending.reimport")
        }.preferencesGroup()
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.json]) {result in
            switch result {
            case .success(let file):selection=file
            case .failure:notice=L("无法打开文件，请检查访问权限。","Can’t open the file. Check access permissions.")
            }
        }
        .task(id:selection) {
            guard let selection else {return}
            defer {self.selection=nil}
            notice=nil
            do {replacement=try await RateReplacement(file:selection,model:model)}
            catch is CancellationError {return}
            catch {
                notice=(error as? LocalizedError)?.errorDescription ?? L("请选择不超过 2 MB 的本机 JSON 价表。","Choose a local JSON price list up to 2 MB.")
            }
        }
        .alert(item:$replacement) {item in
            let count=String(item.table.rateCount)
            return Alert(title:Text(L("替换无法读取的价表？","Replace the unreadable rates?")),
                         message:Text(L("\(count) 项价格 · \(item.table.currency)\n将重新估算 API 费用，保留付款和订阅记录。","\(AppLanguage.count(count,"rate")) · \(item.table.currency)\nAPI cost estimates will update. Payments and subscription records stay intact.")),
                         primaryButton:.default(Text(L("使用价表","Use Rates"))){
                             if !item.confirm(model) {notice=L("未能替换，请重新核对价表。","Couldn’t replace the rates. Review them again.")}
                         },secondaryButton:.cancel())
        }
    }
}

// The same price can cover a million cache reads but less than one full
// output token per request. Empty means unknown. Only explicit 0 is free.
struct RateInput {
    var input="",output="",read="",write=""
    var isEmpty:Bool {[input,output,read,write].allSatisfy{$0.trimmingCharacters(in:.whitespaces).isEmpty}}
    enum Problem:LocalizedError {
        case number
        var errorDescription:String? {L("请填写非负单价，最多 9 位小数，不带千位分隔符。","Enter a nonnegative price with up to nine decimal places. Omit thousands separators.")}
    }
    static func parse(_ text:String,locale:Locale = .current)throws->Double? {
        let field=text.trimmingCharacters(in:.whitespaces)
        if field.isEmpty {return nil}
        let comma=locale.decimalSeparator==","
        guard !field.contains(comma ? ".":","),
              field.range(of:#"^[0-9]{1,10}(?:[.,][0-9]{1,9})?\z"#,options:.regularExpression) != nil,
              let number=Double(field.replacingOccurrences(of:",",with:".")) else {throw Problem.number}
        return number
    }
    static func day(_ date:Date)->String {
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_US_POSIX")
        f.timeZone=TimeZone(secondsFromGMT:0)
        f.dateFormat="yyyy-MM-dd"
        return f.string(from:date)
    }
    func correcting(_ line:LocalPricing.Line,in book:LocalPricing)throws->LocalPricing {
        func field(_ text:String,_ original:Double?)throws->Double? {
            // Keep imported precision for fields the user didn't touch.
            if text==(original?.formatted(.number.grouping(.never).precision(.fractionLength(0...9))) ?? "") {return original}
            return try Self.parse(text)
        }
        return try book.correcting(line.id,input:field(input,line.input),read:field(read,line.cacheRead),
            write:field(write,line.cacheWrite),output:field(output,line.output))
    }
    func add(to book:LocalPricing?,model:String,currency:String,since:Date)throws->LocalPricing {
        try LocalPricing.adding(to:book,currency:currency,model:model.trimmingCharacters(in:.whitespaces),
            since:Self.day(since),input:Self.parse(input),cacheRead:Self.parse(read),
            cacheWrite:Self.parse(write),output:Self.parse(output))
    }
}

// Rates use models from all tools, even if the dashboard is filtered to one.
// Retire the suggestions when a source disappears. New usage and reference
// price updates can refresh the next picker without cancelling a live draft.
struct RateModelSource:Equatable,Sendable {
    private let epoch:Int,tools:Set<Int>,pricing:Int,reference:Int?
    init(_ model:Model,includeReference:Bool=false) {
        epoch=model.ui.privacyEpoch
        tools=Set(model.snapshot.readings.indices.filter{!model.snapshot.readings[$0].unavailable})
        pricing=model.ui.pricingRevision
        reference=includeReference ? model.priceUpdates.revision:nil
    }
    func canEdit(_ model:Model)->Bool {
        !model.privacy && epoch==model.ui.privacyEpoch && tools.allSatisfy {
            model.snapshot.readings.indices.contains($0) && !model.snapshot.readings[$0].unavailable
        }
    }
}

struct RateManagement:View {
    static let interruption=L("用量来源已变化，单价编辑已关闭。更改未保存。","Usage sources changed. The rate editor closed without saving changes.")
    let model:Model,models:[String],close:()->Void
    @State private var original:SavedRates
    @State private var source:RateModelSource
    let invalidated:()->Void
    @State private var book:LocalPricing?
    @State private var lines:[LocalPricing.Line]
    @State private var selected:String
    @State private var since:Date
    @State private var currency:String
    @State private var fields=RateInput()
    @State private var entering:Bool
    @State private var changed=false
    @State private var working=false
    @State private var notice:String?
    @State private var removal:LocalPricing.Line?
    @State private var editing:LocalPricing.Line?
    @State private var names=""
    private func edit(_ line:LocalPricing.Line) {
        func raw(_ value:Double?)->String {
            value?.formatted(.number.grouping(.never).precision(.fractionLength(0...9))) ?? ""
        }
        selected=line.model
        fields=RateInput(input:raw(line.input),output:raw(line.output),read:raw(line.cacheRead),write:raw(line.cacheWrite))
        names=book?.names(for:line.model).joined(separator:", ") ?? ""
        editing=line
        notice=nil
        entering=true
    }
    init(model:Model,rates:SavedRates,currency:String,models:[String],start:Date,addingModel:String?=nil,
         source:RateModelSource?=nil,invalidated:@escaping ()->Void={},close:@escaping ()->Void) {
        self.model=model;self.models=models;self.close=close
        self.invalidated=invalidated
        _original=State(initialValue:rates)
        _source=State(initialValue:source ?? RateModelSource(model))
        let book=rates.book
        _book=State(initialValue:book)
        _lines=State(initialValue:book?.lines ?? [])
        _entering=State(initialValue:book==nil || addingModel != nil)
        _selected=State(initialValue:addingModel ?? (models.count==1 ? models[0]:""))
        _currency=State(initialValue:book?.currency ?? currency)
        _since=State(initialValue:start)
    }
    var body:some View {
        if source.canEdit(model) {editor}
        else {
            Text(Self.interruption).padding(22)
                .onAppear {invalidated();close()}
        }
    }
    private var editor:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(editing != nil ? L("更正模型单价","Correct Model Rates"):entering ? L("添加模型单价","Add Model Rates"):L("本机价表","Local Rates")).font(.system(size:19,weight:.bold))
                Spacer()
                if !entering {
                    Button(L("添加单价","Add Rate")){entering=true;notice=nil}
                }
            }
            if entering {form} else {list}
            if let notice {Label(notice,systemImage:"exclamationmark.circle").foregroundStyle(Color.previewDetail)}
            HStack {
                if working {ProgressView().controlSize(.small)}
                Spacer()
                if entering {
                    Button(L("取消","Cancel")){
                        if book==nil && !changed {close()}
                        else {entering=false;notice=nil;fields=RateInput();names="";editing=nil}
                    }.keyboardShortcut(.cancelAction)
                    Button(editing != nil ? L("应用更正","Apply Changes"):L("添加到价表","Add to Rates")){add()}
                        .keyboardShortcut(.defaultAction)
                        .disabled(fields.isEmpty || selected.trimmingCharacters(in:.whitespaces).isEmpty)
                } else {
                    Button(L("取消","Cancel"),action:close).keyboardShortcut(.cancelAction)
                    Button(changed ? L("保存价表","Save Rates"):L("完成","Done")){
                        if changed && (!source.canEdit(model) || !model.savePricing(book,replacing:original)) {
                            notice=L("未能保存价表。更改仍在此窗口，请核对原价表后再编辑。","Couldn’t save rates. Your edits are still here. Check the saved rates before editing again.")
                        } else {close()}
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .disabled(working).padding(22).frame(width:540)
        .alert(item:$removal) {line in
            let warning=book?.leavesAliases(removing:line.id)==true
                ? L("\n\n别名仍会按这个模型查价。可在价表顶部展开「保留的别名」解除关联。",
                    "\n\nAliases will still use this model for pricing. To unlink them, open Retained Aliases at the top of the list."):""
            return Alert(title:Text(L("移除这项单价？","Remove this rate?")),message:Text(line.model+" · "+line.since+L(" 生效。保存后将重新计算所有订阅。",". Saving recalculates all subscriptions.")+warning),
                  primaryButton:.destructive(Text(L("移除","Remove"))){change{try $0.removing(line.id)}},secondaryButton:.cancel())
        }
    }
    private var form:some View {
        VStack(alignment:.leading,spacing:14) {
            if let editing {
                Text(editing.model+" · "+editing.since+" UTC").font(.headline)
                Text(L("更正会重算该条目适用的历史记录。要保留原价，请改用「添加单价」设置新生效日。","Corrections affect past usage. To keep the old price, add a rate with a new effective date."))
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
                TextField(L("模型别名","Model aliases"),text:$names,prompt:Text(L("多个别名用逗号分隔","Separate aliases with commas")))
                Text(L("别名适用于该模型的所有日期。","Aliases apply to this model across all dates.")).font(ToukenType.detail)
            } else {
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:12) {
                GridRow {
                    Text(L("模型","Model"))
                    HStack {
                        TextField(L("模型标识","Model ID"),text:$selected,prompt:Text(L("与用量记录中的模型名一致","Use the name in your usage records"))).labelsHidden()
                        if !models.isEmpty {
                            Menu(L("选择模型","Choose Model")){
                                ForEach(models,id:\.self){name in Button(name){selected=name}}
                            }.fixedSize()
                        }
                    }
                }
                GridRow {
                    Text(L("生效日期","Effective date"))
                    HStack {
                        DatePicker(L("生效日期","Effective date"),selection:$since,displayedComponents:.date)
                            .environment(\.locale,AppLanguage.locale)
                            .environment(\.timeZone,TimeZone(secondsFromGMT:0)!).labelsHidden()
                        Text("UTC").foregroundStyle(Color.previewDetail)
                        Spacer()
                        Picker(L("币种","Currency"),selection:$currency) {
                            ForEach(ManualSubscription.currencies.contains(currency) ? ManualSubscription.currencies:
                                [currency]+ManualSubscription.currencies,id:\.self){code in Text(code).tag(code)}
                        }.frame(width:126).disabled(book != nil)
                    }
                }
            }
            }
            Divider()
            Text(L("每百万 tokens 的价格","Price per million tokens")).font(.headline)
            Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:10) {
                GridRow {
                    Text(L("普通输入","Uncached input"))
                    TextField(L("普通输入","Uncached input"),text:$fields.input,prompt:Text("—")).labelsHidden()
                    Text(L("输出","Output"))
                    TextField(L("输出","Output"),text:$fields.output,prompt:Text("—")).labelsHidden()
                }
                GridRow {
                    Text(L("缓存读取","Cache reads"))
                    TextField(L("缓存读取","Cache reads"),text:$fields.read,prompt:Text("—")).labelsHidden()
                    Text(L("缓存写入","Cache writes"))
                    TextField(L("缓存写入","Cache writes"),text:$fields.write,prompt:Text("—")).labelsHidden()
                }
            }
            Text(L("未知单价留空，免费项填 0。自定义单价从生效日起优先使用，空白项不补价。","Leave unknown rates blank. Enter 0 for free usage. Custom prices take precedence from the effective date. Blank fields stay unpriced."))
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
            if currency != "USD" {
                Text(L("非美元价表单独计价，不会混用美元参考价或换汇。","Non-USD rates are used on their own, without USD reference prices or currency conversion."))
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.previewDetail)
            }
        }.textFieldStyle(.roundedBorder).preferencesGroup()
    }
    @ViewBuilder private var retainedAliases:some View {
        if let aliases=book?.aliasesWithoutRates,!aliases.isEmpty {
            DisclosureGroup {
                Text(L("右侧模型没有自定义单价。解除后将按左侧原名查价。",
                       "The model on the right has no custom rate. Unlink to look up prices using the original name on the left."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                    .fixedSize(horizontal:false,vertical:true)
                ForEach(aliases) {alias in
                    HStack {
                        Text(alias.name).help(alias.name)
                        Image(systemName:"arrow.right").accessibilityHidden(true)
                        Text(alias.model).help(alias.model)
                        Spacer()
                        Button(L("解除关联","Unlink")){change{try $0.unlinking(alias)}}
                            .fixedSize()
                            .accessibilityLabel(L("解除别名 ","Unlink alias ")+alias.name+L(" 与模型 "," from ")+alias.model)
                    }.lineLimit(1).truncationMode(.middle).padding(.top,4)
                }
            } label:{
                Text(L("保留的别名","Retained Aliases")+" (\(aliases.count))").font(.headline)
            }
            Divider()
        }
    }
    private var list:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(L("每百万 tokens · ","Per million tokens · ")+currency+L("　　未填写的单价显示为 —","    A dash means no rate entered")).foregroundStyle(Color.previewDetail)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    retainedAliases
                    if lines.isEmpty {Text(L("保存后将移除本机价表。","Saving will remove the local price list."))}
                    ForEach(lines){line in
                        HStack(alignment:.firstTextBaseline) {
                            VStack(alignment:.leading,spacing:5) {
                                Text(line.model).font(.headline).textSelection(.enabled)
                                Text(line.since+L(" 生效 · UTC"," UTC")+(line.until.map{L(" · 至 "," · Until ")+$0+L(" 前"," (exclusive)")} ?? ""))
                                Text(L("输入 ","Input ")+amount(line.input)+L("　输出 ","   Output ")+amount(line.output)+L("　缓存读 ","   Cache read ")+amount(line.cacheRead)+L("　缓存写 ","   Cache write ")+amount(line.cacheWrite))
                                    .monospacedDigit().foregroundStyle(Color.previewDetail)
                                if let above=line.above {Text(L("上下文超过 ","Context over ")+AppLanguage.tokens(above))}
                                if let discount=line.discount {Text(L("减免 ","Discount ")+discount.formatted(.percent))}
                            }
                            Spacer()
                            Button {edit(line)} label:{Image(systemName:"pencil")}
                                .help(L("更正单价或设置别名","Correct rates or set aliases"))
                                .accessibilityLabel(L("更正单价或设置别名 ","Correct rates or set aliases for ")+line.model)
                            Button {removal=line} label:{Image(systemName:"trash")}
                                .accessibilityLabel(L("移除 ","Remove ")+line.model+" "+line.since+L(" 的单价"," rate"))
                        }
                        Divider()
                    }
                }
            }.frame(height:280)
        }.preferencesGroup()
    }
    private func amount(_ value:Double?)->String {
        guard let value else {return "—"}
        if value>0 && value<1e-9 {return "<0.000000001"}
        return value.formatted(.number.precision(.fractionLength(0...9)))
    }
    private func apply(_ next:LocalPricing?) {
        removal=nil;editing=nil;names="";book=next;lines=next?.lines ?? [];changed=true
        notice=nil;fields=RateInput();entering=false
    }
    private func add() {
        let base=book,values=fields,model=selected,code=currency,date=since,line=editing,aliases=names
        working=true
        Task {
            defer {working=false}
            do {
                let next=try await Task.detached(priority:.userInitiated) {
                    if let line,let base {
                        let list=aliases.split(whereSeparator:{$0=="," || $0=="，"}).map{$0.trimmingCharacters(in:.whitespaces)}
                        let corrected=try values.correcting(line,in:base)
                        if list.sorted()==base.names(for:line.model) {return corrected}
                        return try corrected.binding(list,to:line.model)
                    }
                    return try values.add(to:base,model:model,currency:code,since:date)
                }.value
                apply(next)
            } catch {notice=error.localizedDescription}
        }
    }
    private func change(_ edit:@escaping @Sendable (LocalPricing)throws->LocalPricing?) {
        guard let base=book else {return}
        working=true
        Task {
            defer {working=false}
            do {
                let next=try await Task.detached(priority:.userInitiated){try edit(base)}.value
                apply(next)
            } catch {notice=error.localizedDescription}
        }
    }
}
