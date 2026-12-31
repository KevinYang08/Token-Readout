import Foundation

enum NumberUnits: String, CaseIterable {
    case international = "K / M"
    case chinese = "万 / 亿"

    func format(_ count: Int?) -> String {
        format(count, maxDecimals: 2)
    }

    static func heatmapCount(_ count: Int) -> String {
        chinese.format(count, maxDecimals: 1)
    }

    private func format(_ count: Int?, maxDecimals: Int) -> String {
        guard let count else { return "—" }
        let locale = Locale(identifier: "en_US")
        guard count >= 10_000 else { return count.formatted(.number.locale(locale)) }
        let divisor: Double
        let suffix: String
        switch self {
        case .international:
            (divisor, suffix) = count >= 1_000_000 ? (1_000_000, "M") : (1_000, "K")
        case .chinese:
            (divisor, suffix) = count >= 100_000_000 ? (100_000_000, "亿") : (10_000, "万")
        }
        let value = Double(count) / divisor
        let decimals = divisor <= 10_000 && value >= 100 ? 1 : maxDecimals
        let number = value.formatted(.number.locale(locale).grouping(.never)
            .precision(.fractionLength(0...decimals)))
        if suffix == "K" && number == "1000" { return "1M" }
        if suffix == "万" && number == "10000" { return "1亿" }
        return number + suffix
    }
}

struct TrendScale {
    let step: Int
    let intervals: Int
    var ceiling:Int { step * intervals }

    init(maximum:Int) {
        let target = max(1, Double(maximum)/5)
        let magnitude = pow(10, floor(log10(target)))
        let unit = [1.0,1.5,2,2.5,3,4,5,6,8,10].first { $0*magnitude >= target } ?? 10
        let increment = Int(ceil(unit*magnitude))
        step = increment
        intervals = max(3, Int(ceil(Double(maximum)/Double(increment))))
    }

}
