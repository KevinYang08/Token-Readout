import SwiftUI

typealias LocalViewState<Value> = SwiftUI.State<Value>
private let usagePlatforms = ["DSH", "Codex", "MiniMax", "Grok"]

#if TRIAL
private let readoutTitle = "Token Readout Trial"
#elseif PERSONAL || LOCAL_RELEASE
private let readoutTitle = "Token Readout"
#else
private let readoutTitle = "Token Readout Dev"
#endif

struct Reading: Codable, Sendable {
    let values: [Int]
    let note: String?
    var bins: [Bin] = []
    var quota: QuotaSnapshot?
    var issues: [String]?
    var coverage: [String]?
    var compactionTokens: Int?
    var historyTokens: Int?
    var pendingTokens: Int?
    #if !PERSONAL
    var unmatched: UnmatchedUsage?
    var waitingTool: WaitingTool?
    var incompleteRead: Bool?
    var verifiedTailTokens: Int?
    #endif

    var needsReview: Bool {
        guard let note else { return false }
        return note != "未找到日志" && note != "暂无用量记录"
    }
}
typealias Report = [String: Reading]

enum Reader {
    static func load(_ sources: [String], session: ScanSession? = nil) -> Report {
        func failure(_ message: String) -> Report {
            Dictionary(uniqueKeysWithValues: sources.map { ($0, Reading(values: [], note: message)) })
        }
        guard !sources.isEmpty else { return [:] }
        #if TRIAL
        let node = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/node").path
        guard FileManager.default.isExecutableFile(atPath: node) else {
            return failure("内置运行组件缺失，请重新解压完整应用")
        }
        #else
        guard let node = ["/usr/local/bin/node", "/opt/homebrew/bin/node"].first(where: FileManager.default.isExecutableFile) else {
            return failure("需要 Node.js 26")
        }
        #endif
        var env = ProcessInfo.processInfo.environment.filter { ["HOME","CODEX_HOME","LANG","TMPDIR"].contains($0.key) }
        do {
            #if !PERSONAL
            env["READOUT_USAGE_DETAILS"] = "1"
            #endif
            let script = Bundle.main.resourceURL!.appendingPathComponent("usage.mjs").path
            let data: Data
            if let session {
                env["READOUT_SESSION_NAMES"] = "1"
                data = try session.read(node: node, arguments: [script, "--worker"] + sources, environment: env)
            } else {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Readout-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: temporary) }
                env["TMPDIR"] = temporary.path
                data = try NodeRunner.run(executable: node, arguments: [script] + sources, environment: env)
            }
            let report = try JSONDecoder().decode(Report.self, from: data)
            guard Set(report.keys) == Set(sources) else { return failure("返回的平台数据不完整") }
            return report
        } catch NodeRunner.Failure.timeout { return failure("读取超时，请检查日志目录后刷新") }
        catch { return failure("读取失败，请检查日志目录与运行组件") }
    }

    #if !PERSONAL
    /// Compare usage without display names, which are loaded only for the UI.
    static func verified(_ sources:[String], baseline:Report, worker:ScanSession) throws -> Report {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func anonymous(_ report: Report) throws -> [String:Data] {
            try report.mapValues { reading in
                var copy = reading
                copy.bins = reading.bins.map { bin in
                    var item = bin
                    item.sessionName = nil
                    item.project = nil
                    return item
                }
                return try encoder.encode(copy)
            }
        }
        var candidate = Report()
        try SnapshotCheck.verify(anonymous(baseline), incremental:{
            try Task.checkCancellation()
            candidate = load(sources,session:worker)
            return try anonymous(candidate)
        }, full:{
            try Task.checkCancellation()
            return try anonymous(load(sources))
        })
        return candidate
    }
    #endif
}

enum RefreshMode {
    case incremental, full
    #if !PERSONAL
    case repair
    #endif
}

#if !PERSONAL
private struct RefreshMenu: View {
    let refresh: (RefreshMode) -> Void
    var body: some View {
        Menu {
            Button("增量刷新") { refresh(.incremental) }
            Button("全量刷新") { refresh(.full) }
        } label: {
            Label("刷新", systemImage: "arrow.clockwise")
        } primaryAction: {
            refresh(.incremental)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("点按即可增量刷新，点箭头可选择全量刷新。")
    }
}
#endif

@MainActor
final class Usage: ObservableObject {
    @Published var report: Report = [:]
    @Published var busy = false
    @Published var updated: Date?
    @Published var page = "总览"
    let palette = ModelPalette()
    private var generation = 0
    #if !PERSONAL
    @Published var repairStatus: RepairStatus = .idle
    #endif
    private var scan: Task<Report, Error>?
    private var session: ScanSession?
    func refresh(_ names: [String], mode: RefreshMode = .incremental) {
        generation += 1
        let ticket = generation
        scan?.cancel()
        scan = nil
        if mode == .full || names.isEmpty { session = nil }
        #if !PERSONAL
        if mode == .repair { repairStatus = .checking }
        else if mode == .full || repairStatus == .checking || Set(report.keys) != Set(names) { repairStatus = .idle }
        #endif
        if report.keys.contains(where: { !names.contains($0) }) {
            report = report.filter { names.contains($0.key) }
        }
        guard !names.isEmpty else {
            busy = false
            return
        }
        busy = true
        #if !PERSONAL
        if session == nil { session = ScanSession() }
        #endif
        // Do not replace the active worker or report until verification succeeds.
        let worker: ScanSession?
        #if !PERSONAL
        worker = mode == .repair ? ScanSession() : session
        #else
        worker = session
        #endif
        #if !PERSONAL
        let existing = Set(report.compactMap { $0.value.bins.isEmpty ? nil : $0.key })
        #endif
        let job = Task.detached(priority:.utility) { () throws -> Report in
            #if !PERSONAL
            if mode == .repair, let worker {
                let data = try Reader.verified(names,baseline:Reader.load(names),worker:worker)
                if data.contains(where:{ name, reading in
                    reading.incompleteRead == true || (reading.issues == nil && reading.needsReview) ||
                    (existing.contains(name) && reading.note == "未找到日志")
                }) {
                    throw NodeRunner.Failure.failed
                }
                return data
            }
            #endif
            return Reader.load(names,session:worker)
        }
        scan = job
        Task {
            let outcome = await job.result
            guard ticket == generation else { return }
            scan = nil
            busy = false
            let data: Report
            do { data = try outcome.get() }
            catch {
                #if !PERSONAL
                switch error {
                case SnapshotCheck.Failure.changing:
                    repairStatus = .failed("日志持续变化，已保留原统计。请在任务结束后重试。")
                case SnapshotCheck.Failure.mismatch:
                    repairStatus = .failed("全量和增量统计不一致，已保留原统计。请检查日志是否完整。")
                default:
                    repairStatus = .failed("无法读取完整日志，已保留原统计。请检查日志目录与权限。")
                }
                #endif
                return
            }
            #if !PERSONAL
            if mode == .repair {
                session = worker
                repairStatus = .verified
            }
            #endif
            for (source, reading) in data {
                palette.register(reading.bins.map(\.model), platform: source)
            }
            report = data
            updated = Date()
        }
    }
}

private struct ReadoutSettings: View {
    @Binding var units: NumberUnits
    @Binding var showZeroUsageModels: Bool
    @ObservedObject var usage: Usage
    @Binding var dsh: Bool
    @Binding var codex: Bool
    @Binding var miniMax: Bool
    @Binding var grok: Bool
    @Binding var autoRefresh: Bool
    @Binding var refreshSeconds: Int
    let refresh: (RefreshMode) -> Void

    var body: some View {
        Form {
            Section {
                Picker("数字单位", selection: $units) {
                    ForEach(NumberUnits.allCases, id: \.self) { unit in
                        Text(unit.rawValue).tag(unit)
                    }
                }
                Toggle("显示零用量模型", isOn: $showZeroUsageModels)
                    .help("关闭时忽略当前统计范围内合计 Token 为零的模型，不删除原始记录。")
            }
            Section("用量采集") {
                Toggle(platformName("DSH"), isOn: $dsh)
                Toggle(platformName("Codex"), isOn: $codex)
                Toggle(platformName("MiniMax"), isOn: $miniMax)
                Toggle("Grok", isOn: $grok)
                    .help("读取 Grok 会话目录中的 usage.json")
            }
            Section {
                Toggle("自动刷新", isOn: $autoRefresh)
                Picker("刷新间隔", selection: $refreshSeconds) {
                    Text("1 秒").tag(1)
                    Text("5 秒").tag(5)
                    Text("10 秒").tag(10)
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("1 分钟").tag(60)
                    Text("5 分钟").tag(300)
                }
                .disabled(!autoRefresh)
                LabeledContent("上次更新（北京时间）") {
                    if usage.busy {
                        ProgressView().controlSize(.small)
                    } else if let time = usage.updated {
                        Text(time, format: .dateTime.hour().minute().second()).monospacedDigit()
                    } else {
                        Text("尚未更新")
                    }
                    Group {
                        #if PERSONAL
                        Button { refresh(.full) } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("刷新")
                        #else
                        RefreshMenu(refresh: refresh)
                        #endif
                    }.disabled(usage.busy || (!dsh && !codex && !miniMax && !grok))
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(ReadoutStyle.accent)
        .environment(\.timeZone, beijing)

    }
}

#if PERSONAL
private struct CoverageButton: View {
    let sources: [String]
    let report: Report
    @LocalViewState private var expanded = false

    var body: some View {
        let warning = sources.contains { report[$0]?.needsReview == true }
        Button { expanded.toggle() } label: {
            Label("数据范围", systemImage: warning ? "exclamationmark.triangle" : "info.circle")
                .font(.callout).foregroundStyle(warning ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
        .help("查看各平台的用量来源、补计与缺失情况")
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                Text("数据范围").font(.headline)
                Text("仅统计本机日志，下面的检查结果涵盖全部日期。").foregroundStyle(.secondary)
                ForEach(sources, id: \.self) { source in
                    if let reading = report[source] {
                        Divider()
                        HStack {
                            Text(platformName(source)).fontWeight(.medium)
                            Spacer()
                            Text("本机").foregroundStyle(.secondary)
                        }
                        if let n = reading.historyTokens, n > 0 {
                            Text("分页历史已补计 " + digits(n) + " Token，仅在「全部」显示。")
                        }
                        if let n = reading.compactionTokens, n > 0 {
                            Text("已包含 " + digits(n) + " 个上下文压缩 Token。")
                        }
                        if let items = reading.issues, !items.isEmpty {
                            Text(items.joined(separator: "\n")).foregroundStyle(.orange)
                        } else if let note = reading.note {
                            Text(note).foregroundStyle(reading.needsReview ? Color.orange : Color.secondary)
                        } else if reading.coverage?.isEmpty != false {
                            Text("未发现日志异常").foregroundStyle(.secondary)
                        }
                        if let scope = reading.coverage, !scope.isEmpty {
                            Text(scope.joined(separator: "\n")).foregroundStyle(.secondary)
                        }
                    }
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.trailing, 8)
            }
            .font(.callout)
            .frame(width: 350, height: sources.count == 1 ? 235 : 405)
            .padding(18)
        }
    }
}

#else
private struct LocalDataLabel: View {
    let sources: [SourceCoverage]
    let updated: Date?
    let busy: Bool
    @Binding var status: RepairStatus
    let repair: () -> Void
    @LocalViewState private var expanded = false

    var body: some View {
        let warnings = sources.flatMap(\.warnings)
        let pending = sources.contains { $0.pending }
        let waiting = sources.contains { $0.waitingTool != nil }
        Button {
            if !expanded && status != .checking { status = .idle }
            expanded.toggle()
        } label: {
            Label(!warnings.isEmpty ? "待核对 · \(warnings.count)" : waiting ? "等待工具结果" : pending ? "本机数据 · 待匹配" : "本机数据",
                  systemImage:!warnings.isEmpty ? "exclamationmark.triangle" : pending ? "clock" : "lock")
                .font(.callout).foregroundStyle(warnings.isEmpty && !waiting ? Color.secondary : .orange)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看数据完整性")
        .help(warnings.first ?? "查看各平台完整性、统计范围和补计情况")
        .popover(isPresented:$expanded) {
            CoveragePanel(sources:sources,updated:updated,busy:busy,status:status,repair:repair)
        }
    }
}
#endif

struct Panel: View {
    @ObservedObject var usage: Usage
    let names: [String]
    let refreshInterval: Int?
    private var nextRefresh: Date? {
        #if !PERSONAL
        guard phase == .active else { return nil }
        #endif
        guard let refreshInterval, !names.isEmpty, !usage.busy else { return nil }
        return usage.updated?.addingTimeInterval(TimeInterval(refreshInterval))
    }
    #if PERSONAL
    @AppStorage("readoutRange") var range=UsagePeriod.today
    #else
    @AppStorage("readoutRange") var range=UsagePeriod.week
    #endif
    @Environment(\.scenePhase) var phase
    private var pages: [String] {
        #if !PERSONAL
        ["总览","周报"] + usagePlatforms
        #else
        ["总览"] + usagePlatforms
        #endif
    }
    var selected:[String] { names.filter{usage.page=="总览" || usage.page=="周报" || usage.page==$0} }
    #if !PERSONAL
    private var coverage: [SourceCoverage] {
        selected.map { id in
            let r = usage.report[id]
            return SourceCoverage(id:id,bins:r?.bins ?? [],note:r?.note,warnings:r?.issues ?? [],
                                  details:r?.coverage ?? [],history:r?.historyTokens ?? 0,loading:r == nil,
                                  pending:(r?.pendingTokens ?? 0) > 0,unmatched:r?.unmatched,
                                  waitingTool:r?.waitingTool,recovered:(r?.verifiedTailTokens ?? 0) > 0)
        }
    }
    #endif
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(readoutTitle)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 15)
            ForEach(pages, id: \.self) { key in
                if key == "DSH" {
                    Text("平台").font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.top, 15).padding(.leading, 10)
                }
                Button { usage.page = key } label: {
                    HStack(spacing: 9) {
                        if key == "总览" || key == "周报" {
                            Image(systemName: key == "周报" ? "calendar.badge.clock" : "square.grid.2x2").font(.title3)
                                .foregroundStyle(ReadoutStyle.accent).frame(width: 32)
                        } else {
                            SourceMark(name: key)
                        }
                        Text(platformName(key)).font(.system(size: 14, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                        if usagePlatforms.contains(key) && !names.contains(key) {
                            Image(systemName: "pause.circle").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 42).contentShape(Rectangle())
                    .background(usage.page == key ? ReadoutStyle.accent.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
            }
            Spacer()
            HStack {
                SettingsLink { Label("设置", systemImage: "gearshape") }
                    .font(.system(size: 15, weight: .medium))
                    .buttonStyle(.plain)
                Spacer()
                #if PERSONAL
                Label("仅本机", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                #endif
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 8)
        }
        .padding(12).padding(.top, 13).frame(width: 220)
        .background(ReadoutStyle.sky.opacity(0.045))
    }

    var body:some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text(platformName(usage.page)).font(.title.bold())
                    Spacer()
                    if !selected.isEmpty {
                        #if !PERSONAL
                        RefreshMenu { usage.refresh(names, mode: $0) }
                            .font(.callout).disabled(usage.busy)
                        LocalDataLabel(sources:coverage,updated:usage.updated,busy:usage.busy,status:$usage.repairStatus) {
                            usage.refresh(names,mode:.repair)
                        }
                        #else
                        CoverageButton(sources: selected, report: usage.report)
                        #endif
                    }
                    #if PERSONAL
                    if selected.contains("Codex"), let quota = usage.report["Codex"]?.quota {
                        QuotaStatus(snapshot: quota, showPlatform: usage.page == "总览")
                            .padding(.trailing, 15)
                    }
                    #else
                    // On the overview each card owns its quota, even if only one source is enabled.
                    if usage.page != "总览", selected.contains(usage.page), UsagePlatform.supportsQuota(usage.page),
                       let quota = usage.report[usage.page]?.quota {
                        QuotaStatus(snapshot: quota, showPlatform: false, platform: platformName(usage.page))
                            .padding(.trailing, 15)
                    }
                    #endif
                }
                if selected.isEmpty {
                    ContentUnavailableView("采集已暂停",systemImage:"pause.circle",description:Text("在左下角的设置中开启平台采集。"))
                } else {
                    let bins = selected.flatMap { usage.report[$0]?.bins ?? [] }
                    #if PERSONAL
                    ForEach(selected,id:\.self){src in
                        if let reading = usage.report[src], let note = reading.note,
                           reading.issues?.isEmpty != false || reading.bins.isEmpty {
                            Text(platformName(src)+" · "+note).foregroundStyle(.secondary).font(.callout)
                        }
                    }
                    Dashboard(bins: bins, range: $range, grok: usage.page == "Grok").id(usage.page)
                    #else
                    if usage.page == "周报" {
                        WeeklyBoard(bins:bins,coverage:coverage,asOf:usage.updated ?? Date())
                    } else {
                        let cards = selected.map { source -> UsagePlatform in
                            guard let reading = usage.report[source] else {
                                return UsagePlatform(id: source, unavailable: "正在读取本机日志")
                            }
                            return UsagePlatform(id: source, quota: reading.quota,
                                                 unavailable: reading.bins.isEmpty ? reading.note : nil)
                        }
                        Dashboard(bins: bins, range: $range, platforms: cards, isOverview: usage.page == "总览").id(usage.page)
                    }
                    #endif
                }
            }.padding(.horizontal,26).padding(.vertical,22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.frame(minWidth:900,minHeight:570)
        .tint(ReadoutStyle.accent)
        .environment(\.timeZone,beijing)
        #if !READOUT_PREVIEW
        .onAppear { if !usage.busy { usage.refresh(names) } }
        .onChange(of:names) { _, new in usage.refresh(new) }
        #endif
        .task(id: nextRefresh) {
            guard let deadline = nextRefresh else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch { return }
            guard !Task.isCancelled, !usage.busy else { return }
            usage.refresh(names, mode: .incremental)
        }
        #if PERSONAL
        .onChange(of:phase) { _, new in
            if new == .active, let deadline = nextRefresh, deadline <= Date() {
                usage.refresh(names)
            }
        }
        #endif
    }
}
#if !READOUT_PREVIEW
final class WindowDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct TokenReadoutApp: App {
    @NSApplicationDelegateAdaptor(WindowDelegate.self) var delegate
    @StateObject private var usage = Usage()
    #if !PERSONAL
    @StateObject private var rates = ExchangePreferences()
    @Environment(\.scenePhase) private var appPhase
    #endif
    @StateObject private var unitPreferences = UnitPreferences()
    @StateObject private var modelVisibility = ModelVisibilityPreferences()
    @AppStorage("includeDSH") private var dsh = true
    @AppStorage("includeCodex") private var codex = true
    @AppStorage("includeMiniMax") private var miniMax = true
    @AppStorage("includeGrok") private var grok = true
    @AppStorage("autoRefresh") private var autoRefresh = true
    @AppStorage("refreshSeconds") private var refreshSeconds = 60
    private var names: [String] {
        var enabled: [String] = []
        if dsh { enabled.append("DSH") }
        if codex { enabled.append("Codex") }
        if miniMax { enabled.append("MiniMax") }
        if grok { enabled.append("Grok") }
        return enabled
    }
    init() {
        // AppKit reads the mode mask when it first creates this app's color panel.
        NSColorPanel.setPickerMask(.wheelModeMask)
        NSColorPanel.setPickerMode(.wheel)
        if CommandLine.arguments.contains("--check") {
            let sources = usagePlatforms
            var results = Reader.load(sources)
            #if !PERSONAL
            if CommandLine.arguments.contains("--verify-worker") {
                let worker = ScanSession()
                do {
                    results = try Reader.verified(sources, baseline:results, worker:worker)
                } catch SnapshotCheck.Failure.mismatch(let affected) {
                    print("增量与全量不一致 · " + affected.joined(separator:"、"))
                    exit(2)
                } catch SnapshotCheck.Failure.changing(let affected) {
                    print("日志持续更新，暂时无法取得一致快照 · " + affected.joined(separator:"、"))
                    exit(3)
                } catch {
                    print("校验快照编码失败")
                    exit(2)
                }
            }
            #endif
            var valid = results.count == sources.count
            for source in sources {
                guard let r = results[source] else { valid = false; continue }
                let total = r.bins.map(\.total).reduce(0,+)
                let empty = r.values.isEmpty && r.bins.isEmpty && r.note != nil && !r.needsReview
                let day = dayID(Date())
                let today = r.bins.filter { $0.undated != true && $0.day == day }.reduce(0) { $0 + $1.total }
                let week = r.bins.filter { $0.undated != true && (day-6...day).contains($0.day) }.reduce(0) { $0 + $1.total }
                let compacted = r.bins.compactMap(\.compactionTokens).reduce(0,+)
                let history = r.bins.filter { $0.undated == true && $0.model == "分页历史" }.reduce(0) { $0 + $1.total }
                if !empty && (r.values != [today,week,total] || compacted != r.compactionTokens || history != r.historyTokens) { valid = false }
                #if TRIAL
                print(source, total, r.bins.count, r.note ?? "OK")
                #else
                print(source, r.values, r.bins.count, r.bins.map(\.count).reduce(0,+), r.note ?? "OK",
                      "compaction=\(compacted)", "history=\(history)", (r.issues ?? []).joined(separator: " · "))
                #endif
            }
            exit(valid ? 0 : 1)
        }
    }
    var body: some Scene {
        WindowGroup(readoutTitle) {
            Panel(usage: usage, names: names, refreshInterval: autoRefresh ? max(1, refreshSeconds) : nil)
                .onAppear {
                    if CommandLine.arguments.contains("--grok") { usage.page = "Grok" }
                }
                .environmentObject(usage.palette)
                .environmentObject(unitPreferences)
                .environmentObject(modelVisibility)
                #if !PERSONAL
                .modifier(ExchangeScope(rates: rates))
                .onChange(of: appPhase, initial: true) { _, phase in
                    rates.setActive(phase == .active)
                }
                #endif
        }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width:980,height:740)
            .windowResizability(.contentMinSize)
            .defaultPosition(.center)
            .commands {
                CommandGroup(replacing: .newItem) {
                    #if PERSONAL
                    Button("刷新") { usage.refresh(names) }
                        .keyboardShortcut("r").disabled(usage.busy || names.isEmpty)
                    #else
                    Button("增量刷新") { usage.refresh(names, mode: .incremental) }
                        .keyboardShortcut("r").disabled(usage.busy || names.isEmpty)
                    Button("全量刷新") { usage.refresh(names, mode: .full) }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                        .disabled(usage.busy || names.isEmpty)
                    #endif
                }
            }
        Settings {
            TabView {
                ReadoutSettings(units: $unitPreferences.units, showZeroUsageModels: $modelVisibility.showZeroUsageModels, usage: usage, dsh: $dsh, codex: $codex, miniMax: $miniMax, grok: $grok,
                            autoRefresh: $autoRefresh, refreshSeconds: $refreshSeconds) { mode in
                    usage.refresh(names, mode: mode)
                }
                .tabItem { Label("通用", systemImage: "gearshape") }
                #if !PERSONAL
                ModelRateSettings(models: Set(usage.report.values.lazy.flatMap { $0.bins.lazy.map(\.model) })
                    .subtracting(["未知模型","分页历史"]))
                    .tabItem { Label("模型单价", systemImage: "tag") }
                ExchangeSettings(rates: rates)
                    .tabItem { Label("汇率设置", systemImage: "dollarsign.arrow.circlepath") }
                #endif
                PaletteSettings(palette: usage.palette)
                    .tabItem { Label("模型配色", systemImage: "paintpalette") }
            }
            .frame(width: 460, height: 510)
        }
    }
}
#endif
