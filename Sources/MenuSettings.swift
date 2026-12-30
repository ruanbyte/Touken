import SwiftUI

// Pass both examples through the status item’s formatter. Missing readings,
// privacy, display preferences and short menu bars use its actual fallbacks.
struct MenuPreview {
    let sample:[String],missing:[String]
    init(model:Model,height:CGFloat) {
        self.init(style:model.effectiveMenuStyle,showQuota:model.quota,privacy:model.privacy,height:height)
    }
    init(style:Int,showQuota:Bool,privacy:Bool,height:CGFloat) {
        sample=MenuLabel.lines(style:style,usage:"12.8M",quota:menuPercent(0.35),
                               showQuota:showQuota,height:height,price:privacy ? nil:"≈USD 2.4",recent:3)
        missing=MenuLabel.lines(style:style,usage:"—",quota:nil,showQuota:showQuota,height:height)
    }
}

extension Model {
    // Keep the saved choice so turning estimates back on restores the same layout.
    var effectiveMenuStyle:Int {
        !priceUpdates.enabled && [5,6].contains(ui.barStyle) ? 1:ui.barStyle
    }

    func setMenuFavorite(_ tool:Int,pinned:Bool) {
        let available=menuTools
        guard available.contains(tool) else {return}
        var saved=ui.savedMenuSlots ?? available
        guard saved.contains(tool) != pinned else {return}
        if pinned {saved.append(tool)} else {saved.removeAll{$0==tool}}
        ui.slots=saved
    }

    func replaceMenuFavorite(at index:Int,from previous:Int,with replacement:Int) {
        let available=menuTools
        let shown=menuSlots(self,visible:available)
        guard previous != replacement,available.contains(replacement),
              shown.indices.contains(index),shown[index]==previous else {return}
        var saved=ui.savedMenuSlots ?? available
        guard let target=saved.firstIndex(of:previous) else {return}
        if let other=saved.firstIndex(of:replacement) {saved[other]=previous}
        saved[target]=replacement
        ui.slots=saved
    }

}

struct MenuSettings:View {
    @Bindable var model:Model
    private var ui:PreviewUI {model.ui}
    var body:some View {
        @Bindable var state=ui
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                VStack(alignment:.leading,spacing:12) {
                    let title=L("菜单栏显示","Menu bar display")
                    HStack {
                        Text(title).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Picker(title,selection:$state.barStyle) {
                            ForEach(MenuLabel.options.indices,id:\.self) {i in
                                Text(MenuLabel.options[i]).tag(i)
                            }
                        }.labelsHidden().fixedSize().accessibilityIdentifier("menu.display")
                    }
                    preview
                    if !model.connected {
                        note(L("尚未连接工具，菜单栏当前仅显示图标。","Until you connect a tool, the menu bar shows only the icon."))
                    }
                    if (2...4).contains(ui.barStyle) && !model.quota {
                        note(L("已隐藏额度。开启「显示剩余额度」后，菜单栏才会显示可用读数。","Quotas are hidden. Turn on Show remaining quota to see available readings."))
                    } else if model.effectiveMenuStyle != ui.barStyle {
                        if model.privacy {
                            note(L("估价已关闭，菜单栏暂时显示今日用量。关闭「隐藏项目名」后，可在「订阅」中调整估价。","Estimates are off, so the menu bar shows today’s usage. Turn off Hide project names to manage estimates in Subscriptions."))
                        } else {
                            note(L("估价已关闭，菜单栏暂时显示今日用量。可在「订阅 → API 等值费用」重新开启。","Estimates are off, so the menu bar shows today’s usage. Turn them back on in Subscriptions → API Estimates."))
                            Button(L("前往订阅…","Open Subscriptions…")){ui.settingsTab=PreferencePane.subscriptions.rawValue}
                                .buttonStyle(.link).foregroundStyle(ui.linkTint).preferenceIdentifier("menu.openSubscriptions")
                        }
                    } else if ui.barStyle==5 || ui.barStyle==6 {
                        note(model.privacy ? L("隐藏项目名时不显示 API 费用估算。","Hiding project names also hides API cost estimates."):L("按本机价表估算今天的 API 费用，不计入实付。≥ 表示只算了有明细和价格的部分。","Today’s estimate uses local API rates and is separate from payments. ≥ counts only records with usage details and prices."))
                        if !model.privacy {
                            Button(L("在「支出与预算」管理单价…","Manage Rates in Spending & Budgets…")){model.showMenuPricing()}
                                .buttonStyle(.link).foregroundStyle(model.ui.linkTint).menuActionIdentifier("menu.manageRates")
                        }
                    } else if ui.barStyle==7 {
                        note(L("只统计上次读取前 15 分钟内、今天有用量的会话。没有可靠记录时只显示用量。","Counts sessions active today in the 15 minutes before the last scan. If the count is uncertain, only usage is shown."))
                    }
                }.preferencesGroup()
                favorites
                MacMenuControls(model:model)
            }.padding(.vertical,1)
        }.preferenceScrolling()
    }

    private var favorites:some View {
        let available=model.menuTools
        let slots=menuSlots(model,visible:available)
        return VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                Text(L("常用工具","Favorite tools")).font(ToukenType.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if !available.isEmpty {
                    Button(L("全选","All")){ui.followConnectedMenuTools()}
                        .disabled(ui.savedMenuSlots==nil)
                    Button(L("不选","None")){ui.slots=[]}
                        .disabled(slots.isEmpty)
                }
                if available.count<clients.count {
                    Button(L("连接工具…","Connect a Tool…")) {ui.settingsTab=PreferencePane.accounts.rawValue}
                        .preferenceIdentifier("menu.favorite.connect")
                }
            }.buttonStyle(.link)
            if !available.isEmpty {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:min(available.count,3)),spacing:8) {
                    ForEach(available,id:\.self) {tool in
                        favorite(tool,pinned:slots.contains(tool))
                    }
                }
                note(L("所选工具会固定在菜单栏面板中，即使当天没有用量。","Pinned tools stay in the menu bar panel, even on days without usage."))
            }
        }.preferencesGroup()
    }

    private func favorite(_ tool:Int,pinned:Bool)->some View {
        Button {model.setMenuFavorite(tool,pinned:!pinned)} label:{
            HStack(spacing:8) {
                ToolMark(client:tool,size:ToolSize.featured.rawValue)
                Text(clients[tool]).font(ToukenType.action).lineLimit(1).minimumScaleFactor(0.86)
                Spacer(minLength:0)
                Image(systemName:pinned ? "checkmark.circle.fill":"circle")
                    .foregroundStyle(pinned ? ui.chartTint:Color.previewDetail)
            }.padding(.horizontal,9).frame(minHeight:38).contentShape(Rectangle())
        }.buttonStyle(PreviewHover(active:pinned))
            .accessibilityLabel(clients[tool])
            .accessibilityAddTraits(pinned ? .isSelected:[])
            .help(pinned ? L("取消固定","Unpin"):L("固定到面板","Pin to panel"))
            .preferenceIdentifier("menu.favorite.\(tool)")
    }

    private func note(_ text:String)->some View {
        Text(text).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            .fixedSize(horizontal:false,vertical:true)
    }

    private var preview:some View {
        let height=max(16,min(24,floor(NSStatusBar.system.thickness)))
        let labels=MenuPreview(model:model,height:height)
        return HStack(spacing:24) {
            example(L("显示示例","Preview"),lines:labels.sample,height:height)
            if labels.missing != labels.sample {
                example(L("无读数时","No readings"),lines:labels.missing,height:height)
            }
        }.accessibilityIdentifier("menu.preview")
    }

    private func example(_ title:String,lines:[String],height:CGFloat)->some View {
        HStack(spacing:8) {
            Text(title).font(ToukenType.detail).foregroundStyle(Color.previewDetail)
            Image(nsImage:MenuLabel(lines:lines,help:"",height:height).template())
                .accessibilityLabel(lines.isEmpty ? L("仅图标","Icon only") : lines.joined(separator:L("，",", ")))
        }.accessibilityElement(children:.combine)
    }
}
