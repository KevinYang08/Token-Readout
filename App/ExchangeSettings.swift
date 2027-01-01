#if !PERSONAL
import SwiftUI

extension ExchangeRate {
    static func parse(_ text: String) -> ExchangeRate? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .replacingOccurrences(of: ",", with: ".") ?? ""
        guard value.range(of: #"^[0-9]{1,4}(?:\.[0-9]{1,6})?$"#, options: .regularExpression) != nil,
              let number = Double(value) else { return nil }
        return ExchangeRate(number)
    }
}

// The only online operation. The fixed request never receives logs or preferences.
enum ExchangeFeed {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
    private struct Response: Decodable {
        struct Quote: Decodable {
            struct Rates: Decodable { let CNY: String }
            let currency: String
            let rates: Rates
        }
        let data: Quote
    }

    static func decode(_ data: Data) throws -> ExchangeRate {
        let quote = try JSONDecoder().decode(Response.self, from: data).data
        guard quote.currency == "USD", let value = Double(quote.rates.CNY),
              let rate = ExchangeRate(value) else { throw URLError(.cannotParseResponse) }
        return rate
    }

    static func fetch() async throws -> ExchangeRate {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://api.coinbase.com/v2/exchange-rates?currency=USD")!
        let (data, response) = try await session.data(from: url, delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 512 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return try decode(data)
    }
}

@MainActor
final class ExchangePreferences: ObservableObject {
    enum Interval: Int, CaseIterable {
        case quarterHour = 900, hour = 3600, sixHours = 21600, day = 86400
        var label: String {
            switch self {
            case .quarterHour: "15 分钟"
            case .hour: "1 小时"
            case .sixHours: "6 小时"
            case .day: "24 小时"
            }
        }
    }
    struct Quote {
        let rate: ExchangeRate
        let fetched: Date
    }
    private let defaults: UserDefaults
    private let fetch: () async throws -> ExchangeRate
    private var active = false
    private var job: Task<Void, Never>?
    @Published private(set) var manual: ExchangeRate
    @Published private(set) var quote: Quote?
    @Published private(set) var updating = false
    @Published private(set) var failedAt: Date?
    @Published var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            defaults.set(automatic, forKey: "fx.automatic")
            failedAt = nil
            schedule(force: automatic)
        }
    }
    @Published var interval: Interval {
        didSet {
            guard interval != oldValue else { return }
            defaults.set(interval.rawValue, forKey: "fx.interval")
            if !updating { schedule() }
        }
    }

    init(defaults: UserDefaults = .standard, fetch: @escaping () async throws -> ExchangeRate = ExchangeFeed.fetch) {
        self.defaults = defaults
        self.fetch = fetch
        manual = ExchangeRate(defaults.double(forKey: "fx.custom")) ?? .standard
        interval = Interval(rawValue: defaults.integer(forKey: "fx.interval")) ?? .hour
        automatic = defaults.bool(forKey: "fx.automatic")
        if let saved = defaults.dictionary(forKey: "fx.lastQuote"),
           let value = saved["rate"] as? Double, let rate = ExchangeRate(value),
           let time = saved["fetched"] as? Date, time <= Date() {
            quote = Quote(rate: rate, fetched: time)
        }
    }

    var current: ExchangeRate { automatic ? (quote?.rate ?? manual) : manual }
    var failureNotice: String? {
        guard automatic, failedAt != nil, !updating else { return nil }
        return quote == nil ? "更新失败，暂用自定义汇率" : "更新失败，沿用上次获取的汇率"
    }

    func save(_ rate: ExchangeRate) {
        manual = rate
        defaults.set(rate.yuanPerDollar, forKey: "fx.custom")
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        schedule()
    }

    func refresh() {
        guard !updating else { return }
        schedule(force: true)
    }

    // Sleep until the quote is due. Manual mode and inactive windows require no timer.
    func delay(at now: Date) -> TimeInterval {
        guard let last = failedAt ?? quote?.fetched, last <= now else { return 0 }
        let seconds = failedAt == nil ? interval.rawValue : min(interval.rawValue, 900)
        return max(0, Double(seconds) - now.timeIntervalSince(last))
    }

    private func schedule(force: Bool = false) {
        job?.cancel()
        job = nil
        updating = false
        guard active, automatic else { return }
        let delay = force ? 0 : delay(at: Date())
        job = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(5)) }
                catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.updating = true
            do {
                let value = try await self.fetch()
                guard !Task.isCancelled else { return }
                let now = Date()
                self.quote = Quote(rate: value, fetched: now)
                self.defaults.set(["rate": value.yuanPerDollar, "fetched": now], forKey: "fx.lastQuote")
                self.failedAt = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.failedAt = Date()
            }
            self.schedule()
        }
    }
}

private typealias FXState<Value> = SwiftUI.State<Value>

// Keep the conversion value and the live object used in popovers on the same subscription.
struct ExchangeScope: ViewModifier {
    @ObservedObject var rates: ExchangePreferences

    func body(content: Content) -> some View {
        content.environment(\.exchangeRate, rates.current).environmentObject(rates)
    }
}

struct CostExchangeLine: View {
    @ObservedObject var rates: ExchangePreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(rates.current.label).font(.callout).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Toggle("自动更新", isOn: $rates.automatic)
                    .toggleStyle(.switch).controlSize(.small).fixedSize()
                    .accessibilityLabel("自动更新汇率")
                    .help("与汇率设置同步。开启后在前台向 Coinbase 查询美元兑人民币汇率。")
            }
            if rates.automatic {
                HStack(spacing: 4) {
                    Group {
                        if let quote = rates.quote {
                            Text("Coinbase ·")
                            Text(quote.fetched, format: .dateTime.month().day().hour().minute())
                        } else {
                            Text(rates.updating ? "正在获取报价，暂用自定义汇率" : "Coinbase · 尚未获取报价")
                        }
                    }.foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Button(rates.updating ? "更新中…" : "立即更新") { rates.refresh() }
                        .buttonStyle(.link).disabled(rates.updating)
                }.font(.caption)
                if let message = rates.failureNotice {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("当前使用自定义汇率，开启后从 Coinbase 获取。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ExchangeSettings: View {
    @ObservedObject var rates: ExchangePreferences
    @FXState private var draft = ""
    @AppStorage("costCurrency") private var currency = CostCurrency.automatic
    private var parsed: ExchangeRate? { ExchangeRate.parse(draft) }

    private func apply() {
        guard let rate = parsed else { return }
        rates.save(rate)
        draft = rate.number
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text("当前汇率").font(.callout).foregroundStyle(.secondary)
                    Text(rates.current.label)
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }.padding(.vertical, 4)
                Picker("汇率来源", selection: $rates.automatic) {
                    Text("自定义").tag(false)
                    Text("自动更新").tag(true)
                }.pickerStyle(.segmented)
            }
            if rates.automatic {
                Section {
                    Picker("更新间隔", selection: $rates.interval) {
                        ForEach(ExchangePreferences.Interval.allCases, id: \.self) {
                            Text($0.label).tag($0)
                        }
                    }
                    LabeledContent("上次获取") {
                        if let quote = rates.quote {
                            Text(quote.fetched, format: .dateTime.month().day().hour().minute())
                                .monospacedDigit()
                        } else {
                            Text("尚未获取").foregroundStyle(.secondary)
                        }
                        if rates.updating { ProgressView().controlSize(.small) }
                        Button("立即更新") { rates.refresh() }.disabled(rates.updating)
                    }
                    if let message = rates.failureNotice {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                } footer: {
                    Text("仅在前台向 Coinbase 查询美元兑人民币参考汇率，不上传用量或会话信息。")
                }
            } else {
                Section {
                    LabeledContent("1 美元兑换") {
                        TextField("汇率", text: $draft).labelsHidden()
                            .multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                            .frame(width: 105).monospacedDigit().onSubmit(apply)
                        Text("元人民币")
                    }
                    HStack {
                        Button("恢复默认值") {
                            rates.save(.standard)
                            draft = rates.manual.number
                        }.disabled(rates.manual == .standard && parsed == .standard)
                        Spacer()
                        Button("应用", action: apply)
                            .buttonStyle(.borderedProminent)
                            .disabled(parsed == nil || parsed == rates.manual)
                    }
                } footer: {
                    if parsed == nil {
                        Text("请输入大于 0 且小于 10000 的汇率，最多 6 位小数。").foregroundStyle(.orange)
                    } else {
                        Text("自定义汇率保存在本机。更改后按回车或点击「应用」。")
                    }
                }
            }
            Section {
                Picker("花费显示币种", selection: $currency) {
                    ForEach(CostCurrency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } footer: {
                Text("自动模式下，混合币种按美元合计。点「参考花费」的「详情」可查看原币金额。")
            }
        }
        .formStyle(.grouped)
        .tint(ReadoutStyle.accent)
        .onAppear { draft = rates.manual.number }
    }
}
#endif
