import SwiftUI

struct TaskReviewView: View {
    @ObservedObject var model: DeskModel
    @ObservedObject private var prefs: Preferences
    @ObservedObject private var setup: FirstRunSetup
    @State private var selectingAgent = false
    init(model:DeskModel) {
        self.model = model
        prefs = model.prefs
        setup = model.agentSetup
    }
    private var usable: Bool {
        guard prefs.hasSelectedAgent, let tool = SetupTool(rawValue:prefs.agent) else { return false }
        return setup.agentReady(tool)
    }
    @Environment(\.searchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredGroup: TaskMaterial.Group?
    @State private var expandedGroups: Set<TaskMaterial.Group> = []
    @State private var preview: TaskMaterial.ID?
    @State private var showingSubmission = false
    @FocusState private var editingRequirement: Bool

    var body: some View {
        let materials = model.taskMaterials
        let ids = materials.map(\.id)
        let selected = materials.filter { model.taskMaterialSelection.contains($0.id) }
        let selectedCount = selected.count

        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("创建任务").font(.title2.weight(.semibold))
                        Spacer()
                        Button {
                            selectingAgent = true
                        } label: {
                            Label(prefs.hasSelectedAgent ? SetupTool.title(for:model.targetAgent) + " · 更换" : "选择 Agent",systemImage:"terminal")
                        }.controlSize(.small).disabled(!model.canEditTask)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("任务要求").font(.headline)
                        TextField("输入要交给 Agent 的任务", text: $model.taskText, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(2...5)
                            .padding(12)
                            .background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(editingRequirement ? palette.accent.opacity(0.72) : palette.border)
                                    .allowsHitTesting(false)
                            }
                            .focused($editingRequirement)
                            .accessibilityLabel("任务要求").disabled(!model.canEditTask)
                    }
                    if !materials.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("参考资料").font(.headline)
                                Text("已选 \(selectedCount) / \(materials.count)")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    .contentTransition(.numericText())
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selectedCount)
                                    .accessibilityLabel("已选 \(selectedCount) 项，共 \(materials.count) 项")
                                Spacer()
                                Button("全选") { model.selectTaskMaterials(ids, included: true) }
                                    .disabled(!model.canEditTask || selectedCount == materials.count)
                                Button("清空") { model.selectTaskMaterials(ids, included: false) }
                                    .disabled(!model.canEditTask || selectedCount == 0)
                            }
                            .controlSize(.small)
                            ForEach(TaskMaterial.Group.allCases) { group in
                                let rows = materials.filter { $0.group == group }
                                if !rows.isEmpty { materialGroup(group, rows: rows) }
                            }
                        }
                    }
                    DisclosureGroup("查看提交内容", isExpanded: $showingSubmission) {
                        let prompt = model.taskPrompt(for: selected)
                        Text(verbatim: prompt.isEmpty ? "填写任务要求后，可在这里检查提交内容。" : prompt)
                            .font(.callout)
                            .foregroundStyle(prompt.isEmpty ? .secondary : .primary)
                            .textSelection(.enabled)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                            .padding(.top, 7)
                    }
                    .font(.callout)
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 25).padding(.vertical, 19)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 10) {
                if model.isSending || model.canStopAgentTask { ProgressView().controlSize(.small) }
                if !model.sendStatus.isEmpty {
                    Text(model.sendStatus).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if model.canStopAgentTask {
                    Button(model.stoppingAgentTask ? "正在停止…" : "停止任务") { model.stopAgentTask() }
                        .disabled(model.stoppingAgentTask)
                }
                if model.canEditFailedTask {
                    Button("继续编辑") { model.editFailedTask() }
                }
                if let id = model.receipt {
                    Button("复制会话 ID") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                    }.help(id)
                    if model.canReopenSession {
                        Button("打开原会话") { model.reopen() }.buttonStyle(MainAction()).disabled(model.isSending)
                    }
                } else if model.canEditTask {
                    if usable {
                        Button("创建并前往") { model.submit() }.buttonStyle(MainAction())
                            .disabled(model.taskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button(prefs.hasSelectedAgent ? "验证连接" : "选择 Agent") { selectingAgent = true }
                            .buttonStyle(MainAction())
                    }
                }
            }
            .padding(.horizontal, 25).padding(.vertical, 10)
        }
        .sheet(isPresented:$selectingAgent) {
            VStack(alignment:.leading,spacing:14) {
                Text("选择 Agent").font(.title3.bold())
                AgentConnectionView(setup:setup,prefs:prefs) { selectingAgent = false }
                HStack { Spacer(); Button("返回任务") { selectingAgent = false }.keyboardShortcut(.cancelAction) }
            }.padding(22).frame(width:495).searchAppearance(prefs.palette)
        }
        .onAppear {
            Task { await setup.prepareSelectedAgent() }
            if expandedGroups.isEmpty {
                expandedGroups = Set(TaskMaterial.Group.allCases.filter { group in
                    selected.contains { $0.group == group } || materials.lazy.filter { $0.group == group }.prefix(4).count < 4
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
                Button {
                    model.selectTaskMaterials(rows.map(\.id), included: selectedCount != rows.count)
                } label: {
                    let mark = selectedCount == rows.count ? "checkmark.square.fill"
                        : selectedCount == 0 ? "square" : "minus.square.fill"
                    Image(systemName: mark)
                        .foregroundStyle(selectedCount == 0 ? palette.secondary : palette.accent)
                        .frame(width: 22, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((selectedCount == rows.count ? "取消选择" : "选择全部") + group.rawValue)
                .accessibilityValue("已选 \(selectedCount) 项，共 \(rows.count) 项")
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
                    .background(hoveredGroup == group ? palette.control : .clear, in: RoundedRectangle(cornerRadius: 6))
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
                VStack(alignment: .leading, spacing: 0) {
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
                        let subtitle = material.hit?.url.isFileURL == true
                            ? material.hit?.resultLocation ?? material.detail
                            : material.link?.host ?? material.detail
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
                    if let address = material.address {
                        Text(address).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let hit = material.hit {
                        Button("查看来源") { model.view(hit) }.buttonStyle(.link)
                    } else if let link = material.link {
                        Link("打开链接", destination: link)
                    }
                }.padding(.leading, 22).padding(.bottom, 6)
            }
        }
    }
}
