import AppKit
import SwiftUI

/// Discovery and sign-in never change the recipient of a task.
struct AgentConnectionView: View {
    @ObservedObject var setup: FirstRunSetup
    @ObservedObject var prefs: Preferences
    var onUse: (() -> Void)? = nil

    @State private var working: SetupTool?
    @State private var progress = ""
    @State private var waitingForLogin: SetupTool?
    @State private var notice = ""
    @State private var request: Request?

    private enum Request: Identifiable {
        case install(SetupTool)
        case test(SetupTool)

        var id: String {
            switch self {
            case .install(let tool): return "install-" + tool.rawValue
            case .test(let tool): return "test-" + tool.rawValue
            }
        }
    }

    private var busy: Bool { setup.scanning || setup.connecting || setup.testing != nil || working != nil }

    private var summary: String {
        if setup.connecting { return "等待飞书连接完成…" }
        if setup.scanning { return "正在检查本机 Agent…" }
        if let testing = setup.testing { return "正在测试 " + testing.title }
        if prefs.hasSelectedAgent { return "当前选择 · " + SetupTool.title(for: prefs.agent) }
        let count = SetupTool.agents.filter { setup.tools[$0]?.runnable == true }.count
        return count > 0 ? "找到 \(count) 个兼容的 CLI" : "选择一个 Agent 安装"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if setup.scanning { ProgressView().controlSize(.small) }
                Text(summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("重新检测") { scan() }
                    .controlSize(.small)
                    .disabled(busy)
                    .help("检查本机 Agent 和登录状态")
            }
            .padding(.bottom, 6)
            ForEach(SetupTool.agents) { tool in
                if tool != SetupTool.agents.first { Divider() }
                row(tool)
            }
            if !notice.isEmpty {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .onAppear { scan() }
        .onChange(of: setup.scanning) { _, scanning in
            if !scanning && SetupTool.agents.contains(where: { setup.tools[$0] == nil }) { scan() }
        }
        .onChange(of: setup.connecting) { _, connecting in
            if !connecting && SetupTool.agents.contains(where: { setup.tools[$0] == nil }) { scan() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard let tool = waitingForLogin, !busy else { return }
            checkLogin(tool)
        }
        .alert(item: $request) { request in
            switch request {
            case .install(let tool):
                return Alert(title: Text("安装 \(tool.title)？"),
                             message: Text("从 npm 下载 \(tool.package)，安装到当前用户的 WeiSearch 工具目录。完成后会自动检查。"),
                             primaryButton: .default(Text("安装")) { install(tool) },
                             secondaryButton: .cancel(Text("取消")))
            case .test(let tool):
                let model = prefs.models[tool.rawValue] ?? ""
                let target = model.isEmpty ? "CLI 当前默认模型" : model
                return Alert(title: Text("测试 \(tool.title) 连接？"),
                             message: Text("将向 \(target) 发送一条随机测试短句，可能消耗少量额度。不会附带任务或搜索资料。收到正确回复后再选择是否使用。"),
                             primaryButton: .default(Text("开始测试")) { test(tool) },
                             secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func row(_ tool: SetupTool) -> some View {
        let state = setup.tools[tool]
        let selected = prefs.hasSelectedAgent && prefs.agent == tool.rawValue
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(tool.title).fontWeight(.medium)
                    if selected {
                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            .accessibilityLabel("当前选择")
                    }
                }
                Text(status(tool, state)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if setup.testing == tool {
                ProgressView().controlSize(.small)
                Button("停止测试") { setup.stopTest() }.controlSize(.small)
            } else if working == tool {
                ProgressView().controlSize(.small)
            } else if let state {
                actions(tool, state, selected: selected)
                    .controlSize(.small)
                    .disabled(busy)
            }
        }
        .padding(.vertical, 8)
    }

    private func status(_ tool: SetupTool, _ state: FirstRunSetup.ToolState?) -> String {
        if working == tool { return progress }
        guard let state else { return "待检测" }
        if setup.needsInstallVerification(tool) { return "已下载，待校验" }
        if setup.testing == tool { return "等待模型回复…" }
        if !state.runnable {
            if state.path.isEmpty { return "未安装" }
            return tool == .opencode ? "需安装兼容的 2.x 版本" : "当前版本不兼容，请安装新版"
        }
        if setup.agentReady(tool) { return "上次连接测试通过" }
        if tool == .opencode { return "可直接测试，也可先配置服务商" }
        if state.login == true { return "已登录，待测试" }
        return state.login == false ? "待登录" : "暂时无法确认登录状态"
    }

    @ViewBuilder
    private func actions(_ tool: SetupTool, _ state: FirstRunSetup.ToolState, selected: Bool) -> some View {
        if setup.needsInstallVerification(tool) {
            Button("重新校验") { install(tool) }.accessibilityLabel("重新校验 \(tool.title)")
        } else if !state.runnable {
            Button("安装…") { request = .install(tool) }.accessibilityLabel("安装 \(tool.title)")
        } else if tool != .opencode && state.login != true {
            Button("登录") { login(tool) }.accessibilityLabel("登录 \(tool.title)")
        } else {
            let ready = setup.agentReady(tool)
            if !ready {
                Button(tool == .opencode ? "配置服务" : "重新登录") { login(tool) }
                    .accessibilityLabel("配置 \(tool.title)")
            }
            Button(ready ? "重测" : "测试连接") { request = .test(tool) }
                .accessibilityLabel("测试 \(tool.title) 连接")
            if ready && (!selected || onUse != nil) {
                Button(selected ? "返回任务" : "使用") { use(tool) }.accessibilityLabel("使用 \(tool.title)")
            }
        }
    }

    private func test(_ tool: SetupTool) {
        guard !busy else { return }
        notice = ""
        waitingForLogin = nil
        Task {
            _ = await setup.testConnection(tool)
            notice = setup.note
        }
    }

    private func scan() {
        guard !busy else { return }
        notice = ""
        Task { await setup.scan(verifyLark: false, agentsOnly: true) }
    }

    private func use(_ tool: SetupTool) {
        guard !busy, setup.agentReady(tool) else { return }
        waitingForLogin = nil
        notice = ""
        prefs.agent = tool.rawValue
        onUse?()
    }

    private func install(_ tool: SetupTool) {
        guard !busy else { return }
        working = tool
        progress = setup.needsInstallVerification(tool) ? "正在校验…" : "正在安装并校验…"
        notice = ""
        Task {
            defer { working = nil }
            if !(await setup.install(tool, verifyLark: false)) { notice = setup.note }
        }
    }

    private func login(_ tool: SetupTool) {
        guard !busy else { return }
        working = tool
        progress = "正在打开终端…"
        notice = ""
        Task {
            defer { working = nil }
            if await setup.login(tool) {
                waitingForLogin = tool
                notice = "在终端完成 \(tool.title) 配置后，切回 WeiSearch 将自动检查。"
            } else {
                waitingForLogin = nil
                notice = setup.note
            }
        }
    }

    private func checkLogin(_ tool: SetupTool) {
        working = tool
        progress = "正在检查登录状态…"
        notice = ""
        waitingForLogin = nil
        Task {
            defer { working = nil }
            await setup.refreshAgentLogin(tool)
        }
    }
}
