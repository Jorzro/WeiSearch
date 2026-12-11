import AppKit
import SwiftUI
import WebKit

struct WebSearchButton: View {
    @ObservedObject var model: DeskModel
    @ObservedObject var prefs: Preferences

    var body: some View {
        Control(model: model, prefs: prefs)
            .frame(width: 27, height: 28)
            .background(model.webSearchEnabled ? prefs.palette.selected : prefs.palette.control,
                        in: RoundedRectangle(cornerRadius: 7))
            .buttonHint("网络搜索")
    }

    private struct Control: NSViewRepresentable {
        let model: DeskModel
        let prefs: Preferences
        @MainActor final class Coordinator: NSObject, NSMenuDelegate {
            weak var model: DeskModel?

            @objc func toggle() { model?.webSearchEnabled.toggle() }

            @objc func selectProvider(_ sender: NSMenuItem) {
                guard let value = sender.representedObject as? String,
                      let provider = WebSearchProvider(rawValue: value) else { return }
                model?.prefs.webProvider = provider
            }

            @objc func openSettings() {
                DispatchQueue.main.async { [weak model] in model?.showWebSettings() }
            }

            func menuNeedsUpdate(_ menu: NSMenu) {
                guard let model else { return }
                menu.removeAllItems()
                for provider in WebSearchProvider.allCases where model.prefs.webProviders.contains(provider) {
                    let item = NSMenuItem(title: provider.title, action: #selector(selectProvider(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = provider.rawValue
                    item.state = model.selectedWebProvider == provider ? .on : .off
                    menu.addItem(item)
                }
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                let settings = NSMenuItem(title: "搜索引擎设置…", action: #selector(openSettings), keyEquivalent: "")
                settings.target = self
                menu.addItem(settings)
            }

            func menuWillOpen(_ menu: NSMenu) { model?.webProviderMenuOpen = true }

            func menuDidClose(_ menu: NSMenu) {
                // Let AppKit finish dispatching the menu's selection click before the bar can hide.
                DispatchQueue.main.async { [weak model] in model?.webProviderMenuOpen = false }
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.toggle))
            button.setButtonType(.toggle)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("网络搜索")
            let menu = NSMenu(title: "搜索供应商")
            menu.autoenablesItems = false
            menu.delegate = context.coordinator
            button.menu = menu
            return button
        }

        func updateNSView(_ button: NSButton, context: Context) {
            let owner = context.coordinator
            owner.model = model
            button.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "网络搜索")
            button.state = model.webSearchEnabled ? .on : .off
            button.contentTintColor = NSColor(model.webSearchEnabled ? prefs.color : prefs.palette.ink)
            button.setAccessibilityValue(model.webSearchEnabled ? "开启" : "关闭")
        }
    }
}

private struct WebSearchSettingsColumns<Provider: View, Key: View, Action: View, Enabled: View>: View {
    @ViewBuilder var provider: () -> Provider
    @ViewBuilder var key: () -> Key
    @ViewBuilder var action: () -> Action
    @ViewBuilder var enabled: () -> Enabled

    var body: some View {
        HStack(spacing: 10) {
            provider().frame(maxWidth: .infinity, alignment: .leading)
            key().frame(minWidth: 125, idealWidth: 165, maxWidth: 210, alignment: .leading)
            action().frame(width: 44)
            enabled().frame(width: 58)
        }
    }
}

struct WebSearchSettingsHeader: View {
    var body: some View {
        WebSearchSettingsColumns {
            Text("供应商")
        } key: {
            Text("API Key")
        } action: {
            Color.clear.frame(height: 0).accessibilityHidden(true)
        } enabled: {
            Text("关闭/启用").fixedSize()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct WebSearchSettingsRow: View {
    let provider: WebSearchProvider
    @ObservedObject var prefs: Preferences
    @State private var draft = ""
    @State private var hasKey = false
    @State private var usesSessionKey = false
    @State private var usesDeviceStorage = false
    @State private var revealedKey: String?
    @State private var revealing = false
    @State private var editing = false
    @State private var needsReplacement = false
    @State private var problem: String?
    @State private var testStatus: String?
    @State private var testTask: Task<Void, Never>?
    @State private var saveFailed = false
    @State private var hoveringProvider = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            WebSearchSettingsColumns {
                HStack(spacing: 1) {
                    Text(provider.title)
                        .lineLimit(1)
                        .help(provider.title)
                    Link(destination: provider.apiKeyURL) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(hoveringProvider ? Color.primary : Color.secondary)
                            .padding(.top, 4)
                            .frame(width: 24, height: 24, alignment: .topLeading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("获取 API Key")
                    .accessibilityLabel("获取 \(provider.title) API Key")
                }
                .onHover { hoveringProvider = $0 }
            } key: {
                keyField
            } action: {
                if hasKey {
                    Button("编辑", action: edit)
                        .accessibilityLabel("编辑 " + provider.title + " API Key")
                } else if !draft.isEmpty {
                    Button("保存", action: save)
                        .accessibilityLabel("保存 " + provider.title + " API Key")
                } else {
                    Color.clear.frame(height: 0).accessibilityHidden(true)
                }
            } enabled: {
                Toggle(isOn: Binding(
                    get: { prefs.webProviders.contains(provider) },
                    set: { enabled in
                        if enabled { prefs.webProviders.insert(provider) }
                        else { prefs.webProviders.remove(provider) }
                    }
                )) { Text(provider.title + "启用") }
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if saveFailed {
                HStack {
                    Text("无法加密保存 API Key。").foregroundStyle(.red)
                    Button("仅本次使用", action: useForSession)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.caption)
            } else if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            } else if let testStatus {
                Text(testStatus).font(.caption).foregroundStyle(.secondary)
            } else if usesSessionKey {
                Text("仅本次运行有效").font(.caption).foregroundStyle(.secondary)
            } else if usesDeviceStorage {
                Text("已加密保存在本机").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: refreshKeyState)
        .onDisappear(perform: cancelTest)
        .sheet(isPresented: $editing, onDismiss: {
            draft = ""
            refreshKeyState()
        }) {
            WebSearchKeyEditor(provider: provider, draft: $draft, needsReplacement: $needsReplacement)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in revealedKey = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealedKey = nil }
    }

    @ViewBuilder private var keyField: some View {
        if hasKey {
            HStack(spacing: 4) {
                Group {
                    if let revealedKey {
                        ScrollView(.horizontal) {
                            Text(revealedKey).fixedSize(horizontal: true, vertical: false).textSelection(.enabled)
                        }
                        .scrollIndicators(.hidden)
                    } else {
                        Text("••••••••••")
                    }
                }
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(provider.title + " API Key")
                    .accessibilityValue(revealedKey ?? "已隐藏")
                    .privacySensitive()
                WebSearchKeyEye(provider: provider, revealed: revealedKey != nil, action: toggleReveal)
                Button(testTask == nil ? "测试" : "测试中…", action: testSearch)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(testTask != nil)
                    .help("用已保存的 Key 搜索一次公开关键词，可能消耗一次搜索额度")
                    .accessibilityLabel("测试 " + provider.title + " 网页搜索")
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
        } else {
            SecureField("输入 API Key", text: $draft)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(provider.title + " API Key")
                .onSubmit(save)
        }
    }

    private func toggleReveal() {
        if revealedKey != nil {
            revealedKey = nil
            return
        }
        guard !revealing else { return }
        if case .failure(.deviceMigrationRequired) = WebSearchCredentials.keyWithoutPrompt(for: provider) {
            revealing = true
            Task {
                defer { revealing = false }
                if await WebSearchCredentials.migrateDeviceKey(for: provider), NSApp.isActive {
                    revealedKey = readKey()
                }
            }
            return
        }
        guard let key = readKey(), NSApp.isActive else { return }
        revealedKey = key
    }

    private func edit() {
        cancelTest()
        testStatus = nil
        revealedKey = nil
        problem = nil
        draft = (try? WebSearchCredentials.keyWithoutPrompt(for: provider).get()) ?? ""
        needsReplacement = draft.isEmpty
        editing = true
    }

    private func readKey() -> String? {
        let key = WebSearchCredentials.key(for: provider)
        problem = key == nil ? "无法读取已保存的 API Key，可点「编辑」重新输入。" : nil
        return key
    }

    private func testSearch() {
        guard testTask == nil else { return }
        problem = nil
        testStatus = nil
        testTask = Task {
            defer { if !Task.isCancelled { testTask = nil } }
            switch WebSearchCredentials.keyForSearch(for: provider) {
            case .failure(.deviceMigrationRequired):
                _ = await WebSearchCredentials.migrateDeviceKey(for: provider)
            case .failure(.approvalRequired):
                _ = WebSearchCredentials.authorizeLegacyKey(for: provider)
            default:
                break
            }
            guard !Task.isCancelled else { return }
            guard case .success(let key) = WebSearchCredentials.keyForSearch(for: provider) else {
                problem = "未能读取 API Key，请解锁或重新输入。"
                return
            }
            do {
                let page = try await WebSearchService.search("macOS", with: provider, key: key)
                guard !Task.isCancelled else { return }
                testStatus = page.hits.isEmpty ? "连接成功，本次无网页结果。" : "连接成功 · 显示 \(page.hits.count) 条网页"
            } catch {
                guard !Task.isCancelled else { return }
                problem = (error as? WebSearchFailure ?? .service).message(for: provider)
            }
        }
    }

    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard case .success = WebSearchCredentials.save(value, for: provider) else {
            saveFailed = true
            return
        }
        finishSaving()
    }

    private func useForSession() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        WebSearchCredentials.useForSession(value, for: provider)
        finishSaving()
    }

    private func finishSaving() {
        saveFailed = false
        problem = nil
        draft = ""
        refreshKeyState()
    }

    private func refreshKeyState() {
        hasKey = WebSearchCredentials.hasKey(for: provider)
        usesSessionKey = WebSearchCredentials.isUsingSessionKey(for: provider)
        usesDeviceStorage = WebSearchCredentials.usesDeviceStorage(for: provider)
    }
}

private struct WebSearchKeyEye: View {
    let provider: WebSearchProvider
    let revealed: Bool
    let action: () -> Void

    var body: some View {
        let title = revealed ? "隐藏" : "显示"
        Button(action: action) {
            Image(systemName: revealed ? "eye.slash" : "eye")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title + " API Key")
        .accessibilityLabel(title + " " + provider.title + " API Key")
    }
}

private struct WebSearchKeyEditor: View {
    let provider: WebSearchProvider
    @Binding var draft: String
    @Binding var needsReplacement: Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var fieldFocused: Bool
    @State private var revealed = false
    @State private var saveFailed = false

    private var key: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var placeholder: String { needsReplacement ? "输入新的 API Key" : "输入 API Key" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑 " + provider.title + " API Key").font(.headline)
            HStack(spacing: 5) {
                Group {
                    if revealed {
                        TextField(placeholder, text: $draft).autocorrectionDisabled()
                    } else {
                        SecureField(placeholder, text: $draft)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .accessibilityLabel(provider.title + " API Key")
                .privacySensitive()
                WebSearchKeyEye(provider: provider, revealed: revealed) { revealed.toggle() }
            }
            if saveFailed {
                Text("无法加密保存 API Key。可以仅在本次运行中使用，退出 WeiSearch 后失效。")
                    .font(.caption).foregroundStyle(.red)
            } else if needsReplacement {
                Text("重新粘贴 API Key 后点「保存」。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if saveFailed {
                    Button("仅本次使用") {
                        WebSearchCredentials.useForSession(key, for: provider)
                        dismiss()
                    }
                    .disabled(key.isEmpty)
                }
                Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(key.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .task { fieldFocused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealed = false }
    }

    private func save() {
        guard !key.isEmpty else { return }
        switch WebSearchCredentials.save(key, for: provider) {
        case .success: dismiss()
        case .failure: saveFailed = true
        }
    }
}

struct WebSearchRecoveryView: View {
    let recovery: WebSearchRecovery
    @ObservedObject var model: DeskModel
    @State private var draft = ""
    @State private var replacing = false
    @State private var unlocking = false
    @State private var unlockFailed = false
    @State private var saveFailed = false

    private var key: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let authorization = recovery.authorization, !replacing {
                HStack {
                    let title = authorization == .deviceMigration ? "授权一次并搜索" : "授权旧 Key 并搜索"
                    Button(unlocking ? "正在验证…" : title, action: unlock).disabled(unlocking)
                    Button("重新输入 Key") { replacing = true }.disabled(unlocking)
                }
                if unlockFailed {
                    Text("未能读取或保存 API Key。请重试或重新输入。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    SecureField("输入 \(recovery.provider.title) API Key", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 300)
                        .accessibilityLabel(recovery.provider.title + " API Key")
                        .privacySensitive()
                        .onSubmit { submit(save: true) }
                    Button("保存并搜索") { submit(save: true) }.disabled(key.isEmpty)
                    if saveFailed {
                        Button("仅本次使用") { submit(save: false) }.disabled(key.isEmpty)
                    }
                }
                Text(saveFailed ? "无法加密保存 API Key。" : "Key 将加密保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func unlock() {
        unlocking = true
        Task {
            unlockFailed = !(await model.unlockWebSearch(recovery))
            unlocking = false
        }
    }

    private func submit(save: Bool) {
        guard !key.isEmpty else { return }
        if model.retryWebSearch(recovery, with: key, save: save) { draft = "" }
        else if save { saveFailed = true }
    }
}

@MainActor private final class WebResultBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let web: WKWebView
    @Published var loading = true
    @Published var problem = false

    init(url: URL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.setAccessibilityLabel("网页原文预览")
        if WebSearchLink.permits(url) {
            web.load(URLRequest(url: url, timeoutInterval: 15))
        } else {
            loading = false
            problem = true
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = action.request.url.map(WebSearchLink.permits) ?? false
        if !allowed && action.targetFrame?.isMainFrame == true { loading = false; problem = true }
        decisionHandler(allowed && action.targetFrame != nil ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame,
           !response.canShowMIMEType || (response.response as? HTTPURLResponse).map({ $0.statusCode >= 400 }) == true {
            loading = false
            problem = true
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        problem = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        problem = true
    }

    private func failed(_ error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { loading = false; problem = true }
    }
}

struct WebSearchResultCard: View {
    let hit: SearchHit
    let tint: Color
    let preview: () -> Void
    let open: () -> Void
    let copy: () -> Void
    let taskReference: TaskReferenceButton
    @Environment(\.searchPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: preview) {
                    Text(hit.title)
                        .font(.headline)
                        .foregroundStyle(tint)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("在 WeiSearch 中预览")
                .accessibilityHint("在 WeiSearch 中预览")
                Text(hit.resultLocation)
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }
            if !hit.snippet.isEmpty {
                Text(hit.snippet)
                    .font(.callout)
                    .foregroundStyle(palette.ink)
                    .lineLimit(3)
                    .lineSpacing(3)
            }
            HStack(spacing: 8) {
                Button(action: preview) { Label("预览", systemImage: "doc.text").foregroundStyle(palette.ink) }
                Button(action: open) { Label("在浏览器打开", systemImage: "arrow.up.right").foregroundStyle(palette.ink) }
                Button(action: copy) { Label("复制链接", systemImage: "link").foregroundStyle(palette.ink) }
                Spacer()
                taskReference
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(taskReference.included ? palette.selected : palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.border).allowsHitTesting(false) }
        .contextMenu {
            Button("预览", action: preview)
            Button("在浏览器打开", action: open)
            Button("复制链接", action: copy)
        }
    }
}

struct WebResultPreview: View {
    let hit: SearchHit
    let copyLink: (URL) -> Void
    @StateObject private var browser: WebResultBrowser

    init(hit: SearchHit, copyLink: @escaping (URL) -> Void) {
        self.hit = hit
        self.copyLink = copyLink
        _browser = StateObject(wrappedValue: WebResultBrowser(url: hit.url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.title).font(.headline).lineLimit(2)
                    Text(hit.location).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("复制原链接") { copyLink(hit.url) }
                Button("在浏览器打开") { NSWorkspace.shared.open(hit.url) }
            }
            if browser.problem {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("这个网页暂时无法预览，可以在浏览器打开。").foregroundStyle(.secondary)
                        if !hit.snippet.isEmpty { Text(hit.snippet).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                }
            } else {
                Surface(web: browser.web)
                    .overlay(alignment: .topTrailing) {
                        if browser.loading { ProgressView().controlSize(.small).padding(10) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private struct Surface: NSViewRepresentable {
        let web: WKWebView
        func makeNSView(context: Context) -> WKWebView { web }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }
}
