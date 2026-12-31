import SwiftUI

/// One palette for every window. Manual overrides and the order of new model IDs stay local.
@MainActor
final class ModelPalette: ObservableObject {
    enum Target: Hashable {
        case brand(String), model(String)

        var key: String {
            switch self {
            case .brand(let name): "brand/" + name
            case .model(let name): "model/" + name
            }
        }
    }

    // Fixed swatches keep the chart, legend and settings in sync across filters.
    private static let families: [(name: String, prefixes: [String], rgb: Int)] = [
        ("OpenAI", ["gpt", "chatgpt", "codex", "openai", "o1", "o3", "o4"], 0x2D67C2),
        ("DeepSeek", ["deepseek"], 0x4050E6),
        ("MiniMax", ["minimax"], 0xD97DAA),
        ("Grok", ["grok", "xai"], 0x395463),
        ("Qwen", ["qwen", "qwq", "tongyi"], 0xA1A3FF),
        ("Claude", ["claude", "anthropic"], 0xE58C49),
        ("Gemini", ["gemini", "gemma", "google"], 0x467DB0),
        ("Kimi", ["kimi", "moonshot"], 0x2899B5),
        ("GLM", ["glm", "chatglm", "zhipu"], 0x647695)
    ]

    private static let variants: [String: [String: Int]] = [
        "OpenAI": ["gpt-5.6-luna": 0x2D67C2, "gpt-6-luna": 0xE58C49,
                   "gpt-6.3-astra": 0x79C67B, "gpt-6-2-chat-thinking": 0xD97DAA,
                   "gpt-6.2-sol": 0x9678DF, "gpt-6.1-terra": 0x62B6AA,
                   "gpt-6.2-astra": 0x6499DF, "gpt-6.1-sol": 0x389CA2,
                   "codex-auto-review": 0xC76052],
        "DeepSeek": ["deepseek-v4-pro": 0x049EB6, "deepseek-pro": 0x049EB6, "deepseek-flash": 0x4A84CF,
                     "deepseek-v4-flash": 0x4A84CF],
        "MiniMax": ["minimax-m4": 0xD97DAA, "minimax-m3.1-flash": 0x227DAB],
        "Grok": ["grok-4.7-build": 0x395463, "grok-4.6-build": 0x8E3E4C],
        "Qwen": ["qwen3.8:27b": 0xA1A3FF],
        "Claude": ["claude-opus": 0xE58C49, "claude-opus-5-5": 0xE58C49, "claude-sonnet-5": 0x558BC7]
    ]

    static func brand(for model: String) -> String {
        let parts = model.lowercased().split(separator: "/")
        for part in parts.reversed() {
            for family in families where family.prefixes.contains(where: { prefix in
                guard part.hasPrefix(prefix) else { return false }
                guard let next = part.dropFirst(prefix.count).first else { return true }
                return next.isNumber || "-_.:".contains(next)
            }) {
                return family.name
            }
        }
        let stem = parts.last?.prefix(while: { $0.isLetter }) ?? ""
        return stem.isEmpty ? "其他" : stem.capitalized
    }

    // Unlike Swift's hashValue this is reproducible across app launches.
    private static func colorIndex(_ name: String) -> Int {
        name.lowercased().utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
    }

    private static func brandRGB(_ brand: String) -> Int {
        if let family = families.first(where: { $0.name == brand }) { return family.rgb }
        let fallback = [0x42886D, 0x237F97, 0x526DC2, 0x945ABE, 0xBD5378, 0xC76052]
        return fallback[colorIndex(brand) % fallback.count]
    }

    private static let key = "modelPaletteRGB.v1"
    private static let orderKey = "modelPaletteOrder.v1"
    private var order: [String]
    private let defaults: UserDefaults
    private var names: Set<String> = []
    private var platforms: [String: Set<String>] = [:]
    @Published private(set) var overrides: [String: Int]
    @Published private(set) var colors: [String: Color] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        order = defaults.stringArray(forKey: Self.orderKey) ?? []
        overrides = (defaults.dictionary(forKey: Self.key) ?? [:]).compactMapValues {
            guard let rgb = $0 as? Int, (0...0xffffff).contains(rgb) else { return nil }
            return rgb
        }
        // A saved color for the retired aggregate should not create a model.
        for key in overrides.keys where key.hasPrefix("model/") && key != "model/ChatGPT" {
            names.insert(String(key.dropFirst(6)))
        }
        rebuild()
    }

    // Group by log source, since a single client can expose several brands.
    func register(_ models: [String], platform: String) {
        var changed = false
        for model in Set(models) {
            names.insert(model)
            if platforms[model, default: []].insert(platform).inserted { changed = true }
        }
        guard changed else { return }
        // Append new IDs as one sorted batch. A later model must not take an
        // earlier model’s color just because its name sorts first.
        let newIDs = names.subtracting(order).filter { Self.preset(for: $0) == nil }
        if !newIDs.isEmpty {
            order.append(contentsOf: newIDs.sorted())
            defaults.set(order, forKey: Self.orderKey)
        }
        rebuild()
    }

    var groups: [(brand: String, models: [String])] {
        var grouped = Dictionary(grouping: names, by: Self.brand(for:))
        for key in overrides.keys where key.hasPrefix("brand/") {
            let brand = String(key.dropFirst(6))
            if grouped[brand] == nil { grouped[brand] = [] }
        }
        return grouped.keys.sorted().map { ($0, grouped[$0]!.sorted(by: >)) }
    }

    func color(for target: Target) -> Color {
        if let rgb = overrides[target.key] { return Self.rgbColor(rgb) }
        switch target {
        case .model(let model): return colors[model] ?? Self.rgbColor(preference(for: model).rgb)
        case .brand(let brand): return Self.rgbColor(Self.brandRGB(brand))
        }
    }

    func isCustom(_ target: Target) -> Bool { overrides[target.key] != nil }

    func set(_ color: Color, for target: Target) {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
        let rgb = Self.packed(c)
        guard overrides[target.key] != rgb else { return }
        overrides[target.key] = rgb
        save()
    }

    func reset(_ target: Target? = nil) {
        if let target { overrides.removeValue(forKey: target.key) }
        else { overrides.removeAll() }
        save()
    }

    private func save() {
        if overrides.isEmpty { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(overrides, forKey: Self.key) }
        rebuild()
    }

    private static func rgbColor(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private static func packed(_ c: NSColor) -> Int {
        func byte(_ x: CGFloat) -> Int { Int((min(1, max(0, x)) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }

    private static func preset(for model: String) -> Int? {
        let id = model.lowercased().components(separatedBy: "/").last ?? model
        return variants[brand(for: model)]?[id]
    }

    private enum Priority: Int { case manual, brand, codex, deepSeek, preset, automatic }

    private func preference(for model: String) -> (rgb: Int, priority: Priority) {
        if let rgb = overrides[Target.model(model).key] { return (rgb, .manual) }
        let brand = Self.brand(for: model)
        let preset = Self.preset(for: model)
        let base = Self.brandRGB(brand)
        let primary = brand == "DeepSeek" ? 0x4A84CF : (brand == "OpenAI" ? 0x79C67B : base)
        if let custom = overrides[Target.brand(brand).key], preset == primary {
            return (custom, .brand)
        }
        if let preset {
            // Keep the existing Codex swatches. Future models use the free hues.
            let codex = brand == "OpenAI" && platforms[model]?.contains("Codex") == true
            if codex { return (preset, .codex) }
            return (preset, brand == "DeepSeek" ? .deepSeek : .preset)
        }
        let anchor = overrides[Target.brand(brand).key] ?? base
        return (anchor, .automatic)
    }

    // Use circular hue distance so red and magenta near the wrap point stay apart.
    private static func hue(_ rgb: Int) -> Double? {
        guard let c = NSColor(rgbColor(rgb)).usingColorSpace(.sRGB),
              c.saturationComponent > 0.08, c.brightnessComponent > 0.08 else { return nil }
        return Double(c.hueComponent) * 360
    }

    private typealias Swatch = (rgb: Int, hue: Double)
    private static func candidates(dark: Bool) -> [Swatch] {
        (0..<360).compactMap { degree in
            guard !(29...93).contains(degree) else { return nil }
            let color = NSColor(hue: Double(degree) / 360, saturation: dark ? 0.56 : 0.64,
                                brightness: dark ? 0.52 : 0.81, alpha: 1)
            guard let c = color.usingColorSpace(.sRGB) else { return nil }
            let rgb = packed(c)
            return hue(rgb).map { (rgb, $0) }
        }
    }
    private static let alternatives = candidates(dark: false)
    private static let darkAlternatives = candidates(dark: true)
    private static let blues = alternatives.filter { (188...246).contains($0.hue) }

    private static func distinct(_ rgb: Int, brand: String, avoiding used: [Double], automatic: Bool) -> Int {
        guard !used.isEmpty else { return rgb }
        func gap(_ h: Double) -> Double {
            used.reduce(180) { nearest, other in
                let distance = abs(h - other)
                return min(nearest, distance, 360 - distance)
            }
        }
        let initial = (rgb: rgb, score: hue(rgb).map(gap) ?? 0)
        // The reviewed cyan, blue and periwinkle swatches share a narrower arc.
        let minimum: Double = (brand == "DeepSeek" || brand == "Qwen") ? 22 : 36
        if !automatic && initial.score >= minimum { return rgb }
        func best(in candidates: [Swatch]) -> (rgb: Int, score: Double) {
            candidates.reduce((rgb: rgb, score: -1.0)) { current, candidate in
                let score = gap(candidate.hue)
                return score > current.score ? (candidate.rgb, score) : current
            }
        }
        // Prefer cyan-blue through indigo, but don't crowd a third or fourth
        // series into a hue already occupied by another model or a manual pin.
        if brand == "DeepSeek" {
            let blue = best(in: blues)
            if blue.score >= 22 { return blue.rgb }
        }
        let alternate = best(in: brand == "Grok" ? darkAlternatives : alternatives)
        return alternate.score > initial.score ? alternate.rgb : rgb
    }

    private func rebuild() {
        // Resolve manual and known swatches first, independent of usage and load order.
        let ranks = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let ordered = names.map { ($0, preference(for: $0)) }.sorted { a, b in
            if a.1.priority != b.1.priority { return a.1.priority.rawValue < b.1.priority.rawValue }
            // Resolve cyan before indigo regardless of the model ID. A nearby
            // custom swatch can then shift indigo without displacing cyan.
            if a.1.priority == .deepSeek && a.1.rgb != b.1.rgb {
                return a.1.rgb == 0x049EB6
            }
            let left = ranks[a.0] ?? -1, right = ranks[b.0] ?? -1
            return left == right ? a.0 < b.0 : left < right
        }
        var used: [String: [Double]] = [:]
        var result: [String: Color] = [:]
        var assignedBrands: Set<String> = []
        for (model, choice) in ordered {
            let sources = platforms[model] ?? []
            let neighbors = sources.flatMap { used[$0] ?? [] }
            let brand = Self.brand(for: model)
            let rgb: Int
            switch choice.priority {
            case .manual, .codex: rgb = choice.rgb
            case .automatic where assignedBrands.contains(brand):
                rgb = Self.distinct(Self.brandRGB(brand), brand: brand, avoiding: neighbors, automatic: true)
            case .brand, .deepSeek, .preset, .automatic:
                rgb = Self.distinct(choice.rgb, brand: brand, avoiding: neighbors, automatic: choice.priority == .automatic)
            }
            assignedBrands.insert(brand)
            result[model] = Self.rgbColor(rgb)
            if let hue = Self.hue(rgb) {
                for source in sources { used[source, default: []].append(hue) }
            }
        }
        colors = result
    }

    func lineColor(for models: [String]) -> Color {
        guard let first = models.first else { return ReadoutStyle.accent }
        if models.count == 1 { return color(for: .model(first)) }
        let brand = Self.brand(for: first)
        guard models.allSatisfy({ Self.brand(for: $0) == brand }) else { return ReadoutStyle.accent }
        return color(for: .brand(brand))
    }
}
