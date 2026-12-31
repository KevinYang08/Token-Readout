import SwiftUI

func platformName(_ key: String) -> String {
    switch key {
    case "DSH": "DeepSeek Harness"
    case "MiniMax": "MiniMax Code"
    default: key
    }
}

struct SourceMark: View {
    let name:String
    var side: CGFloat = 32
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        let codex = scheme == .dark ? "icon-codex-dark-color" : "icon-codex-light"
        let url: URL? = switch name {
        case "DSH": Bundle.main.url(forResource: "DeepSeekHarness", withExtension: "svg")
        case "Grok": URL(fileURLWithPath: "/Applications/Grok.app/Contents/Resources/icon.icns")
        case "MiniMax": URL(fileURLWithPath: "/Applications/MiniMax Code.app/Contents/Resources/icon.icns")
        case "Codex": URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/"+codex+".png")
        default: nil
        }
        if let url, let logo = NSImage(contentsOf: url) {
            let size: CGFloat = name == "DSH" ? side * 26 / 32 : side
            Image(nsImage:logo).renderingMode(.original).resizable().scaledToFit()
                .frame(width: size, height: size).frame(width: side, height: side)
        } else {
            Image(systemName:name=="DSH" ? "waveform":"terminal").font(.system(size:side * 0.69)).frame(width:side,height:side)
                .foregroundStyle(ReadoutStyle.accent)
        }
    }
}

enum ReadoutStyle {
    static let accent = Color(red: 0.22, green: 0.51, blue: 0.95)
    static let sky = Color(red: 0.51, green: 0.76, blue: 0.99)
    static let tooltip = Color(red: 0.10, green: 0.13, blue: 0.17)
}

private extension View {
    func readoutTooltip(radius: CGFloat) -> some View {
        foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(ReadoutStyle.tooltip)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                    .shadow(color: .black.opacity(0.16), radius: 7, y: 3)
            }
            .fixedSize()
    }
}

struct UsageProject: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
}

struct Bin: Codable, Sendable {
    let hour:Int, model:String, input:Int?, output:Int?, total:Int, count:Int
    var cost:Double?, priced:Int
    var currency: String?
    var cacheReadTokens: Int?
    var reasoningTokens: Int?
    var records: Int?
    var compactionTokens: Int?
    var undated: Bool?
    var partialInput: Bool?
    var partialOutput: Bool?
    var platform: String?
    var session: String?
    var sessionName: String?
    var cacheWriteTokens: Int?
    var unknownCalls: Int?
    var firstSeen: Int?
    var lastSeen: Int?
    var contexts: [[Int?]]?
    var customPrice: Bool?
    var project: UsageProject?
    var assignedProject: UsageProject?
    var effectiveProject: UsageProject? { assignedProject ?? project }
    var costInYuan: Bool {
        // The old aggregate format inferred the display currency from the
        // model name. The Dev ledger has explicit native amounts.
        currency == "CNY" || (platform == nil && customPrice != true && (currency == "USD" || currency == nil) && CostCurrency.defaultsToYuan(model))
    }
    var source: String { platform ?? "其他" }
    var day:Int { hour / 24 }

    func included(from: Int, through: Int, allDates: Bool) -> Bool {
        if undated == true { return allDates }
        return day >= from && day <= through
    }
}
func dayID(_ date:Date) -> Int { Int(floor((date.timeIntervalSince1970 + 28800)/86400)) }
func dateOf(_ day:Int) -> Date { Date(timeIntervalSince1970:Double(day*86400-28800)) }
let beijing = TimeZone(secondsFromGMT:28800)!
let calendar:Calendar = { var c=Calendar(identifier:.gregorian); c.timeZone=beijing;return c }()
func shortDay(_ day:Int) -> String {
    let c=calendar.dateComponents([.month,.day],from:dateOf(day))
    return "\(c.month!)/\(c.day!)"
}
func digits(_ x:Int?) -> String { x?.formatted(.number.locale(Locale(identifier:"en_US"))) ?? "—" }
enum CostCurrency: String, CaseIterable {
    case automatic = "自动"
    case cny = "人民币"
    case usd = "美元"

    private static let domesticFamilies = [
        "deepseek", "qwen", "qwq", "tongyi", "minimax", "moonshot", "kimi",
        "glm", "chatglm", "zhipu", "doubao", "hunyuan", "ernie", "baichuan",
        "mimo", "stepfun", "step", "internlm"
    ]

    static func defaultsToYuan(_ model: String) -> Bool {
        let name = model.lowercased().split(separator: "/").last ?? ""
        return domesticFamilies.contains { family in
            guard name.hasPrefix(family) else { return false }
            guard let next = name.dropFirst(family.count).first else { return true }
            return next.isNumber || "-_.:".contains(next)
        }
    }
}

struct ExchangeRate: Equatable, Sendable {
    static let standard = ExchangeRate(7)!
    let yuanPerDollar: Double

    init?(_ value: Double) {
        guard value.isFinite, (0.000001...9999.999999).contains(value) else { return nil }
        yuanPerDollar = (value * 1_000_000).rounded() / 1_000_000
    }

    var number: String {
        yuanPerDollar.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(4...6)))
    }
    var label: String { "1 美元 = \(number) 元人民币" }
}

private struct ExchangeRateKey: EnvironmentKey {
    static let defaultValue = ExchangeRate.standard
}
extension EnvironmentValues {
    var exchangeRate: ExchangeRate {
        get { self[ExchangeRateKey.self] }
        set { self[ExchangeRateKey.self] = newValue }
    }
}

struct Totals {
    var input:Int?, output:Int?, total:Int?, count=0, priced=0
    var partialInput = false, partialOutput = false
    var records = 0, unallocated = 0, compactionTokens = 0
    private(set) var cny = 0.0
    private(set) var usd = 0.0
    private var domesticPriced = 0
    var partiallyPriced: Bool { priced > 0 && (priced < count || unallocated > 0) }
    var onlyYuan: Bool { priced > 0 && domesticPriced == priced }
    init(_ bins:[Bin]) {
        if bins.isEmpty {
            total = 0
            input = 0
            output = 0
        }
        for b in bins {
            total=(total ?? 0)+b.total
            if let x=b.input { input=(input ?? 0)+x }
            if let x=b.output { output=(output ?? 0)+x }
            partialInput = partialInput || b.partialInput == true || b.input == nil
            partialOutput = partialOutput || b.partialOutput == true || b.output == nil
            if b.undated == true { unallocated += b.total }
            compactionTokens += b.compactionTokens ?? 0
            records += b.records ?? b.count
            count += b.count
            guard b.priced > 0, let cost = b.cost else { continue }
            if b.costInYuan {
                cny += cost
                domesticPriced += b.priced
            } else if b.currency == "USD" || b.currency == nil {
                usd += cost
            } else { continue }
            priced += b.priced
        }
    }
    func amount(_ currency: CostCurrency, rate: ExchangeRate = .standard) -> Double? {
        guard priced > 0 else { return nil }
        return currency == .cny ? cny + usd * rate.yuanPerDollar : usd + cny / rate.yuanPerDollar
    }

    func cost(_ currency: CostCurrency, rate: ExchangeRate = .standard) -> String {
        if count == 0 { return (total ?? 0) > 0 ? "—" : "0" }
        guard let converted = amount(currency, rate: rate) else { return "—" }
        let partial = partiallyPriced ? "*" : ""
        func yuan(_ amount: Double) -> String {
            String(format: "¥%.3f", amount)
        }
        func dollars(_ amount: Double) -> String {
            String(format: "$%.3f", amount)
        }
        switch currency {
        case .cny: return yuan(converted) + partial
        case .usd: return dollars(converted) + partial
        case .automatic:
            if domesticPriced == priced { return yuan(cny) + partial }
            if domesticPriced == 0 { return dollars(usd) + partial }
            return yuan(cny) + "\n" + dollars(usd) + partial
        }
    }
}
struct ModelBreakdown {
    let amounts: [String: Totals]
    let names: [String]

    init(_ bins: [Bin]) {
        let grouped = Dictionary(grouping: bins, by: \.model).mapValues(Totals.init)
        amounts = grouped
        names = grouped.keys.sorted {
            let first = grouped[$0]?.total ?? 0
            let second = grouped[$1]?.total ?? 0
            return first == second ? $0 < $1 : first > second
        }
    }

    /// Keep the range's model order, but only show models with usage in the
    /// currently displayed range or hovered point and selected metric.
    func namesWithUsage(by value: (Totals) -> Int, in current: ModelBreakdown? = nil) -> [String] {
        let current = current ?? self
        return names.filter { (current.amounts[$0].map(value) ?? 0) > 0 }
    }

    func visibleNames(showZeroUsage: Bool, by value: (Totals) -> Int, in current: ModelBreakdown? = nil) -> [String] {
        showZeroUsage ? names : namesWithUsage(by: value, in: current)
    }

    /// Exclude only models whose aggregate token count is zero in this scope.
    /// Individual zero-token records of a model with actual usage stay intact.
    static func visibleBins(_ bins: [Bin], showZeroUsage: Bool) -> [Bin] {
        guard !showZeroUsage else { return bins }
        let totals = Dictionary(grouping: bins, by: \.model).mapValues { $0.reduce(0) { $0 + $1.total } }
        return bins.filter { (totals[$0.model] ?? 0) > 0 }
    }
}

struct BarLayout {
    let count: Int
    let width: CGFloat
    let peak: Int
    let height: CGFloat
    var inset: CGFloat { min(30, width * 0.05) }
    var stride: CGFloat { (width - 2 * inset) / CGFloat(max(count, 1)) }
    var barWidth: CGFloat { min(52, stride * 0.78) }

    func center(_ index: Int) -> CGFloat { inset + (CGFloat(index) + 0.5) * stride }

    func index(at x: CGFloat) -> Int? {
        guard stride > 0, x >= inset, x < width - inset else { return nil }
        let index = Int((x - inset) / stride)
        return (0..<count).contains(index) ? index : nil
    }

    func showsLabel(_ index: Int) -> Bool {
        index == 0 || index == count / 2 || index == count - 1
    }

    func barHeight(_ value: Int, scale: CGFloat) -> CGFloat {
        guard value > 0, peak > 0 else { return 0 }
        let raw = height * 0.95 * CGFloat(value) / CGFloat(peak)
        return max(1, (raw * scale).rounded() / scale)
    }
}

struct Point: Identifiable {
    let id: Int
    let label: String
    let axisLabel: String
    let shortLabel: String
    let amount: Totals
    let models: ModelBreakdown
}
final class ChartHover:ObservableObject { @Published var index:Int? }
struct Graph: View {
    var embedded = false
    let units: NumberUnits
    @StateObject private var hover=ChartHover()
    @Environment(\.displayScale) private var displayScale
    let dateRange: String
    let points: [Point]
    let models: ModelBreakdown
    let showZeroUsage: Bool
    var selectedIndex: Int? = nil
    var selectIndex: ((Int) -> Void)? = nil
    @EnvironmentObject private var palette: ModelPalette
    @AppStorage("readoutLines") var lines = false
    @AppStorage("series") var metric = 0

    private func value(_ amount: Totals) -> Int {
        switch metric {
        case 1: return amount.input ?? 0
        case 2: return amount.output ?? 0
        default: return amount.total ?? 0
        }
    }

    private var highlighted: Point? {
        guard let i = hover.index ?? selectedIndex, points.indices.contains(i) else { return nil }
        return points[i]
    }
    var body:some View {
        VStack(spacing:12){
            if !embedded {
                HStack {
                    Text("用量趋势").font(.headline)
                    Text(dateRange).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer()
                    Picker("统计指标",selection:$metric){
                        Text("总量").tag(0); Text("输入").tag(1); Text("输出").tag(2)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:166)
                    Picker("趋势图类型",selection:$lines){
                        Image(systemName:"chart.bar.fill").accessibilityLabel("柱状图").tag(false)
                        Image(systemName:"chart.xyaxis.line").accessibilityLabel("折线图").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:76)
                        .padding(.trailing, 1)
                }
            }
            if lines {
                linePlot
            } else {
                barsWithLegend
            }
        }
    }

    private var barsWithLegend: some View {
        // Hover only changes the values. The stack order stays stable across the range.
        let order = models.names.sorted { (models.amounts[$0].map(value) ?? 0) > (models.amounts[$1].map(value) ?? 0) }
        return VStack(spacing: 12) {
            barPlot(order: order)
            legend(order: order)
        }
    }

    @ViewBuilder private func legend(order: [String]) -> some View {
        let current = highlighted?.models ?? models
        let sum = current.amounts.values.reduce(0) { $0 + value($1) }
        let names = order.filter { showZeroUsage || (current.amounts[$0].map(value) ?? 0) > 0 }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: 3)
        if !names.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(names, id: \.self) { name in
                    let amount = current.amounts[name].map(value) ?? 0
                    let percent = 100 * Double(amount) / Double(max(1, sum))
                    HStack(spacing: 9) {
                        Capsule().fill(palette.color(for: .model(name))).frame(width: 4, height: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
                            Text(percent > 0 && percent < 0.1 ? "<0.1%" : String(format: "%.1f%%", percent))
                                .font(.system(size: 16, weight: .medium)).monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(name + " · " + digits(amount))
                }
            }
            .padding(.top, 2)
        }
    }

    private func bar(_ point: Point, order: [String], radius: CGFloat) -> some View {
        Canvas { context, size in
            let total = CGFloat(value(point.amount))
            guard total > 0 else { return }
            var bottom = size.height
            var cumulative = 0
            // Paint from the base up so adjacent segments share a solid edge.
            for name in order.reversed() {
                guard let amount = point.models.amounts[name], value(amount) > 0 else { continue }
                let rect = CGRect(x: 0, y: 0, width: size.width, height: bottom)
                context.fill(Path(rect), with: .color(palette.color(for: .model(name))))
                cumulative += value(amount)
                bottom = size.height * (total - CGFloat(cumulative)) / total
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
        .opacity(highlighted == nil || highlighted?.id == point.id ? 1 : 0.4)
    }

    private func tooltip(_ point: Point, center: CGFloat, width: CGFloat) -> some View {
        Text(point.label + "   " + digits(value(point.amount)))
            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .readoutTooltip(radius: 10)
            .alignmentGuide(.leading) { dimensions in
                let left = center - dimensions.width / 2
                return -max(0, min(left, width - dimensions.width))
            }
            .frame(width: width, alignment: .leading)
            .allowsHitTesting(false)
    }

    private func barPlot(order: [String]) -> some View {
        let peak = points.lazy.map { value($0.amount) }.max() ?? 0
        let top: CGFloat = 28
        let height: CGFloat = 112
        let baseline = top + height
        return GeometryReader { geo in
            let layout = BarLayout(count: points.count, width: geo.size.width, peak: peak, height: height)
            ZStack(alignment: .topLeading) {
                ForEach(0...3, id: \.self) { line in
                    Rectangle().fill(.primary.opacity(0.085))
                        .frame(height: 1 / displayScale)
                        .offset(y: top + height * CGFloat(line) / 3)
                }
                ForEach(points) { point in
                    let x = layout.center(point.id)
                    let amount = value(point.amount)
                    let h = layout.barHeight(amount, scale: displayScale)
                    if selectedIndex == point.id {
                        Capsule().fill(ReadoutStyle.accent).frame(width: min(32,layout.stride),height: 2)
                            .position(x:x,y:baseline + 2)
                    }
                    if h > 0 {
                        bar(point, order: order, radius: min(4, layout.barWidth / 4, h / 2))
                            .frame(width: layout.barWidth, height: h)
                            .position(x: x, y: baseline - h / 2)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(point.label)
                            .accessibilityValue(digits(amount))
                            .accessibilityAction { selectIndex?(point.id) }
                    }
                    if layout.showsLabel(point.id) {
                        Text(point.axisLabel).font(.callout).foregroundStyle(.secondary)
                            .fixedSize().position(x: x, y: baseline + 16)
                    }
                }
                if let point = highlighted {
                    let h = layout.barHeight(value(point.amount), scale: displayScale)
                    tooltip(point, center: layout.center(point.id), width: layout.width)
                        .offset(y: baseline - h - 28)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                if let i = layout.index(at:location.x) { selectIndex?(i) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let next = layout.index(at: location.x)
                    if next != hover.index { hover.index = next }
                case .ended: hover.index = nil
                }
            }
            .onDisappear { hover.index = nil }
        }
        .frame(height: baseline + 28)
    }

    private var linePlot: some View {
        let trendColor = palette.lineColor(for: models.names)
        let scale = TrendScale(maximum: points.map { value($0.amount) }.max() ?? 0)
        let spacing = max(1, Int(ceil(Double(points.count) / 8)))
        let top: CGFloat = 34
        let height: CGFloat = 130
        let baseline = top + height
        let gutter: CGFloat = 46
        return GeometryReader { geo in
            let width = max(1, geo.size.width - gutter - 14)
            let step = width / CGFloat(max(1, points.count))
            let centers = points.map { gutter + (CGFloat($0.id) + 0.5) * step }
            let heights = points.map { height * CGFloat(value($0.amount)) / CGFloat(scale.ceiling) }
            ZStack(alignment: .topLeading) {
                ForEach(0...scale.intervals, id: \.self) { i in
                    let y = baseline - height * CGFloat(i) / CGFloat(scale.intervals)
                    Text(units.format(i * scale.step)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: gutter - 8, height: 16, alignment: .trailing)
                        .offset(y: y - 8)
                    Rectangle().fill(.secondary.opacity(i == 0 ? 0.32 : 0.14))
                        .frame(width: width, height: 1).offset(x: gutter, y: y)
                }
                Path { path in
                    for i in points.indices {
                        let xy = CGPoint(x: centers[i], y: baseline - heights[i])
                        if i == 0 { path.move(to: xy) } else { path.addLine(to: xy) }
                    }
                }.stroke(trendColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                ForEach(points) { point in
                    let x = centers[point.id]
                    let h = heights[point.id]
                    let diameter: CGFloat = highlighted?.id == point.id ? 9 : 5
                    if selectedIndex == point.id {
                        Circle().stroke(trendColor,lineWidth:1.5).frame(width:15,height:15)
                            .position(x:x,y:baseline-h)
                    }
                    Circle().fill(trendColor).frame(width: diameter, height: diameter)
                        .position(x: x, y: baseline - h)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(point.label)
                        .accessibilityValue(digits(value(point.amount)))
                        .accessibilityAction { selectIndex?(point.id) }
                    if point.id % spacing == 0 {
                        Text(point.shortLabel).font(.caption2).foregroundStyle(.secondary).fixedSize()
                            .position(x: x, y: baseline + 16)
                    }
                }
                if let point = highlighted {
                    let x = centers[point.id]
                    let gap = height - heights[point.id]
                    Rectangle().fill(.secondary.opacity(0.3))
                        .frame(width: 1, height: gap).position(x: x, y: top + gap / 2)
                    tooltip(point, center: x, width: geo.size.width)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                let i = Int(floor((location.x - gutter) / step))
                if points.indices.contains(i) { selectIndex?(i) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let i = Int(floor((location.x - gutter) / step))
                    let next = points.indices.contains(i) ? i : nil
                    if next != hover.index { hover.index = next }
                case .ended: hover.index = nil
                }
            }
            .onDisappear { hover.index = nil }
        }
        .frame(height: baseline + 26)
    }
}
private struct HeatCellBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
struct Heat:View {
    let bins:[Bin],year:Int
    let showZeroUsage: Bool
    @StateObject private var hover = ChartHover()
    @Environment(\.colorScheme) private var scheme

    private func cellColor(_ amount: Int?, peak: Int, highlighted: Bool) -> Color {
        guard let amount, amount > 0 else {
            if highlighted { return Color.primary.opacity(0.16) }
            return Color.primary.opacity(scheme == .dark ? 0.09 : 0.05)
        }
        let level = highlighted ? 1 : Double(amount) / Double(peak)
        let dark = scheme == .dark
        switch level {
        case ..<0.05:
            return dark ? Color(red: 0.15, green: 0.25, blue: 0.38) : Color(red: 0.82, green: 0.90, blue: 1)
        case ..<0.20:
            return dark ? Color(red: 0.18, green: 0.38, blue: 0.64) : ReadoutStyle.sky
        case ..<0.55:
            return ReadoutStyle.accent
        default:
            return dark ? Color(red: 0.57, green: 0.77, blue: 1) : Color(red: 0.12, green: 0.30, blue: 0.57)
        }
    }

    private func tooltip(for day: Int, total: Int?) -> some View {
        let date = calendar.dateComponents([.month, .day], from: dateOf(day))
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(date.month!)月\(date.day!)日")
            Text(total.map { NumberUnits.heatmapCount($0) + " 个 Token" } ?? "暂无用量记录").monospacedDigit()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .readoutTooltip(radius: 15)
    }

    var body:some View {
        let first=dayID(calendar.date(from:DateComponents(year:year,month:1,day:1))!)
        let last=dayID(calendar.date(from:DateComponents(year:year+1,month:1,day:1))!)
        let start=first-(calendar.component(.weekday,from:dateOf(first))+5)%7
        let weeks=(last-start+6)/7
        let yearDays = first..<last
        let yearBins = ModelBreakdown.visibleBins(bins.filter { $0.undated != true && yearDays.contains($0.day) }, showZeroUsage: showZeroUsage)
        let days = Dictionary(grouping: yearBins, by: { $0.day })
            .mapValues { Totals($0).total ?? 0 }
        let peak = max(1, days.values.max() ?? 0)
        let activeDayCount = days.values.filter { $0 > 0 }.count
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("热力图").font(.headline)
                Spacer()
                Text(verbatim: "\(year) 年 · \(activeDayCount) 天有用量").foregroundStyle(.secondary)
            }
            grid(weeks: weeks, start: start, yearDays: yearDays, days: days, peak: peak)
                .onChange(of: year) { hover.index = nil }
            HStack(spacing:0){ForEach(1...12,id:\.self){i in Text("\(i)月").frame(maxWidth:.infinity,alignment:.leading)}}.font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func grid(weeks: Int, start: Int, yearDays: Range<Int>, days: [Int: Int], peak: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<weeks,id:\.self) { w in
                VStack(spacing: 3) {
                    ForEach(0..<7,id:\.self) { i in
                        let d = start + w * 7 + i
                        let shown = yearDays.contains(d)
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(cellColor(days[d], peak: peak, highlighted: hover.index == d))
                            .aspectRatio(1, contentMode: .fit)
                            .opacity(shown ? 1 : 0)
                            .contentShape(Rectangle())
                            .allowsHitTesting(shown)
                            .accessibilityElement(children: .ignore)
                            .accessibilityHidden(!shown || days[d] == nil)
                            .accessibilityLabel(shortDay(d))
                            .accessibilityValue(digits(days[d]) + " Token")
                            .onHover { inside in
                                if inside && shown {
                                    hover.index = d
                                } else if hover.index == d {
                                    hover.index = nil
                                }
                            }
                            .anchorPreference(key: HeatCellBounds.self, value: .bounds) {
                                shown && hover.index == d ? $0 : nil
                            }
                    }
                }
            }
        }
        .overlayPreferenceValue(HeatCellBounds.self) { anchor in
            GeometryReader { geometry in
                if let day = hover.index, let anchor {
                    let cell = geometry[anchor]
                    tooltip(for: day, total: days[day])
                        .alignmentGuide(.top) { $0.height + 3 - cell.minY }
                        .alignmentGuide(.leading) { size in
                            let left = cell.midX - size.width / 2
                            return -max(0, min(left, geometry.size.width - size.width))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .allowsHitTesting(false)
        }
    }
}
final class Filters:ObservableObject {
    @Published var model=""
    private let defaults: UserDefaults
    @Published var from: Date { didSet { defaults.set(from, forKey: "filterStartDate") } }
    @Published var to: Date { didSet { defaults.set(to, forKey: "filterEndDate") } }
    @Published var currentDay = dayID(Date())

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let now = Date()
        let end = min(defaults.object(forKey: "filterEndDate") as? Date ?? now, now)
        to = end
        from = min(defaults.object(forKey: "filterStartDate") as? Date ?? end.addingTimeInterval(-6*86400), end)
    }
}
enum UsagePeriod: Int, CaseIterable {
    case today = 0
    case yesterday = 5
    case dayBeforeYesterday = 6
    case week = 1
    case month = 2
    case all = 3
    case custom = 4

    var title: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .dayBeforeYesterday: return "前天"
        case .week: return "近 7 天"
        case .month: return "近 30 天"
        case .all: return "全部"
        case .custom: return "自定"
        }
    }
}
#if !PERSONAL
private typealias DashboardState<Value> = SwiftUI.State<Value>
struct Dashboard: View {
    let bins: [Bin]
    @Binding var range: UsagePeriod
    var platforms: [UsagePlatform] = []
    var isOverview = false
    @AppStorage(ProjectCatalog.key) private var assignments = Data()
    @DashboardState private var projectID = ""

    var body: some View {
        let catalog = ProjectCatalog(bins, assignments:assignments)
        UsageDashboard(bins:catalog.filtered(projectID), range:$range, platforms:platforms,
                       isOverview:isOverview, catalog:catalog, projectID:$projectID)
            .onChange(of:catalog.available) { _, available in
                if !projectID.isEmpty && !available.contains(projectID) { projectID = "" }
            }
    }
}
#else
typealias Dashboard = UsageDashboard
#endif

struct UsageDashboard:View {
    @Environment(\.exchangeRate) private var rate
    @EnvironmentObject private var unitPreferences: UnitPreferences
    @EnvironmentObject private var modelVisibility: ModelVisibilityPreferences
    private var showZeroUsage: Bool { modelVisibility.showZeroUsageModels }
    private var units: NumberUnits { unitPreferences.units }
    let bins: [Bin]
    @EnvironmentObject private var palette: ModelPalette
    @Binding var range: UsagePeriod
    var grok = false
    #if !PERSONAL
    var platforms: [UsagePlatform] = []
    var isOverview = false
    let catalog: ProjectCatalog
    @Binding var projectID: String
    #endif
    @AppStorage("costCurrency") private var currency = CostCurrency.automatic
    @StateObject private var filter=Filters()
    var today:Int { filter.currentDay }
    var start:Int {
        switch range {
        case .today, .yesterday, .dayBeforeYesterday: return end
        case .week: return today - 6
        case .month: return today - 29
        case .all: return bins.filter { $0.undated != true }.map(\.day).min() ?? today
        case .custom: return dayID(filter.from)
        }
    }
    var end:Int {
        switch range {
        case .yesterday: return today - 1
        case .dayBeforeYesterday: return today - 2
        case .custom: return dayID(filter.to)
        default: return today
        }
    }
    var rangeBins:[Bin] {
        let first=start, last=end
        return bins.filter { $0.included(from: first, through: last, allDates: range == .all) }
    }
    var visibleRangeBins: [Bin] { ModelBreakdown.visibleBins(rangeBins, showZeroUsage: showZeroUsage) }
    var models:[String] {
        Array(Set(visibleRangeBins.map(\.model))).sorted()
    }
    var filtered:[Bin] { bins.filter{filter.model.isEmpty || $0.model==filter.model} }
    func points(_ list:[Bin]) -> [Point] {
        let first=start, last=end
        let hourly=first==last
        let step=max(1,Int(ceil(Double(last-first+1)/100)))
        let groups=Dictionary(grouping:list.filter { $0.undated != true }){hourly ? $0.hour%24 : ($0.day-first)/step}
        let throughHour = max(groups.keys.max() ?? 0, calendar.component(.hour, from: Date()))
        let count=hourly ? (last == today ? min(24, throughHour+1) : 24) : max(1,(last-first)/step+1)
        return (0..<count).map{ i in
            let samples = groups[i] ?? []
            let label = hourly ? String(format: "%02d:00", i) : shortDay(first + i * step)
            let day = first + i * step
            let parts = calendar.dateComponents([.month, .day], from: dateOf(day))
            let axis = hourly ? label : "\(parts.month!)月\(parts.day!)日"
            let through = min(last, day + step - 1)
            let interval = !hourly && through > day ? label + " – " + shortDay(through) : label
            return Point(id: i, label: interval, axisLabel: axis, shortLabel: label, amount: Totals(samples), models: ModelBreakdown(samples))
        }
    }
    private var dateRange: String {
        if range == .all && !bins.contains(where: { $0.undated != true }) { return "全部" }
        func label(_ day: Int) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: dateOf(day))
            return String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!)
        }
        return start == end ? label(start) : label(start) + " – " + label(end)
    }

    var controls:some View {
        VStack(alignment:.leading){
            HStack {
                Picker("日期范围",selection:$range){
                    ForEach(UsagePeriod.allCases,id:\.self){ period in Text(period.title).tag(period) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:470)
                Spacer()
                Picker("模型",selection:$filter.model){
                    Text("全部模型").tag("")
                    ForEach(models,id:\.self){ Text($0).tag($0) }
                }.labelsHidden().frame(width: 164, alignment: .trailing)
                #if !PERSONAL
                ProjectMenu(catalog:catalog,selection:$projectID)
                #endif
            }
            #if !PERSONAL
            if !projectID.isEmpty {
                ProjectChip(name:catalog.names[projectID] ?? "项目",selection:$projectID)
            }
            #endif
            if range == .custom {
                HStack{
                    DatePicker("从",selection:$filter.from,in:...filter.to,displayedComponents:.date)
                    DatePicker("到",selection:$filter.to,in:filter.from...Date(),displayedComponents:.date)
                }
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .fixedSize()
            }
        }.onChange(of:models){_,new in
            if !filter.model.isEmpty && !new.contains(filter.model) {filter.model=""}
        }
    }
    func stat(_ title:String,_ text:String,_ hint:String)->some View {
        VStack(alignment:.leading,spacing:6){
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(text).font(.system(size:19,weight:.semibold,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }.help(hint).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func grokDetail(_ list: [Bin]) -> some View {
        func sum(_ field: KeyPath<Bin, Int?>) -> Int? {
            let values = list.compactMap { $0[keyPath: field] }
            return values.count == list.count ? values.reduce(0,+) : nil
        }
        let cache = sum(\.cacheReadTokens), reasoning = sum(\.reasoningTokens)
        return HStack(spacing: 20) {
            Text("缓存读取  \(units.format(cache))").help("已包含在输入中 · " + digits(cache))
            Text("推理  \(units.format(reasoning))").help("已包含在输出中 · " + digits(reasoning))
            Spacer()
            Text("本机 Grok 会话").help("按每轮结束时间统计，相同会话的副本只算一次。")
        }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }
    private var countTitle: String { grok ? "模型调用" : "用量记录" }
    private func countValue(_ a: Totals) -> Int { grok ? a.count : a.records }

    func summary(_ a:Totals, list:[Bin])->some View {
        VStack(alignment:.leading,spacing:12){
            HStack(alignment:.center,spacing:16){
                VStack(alignment:.leading,spacing:4) {
                    Text("总 Token").foregroundStyle(.secondary)
                    Text(units.format(a.total)).font(.system(size:36,weight:.bold,design:.rounded)).foregroundStyle(ReadoutStyle.accent)
                        .lineLimit(1).minimumScaleFactor(0.7).help(digits(a.total))
                }.frame(width:158,alignment:.leading)
                Divider().frame(height:44)
                stat(a.partialInput ? "已知输入" : "输入",units.format(a.input),digits(a.input) + " · 含缓存")
                stat(a.partialOutput ? "已知输出" : "输出",units.format(a.output),digits(a.output))
                stat(countTitle, a.records == 0 && (a.total ?? 0) > 0 ? "—" : units.format(countValue(a)),
                     digits(countValue(a)) + (grok ? " 次模型调用" : " 条非零用量记录。Grok 按轮次和模型计，分页历史不推算次数。"))
                costMenu(a)
            }
            if grok && !list.isEmpty { grokDetail(list) }
            if a.unallocated > 0 {
                Text("含 " + digits(a.unallocated) + " 个无法按日期分配的 Token，趋势图和热力图不含这部分。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if a.compactionTokens > 0 {
                Text("其中上下文压缩 " + digits(a.compactionTokens) + " Token")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if a.partialInput || a.partialOutput {
                Text("部分记录缺少分项，输入、输出和对应趋势仅显示已知用量。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if a.priced < a.count || a.unallocated > 0 {
                Text(a.priced==0 ? "所选记录暂无可用定价" : "* 仅估算可定价部分，未覆盖全部用量").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).background(LinearGradient(colors:[ReadoutStyle.accent.opacity(0.10),ReadoutStyle.sky.opacity(0.06)],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:16))
    }
    private func costMenu(_ totals: Totals) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu("参考成本") {
                Picker("显示币种", selection: $currency) {
                    ForEach(CostCurrency.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.pickerStyle(.inline)
                Divider()
                Text("DeepSeek 按中国官网人民币峰谷价估算")
                Text("自动模式下国产模型默认使用人民币")
                Text(rate.label)
            }
            .menuStyle(.borderlessButton)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help("切换参考成本币种 · \(currency.rawValue)\n\(rate.label)")
            Text(totals.cost(currency, rate: rate))
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.75).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    func detail(_ models: ModelBreakdown, _ total: Int) -> some View {
        let groups = models.amounts
        let keys = models.visibleNames(showZeroUsage: showZeroUsage, by: { $0.total ?? 0 })
        return VStack(alignment:.leading,spacing:12) {
            Text("模型分布").font(.headline)
            Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:10) {
                GridRow {
                    Text("模型").gridColumnAlignment(.leading)
                    Text(countTitle);Text("输入");Text("输出");Text("总量");Text("参考成本");Text("占比")
                }.foregroundStyle(.secondary)
                ForEach(keys,id:\.self){ key in
                    let a=groups[key]!
                    let ratio=Double(a.total ?? 0)/Double(max(1,total))
                    GridRow {
                        Button(key){ filter.model=filter.model==key ? "":key }.buttonStyle(.plain).help(key).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                        Text(a.records == 0 && (a.total ?? 0) > 0 ? "—" : units.format(countValue(a))).help(digits(countValue(a)))
                        Text(units.format(a.input) + (a.partialInput && a.input != nil ? "*" : "")).help(digits(a.input))
                        Text(units.format(a.output) + (a.partialOutput && a.output != nil ? "*" : "")).help(digits(a.output))
                        Text(units.format(a.total)).fontWeight(.semibold).help(digits(a.total))
                        Text(a.cost(currency, rate: rate))
                        HStack(spacing:5){
                            let color = palette.color(for: .model(key))
                            Capsule().fill(color.opacity(0.12)).frame(width:52,height:6).overlay(alignment:.leading){
                                Capsule().fill(color).frame(width:52*ratio)
                            }
                            Text(ratio > 0 && ratio < 0.001 ? "<0.1%" : String(format:"%.1f%%",ratio*100)).frame(width:54,alignment:.trailing)
                        }
                    }
                }
            }.monospacedDigit().font(.callout)
        }
    }
    var body:some View {
        let last = end
        VStack(spacing:16){
            controls
            #if !PERSONAL
            if !platforms.isEmpty {
                UsageBoard(platforms: platforms, isOverview: isOverview, rows: visibleRangeBins, history: bins,
                           units: units, period: dateRange, start: start, end: last,
                           showZeroUsage: showZeroUsage, model: $filter.model,
                           currency: $currency, points: points, catalog:catalog, projectID:$projectID)
            } else {
                legacyContent
            }
            #else
            legacyContent
            #endif
        }
        .task {
            while !Task.isCancelled {
                let now = Date()
                let day = dayID(now)
                if filter.currentDay != day { filter.currentDay = day }
                let seconds = max(1, dateOf(day+1).timeIntervalSince(now))
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }

    private var legacyContent: some View {
        let all = filtered, last = end
        let list = visibleRangeBins.filter { filter.model.isEmpty || $0.model == filter.model }
        let a = Totals(list)
        return ScrollView {
            VStack(alignment:.leading,spacing:16){
                summary(a, list:list)
                if !list.isEmpty {
                    let breakdown = ModelBreakdown(list)
                    let dated = list.filter { $0.undated != true }
                    if !dated.isEmpty {
                        Graph(units: units, dateRange: dateRange, points: points(dated), models: ModelBreakdown(dated), showZeroUsage: showZeroUsage)
                    }
                    if !breakdown.visibleNames(showZeroUsage: showZeroUsage, by: { $0.total ?? 0 }).isEmpty {
                        Divider()
                        detail(breakdown, a.total ?? 0)
                    }
                } else {
                    HStack {
                        Text(!showZeroUsage && !rangeBins.isEmpty && visibleRangeBins.isEmpty ? "所选范围暂无非零用量记录" : "所选范围暂无用量记录").foregroundStyle(.secondary)
                        if grok && !bins.isEmpty && range != .all {
                            Button("查看全部") { range = .all; filter.model = "" }
                        }
                    }.padding(.vertical,30)
                }
                Divider()
                Heat(bins:all,year:calendar.component(.year,from:dateOf(last)),showZeroUsage: showZeroUsage)
            }.padding(.bottom,12).padding(.trailing,6)
        }
    }
}
