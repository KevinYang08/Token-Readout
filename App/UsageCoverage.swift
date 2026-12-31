import SwiftUI

/// Diagnostics describe the scanner's entire history, not just a selected week.
struct SourceCoverage: Identifiable {
    let id: String
    let summary: String
    let warnings: [String]
    let details: [String]
    let unavailable: Bool
    let pending: Bool

    init(id:String, bins:[Bin], note:String?, warnings:[String], details:[String],
         history:Int = 0, loading:Bool = false, pending:Bool = false) {
        self.id = id
        self.pending = pending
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
        summary = loading ? "读取中" : bins.isEmpty ? (note ?? "暂无记录") :
            digits(facts.tokens) + " Token · " + digits(Set(bins.compactMap(\.session)).count) + " 个会话"
        self.warnings = problems
        self.details = items
    }
}

struct CoveragePanel: View {
    let sources: [SourceCoverage]
    let updated: Date?

    private func source(_ item: SourceCoverage) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:7) {
                SourceMark(name:item.id,side:18)
                Text(platformName(item.id)).font(.headline)
                Spacer()
                if !item.warnings.isEmpty {
                    Label("待核对",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if item.pending {
                    Label("待匹配",systemImage:"clock").foregroundStyle(.secondary)
                } else if !item.unavailable {
                    Label("未发现异常",systemImage:"checkmark.circle").foregroundStyle(.secondary)
                }
            }
            Text(item.summary).monospacedDigit()
            ForEach(item.warnings.indices,id:\.self) { index in
                Label(item.warnings[index],systemImage:"exclamationmark.circle")
                    .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            ForEach(item.details.indices,id:\.self) { index in
                Text(item.details[index]).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.font(.callout).frame(maxWidth:.infinity,alignment:.leading)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("数据完整性").font(.title3.bold())
                Spacer()
                if let updated {
                    Text(updated,format:.dateTime.month().day().hour().minute().second())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("当前启用范围的全部日期 · 仅核对本机日志")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(sources) { item in
                        Divider()
                        source(item)
                    }
                }.padding(.trailing,8).textSelection(.enabled)
            }
            Text("缺少日志的索引不会加入总量。未匹配的用量可在日志写完后重新刷新。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        .padding(16).frame(width:388,height:sources.count == 1 ? 340 : 448)
    }
}
