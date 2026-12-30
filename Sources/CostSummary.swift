import SwiftUI

extension LocalPricing.Summary {
    var coverageLabel:String {
        guard let coverage else {return "—"}
        if pricedTokens==totalTokens {return "100%"}
        if pricedTokens==0 {return "0%"}
        if coverage<0.0001 {return "<0.01%"}
        if coverage>0.9999 {return ">99.99%"}
        return (coverage*100).formatted(.number.precision(.fractionLength(0...2)))+"%"
    }
    func amount(_ value:Double,currency:String)->String {
        let unit=FXQuote.unit(currency)
        let whole=currency=="JPY" || currency=="KRW"
        if value>0 && value<(whole ? 1:0.01) {return "<"+unit+(whole ? "1":"0.01")}
        return unit+value.formatted(.number.precision(.fractionLength(whole ? 0:2)))
    }
    func display(currency:String)->String {
        priced>0 ? amount(knownEquivalent,currency:currency):"—"
    }
    func menuTitle(currency:String,incomplete:Bool)->String {
        guard priced>0 else {return L("API 暂无估价","No API estimate")}
        let partial=incomplete || unpriced>0
        return (partial ? L("已知 API ","Partial API "):"API ")+display(currency:currency)
    }
    var serviceNote:String {
        var pieces=[String]()
        for (n,tier) in [(fastCount,"Fast"),(ultraCount,"Ultrafast"),(flexCount,"Flex")] where n>0 {
            pieces.append(tier+" "+L(n.formatted()+" 条",AppLanguage.count(n.formatted(),"record")))
        }
        if unknownSpeed>0 {pieces.append(L("速度未记录 \(unknownSpeed.formatted()) 条，按标准价估算","No speed recorded for \(unknownSpeed.formatted()). Standard rates apply."))}
        if unlistedSpeed>0 {pieces.append(L("特殊档位缺价 \(unlistedSpeed.formatted()) 条，按标准价估算","No tier price for \(unlistedSpeed.formatted()). Standard rates apply."))}
        if hourTokens>0 {pieces.append(L("1 小时缓存写入 ","1-hour cache writes · ")+AppLanguage.tokens(hourTokens))}
        if assumedShortTokens>0 {pieces.append(L("写入时长未知，按 5 分钟估算 ","Unknown cache duration, priced at 5 minutes · ")+AppLanguage.tokens(assumedShortTokens))}
        return pieces.joined(separator:" · ")
    }
    var reasons:[(Int,String)] {
        [(missingModel,RankKind.unspecifiedLabel),
         (missingRate,L("缺少适用单价","No applicable rate")),
         (missingDetail,L("缺少用量明细","Missing token breakdown")),
         (missingTime,L("仅有归档时间","Archive time only")),
         (missingCall,L("仅有累计用量","Cumulative usage only"))].filter{$0.0>0}
    }
}

// Reserve the price on the token baseline, then attach an independent button
// outside the comparison button so both stay keyboard and VoiceOver accessible.
struct PricePosition:PreferenceKey {
    static let defaultValue:Anchor<CGRect>? = nil
    static func reduce(value:inout Anchor<CGRect>?,nextValue:()->Anchor<CGRect>?) {
        value=nextValue() ?? value
    }
}

extension PreviewQuery.Cost {
    var inlinePrice:String {
        guard summary.priced>0 else {return L("暂无估价","Unpriced")}
        let value=summary.display(currency:currency)
        let prefix=value.hasPrefix("<") ? "":"≈ "
        return prefix+value+((summary.unpriced>0 || incomplete) ? "*":"")
    }
    var explanation:String {
        summary.menuTitle(currency:currency,incomplete:incomplete) + " · " +
            L("覆盖已记录用量的 ","Coverage of recorded tokens ")+summary.coverageLabel+(summary.fx.map{" · "+$0.detail} ?? "")
    }
}

extension EnvironmentValues {
    @Entry var showsUsageCosts:Bool = true
}

struct InlineCost:View {
    @Environment(\.showsUsageCosts) private var visible
    let cost:PreviewQuery.Cost?
    var body:some View {
        if visible,let cost {
            Text(cost.inlinePrice).font(.system(size:11,weight:.medium)).monospacedDigit()
                .foregroundStyle(Color.previewDetail).lineLimit(1).minimumScaleFactor(0.85)
                .help(cost.explanation).accessibilityLabel(cost.explanation)
        }
    }
}

struct CostSummaryButton:View {
    let cost:PreviewQuery.Cost
    @State private var open=false
    @State private var hover=false
    var body:some View {
        Button {open.toggle()} label:{
            Text(cost.inlinePrice).font(.system(size:13,weight:.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(hover ? Color.accentColor:Color.previewDetail)
                .frame(maxWidth:.infinity,minHeight:24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("summary.cost")
            .accessibilityLabel(cost.explanation)
            .onHover{hover=$0}
            .help(cost.explanation+L("。点按查看 API 等值费用明细。",". Click for estimated API cost details."))
            .popover(isPresented:$open) {
                CostDetails(summary:cost.summary,currency:cost.currency,incomplete:cost.incomplete)
                    .padding(18).frame(width:360)
            }
    }
}

struct CostDetails:View {
    let summary:LocalPricing.Summary,currency:String,incomplete:Bool
    private func row(_ label:String,_ text:String)->some View {
        HStack(alignment:.firstTextBaseline) {
            Text(label).foregroundStyle(Color.previewDetail)
            Spacer(minLength:8)
            Text(text).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.accessibilityElement(children:.combine)
    }
    var body:some View {
        let s=summary
        let partial=incomplete || s.unpriced>0
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(partial && s.priced>0 ? L("已知 API 等值费用","Partial API estimate"):L("API 等值费用","Estimated API cost"))
                Spacer(minLength:4)
                Text(s.display(currency:currency)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            }.font(.system(size:15,weight:.semibold)).accessibilityAddTraits(.isHeader)
            if s.priced>0 {
                row(L("普通输入","Uncached input"),s.amount(s.input,currency:currency))
                row(L("缓存读取","Cache reads"),s.amount(s.cacheRead,currency:currency))
                row(L("缓存写入","Cache writes"),s.amount(s.cacheWrite,currency:currency))
                row(L("输出","Output"),s.amount(s.output,currency:currency))
            } else {
                Text(L("暂无可估算金额","No estimate available"))
            }
            Divider()
            row(L("已记录 Token 覆盖率","Recorded tokens priced"),s.coverageLabel)
            row(L("已估算记录","Records priced"),s.priced.formatted()+" / "+(s.priced+s.unpriced).formatted())
            ForEach(s.reasons,id:\.1) {count,label in
                row(label,count.formatted())
            }
            if incomplete {
                Text(L("用量记录可能不全，覆盖率仅指已读取的部分。","Some usage may be missing. Coverage refers only to recorded tokens."))
                    .foregroundStyle(Color.previewDetail)
            }
            if s.priced>0 {
                Divider()
                if let date=s.referenceDate {
                    Text(L("内置参考价 · ","Bundled rates · ")+date+" · CodeBurn / LiteLLM")
                }
                if !s.serviceNote.isEmpty {
                    Text(s.serviceNote).foregroundStyle(Color.previewDetail)
                }
                if s.onlineCount>0 {
                    Text(L("LiteLLM · 按首次观察到变价的时间分段计价，实际调价时间可能不同。","LiteLLM · Rates apply from the time Touken first saw each change. Actual dates may differ."))
                }
                if s.priced>s.standardCount {Text(L("已应用自定义单价","Includes custom rates"))}
            }
            if let fx=s.fx {
                Text(fx.detail).monospacedDigit().fixedSize(horizontal:false,vertical:true)
                Text(L("整个所选期间使用同一汇率。","This rate applies to the entire selected period.")).foregroundStyle(Color.previewDetail)
            } else if currency != "USD" {
                Text(L("仅使用自定义价表，未合并美元价格。","Only custom rates apply. USD rates are excluded."))
            }
            Text(L("按原始用量估算，含缓存读取，不含工具调用费。实际账单可能不同。","Includes cache reads. Tool fees are excluded. Actual charges may differ."))
                .foregroundStyle(Color.previewDetail)
        }.font(.system(size:12)).lineLimit(nil).fixedSize(horizontal:false,vertical:true)
            .accessibilityIdentifier("cost.details")
    }
}
