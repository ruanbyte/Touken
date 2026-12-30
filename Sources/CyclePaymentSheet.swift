import SwiftUI

extension View {
    func paymentActionIdentifier(_ id:String)->some View {
        probedAction(id,flag:"TP_PAY_UI")
    }
}

struct CyclePaymentSheet:View {
    let model:Model,subscriptions:SubscriptionBook,primary:Int,plan:ManualSubscription,cycle:PaymentCycle
    @Environment(\.dismiss) private var dismiss
    @State private var selected:Payment?
    @State private var recording=false
    @State private var error:String?

    var body:some View {
        if !model.privacy,let book=model.spending.book {
            let members=plan.members(primary:primary).map{clients[$0]}
            let related=book.payments.filter{$0.tool.isEmpty || members.contains($0.tool)}
            if recording {
                PaymentEditor(subscriptions:subscriptions,currency:plan.currency,existing:related,cycle:cycle) {p,confirmed in
                    save(p,adding:true,confirmed:confirmed)
                }
            } else {
                VStack(alignment:.leading,spacing:14) {
                    let linked=book.payment(for:cycle)
                    Text(linked==nil ? L("关联付款","Link Payment"):L("周期实付","Paid this cycle")).font(.title2.bold())
                    Text(members.joined(separator:L("、",", "))).fontWeight(.medium)
                    Text(cycle.displayPeriod+L(" · 订阅费 "," · Subscription fee ")+plan.currency+" "+plan.localizedAmount)
                        .foregroundStyle(Color.previewDetail)
                    Divider()
                    if let linked {
                        row(linked)
                        Text(L("解除关联后，付款记录会保留，预算仍按付款日计算。","Unlinking keeps the payment. Your budget still uses the original payment date."))
                            .foregroundStyle(Color.previewDetail)
                    } else {
                        let available=related.filter{$0.cycle==nil}
                        if available.isEmpty {
                            Text(L("没有可关联的付款。已付款的话，可以在这里记一笔。","No payments available to link. If you’ve already paid, record it here."))
                        } else {
                            Text(L("选择一笔已记录的付款，预算仍按原付款日计算。","Select a payment. Your budget still uses the original payment date."))
                                .foregroundStyle(Color.previewDetail)
                            ScrollView {
                                LazyVStack(spacing:3) {
                                    ForEach(available) {p in
                                        Button {selected=p} label:{
                                            HStack {
                                                Image(systemName:selected==p ? "checkmark.circle.fill":"circle")
                                                    .foregroundStyle(selected==p ? Color.accentColor:Color.secondary)
                                                row(p)
                                            }.padding(9).contentShape(Rectangle())
                                                .background(selected==p ? Color.accentColor.opacity(0.12):.clear,in:RoundedRectangle(cornerRadius:9))
                                        }.buttonStyle(.plain)
                                            .paymentActionIdentifier("payment.choose."+String(available.firstIndex(of:p) ?? -1))
                                            .accessibilityAddTraits(selected==p ? .isSelected:[])
                                    }
                                }
                            }.frame(height:min(200,CGFloat(available.count)*45)).preferenceScrolling()
                        }
                    }
                    if let error {Text(error).foregroundStyle(Color.previewDetail)}
                    HStack {
                        if let linked {
                            Button(L("解除关联","Unlink")){finish(linked,unlink:true)}.paymentActionIdentifier("payment.unlink")
                            Spacer()
                            Button(L("完成","Done")){dismiss()}.keyboardShortcut(.defaultAction)
                        } else {
                            Button(L("记一笔…","Record Payment…")){recording=true}.paymentActionIdentifier("payment.record")
                            Spacer()
                            Button(L("取消","Cancel")){dismiss()}.keyboardShortcut(.cancelAction).paymentActionIdentifier("payment.cancel")
                            if related.contains(where:{$0.cycle==nil}) {
                                Button(L("关联付款","Link Payment")){if let selected {finish(selected)}}
                                    .keyboardShortcut(.defaultAction).disabled(selected==nil)
                                    .paymentActionIdentifier("payment.link")
                            }
                        }
                    }
                }.padding(22).frame(width:490)
            }
        }
    }
    private func row(_ p:Payment)->some View {
        HStack(spacing:12) {
            Text(p.displayDay).monospacedDigit()
            Text(p.label)
            Spacer()
            Text(p.displayAmount).monospacedDigit().fontWeight(.medium)
        }
    }
    private func finish(_ p:Payment,unlink:Bool=false) {
        error=save(p,unlink:unlink)
        if error==nil {dismiss()}
    }
    private func save(_ p:Payment,adding:Bool=false,confirmed:Bool=false,unlink:Bool=false)->String? {
        guard !model.privacy,var next=model.spending.book,
              SubscriptionBook(model.localPreferences).matches(cycle,primary:primary,plan:plan) else {
            return L("订阅已变化或无法读取。请重新打开设置核对。","The subscription changed or couldn’t be read. Reopen Settings to review it.")
        }
        if adding && !next.add(p,now:Date(),confirmedRepeat:confirmed) {
            return next.payments.count>=SpendingBook.capacity ? L("记录已满。请先清理不需要的付款记录。","You’ve reached the payment limit. Remove any entries you no longer need."):L("未能记录，请核对付款日期和金额。","Couldn’t record this payment. Check the date and amount.")
        }
        guard unlink ? next.unlink(p):next.link(p,to:cycle) else {return L("付款记录已变化，请重新选择。","The payment changed. Select it again.")}
        return model.spending.save(next,model:model) ? nil:model.spending.notice ?? L("未能保存关联。","Couldn’t link this payment.")
    }
}
