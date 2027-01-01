import SwiftUI

private typealias BoardState<Value> = SwiftUI.State<Value>

extension View {
  func usagePanel() -> some View {
    self.background(Color(nsColor: .controlBackgroundColor).opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.115), lineWidth: 1)
      }
  }
}

private enum TileLayout {
  static let valueHeight: CGFloat = 30
  static let rowSpacing: CGFloat = 5
  static let captionHeight: CGFloat = 13
  static let quotaWidth: CGFloat = 64
  static let ringDiameter: CGFloat = 34
  static let ringStroke: CGFloat = 3.5
  static let ringInset: CGFloat = 3
}

private struct TileQuota: View {
  let platform: UsagePlatform
  let now: Date
  @Environment(\.scenePhase) private var phase

  private func ring(_ limit: QuotaSnapshot.Window?, at date: Date) -> some View {
    let percent = limit?.caption(date) ?? "—"
    let caption = limit?.countdown(at: date, compact: true) ?? platform.quotaFallback
    let description = limit.map {
      $0.title + " · 剩余 " + percent + "，" + ($0.countdown(at: date) ?? "")
    } ?? platform.quotaExplanation
    let stroke = TileLayout.ringStroke
    return VStack(spacing: TileLayout.rowSpacing) {
      ZStack {
        Circle().strokeBorder(.secondary.opacity(0.16), lineWidth: stroke)
        if let limit {
          Circle().inset(by: stroke / 2).trim(from: 0, to: min(1, max(0, limit.remaining / 100)))
            .stroke(ReadoutStyle.accent, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        Text(percent).font(.system(size: 10, weight: .semibold, design: .rounded))
          .foregroundStyle(limit == nil ? Color.secondary : .primary)
          .lineLimit(1).minimumScaleFactor(0.60)
          .padding(.horizontal, stroke + TileLayout.ringInset)
          // Center the visible rounded glyphs, including the lower dash placeholder.
          .offset(x: 0.5, y: limit == nil ? -0.5 : 0)
      }
      .frame(width: TileLayout.ringDiameter, height: TileLayout.ringDiameter)
      // Keep the ring centered on the total and both captions on the same baseline.
      .frame(height: TileLayout.valueHeight)
      Text(caption)
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.84)
        .frame(width: TileLayout.quotaWidth, height: TileLayout.captionHeight)
    }
    .monospacedDigit()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(description)
  }

  var body: some View {
    // Missing and expired quotas use the same footprint without starting a timer.
    if let snapshot = platform.quota, let limit = snapshot.nextReset(at: now) {
      if phase == .active {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
          ring(snapshot.nextReset(at: tick.date), at: tick.date)
        }
      } else {
        ring(limit, at: now)
      }
    } else {
      ring(nil, at: now)
    }
  }
}

private struct PlatformInfo: View {
  static let width: CGFloat = 276
  let platform: UsagePlatform
  let facts: UsageFacts

  private func metric(_ label: String, _ value: String) -> some View {
    HStack {
      Text(label)
      Spacer()
      Text(value).lineLimit(1).minimumScaleFactor(0.8)
    }.accessibilityElement(children: .combine)
  }

  private func quotaRows(at now: Date) -> some View {
    VStack(spacing: 5) {
      ForEach(platform.limits.indices, id: \.self) { i in
        let limit = platform.limits[i]
        Divider()
        metric(limit.shortTitle + "剩余", limit.caption(now))
        if let remaining = limit.countdown(at: now, compact: true) {
          ProgressView(value: limit.remaining, total: 100).controlSize(.small).tint(ReadoutStyle.accent)
          let reset = Date(timeIntervalSince1970: limit.reset)
          HStack {
            Text("重置")
            Text(reset, format: .dateTime.month().day().hour().minute())
            Spacer()
            Text(remaining).lineLimit(1).minimumScaleFactor(0.85)
          }.font(.callout).foregroundStyle(limit.reminder(now) ? Color.orange : .secondary)
        } else {
          Text("已到重置时间，等待新记录").foregroundStyle(.secondary)
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 7) {
        SourceMark(name: platform.id, side: 22)
        Text(platformName(platform.id)).font(.headline)
      }
      if let reason = platform.unavailable {
        Text(reason).foregroundStyle(.secondary)
      } else {
        metric("总 Token", digits(facts.tokens)).fontWeight(.semibold)
        if facts.tokens > 0 {
          metric(facts.totals.partialInput ? "已知输入" : "输入", digits(facts.totals.input))
          metric(facts.totals.partialOutput ? "已知输出" : "输出", digits(facts.totals.output))
        }
        metric(facts.callsPartial ? "已知调用" : "调用次数", digits(facts.knownCalls))
        metric("缓存命中率", facts.hitLabel)
      }
      #if !PERSONAL
      if platform.showsQuota && platform.limits.isEmpty {
        Divider()
        Text(platform.quotaExplanation).font(.callout).foregroundStyle(.secondary)
      }
      #endif
      if !platform.limits.isEmpty {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
          quotaRows(at: tick.date)
        }
      }
      if platform.showsQuota, let quota = platform.quota {
        HStack {
          Text("本机额度记录")
          Text(
            Date(timeIntervalSince1970: quota.observedAt / 1000),
            format: .dateTime.month().day().hour().minute())
        }.font(.caption).foregroundStyle(.secondary)
      }
    }.monospacedDigit().padding(13).frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
  }
}

private struct PlatformTile: View {
  let platform: UsagePlatform
  let facts: UsageFacts
  let units: NumberUnits
  @BoardState private var showing = false

  @ViewBuilder private var subtitle: some View {
    if let reason = platform.unavailable {
      Text(reason)
    } else if facts.tokens == 0 && facts.calls == 0 {
      ViewThatFits(in: .horizontal) {
        Text("此范围暂无用量").fixedSize()
        Text("暂无用量")
      }
    } else if let calls = facts.knownCalls {
      Text(units.format(calls) + (facts.callsPartial ? " 次已知调用" : " 次调用"))
    } else {
      Text("未记录调用次数")
    }
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { tick in
      let alert = platform.limits.contains { $0.reminder(tick.date) }
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
          SourceMark(name: platform.id, side: 24)
          Text(platformName(platform.id))
            .font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.87)
            .multilineTextAlignment(.leading)
          Spacer(minLength: 0)
        }
        .frame(height: 30).padding(.trailing, 17)
        HStack(alignment: .bottom, spacing: 5) {
          VStack(alignment: .leading, spacing: TileLayout.rowSpacing) {
            Text(platform.unavailable == nil ? units.format(facts.tokens) : "—")
              .font(.system(size: 20, weight: .semibold, design: .rounded))
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
              .frame(height: TileLayout.valueHeight)
            subtitle.font(.caption).lineLimit(1).minimumScaleFactor(0.76)
              .foregroundStyle(alert ? Color.orange : .secondary)
              .frame(height: TileLayout.captionHeight)
          }.frame(maxWidth: .infinity, alignment: .leading)
          #if !PERSONAL
          if platform.showsQuota {
            TileQuota(platform: platform, now: tick.date).fixedSize()
          }
          #endif
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .padding(.horizontal, 12).padding(.vertical, 10)
      .overlay(alignment: .topTrailing) {
        Button {
          showing.toggle()
        } label: {
          Image(systemName: alert ? "bell.badge.fill" : "info.circle")
            .foregroundStyle(alert ? Color.orange : .secondary).frame(width: 27, height: 27)
        }.buttonStyle(.plain).accessibilityLabel("查看" + platformName(platform.id) + "用量详情").padding(3)
          .popover(isPresented: $showing) {
            PlatformInfo(platform: platform, facts: facts)
          }
      }
      .usagePanel()
    }
  }
}

struct PlatformCards: View {
  let platforms: [UsagePlatform]
  let facts: [String: UsageFacts]
  let units: NumberUnits

  var body: some View {
    HStack(spacing: 9) {
      ForEach(platforms) { item in
        PlatformTile(platform: item, facts: facts[item.id] ?? UsageFacts([]), units: units)
      }
    }
  }
}

struct UsageBoard: View {
  @Environment(\.exchangeRate) private var rate
  let platforms: [UsagePlatform]
  let isOverview: Bool
  let rows, history: [Bin]
  let units: NumberUnits
  let period: String
  let start, end: Int
  let showZeroUsage: Bool
  @Binding var model: String
  @Binding var currency: CostCurrency
  let points: ([Bin]) -> [Point]
  let catalog: ProjectCatalog
  @Binding var projectID: String
  @AppStorage("usageModelPrices.v1") private var priceData = Data()
  @BoardState private var selectedIndex: Int?
  @BoardState private var pricesOpen = false
  @BoardState private var metric = UsageMetric.tokens
  @BoardState private var byModel = true
  @AppStorage("series") private var series = 0
  @AppStorage("readoutLines") private var lines = false

  private func choose(_ index: Int) {
    selectedIndex = selectedIndex == index ? nil : index
  }

  private var trendControls: some View {
    HStack {
      Text(start == end ? "每小时用量趋势" : "每日用量趋势").font(.headline)
      Text(period).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
      Spacer()
      if byModel {
        Picker("指标", selection: $series) {
          Text("总量").tag(0)
          Text("输入").tag(1)
          Text("输出").tag(2)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 155)
      }
      Menu(byModel ? "按模型" : metric.rawValue) {
        Button("按模型") { byModel = true }
        Divider()
        ForEach(UsageMetric.allCases, id: \.self) { item in
          Button(item == .tokens ? "输入与输出" : item.rawValue) {
            metric = item
            byModel = false
          }
        }
      }.frame(width: 92)
      if byModel {
        Picker("图表", selection: $lines) {
          Image(systemName: "chart.bar.fill").accessibilityLabel("柱状图").tag(false)
          Image(systemName: "chart.xyaxis.line").accessibilityLabel("折线图").tag(true)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 74)
      }
    }
  }

  private func matches(_ b: Bin) -> Bool {
    model.isEmpty || b.model == model
  }

  private func focus(in data: [Bin]) -> LedgerFocus? {
    guard let index = selectedIndex,
          let interval = UsageInterval.bucket(index,from:start,through:end) else { return nil }
    return LedgerFocus(range:interval,history:data.filter(matches))
  }

  var body: some View {
    let prices = UsagePrice.decode(priceData)
    let scoped = rows.filter(matches).map { prices[$0.model]?.applying(to: $0) ?? $0 }
    let facts = UsageFacts(scoped)
    let dated = scoped.filter { $0.undated != true }
    let selected = focus(in:history)
    let unavailable = platforms.allSatisfy { $0.unavailable != nil }
    UsageDetailScroll(selection:selectedIndex) {
      VStack(alignment: .leading, spacing: 13) {
        if isOverview {
          let bySource = Dictionary(grouping: scoped, by: \.source)
          PlatformCards(platforms: platforms, facts: bySource.mapValues(UsageFacts.init), units: units)
        }
        if !unavailable {
          OverviewCards(
            f: facts, rows: scoped, units: units, currency: $currency, pricesOpen: $pricesOpen)
          if facts.totals.unallocated > 0 {
            Label("其中 " + digits(facts.totals.unallocated) + " Token 未分配日期，仅计入全部和明细。",systemImage:"calendar.badge.exclamationmark")
              .font(.callout).foregroundStyle(.secondary)
          }
          if facts.totals.partialInput || facts.totals.partialOutput {
            Label("部分记录缺少分项，输入和输出仅显示已知用量。",systemImage:"info.circle")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
        if unavailable {
          ContentUnavailableView(
            "暂无本机用量记录", systemImage: "doc.text.magnifyingglass",
            description: Text("使用对应平台后按 ⌘R 刷新。")
          )
          .frame(minHeight: 130)
        } else if scoped.isEmpty {
          ContentUnavailableView(
            "所选范围暂无用量", systemImage: "chart.bar", description: Text("可调整日期或清除筛选。")
          )
          .frame(minHeight: 130)
        } else {
          if !dated.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              trendControls
              if byModel {
                Graph(
                  embedded: true, units: units, dateRange: period, points: points(dated),
                  models: ModelBreakdown(dated), showZeroUsage: showZeroUsage,
                  selectedIndex:selectedIndex,selectIndex:choose)
              } else {
                UsageTrend(
                  rows: dated, from: start, through: end, metric: metric,
                  currency: facts.chartCurrency(currency), units: units, rate: rate,
                  selectedIndex:selectedIndex,selectIndex:choose)
              }
              TrendPicker(start:start, end:end, selectedIndex:$selectedIndex)
            }.padding(13).usagePanel().id(UsageSection.trend)
          }
          UsageLedger(
            rows: selected?.range.rows(in:scoped) ?? scoped, units: units, currency: currency,
            period: selected?.range.label ?? period, isOverview: isOverview, filterModel: $model,
            catalog:catalog, projectID:$projectID, selection:selected, clearSelection:{ selectedIndex = nil })
        }
        if !unavailable {
          Heat(
            bins: history.filter(matches),
            year: calendar.component(.year, from: dateOf(end)), showZeroUsage: showZeroUsage
          ).padding(14).usagePanel()
        }
      }.padding(.trailing, 6).padding(.vertical, 2).padding(.leading, 1)
    }
    .onChange(of:period) { _,_ in selectedIndex = nil }
    .onChange(of:model) { _,_ in selectedIndex = nil }
    .onChange(of:projectID) { _,_ in selectedIndex = nil }
    .sheet(isPresented: $pricesOpen) {
      UsagePriceEditor(
        models: Set(history.filter { $0.count > 0 && $0.model != "未知模型" }.map(\.model)).union(
          prices.keys
        ).sorted(),
        active: model, stored: $priceData)
    }
  }
}

private struct ModelShareCard: View {
  let groups: [BillRow]
  let total: Int
  @EnvironmentObject private var palette: ModelPalette
  @BoardState private var selection = ModelShareSelection()

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Label("模型占比", systemImage: "chart.pie").foregroundStyle(.secondary)
      GeometryReader { proxy in
        HStack(spacing: 0) {
          ForEach(groups) { item in
            palette.color(for: .model(item.key))
              .frame(width: proxy.size.width * CGFloat(item.facts.tokens) / CGFloat(max(1, total)))
              .contentShape(Rectangle())
              .onHover { selection.hover(item.key, inside: $0) }
              .accessibilityLabel(item.key)
              .accessibilityValue(ModelShareSelection.percentage(item.facts.tokens, of: total))
          }
        }
      }.frame(height: 12).clipShape(Capsule())
      if let top = groups.first, let caption = selection.caption(in: groups, total: total) {
        HStack(spacing: 0) {
          // Size this slot to the longest visible name, independent of hover.
          ZStack(alignment: .leading) {
            ForEach(groups) { group in
              Text(verbatim: group.key).hidden()
            }
            Text(verbatim: caption.name)
          }
          .lineLimit(1).minimumScaleFactor(0.7)
          Text(verbatim: "  " + caption.leadingShare).fixedSize()
            .accessibilityLabel("用量最高的模型 " + top.key + " 占比 " + caption.leadingShare)
        }
        .font(.caption).foregroundStyle(.secondary)
      } else {
        Text("暂无用量").font(.caption).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(13).usagePanel()
    .onChange(of: groups.map(\.key)) { _, _ in selection = ModelShareSelection() }
    .onDisappear { selection = ModelShareSelection() }
  }
}

struct CostDetails: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var rates: ExchangePreferences
  let current: UsageFacts
  let previous: UsageFacts?
  @Binding var currency: CostCurrency
  let editPrices: (() -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("花费详情").font(.headline)
      LabeledContent(previous == nil ? "原币金额" : "本期原币") {
        Text(current.originalCost).fontWeight(.medium)
      }
      if let previous {
        LabeledContent("上期原币") {
          Text(previous.totals.count == 0 ? "—" : previous.originalCost)
        }
      }
      if current.totals.partiallyPriced || previous?.totals.partiallyPriced == true {
        Text("* 仅包含已计价的用量").font(.caption).foregroundStyle(.secondary)
      }
      Divider()
      Picker("显示币种", selection: $currency) {
        ForEach(CostCurrency.allCases, id: \.self) { unit in Text(unit.rawValue).tag(unit) }
      }.pickerStyle(.segmented)
      CostExchangeLine(rates: rates)
      if let editPrices {
        Button("自定义模型单价…") {
          dismiss()
          editPrices()
        }.buttonStyle(.link)
      }
    }
    .monospacedDigit().padding(16).frame(width: 316)
  }
}

struct CostDetailsButton: View {
  @EnvironmentObject private var rates: ExchangePreferences
  let current: UsageFacts
  var previous: UsageFacts? = nil
  @Binding var currency: CostCurrency
  var editPrices: (() -> Void)? = nil
  @BoardState private var showing = false

  var body: some View {
    Button { showing.toggle() } label: {
      HStack(spacing: 4) {
        Text("详情").font(.caption)
        Image(systemName: "chevron.down.circle")
      }.foregroundStyle(ReadoutStyle.accent).contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel("花费详情及显示币种")
    .popover(isPresented: $showing) {
      CostDetails(rates: rates, current: current, previous: previous, currency: $currency,
                  editPrices: editPrices)
    }
    .padding(13)
  }
}

struct OverviewCards: View {
  @Environment(\.exchangeRate) private var rate
  let f: UsageFacts
  let rows: [Bin]
  let units: NumberUnits
  @Binding var currency: CostCurrency
  @Binding var pricesOpen: Bool
  func cell(_ name: String, _ symbol: String, _ color: Color, _ value: String, _ detail: String)
    -> some View
  {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Image(systemName: symbol).foregroundStyle(color)
        Text(name).foregroundStyle(.secondary)
      }
      Text(value).lineLimit(1).minimumScaleFactor(0.52).font(
        .system(size: 24, weight: .semibold, design: .rounded)
      ).monospacedDigit()
      Text(detail).lineLimit(1).minimumScaleFactor(0.7).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(13).usagePanel()
  }
  var body: some View {
    let t = f.totals
    let groups = BillGroup.model.grouped(rows)
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        cell(
          "总 Token", "square.3.layers.3d", .primary, units.format(t.total), "缓存命中率 " + f.hitLabel)
        cell(
          "输入 Token", "arrow.down.to.line", ReadoutStyle.accent, units.format(t.input),
          "缓存读取 " + units.format(f.read))
        cell(
          "输出 Token", "arrow.up.to.line", .green, units.format(t.output),
          "推理 " + units.format(f.reasoning))
      }
      HStack(spacing: 10) {
        cell(
          "调用次数", "waveform.path.ecg", ReadoutStyle.accent, units.format(f.knownCalls),
          "已计价 " + units.format(t.priced) + " 次")
        cell(
          "参考花费", "wallet.pass", .green,
          t.cost(f.chartCurrency(currency), rate: rate), "按模型单价估算"
        )
        .overlay(alignment: .topTrailing) {
          CostDetailsButton(current: f, currency: $currency, editPrices: { pricesOpen = true })
        }
        ModelShareCard(groups: groups, total: f.tokens)
      }
    }
  }
}
