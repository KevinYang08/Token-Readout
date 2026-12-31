import Foundation

extension QuotaSnapshot.Window {
    var shortTitle: String { title.replacingOccurrences(of: "限额", with: "") }
    func expired(_ now: Date) -> Bool { reset <= now.timeIntervalSince1970 }
    func reminder(_ now: Date) -> Bool {
        remaining >= 30 && !expired(now) && reset - now.timeIntervalSince1970 <= 3600
    }
    func caption(_ now: Date) -> String {
        guard !expired(now) else { return "待更新" }
        return remainingText
    }
}

extension QuotaSnapshot {
    func nextReset(at now: Date) -> Window? {
        windows.filter { !$0.expired(now) }.min { $0.reset < $1.reset }
    }
}

struct UsagePlatform: Identifiable {
    let id: String
    var quota: QuotaSnapshot?
    // A missing log must stay distinct from a valid log outside the date filter.
    var unavailable: String?
    // An unlimited source is different from a metered source with no local snapshot.
    static func supportsQuota(_ source: String) -> Bool { source != "DSH" }
    var showsQuota: Bool { Self.supportsQuota(id) }
    var limits: [QuotaSnapshot.Window] { showsQuota ? quota?.windows ?? [] : [] }
    var name: String { Self.label(id) }

    var quotaFallback: String {
        if !limits.isEmpty { return "待更新" }
        return unavailable == "正在读取本机日志" ? "读取中" : "额度未知"
    }

    var quotaExplanation: String {
        if !limits.isEmpty { return "额度已到重置时间，等待新记录。" }
        if unavailable == "正在读取本机日志" { return "正在读取本机额度记录。" }
        return "本机记录中没有可用的剩余额度和重置时间。"
    }

    static func label(_ key: String) -> String {
        switch key {
        case "DSH": "DeepSeek"
        case "MiniMax": "MiniMax"
        default: key
        }
    }
}

/// All project adapters normalize input to INCLUDE cache, and output to
/// INCLUDE reasoning. Charge each piece once, including explicit zero rates.
struct UsagePrice: Codable, Equatable {
    let currency: String
    let input, output, read, write: Double

    var valid: Bool {
        ["CNY", "USD"].contains(currency) && [input,output,read,write].allSatisfy {
            $0.isFinite && (0...1_000_000).contains($0)
        }
    }

    func applying(to row: Bin) -> Bin {
        guard valid, row.count > 0 else { return row }
        var result = row
        result.priced = 0
        result.cost = nil
        result.currency = currency
        result.customPrice = true
        guard (row.unknownCalls ?? 0) == 0, let i = row.input, let o = row.output, i >= 0, o >= 0,
              row.partialInput != true, row.partialOutput != true,
              i + o == row.total, i == 0 || read == input || row.cacheReadTokens != nil,
              i == 0 || write == input || row.cacheWriteTokens != nil else { return result }
        let r = row.cacheReadTokens ?? 0, w = row.cacheWriteTokens ?? 0
        guard r >= 0, w >= 0, r <= i, w <= i-r else { return result }
        result.cost = (Double(i-r-w)*input + Double(r)*read + Double(w)*write + Double(o)*output) / 1_000_000
        result.priced = row.count
        return result
    }

    static func decode(_ data: Data) -> [String:Self] {
        ((try? JSONDecoder().decode([String:Self].self, from:data)) ?? [:]).filter { $0.value.valid }
    }
}

struct UsageFacts {
    let totals: Totals
    private(set) var read: Int?, written: Int?, reasoning: Int?
    private(set) var readPartial = false, writePartial = false, reasoningPartial = false
    private(set) var eligible = 0, hits = 0, calls = 0, callsPartial = false
    var dollars: Double { totals.usd }
    var yuan: Double { totals.cny }
    var tokens: Int { totals.total ?? 0 }
    var hit: Double? { eligible > 0 ? Double(hits) / Double(eligible) : nil }
    var hitLabel: String {
        guard let hit else { return "—" }
        return (100*hit).formatted(.number.precision(.fractionLength(0...1))) + "%"
    }
    var missing: Int { max(0, tokens - (totals.input ?? 0) - (totals.output ?? 0)) }
    var incomplete: Bool { readPartial || writePartial || reasoningPartial || callsPartial || totals.partialInput || totals.partialOutput }
    var knownCalls: Int? { calls == 0 && callsPartial ? nil : calls }

    init(_ rows: [Bin]) {
        totals = Totals(rows)
        for row in rows {
            calls += max(0, row.count - (row.unknownCalls ?? 0))
            guard row.total > 0 else { continue }
            if let n = row.cacheReadTokens {
                read = (read ?? 0) + n
                if let input = row.input, input >= n, row.partialInput != true {
                    eligible += input
                    hits += n
                } else { readPartial = true }
            } else { readPartial = true }
            if let n = row.cacheWriteTokens { written = (written ?? 0) + n }
            else { writePartial = true }
            if let n = row.reasoningTokens { reasoning = (reasoning ?? 0) + n }
            else { reasoningPartial = true }
            if row.count == 0 || (row.unknownCalls ?? 0) > 0 { callsPartial = true }
        }
    }
    func amount(_ currency: CostCurrency, rate: ExchangeRate = .standard) -> Double? {
        totals.amount(currency, rate: rate)
    }
    var originalCost: String {
        totals.cost(.automatic).replacingOccurrences(of:"\n", with:" + ")
    }

    // Cards and trends must use a single currency, even with mixed pricing.
    func chartCurrency(_ currency: CostCurrency) -> CostCurrency {
        currency == .automatic ? (totals.onlyYuan ? .cny : .usd) : currency
    }
}

struct ContextReading: Identifiable {
    let id: Int
    let model: String
    let time: Date
    let limit, input: Int
    let cached, output: Int?
    var fill: Double { Double(input) / Double(limit) }

    init?(_ raw: [Int?], model: String, id: Int) {
        guard raw.count == 5, let stamp = raw[0], let limit = raw[1], let input = raw[2],
              stamp >= 0, limit > 0, (0...limit).contains(input),
              raw[3].map({ (0...input).contains($0) }) ?? true, (raw[4] ?? 0) >= 0 else { return nil }
        self.id = id
        self.model = model
        time = Date(timeIntervalSince1970: Double(stamp)/1000)
        self.limit = limit
        self.input = input
        cached = raw[3]
        output = raw[4]
    }
}

enum BillGroup: String, CaseIterable {
    case model = "模型", platform = "平台", project = "项目", session = "会话"

    static func options(isOverview: Bool) -> [Self] {
        isOverview ? allCases : [.model, .project, .session]
    }

    func key(_ b: Bin) -> String {
        switch self {
        case .model: b.model
        case .platform: b.source
        case .project: b.effectiveProject?.id ?? "_"
        case .session: b.source + "/" + (b.session ?? "_")
        }
    }

    func grouped(_ rows: [Bin]) -> [BillRow] {
        Dictionary(grouping: rows, by: key).map { id, bins in
            BillRow(group: self, key: id, bins: bins)
        }.sorted {
            return $0.facts.tokens == $1.facts.tokens ? $0.key < $1.key : $0.facts.tokens > $1.facts.tokens
        }
    }
}

struct ModelShareSelection {
    private var name: String?

    mutating func hover(_ model: String, inside: Bool) {
        if inside { name = model }
        else if name == model { name = nil }
    }

    func caption(in groups: [BillRow], total: Int) -> (name: String, leadingShare: String)? {
        guard total > 0, let top = groups.first else { return nil }
        let hovered = name.flatMap { key in groups.first { $0.key == key && $0.facts.tokens > 0 } }
        return (hovered?.key ?? top.key, Self.percentage(top.facts.tokens, of: total))
    }

    static func percentage(_ tokens: Int, of total: Int) -> String {
        guard total > 0 else { return "—" }
        let percent = 100 * Double(tokens) / Double(total)
        return percent > 0 && percent < 0.1 ? "<0.1%" : String(format: "%.1f%%", percent)
    }
}

struct BillRow: Identifiable {
    let group: BillGroup
    let key: String
    let bins: [Bin]
    let facts: UsageFacts
    var id: String { group.rawValue + "/" + key }
    var models: [String] { Set(bins.map(\.model)).sorted() }
    var session: String? { group == .session ? bins.first?.session : nil }
    var project: UsageProject? { bins.first?.effectiveProject }
    var first: Date? { bins.compactMap(\.firstSeen).min().map { Date(timeIntervalSince1970: Double($0)/1000) } }
    var last: Date? { bins.compactMap(\.lastSeen).max().map { Date(timeIntervalSince1970: Double($0)/1000) } }
    var contexts: [ContextReading] {
        var result = [ContextReading]()
        for b in bins {
            for raw in b.contexts ?? [] {
                if let value = ContextReading(raw, model:b.model, id:result.count) { result.append(value) }
            }
        }
        return result.sorted { $0.time > $1.time }
    }

    init(group: BillGroup, key: String, bins: [Bin]) {
        self.group = group
        self.key = key
        self.bins = bins
        facts = UsageFacts(bins)
    }

    var isReview: Bool {
        group == .session && bins.first?.source == "Codex" && bins.contains { $0.model == "codex-auto-review" }
    }

    var conversationName: String? {
        guard session != nil else { return nil }
        return bins.first(where: { $0.sessionName?.isEmpty == false })?.sessionName
    }

    // Keep local names out of the anonymous CSV title.
    var displayName: String {
        if group == .project { return project?.name ?? "未分配项目" }
        guard group == .session else { return title }
        guard session != nil else { return "未分配" }
        return conversationName ?? (isReview ? "自动审核" : "未命名会话")
    }

    var title: String {
        switch group {
        case .model: return key
        case .platform: return UsagePlatform.label(key)
        case .project: return project.map { "项目 · " + $0.id.prefix(8).uppercased() } ?? "未分配项目"
        case .session:
            let source = UsagePlatform.label(bins.first?.source ?? "")
            return source + (session.map { " · " + $0.prefix(8).uppercased() } ?? " · 未分配")

        }
    }

    /// Exact counters only. Export native currencies separately. Exclude
    /// aliases, service keys, raw identifiers, prompts and the source path.
    static func csv(_ rows: [Self], period: String) -> String {
        func number(_ value: Int?) -> String { value.map(String.init) ?? "" }
        func field(_ item: String) -> String {
            let safe = item.first.map { "=+-@\t\r\n".contains($0) } == true ? "'" + item : item
            return "\"" + safe.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        var lines = ["日期范围,分组,名称,Token,输入,输出,缓存读取,缓存写入,可核对输入,命中率,推理,已知调用,已计价调用,参考人民币,参考美元,分项完整,计价完整,其中上下文压缩"]
        func append(_ row: Self, date: String) {
            let f = row.facts, t = f.totals
            let line = [field(date),field(row.group.rawValue),field(row.title),String(f.tokens),
                        number(t.input),number(t.output),number(f.read),
                        number(f.written),String(f.eligible),f.hit.map { String(format:"%.6f%%", $0*100) } ?? "",number(f.reasoning),
                        number(f.knownCalls),String(t.priced),t.priced > 0 ? String(f.yuan) : "",
                        t.priced > 0 ? String(f.dollars) : "",f.incomplete ? "否" : "是",
                        t.priced == t.count && t.unallocated == 0 ? "是" : "否",String(t.compactionTokens)]
            lines.append(line.joined(separator:","))
        }
        for row in rows {
            let unknown = row.bins.filter { $0.undated == true }
            if unknown.isEmpty { append(row, date:period); continue }
            let dated = row.bins.filter { $0.undated != true }
            if !dated.isEmpty { append(Self(group:row.group,key:row.key,bins:dated), date:period) }
            append(Self(group:row.group,key:row.key,bins:unknown), date:"未分配日期")
        }
        return "\u{feff}" + lines.joined(separator:"\r\n") + "\r\n"
    }
}
