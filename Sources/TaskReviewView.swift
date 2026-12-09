import SwiftUI

struct TaskReviewView: View {
    @ObservedObject var model: DeskModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredGroup: TaskMaterial.Group?
    @State private var expandedGroups: Set<TaskMaterial.Group> = []
    @State private var preview: TaskMaterial.ID?

    var body: some View {
        let materials = model.taskMaterials
        let ids = materials.map(\.id)
        let selectedCount = ids.filter(model.taskMaterialSelection.contains).count

        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("创建任务").font(.title2.weight(.semibold))
                        Spacer()
                        Label(SetupTool.title(for: model.targetAgent), systemImage: "terminal")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("任务要求").font(.headline)
                        TextField("输入要交给 Agent 的任务", text: $model.taskText, axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(2...5)
                            .accessibilityLabel("任务要求").disabled(!model.canEditTask)
                    }
                    if !materials.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("参考资料").font(.headline)
                                Text("已选 \(selectedCount) / \(materials.count)")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    .accessibilityLabel("已选 \(selectedCount) 项，共 \(materials.count) 项")
                                Spacer()
                                Button("全选") { model.selectTaskMaterials(ids, included: true) }
                                    .disabled(!model.canEditTask || selectedCount == materials.count)
                                Button("清空") { model.selectTaskMaterials(ids, included: false) }
                                    .disabled(!model.canEditTask || selectedCount == 0)
                            }
                            ForEach(TaskMaterial.Group.allCases) { group in
                                let rows = materials.filter { $0.group == group }
                                if !rows.isEmpty { materialGroup(group, rows: rows) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.horizontal, 25).padding(.vertical, 15)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 10) {
                if model.isSending { ProgressView().controlSize(.small) }
                if !model.sendStatus.isEmpty {
                    Text(model.sendStatus).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if model.receipt != nil {
                    Button("打开原会话") { model.reopen() }.buttonStyle(.borderedProminent).disabled(model.isSending)
                } else {
                    Button("创建并前往") { model.submit() }.buttonStyle(.borderedProminent)
                        .disabled(!model.canEditTask || model.taskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 25).padding(.vertical, 10)
        }
        .onAppear {
            if expandedGroups.isEmpty {
                expandedGroups = Set(TaskMaterial.Group.allCases.filter { group in
                    materials.lazy.filter { $0.group == group }.prefix(4).count < 4
                })
            }
        }
    }

    private func materialGroup(_ group: TaskMaterial.Group, rows: [TaskMaterial]) -> some View {
        let expanded = expandedGroups.contains(group)
        let selectedCount = rows.filter { model.taskMaterialSelection.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                Toggle(sources: rows.map { selection($0.id) }, isOn: \.self) {
                    Text("选择全部" + group.rawValue)
                }
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityLabel("选择全部" + group.rawValue)
                .disabled(!model.canEditTask)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        if expanded { expandedGroups.remove(group) }
                        else { expandedGroups.insert(group) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(group.rawValue).font(.callout.weight(.semibold))
                        Text(selectedCount == 0 ? "\(rows.count) 项" : "\(rows.count) 项 · 已选 \(selectedCount)")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .frame(width: 24)
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .padding(.leading, 6)
                    .background(.white.opacity(hoveredGroup == group ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hoveredGroup = group }
                    else if hoveredGroup == group { hoveredGroup = nil }
                }
                .accessibilityLabel((expanded ? "折叠" : "展开") + group.rawValue)
                .accessibilityValue("\(rows.count) 项，已选 \(selectedCount) 项")
            }
            if expandedGroups.contains(group) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { material in materialRow(material) }
                }.padding(.leading, 17).padding(.bottom, 4)
            }
        }
    }

    private func selection(_ id: TaskMaterial.ID) -> Binding<Bool> {
        Binding(get: { model.taskMaterialSelection.contains(id) },
                set: { model.selectTaskMaterials([id], included: $0) })
    }

    private func materialRow(_ material: TaskMaterial) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Toggle(isOn: selection(material.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(material.title).font(.callout).lineLimit(1)
                        let subtitle = material.excerpt.isEmpty ? material.detail : material.excerpt
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .toggleStyle(.checkbox).disabled(!model.canEditTask)
                Button {
                    preview = preview == material.id ? nil : material.id
                } label: {
                    Image(systemName: "info.circle").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("查看" + material.title)
            }.padding(.vertical, 4)
            if preview == material.id {
                VStack(alignment: .leading, spacing: 4) {
                    if let image = material.image, let thumbnail = NSImage(contentsOf: image) {
                        Image(nsImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 125, alignment: .leading)
                    }
                    if !material.excerpt.isEmpty {
                        Text(material.excerpt).font(.callout).textSelection(.enabled)
                    }
                    if let hit = material.hit {
                        Button("查看来源") { model.view(hit) }.buttonStyle(.link)
                    } else if let link = material.link {
                        Link(link.absoluteString, destination: link).lineLimit(1).truncationMode(.middle)
                    }
                }.padding(.leading, 22).padding(.bottom, 6)
            }
        }
    }
}
