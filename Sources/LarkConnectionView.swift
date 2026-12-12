import SwiftUI
import AppKit

@MainActor final class LarkFlow: ObservableObject {
    enum Operation { case check, install, authorize, use }
    @Published var operation: Operation?
    @Published var message = ""
    @Published var accepted = false
    @Published var attempted = false
    private var work: Task<Void,Never>?
    private var restarting: Task<Void,Never>?

    func run(_ op:Operation, setup:FirstRunSetup, reauthorize:Bool = false,
             onUse:@escaping () -> Void = {}) {
        guard operation == nil, !setup.connecting else { return }
        message = ""
        accepted = false
        operation = op
        let create = setup.lark == .unconfigured && setup.larkProfiles.isEmpty && setup.prefs.larkProfile.isEmpty
        work = Task {
            defer { operation = nil; work = nil; attempted = true }
            switch op {
            case .check, .use:
                await setup.refreshLark()
            case .install:
                if await setup.install(.lark) {
                    await setup.refreshLark()
                } else { message = setup.note }
            case .authorize:
                let done = await setup.connect(createApp:create,reauthorize:reauthorize)
                guard !Task.isCancelled else { message = "已取消。需要时可重新获取二维码。"; return }
                message = setup.note
                if !done { return }
            }
            guard !Task.isCancelled else { return }
            if op == .use || op == .authorize {
                if setup.lark == .ready {
                    accepted = true
                    message = "已验证文档搜索和正文读取权限。"
                    onUse()
                } else if op == .use { message = "账号状态已变化，请按提示继续。" }
            }
        }
    }
    func cancel(_ setup: FirstRunSetup) {
        restarting?.cancel()
        restarting = nil
        work?.cancel()
        if operation == .authorize { setup.cancel() }
    }
    func refreshCode(_ setup:FirstRunSetup, onUse:@escaping ()->Void) {
        guard operation == .authorize else { return }
        let earlier = work
        cancel(setup)
        restarting = Task {
            await earlier?.value
            guard !Task.isCancelled else { return }
            restarting = nil
            run(.authorize, setup:setup, reauthorize:true, onUse:onUse)
        }
    }
}

struct LarkConnectionView: View {
    @ObservedObject var setup:FirstRunSetup
    @ObservedObject var prefs:Preferences
    @ObservedObject var flow: LarkFlow
    var onUse: (() -> Void)? = nil
    private var inSettings:Bool { onUse == nil }
    private func use() {
        if let onUse { onUse() }
        else { prefs.cloud = true }
    }
    private func hints(_ text:String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    private func action(_ title:String, _ op:LarkFlow.Operation) -> some View {
        Button(title) { flow.run(op,setup:setup,onUse:use) }.buttonStyle(.borderedProminent)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            if let op = flow.operation {
                if op == .authorize { authorization }
                else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(op == .install ? "正在安装并校验飞书 CLI…" : "正在检查飞书账号和权限…")
                    }
                    if op == .install { hints("完成后继续配置飞书，已有的全局安装不会被覆盖。") }
                }
            } else if setup.connecting {
                hints("已有飞书授权窗口，请在原窗口继续。")
            } else if flow.attempted {
                if !setup.larkProfiles.isEmpty || !prefs.larkProfile.isEmpty {
                    Picker("飞书应用",selection:Binding(get:{prefs.larkProfile},set:{ name in
                        if prefs.larkProfile != name { prefs.cloud = false }
                        prefs.larkProfile = name
                        flow.accepted = false
                        flow.run(.check,setup:setup)
                    })) {
                        Text("跟随飞书 CLI 当前配置").tag("")
                        if !prefs.larkProfile.isEmpty && !setup.larkProfiles.contains(prefs.larkProfile) {
                            Text(prefs.larkProfile + "（待检测）").tag(prefs.larkProfile)
                        }
                        ForEach(setup.larkProfiles,id:\.self) { Text($0).tag($0) }
                    }
                }
                content
                if !flow.message.isEmpty { hints(flow.message) }
                if inSettings && setup.lark == .ready {
                    Toggle("以后同时搜索飞书云文档",isOn:$prefs.cloud)
                } else if inSettings && prefs.cloud {
                    Button("暂停搜索飞书") { prefs.cloud = false }
                }
                if setup.lark != .unavailable {
                    Button("重新检测") { flow.run(.check,setup:setup) }.buttonStyle(.link)
                }
            } else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth:.infinity, alignment:.leading)
        .onAppear { flow.run(.check,setup:setup) }
        .onDisappear { flow.cancel(setup) }
        .onChange(of:setup.connecting) { _, busy in
            if !busy && !flow.attempted && flow.operation == nil { flow.run(.check,setup:setup) }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { event in
            if let win = event.object as? NSWindow, win.title == "系统设置" && inSettings { flow.cancel(setup) }
        }
    }
    @ViewBuilder private var content:some View {
        switch setup.lark {
        case nil:
            let outdated = !(setup.tools[.lark]?.path ?? "").isEmpty
            Text(outdated ? "当前飞书 CLI 无法完成授权" : "需要安装飞书搜索组件").font(.headline)
            hints("将新版飞书 CLI 安装到 WeiSearch 的用户目录。安装后会检测已有配置，不会自动创建飞书应用。")
            action(setup.needsInstallVerification(.lark) ? "重新校验" : (outdated ? "安装新版飞书 CLI" : "安装飞书 CLI"),.install)
        case .unconfigured:
            if setup.larkProfiles.isEmpty && prefs.larkProfile.isEmpty {
                Text("第 1 步，共 2 步　创建飞书应用").font(.headline)
                hints("未发现可复用的飞书应用。点击后，使用飞书扫码，在官方页面确认创建应用。所在组织可能需要管理员审批。")
                hints("完成后需再扫码授权文档。已有组织应用请先由管理员接入飞书 CLI，再重新检测。")
                action("获取应用配置二维码",.authorize)
            } else {
                hints("当前配置不可用。请切换到可用的飞书应用，或在飞书 CLI 中检查配置。")
                if !prefs.larkProfile.isEmpty {
                    Button("使用当前默认配置") { prefs.larkProfile = ""; flow.run(.check,setup:setup) }
                }
            }
        case .ready:
            let label = setup.accountLabel.isEmpty ? "当前飞书账号" : setup.accountLabel
            Label(label + " · 已验证",systemImage:"checkmark.circle.fill").font(.headline)
            hints("可以搜索该账号有权查看的文档，并读取正文片段。")
            if !prefs.cloud || !inSettings { action(inSettings ? "使用此账号" : "使用此账号并搜索",.use) }
            Button("重新扫码授权…") { flow.run(.authorize,setup:setup,reauthorize:true,onUse:use) }
        case .login:
            Label("飞书应用已配置",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
            Text("第 2 步，共 2 步　授权飞书文档").font(.headline)
            hints("使用同一组织的飞书扫码，确认文档搜索和正文只读权限。无需再次创建应用。")
            action("扫码授权",.authorize)
        case .missing(let missing):
            let items = missing.map { $0 == "search:docs:read" ? "搜索云文档" : "读取文档正文" }
            Text("需要补充权限").font(.headline)
            hints("仅补充“" + items.joined(separator:"”和“") + "”。组织如有限制，请联系管理员。")
            action("补充只读权限",.authorize)
        case .unavailable:
            Text("暂时无法确认飞书状态").font(.headline)
            hints("请检查网络和当前飞书应用配置，或联系组织管理员。仍可继续搜索本机文件。")
            action("重新检测",.check)
            Button("安装新版飞书 CLI") { flow.run(.install,setup:setup) }
        }
    }
    @ViewBuilder private var authorization:some View {
        let configuring = setup.larkStep == .application
        if setup.larkStep == .documents {
            HStack(spacing:5) {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                Text("应用已配置").font(.callout.weight(.medium))
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                Text("第 2 步，共 2 步　授权飞书文档").font(.headline)
            }
        } else {
            Text(configuring ? "第 1 步，共 2 步　创建飞书应用" : "正在检查飞书配置").font(.headline)
        }
        hints(setup.note)
        HStack(alignment:.center,spacing:16) {
            if let qr = setup.qr {
                Image(nsImage:qr).interpolation(.none).resizable().frame(width:166,height:166)
                    .padding(7).background(.white,in:RoundedRectangle(cornerRadius:9))
                    .accessibilityLabel(configuring ? "飞书应用配置二维码" : "飞书文档授权二维码")
            } else if setup.link == nil { ProgressView().controlSize(.small) }
            VStack(alignment:.leading,spacing:9) {
                if let link = setup.link, let url = URL(string:link) {
                    Link("打开飞书官方页面",destination:url)
                    if let host = url.host { Text(host).font(.caption).foregroundStyle(.secondary) }
                    if let expiry = setup.larkExpiry {
                        TimelineView(.periodic(from:.now,by:1)) { context in
                            let left = max(0, Int(expiry.timeIntervalSince(context.date)))
                            Text(left > 0 ? String(format:"剩余 %d:%02d",left/60,left%60) : "请刷新二维码").monospacedDigit().font(.caption)
                        }
                    }
                    Button("刷新二维码") { flow.refreshCode(setup,onUse:use) }.buttonStyle(.link)
                }
                Button("取消") { flow.cancel(setup) }
            }
        }
        hints(configuring ? "确认创建后，这里会换成第二个码。请再扫一次，授权文档访问。" : "确认后会自动检查权限。如果需要审批，可以稍后回来继续。")
    }
}
