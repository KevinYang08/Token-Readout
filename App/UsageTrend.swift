import SwiftUI

/// Keyboard and VoiceOver can also select any bucket.
struct TrendPicker: View {
    let start, end: Int
    @Binding var selectedIndex: Int?
    private var indices: Range<Int> {
        if start == end {
            let count = end == dayID(Date()) ? calendar.component(.hour,from:Date()) + 1 : 24
            return 0..<count
        }
        return 0..<max(0,(end-start)/UsageInterval.step(from:start,through:end)+1)
    }
    var body: some View {
        HStack(spacing:6) {
            Image(systemName:"cursorarrow.click").accessibilityHidden(true)
            Text(selectedIndex == nil ? "点按图表查看对应时段的会话" : "再次点按所选时段可恢复完整明细")
            Spacer()
            Menu {
                Button("完整明细") { selectedIndex = nil }
                Divider()
                ForEach(indices,id:\.self) { index in
                    if let scope = UsageInterval.bucket(index,from:start,through:end) {
                        Button { selectedIndex = index } label: {
                            if selectedIndex == index { Label(scope.label,systemImage:"checkmark") }
                            else { Text(scope.label) }
                        }
                    }
                }
            } label: { Text("选择时段") }.menuStyle(.borderlessButton).fixedSize()
        }.font(.caption).foregroundStyle(.secondary)
    }
}

enum UsageMetric: String, CaseIterable {
    case tokens = "Token", cache = "缓存", reasoning = "推理", calls = "调用", cost = "花费"

    var legend: [(String, Color)] {
        switch self {
        case .tokens: return [("输入",ReadoutStyle.accent),("输出",Color(red:0.18,green:0.73,blue:0.49)),("未拆分",Color.secondary.opacity(0.55))]
        case .cache: return [("读取",.teal),("写入",.cyan.opacity(0.6))]
        case .reasoning: return [("推理",.indigo)]
        case .calls: return [("调用",ReadoutStyle.accent)]
        case .cost: return [("参考花费",.teal)]
        }
    }

    func values(_ facts: UsageFacts, currency: CostCurrency, rate: ExchangeRate = .standard) -> [Double?] {
        switch self {
        case .tokens: return [facts.totals.input.map(Double.init),facts.totals.output.map(Double.init),Double(facts.missing)]
        case .cache: return [facts.read.map(Double.init),facts.written.map(Double.init)]
        case .reasoning: return [facts.reasoning.map(Double.init)]
        case .calls: return [facts.knownCalls.map(Double.init)]
        case .cost: return [facts.amount(currency, rate:rate)]
        }
    }
}

struct TrendSlice: Identifiable {
    let id: Int
    let label: String
    let values: [Double?]
    var sum: Double { values.compactMap { $0 }.reduce(0,+) }

    static func build(_ rows:[Bin], from:Int, through:Int, metric:UsageMetric,
                      currency:CostCurrency, rate:ExchangeRate = .standard, now:Date = Date()) -> [Self] {
        guard through >= from else { return [] }
        let hourly = from == through
        let step = UsageInterval.step(from:from,through:through)
        let dated = rows.filter { $0.undated != true && (from...through).contains($0.day) }
        let groups = Dictionary(grouping:dated) { hourly ? $0.hour%24 : ($0.day-from)/step }
        let current = max(groups.keys.max() ?? 0,calendar.component(.hour,from:now))
        let count = hourly ? (through == dayID(now) ? min(24,current+1) : 24) : (through-from)/step+1
        return (0..<count).map { index in
            let day = from + index*step
            let end = min(through,day+step-1)
            let label = hourly ? String(format:"%02d:00",index) :
                (end == day ? shortDay(day) : shortDay(day) + "–" + shortDay(end))
            let values = groups[index].map { metric.values(UsageFacts($0),currency:currency,rate:rate) }
                ?? Array<Double?>(repeating:nil,count:metric.legend.count)
            return Self(id:index,label:label,values:values)
        }
    }
}

private typealias TrendState<Value> = SwiftUI.State<Value>

struct UsageTrend: View {
    let bars: [TrendSlice]
    let metric: UsageMetric
    let currency: CostCurrency
    let units: NumberUnits
    let selectedIndex: Int?
    let selectIndex: ((Int) -> Void)?
    @TrendState private var hover: Int?

    // Moving the pointer changes only the highlight, not the aggregation.
    init(rows:[Bin],from:Int,through:Int,metric:UsageMetric,currency:CostCurrency,units:NumberUnits,rate:ExchangeRate,
         selectedIndex:Int? = nil, selectIndex:((Int) -> Void)? = nil) {
        self.bars = TrendSlice.build(rows,from:from,through:through,metric:metric,currency:currency,rate:rate)
        self.metric = metric
        self.currency = currency
        self.units = units
        self.selectedIndex = selectedIndex
        self.selectIndex = selectIndex
    }

    private func amount(_ value:Double?, compact:Bool) -> String {
        guard let value else { return "—" }
        if metric == .cost {
            let symbol = currency == .cny ? "¥" : "$"
            return symbol + value.formatted(.number.precision(.fractionLength(2...5)))
        }
        guard let whole = Int(exactly:value) else { return "—" }
        return compact ? units.format(whole) : digits(whole)
    }

    var body: some View {
        let peak = bars.map(\.sum).max() ?? 0
        let legend = metric.legend
        let available = bars.contains { $0.values.contains { $0 != nil } }
        let active = (hover ?? selectedIndex).flatMap { bars.indices.contains($0) ? bars[$0] : nil }
        let stride = max(1,Int(ceil(Double(bars.count) / (bars.count > 60 ? 5 : 7))))
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:11) {
                if let active { Text(active.label).fontWeight(.medium) }
                ForEach(legend.indices,id:\.self) { index in
                    if index < 2 || bars.contains(where: { ($0.values[index] ?? 0) > 0 }) {
                        HStack(spacing:4) {
                            RoundedRectangle(cornerRadius:2).fill(legend[index].1).frame(width:9,height:9)
                            Text(legend[index].0)
                            if let active { Text(amount(active.values[index],compact:false)).foregroundStyle(.primary) }
                        }
                    }
                }
                Spacer(minLength:0)
                if active == nil && available { Text("峰值 " + amount(peak,compact:true)) }
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            if available {
                GeometryReader { proxy in
                    let step = proxy.size.width / CGFloat(max(bars.count,1))
                    let h = proxy.size.height - 22
                    let w = min(60,step * 0.84)
                    ZStack(alignment:.topLeading) {
                        Canvas { context, size in
                            for i in 0...3 {
                                let y = CGFloat(i)*h/3
                                context.fill(Path(CGRect(x:0,y:y,width:size.width,height:0.6)),with:.color(.primary.opacity(0.08)))
                            }
                            guard peak > 0 else { return }
                            for bar in bars {
                                let x = (CGFloat(bar.id)+0.5)*step-w/2
                                if bar.id == selectedIndex {
                                    context.fill(Path(CGRect(x:x,y:h,width:w,height:2)),with:.color(ReadoutStyle.accent))
                                }
                                var bottom = h
                                for i in bar.values.indices {
                                    guard let value = bar.values[i], value > 0 else { continue }
                                    let height = min(bottom,max(0.8,h*value/peak))
                                    bottom -= height
                                    let rect = CGRect(x:x,y:bottom,width:w,height:height)
                                    let opacity = active == nil || active?.id == bar.id ? 1.0 : 0.38
                                    context.fill(Path(rect),with:.color(legend[i].1.opacity(opacity)))
                                }
                            }
                        }
                        ForEach(bars) { bar in
                            if bar.id % stride == 0 && (bar.id == 0 || bars.count-1-bar.id >= stride) || bar.id == bars.count-1 {
                                let center = min(max(24,(CGFloat(bar.id)+0.5)*step),proxy.size.width-24)
                                Text(bar.label).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width:54).lineLimit(1).minimumScaleFactor(0.72).position(x:center,y:h+13)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace:.local) { at in
                        guard step > 0 else { return }
                        let index = Int(at.x / step)
                        if bars.indices.contains(index) { selectIndex?(index) }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let at):
                            guard step > 0 else { return }
                            let index = Int(at.x / step)
                            hover = bars.indices.contains(index) ? index : nil
                        case .ended: hover = nil
                        }
                    }
                }.frame(height:126)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(metric.rawValue + "趋势")
                .accessibilityValue(bars.map { $0.label + " " + amount($0.values.contains(where: { $0 != nil }) ? $0.sum : nil,compact:false) }.joined(separator:"，"))
            } else {
                Text("当前范围没有可核对的" + metric.rawValue + "明细").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,minHeight:85)
            }
        }.onChange(of:metric) { _,_ in hover = nil }
    }
}
