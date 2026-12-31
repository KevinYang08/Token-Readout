import SwiftUI

struct QuotaSnapshot: Codable, Sendable {
    let observedAt: Double
    let windows: [Window]

    struct Window: Codable, Sendable {
        let minutes: Int
        let remaining: Double
        let reset: TimeInterval

        var remainingText: String {
            if remaining > 0 && remaining < 0.1 { return "<0.1%" }
            return remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        }

        var title: String {
            switch minutes {
            case 10080: return "每周限额"
            case 1440: return "每日限额"
            case let n where n % 1440 == 0: return "\(n / 1440)天限额"
            case let n where n % 60 == 0: return "\(n / 60) 小时限额"
            default: return "\(minutes) 分钟限额"
            }
        }

        func countdown(at now: Date, compact: Bool = false) -> String? {
            let seconds = Int(ceil(reset - now.timeIntervalSince1970))
            guard seconds > 0 else { return nil }
            let days = seconds / 86400
            let clock = String(format: "%02d:%02d:%02d", seconds / 3600 % 24, seconds / 60 % 60, seconds % 60)
            let duration = days > 0 ? "\(days)天 " + clock : clock
            return compact ? duration : duration + " 后重置"
        }
    }
}

struct QuotaStatus: View {
    let snapshot: QuotaSnapshot
    let showPlatform: Bool
    var platform = "Codex"

    private func timestamp(_ seconds: TimeInterval) -> String {
        let format = Date.FormatStyle(date: .numeric, time: .standard,
                                      locale: Locale(identifier: "zh_CN"), timeZone: beijing)
        return Date(timeIntervalSince1970: seconds).formatted(format)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            HStack(spacing: 16) {
                ForEach(snapshot.windows.indices, id: \.self) { index in
                    let window = snapshot.windows[index]
                    let title = showPlatform ? platform + " " + window.title : window.title
                    let countdown = window.countdown(at: tick.date)
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().stroke(.secondary.opacity(0.16), lineWidth: 3)
                            if countdown != nil {
                                Circle().trim(from: 0, to: window.remaining / 100)
                                    .stroke(ReadoutStyle.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                        }.frame(width: 23, height: 23)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(countdown == nil ? title : "\(title) · 剩余 \(window.remainingText)")
                                .font(.callout.weight(.semibold))
                            Text(countdown ?? "已到重置时间，等待新记录")
                                .font(.caption).foregroundStyle(.secondary)
                        }.monospacedDigit()
                    }
                    .help("\(platform) · 北京时间\n重置时间  \(timestamp(window.reset))\n额度记录  \(timestamp(snapshot.observedAt / 1000))")
                }
            }
        }
    }
}
