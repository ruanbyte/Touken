import Foundation

// A rate table prices only the recorded token buckets. Subscription fees,
// billing credentials and provider quota never enter the calculation or data.
struct LocalPricing:Sendable {
    static let maxBytes=2*1024*1024
    var currency:String {fx?.code ?? source.currency}
    private var fx:FXQuote?
    private var history=PriceHistory()
    let rateCount:Int
    let data:Data
    private let aliases:[String:String]
    private let rates:[String:[Band]]
    // Keep source order separate from the effective-date lookup index.
    private let source:Book

    struct Line:Identifiable,Sendable {
        let id:Int, model:String, since:String, until:String?, above:Int?, discount:Double?
        let input:Double?, cacheRead:Double?, cacheWrite:Double?, output:Double?
    }
    var lines:[Line] {
        source.rates.enumerated().map {i,r in
            Line(id:i,model:r.model,since:r.since,until:r.until,above:r.above,discount:r.discount,
                 input:r.input,cacheRead:r.cacheRead,cacheWrite:r.cacheWrite,output:r.output)
        }
    }

    // Signed app resources stay separate from the editable book and its import limits.
    // A reference estimate never changes a saved budget, payment or user's rates.
    fileprivate struct Standard:Decodable,Sendable {
        struct Prices:Codable,Sendable,Equatable {
            let input,output:Double
            let cacheRead,cacheWrite:Double?
            var valid:Bool {[input,output,cacheRead,cacheWrite].compactMap{$0}.allSatisfy(LocalPricing.validPrice)}
        }
        struct Model:Codable,Sendable,Equatable {
            let base:Prices,above:Int?,long:Prices?
            enum Keys:String,CodingKey {case above,long}
            init(base:Prices,above:Int?,long:Prices?) {
                self.base=base;self.above=above;self.long=long
            }
            func encode(to encoder:Encoder)throws {
                try base.encode(to:encoder)
                var c=encoder.container(keyedBy:Keys.self)
                try c.encodeIfPresent(above,forKey:.above)
                try c.encodeIfPresent(long,forKey:.long)
            }
            init(from decoder:Decoder)throws {
                base=try Prices(from:decoder)
                let c=try decoder.container(keyedBy:Keys.self)
                above=try c.decodeIfPresent(Int.self,forKey:.above)
                long=try c.decodeIfPresent(Prices.self,forKey:.long)
                guard base.valid, (above==nil && long==nil) || ((above ?? 0)>0 && long?.valid==true) else {throw Problem.rate}
            }
        }
        // Read the reviewed speed supplements only from the signed resource.
        // They are not part of the user's editable book or the P4 history schema.
        struct Speed:Decodable,Sendable {
            struct Long:Decodable,Sendable {let fast:Double?}
            let fast:Double?,ultrafast:Double?,long:Long?,flex:Model?
        }
        let rates:[String:Model],aliases:[String:String],asOf:String
        let speeds:[String:Speed]
        enum Keys:String,CodingKey {case rates,aliases,asOf}
        init(from decoder:Decoder)throws {
            let c=try decoder.container(keyedBy:Keys.self)
            rates=try c.decode([String:Model].self,forKey:.rates)
            aliases=try c.decode([String:String].self,forKey:.aliases)
            asOf=try c.decode(String.self,forKey:.asOf)
            speeds=try c.decode([String:Speed].self,forKey:.rates)
            for (id,speed) in speeds {
                guard [speed.fast,speed.ultrafast,speed.long?.fast].compactMap({$0}).allSatisfy({(1...100).contains($0)}),
                      speed.flex==nil || speed.flex?.above==rates[id]?.above else {throw Problem.rate}
            }
        }
    }
    private var standard:Standard?
    private static let bundled:LocalPricing? = {
        guard let url=Bundle.main.url(forResource:"Standard",withExtension:"json",subdirectory:"PricingAssets"),
              let bytes=try? Data(contentsOf:url), bytes.count<=maxBytes,
              let catalog=try? JSONDecoder().decode(Standard.self,from:bytes),
              !catalog.rates.isEmpty,!catalog.asOf.isEmpty,
              catalog.aliases.allSatisfy({catalog.rates[$0.value] != nil && catalog.rates[$0.key]==nil}),
              var book=try? LocalPricing(book:Book(currency:"USD",aliases:nil,rates:[])) else {return nil}
        book.standard=catalog
        return book
    }()
    static func savedRates(in preferences:UserDefaults?)->Data? {
        guard let value=preferences?.object(forKey:preferenceKey) else {return nil}
        return value as? Data ?? Data()
    }
    fileprivate static var catalog:Standard? {bundled?.standard}
    static var bundledDate:String? {catalog?.asOf}
    static func effective(custom:Data?,history:PriceHistory = .init(),fx:FXQuote? = nil)->LocalPricing? {
        // A damaged custom book must not be silently replaced with different rates.
        var book:LocalPricing
        if let custom {
            guard let saved=try? LocalPricing(data:custom) else {return nil}
            book=saved
        } else {
            guard let bundled else {return nil}
            book=bundled
        }
        guard book.currency=="USD" else {return book}
        book.standard=catalog
        if history.valid {book.history=history}
        if let fx,fx.rate.isFinite,fx.rate>0,fx.rate<=1_000_000,
           fx.code != "USD",fx.code.utf8.count==3,fx.code.utf8.allSatisfy({(65...90).contains($0)}) {
            book.fx=fx
        }
        return book
    }
    struct Summary:Sendable {
        fileprivate(set) var pricedTokens=0,totalTokens=0
        fileprivate(set) var input=0.0,cacheRead=0.0,cacheWrite=0.0,output=0.0
        fileprivate(set) var standardCount=0
        fileprivate(set) var onlineCount=0
        fileprivate(set) var fastCount=0,ultraCount=0,flexCount=0,unknownSpeed=0,unlistedSpeed=0
        fileprivate(set) var hourTokens=0,assumedShortTokens=0
        fileprivate(set) var fx:FXQuote?
        fileprivate(set) var referenceDate:String?
        var coverage:Double? {totalTokens>0 ? Double(pricedTokens)/Double(totalTokens):nil}
        // Round the completed aggregate, never individual calls.
        var knownEquivalent:Double {
            let sum=input+cacheRead+cacheWrite+output
            return sum>=1e-9 ? (sum*1e9).rounded()/1e9:sum
        }
        fileprivate(set) var priced=0, missingRate=0, missingModel=0, missingDetail=0, missingTime=0, missingCall=0
        var unpriced:Int {missingRate+missingModel+missingDetail+missingTime+missingCall}
        var equivalent:Double? {priced>0 && unpriced==0 ? knownEquivalent:nil}
    }
    private enum Problem:LocalizedError {
        case alias, size, format, currency, rate, duplicate, linked, model, amount, empty, date, occupied, changed
        var errorDescription:String? {
            switch self {
            case .alias:return L("别名重复、无效或已用于其他模型。","An alias is invalid, repeated, or already in use.")
            case .size:return L("价表最多 2 MB，价格和模型别名各不超过 4,096 条。","Use a file up to 2 MB with no more than 4,096 prices and 4,096 model aliases.")
            case .format:return L("无法读取价表。请选择含 currency 和 rates 的 JSON 文件。","Can’t read this price list. Choose a JSON file with currency and rates.")
            case .currency:return L("请使用统一的三位大写币种代码。","Use the same three-letter uppercase currency code throughout.")
            case .rate:return L("请核对模型标识、价格、生效日期、上下文档位和折扣。","Check model IDs, prices, effective dates, context tiers, and discounts.")
            case .duplicate:return L("同一模型、生效日和上下文档位只能有一项价格。","Use one price per model, effective date, and context tier.")
            case .linked:return L("此文件含跨工具的账单关联。请用原始快照在终端核算，避免重复计价。","This file links charges across tools. Use the original snapshot in Terminal to avoid counting charges twice.")
            case .model:return L("请选择列表中的模型，或输入有效的模型标识。","Choose a model from the list or enter a valid model ID.")
            case .amount:return L("单价应为零或正数，请检查金额和小数点。","Prices must be zero or higher. Check the amount and decimal separator.")
            case .empty:return L("请至少填写一项单价。未知的单价可以留空。","Enter at least one rate. Leave unknown prices blank.")
            case .date:return L("生效日期无效。请按年、月、日填写，例如 2026-03-01。","Enter a valid date in YYYY-MM-DD format, such as 2026-03-01.")
            case .occupied:return L("该模型在这一天已有价格。请选择其他生效日期，或先移除原价格。","A rate already exists for that model and date. Choose another date or remove the existing rate.")
            case .changed:return L("这项价格已不存在，请重新选择。","This rate no longer exists. Select another one.")
            }
        }
    }

    private struct Rate:Codable,Sendable {
        let model:String, since:String, until:String?, currency:String?
        let above:Int?
        let input:Double?, cacheRead:Double?, cacheWrite:Double?, output:Double?, discount:Double?
    }
    // Never store the original JSON. Only the explicitly typed subset survives.
    private struct Book:Codable,Sendable {
        let currency:String
        var aliases:[String:String]?
        var rates:[Rate]
        struct Charge:Codable,Sendable {}
        var sameCharges:[Charge]?
    }
    private struct Key:Hashable {let since:Date, above:Int?}
    private struct Band:Sendable {let since:Date, until:Date?, rate:Rate}

    private static func identifier(_ name:String)->Bool {
        if name=="Gemini 3.1 Pro (High)" || name=="Gemini 3.5 Flash (High)" {return true}
        return name.utf8.count<=128 && !name.lowercased().hasPrefix("sk-") &&
            name.range(of:#"\A[A-Za-z0-9][A-Za-z0-9._:+-]*\z"#,options:.regularExpression) != nil
    }
    static func canonicalModel(_ name:String,in book:LocalPricing?)->String? {
        func usable(_ name:String)->Bool {
            identifier(name) && !["unknown","auto","default","null","none"].contains(name.lowercased())
        }
        guard usable(name) else {return nil}
        let model=book?.aliases[name] ?? name
        // The portable reader resolves one alias only. Avoid silently
        // following a second mapping when a picker offers its resolved value.
        guard usable(model), (book?.aliases[model] ?? model)==model else {return nil}
        return model
    }
    private static func validPrice(_ amount:Double)->Bool {
        amount.isFinite && (0...9_007_199_254_740_991).contains(amount)
    }
    static func adding(to existing:LocalPricing?,currency:String,model:String,since:String,
                       input:Double?,cacheRead:Double?,cacheWrite:Double?,output:Double?) throws->LocalPricing {
        guard let model=canonicalModel(model,in:existing) else {throw Problem.model}
        var book=existing?.source ?? Book(currency:currency,aliases:nil,rates:[])
        guard book.currency==currency else {throw Problem.currency}
        let prices=[input,cacheRead,cacheWrite,output].compactMap{$0}
        guard !prices.isEmpty else {throw Problem.empty}
        guard prices.allSatisfy(validPrice) else {throw Problem.amount}
        guard !book.rates.contains(where:{$0.model==model && $0.since==since}) else {throw Problem.occupied}
        book.rates.append(Rate(model:model,since:since,until:nil,currency:nil,above:nil,input:input,
                               cacheRead:cacheRead,cacheWrite:cacheWrite,output:output,discount:nil))
        return try LocalPricing(book:book)
    }
    // A correction edits only the selected row. Creating a later effective
    // date remains a separate action, so previous rates are retained.
    func correcting(_ id:Int,input:Double?,read:Double?,write:Double?,output:Double?) throws->LocalPricing {
        guard source.rates.indices.contains(id) else {throw Problem.changed}
        let old=source.rates[id]
        var next=source
        next.rates[id]=Rate(model:old.model,since:old.since,until:old.until,currency:old.currency,
            above:old.above,input:input,cacheRead:read,cacheWrite:write,output:output,discount:old.discount)
        return try LocalPricing(book:next)
    }
    func names(for model:String)->[String] {aliases.filter{$0.value==model}.keys.sorted()}
    // A retained mapping can intentionally point at a bundled reference price.
    // Keep it editable even when there is no longer a rate row to edit.
    struct Alias:Identifiable,Equatable,Sendable {
        let name:String,model:String
        var id:String {name}
    }
    var aliasesWithoutRates:[Alias] {
        aliases.compactMap {name,model in
            rates[model]==nil ? Alias(name:name,model:model):nil
        }.sorted {$0.name<$1.name}
    }
    func leavesAliases(removing id:Int)->Bool {
        guard source.rates.indices.contains(id),rateCount>1 else {return false}
        let model=source.rates[id].model
        return rates[model]?.count==1 && aliases.values.contains(model)
    }
    func unlinking(_ alias:Alias)throws->LocalPricing {
        guard aliases[alias.name]==alias.model,rates[alias.model]==nil else {throw Problem.alias}
        var next=source
        next.aliases?.removeValue(forKey:alias.name)
        if next.aliases?.isEmpty==true {next.aliases=nil}
        return try LocalPricing(book:next)
    }
    func binding(_ names:[String],to model:String)throws->LocalPricing {
        guard rates[model] != nil,Self.canonicalModel(model,in:self)==model else {throw Problem.model}
        var next=source
        var map=aliases.filter{$0.value != model}
        for name in names {
            guard name != model,map[name]==nil,rates[name]==nil,
                  Self.canonicalModel(name,in:nil)==name,!map.values.contains(name) else {throw Problem.alias}
            map[name]=model
        }
        next.aliases=map.isEmpty ? nil:map
        return try LocalPricing(book:next)
    }
    func removing(_ id:Int) throws->LocalPricing? {
        guard source.rates.indices.contains(id) else {throw Problem.changed}
        var book=source
        book.rates.remove(at:id)
        return book.rates.isEmpty ? nil:try LocalPricing(book:book)
    }

    init(data:Data) throws {
        guard data.count<=Self.maxBytes else {throw Problem.size}
        guard var book=try? JSONDecoder().decode(Book.self,from:data), !book.rates.isEmpty else {throw Problem.format}
        guard book.sameCharges?.isEmpty != false else {throw Problem.linked}
        book.sameCharges=nil
        try self.init(book:book)
    }
    private init(book:Book) throws {
        guard book.rates.count<=4096,(book.aliases?.count ?? 0)<=4096 else {throw Problem.size}
        guard book.currency.utf8.count==3,book.currency.utf8.allSatisfy({(65...90).contains($0)}) else {throw Problem.currency}
        let aliases=book.aliases ?? [:]
        guard aliases.allSatisfy({Self.identifier($0.key) && Self.identifier($0.value)}) else {throw Problem.rate}
        let date=DateFormatter()
        date.locale=Locale(identifier:"en_US_POSIX")
        date.timeZone=TimeZone(secondsFromGMT:0)
        date.dateFormat="yyyy-MM-dd"
        date.isLenient=false
        func boundary(_ text:String)throws->Date {
            guard text.utf8.count==10,let d=date.date(from:text),date.string(from:d)==text else {throw Problem.date}
            return d
        }
        var keys=[String:Set<Key>]()
        var groups=[String:[Band]]()
        for r in book.rates {
            let start=try boundary(r.since),end=try r.until.map(boundary)
            // A redirect would bypass this model's explicit rates on every
            // lookup. Keep harmless identity mappings from older imports.
            if let target=aliases[r.model],target != r.model {throw Problem.alias}
            guard r.currency==nil || r.currency==book.currency else {throw Problem.currency}
            let parts=[r.input,r.cacheRead,r.cacheWrite,r.output].compactMap{$0}
            guard Self.identifier(r.model),end.map({start<$0}) ?? true,
                  (0...9_007_199_254_740_991).contains(r.above ?? 0),
                  (0...1).contains(r.discount ?? 0),!parts.isEmpty,
                  parts.allSatisfy(Self.validPrice) else {throw Problem.rate}
            guard keys[r.model,default:[]].insert(Key(since:start,above:r.above)).inserted else {throw Problem.duplicate}
            groups[r.model,default:[]].append(Band(since:start,until:end,rate:r))
        }
        self.rates=groups.mapValues {list in
            list.sorted {a,b in a.since==b.since ? (a.rate.above ?? -1)>(b.rate.above ?? -1):a.since>b.since}
        }
        self.aliases=aliases
        self.source=book
        self.rateCount=book.rates.count
        let encoder=JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.data=try encoder.encode(book)
        guard self.data.count<=Self.maxBytes else {throw Problem.size}
    }

    func value(_ events:[Event])->Summary {
        var result=Summary()
        for event in events {add(event.row,to:&result)}
        return result
    }

    fileprivate enum Service:Sendable {case standard,fast,ultrafast,flex,unknown,unlisted}
    fileprivate enum Charge:Sendable {
        case missingTime,missingCall,missingModel,missingRate,missingDetail,ambiguous
        case priced(Double,Double,Double,Double,reference:Bool,online:Bool,Service,hour:Int,shortEstimate:Int)
    }
    func add(_ row:MeasureRow,to result:inout Summary) {
        include(charge(row),tokens:row.total,to:&result)
    }
    fileprivate func include(_ charge:Charge,tokens:Int,to result:inout Summary) {
        result.fx=fx
        result.totalTokens+=tokens
        switch charge {
        case .missingTime:result.missingTime+=1
        case .missingCall:result.missingCall+=1
        case .missingModel:result.missingModel+=1
        case .missingRate:result.missingRate+=1
        case .missingDetail,.ambiguous:result.missingDetail+=1
        case let .priced(input,read,write,output,reference,online,service,hour,short):
            result.input+=input;result.cacheRead+=read;result.cacheWrite+=write;result.output+=output
            if reference {
                result.standardCount+=1
                if online {result.onlineCount+=1} else {result.referenceDate=history.baselineDate ?? standard?.asOf}
            }
            switch service {
            case .fast:result.fastCount+=1
            case .ultrafast:result.ultraCount+=1
            case .flex:result.flexCount+=1
            case .unknown:result.unknownSpeed+=1
            case .unlisted:result.unlistedSpeed+=1
            case .standard:break
            }
            result.hourTokens+=hour;result.assumedShortTokens+=short
            result.pricedTokens+=tokens;result.priced+=1
        }
    }
    fileprivate func charge(_ row:MeasureRow)->Charge {
        charge(row,speed:row.pricingSpeed,oneHour:row.hourWrite)
    }
    #if CANDIDATE_TEST
    func estimate(_ row:MeasureRow,speed:String?,oneHour:Int?)->Summary {
        var result=Summary()
        include(charge(row,speed:speed,oneHour:oneHour),tokens:row.total,to:&result)
        return result
    }
    #endif
    private func charge(_ row:MeasureRow,speed:String?,oneHour:Int?)->Charge {
        let name=row.model
        guard !row.archiveTime else {return .missingTime}
        guard !row.cumulative else {return .missingCall}
        guard !name.isEmpty,name != "—" else {return .missingModel}
        let target=aliases[name] ?? name
        let id=standard?.aliases[target] ?? target
        let context=row.total-row.output
        let input,read,write,output:Double?
        let discount:Double,reference:Bool
        var online=false,service=Service.standard,weight=1.0,hour=0,shortEstimate=0
        if let list=rates[target] ?? rates[id],
           let band=list.first(where:{row.date >= $0.since && ($0.until.map{row.date<$0} ?? true)}) {
            // Keep custom UTC intervals, tier order and explicit blanks intact. Never
            // borrow a missing bucket from a different pricing source.
            let match = context>(band.rate.above ?? -1) ? band:list.first {
                row.date >= $0.since && ($0.until.map{row.date<$0} ?? true) && context>($0.rate.above ?? -1)
            }
            let r=match?.rate
            input=r?.input;read=r?.cacheRead;write=r?.cacheWrite;output=r?.output
            discount=r?.discount ?? 0;reference=false
            if match==nil && row.missing.isEmpty {return .missingRate}
        } else if let fallback=standard?.rates[id] {
            // CodeBurn models.ts calculateCost / tieredCostsFor. The whole
            // prompt selects the band, including both forms of cache writes.
            let observed=history.price(id,at:row.date)
            let r=observed ?? history.initial(id) ?? fallback
            online=observed != nil
            let long=context>(r.above ?? Int.max)
            var price=long ? r.long:r.base
            let speeds=standard?.speeds[id]
            switch speed {
            case "fast":
                let multiplier=(long ? speeds?.long?.fast:nil) ?? speeds?.fast ?? 1
                if multiplier>1 {service = .fast;weight=multiplier}
                else {service = .unlisted}
            case "ultrafast":
                if let multiplier=speeds?.ultrafast,multiplier>1 {service = .ultrafast;weight=multiplier}
                else {service = .unlisted}
            case "flex":
                if let flex=speeds?.flex {
                    price=long ? flex.long:flex.base
                    service = .flex
                    online=false
                } else {service = .unlisted}
            case "standard":break
            default:service = .unknown
            }
            // CodeBurn ONE_HOUR_CACHE_WRITE_MULTIPLIER_FROM_FIVE_MINUTE_RATE.
            // One-hour tokens are already part of the total. An explicit
            // custom rate defines its own terms and never gets this surcharge.
            if row.write>0 && id.hasPrefix("claude-") {
                if let value=oneHour {
                    guard value>=0,value<=row.write else {return .missingDetail}
                    hour=value
                } else {shortEstimate=row.write}
            }
            input=price?.input;read=price?.cacheRead;write=price?.cacheWrite;output=price?.output
            discount=0;reference=true
        } else {return .missingRate}
        guard row.missing.isEmpty else {return .missingDetail}
        guard row.input==0 || input != nil,row.read==0 || read != nil,
              row.write==0 || write != nil,row.output==0 || output != nil else {return .missingRate}
        let factor=(1-discount)*weight*(fx?.rate ?? 1)/1_000_000
        return .priced(Double(row.input)*(input ?? 0)*factor,Double(row.read)*(read ?? 0)*factor,
                       (Double(row.write-hour)+1.6*Double(hour))*(write ?? 0)*factor,
                       Double(row.output)*(output ?? 0)*factor,reference:reference,online:online,service,
                       hour:hour,shortEstimate:shortEstimate)
    }
}

// A query groups the same events in several ways. Resolve prices once for
// its immutable snapshot, without writing amounts into events or the vault.
struct CostContext:Sendable {
    let table:LocalPricing
    var incomplete:Bool
    private var charges=[String:LocalPricing.Charge]()
    init(table:LocalPricing,incomplete:Bool) {self.table=table;self.incomplete=incomplete}
    func scoped(_ partial:Bool)->Self {
        var copy=self;copy.incomplete=partial;return copy
    }
    mutating func prepare(_ events:[Event])throws {
        // Short lists cost less than constructing an index. IDs shared by
        // two clients or repeated in a report are never safe cache keys.
        charges.removeAll(keepingCapacity:true)
        guard events.count>=64 else {return}
        charges.reserveCapacity(events.count)
        for (i,event) in events.enumerated() {
            if i%512==0 {try Task.checkCancellation()}
            let row=event.row
            if charges.updateValue(table.charge(row),forKey:row.id) != nil {charges[row.id] = .ambiguous}
        }
    }
    func add(_ row:MeasureRow,to cost:inout PreviewQuery.Cost?) {
        if cost==nil {cost = .init(summary:.init(),currency:table.currency,incomplete:incomplete)}
        switch charges[row.id] {
        case nil,.ambiguous:table.add(row,to:&cost!.summary)
        case let price?:table.include(price,tokens:row.total,to:&cost!.summary)
        }
    }
    func value(_ events:[Event])->PreviewQuery.Cost? {
        var cost:PreviewQuery.Cost?
        for e in events {add(e.row,to:&cost)}
        return cost
    }
}

// Store the original anchors and only the price changes that follow. The observation time
// controls future calls, never the provider's presumed retroactive change date.
struct PriceHistory:Codable,Sendable {
    static let maxBytes=16*1024*1024
    private typealias Model=LocalPricing.Standard.Model
    private typealias Prices=LocalPricing.Standard.Prices
    private struct Change:Codable,Sendable {
        let observed:Date, price:Model
    }
    // Persist the original anchors too. A later app bundle can already
    // contain the first price we observed online, even for a retired tier.
    private var baseline=[String:Model]()
    fileprivate private(set) var baselineDate:String?
    fileprivate func initial(_ id:String)->LocalPricing.Standard.Model? {baseline[id]}
    private var versions:[String:[Change]]=[:]
    private var feedCount=0
    private(set) var checked:Date?
    var changeCount:Int {versions.values.reduce(0){$0+$1.count}}

    fileprivate func price(_ id:String,at date:Date)->LocalPricing.Standard.Model? {
        guard let changes=versions[id] else {return nil}
        // The newest observation is the usual hit. Find older ones in log time.
        if let newest=changes.last,newest.observed<=date {return newest.price}
        var low=0,high=changes.count
        while low<high {
            let middle=(low+high)/2
            if changes[middle].observed<=date {low=middle+1} else {high=middle}
        }
        return low>0 ? changes[low-1].price:nil
    }

    // Recheck persisted versions against the signed catalog as well as the
    // previous price. A sequence of small increases must not bypass the limit.
    private static func plausible(_ price:Model,after prior:Model,factor:Double)->Bool {
        func matches(_ x:Double?,_ y:Double?)->Bool {
            guard let x,let y else {return x==y}
            return x.isFinite && x>=0 && x<=1_000_000 && x>=y/factor && x<=y*factor
        }
        func matchesBand(_ a:Prices?,_ b:Prices?)->Bool {
            guard let a,let b else {return a==b}
            return matches(a.input,b.input) && matches(a.output,b.output) &&
                matches(a.cacheRead,b.cacheRead) && matches(a.cacheWrite,b.cacheWrite)
        }
        return price.above==prior.above && matchesBand(price.base,prior.base) && matchesBand(price.long,prior.long)
    }
    var valid:Bool {
        guard let checked else {return versions.isEmpty && feedCount==0 && baseline.isEmpty && baselineDate==nil}
        guard let catalog=LocalPricing.catalog,(1_000...50_000).contains(feedCount),
              checked.timeIntervalSince1970.isFinite,checked.timeIntervalSince1970>0,
              checked<=Date().addingTimeInterval(300),changeCount<=16_384 else {return false}
        guard let day=baselineDate,day.utf8.count==10,day.range(of:#"^\d{4}-\d{2}-\d{2}$"#,options:.regularExpression) != nil,
              !baseline.isEmpty,baseline.count<=4096 else {return false}
        for (key,anchor) in baseline {
            guard let signed=catalog.rates[key],Self.plausible(anchor,after:signed,factor:16) else {return false}
        }
        for (id,list) in versions {
            guard let initial=baseline[id],!list.isEmpty else {return false}
            var previous=initial,stamp=Date(timeIntervalSince1970:0)
            for c in list {
                guard stamp<c.observed,c.observed<=checked,c.price != previous,
                      Self.plausible(c.price,after:previous,factor:4),
                      Self.plausible(c.price,after:initial,factor:16) else {return false}
                previous=c.price;stamp=c.observed
            }
        }
        return true
    }

    private enum Invalid:Error {case feed,rate}
    mutating func update(_ data:Data,at now:Date)throws {
        guard data.count<=Self.maxBytes,let catalog=LocalPricing.catalog,
              now>(checked ?? Date(timeIntervalSince1970:0)),
              let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              (1_000...50_000).contains(raw.count),raw.count*4>=feedCount*3 else {throw Invalid.feed}
        var candidate=self
        if candidate.baselineDate==nil {candidate.baselineDate=catalog.asOf}
        for (id,rate) in catalog.rates where candidate.baseline[id]==nil {candidate.baseline[id]=rate}
        var accepted=0,changed=0
        // Only the signed provider/model aliases identify maker rows. Never
        // downscope a reseller key, learn an alias from the network or persist
        // arbitrary fields. OpenAI and Anthropic publish bare keys in LiteLLM.
        for (alias,id) in catalog.aliases {
            let pieces=alias.split(separator:"/")
            guard pieces.count==2,pieces[1]==id,let initial=catalog.rates[id] else {continue}
            let maker=String(pieces[0])
            let key=maker=="openai" || maker=="anthropic" ? id:alias
            guard let rawRow=raw[key] else {continue} // A missing row keeps its last valid version.
            guard let row=rawRow as? [String:Any],row["litellm_provider"] as? String==maker,
                  let mode=row["mode"] as? String,mode=="chat" || mode=="responses" else {throw Invalid.feed}
            let price=try Self.parse(row,model:id,above:initial.above)
            let prior=versions[id]?.last?.price ?? candidate.baseline[id] ?? initial
            accepted+=1
            guard price != prior else {continue}
            candidate.versions[id,default:[]].append(Change(observed:now,price:price))
            changed+=1
        }
        candidate.feedCount=raw.count
        candidate.checked=now
        // Count known rows as well as total rows. Unrelated additions cannot
        // conceal the deletion of a substantial part of our maker catalog.
        guard accepted*5>=catalog.rates.count*4,changed*3<=accepted,candidate.valid else {throw Invalid.feed}
        self=candidate
    }

    // Adapted from CodeBurn src/models.ts parseLiteLLMEntry and tier lookup
    // (MIT, © 2026 AgentSeal). Keep only standard USD text rates and signed
    // tier boundaries. Speed, batch and longer cache retention are separate.
    private static func parse(_ row:[String:Any],model:String,above:Int?)throws->Model {
        let fields=["input_cost_per_token","output_cost_per_token","cache_read_input_token_cost","cache_creation_input_token_cost"]
        // CodeBurn prices Grok 4.6 at the higher rate starting at 200,000.
        // Its signed exclusive bound is 199,999 rather than 200,000.
        let threshold=model=="grok-4.6" ? 200_000:above
        let suffix=threshold.map{"_above_\($0/1000)k_tokens"}
        for name in row.keys where name.hasSuffix("k_tokens") {
            for field in fields where name.hasPrefix(field+"_above_") {
                // "..._above_12hr_above_272k_tokens" is a retention
                // surcharge, not a second standard prompt threshold.
                let digits=name.dropFirst(field.count+7).dropLast(8)
                guard !digits.isEmpty,digits.utf8.allSatisfy({(48...57).contains($0)}) else {continue}
                guard let suffix,name==field+suffix else {throw Invalid.rate}
            }
        }
        func band(_ suffix:String)throws->Prices {
            func rate(_ key:String)throws->Double? {
                guard let value=row[key+suffix],!(value is NSNull) else {return nil}
                guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue.isFinite,(0...1).contains(n.doubleValue) else {throw Invalid.rate}
                // Normalize conversion noise to avoid fake price changes.
                // The smallest supported unit is one billionth USD/million.
                let scaled=(n.doubleValue*1e15).rounded()/1e9
                guard n.doubleValue==0 || scaled>0 else {throw Invalid.rate}
                return scaled
            }
            guard let input=try rate(fields[0]),let output=try rate(fields[1]),input>0,output>0 else {throw Invalid.rate}
            return try Prices(input:input,output:output,cacheRead:rate(fields[2]),cacheWrite:rate(fields[3]))
        }
        return try Model(base:band(""),above:above,long:suffix.map(band))
    }
}
