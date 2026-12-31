import SwiftUI

struct WeekOverview: View {
    @Environment(\.exchangeRate) private var rate
    let report: WeeklyReport
    let units: NumberUnits
    @Binding var currency: CostCurrency

    private func card(_ title:String, symbol:String, value:String, detail:String, change:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Label(title,systemImage:symbol).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size:23,weight:.semibold,design:.rounded))
                .lineLimit(1).minimumScaleFactor(0.53)
            Text(change).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
        }
        .monospacedDigit().frame(maxWidth:.infinity,alignment:.leading)
        .padding(13).usagePanel().accessibilityElement(children:.combine)
    }
    private func metric(_ title:String,_ n:Int?) -> some View {
        HStack(spacing:5) {
            Text(title).foregroundStyle(.secondary)
            Text(units.format(n)).fontWeight(.medium).help(digits(n))
        }.lineLimit(1).minimumScaleFactor(0.72).accessibilityElement(children:.combine)
    }
    var body: some View {
        let a = report.current, b = report.previous
        let last = report.prior.isEmpty ? "—" : units.format(b.tokens)
        let unit = report.costCurrency(currency)
        let price = report.prior.isEmpty ? "—" : b.totals.cost(unit, rate:rate)
        VStack(spacing:11) {
            HStack(spacing:10) {
                card("总 Token",symbol:"square.3.layers.3d",value:units.format(a.tokens),
                     detail:"上期 " + last,change:report.tokenChange)
                    .help("本期 " + digits(a.tokens) + " Token")
                card("参考花费",symbol:"wallet.pass",value:a.totals.cost(unit, rate:rate),
                     detail:"已计价 " + digits(a.totals.priced) + " 次",
                     change:"上期 " + price)
                    .overlay(alignment:.topTrailing) {
                        CostDetailsButton(current:a, previous:b, currency:$currency)
                    }
                card("缓存命中率",symbol:"bolt.horizontal.circle",value:a.hitLabel,
                     detail:"上期 " + b.hitLabel,change:report.hitChange)
                    .help("可核对输入 " + digits(a.eligible) + " · 命中 " + digits(a.hits))
            }
            HStack(spacing:10) {
                metric(a.totals.partialInput ? "已知输入" : "输入",a.totals.input)
                Spacer(minLength:0)
                metric(a.totals.partialOutput ? "已知输出" : "输出",a.totals.output)
                Spacer(minLength:0)
                metric(a.callsPartial ? "已知调用" : "调用",a.knownCalls)
                Spacer(minLength:0)
                metric("其中压缩",a.totals.compactionTokens)
            }.font(.callout).monospacedDigit().padding(.horizontal,4)
        }
    }
}

private typealias WeekChartState<Value> = SwiftUI.State<Value>

struct WeekChart: View {
    let report: WeeklyReport
    let units: NumberUnits
    @Binding var selectedDay: Int?
    @WeekChartState private var hovered: Int?
    private var currentColor: Color { ReadoutStyle.accent }
    private var priorColor: Color { Color.secondary.opacity(0.42) }

    private func key(_ name:String, _ fill:Color, _ value:Int?, show:Bool) -> some View {
        HStack(spacing:5) {
            RoundedRectangle(cornerRadius:2).fill(fill).frame(width:9,height:9)
            Text(name).foregroundStyle(.secondary)
            if show { Text(digits(value)) }
        }
    }
    private func bar(_ amount:Int?,peak:Int,color:Color) -> some View {
        let h = CGFloat(amount ?? 0) * 82 / CGFloat(max(1,peak))
        return UnevenRoundedRectangle(topLeadingRadius:3,topTrailingRadius:3)
            .fill(color).frame(maxWidth:21).frame(height:h > 0 ? max(1,h) : 0)
    }

    private func column(_ day:ReportDay,peak:Int) -> some View {
        let selection = selectedDay == day.id
        let active = hovered ?? selectedDay
        let enabled = day.hours > 0 && (day.tokens != nil || day.previous != nil)
        let description = day.label + "，本期 " + digits(day.tokens) + "，上周同日 " + digits(day.previous) + " Token"
        return Button { selectedDay = selectedDay == day.id ? nil : day.id } label: {
            VStack(spacing:5) {
                VStack(spacing:5) {
                    Text(day.hours == 0 ? "" : units.format(day.tokens))
                        .font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(currentColor)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength:0)
                    HStack(alignment:.bottom,spacing:3) {
                        bar(day.previous,peak:peak,color:priorColor)
                        bar(day.tokens,peak:peak,color:currentColor)
                    }.opacity(active == nil || active == day.id ? 1 : 0.5)
                }.frame(height:105)
                Text(day.label).font(.caption.weight(selection ? .semibold : .regular))
                    .foregroundStyle(selection ? currentColor : .secondary)
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,5).padding(.vertical,3)
                    .background(selection ? currentColor.opacity(0.12) : Color.clear,in:RoundedRectangle(cornerRadius:5))
            }.frame(maxWidth:.infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .accessibilityLabel(description)
        .accessibilityAddTraits(selection ? .isSelected : [])
        .help(enabled ? description : (day.hours == 0 ? "该时段尚未结束" : "两期均无记录"))
        .onHover { inside in
            if inside && enabled { hovered = day.id }
            else if hovered == day.id { hovered = nil }
        }
    }

    var body: some View {
        let active = report.days.first { $0.id == (hovered ?? selectedDay) }
        let maximum = report.days.map { max($0.tokens ?? 0,$0.previous ?? 0) }.max() ?? 0
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                Text(active?.label ?? "每日对比").font(.headline)
                key("上期",priorColor,active?.previous,show:active != nil)
                key("本期",currentColor,active?.tokens,show:active != nil)
                Spacer(minLength:0)
                if active == nil, let peak = report.peak {
                    Text("峰值 " + peak.label + " · " + units.format(peak.tokens)).foregroundStyle(.secondary)
                } else if let active, let a = active.tokens, let b = active.previous {
                    Text("变化 " + LedgerFocus.delta(a-b,units:units)).foregroundStyle(.secondary)
                }
            }.font(.callout).lineLimit(1).minimumScaleFactor(0.78).monospacedDigit()
            HStack(alignment:.bottom,spacing:3) {
                ForEach(report.days) { day in column(day,peak:maximum) }
            }
            .background(alignment:.top) {
                VStack(spacing:0) {
                    ForEach(0...3,id:\.self) { n in
                        if n > 0 { Spacer() }
                        Color.primary.opacity(0.08).frame(height:0.75)
                    }
                }.frame(height:82).padding(.top,23)
            }
            Text(selectedDay == nil ? "点按日期查看当天的会话与上周同日变化" : "再次点按日期可恢复整周明细")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(13).usagePanel()
    }
}
