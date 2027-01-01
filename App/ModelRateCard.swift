import SwiftUI

// A read-only price list. These rows never participate in accounting or override saved rates.
struct ModelRateCard {
    static let reviewed = "2027-01-01"
    static let deepSeekSchedule = "北京时间周一至周五 09:00–12:00、14:00–18:00 为高峰。\n中国法定节假日全天及其他时段均为闲时。"
    struct Tier {
        let label: String
        let input, output, read: Double
        let write: Double?
        init(_ label: String, _ input: Double, _ output: Double, _ read: Double, _ write: Double? = nil) {
            self.label = label
            self.input = input
            self.output = output
            self.read = read
            self.write = write
        }
    }

    let tiers: [Tier]
    let note: String
    let links: [(String, URL)]
    // A related API model is useful for comparison but is not a quote for the log ID.
    let comparison: String?

    private init(_ tiers: [Tier], _ note: String, _ url: String, comparison: String? = nil,
                 international: String? = nil) {
        self.tiers = tiers
        self.note = note
        self.comparison = comparison
        var links = [(international == nil ? "官网定价" : "中国站定价", URL(string: url)!)]
        if let international { links.append(("国际站定价", URL(string: international)!)) }
        self.links = links
    }

    static let catalog: [String: ModelRateCard] = {
        let openAI = "https://developers.openai.com/api/docs/pricing"
        let deepSeek = "https://api-docs.deepseek.com/zh-cn/quick_start/pricing/"
        let claude = "https://platform.claude.com/docs/en/about-claude/pricing"
        let grok = "https://docs.grok.com/developers/pricing"
        var entries = [String: ModelRateCard]()
        func gpt(_ id: String, _ input: Double, _ output: Double, _ read: Double, _ write: Double,
                 extended: Bool = true, modelPage: Bool = false) {
            var rows = [Tier("标准 · 短上下文", input,output,read,write),
                        Tier("标准 · 长上下文", input*2,output*1.5,read*2,write*2)]
            var note = "单次输入（含缓存）超过 272,000 Token 时，整次请求按长上下文计价。"
            if extended {
                note += "前两行按 30 分钟缓存写入计价。"
                rows += [Tier("短 · 写入 12 小时", input,output,read,write*2),
                         Tier("长 · 写入 12 小时", input*2,output*1.5,read*2,write*4)]
            }
            entries[id] = ModelRateCard(rows, note, modelPage ? "https://developers.openai.com/api/docs/models/" + id : openAI)
        }
        gpt("gpt-6.3-astra",8,40,0.4,10)
        gpt("gpt-6.2-astra",8,40,0.4,10,modelPage:true)
        gpt("gpt-6.2-sol",2,10,0.1,2.5)
        gpt("gpt-6.1-sol",2,10,0.1,2.5,extended:false,modelPage:true)
        gpt("gpt-6.1-terra",1,5,0.05,1.25)
        gpt("gpt-6-luna",0.1,0.5,0.01,0.125)
        gpt("gpt-5.6-luna",0.2,1.2,0.02,0.25,extended:false,modelPage:true)
        entries["codex-auto-review"] = ModelRateCard([], "自动审查记录没有可核实的独立 API 单价，不能据此判断订阅额度消耗。",openAI)
        entries["gpt-6-2-chat-thinking"] = ModelRateCard([], "未查到此标识对应的标准 API 单价。",openAI)
        let flash = ModelRateCard([Tier("高峰",2,8,0.04),Tier("闲时",1,4,0.02)],
                                  deepSeekSchedule + "官网列出的两个旧版 Flash 标识沿用 Flash 价格。",deepSeek)
        for id in ["deepseek-flash","deepseek-v4-flash","deepseek-v4-flash-vision-exp"] {
            entries[id] = flash
        }
        entries["deepseek-v4-pro"] = ModelRateCard([Tier("高峰",9,27,0.3),Tier("闲时",4.5,13.5,0.15)],deepSeekSchedule,deepSeek)
        entries["deepseek-pro"] = ModelRateCard([],"未确认此名称对应的具体版本，请按实际 API 型号查价。",deepSeek)
        func mini(_ cn: Tier, _ global: Tier) -> ModelRateCard {
            ModelRateCard([cn,global],"中国站和国际站分别定价。请按实际使用的平台和账户核对。",
                          "https://platform.minimax.cn/docs/pricing/overview",
                          international:"https://platform.minimax.io/docs/pricing/overview")
        }
        entries["MiniMax-M4"] = mini(Tier("中国站 · CNY",5,20,0.3),Tier("国际站 · USD",0.8,3.1,0.05))
        entries["MiniMax-M3.1-Flash"] = mini(Tier("中国站 · CNY",1,4,0.1),Tier("国际站 · USD",0.15,0.6,0.015))
        for id in ["grok-4.7","grok-4.6"] {
            let api = [Tier("API · 短上下文",2,6,0.5),Tier("API · 长上下文",4,12,1)]
            let threshold = "输入达到 200,000 Token 时整次请求按长上下文计价。"
            entries[id] = ModelRateCard(api,threshold,grok)
            let fast = id == "grok-4.7" ? [Tier("Build Fast · 短",4,12,1),Tier("Build Fast · 长",6,18,1.5)] : []
            entries[id+"-build"] = ModelRateCard(api+fast,"以下为 " + id + " 的对照价。仅凭日志标识无法确认 Build 计费模式，请以套餐和账单为准。" + threshold,grok,comparison:"同系列参考")
        }
        let cache = "缓存写入价随保留时间变化。表内默认展示 5 分钟写入价。"
        entries["claude-opus-5-5"] = ModelRateCard([Tier("写入 5 分钟",4,20,0.2,5),Tier("写入 1 小时",4,20,0.2,8)],cache,claude)
        entries["claude-sonnet-5"] = ModelRateCard([Tier("写入 5 分钟",2,10,0.2,2.5),Tier("写入 1 小时",2,10,0.2,4)],cache,claude)
        entries["claude-opus"] = ModelRateCard([],"缺少版本号，无法确定具体 Opus 单价。",claude)
        let qwen = [Tier("北京 · 隐式缓存",3,12,0.6),Tier("北京 · 显式缓存",3,12,0.3,3.75),
                    Tier("新加坡 · 隐式缓存",3.646,21.875,0.729),Tier("新加坡 · 显式缓存",3.646,21.875,0.365,4.557)]
        let aliyun = "https://help.aliyun.com/zh/model-studio/qwen3-8-27b/"
        entries["qwen3.8-27b"] = ModelRateCard(qwen,"阿里云百炼按地域及缓存方式定价。",aliyun)
        entries["qwen3.8:27b"] = ModelRateCard(qwen,"本地运行不适用云端 API 单价。仅对照阿里云百炼 qwen3.8-27b 的云端报价。",aliyun,comparison:"云端对照")
        return entries
    }()

    private static let index = Dictionary(uniqueKeysWithValues: catalog.map { ($0.key.lowercased(),$0.value) })
    @MainActor static func lookup(_ model: String) -> ModelRateCard? {
        let id = model.lowercased()
        if let direct = index[id] { return direct }
        let parts = id.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count == 2, let brand = ["openai":"OpenAI","anthropic":"Claude","xai":"Grok",
            "deepseek":"DeepSeek","minimax":"MiniMax","qwen":"Qwen"][String(parts[0])],
            ModelPalette.brand(for:String(parts[1])) == brand else { return nil }
        return index[String(parts[1])]
    }
}

private struct RateColumns: View {
    var tier: ModelRateCard.Tier?
    private func value(_ amount: Double?, _ heading: String) -> some View {
        Text(tier == nil ? heading : amount?.formatted(.number.precision(.fractionLength(0...3))) ?? "—")
            .lineLimit(1).frame(width:55,alignment:.trailing)
    }
    var body: some View {
        HStack(spacing:4) {
            value(tier?.input,"输入")
            value(tier?.output,"输出")
            value(tier?.read,"缓存读")
            value(tier?.write,"缓存写")
        }.monospacedDigit()
    }
}

struct ModelRateDetails: View {
    let model: String
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(model).font(.headline).textSelection(.enabled)
            if let card = ModelRateCard.lookup(model) {
                if card.comparison != nil { Text(card.note).foregroundStyle(.secondary) }
                if !card.tiers.isEmpty {
                    HStack {
                        Text(ModelRateSettings.currency(model) + " / 百万 Token")
                        Spacer()
                        RateColumns()
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(card.tiers,id:\.label) { tier in
                        HStack {
                            Text(tier.label)
                            Spacer()
                            RateColumns(tier:tier)
                        }
                    }
                }
                if card.comparison == nil { Text(card.note).foregroundStyle(.secondary) }
                if card.tiers.contains(where: { $0.write == nil }) {
                    Text("— 表示该表未列单独写入价，不代表免费。").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    ForEach(card.links,id:\.0) { title,url in
                        Link(destination:url) { Label(title,systemImage:"arrow.up.right.square") }
                    }
                    Spacer()
                    Text(ModelRateCard.reviewed + " 核对").foregroundStyle(.secondary)
                }.font(.caption)
            } else {
                Text("暂无可核实的官网单价，请向实际服务商确认。").foregroundStyle(.secondary)
            }
        }.font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true).padding(16).frame(width:422)
    }
}

private typealias RateState<Value> = SwiftUI.State<Value>

struct ModelRateSettings: View {
    let models: Set<String>
    @RateState private var showAll = false
    @RateState private var query = ""
    @RateState private var selected: String?

    static func currency(_ model:String) -> String {
        switch ModelPalette.brand(for:model) {
        case "DeepSeek","Qwen": "CNY"
        case "MiniMax": "CNY / USD"
        default: "USD"
        }
    }

    static func groups(models:Set<String>, showAll:Bool, query:String) -> [(brand:String,models:[String])] {
        let filter = query.trimmingCharacters(in:.whitespacesAndNewlines)
        var names = models
        if showAll || models.isEmpty {
            let known = Set(models.map { $0.lowercased() })
            names.formUnion(ModelRateCard.catalog.keys.filter { !known.contains($0.lowercased()) })
        }
        let aliases = ["Grok":"xAI", "Claude":"Anthropic", "OpenAI":"Codex", "Qwen":"通义千问 百炼"]
        let matches = names.filter { model in
            let brand = ModelPalette.brand(for:model)
            return filter.isEmpty || model.localizedCaseInsensitiveContains(filter)
                || brand.localizedCaseInsensitiveContains(filter)
                || aliases[brand]?.localizedCaseInsensitiveContains(filter) == true
        }
        let order = ["OpenAI","DeepSeek","MiniMax","Grok","Claude","Qwen"]
        return Dictionary(grouping: matches,by:ModelPalette.brand(for:)).map { brand,list in
            (brand:brand,models:list.sorted { $0.localizedStandardCompare($1) == .orderedDescending })
        }.sorted { a,b in
            (order.firstIndex(of:a.brand) ?? order.count,a.brand) < (order.firstIndex(of:b.brand) ?? order.count,b.brand)
        }
    }

    private func caption(_ brand:String) -> String {
        switch brand {
        case "OpenAI": "USD · 标准短上下文"
        case "DeepSeek": "CNY · 分时计价"
        case "MiniMax": "CNY · 中国站"
        case "Grok": "USD · 短上下文"
        case "Claude": "USD · 写入 5 分钟"
        case "Qwen": "CNY · 北京隐式缓存"
        default: ""
        }
    }

    private func row(_ model:String, brand:String) -> some View {
        let card = ModelRateCard.lookup(model)
        let timed = brand == "DeepSeek" && (card?.tiers.count ?? 0) > 1
        return Button { selected = model } label: {
            HStack(spacing:6) {
                Text(model).lineLimit(timed ? 2 : 1).truncationMode(.middle).help(model)
                Spacer(minLength:0)
                if timed, let card {
                    VStack(alignment:.trailing,spacing:5) {
                        ForEach(card.tiers,id:\.label) { tier in
                            HStack(spacing:4) {
                                Text(tier.label).font(.caption).foregroundStyle(.secondary)
                                RateColumns(tier:tier)
                            }
                        }
                    }.fixedSize()
                } else if let tier = card?.tiers.first, card?.comparison == nil {
                    RateColumns(tier:tier)
                } else {
                    Text(card?.comparison ?? "暂无公开单价").foregroundStyle(.secondary)
                }
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary).frame(width:10)
            }
            .padding(.vertical,7).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .popover(isPresented:Binding(get:{selected == model},set:{if !$0 { selected = nil }})) {
            ModelRateDetails(model:model)
        }
    }

    var body: some View {
        let items = Self.groups(models:models,showAll:showAll,query:query)
        VStack(spacing:0) {
            HStack(spacing:12) {
                Picker("显示范围",selection:Binding(get:{showAll || models.isEmpty},set:{showAll = $0})) {
                    Text("本机").tag(false)
                    Text("全部").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:114)
                    .disabled(models.isEmpty)
                TextField("搜索模型或品牌",text:$query).textFieldStyle(.roundedBorder)
            }.padding(.horizontal,18).padding(.vertical,12)
            HStack {
                Text("每百万 Token")
                Spacer()
                RateColumns()
            }.font(.caption).foregroundStyle(.secondary)
                .padding(.leading,21).padding(.trailing,37).padding(.bottom,8)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    ForEach(items,id:\.brand) { group in
                        VStack(alignment:.leading,spacing:0) {
                            HStack {
                                Text(group.brand).font(.headline)
                                Spacer()
                                Text(caption(group.brand)).font(.caption).foregroundStyle(.secondary)
                            }.padding(.bottom,5)
                            Divider()
                            ForEach(group.models,id:\.self) { model in row(model,brand:group.brand) }
                            if group.brand == "DeepSeek" {
                                Text(ModelRateCard.deepSeekSchedule)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal:false,vertical:true).padding(.top,3)
                            }
                        }
                    }
                    if items.isEmpty {
                        Text("没有匹配的模型").foregroundStyle(.secondary)
                            .frame(maxWidth:.infinity).padding(.vertical,40)
                    }
                }.font(.callout).padding(.horizontal,21).padding(.vertical,13)
            }
            Divider()
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text("点按型号查看分档价格和官网来源。")
                    Spacer()
                    Text(ModelRateCard.reviewed + " 核对")
                }
                Text("API 参考价不代表订阅账单，不会更改估算。— 表示未单列。")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,18).padding(.vertical,10)
        }

    }
}

