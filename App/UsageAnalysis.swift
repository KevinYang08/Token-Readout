import Foundation
import CryptoKit

/// Only explicitly assigned sessions are persisted. Automatic project names are
/// ephemeral metadata from the worker, just like the local conversation title.
struct ProjectCatalog {
    static let key = "usageSessionProjects.v1"
    static let unassigned = "_"
    static let unassignedTitle = "未分配项目"
    let projects: [UsageProject]
    let names: [String:String]
    let rows: [Bin]
    let available: [String]

    static func decode(_ data: Data) -> [String:UsageProject] {
        let values = (try? JSONDecoder().decode([String:UsageProject].self, from:data)) ?? [:]
        return values.filter { !$0.key.isEmpty && $0.value.id.count == 24 &&
            $0.value.id.allSatisfy(\.isHexDigit) && !$0.value.name.isEmpty }
    }

    static func clean(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).joined(separator:" ").prefix(64))
    }

    static func custom(_ name: String) -> UsageProject? {
        let title = clean(name)
        guard !title.isEmpty, title != unassignedTitle, !title.contains("/") else { return nil }
        let source = "manual:" + title.precomposedStringWithCanonicalMapping
        let digest = SHA256.hash(data:Data(source.utf8)).prefix(12).map { String(format:"%02x",$0) }.joined()
        return UsageProject(id:digest,name:title)
    }

    static func assigning(_ project: UsageProject?, session: String, to data: Data) -> Data {
        var labels = decode(data)
        labels[session] = project
        return (try? JSONEncoder().encode(labels)) ?? data
    }

    init(_ input: [Bin], assignments: Data = Data(), filterPlatform: String = "") {
        let manual = Self.decode(assignments)
        var known = [String:UsageProject]()
        var used = Set<String>()
        rows = input.map { bin in
            var value = bin
            if let project = value.project { known[project.id] = project }
            value.assignedProject = bin.session.flatMap { manual[$0] }
            if let project = value.assignedProject { known[project.id] = project }
            if filterPlatform.isEmpty || value.source == filterPlatform {
                used.insert(value.effectiveProject?.id ?? Self.unassigned)
            }
            return value
        }
        let items = known.values.sorted {
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let counts = Dictionary(grouping:items,by:\.name)
        var titles = [String:String]()
        for item in items {
            let duplicate = (counts[item.name]?.count ?? 0) > 1
            titles[item.id] = item.name + (duplicate ? " · " + item.id.prefix(5).uppercased() : "")
        }
        titles[Self.unassigned] = Self.unassignedTitle
        projects = items
        names = titles
        available = items.map(\.id).filter(used.contains) + (used.contains(Self.unassigned) ? [Self.unassigned] : [])
    }

    func filtered(_ id: String) -> [Bin] {
        id.isEmpty ? rows : rows.filter { ($0.effectiveProject?.id ?? Self.unassigned) == id }
    }
}

func reportDay(_ day: Int) -> String {
    let c = calendar.dateComponents([.year,.month,.day],from:dateOf(day))
    return String(format:"%04d/%02d/%02d",c.year!,c.month!,c.day!)
}

/// All screen and export boundaries use the same half-open Beijing hours.
/// A bin without a date belongs to "全部" only, never to a guessed day.
struct UsageInterval: Equatable, Identifiable {
    let hours: Range<Int>
    var id: Range<Int> { hours }
    var firstDay: Int { hours.lowerBound / 24 }
    var lastDay: Int { max(hours.lowerBound,hours.upperBound - 1) / 24 }
    var isHour: Bool { hours.count == 1 }
    var label: String {
        if !isHour && hours.upperBound % 24 != 0 {
            let start = firstDay == lastDay ? "" : reportDay(firstDay) + " – "
            return start + reportDay(lastDay) + String(format:" 截至 %02d:00",hours.upperBound % 24)
        }
        if isHour { return reportDay(firstDay) + String(format:" %02d:00 – %02d:00",hours.lowerBound % 24,hours.lowerBound % 24 + 1) }
        if firstDay == lastDay { return reportDay(firstDay) }
        return reportDay(firstDay) + " – " + reportDay(lastDay)
    }
    var previous: Self {
        Self(hours:(hours.lowerBound-hours.count)..<hours.lowerBound)
    }
    var comparisonLabel: String {
        isHour ? "较上一小时" : hours.count == 24 ? "较前一天" : "较上期"
    }
    func rows(in list: [Bin]) -> [Bin] {
        list.filter { $0.undated != true && hours.contains($0.hour) }
    }
    static func step(from: Int, through: Int) -> Int {
        max(1, Int(ceil(Double(through-from+1) / 100)))
    }
    static func bucket(_ index: Int, from: Int, through: Int) -> Self? {
        guard index >= 0, through >= from else { return nil }
        if through == from {
            guard index < 24 else { return nil }
            let hour = from * 24 + index
            return Self(hours:hour..<(hour+1))
        }
        let stride = step(from:from,through:through)
        guard index <= (through-from) / stride else { return nil }
        let day = from + index * stride
        return Self(hours:day*24..<(min(day+stride,through+1)*24))
    }
    static func hour(at now: Date) -> Int { Int(floor(now.timeIntervalSince1970 / 3600)) + 8 }
}

struct LedgerFocus {
    let range: UsageInterval
    let prior: [Bin]
    let previousLabel: String
    let incomplete: Bool

    init(range: UsageInterval, history: [Bin], now: Date = Date(), priorOffset: Int? = nil) {
        self.range = range
        incomplete = range.hours.upperBound > UsageInterval.hour(at:now)
        let priorPeriod = priorOffset.map {
            UsageInterval(hours:(range.hours.lowerBound-$0)..<(range.hours.upperBound-$0))
        } ?? range.previous
        prior = incomplete ? [] : priorPeriod.rows(in:history)
        previousLabel = priorOffset == 168 ? "较上周同日" : range.comparisonLabel
    }

    func change(current: Int?, units: NumberUnits) -> String {
        guard let current else { return "本时段暂无记录" }
        guard !incomplete else { return "时段未结束" }
        guard !prior.isEmpty else { return "上期暂无记录" }
        return previousLabel + " " + Self.delta(current - prior.reduce(0) { $0 + $1.total },units:units)
    }

    static func delta(_ n: Int, units: NumberUnits) -> String {
        (n < 0 ? "−" : n > 0 ? "+" : "") + units.format(abs(n))
    }
}
