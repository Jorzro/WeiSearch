import AppKit
import SwiftUI
import ServiceManagement

struct SearchHit: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var snippet: String
    var location: String
    var url: URL
    var isCloud: Bool
    var localNeedsPermission: Bool? = nil
    var isWeb: Bool? = nil
    var resultLocation: String {
        guard url.isFileURL else { return location }
        let directory = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return directory + "  ·  " + location
    }
}
enum SearchSourceState: Sendable { case hidden, searching, finished, stopped }

struct SearchBatch: Sendable {
    var hits: [SearchHit]
    var notices: [String]
    var cloudIssue: CloudAccessIssue? = nil
    var cloudNotices: [String] = []
    var cloudState: SearchSourceState = .hidden
    var localState: SearchSourceState = .hidden
    var revision = 0
}

enum InstalledTool {
    static var path: String { directories.joined(separator:":") }
    static var installPrefix: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "cn.waneyzai.LingSearchDesk", isDirectory: true)
            .appendingPathComponent("CLI", isDirectory: true)
    }
    private static var directories:[String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let node = home.appendingPathComponent(".nvm/versions/node",isDirectory:true)
        let versions = (try? FileManager.default.contentsOfDirectory(at:node,includingPropertiesForKeys:nil)) ?? []
        let standard = [".local/bin",".opencode/bin",".volta/bin",".npm-global/bin",".bun/bin",".asdf/shims",".local/share/mise/shims"]
        return standard.map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin","/usr/local/bin","/opt/local/bin","/usr/bin","/bin"]
            + versions.sorted { $0.lastPathComponent.compare($1.lastPathComponent,options:.numeric) == .orderedDescending }.map { $0.appendingPathComponent("bin").path }
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy:":").filter { $0.hasPrefix("/") }
            + [installPrefix.appendingPathComponent("bin").path]
            + [Bundle.main.executableURL?.deletingLastPathComponent().path].compactMap { $0 }
    }
    static func runtimePath(_ path:String) -> String {
        let resolved = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        guard resolved.path.hasSuffix("/@larksuite/cli/scripts/run.js") else { return path }
        let native = resolved.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin/lark-cli").path
        return FileManager.default.isExecutableFile(atPath:native) ? native : path
    }
    static func path(for executable: String) -> String {
        let bin = URL(fileURLWithPath: executable).deletingLastPathComponent().standardizedFileURL
        let managed = installPrefix.appendingPathComponent("bin", isDirectory: true).standardizedFileURL
        let runtime = Bundle.main.executableURL?.deletingLastPathComponent().path
        let bundledRuntime = bin.path == managed.path ? [runtime].compactMap { $0 } : []
        return ([bin.path] + bundledRuntime + directories).joined(separator: ":")
    }

    private static func executableNames(_ name: String) -> [String] {
        name == "codebuddy" ? ["codebuddy", "cbc", "codebuddy-code"] : [name]
    }

    static func managedCandidates(_ name: String) -> [String] {
        let bin = installPrefix.appendingPathComponent("bin", isDirectory: true)
        return executableNames(name).map { bin.appendingPathComponent($0).path }
            .filter(FileManager.default.isExecutableFile(atPath:))
    }

    static func candidates(_ name: String, override: String = "") -> [String] {
        let fm = FileManager.default
        let configured = override.isEmpty ? [] : [(override as NSString).expandingTildeInPath]
        let names = executableNames(name)
        // The desktop and its bundled CLI share the same supported model list.
        // A path chosen in settings always wins.
        let desktop = name == "codex" ? [
            NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex")?.path,
            "/Applications/ChatGPT.app", "/Applications/Codex.app"
        ].compactMap { $0 }.map { $0 + "/Contents/Resources/codex-cli/bin/codex" } : []
        let choices = configured + desktop + managedCandidates(name) + directories.flatMap { dir in names.map { dir+"/"+$0 } }
        var seen = Set<String>()
        return choices.filter { seen.insert($0).inserted && fm.isExecutableFile(atPath: $0) }
    }

    static func resolve(_ name: String, override: String = "") -> String {
        candidates(name, override: override).first ?? ""
    }
}

enum OrbSize {
    static let range = 42.0...110.0
    static let standard = 54.0

    static func clamped(_ size: Double) -> Double {
        min(max(size, range.lowerBound), range.upperBound)
    }
}

@MainActor final class Preferences: ObservableObject {
    static let opacityRange = 0.32...0.94
    private let d: UserDefaults
    @Published var hotkey: SearchShortcut { didSet { d.set(try? JSONEncoder().encode(hotkey),forKey:"hotkey") } }
    @Published var edge: String { didSet { d.set(edge,forKey:"edge") } }
    @Published var orbSize: Double { didSet { d.set(orbSize, forKey: "orb.size") } }
    @Published var appearance: SearchAppearance { didSet { d.set(appearance.rawValue, forKey: "appearance") } }
    @Published var theme: SearchTheme { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var opacity: Double { didSet { d.set(opacity,forKey:"opacity") } }
    @Published var cloud: Bool { didSet { d.set(cloud,forKey:"cloud") } }
    @Published var folders: [String] { didSet { d.set(folders,forKey:"folders") } }
    @Published var folderBookmarks: [String:Data] { didSet { d.set(folderBookmarks,forKey:"folderBookmarks") } }
    @Published var agent: String { didSet { d.set(agent,forKey:"agent") } }
    @Published var workspace: String { didSet { d.set(workspace,forKey:"workspace") } }
    @Published var models: [String:String] { didSet { d.set(models,forKey:"agentModels") } }
    @Published var toolPaths: [String:String] { didSet { d.set(toolPaths,forKey:"toolPaths") } }
    var hasSelectedAgent: Bool {
        d.string(forKey:"agent") == agent && SetupTool(rawValue:agent)?.available == true
    }
    var initializationCompleted: Bool { didSet { d.set(initializationCompleted,forKey:"initializationCompleted") } }
    @Published var verifiedAgents: [String:[String]] { didSet { d.set(verifiedAgents,forKey:"verifiedAgentConnections") } }
    @Published var larkProfile: String { didSet { d.set(larkProfile,forKey:"larkProfile") } }
    @Published var webProviders: Set<WebSearchProvider> {
        didSet { d.set(webProviders.map(\.rawValue).sorted(), forKey: "webSearchProviders") }
    }
    @Published var webProvider: WebSearchProvider? {
        didSet { d.set(webProvider?.rawValue, forKey: "webSearchProvider") }
    }
    var webSearchEnabled: Bool { didSet { d.set(webSearchEnabled, forKey: "webSearchEnabled") } }
    @Published var lastAction = ""
    init(defaults: UserDefaults = .standard) {
        d = defaults
        initializationCompleted = defaults.bool(forKey:"initializationCompleted") || defaults.bool(forKey:"setupFinished")
        verifiedAgents = defaults.dictionary(forKey:"verifiedAgentConnections") as? [String:[String]] ?? [:]
        larkProfile = defaults.string(forKey:"larkProfile") ?? ""
        let storedShortcut = defaults.data(forKey: "hotkey").flatMap { try? JSONDecoder().decode(SearchShortcut.self, from: $0) }
            ?? SearchShortcut(legacy: defaults.string(forKey: "hotkey"))
        hotkey = storedShortcut.reservedAction == nil ? storedShortcut : .standard
        edge = defaults.string(forKey:"edge") ?? "自由贴边"
        let savedOrbSize = defaults.double(forKey: "orb.size")
        orbSize = savedOrbSize.isFinite && savedOrbSize > 0 ? OrbSize.clamped(savedOrbSize) : OrbSize.standard
        appearance = defaults.string(forKey: "appearance").flatMap(SearchAppearance.init(rawValue:)) ?? .dark
        theme = defaults.string(forKey: "theme").flatMap(SearchTheme.init(rawValue:)) ?? .glacier
        let savedOpacity = defaults.object(forKey: "opacity") as? Double ?? 0.68
        opacity = savedOpacity.isFinite
            ? min(max(savedOpacity, Self.opacityRange.lowerBound), Self.opacityRange.upperBound)
            : 0.68
        cloud = defaults.object(forKey:"cloud") as? Bool ?? initializationCompleted
        folders = defaults.stringArray(forKey:"folders") ?? []
        folderBookmarks = defaults.dictionary(forKey:"folderBookmarks") as? [String:Data] ?? [:]
        agent = defaults.string(forKey:"agent") ?? "codex"
        workspace = defaults.string(forKey:"workspace") ?? ""
        models = defaults.dictionary(forKey:"agentModels") as? [String:String] ?? [:]
        toolPaths = defaults.dictionary(forKey:"toolPaths") as? [String:String] ?? [:]
        webProviders = Set((defaults.stringArray(forKey: "webSearchProviders") ?? []).compactMap(WebSearchProvider.init(rawValue:)))
        webProvider = defaults.string(forKey: "webSearchProvider").flatMap(WebSearchProvider.init(rawValue:))
        webSearchEnabled = defaults.bool(forKey: "webSearchEnabled")
        if hotkey != storedShortcut { defaults.set(try? JSONEncoder().encode(hotkey), forKey: "hotkey") }
    }
    var palette: SearchPalette { SearchPalette(appearance: appearance, theme: theme) }
    var color: Color { palette.accent }
    func executable(_ name: String) -> String { InstalledTool.resolve(name, override: toolPaths[name] ?? "") }
    var workURL: URL {
        if !workspace.isEmpty { return URL(fileURLWithPath:workspace,isDirectory:true) }
        let files = FileManager.default
        let documents = files.homeDirectoryForCurrentUser.appendingPathComponent("Documents",isDirectory:true)
        let legacy = documents.appendingPathComponent("飞书搜索任务",isDirectory:true)
        var isDirectory: ObjCBool = false
        if files.fileExists(atPath:legacy.path,isDirectory:&isDirectory), isDirectory.boolValue { return legacy }
        let existing = documents.appendingPathComponent("WeiSearch 任务",isDirectory:true)
        if files.fileExists(atPath:existing.path,isDirectory:&isDirectory), isDirectory.boolValue { return existing }
        return files.homeDirectoryForCurrentUser.appendingPathComponent("WeiSearch 任务",isDirectory:true)
    }
    @discardableResult func pickFolders(startingAt:URL? = nil) -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.directoryURL = startingAt
        panel.prompt = "允许访问"
        panel.message = "请选择要允许 WeiSearch 读取的目录。取消后仍能搜索其他本机文件。"
        guard panel.runModal() == .OK else { return false }
        let failed = saveFolderAccess(panel.urls)
        if !failed.isEmpty {
            let alert = NSAlert()
            alert.messageText = "部分目录授权未保存"
            alert.informativeText = "请检查这些目录的访问权限后重新选择。\n" + failed.map(\.lastPathComponent).joined(separator:"、")
            alert.runModal()
        }
        return failed.count < panel.urls.count
    }

    func saveFolderAccess(_ urls: [URL]) -> [URL] {
        var failed: [URL] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            guard let bookmark = try? url.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],
                                                       includingResourceValuesForKeys:nil,relativeTo:nil) else {
                failed.append(url)
                continue
            }
            folderBookmarks[path] = bookmark
            if !folders.contains(path) { folders.append(path) }
        }
        return failed
    }

    func resetFolderAccess() {
        folders.removeAll()
        folderBookmarks.removeAll()
    }

    func pickWorkspace() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "使用此目录"
        if panel.runModal() == .OK, let url = panel.url { workspace = url.path }
    }
}

struct QueryContext {
    var question: String
    var images: [URL]
    var page: String
    var searchTopic = ""
}

@MainActor final class DeskModel: ObservableObject {
    enum Stage { case results, prepare, source }
    @Published var stage = Stage.results
    @Published private(set) var searchBatch = SearchBatch(hits:[],notices:[])
    @Published private(set) var webResults = WebSearchBatch()
    @Published var webSearchEnabled: Bool { didSet { prefs.webSearchEnabled = webSearchEnabled } }
    var webProviderMenuOpen = false
    var hits: [SearchHit] { searchBatch.hits + webResults.hits }
    var searching: Bool {
        searchBatch.cloudState == .searching || searchBatch.localState == .searching || webResults.state == .searching
    }
    var selectedWebProvider: WebSearchProvider? {
        if let provider = prefs.webProvider, prefs.webProviders.contains(provider) { return provider }
        return prefs.webProviders.count == 1 ? prefs.webProviders.first : nil
    }
    @Published var recoveringCloud = false
    @Published var taskText = ""
    @Published private(set) var taskMaterialSelection: Set<TaskMaterial.ID> = []
    private var taskPicks: [SearchHit] = []
    @Published var isSending = false
    @Published private(set) var stoppingAgentTask = false
    @Published var sendStatus = ""
    @Published var receipt: String?
    @Published private var sessionReady = false
    @Published var source: SearchHit?
    @Published var context = QueryContext(question:"",images:[],page:"")
    @Published var shortcutError = ""
    var configureShortcut: (SearchShortcut) -> Void = { _ in }
    var setShortcutRecording: (Bool) -> Void = { _ in }
    let prefs: Preferences
    let input: WidgetInput
    let handoff: AgentHandoff
    var showResults: () -> Void = {}
    var showComposer: () -> Void = {}
    var showWebSettings: () -> Void = {}
    @Published var settingsSidebarVisible = true
    @Published var settingsSection: PrefSection = CommandLine.arguments.contains("--setup-search") ? .search : .general
    lazy var larkSetup = FirstRunSetup(prefs:prefs)
    lazy var agentSetup = FirstRunSetup(prefs:prefs)
    private var extraCloudTask: Task<Void,Never>?
    private var extraCloud: SearchBatch?
    @Published private(set) var submittedCloudQuery = ""
    private(set) var cloudRequestId = UUID()
    private func merge(_ initial: SearchBatch) -> SearchBatch {
        guard let supplement = extraCloud else { return initial }
        var merged = initial
        merged.hits = supplement.hits + Array(initial.hits.filter { !$0.isCloud }.prefix(max(0,60-supplement.hits.count)))
        merged.cloudIssue = supplement.cloudIssue
        merged.cloudState = supplement.cloudState
        merged.cloudNotices = supplement.cloudNotices
        return merged
    }
    func supplementCloud(_ id: UUID) {
        guard id == cloudRequestId, !submittedCloudQuery.isEmpty, stage == .results, !recoveringCloud else { return }
        let exe = prefs.executable("lark-cli"), profile = prefs.larkProfile, term = submittedCloudQuery
        recoveringCloud = true
        extraCloud = SearchBatch(hits:[],notices:[],cloudState:.searching)
        searchBatch = merge(searchBatch)
        extraCloudTask = Task {
            let worker = Task.detached { SearchCloud.find(SearchQuery(term),exe,profile:profile) }
            let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                           onCancel: { worker.cancel() })
            guard !Task.isCancelled, id == cloudRequestId else { return }
            var cloud = result
            cloud.cloudState = .finished
            cloud.cloudNotices = result.notices
            extraCloud = cloud
            searchBatch = merge(searchBatch)
            recoveringCloud = false
            extraCloudTask = nil
        }
    }

    var dismissForAgent: () -> Void = {}
    private var searchTask: Task<Void,Never>?
    private var webSearchTask: Task<Void,Never>?
    private var webGeneration = UUID()
    private var generation = UUID()
    private var submitKey = UUID()
    @Published private var agentSubmission: Task<Void, Never>?
    private var submittedTask: (prompt: String, images: [URL])?
    private var frozenAgent: String?
    var targetAgent: String { frozenAgent ?? prefs.agent }
    var lockedSubmission: Bool { frozenAgent != nil && handoff.hasRecord(key:submitKey) }
    init(prefs: Preferences, input: WidgetInput, handoff: AgentHandoff? = nil) {
        self.handoff = handoff ?? AgentHandoff()
        self.prefs = prefs
        self.input = input
        webSearchEnabled = prefs.webSearchEnabled
    }

    func search(submitWeb: Bool = true) {
        guard !isSending else { return }
        let typed = input.query.trimmingCharacters(in:.whitespacesAndNewlines)
        let web = input.pageContext.trimmingCharacters(in:.whitespacesAndNewlines)
        let attachments = input.retrievalContext
        let lookup = typed.isEmpty ? attachments.joined(separator: " ") : String(typed.prefix(140))
        let question = typed.isEmpty ? String(lookup.prefix(240)) : typed
        if typed.isEmpty && input.isRecognizingImages {
            input.notice = "正在识别图片文字，请稍候"
            return
        }
        guard !question.isEmpty || !input.images.isEmpty || !web.isEmpty else {
            input.notice = "请输入关键词，或粘贴图片和网页摘录"
            return
        }
        searchTask?.cancel()
        extraCloudTask?.cancel(); extraCloudTask = nil; extraCloud = nil; recoveringCloud = false
        cloudRequestId = UUID()
        submittedCloudQuery = ""
        let id = UUID(); generation = id
        if context.page != web { taskMaterialSelection.remove(.page) }
        context = QueryContext(question:question,images:input.images,page:web,searchTopic:typed)
        let shouldSearch = !lookup.isEmpty
        searchBatch = SearchBatch(hits:[],notices:[],cloudState:prefs.cloud && shouldSearch ? .searching : .hidden,
                                  localState:shouldSearch ? .searching : .hidden)
        searchTask = nil
        stage = .results; source = nil
        if !canEditTask {
            taskPicks.removeAll()
            taskMaterialSelection.removeAll()
            startTaskDraft()
        } else {
            if !sendStatus.isEmpty { sendStatus = "" }
            let allowed = Set(taskMaterials.map(\.id))
            taskMaterialSelection.formIntersection(allowed)
        }
        let roots = prefs.folders.map { URL(fileURLWithPath:$0,isDirectory:true) }
        let bookmarks = prefs.folderBookmarks
        let cloud = prefs.cloud, larkOverride = prefs.toolPaths["lark-cli"] ?? "", profile = prefs.larkProfile
        showResults()
        if submitWeb { searchWeb(typed) }
        guard shouldSearch else { return }
        searchTask = Task {
            let batch = await WidgetSearch.run(
                query: lookup, context: typed.isEmpty ? [] : attachments, roots: roots,
                cloud: cloud, larkOverride: larkOverride, larkProfile: profile, folderBookmarks: bookmarks,
                onCloudKeyword: { keyword in
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.submittedCloudQuery = keyword
                },
                refreshBookmark: { path, bookmark in
                    await MainActor.run {
                        guard self.generation == id, self.prefs.folders.contains(path),
                              self.prefs.folderBookmarks[path] == bookmarks[path] else { return }
                        self.prefs.folderBookmarks[path] = bookmark
                    }
                }
            ) { partial in
                await MainActor.run {
                    guard self.generation == id, partial.revision > self.searchBatch.revision else { return }
                    self.searchBatch = self.merge(partial)
                }
            }
            guard !Task.isCancelled, generation == id, batch.revision >= searchBatch.revision else { return }
            searchBatch = merge(batch)
            searchTask = nil
        }
    }
    func canRetryWebSearch(_ recovery: WebSearchRecovery) -> Bool {
        stage == .results && webSearchEnabled && prefs.webProviders.contains(recovery.provider)
            && webResults.recovery?.id == recovery.id
    }

    func retryWebSearch(_ recovery: WebSearchRecovery, with key: String, save: Bool) -> Bool {
        guard canRetryWebSearch(recovery), !key.isEmpty else { return false }
        if save {
            guard case .success = WebSearchCredentials.save(key, for: recovery.provider) else { return false }
        } else {
            WebSearchCredentials.useForSession(key, for: recovery.provider)
        }
        searchWeb(recovery.query, provider: recovery.provider)
        return true
    }

    func unlockWebSearch(_ recovery: WebSearchRecovery) async -> Bool {
        guard canRetryWebSearch(recovery), let authorization = recovery.authorization else { return false }
        let ready: Bool
        switch authorization {
        case .deviceMigration:
            ready = await WebSearchCredentials.migrateDeviceKey(for: recovery.provider)
        case .legacyKeychain:
            ready = WebSearchCredentials.authorizeLegacyKey(for: recovery.provider)
        }
        guard ready, canRetryWebSearch(recovery) else { return false }
        searchWeb(recovery.query, provider: recovery.provider)
        showResults()
        return true
    }

    private func searchWeb(_ typed: String, provider requestedProvider: WebSearchProvider? = nil) {
        webSearchTask?.cancel()
        webSearchTask = nil
        let id = UUID()
        webGeneration = id
        webResults = WebSearchBatch()
        guard webSearchEnabled else { return }
        guard let provider = requestedProvider ?? selectedWebProvider else {
            webResults = WebSearchBatch(state: .finished, notice: "请先在系统设置启用搜索引擎，再右键地球选择。", needsSettings: true)
            return
        }
        guard !typed.isEmpty, typed.count <= 400 else {
            let notice = typed.isEmpty ? "在搜索框输入文字后按回车，即可搜索网页。" : "网页搜索词请控制在 400 字以内。"
            webResults = WebSearchBatch(state: .finished, provider: provider, notice: notice)
            return
        }
        webResults = WebSearchBatch(state: .searching, provider: provider)
        let recovery = WebSearchRecovery(id: id, provider: provider, query: typed)
        webSearchTask = Task {
            guard !Task.isCancelled, webGeneration == id else { return }
            let key: String
            switch WebSearchCredentials.keyForSearch(for: provider) {
            case .success(let saved):
                key = saved
            case .failure(let error):
                var next = recovery
                let notice: String
                switch error {
                case .missing:
                    notice = "输入 \(provider.title) API Key 后继续本次搜索。"
                case .approvalRequired:
                    next.authorization = .legacyKeychain
                    notice = "已保存的 API Key 需要 macOS 授权。可授权后继续搜索，或重新输入。"
                case .deviceMigrationRequired:
                    next.authorization = .deviceMigration
                    notice = "旧版 API Key 需确认一次。完成后，重启 WeiSearch 也可直接使用。"
                case .deviceUnavailable:
                    notice = "无法读取本机加密的 API Key。可重新输入并继续。"
                case .unavailable:
                    notice = "暂时无法读取钥匙串。可重新输入 API Key 并继续。"
                }
                webResults = WebSearchBatch(state: .finished, provider: provider, notice: notice, recovery: next)
                webSearchTask = nil
                return
            }
            let result: WebSearchBatch
            do {
                let page = try await WebSearchService.search(typed, with: provider, key: key)
                let notice: String?
                if page.hits.isEmpty {
                    notice = "\(provider.title) 没有返回网页，可试试用更短的关键词。"
                } else if page.usesProviderOrder {
                    notice = "未找到高匹配度网页，以下按搜索引擎原顺序显示。"
                } else {
                    notice = nil
                }
                result = WebSearchBatch(state: .finished, provider: provider, hits: page.hits, notice: notice)
            } catch {
                guard !Task.isCancelled else { return }
                let failure = error as? WebSearchFailure ?? .service
                result = WebSearchBatch(state: .finished, provider: provider, notice: failure.message(for: provider),
                                        recovery: failure == .auth ? recovery : nil)
            }
            guard !Task.isCancelled, webGeneration == id else { return }
            webResults = result
            webSearchTask = nil
        }
    }
    func grantAccess(to hit:SearchHit) {
        if prefs.pickFolders(startingAt:hit.url.deletingLastPathComponent()) { search(submitWeb: false) }
    }
    func resetFolderAccess() {
        prefs.resetFolderAccess()
        if searchTask != nil { stopFileAndCloudSearch() }
    }
    var canPrepareTask: Bool { !hits.isEmpty || !taskPicks.isEmpty || !context.images.isEmpty || !context.page.isEmpty }
    var taskMaterials: [TaskMaterial] {
        TaskMaterial.collect(hits + taskPicks, images: context.images, page: context.page, imageTitle: input.imageTitle)
    }

    func hasTaskPick(_ hit: SearchHit) -> Bool {
        taskMaterialSelection.contains(TaskMaterial.id(for: hit))
    }

    func toggleTaskPick(_ hit: SearchHit) {
        guard canToggleTaskPick else { return }
        if !canEditTask { startTaskDraft() }
        updateTaskSelection([TaskMaterial.id(for: hit)], included: !hasTaskPick(hit), available: [hit])
    }
    var canEditTask: Bool { !isSending && !lockedSubmission && receipt == nil }
    var canToggleTaskPick: Bool {
        guard !isSending else { return false }
        return canEditTask || stage == .results || (stage == .source && sourceOrigin == .results)
    }
    func selectTaskMaterials(_ ids: [TaskMaterial.ID], included: Bool) {
        guard stage == .prepare else { return }
        updateTaskSelection(ids, included: included, available: hits + taskPicks)
    }

    private func updateTaskSelection(_ ids: [TaskMaterial.ID], included: Bool, available: [SearchHit]) {
        guard canEditTask else { return }
        if included {
            let added = Set(ids).subtracting(taskMaterialSelection)
            var saved = Set<TaskMaterial.ID>()
            taskPicks.append(contentsOf: available.filter {
                let id = TaskMaterial.id(for: $0)
                return added.contains(id) && saved.insert(id).inserted
            })
            taskMaterialSelection.formUnion(ids)
        } else {
            let removed = Set(ids)
            taskPicks.removeAll { removed.contains(TaskMaterial.id(for: $0)) }
            taskMaterialSelection.subtract(removed)
        }
    }
    private var sourceOrigin: Stage = .results
    var backTitle: String { stage == .source && sourceOrigin == .prepare ? "创建任务" : "搜索结果" }
    func back() { stage = stage == .source ? sourceOrigin : .results }
    func view(_ hit: SearchHit) { sourceOrigin = stage; source = hit; stage = .source }
    func stopSearch() {
        webGeneration = UUID()
        webSearchTask?.cancel()
        webSearchTask = nil
        if webResults.state == .searching { webResults.state = .stopped }
        stopFileAndCloudSearch()
    }
    private func stopFileAndCloudSearch() {
        cloudRequestId = UUID()
        extraCloudTask?.cancel(); extraCloudTask = nil; recoveringCloud = false
        generation = UUID()
        searchTask?.cancel()
        searchTask = nil
        var stopped = searchBatch
        if stopped.cloudState == .searching { stopped.cloudState = .stopped }
        if stopped.localState == .searching { stopped.localState = .stopped }
        searchBatch = stopped
    }
    func prepare() {
        guard canPrepareTask else { return }
        if searching { stopSearch() }
        stage = .prepare
    }

    private func startTaskDraft() {
        releaseTaskSubmission()
        receipt = nil
        sendStatus = ""
        taskText = ""
    }

    private func releaseTaskSubmission() {
        // A previous accepted session continues independently of the next draft.
        submitKey = UUID()
        sessionReady = false
        agentSubmission = nil
        stoppingAgentTask = false
        submittedTask = nil
        frozenAgent = nil
    }

    func taskPrompt(for materials: [TaskMaterial]) -> String {
        let requirement = taskText.trimmingCharacters(in: .whitespacesAndNewlines)
        return TaskMaterial.prompt(requirement: requirement, materials: materials)
    }

    func submit() {
        guard stage == .prepare, canEditTask, prefs.hasSelectedAgent else { return }
        let req = taskText.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !req.isEmpty else { return }
        let agent = frozenAgent ?? prefs.agent
        guard let tool = SetupTool(rawValue:agent), agentSetup.agentReady(tool) else {
            sendStatus = "请先在「选择 Agent」中测试连接。"
            return
        }
        let exe = prefs.executable(agent)
        guard FileManager.default.isExecutableFile(atPath:exe) else {
            sendStatus = "找不到 \(SetupTool.title(for: agent))。请在「系统设置 → Agent 连接」配置后重试。"
            return
        }
        let workspace = prefs.workURL
        do {
            if prefs.workspace.isEmpty { try FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:true) }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath:workspace.path,isDirectory:&isDir), isDir.boolValue else {
                sendStatus = "工作目录不存在，请在系统设置中重新选择。"; return
            }
        } catch { sendStatus = error.localizedDescription; return }
        let selected = taskMaterials.filter { taskMaterialSelection.contains($0.id) }
        var seenImages = Set<URL>()
        let images = selected.compactMap(\.image).filter { seenImages.insert($0.standardizedFileURL).inserted }
        let submission = submittedTask ?? (
            taskPrompt(for: selected),
            images
        )
        frozenAgent = agent
        submittedTask = submission
        let title = SetupTool.title(for: agent)
        let model = prefs.models[agent] ?? ""
        isSending = true
        sendStatus = "正在创建 \(title) 会话…"
        let key = submitKey
        agentSubmission = Task {
            defer {
                if key == submitKey {
                    agentSubmission = nil
                    stoppingAgentTask = false
                    isSending = false
                }
            }
            var opened = false
            do {
                let id = try await handoff.submit(key: key, agent: agent, executable: exe, workspace: workspace,
                                                  prompt: submission.prompt, images: submission.images, model: model,
                                                  onProgress: { status in
                    guard key == self.submitKey, !Task.isCancelled else { return }
                    self.sendStatus = status
                }, onSession: { id in
                    guard key == self.submitKey, !Task.isCancelled else { return }
                    self.receipt = id
                    self.isSending = false
                    self.sendStatus = "\(title) 会话已创建，首轮执行中。"
                }, onCodexReady: {
                    guard key == self.submitKey, !Task.isCancelled else { return }
                    self.sessionReady = true
                    if self.stage == .prepare, self.canOpenAgentWindow(), self.handoff.openLiveCodex(key: key) {
                        opened = true
                        self.dismissForAgent()
                    }
                })
                guard key == submitKey else { return }
                receipt = id
                try Task.checkCancellation()
                agentSubmission = nil
                sendStatus = "\(title) 首轮已完成，可打开原会话。"
                if !opened, stage == .prepare, canOpenAgentWindow() {
                    isSending = true
                    await openSubmittedSession(key)
                }
            } catch {
                guard key == submitKey else { return }
                if !stoppingAgentTask, AgentHandoff.requiresVerification(error) { agentSetup.invalidate(tool) }
                receipt = handoff.sessionID(key:key)
                sendStatus = stoppingAgentTask ? "已停止 Agent 任务。" : error.localizedDescription
                if receipt == nil, stoppingAgentTask || !handoff.hasRecord(key: key) {
                    isSending = false
                    releaseTaskSubmission()
                }
            }
        }
    }
    var canOpenAgentWindow: () -> Bool = { true }
    var canStopAgentTask: Bool { agentSubmission != nil }
    var canReopenSession: Bool { receipt != nil && (!canStopAgentTask || sessionReady) }

    func stopAgentTask() {
        guard canStopAgentTask, !stoppingAgentTask else { return }
        stoppingAgentTask = true
        sendStatus = "正在停止 Agent 任务…"
        agentSubmission?.cancel()
    }

    var canEditFailedTask: Bool {
        !isSending && !canStopAgentTask && lockedSubmission && (receipt == nil || handoff.failed(key: submitKey))
    }
    func editFailedTask() {
        guard canEditFailedTask else { return }
        releaseTaskSubmission()
        receipt = nil
        sendStatus = ""
    }

    func reopen() {
        guard !isSending, canReopenSession else { return }
        let key = submitKey
        isSending = true
        Task {
            defer { isSending = false }
            await openSubmittedSession(key)
        }
    }

    private func openSubmittedSession(_ key: UUID) async {
        sendStatus = "会话已创建，正在打开…"
        do {
            try await handoff.reopen(key: key)
            guard key == submitKey else { return }
            sendStatus = canStopAgentTask ? "已打开会话，首轮执行中。" : "已请求打开原会话。"
            dismissForAgent()
        } catch {
            guard key == submitKey else { return }
            sendStatus = "会话已创建。" + error.localizedDescription
        }
    }
}
