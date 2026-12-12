import AppKit
import SwiftUI
import ServiceManagement
import AVFoundation
import Speech

enum PrefSection: String, CaseIterable, Identifiable {
    case general = "通用", appearance = "外观", search = "搜索范围", webSearch = "搜索引擎", agents = "Agent 连接", privacy = "权限"
    var id: Self { self }
    var icon: String {
        switch self {
        case .general: return "switch.2"
        case .appearance: return "circle.lefthalf.filled"
        case .search: return "folder"
        case .webSearch: return "globe"
        case .agents: return "point.3.connected.trianglepath.dotted"
        case .privacy: return "hand.raised"
        }
    }
}
private struct SettingsRowStyle: ButtonStyle {
    var selected = false
    var horizontalInset: CGFloat = 0
    @Environment(\.searchPalette) private var palette
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let tint = selected ? palette.accent : palette.ink
        let opacity = selected ? (configuration.isPressed ? 0.34 : hovered ? 0.27 : 0.20)
                               : (configuration.isPressed ? 0.13 : hovered ? 0.07 : 0)
        configuration.label
            .background {
                RoundedRectangle(cornerRadius:8).fill(tint.opacity(opacity))
                    .padding(.horizontal,horizontalInset).padding(.vertical,2)
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}
private struct AgentPicker: NSViewRepresentable {
    @Binding var selection: String

    final class Coordinator: NSObject {
        var selection: Binding<String>

        init(selection: Binding<String>) {
            self.selection = selection
        }

        @objc func select(_ sender: NSPopUpButton) {
            if let selected = sender.selectedItem?.representedObject as? String {
                selection.wrappedValue = selected
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.bezelStyle = .rounded
        button.target = context.coordinator
        button.action = #selector(Coordinator.select(_:))
        button.setAccessibilityLabel("目标 Agent")
        for tool in SetupTool.agents {
            button.addItem(withTitle: tool.title)
            button.lastItem?.representedObject = tool.rawValue
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        if let item = button.itemArray.first(where: { $0.representedObject as? String == selection }),
           button.selectedItem !== item {
            button.select(item)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: DeskModel
    private var section: PrefSection { model.settingsSection }
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginNotice = ""
    @State private var permissionTick = 0
    @State private var confirmingFolderReset = false
    @State private var checked: [String:String] = [:]
    @State private var accountState: [String:String] = [:]
    @State private var currentChecks: Set<String> = []
    @State private var configuringConnection = false
    var body: some View {
        HSplitView {
            if model.settingsSidebarVisible {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:8) {
                    if let image = OrbArtwork.image {
                        Image(nsImage:image).resizable().frame(width:22,height:22).accessibilityHidden(true)
                    }
                    Text("WeiSearch").font(.headline)
                }.padding(.horizontal,22).padding(.bottom,12)
                ForEach(PrefSection.allCases) { item in
                    Button { model.settingsSection = item } label: {
                        Label(item.rawValue,systemImage:item.icon)
                            .padding(.horizontal,23)
                            .frame(maxWidth:.infinity,minHeight:37,alignment:.leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SettingsRowStyle(selected:section == item,horizontalInset:10))
                    .accessibilityAddTraits(section == item ? .isSelected : [])
                    .help("打开"+item.rawValue+"设置")
                }
                Spacer()
            }.padding(.vertical,14).frame(minWidth:147,idealWidth:171,maxWidth:235,maxHeight:.infinity,alignment:.leading).background(.thinMaterial)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:17) {
                    Text(section.rawValue).font(.system(size:24,weight:.semibold))
                    switch section {
                    case .general:
                        group("启动与唤起") {
                            Toggle("登录 Mac 时启动 WeiSearch",isOn:Binding(get:{login},set:setLogin))
                            if !loginNotice.isEmpty { note(loginNotice) }
                            Divider()
                            SearchShortcutSetting(prefs: prefs, model: model)
                        }
                        group("悬浮球") {
                            Picker("贴靠位置",selection:$prefs.edge) {
                                ForEach(["自由贴边","左侧","右侧","上边","下边"],id:\.self) { Text($0).tag($0) }
                            }
                            note("拖动悬浮球可移动位置。点一下展开搜索，右键可打开系统设置。")
                        }
                        group("关于 WeiSearch") {
                            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                               let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                                LabeledContent("版本", value: "\(version)（构建 \(build)）")
                                    .textSelection(.enabled)
                            }
                        }
                    case .appearance:
                        group("玻璃浮窗") {
                            Picker("外观模式", selection: $prefs.appearance) {
                                ForEach(SearchAppearance.allCases) { mode in Text(mode.title).tag(mode) }
                            }.pickerStyle(.segmented)
                            Picker("主题色", selection: $prefs.theme) {
                                ForEach(SearchTheme.allCases) { theme in Text(theme.rawValue).tag(theme) }
                            }.pickerStyle(.segmented)
                            Divider()
                            LabeledContent("不透明度") {
                                HStack(spacing: 8) {
                                    Slider(value: $prefs.opacity, in: Preferences.opacityRange) { Text("浮窗不透明度") }
                                        .labelsHidden()
                                    Text("\(Int(prefs.opacity * 100))%").monospacedDigit()
                                        .foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
                                }.frame(maxWidth: 240)
                            }
                            appearancePreview
                        }
                        group("悬浮球") {
                            LabeledContent("大小") {
                                HStack(spacing: 8) {
                                    Slider(value: $prefs.orbSize, in: OrbSize.range, step: 1) {
                                        Text("悬浮球大小")
                                    }.labelsHidden()
                                    Text("\(Int(prefs.orbSize.rounded())) pt")
                                        .monospacedDigit().foregroundStyle(.secondary)
                                        .frame(width: 48, alignment: .trailing)
                                        .accessibilityHidden(true)
                                }.frame(maxWidth: 240)
                            }
                        }
                    case .search:
                        group("本机全局搜索") {
                            note("默认搜索 Spotlight 索引和可读取的本机文件。补充目录授权后，重启 WeiSearch 仍可使用。")
                            ForEach(prefs.folders,id:\.self) { path in
                                HStack {
                                    Image(systemName:"folder"); Text(path).lineLimit(2).truncationMode(.middle).help(path)
                                    Spacer(); Button { prefs.folders.removeAll { $0 == path }; prefs.folderBookmarks.removeValue(forKey:path) } label:{ Image(systemName:"minus.circle") }
                                        .buttonStyle(.plain).help("移出搜索范围").accessibilityLabel("移除 "+path)
                                }
                            }
                            HStack(spacing: 8) {
                                Button("授权补充目录…") { prefs.pickFolders() }.help("添加额外的本地搜索目录")
                                Button("重置目录授权…") { confirmingFolderReset = true }
                                    .disabled(prefs.folders.isEmpty && prefs.folderBookmarks.isEmpty)
                                    .help("清除 WeiSearch 保存的补充目录授权")
                            }
                            .alert("重置目录授权？", isPresented: $confirmingFolderReset) {
                                Button("取消", role: .cancel) {}
                                Button("重置授权", role: .destructive) { model.resetFolderAccess() }
                            } message: {
                                Text("WeiSearch 会清除保存的补充目录授权，恢复默认搜索范围。你可以随时重新授权。")
                            }
                        }
                        group("飞书云文档") {
                            Toggle("同时搜索当前飞书账号的云文档",isOn:$prefs.cloud)
                            tool("lark-cli")
                            HStack(spacing: 8) {
                                Button("连接飞书…") { setupConnection("lark-cli", using: model.repairLark) }
                                    .disabled(configuringConnection || model.recoveringCloud)
                                Button("检查账号与搜索权限") { checkAccount("lark-cli") }.help("检查飞书账号与搜索权限")
                            }
                            if let status=accountState["lark-cli"] {note(status)}
                            note("使用本机飞书 CLI 的用户身份；实际可搜索、可打开的文档取决于该账号权限。")
                        }
                    case .webSearch:
                        group("网页搜索") {
                            WebSearchSettingsHeader()
                            Divider()
                            ForEach(WebSearchProvider.allCases) { provider in
                                WebSearchSettingsRow(provider: provider, prefs: prefs)
                                if provider != WebSearchProvider.allCases.last { Divider() }
                            }
                            note("在搜索框右键地球选择已启用的供应商。")
                        }
                    case .agents:
                        group("提交任务") { agentSubmissionSettings }
                        group("命令行工具") {
                            ForEach(SetupTool.agents) { agent in tool(agent.rawValue) }
                        }
                    case .privacy:
                        group("系统权限") {
                            permission("麦克风",state:avState,route:"Privacy_Microphone")
                            Divider(); permission("语音识别",state:speechState,route:"Privacy_SpeechRecognition")
                            Button("刷新状态") { permissionTick += 1 }.help("刷新系统权限状态")
                        }.id(permissionTick)
                        note("使用麦克风按钮开始或结束语音输入。")
                    }
                }.padding(22).frame(maxWidth:.infinity,alignment:.leading)
            }.id(section).background(Color(nsColor:.windowBackgroundColor))
        }.frame(minWidth:620,minHeight:410)
        .searchAppearance(prefs.palette)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status == .enabled; permissionTick += 1
        }
    }
    private var agentSubmissionSettings: some View {
        let agent = prefs.agent
        let workPath = prefs.workURL.path
        let checking = accountState[agent] == "检查中…"

        return VStack(spacing: 8) {
            agentSettingRow("目标 Agent") {
                AgentPicker(selection: $prefs.agent).frame(width: 184)
            }

            Divider()

            agentSettingRow("模型") {
                TextField("使用 CLI 默认模型", text: Binding(
                    get: { prefs.models[agent] ?? "" },
                    set: { prefs.models[agent] = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                ))
                .id(agent)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("模型")
                .frame(width: 184)
            }

            Divider()

            agentSettingRow("连接") {
                HStack(spacing: 8) {
                    Button("配置…") { setupConnection(agent, using: model.repairAgent) }
                        .accessibilityLabel("配置 Agent")
                        .disabled(configuringConnection || model.recoveringCloud)
                    Button(checking ? "检查中…" : "检查登录") { checkAccount(agent) }
                        .disabled(checking || configuringConnection)
                }
                .controlSize(.small)
            }
            if let status = accountState[agent], !checking {
                note(status).frame(maxWidth: .infinity, alignment: .trailing)
            }

            Divider()

            agentSettingRow("工作目录") {
                HStack(spacing: 8) {
                    Text((workPath as NSString).abbreviatingWithTildeInPath)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(workPath)
                    Button("选择…") { prefs.pickWorkspace() }
                        .accessibilityLabel("选择工作目录")
                        .controlSize(.small)
                }
            }
            note("该目录用于 Agent 新会话。点击「创建并前往」会直接发送本次任务。")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func agentSettingRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).fixedSize()
            Spacer(minLength: 0)
            content()
        }.frame(minHeight: 28)
    }

    private var appearancePreview: some View {
        HStack(spacing: 12) {
            ThemedOrb(palette: prefs.palette, opacity: prefs.opacity)
                .frame(width: 38, height: 38)
            GlassPanel(prefs: prefs) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(prefs.color)
                    Text("搜索飞书与本地资料").font(.callout)
                    Spacer()
                    Image(systemName: "globe").foregroundStyle(prefs.color)
                }.padding(.horizontal, 13)
            }.frame(height: 42)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("预览：\(prefs.appearance.title)\(prefs.theme.rawValue)")
    }

    private var avState: String {
        switch AVCaptureDevice.authorizationStatus(for:.audio) { case .authorized:return "已允许"; case .notDetermined:return "尚未询问"; default:return "未允许" }
    }
    private var speechState: String {
        switch SFSpeechRecognizer.authorizationStatus() { case .authorized:return "已允许"; case .notDetermined:return "尚未询问"; default:return "未允许" }
    }
    private func permission(_ name:String,state:String,route:String) -> some View {
        Button {
            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?"+route) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing:9) {
                Text(name)
                Spacer()
                Text(state).font(.caption).foregroundStyle(.secondary)
                Text("打开").padding(.horizontal,10).padding(.vertical,3)
                    .background(.quaternary,in:RoundedRectangle(cornerRadius:6))
            }
            .padding(.horizontal,5).frame(maxWidth:.infinity,minHeight:30).contentShape(Rectangle())
        }.buttonStyle(SettingsRowStyle())
            .accessibilityLabel("打开"+name+"系统权限").accessibilityValue(state)
            .help("打开"+name+"系统权限")
    }
    private func group<C:View>(_ name:String,@ViewBuilder _ content:()->C) -> some View {
        VStack(alignment:.leading,spacing:8) { Text(name).font(.headline)
            VStack(alignment:.leading,spacing:12,content:content).padding(14).frame(maxWidth:.infinity,alignment:.leading)
                .background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:12))
        }
    }
    private func note(_ text:String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    private func tool(_ name:String) -> some View {
        let path=prefs.executable(name)
        return VStack(alignment:.leading,spacing:5) {
            HStack { Text(name).font(.body.monospaced()); Spacer()
                if prefs.toolPaths[name] != nil { Button("自动查找") { prefs.toolPaths[name]=nil;checked[name]=nil }.help("自动查找命令行工具") }
                Button(currentChecks.contains(name) ? "检查中…" : "检查 CLI") { check(name,path) }.disabled(currentChecks.contains(name)).help("检查 "+name+" 是否可用")
            }
            note(path.isEmpty ? "未找到可执行文件" : path)
            if let value=checked[name] { note(value) }
        }
    }
    private func check(_ name:String,_ path:String) {
        guard !path.isEmpty else {checked[name]="未找到 CLI";return}
        currentChecks.insert(name)
        Task {
            let result = try? await SetupCLI.run(path,["--version"],seconds:8,mergeErrors:true)
            currentChecks.remove(name)
            checked[name] = result?.status == 0
                ? String((result?.output ?? "").prefix(160)).trimmingCharacters(in:.whitespacesAndNewlines)
                : "CLI 无法运行"
        }
    }
    private func setupConnection(_ name: String, using setup: @escaping () async -> Bool) {
        configuringConnection = true
        Task {
            defer { configuringConnection = false }
            let connected = await setup()
            let target = name == "lark-cli" ? name : prefs.agent
            accountState[target] = connected ? "已连接" : "尚未完成配置"
        }
    }

    private func checkAccount(_ name:String) {
        let path=prefs.executable(name)
        accountState[name]="检查中…"
        Task { accountState[name]=await ConnectionCheck.account(name:name,path:path,profile:prefs.larkProfile) }
    }
    private func setLogin(_ enable:Bool) {
        do {
            if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            let status=SMAppService.mainApp.status
            login=status == .enabled
            loginNotice=status == .requiresApproval ? "请在 macOS「登录项与扩展」中允许 WeiSearch。" : ""
        } catch {loginNotice=error.localizedDescription;login=SMAppService.mainApp.status == .enabled}
    }
}
