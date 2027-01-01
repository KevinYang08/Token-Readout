import SwiftUI

struct UnmatchedUsage: Codable, Sendable {
    let message: String
    let latest: Int?
    var session: String?
    var reason: String?
}

struct WaitingTool: Codable, Sendable {
    let since: Int?
    let session: String?
    let tokens: Int
}

enum RepairStatus: Equatable {
    case idle, checking, verified, failed(String)
}

/// Diagnostics describe the scanner's entire history, not just a selected week.
struct SourceCoverage: Identifiable {
    let id: String
    let summary: String
    let warnings: [String]
    let details: [String]
    let unavailable: Bool
    let pending: Bool
    let unmatched: UnmatchedUsage?
    let waitingTool: WaitingTool?
    let sessionNames: [String:String]
    let recovered: Bool

    init(id:String, bins:[Bin], note:String?, warnings:[String], details:[String],
         history:Int = 0, loading:Bool = false, pending:Bool = false,
         unmatched:UnmatchedUsage? = nil, waitingTool:WaitingTool? = nil, recovered:Bool = false) {
        self.id = id
        self.pending = pending || waitingTool != nil
        self.recovered = recovered
        self.unmatched = unmatched
        self.waitingTool = waitingTool
        var names = [String:String]()
        if waitingTool != nil || unmatched != nil {
            for bin in bins {
                if let key = bin.session, let name = bin.sessionName,
                   key == waitingTool?.session || key == unmatched?.session { names[key] = name }
            }
        }
        sessionNames = names
        let facts = UsageFacts(bins)
        unavailable = bins.isEmpty
        var items = details
        var problems = warnings
        if let note, warnings.isEmpty, note != "暂无用量记录" && note != "未找到日志" {
            problems.append(note)
        }
        let undated = facts.totals.unallocated
        if history > 0 {
            items.insert("其中分页历史补计 " + digits(history) + " Token",at:0)
        }
        if undated > 0 {
            items.insert("未分配日期 " + digits(undated) + " Token，仅计入「全部」",at:0)
        }
        if facts.totals.compactionTokens > 0 {
            items.append("已含上下文压缩 " + digits(facts.totals.compactionTokens) + " Token")
        }
        if facts.callsPartial {
            items.append("部分记录无法确认调用次数，仅汇总已知调用。")
        }
        if facts.calls > facts.totals.priced {
            items.append("已知调用中有 " + digits(facts.calls - facts.totals.priced) + " 次未按默认单价计价。")
        }
        if facts.totals.partialInput || facts.totals.partialOutput {
            items.append("输入或输出分项不全，已保留已知总量。")
        }
        summary = loading ? "读取中" : bins.isEmpty ? (unmatched != nil ? "暂无已核实用量" : note ?? "暂无记录") :
            digits(facts.tokens) + " Token · " + digits(Set(bins.compactMap(\.session)).count) + " 个会话"
        self.warnings = problems
        self.details = items
    }
}

private typealias CoverageState<Value> = SwiftUI.State<Value>

struct CoveragePanel: View {
    let sources: [SourceCoverage]
    let updated: Date?
    var busy = false
    var status: RepairStatus = .idle
    let repair: () -> Void

    @CoverageState private var expandedID: String?

    private var feedback: String? {
        switch status {
        case .idle, .checking: return nil
        case .failed(let reason): return reason
        case .verified:
            let count = sources.reduce(0) { $0 + $1.warnings.count }
            if count > 0 { return "已重建统计，仍有 \(count) 项待核对。" }
            if sources.contains(where:{ $0.pending }) { return "已重建统计，待匹配的用量暂未计入。" }
            return "核对一致，已重建统计。"
        }
    }

    @ViewBuilder
    private func location(_ item:SourceCoverage, session:String?, timestamp:Int?, label:String) -> some View {
        if let session, let name = item.sessionNames[session] {
            Text("会话 · " + name).lineLimit(2)
        }
        if let timestamp {
            let date = Date(timeIntervalSince1970:Double(timestamp)/1000)
            HStack {
                Text(label)
                Text(date,format:.dateTime.year().month().day().hour().minute().second())
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func priority(_ item:SourceCoverage) -> Int {
        if !item.warnings.isEmpty { return 0 }
        if item.unmatched != nil || item.pending { return 1 }
        return item.recovered ? 2 : 3
    }

    @ViewBuilder
    private func indicator(_ item:SourceCoverage) -> some View {
        if !item.warnings.isEmpty {
            Label("待核对",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if item.waitingTool != nil {
            Label("等待工具结果",systemImage:"clock").foregroundStyle(.orange)
        } else if item.pending {
            Label("待匹配",systemImage:"clock").foregroundStyle(.secondary)
        } else if item.recovered {
            Label("已补计",systemImage:"checkmark.circle").foregroundStyle(.green)
        } else if item.unavailable {
            Text(item.summary).foregroundStyle(.secondary)
        } else {
            Label("正常",systemImage:"checkmark.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func notices(_ item:SourceCoverage) -> some View {
        if let issue = item.unmatched {
            Text(issue.reason ?? issue.message).foregroundStyle(.orange)
            Text(status == .verified ? "日志不足，暂未补计。补齐后可再核对。" : "请在 Codex 任务结束后核对并修复。")
                .foregroundStyle(.secondary)
        }
        ForEach(item.warnings.indices,id:\.self) { index in
            if item.warnings[index] != item.unmatched?.message {
                Text(item.warnings[index]).foregroundStyle(.orange)
            }
        }
        if item.waitingTool != nil {
            Text("请到 Codex 查看是否需要确认操作。").foregroundStyle(.secondary)
        }
    }

    private func details(_ item:SourceCoverage) -> some View {
        VStack(alignment:.leading,spacing:5) {
            if !item.unavailable { Text(item.summary).monospacedDigit() }
            if let issue = item.unmatched {
                if issue.reason != nil { Text(issue.message) }
                location(item,session:issue.session,timestamp:issue.latest,label:"最近一条")
            }
            if let tool = item.waitingTool {
                location(item,session:tool.session,timestamp:tool.since,label:"最早一条")
            }
            ForEach(item.details.indices,id:\.self) { index in
                Text(item.details[index]).foregroundStyle(.secondary)
            }
        }
    }

    private func source(_ item:SourceCoverage) -> some View {
        let expanded = expandedID == item.id
        let hasDetails = !item.unavailable || !item.details.isEmpty || item.unmatched != nil || item.waitingTool != nil
        return VStack(alignment:.leading,spacing:0) {
            Button {
                expandedID = expanded ? nil : item.id
            } label: {
                HStack(spacing:8) {
                    SourceMark(name:item.id,side:18).accessibilityHidden(true)
                    Text(platformName(item.id)).font(.body.weight(.medium))
                    Spacer(minLength:4)
                    indicator(item)
                    Image(systemName:expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(.tertiary)
                        .frame(width:10).opacity(hasDetails ? 1 : 0).accessibilityHidden(true)
                }
                .frame(minHeight:39).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!hasDetails)
            .help(hasDetails ? (expanded ? "收起明细" : "查看全部日期的用量明细") : item.summary)
            if !item.warnings.isEmpty || item.unmatched != nil || item.waitingTool != nil || expanded {
                VStack(alignment:.leading,spacing:5) {
                    notices(item)
                    if expanded { details(item) }
                }
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                .padding(.leading,26).padding(.bottom,10)
            }
        }.font(.callout)
    }

    private var rows: some View {
        VStack(spacing:0) {
            ForEach(sources.sorted { priority($0) < priority($1) }) { item in
                Divider()
                source(item)
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Text("数据完整性").font(.headline)
                    .help("仅核对本机日志，包含全部日期")
                if let updated {
                    Text(updated,format:.dateTime.hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                        .help(Text(updated,format:.dateTime.month().day().hour().minute().second()))
                }
                Spacer()
                Button(status == .checking ? "核对中…" : "核对并修复",action:repair)
                    .buttonStyle(.bordered).controlSize(.small).tint(ReadoutStyle.accent)
                    .disabled(busy || status == .checking)
                    .help("重建所有已启用平台的本机统计，不修改原始日志。")
            }.padding(.bottom,10)
            if let feedback {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true).padding(.bottom,9)
            }
            ViewThatFits(in:.vertical) {
                rows.fixedSize(horizontal:false,vertical:true)
                ScrollView { rows.padding(.trailing,6) }.frame(height:340)
            }
            .frame(maxHeight:340)
        }
        .padding(.horizontal,14).padding(.top,12).padding(.bottom,4)
        .frame(width:350).fixedSize(horizontal:false,vertical:true)
    }
}
