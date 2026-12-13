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
        case confirm(SetupTool, String)

        var id: String {
            switch self {
            case .install(let tool): return "install-" + tool.rawValue
            case .confirm(let tool, _): return "confirm-" + tool.rawValue
            }
        }
    }

    private var busy: Bool { setup.scanning || setup.connecting || working != nil }

    private var summary: String {
        if setup.connecting { return "等待飞书连接完成…" }
        if setup.scanning { return "正在检查本机 Agent…" }
        if prefs.hasSelectedAgent { return "当前选择 · " + SetupTool.title(for: prefs.agent) }
        let count = SetupTool.agents.filter { setup.tools[$0]?.runnable == true }.count
        return count > 0 ? "找到 \(count) 个可运行的 Agent" : "选择一个 Agent 安装"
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
            case .confirm(let tool, let path):
                return Alert(title: Text("使用 \(tool.title)？"),
                             message: Text("WeiSearch 无法自动验证账号和模型。请确认已在终端完成配置。选择后不会自动发送任务。"),
                             primaryButton: .default(Text("已配置，使用")) {
                                 guard !busy, let state = setup.tools[tool], state.runnable, state.path == path,
                                       state.login == nil else { return }
                                 prefs.confirmedAgentPaths[tool.rawValue] = path
                                 use(tool)
                             },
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
            if working == tool {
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
        if !state.runnable {
            if tool == .codebuddy && FirstRunSetup.workBuddyDesktopOnly {
                return "发现 WorkBuddy 桌面版，需安装独立命令行工具"
            }
            return state.path.isEmpty ? "未安装" : "当前版本无法运行，需重新安装"
        }
        if state.login == true { return tool == .opencode ? "已发现凭据，未验证模型" : "已登录" }
        if state.login == false { return "待登录" }
        if setup.agentReady(tool) { return "已手动确认，未验证账号" }
        return tool == .codebuddy ? "待确认 · 在终端输入 /login 登录" : "登录状态待确认"
    }

    @ViewBuilder
    private func actions(_ tool: SetupTool, _ state: FirstRunSetup.ToolState, selected: Bool) -> some View {
        if setup.needsInstallVerification(tool) {
            Button("重新校验") { install(tool) }.accessibilityLabel("重新校验 \(tool.title)")
        } else if !state.runnable {
            Button("安装…") { request = .install(tool) }.accessibilityLabel("安装 \(tool.title)")
        } else if setup.agentReady(tool) {
            if selected && onUse == nil {
                Text("已选用").font(.callout).foregroundStyle(.secondary)
            } else {
                Button("使用") { use(tool) }.accessibilityLabel("使用 \(tool.title)")
            }
        } else if state.login == nil && [.codebuddy, .opencode].contains(tool) {
            Button("去配置") { login(tool) }.accessibilityLabel("配置 \(tool.title)")
            Button("确认使用…") { request = .confirm(tool, state.path) }
                .accessibilityLabel("确认使用 \(tool.title)")
        } else {
            Button("登录") { login(tool) }.accessibilityLabel("登录 \(tool.title)")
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
