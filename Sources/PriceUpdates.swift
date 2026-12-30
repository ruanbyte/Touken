import Foundation
import Observation

// FX validation, timeouts, 24-hour cache and symbols adapted from CodeBurn
// mac/Sources/CodeBurnMenubar/CurrencyState.swift (AgentSeal, MIT, see
// CodeBurn-Notices.txt). Use Frankfurter v2 for the pair and publication date.
struct FXQuote:Codable,Sendable,Equatable {
    let code:String, rate:Double, date:String
    private static let minValidFXRate:Double=0.0001
    private static let maxValidFXRate:Double=1_000_000
    static func parse(_ data:Data,code:String,now:Date)throws->FXQuote {
        struct Response:Decodable {let base,quote,date:String;let rate:Double}
        let response=try JSONDecoder().decode(Response.self,from:data)
        let value=FXQuote(code:response.quote,rate:response.rate,date:response.date)
        guard response.base=="USD",value.valid(for:code,at:now) else {throw URLError(.cannotParseResponse)}
        return value
    }
    func valid(for requested:String,at now:Date)->Bool {
        guard code==requested,code != "USD",PriceUpdates.currencies.contains(code),
              rate.isFinite,rate>=Self.minValidFXRate,rate<=Self.maxValidFXRate else {return false}
        let format=ISO8601DateFormatter()
        format.formatOptions=[.withFullDate]
        guard let day=format.date(from:date),format.string(from:day)==date else {return false}
        // Check freshness at retrieval, not when reusing a verified quote offline.
        return (-86400...14*86400).contains(now.timeIntervalSince(day))
    }
    static func unit(_ code:String)->String {
        ["USD":"$","CNY":"¥","HKD":"HK$","EUR":"€","GBP":"£","JPY":"JP¥","KRW":"₩",
         "INR":"₹","SGD":"S$","CAD":"CA$","AUD":"A$","TWD":"NT$"][code] ?? code+" "
    }
    var detail:String {"1 USD ≈ "+rate.formatted(.number.precision(.significantDigits(1...7)))+" "+code+" · "+date+" · Frankfurter"}
}

// One immutable snapshot for all aggregations of a dashboard or menu query.
// Payment/budget logic continues to use only the explicitly saved custom book.
struct EstimateSource:Sendable {
    let custom:Data?
    let history:PriceHistory
    let quote:FXQuote?
    func table()->LocalPricing? { LocalPricing.effective(custom:custom,history:history,fx:quote) }
}

enum PriceRequest:Equatable,Sendable {
    case catalog, fx(String)
    var limit:Int {self == .catalog ? PriceHistory.maxBytes:8192}
    var url:URL? {
        switch self {
        case .catalog:return URL(string:"https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")
        case .fx(let code):
            guard PriceUpdates.currencies.contains(code),code != "USD" else {return nil}
            return URL(string:"https://api.frankfurter.dev/v2/rate/USD/"+code)
        }
    }
}

private final class PriceTransfer:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
    static func fetch(_ request:PriceRequest) async throws->Data {
        try Task.checkCancellation()
        guard let url=request.url else {throw URLError(.badURL)}
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=10
        config.timeoutIntervalForResource=30
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.urlCache=nil
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        let session=URLSession(configuration:config,delegate:PriceTransfer(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        try Task.checkCancellation()
        let (stream,response)=try await session.bytes(from:url)
        let limit=request.limit
        guard let http=response as? HTTPURLResponse,http.statusCode==200,http.url==url,
              http.expectedContentLength<=limit else {throw URLError(.badServerResponse)}
        var data=Data()
        data.reserveCapacity(http.expectedContentLength>0 ? Int(http.expectedContentLength):limit)
        for try await byte in stream {
            guard data.count<limit else {throw URLError(.dataLengthExceedsMaximum)}
            data.append(byte)
            if data.count%65536==0 {try Task.checkCancellation()}
        }
        try Task.checkCancellation()
        return data
    }
}

@Observable final class PriceUpdates {
    static let currencies=["USD","CNY","EUR","GBP","HKD","JPY","SGD","CAD","AUD","KRW","INR","TWD"]
    static let ttl:TimeInterval=24*3600
    static let optionsKey="apiEstimateOptions1", historyKey="apiPriceHistory1", fxKey="apiExchangeRates1"
    private struct Options:Codable {
        var enabled=true,automatic=false,useBundled=false
        var currency="USD"
    }
    private struct Cached:Codable,Sendable {
        let quote:FXQuote,savedAt:Date
    }
    private var options=Options()
    private var history=PriceHistory()
    private var cache=[String:Cached]()
    private(set) var revision=0
    private(set) var busy=false
    private(set) var status:String?
    private(set) var customCurrency:String?
    var enabled:Bool {options.enabled}
    var automatic:Bool {options.automatic}
    var currency:String {options.currency}
    var useBundled:Bool {options.useBundled}
    var checked:Date? {history.checked}
    var changeCount:Int {history.changeCount}
    var quote:FXQuote? {usesUSD ? cache[currency]?.quote:nil}
    private var usesUSD:Bool {customCurrency==nil || customCurrency=="USD"}
    var source:EstimateSource {
        EstimateSource(custom:LocalPricing.savedRates(in:preferences),history:useBundled ? .init():history,quote:quote)
    }
    @ObservationIgnored private let preferences:UserDefaults?
    @ObservationIgnored weak var owner:Model?
    @ObservationIgnored private var wake:Task<Void,Never>?
    @ObservationIgnored private var work:Task<Void,Never>?
    @ObservationIgnored private var retryAfter=Date.distantPast
    typealias Fetch = @Sendable (PriceRequest) async throws->Data
    @ObservationIgnored var fetch:Fetch = {try await PriceTransfer.fetch($0)}

    init(_ prefs:UserDefaults?) {
        preferences=prefs
        guard let prefs else {return}
        let decoder=JSONDecoder(),now=Date()
        if let raw=prefs.data(forKey:Self.optionsKey),let value=try? decoder.decode(Options.self,from:raw),
           Self.currencies.contains(value.currency),!(value.automatic && value.useBundled) {options=value}
        if let raw=prefs.data(forKey:Self.fxKey),raw.count<=32768,
           let saved=try? decoder.decode([String:Cached].self,from:raw) {
            cache=saved.filter {key,item in item.savedAt<=now && item.quote.valid(for:key,at:item.savedAt)}
        }
        if prefs.object(forKey:Self.historyKey) != nil {
            if let raw=prefs.data(forKey:Self.historyKey),raw.count<=LocalPricing.maxBytes,
               let saved=try? decoder.decode(PriceHistory.self,from:raw),saved.valid,
               let date=saved.checked,date<=now {
                history=saved
            } else {
                status=L("价格缓存无效，已回退到内置单价。","Invalid price cache. Using bundled rates.")
            }
        }
        if let data=LocalPricing.savedRates(in:prefs) {
            struct Header:Decodable {let currency:String}
            customCurrency=(try? decoder.decode(Header.self,from:data))?.currency
        }
    }
    @MainActor var permitted:Bool {
        guard let owner else {return false}
        return enabled && owner.connected && !owner.privacy && !owner.readingBlocked &&
            !owner.clearing && owner.rules.allSuspended==nil
    }
    @MainActor func stop() {
        wake?.cancel();wake=nil
        work?.cancel();work=nil;busy=false
    }
    @MainActor private func changed(reprice:Bool=true) {
        stop()
        persistOptions()
        status=nil;retryAfter = .distantPast
        if reprice {revision+=1}
        schedule()
    }
    @MainActor func customChanged(_ code:String?) {
        customCurrency=code
        stop();status=nil;schedule()
    }
    @MainActor func setEnabled(_ value:Bool) {
        guard value != enabled else {return}
        options.enabled=value;changed()
    }
    @MainActor func setAutomatic(_ value:Bool) {
        guard value != automatic else {return}
        let previous=useBundled
        options.automatic=value
        if value {options.useBundled=false}
        changed(reprice:previous != useBundled)
    }
    @MainActor func select(_ code:String) {
        guard Self.currencies.contains(code),code != currency else {return}
        options.currency=code;changed()
    }
    @MainActor func restoreBundled() {options.automatic=false;options.useBundled=true;changed()}
    @MainActor func resumeHistory() {options.useBundled=false;changed()}
    @MainActor func refresh() {start(manual:true)}
    private var needsFX:Bool {usesUSD && currency != "USD"}
    private func deadline(_ saved:Date?)->Date {saved?.addingTimeInterval(Self.ttl) ?? .distantPast}
    @MainActor func schedule() {
        guard permitted else {stop();return}
        guard automatic,!busy,wake==nil else {return}
        let next=min(deadline(checked),needsFX ? deadline(cache[currency]?.savedAt):.distantFuture)
        let delay=max(next,retryAfter).timeIntervalSinceNow
        if delay<=0 {start(manual:false);return}
        wake=Task { @MainActor [weak self] in
            do {try await Task.sleep(for:.seconds(min(delay,Self.ttl)))} catch {return}
            self?.wake=nil;self?.schedule()
        }
    }
    @MainActor private func start(manual:Bool) {
        guard permitted,!busy,manual || automatic else {return}
        wake?.cancel();wake=nil
        let now=Date(),code=currency
        let prices=manual || deadline(checked)<=now
        let exchange=needsFX && (manual || deadline(cache[code]?.savedAt)<=now)
        guard prices || exchange else {return}
        let old=history,load=fetch,prior=cache[code]?.quote
        busy=true;status=nil
        work=Task { @MainActor [weak self] in
            // Permission can change before the actor first runs this task.
            guard !Task.isCancelled else {return}
            guard self?.permitted==true else {self?.stop();return}
            // Never send model names, usage records or the user's custom price list.
            async let rates=Self.downloadHistory(old,needed:prices,load:load)
            async let fx=Self.downloadQuote(code,prior:prior,needed:exchange,load:load)
            let (catalog,quote)=await (rates,fx)
            guard !Task.isCancelled,let self else {return}
            self.busy=false;self.work=nil
            guard self.permitted,code==self.currency else {return}
            var messages=[String]()
            if prices {
                if let (new,data)=catalog {
                    self.preferences?.set(data,forKey:Self.historyKey)
                    self.history=new
                } else {
                    messages.append(L("价表未更新，继续使用原单价。","Price update failed. Previous rates are still in use."))
                }
            }
            if exchange {
                if let quote {
                    self.cache[code]=Cached(quote:quote,savedAt:Date())
                    if let data=try? JSONEncoder().encode(self.cache) {self.preferences?.set(data,forKey:Self.fxKey)}
                } else {
                    messages.append(self.quote==nil ? L("汇率不可用，仍以美元显示。","No exchange rate available. Showing USD."):
                        L("汇率未更新，沿用上次汇率。","Exchange rate update failed. Using the last saved rate."))
                }
            }
            self.status=messages.isEmpty ? L("已更新。","Up to date."):messages.joined(separator:" ")
            self.retryAfter=messages.isEmpty ? .distantPast:Date().addingTimeInterval(3600)
            // A successful freshness check alone must not rebuild every chart.
            if (!self.useBundled && self.history.changeCount != old.changeCount) ||
                (quote != nil && quote != prior) {self.revision+=1}
            self.schedule()
        }
    }
    private func persistOptions() {
        if let data=try? JSONEncoder().encode(options) {preferences?.set(data,forKey:Self.optionsKey)}
    }
    private static func downloadHistory(_ old:PriceHistory,needed:Bool,load:Fetch) async -> (PriceHistory,Data)? {
        guard needed else {return nil}
        do {
            var result=old
            try Task.checkCancellation()
            let data=try await load(.catalog)
            try Task.checkCancellation()
            try result.update(data,at:Date())
            let bytes=try JSONEncoder().encode(result)
            guard bytes.count<=LocalPricing.maxBytes else {return nil}
            return (result,bytes)
        } catch {return nil}
    }
    private static func downloadQuote(_ code:String,prior:FXQuote?,needed:Bool,load:Fetch) async -> FXQuote? {
        guard needed else {return nil}
        do {
            try Task.checkCancellation()
            let data=try await load(.fx(code))
            guard data.count<=8192 else {return nil}
            let quote=try FXQuote.parse(data,code:code,now:Date())
            if let prior,quote.date<prior.date {return nil}
            return quote
        } catch {return nil}
    }
}
