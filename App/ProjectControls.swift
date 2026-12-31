import SwiftUI

struct ProjectMenu: View {
    let catalog: ProjectCatalog
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker("项目",selection:$selection) {
                Text("全部项目").tag("")
                ForEach(catalog.available,id:\.self) { key in
                    Text(verbatim:catalog.names[key] ?? "未分配项目").tag(key)
                }
            }.pickerStyle(.inline)
        } label: {
            Image(systemName:selection.isEmpty ? "folder" : "folder.fill")
                .foregroundStyle(selection.isEmpty ? Color.secondary : ReadoutStyle.accent)
                .accessibilityLabel("按项目筛选")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("按项目筛选 · " + (catalog.names[selection] ?? "全部项目"))
    }
}

struct ProjectChip: View {
    let name: String
    @Binding var selection: String
    var body: some View {
        HStack {
            Button { selection = "" } label: {
                HStack(spacing:6) {
                    Image(systemName:"folder")
                    Text(verbatim:name).lineLimit(1).truncationMode(.middle)
                    Image(systemName:"xmark.circle.fill")
                }
                .padding(.horizontal,9).padding(.vertical,4)
                .background(ReadoutStyle.accent.opacity(0.10),in:Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(ReadoutStyle.accent)
            .accessibilityLabel("取消项目筛选 " + name)
            Spacer()
        }.font(.callout)
    }
}

struct SessionProjectEditor: View {
    let automatic: UsageProject?
    let catalog: ProjectCatalog
    @Binding var assigned: UsageProject?
    @Binding var custom: Bool
    @Binding var name: String

    private var automaticTitle: String {
        if let automatic { return "自动 · " + (catalog.names[automatic.id] ?? automatic.name) }
        return "自动 · 未分配项目"
    }

    var body: some View {
        HStack(spacing:8) {
            Label("项目",systemImage:"folder").foregroundStyle(.secondary)
            Menu {
                Button(automaticTitle) { assigned = nil; custom = false }
                if !catalog.projects.isEmpty {
                    Divider()
                    ForEach(catalog.projects) { item in
                        Button {
                            assigned = item
                            custom = false
                        } label: {
                            let title = catalog.names[item.id] ?? item.name
                            if item.id == assigned?.id && !custom {
                                Label(title, systemImage:"checkmark")
                            } else {
                                Text(verbatim:title)
                            }
                        }
                    }
                }
                Divider()
                Button("新建项目…") { custom = true; name = "" }
            } label: {
                let selected = assigned.map { catalog.names[$0.id] ?? $0.name } ?? automaticTitle
                Text(verbatim:custom ? "新建项目" : selected)
                    .lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth:custom ? 116 : .infinity)
            if custom {
                TextField("项目名",text:$name).textFieldStyle(.roundedBorder)
                    .onChange(of:name) { _, value in name = String(value.prefix(64)) }
                if ProjectCatalog.custom(name) == nil {
                    Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                        .help("请输入项目名，不含路径或斜线。")
                }
            }
        }
        .help("自动使用工作目录名。手动选择仅保存在本机，应用于这个会话的全部日期。")
    }
}
