import AppKit
import SwiftUI

@MainActor final class Preflight {
    let setup: FirstRunSetup
    private(set) var repairing = false
    private var configuringAgent = false

    init(prefs: Preferences) { setup = FirstRunSetup(prefs:prefs) }

    func completeInitialization() async {
        await setup.scan(verifyLark: false)
        _ = await ensureAgent()
        guard !Task.isCancelled else { return }
        _ = await ensureLark(verifyLark: false)
    }

    func reconnectAgent() async -> Bool {
        guard !repairing, !configuringAgent else { return false }
        configuringAgent = true
        defer { configuringAgent = false }
        await setup.scan(verifyLark: false)
        return await ensureAgent()
    }

    func reconnectLark() async -> Bool {
        guard !repairing, !configuringAgent else { return false }
        repairing = true
        defer { repairing = false }
        await setup.refreshLark()
        return await ensureLark()
    }

    func cancel() { setup.cancel() }

    private func question(_ title:String,_ detail:String,_ buttons:[String], accessory:NSView? = nil, activate:Bool = true) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for text in buttons { alert.addButton(withTitle:text) }
        alert.accessoryView = accessory
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        if activate && !NSApp.isActive { NSApp.activate() }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private func ensureAgent() async -> Bool {
        while !Task.isCancelled {
            let desired = SetupTool(rawValue:setup.prefs.agent).flatMap { $0 == .lark ? nil : $0 } ?? .codex
            if setup.agentReady(desired) { return true }
            let choices = [desired] + SetupTool.agents.filter { $0 != desired }
            if let ready = choices.first(where: { setup.agentReady($0) }) {
                setup.prefs.agent = ready.rawValue
                return true
            }
            let available = choices.filter { setup.tools[$0]?.runnable == true }
            let menu = NSPopUpButton(frame:NSRect(x:0,y:0,width:235,height:27))
            let ordered = available + choices.filter { !available.contains($0) }
            menu.addItems(withTitles:ordered.map(\.title))
            menu.setAccessibilityLabel("选择需要准备的 Agent")
            let needsInstall = available.isEmpty
            let action = needsInstall
                ? question("安装一个 Agent","未找到可用的 Agent。请选择要安装的工具。WeiSearch 会下载安装并自动校验。",["安装","稍后设置"],accessory:menu)
                : question("准备一个 Agent","已检测到本机工具。请选择要登录或配置的 Agent。",["继续","稍后设置"],accessory:menu)
            guard action == 0, ordered.indices.contains(menu.indexOfSelectedItem) else { return false }
            let tool = ordered[menu.indexOfSelectedItem]
            setup.prefs.agent = tool.rawValue
            if setup.tools[tool]?.runnable != true {
                guard await install(tool,verifyLark:false,approved:needsInstall) else { return false }
            }
            if await finishAgentLogin(tool) { return true }
        }
        return false
    }

    private func finishAgentLogin(_ tool: SetupTool) async -> Bool {
        while !Task.isCancelled {
            if setup.agentReady(tool) { return true }
            let action = question("完成 \(tool.title) 登录",
                "\(tool.title) 已可运行。请完成登录或模型配置，再回来校验。", ["打开终端", "重新校验", "返回"])
            guard action == 0 || action == 1 else { return false }
            if action == 0 {
                guard await setup.login(tool) else {
                    guard question("无法打开终端", setup.note, ["重试", "返回"]) == 0 else { return false }
                    continue
                }
                let confirmed = question("等待 \(tool.title)", "在终端完成配置后再继续。",
                                         ["已配置，重新校验", "返回"], activate: false) == 0
                guard confirmed else { return false }
                if [.codebuddy, .opencode].contains(tool), setup.tools[tool]?.login == nil,
                   let path = setup.tools[tool]?.path {
                    setup.prefs.confirmedAgentPaths[tool.rawValue] = path
                }
            }
            await setup.refreshAgentLogin(tool)
        }
        return false
    }

    private func install(_ tool:SetupTool,verifyLark:Bool,approved:Bool = false) async -> Bool {
        guard approved || question("安装 \(tool.title)？",
            "WeiSearch 会从官方 npm 软件包下载并安装到你的账户，完成后自动校验。",["安装","不安装"]) == 0 else { return false }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:380,height:112),styleMask:[.titled],backing:.buffered,defer:false)
        window.title = "安装 \(tool.title)"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace,.auxiliary]
        window.contentView = NSHostingView(rootView: HStack(spacing:14) {
            ProgressView().controlSize(.small)
            Text("正在安装并校验 \(tool.title)…")
        }.frame(width:380,height:112))
        window.center()
        while !Task.isCancelled {
            window.makeKeyAndOrderFront(nil)
            let installed = await setup.install(tool, verifyLark: verifyLark)
            window.orderOut(nil)
            if installed { return true }
            let pending = setup.needsInstallVerification(tool)
            let title = pending ? "无法运行 \(tool.title)" : "无法安装 \(tool.title)"
            let retry = pending ? "重新校验" : "重试安装"
            guard question(title, setup.note, [retry, "稍后设置"]) == 0 else {
                return false
            }
        }
        return false
    }

    private func ensureLark(verifyLark:Bool = true) async -> Bool {
        while !Task.isCancelled {
            guard setup.tools[.lark]?.runnable == true else {
                if await install(.lark,verifyLark:verifyLark) { continue }
                return false
            }
            switch setup.lark {
            case .ready:
                return true
            case .unavailable, nil:
                guard question("无法校验飞书","请检查网络、飞书 CLI 和组织访问设置。",["重新校验",repairing ? "取消" : "稍后连接"]) == 0 else { return false }
                await setup.refreshLark(verify: verifyLark)
            default:
                guard question("授权飞书文档搜索","使用官方授权页确认文档搜索和正文读取权限。",["开始授权",repairing ? "取消" : "稍后连接"]) == 0 else { return false }
                if await showAuthorization() { return true }
                if setup.note == "已取消本次连接。" { return false }
                guard question("飞书授权未完成",setup.note,["重新校验",repairing ? "取消" : "稍后连接"]) == 0 else { return false }
                await setup.refreshLark(verify: verifyLark)
            }
        }
        return false
    }

    private func showAuthorization() async -> Bool {
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:420,height:310),styleMask:[.titled],
                              backing:.buffered,defer:false)
        window.title = "授权飞书"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace,.auxiliary]
        window.contentView = NSHostingView(rootView:AuthorizationPrompt(setup:setup))
        window.center()
        if !NSApp.isActive { NSApp.activate() }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        let ready = await setup.connect()
        window.orderOut(nil)
        return ready
    }
}

private struct AuthorizationPrompt: View {
    @ObservedObject var setup: FirstRunSetup

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("连接飞书").font(.headline)
            Text(setup.note).foregroundStyle(.secondary)
            HStack(spacing:14) {
                if let qr = setup.qr {
                    Image(nsImage:qr).interpolation(.none).resizable().frame(width:135,height:135)
                        .accessibilityLabel("飞书授权二维码")
                } else { ProgressView().controlSize(.small) }
                if let link = setup.link, let url = URL(string:link) {
                    Link("打开官方授权页",destination:url)
                }
            }.frame(maxWidth:.infinity,minHeight:135,alignment:.leading)
            HStack {
                Spacer()
                Button("取消授权") { setup.cancel() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width:420,height:295)
    }
}
