import SwiftUI
import UniformTypeIdentifiers

private typealias WeekState<Value> = SwiftUI.State<Value>

struct WeeklyBoard: View {
    let bins: [Bin]
    let coverage: [SourceCoverage]
    let asOf: Date
    @EnvironmentObject private var unitPreferences: UnitPreferences
    @EnvironmentObject private var visibility: ModelVisibilityPreferences
    @Environment(\.exchangeRate) private var rate
    @AppStorage("usageModelPrices.v1") private var priceData = Data()
    @AppStorage("costCurrency") private var currency = CostCurrency.automatic
    @AppStorage(ProjectCatalog.key) private var assignments = Data()
    @WeekState private var anchor: Int?
    @WeekState private var selectedDay: Int?
    @WeekState private var platform = ""
    @WeekState private var model = ""
    @WeekState private var projectID = ""
    @WeekState private var showCalendar = false
    @WeekState private var exportError = false
    @WeekState private var copied = false

    private var units: NumberUnits { unitPreferences.units }

    private func changeWeek(_ day: Int) {
        anchor = day
        selectedDay = nil
        copied = false
    }

    private func save(_ markdown:String, week:ReportWeek) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"md") ?? .plainText]
        panel.nameFieldStringValue = "Token-周报-" + reportDay(week.monday).replacingOccurrences(of:"/",with:"-") + ".md"
        panel.message = "按当前筛选导出整份周报。项目匿名，不含会话名、备注或目录。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try markdown.write(to:url,atomically:true,encoding:.utf8) }
        catch { exportError = true }
    }

    private func navigation(_ report:WeeklyReport, scope:WeeklyScope, catalog:ProjectCatalog) -> some View {
        let week = report.week
        let first = bins.lazy.filter { $0.undated != true }.map(\.day).min() ?? week.currentMonday
        func markdown() -> String { report.markdown(currency:currency,rate:rate,scope:scope) }
        return HStack(spacing:7) {
            Button { changeWeek(week.monday-7) } label: {
                Image(systemName:"chevron.left").accessibilityLabel("前一周")
            }.disabled(week.monday <= min(first,week.currentMonday-7))
            Button { showCalendar.toggle() } label: {
                Label(week.title,systemImage:"calendar").monospacedDigit()
            }
            .buttonStyle(.plain).help("选择一周内的任意日期")
            .popover(isPresented:$showCalendar) {
                let date = Binding<Date>(get:{ dateOf(week.monday) },set:{
                    changeWeek(dayID($0))
                    showCalendar = false
                })
                DatePicker("选择周内任意一天",selection:date,in:...asOf,displayedComponents:.date)
                    .datePickerStyle(.graphical).environment(\.locale,Locale(identifier:"zh_CN"))
                    .environment(\.timeZone,beijing).padding(14)
            }
            Button { changeWeek(week.monday+7) } label: {
                Image(systemName:"chevron.right").accessibilityLabel("后一周")
            }.disabled(week.isCurrent)
            Button(week.isCurrent ? "切换上周" : "切换本周") {
                changeWeek(week.isCurrent ? week.currentMonday-7 : week.currentMonday)
            }
            Spacer(minLength:2)
            Picker("平台",selection:$platform) {
                Text("全部平台").tag("")
                ForEach(coverage) { source in Text(UsagePlatform.label(source.id)).tag(source.id) }
            }.labelsHidden().frame(width:100)
            ProjectMenu(catalog:catalog,selection:$projectID)
            Menu {
                Button("保存为 Markdown…") { save(markdown(),week:week) }
                Button("复制周报") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(markdown(),forType:.string)
                    if !copied { exportError = true }
                }
                Divider()
                Text("隐藏项目名、会话名和路径")
            } label: {
                Label(copied ? "已复制" : "导出周报",systemImage:copied ? "checkmark" : "square.and.arrow.up")
            }
            .fixedSize()
            .menuIndicator(.hidden)
            .disabled(report.rows.isEmpty)
            .help("按当前筛选导出整周，不随下方选中的单日改变。")
        }.controlSize(.small).lineLimit(1)
    }

    @ViewBuilder private func filters(_ catalog:ProjectCatalog) -> some View {
        if !projectID.isEmpty || !model.isEmpty {
            HStack {
                if !projectID.isEmpty {
                    ProjectChip(name:catalog.names[projectID] ?? "项目",selection:$projectID)
                }
                if !model.isEmpty {
                    Button { model = "" } label: {
                        Label(model,systemImage:"xmark.circle.fill").lineLimit(1)
                    }.buttonStyle(.link).help("取消模型筛选")
                }
                Spacer(minLength:0)
            }
        }
    }

    private func contents(_ report:WeeklyReport, scope:WeeklyScope, catalog:ProjectCatalog) -> some View {
        let selected = report.days.first { $0.id == selectedDay && $0.hours > 0 }
        let focus = selected.map { LedgerFocus(range:$0.interval,history:report.prior,now:asOf,priorOffset:168) }
        return UsageDetailScroll(selection:selectedDay) {
            VStack(alignment:.leading,spacing:13) {
                HStack {
                    Text(report.week.caption)
                    Spacer()
                    Text("北京时间 · 周一至周日")
                }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
                if !scope.notices.isEmpty {
                    Label(scope.notices.joined(separator:" · "),systemImage:scope.warningCount > 0 ? "exclamationmark.triangle" : "info.circle")
                        .font(.caption).foregroundStyle(scope.warningCount > 0 ? Color.orange : Color.secondary)
                }
                if report.rows.isEmpty {
                    ContentUnavailableView("本期暂无用量记录",systemImage:"calendar.badge.clock",
                        description:Text(report.week.elapsed == 0 ? "本周第一个整小时结束后会开始统计。" : "可选择其他周或调整项目、平台筛选。"))
                        .frame(minHeight:220)
                } else {
                    WeekOverview(report:report,units:units,currency:$currency)
                    WeekChart(report:report,units:units,selectedDay:$selectedDay)
                        .id(UsageSection.trend)
                    UsageLedger(rows:focus?.range.rows(in:report.rows) ?? report.rows,units:units,currency:currency,
                                period:focus?.range.label ?? report.week.period.label,isOverview:platform.isEmpty,
                                filterModel:$model,catalog:catalog,projectID:$projectID,selection:focus,
                                clearSelection:{ selectedDay = nil },weeklyPrior:report.prior)
                        .id(platform)
                }
                Text("仅含有日期的本机记录。缓存已计入输入，推理已计入输出。星号表示仅部分记录已计价。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(.trailing,6).padding(.vertical,2).padding(.leading,1)
        }
    }

    var body: some View {
        let catalog = ProjectCatalog(bins,assignments:assignments)
        let sources = coverage.filter { platform.isEmpty || $0.id == platform }
        let scope = WeeklyScope(sources,projectID:projectID,model:model)
        let scoped = catalog.filtered(projectID).filter { (platform.isEmpty || $0.source == platform) && (model.isEmpty || $0.model == model) }
        let report = WeeklyReport(scoped,week:ReportWeek(day:anchor,now:asOf),
                                  showZeroUsage:visibility.showZeroUsageModels,prices:UsagePrice.decode(priceData))
        VStack(alignment:.leading,spacing:10) {
            navigation(report,scope:scope,catalog:catalog)
            filters(catalog)
            contents(report,scope:scope,catalog:catalog)
        }
        .onChange(of:platform) { _,_ in selectedDay = nil; model = "" }
        .onChange(of:projectID) { _,_ in selectedDay = nil }
        .onChange(of:model) { _,_ in selectedDay = nil }
        .onChange(of:coverage.map(\.id)) { _,ids in if !ids.contains(platform) { platform = "" } }
        .onChange(of:catalog.available) { _,ids in if !ids.contains(projectID) { projectID = "" } }
        .task(id:copied) {
            if copied {
                try? await Task.sleep(for:.seconds(2))
                if !Task.isCancelled { copied = false }
            }
        }
        .alert("未能导出周报，请检查保存位置或剪贴板。",isPresented:$exportError) { Button("好") {} }
    }
}
