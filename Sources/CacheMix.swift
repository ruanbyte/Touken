import SwiftUI

struct CacheComposition {
    private(set) var totals = RankTotals()
    init(_ rows:[Event]) {
        for e in rows {totals.add(e.row,amount:e.row.total)}
    }
    var readShare:String? {
        guard totals.complete,totals.read.known == totals.count,totals.amount.value>0 else {return nil}
        return usagePercent(totals.read.value,totals.amount.value)
    }
}

// A shared trailing edge makes it possible to check the same numbers in
// the summary popover and in a single activity without hunting for units.
struct UsageDetailLine: View {
    let label:String, value:String
    init(_ label:String,value:String) {self.label=label;self.value=value}
    var body:some View {
        HStack(alignment:.firstTextBaseline,spacing:12) {
            Text(label).fixedSize().foregroundStyle(Color.previewDetail)
            Spacer(minLength:0)
            Text(value).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing)
                .textSelection(.enabled).help(value)
        }.accessibilityElement(children:.combine)
    }
}

struct CacheMixView:View {
    let totals:RankTotals
    var sourceIncomplete = false
    var readShare:String? {
        guard totals.raw.known == totals.count, totals.read.known == totals.count, totals.raw.value > 0 else {return nil}
        return usagePercent(totals.read.value,totals.raw.value)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("缓存用量","Cache Usage")).font(.title3.bold())
            Group {
                let t=totals
                if let share=readShare {
                    let label = sourceIncomplete ? L("缓存读取占已记录用量","Cache share of recorded usage") : L("缓存读取占总量","Cache share")
                    Text(label+" "+share).font(.headline)
                    ProgressView(value:Double(t.read.value),total:Double(t.raw.value))
                        .accessibilityLabel(label).accessibilityValue(share)
                } else {
                    Text(t.raw.value == 0 ? L("暂无可比较的总量","No total available"):L("部分记录缺少缓存读取数据，无法确定占比。","Some records lack cache read counts, so we can’t calculate a share."))
                        .foregroundStyle(Color.previewDetail)
                }
                Group {
                    UsageDetailLine(UsageBasis.title(false),value:t.raw.formatted(count:t.count))
                    UsageDetailLine(L("缓存读取","Cache reads"),value:t.read.formatted(count:t.count))
                    UsageDetailLine(L("缓存写入","Cache writes"),value:t.written.formatted(count:t.count))
                    Divider()
                    UsageDetailLine(UsageBasis.title(true),value:t.netAmount.formatted(count:t.count)).fontWeight(.semibold)
                }.monospacedDigit()
                Text(L("缓存写入计入输入。Token 占比不能用来推算费用或剩余额度。","Input includes cache writes. Token share doesn’t tell you how much you spent or how much quota you have left."))
                    .font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                if let note=t.netCoverageNote {
                    Text(note).font(ToukenType.detail).foregroundStyle(Color.previewDetail).fixedSize(horizontal:false,vertical:true)
                } else if t.written.known < t.count || t.read.known < t.count {
                    Text(L("≥ 为已知下限，— 表示未提供。","≥ shows a lower bound. A dash means the count is unavailable.")).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
                }
            }
        }.padding(18).frame(width:330)
    }
}
