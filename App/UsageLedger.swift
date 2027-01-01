import SwiftUI
import UniformTypeIdentifiers

private typealias LedgerState<Value> = SwiftUI.State<Value>

enum UsageSection: Hashable { case trend }

/// Reveal the first rows on compact windows while keeping the chart in reach.
struct UsageDetailScroll<Content:View>: View {
    let selection: Int?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { content() }
                .onChange(of:selection) { was, now in
                    guard was == nil, now != nil else { return }
                    // The ledger changes its group and height after the same
                    // tap. Wait for that layout before resolving the anchor.
                    DispatchQueue.main.async {
                        scroll.scrollTo(UsageSection.trend,anchor:.top)
                    }
                }
        }
    }
}

struct UsageLedger: View {
    @Environment(\.exchangeRate) private var rate
    let rows: [Bin]
    let units: NumberUnits
    let currency: CostCurrency
    let period: String
    let isOverview: Bool
    @Binding var filterModel: String
    let catalog: ProjectCatalog
    @Binding var projectID: String
    let selection: LedgerFocus?
    let clearSelection: () -> Void
    var weeklyPrior: [Bin] = []
    @LedgerState private var showShare = false
    @LedgerState private var group = BillGroup.model
    @LedgerState private var originalGroup: BillGroup?
    @LedgerState private var focus: BillRow?
    @LedgerState private var limit = 10
    @LedgerState private var search = ""
    @LedgerState private var exportError = false
    @AppStorage("usageSessionLabels.v1") private var labelData = Data()
    @EnvironmentObject private var palette: ModelPalette

    private func export(_ data:[BillRow]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "用量-" + group.rawValue + "-" + period.replacingOccurrences(of:"/",with:"-") + ".csv"
        panel.message = "导出当前筛选的所有匹配项。人民币和美元分列，隐藏项目名、会话名、备注和对话正文。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try BillRow.csv(data,period:period).write(to:url,atomically:true,encoding:.utf8) }
        catch { exportError = true }
    }

    private func title(_ row:BillRow, labels:[String:String]) -> String {
        if row.group == .project { return catalog.names[row.key] ?? row.displayName }
        return row.conversationName ?? row.session.flatMap { labels[$0] } ?? row.displayName
    }

    private func showProject(_ key: String) {
        originalGroup = nil
        projectID = key
        group = .session
    }

    private func line(_ row:BillRow, name:String, total:Int, previous:[String:Int]) -> some View {
        let f = row.facts
        let ratio = Double(f.tokens) / Double(max(1,total))
        let tint = group == .model ? palette.color(for:.model(row.key)) : ReadoutStyle.accent
        return HStack(spacing:9) {
            HStack(spacing:6) {
                if group == .model {
                    RoundedRectangle(cornerRadius:2).fill(tint).frame(width:4,height:15)
                } else if group == .platform {
                    SourceMark(name:row.key,side:20).accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim: name).lineLimit(1).truncationMode(group == .session ? .tail : .middle)
                        .help(group == .session ? name + "\n" + row.title : name)
                    if group == .session {
                        HStack(spacing:5) {
                            if isOverview { Text(UsagePlatform.label(row.bins.first?.source ?? "")) }
                            if let date = row.last { Text(date,format:.dateTime.month().day().hour().minute()) }
                            Text(row.isReview ? "自动审核" : (row.models.first ?? ""))
                                .lineLimit(1).truncationMode(.middle)
                        }.font(.caption2).foregroundStyle(.secondary)
                    } else if group == .project {
                        Text("\(Set(row.bins.compactMap(\.session)).count) 个会话 · \(row.models.count) 个模型")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            Text(units.format(f.knownCalls)).frame(width:56,alignment:.trailing)
            Text(f.hitLabel).frame(width:60,alignment:.trailing)
            Text(units.format(f.tokens)).fontWeight(.semibold).frame(width:78,alignment:.trailing).help(digits(f.tokens))
            Text(f.totals.cost(currency, rate:rate)).frame(width:92,alignment:.trailing)
            if !previous.isEmpty {
                Text(previous[row.key].map { LedgerFocus.delta(f.tokens - $0,units:units) } ?? "上期无记录")
                    .foregroundStyle(.secondary).frame(width:84,alignment:.trailing)
            } else {
                HStack(spacing:4) {
                    Capsule().fill(tint.opacity(0.14)).frame(width:33,height:5).overlay(alignment:.leading) {
                        Capsule().fill(tint).frame(width:33*min(1,ratio))
                    }
                    Text(ratio>0 && ratio<0.001 ? "<0.1%" : String(format:"%.1f%%",ratio*100))
                        .frame(width:47,alignment:.trailing)
                }
            }
            Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary).frame(width:9)
        }.minimumScaleFactor(0.75).monospacedDigit().font(.callout)
            .frame(minHeight:27).contentShape(Rectangle())
    }

    var body: some View {
        let labels = (try? JSONDecoder().decode([String:String].self,from:labelData)) ?? [:]
        let data = group.grouped(rows)
        let prior = selection?.prior ?? weeklyPrior
        let previous = Dictionary(grouping:showShare ? [] : prior,by:group.key).mapValues { $0.reduce(0) { $0 + $1.total } }
        let matches = data.filter {
            search.isEmpty || title($0,labels:labels).localizedCaseInsensitiveContains(search)
                || ($0.session.flatMap { labels[$0] }?.localizedCaseInsensitiveContains(search) ?? false)
                || ($0.isReview && "自动审核".contains(search))
                || $0.title.localizedCaseInsensitiveContains(search)
                || ($0.project?.name.localizedCaseInsensitiveContains(search) == true && group == .session)
                || $0.models.contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let total = data.reduce(0) { $0 + $1.facts.tokens }
        VStack(alignment:.leading,spacing:9) {
            if let selection {
                HStack(spacing:9) {
                    Image(systemName:"scope").foregroundStyle(ReadoutStyle.accent)
                    Text(selection.range.label).fontWeight(.medium)
                    if !rows.isEmpty {
                        Text(units.format(total) + " Token").fontWeight(.semibold).help(digits(total))
                    }
                    Text(selection.change(current:rows.isEmpty ? nil : total,units:units)).foregroundStyle(.secondary)
                    Spacer(minLength:0)
                    Button("完整明细",action:clearSelection).buttonStyle(.link)
                }.font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Divider()
            }
            HStack(spacing:9) {
                Text("用量明细").font(.headline)
                Picker("分组",selection:$group) {
                    ForEach(BillGroup.options(isOverview: isOverview),id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:isOverview ? 195 : 150)
                Spacer(minLength:2)
                if group == .session || data.count > 10 || !search.isEmpty {
                    TextField(group == .session ? "查找会话或项目" : "查找",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:128)
                }
                if !matches.isEmpty {
                    Button { export(matches) } label: { Label("导出",systemImage:"square.and.arrow.up") }
                        .controlSize(.small).help("导出筛选结果为 CSV")
                }
            }
            HStack(spacing:9) {
                Text((group == .session ? "对话名" : group.rawValue) + " · " + String(matches.count)).frame(maxWidth:.infinity,alignment:.leading)
                Text("调用").frame(width:56,alignment:.trailing)
                Text("命中率").frame(width:60,alignment:.trailing)
                Text("Token").frame(width:78,alignment:.trailing)
                Text("参考花费").frame(width:92,alignment:.trailing)
                if !prior.isEmpty {
                    Button { showShare.toggle() } label: {
                        HStack(spacing:3) {
                            Text(showShare ? "占比" : selection?.previousLabel ?? "较上期")
                            Image(systemName:"arrow.left.arrow.right").font(.caption2)
                        }.lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .buttonStyle(.plain).foregroundStyle(ReadoutStyle.accent)
                    .frame(width:84,alignment:.trailing)
                    .help(showShare ? "查看 Token 变化" : "切换为本期用量占比")
                } else {
                    Text("占比").frame(width:84,alignment:.trailing)
                }
                Spacer().frame(width:9)
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(matches.prefix(limit)) { row in
                Button { focus = row } label: {
                    line(row,name:title(row,labels:labels),total:total,previous:previous)
                }.buttonStyle(.plain)
                    .contextMenu {
                        if row.group == .model {
                            Button("只看此模型") { filterModel = row.key }
                        }
                        if row.group == .project {
                            Button("查看项目会话") { showProject(row.key) }
                        }
                        Button("查看详情") { focus = row }
                    }
            }
            if matches.count > limit {
                Button("再显示 " + String(min(25,matches.count-limit)) + " 项") { limit += 25 }.buttonStyle(.borderless)
            }
            if matches.isEmpty { Text(rows.isEmpty ? "此时段暂无记录" : "没有匹配的明细").foregroundStyle(.secondary) }
            if group == .project {
                Text("按工作目录归类。点击项目查看会话，可在会话详情里调整所属项目。")
                    .foregroundStyle(.secondary).font(.caption)
            }
            if group == .session || rows.contains(where: { $0.priced < $0.count }) {
                Text(group == .session ? "点击会话查看分项和上下文。无法归属的汇总单列为未分配。" :
                       "* 仅含可计价的记录。点击明细查看详情。")
                    .foregroundStyle(.secondary).font(.caption)
            }
        }.padding(13).usagePanel()
        .onChange(of:group) { _,_ in limit = 10; search = "" }
        .onChange(of:search) { _,_ in limit = 10 }
        .onChange(of:period) { _,_ in limit = 10 }
        .onChange(of:selection?.range.id,initial:true) { _, key in
            showShare = false
            if key != nil {
                if originalGroup == nil { originalGroup = group }
                group = .session
            } else if let previous = originalGroup {
                group = previous
                originalGroup = nil
            }
            search = ""
            limit = 10
        }
        .sheet(item:$focus) { item in
            UsageInspector(row:item,currency:currency,labelData:$labelData,catalog:catalog) {
                if item.group == .project { showProject(item.key) }
                else { filterModel = item.key }
                focus = nil
            }
        }
        .alert("未能写入报表，请检查所选目录。",isPresented:$exportError) { Button("好") {} }
    }
}

struct UsageInspector: View {
    @Environment(\.exchangeRate) private var rate
    let row: BillRow
    let currency: CostCurrency
    @Binding var labelData: Data
    var catalog: ProjectCatalog = ProjectCatalog([])
    let select: () -> Void
    @Environment(\.dismiss) private var dismiss
    @LedgerState private var alias = ""
    @LedgerState private var limit = 20
    @AppStorage(ProjectCatalog.key) private var assignments = Data()
    @LedgerState private var project: UsageProject?
    @LedgerState private var custom = false
    @LedgerState private var projectName = ""

    private func save() {
        if let session = row.session {
            let choice = custom ? ProjectCatalog.custom(projectName) : project
            if custom && choice == nil { return }
            if choice != row.bins.first?.assignedProject {
                assignments = ProjectCatalog.assigning(choice,session:session,to:assignments)
            }
            var labels = (try? JSONDecoder().decode([String:String].self,from:labelData)) ?? [:]
            let value = String(alias.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
            labels[session] = value.isEmpty ? nil : value
            if let data = try? JSONEncoder().encode(labels) { labelData = data }
        }
        dismiss()
    }

    private func pair(_ label:String,value:String) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).fontWeight(.medium)
        }
    }

    private func contextLine(_ sample: ContextReading) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(sample.time,format:.dateTime.month().day().hour().minute().second())
                Text(sample.model).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(digits(sample.input) + " / " + digits(sample.limit))
                Text(String(format:"%.1f%%",sample.fill*100)).fontWeight(.medium)
            }
            GeometryReader { proxy in
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.secondary.opacity(0.12))
                    Capsule().fill(ReadoutStyle.accent).frame(width:proxy.size.width*sample.fill)
                    if let read = sample.cached {
                        Capsule().fill(Color.teal).frame(width:proxy.size.width*Double(read)/Double(sample.limit))
                    }
                }
            }.frame(height:6)
            HStack {
                Text("缓存读取 " + digits(sample.cached)).foregroundStyle(.teal)
                Spacer()
                Text("输出 " + digits(sample.output)).foregroundStyle(.secondary)
            }
        }.monospacedDigit().font(.callout)
    }

    var body: some View {
        let f = row.facts, t = f.totals
        let samples = row.contexts
        VStack(alignment:.leading,spacing:14) {
            HStack {
                if row.group == .platform {
                    SourceMark(name:row.key,side:24).accessibilityHidden(true)
                }
                Text(verbatim: row.displayName).font(.title2.bold()).lineLimit(2)
                    .help(row.displayName + "\n" + row.title)
                Spacer()
                if row.group == .model { Button("筛选此模型",action:select) }
                if row.group == .project { Button("查看项目会话",action:select) }
                if row.session != nil { Button("取消") { dismiss() }.keyboardShortcut(.cancelAction) }
                Button("完成",action:save).keyboardShortcut(.defaultAction)
                    .disabled(custom && ProjectCatalog.custom(projectName) == nil)
            }
            if let session = row.session {
                TextField("会话备注（仅保存在本机）",text:$alias)
                    .textFieldStyle(.roundedBorder)
                    .onAppear {
                        alias = (try? JSONDecoder().decode([String:String].self,from:labelData))?[session] ?? ""
                        project = row.bins.first?.assignedProject
                    }
                SessionProjectEditor(automatic:row.bins.first?.project,catalog:catalog,assigned:$project,
                                     custom:$custom,name:$projectName)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if row.isReview { pair("会话类型",value:"自动审核") }
                    pair("总 Token",value:digits(t.total)).font(.headline)
                    if t.unallocated > 0 { pair("其中未分配日期",value:digits(t.unallocated)) }
                    if row.group == .project {
                        pair("会话数",value:digits(Set(row.bins.compactMap(\.session)).count))
                        pair("平台",value:Set(row.bins.map { UsagePlatform.label($0.source) }).sorted().joined(separator:"、"))
                    }
                    if row.session != nil, let start = row.first, let last = row.last {
                        HStack {
                            Text("本次筛选内").foregroundStyle(.secondary)
                            Spacer()
                            Text(start,format:.dateTime.month().day().hour().minute())
                            Text("–")
                            Text(last,format:.dateTime.month().day().hour().minute())
                        }
                    }
                    pair("输入 · 含缓存",value:digits(t.input))
                    pair("输出 · 含推理",value:digits(t.output))
                    pair("缓存读取 / 写入",value:digits(f.read) + " / " + digits(f.written))
                    pair("命中率（可核对输入 " + digits(f.eligible) + "）",value:f.hitLabel)
                    pair("推理",value:digits(f.reasoning))
                    pair("上下文压缩",value:digits(t.compactionTokens))
                    pair("已知调用 / 已计价",value:digits(f.knownCalls) + " / " + digits(t.priced))
                    pair("参考花费",value:t.cost(currency, rate:rate))
                    if row.bins.contains(where: { $0.customPrice == true }) {
                        Text("已应用自定义单价").foregroundStyle(.secondary).font(.caption)
                    }
                    if f.incomplete {
                        Text("缺失的分项不计入小计，不按零处理。").font(.caption).foregroundStyle(.secondary)
                    }
                    if row.group != .model {
                        Divider()
                        Text("模型").font(.headline)
                        ForEach(BillGroup.model.grouped(row.bins)) { group in
                            HStack {
                                Text(group.title).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(digits(group.facts.tokens))
                                Text(group.facts.totals.cost(currency, rate:rate)).frame(minWidth:90,alignment:.trailing)
                            }
                        }
                    }
                    Divider()
                    Text("请求上下文").font(.headline)
                    if let peak = samples.map(\.fill).max() {
                        Text("输入占窗口上限的峰值 " + String(format:"%.1f%%",peak*100) + " · 绿色为命中缓存的输入。仅含明确报告窗口的请求。")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(samples.prefix(limit)) { sample in contextLine(sample) }
                        if samples.count > limit { Button("继续查看") { limit += 50 } }
                    } else {
                        Text("这些记录没有可核对的上下文上限。").foregroundStyle(.secondary)
                    }
                }.monospacedDigit().padding(.trailing,8).textSelection(.enabled)
            }
        }.padding(22).frame(width:524,height:548)
    }
}

struct UsagePriceEditor: View {
    let models: [String]
    let active: String
    @Binding var stored: Data
    @Environment(\.dismiss) private var dismiss
    @LedgerState private var model = ""
    @LedgerState private var currency = "USD"
    @LedgerState private var input = ""
    @LedgerState private var output = ""
    @LedgerState private var read = ""
    @LedgerState private var write = ""
    @LedgerState private var showingOfficial = false

    private var prices: [String:UsagePrice] { UsagePrice.decode(stored) }

    private func choose(_ name:String) {
        model = name
        let saved = prices[name]
        currency = saved?.currency ?? (CostCurrency.defaultsToYuan(name) ? "CNY" : "USD")
        input = saved.map { String($0.input) } ?? ""
        output = saved.map { String($0.output) } ?? ""
        read = saved.map { String($0.read) } ?? ""
        write = saved.map { String($0.write) } ?? ""
    }

    private var price: UsagePrice? {
        guard !model.isEmpty, let i = Double(input), let o = Double(output),
              let r = read.isEmpty ? i : Double(read), let w = write.isEmpty ? i : Double(write) else { return nil }
        let candidate = UsagePrice(currency:currency,input:i,output:o,read:r,write:w)
        return candidate.valid ? candidate : nil
    }

    private func store(_ value:UsagePrice?) {
        var next = prices
        next[model] = value
        if let data = try? JSONEncoder().encode(next) { stored = data }
        dismiss()
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("自定义模型单价").font(.title2.bold())
                Spacer()
                if ModelRateCard.lookup(model) != nil {
                    Button("查看官网参考价") { showingOfficial = true }
                        .buttonStyle(.link)
                        .popover(isPresented:$showingOfficial) { ModelRateDetails(model:model) }
                }
            }
            if models.isEmpty {
                Text("识别到带模型名的用量明细后，即可设置单价。").foregroundStyle(.secondary)
            } else {
                Text("每百万 Token 的参考价，适用于该模型的全部日期和平台。").foregroundStyle(.secondary)
                Picker("模型",selection:Binding(get:{ model },set:choose)) {
                    ForEach(models,id:\.self) { key in
                        Text(key + (prices[key] == nil ? "" : " · 自定义")).tag(key)
                    }
                }
                Picker("币种",selection:$currency) {
                    Text("人民币").tag("CNY")
                    Text("美元").tag("USD")
                }.pickerStyle(.segmented)
                Grid(alignment:.trailing,horizontalSpacing:12,verticalSpacing:10) {
                    GridRow { Text("普通输入"); TextField("必填",text:$input) }
                    GridRow { Text("输出（含推理）"); TextField("必填",text:$output) }
                    GridRow { Text("缓存读取"); TextField("留空沿用输入价",text:$read) }
                    GridRow { Text("缓存写入"); TextField("留空沿用输入价",text:$write) }
                }.textFieldStyle(.roundedBorder)
                Text("仅保存在本机。单价可为 0。若分项不足以计算自定义费用，将显示为未计价。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if prices[model] != nil { Button("恢复默认价格") { store(nil) } }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { if let price { store(price) } }
                    .disabled(price == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:420)
        .onAppear { choose(models.contains(active) ? active : models.first ?? "") }
    }
}
