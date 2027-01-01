import Foundation

/// Natural weeks begin at 00:00 Monday in Beijing. The current hour cannot be
/// split reliably from a Bin, so both sides stop at the last completed hour.
struct ReportWeek: Equatable {
    let monday: Int
    let currentMonday: Int
    let elapsed: Int
    var isCurrent: Bool { monday == currentMonday }
    var period: UsageInterval { UsageInterval(hours: monday*24 ..< (monday*24 + elapsed)) }
    var prior: UsageInterval { UsageInterval(hours: (monday-7)*24 ..< ((monday-7)*24 + elapsed)) }
    var title: String { reportDay(monday) + " – " + reportDay(monday+6) }
    var caption: String {
        if !isCurrent { return "对比 " + reportDay(monday-7) + " – " + reportDay(monday-1) }
        return "截至 " + shortDay(monday+elapsed/24) + String(format:" %02d:00",elapsed%24) + " · 对比上周相同时段"
    }

    static func containing(_ day: Int) -> Int {
        day - (calendar.component(.weekday,from:dateOf(day)) + 5) % 7
    }

    init(day: Int? = nil, now: Date = Date()) {
        let current = Self.containing(dayID(now))
        currentMonday = current
        monday = min(current,day.map(Self.containing) ?? (current-7))
        elapsed = min(168,max(0,UsageInterval.hour(at:now) - monday*24))
    }
}

struct ReportDay: Identifiable {
    let id: Int
    let hours: Int
    let tokens, previous: Int?
    var interval: UsageInterval { UsageInterval(hours:id*24 ..< (id*24+hours)) }
    var weekday: String { ["日","一","二","三","四","五","六"][calendar.component(.weekday,from:dateOf(id))-1] }
    var label: String { shortDay(id) + " 周" + weekday }
}

/// Keep diagnostic details and all local display names out of the export.
/// These notices describe the sources, not a particular date or project.
struct WeeklyScope {
    let title: String
    let warningCount: Int
    let missing, pending: [String]

    init(_ sources:[SourceCoverage], projectID:String = "", model:String = "") {
        func labels(_ sources:[SourceCoverage]) -> [String] {
            sources.map { UsagePlatform.label($0.id) }
        }
        var parts = [labels(sources).joined(separator:"、")]
        if !projectID.isEmpty {
            parts.append(projectID == ProjectCatalog.unassigned ? ProjectCatalog.unassignedTitle :
                         "项目 · " + projectID.prefix(8).uppercased())
        }
        if !model.isEmpty { parts.append(model) }
        title = parts.filter { !$0.isEmpty }.joined(separator:" · ")
        warningCount = sources.reduce(0) { $0 + $1.warnings.count }
        missing = labels(sources.filter(\.unavailable))
        pending = labels(sources.filter(\.pending))
    }

    var notices: [String] {
        var notes = [String]()
        if warningCount > 0 { notes.append("\(warningCount) 项日志异常待核对（全部日期）") }
        if !missing.isEmpty { notes.append(missing.joined(separator:"、") + " 暂无数据") }
        return notes
    }
}

struct WeeklyReport {
    let week: ReportWeek
    let rows, prior: [Bin]
    let current, previous: UsageFacts
    let days: [ReportDay]

    init(_ history: [Bin], week: ReportWeek, showZeroUsage: Bool, prices: [String:UsagePrice] = [:]) {
        self.week = week
        func priced(_ period: UsageInterval) -> [Bin] {
            ModelBreakdown.visibleBins(period.rows(in:history),showZeroUsage:showZeroUsage)
                .map { prices[$0.model]?.applying(to:$0) ?? $0 }
        }
        let now = priced(week.period), before = priced(week.prior)
        rows = now
        prior = before
        current = UsageFacts(now)
        previous = UsageFacts(before)
        func byDay(_ items:[Bin]) -> [Int:Int] {
            Dictionary(grouping:items,by:\.day).mapValues { list in list.reduce(0) { $0 + $1.total } }
        }
        let sums = byDay(now), priorSums = byDay(before)
        days = (0..<7).map { i in
            let day = week.monday + i
            return ReportDay(id:day,hours:max(0,min(24,week.elapsed-i*24)),tokens:sums[day],previous:priorSums[day-7])
        }
    }

    func costCurrency(_ preference: CostCurrency) -> CostCurrency {
        // Both weeks share the same unit, even when their original currencies differ.
        (current.totals.priced > 0 ? current : previous).chartCurrency(preference)
    }

    var activeDays: Int { days.filter { ($0.tokens ?? 0) > 0 }.count }
    var peak: ReportDay? { days.filter { ($0.tokens ?? 0) > 0 }.max { ($0.tokens ?? 0) < ($1.tokens ?? 0) } }
    var comparable: Bool { !rows.isEmpty && !prior.isEmpty }
    var tokenChange: String {
        guard comparable else { return "暂无可比记录" }
        guard previous.tokens > 0 else { return "上期为 0" }
        let delta = Double(current.tokens-previous.tokens)/Double(previous.tokens)*100
        if delta == 0 { return "与上期持平" }
        if abs(delta) < 0.1 { return delta < 0 ? "下降不足 0.1%" : "增长不足 0.1%" }
        return String(format:"较上期 %+.1f%%",delta)
    }
    var hitChange: String {
        guard let a = current.hit, let b = previous.hit else { return "暂无可比记录" }
        let delta = (a - b) * 100
        if delta == 0 { return "与上期持平" }
        if abs(delta) < 0.1 { return "变化不足 0.1 个百分点" }
        return String(format:"%+.1f 个百分点",delta)
    }

    func markdown(currency: CostCurrency, rate: ExchangeRate, scope: WeeklyScope) -> String {
        func money(_ f:UsageFacts) -> String {
            f.totals.cost(currency,rate:rate).replacingOccurrences(of:"\n",with:" + ")
                .replacingOccurrences(of:"*",with:"（部分计价）")
        }
        func row(_ title:String,_ a:String,_ b:String) -> String {
            "| \(title) | \(rows.isEmpty ? "—" : a) | \(prior.isEmpty ? "—" : b) |"
        }
        func text(_ value:Int?) -> String { digits(value) }
        func delta(_ a:Int?,_ b:Int?) -> String {
            guard let a, let b else { return "—" }
            return (a > b ? "+" : a < b ? "−" : "") + text(abs(a-b))
        }
        var lines = [
            "# Token Readout 用量周报", "",
            week.title + "（北京时间）", "", week.caption, "", scope.title, "",
            "| 指标 | 本期 | 上期 |","| --- | ---: | ---: |",
            row("总 Token",text(current.tokens),text(previous.tokens)),
            row("已知输入（含缓存）",text(current.totals.input),text(previous.totals.input)),
            row("已知输出（含推理）",text(current.totals.output),text(previous.totals.output)),
            row("缓存读取",text(current.read),text(previous.read)),
            row("缓存写入",text(current.written),text(previous.written)),
            row("推理",text(current.reasoning),text(previous.reasoning)),
            row("上下文压缩 Token（已含在总量中）",text(current.totals.compactionTokens),text(previous.totals.compactionTokens)),
            row("可核对输入",text(current.eligible),text(previous.eligible)),
            row("缓存命中率",current.hitLabel,previous.hitLabel),
            row("已知调用",text(current.knownCalls),text(previous.knownCalls)),
            row("已计价调用",text(current.totals.priced),text(previous.totals.priced)),
            row("参考花费",money(current),money(previous)), "",
            "总 Token " + tokenChange + "，缓存命中率 " + hitChange + "。", ""
        ]
        if let peak {
            lines += ["本期有 \(activeDays) 天记录到用量。\(peak.label) 用量最高，达到 \(text(peak.tokens)) Token。", ""]
        }
        lines += ["## 每日用量", "", "| 日期 | Token | 上周同日 | 变化 |", "| --- | ---: | ---: | ---: |"]
        for item in days where item.hours > 0 {
            let time = item.hours == 24 ? "" : String(format:"（截至 %02d:00）",item.hours)
            lines.append("| \(reportDay(item.id))\(time) | \(text(item.tokens)) | \(text(item.previous)) | \(delta(item.tokens,item.previous)) |")
        }
        for group in [BillGroup.platform,.model,.project] {
            let groups = group.grouped(rows)
            let previousGroups = group.grouped(prior)
            if groups.isEmpty && previousGroups.isEmpty { continue }
            let before = Dictionary(uniqueKeysWithValues:previousGroups.map { ($0.key,$0.facts.tokens) })
            let seen = Set(groups.map(\.key))
            lines += ["","## 按" + group.rawValue + "统计", "",
                      "| \(group.rawValue) | 本期 Token | 上期 Token | 变化 | 本期已知调用 | 本期参考花费 |",
                      "| --- | ---: | ---: | ---: | ---: | ---: |"]
            for item in groups {
                let previous = before[item.key], f = item.facts
                lines.append("| \(item.title) | \(text(f.tokens)) | \(text(previous)) | \(delta(f.tokens,previous)) | \(text(f.knownCalls)) | \(money(f)) |")
            }
            for item in previousGroups where !seen.contains(item.key) {
                lines.append("| \(item.title) | — | \(text(item.facts.tokens)) | — | — | — |")
            }
        }
        lines += ["","## 统计范围","","- 仅含本机已启用来源的有日期记录。未分配日期的用量不参与比较，破折号表示没有可用记录。"]
        if week.isCurrent { lines.append("- 本周和上周均只取已结束的整小时。") }
        for notice in scope.notices { lines.append("- " + notice + "。") }
        if !scope.pending.isEmpty { lines.append("- " + scope.pending.joined(separator:"、") + " 有用量记录待匹配，暂未计入。") }
        if current.incomplete || previous.incomplete { lines.append("- 分项或调用次数不全，仅汇总已知值。") }
        lines.append("- 费用按当前单价估算，不代表账单。" + (currency == .automatic ? "保留原币种。" : rate.label + "。"))
        return lines.joined(separator:"\n") + "\n"
    }
}
