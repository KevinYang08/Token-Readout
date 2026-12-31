import SwiftUI

private typealias PaletteState<Value> = SwiftUI.State<Value>

struct PaletteSettings: View {
    @ObservedObject var palette: ModelPalette
    @PaletteState private var expanded: Set<String> = []
    @PaletteState private var confirmReset = false

    private func controls(_ target: ModelPalette.Target, label: String) -> some View {
        HStack(spacing: 10) {
            Button { palette.reset(target) } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help("恢复默认颜色")
            .accessibilityLabel("重置 " + label)
            .disabled(!palette.isCustom(target))
            .opacity(palette.isCustom(target) ? 1 : 0)
            ColorPicker(label, selection: Binding(
                get: { palette.color(for: target) },
                set: { palette.set($0, for: target) }
            ), supportsOpacity: false)
            .labelsHidden()
            .help("选择 " + label + " 的颜色")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(palette.groups, id: \.brand) { group in
                        let open = expanded.contains(group.brand)
                        HStack(spacing: 10) {
                            Button {
                                if open { expanded.remove(group.brand) }
                                else { expanded.insert(group.brand) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: open ? "chevron.down" : "chevron.right")
                                        .font(.caption.bold()).foregroundStyle(.secondary).frame(width: 12)
                                    Text(group.brand).fontWeight(.medium)
                                    Spacer()
                                    HStack(spacing: 3) {
                                        ForEach(group.models.prefix(6), id: \.self) { model in
                                            Circle().fill(palette.color(for: .model(model)))
                                                .frame(width: 10, height: 10)
                                                .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                                                .help(model)
                                        }
                                    }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel((open ? "收起 " : "展开 ") + group.brand)
                            .disabled(group.models.isEmpty)
                            controls(.brand(group.brand), label: group.brand)
                        }
                        if open {
                            ForEach(group.models, id: \.self) { model in
                                HStack {
                                    Text(model).lineLimit(1).truncationMode(.middle).help(model)
                                    Spacer()
                                    controls(.model(model), label: model)
                                }.padding(.leading, 20)
                            }
                        }
                    }
                } header: {
                    Text("点击色块更改品牌颜色，展开品牌可单独设置型号。")
                        .font(.callout).foregroundStyle(.secondary).textCase(nil)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text("单独设置的型号优先使用自己的颜色。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认配色") { confirmReset = true }
                    .disabled(palette.overrides.isEmpty)
                    .confirmationDialog("恢复所有品牌和型号的默认配色？",
                                        isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("恢复默认配色", role: .destructive) { palette.reset() }
                        Button("取消", role: .cancel) {}
                    }
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
    }
}
