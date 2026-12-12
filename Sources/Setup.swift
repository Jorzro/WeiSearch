import AppKit
import Foundation

enum SetupTool: String, CaseIterable, Identifiable {
    case codex, claude, codebuddy, opencode
    case lark = "lark-cli"

    var id: String { rawValue }
    static let agents = allCases.filter { $0 != .lark }
    static func title(for id: String) -> String { Self(rawValue:id)?.title ?? id }

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .codebuddy: return "WorkBuddy Code CLI"
        case .opencode: return "OpenCode"
        case .lark: return "飞书 CLI"
        }
    }
    var package: String {
        switch self {
        case .codex: return "@openai/codex"
        case .claude: return "@anthropic-ai/claude-code"
        case .codebuddy: return "@tencent-ai/codebuddy-code"
        case .opencode: return "@opencode/cli"
        case .lark: return "@larksuite/cli"
        }
    }
    var loginArguments: [String] {
        switch self {
        case .codex: return ["login"]
        case .claude: return ["auth", "login"]
        case .opencode: return ["auth", "login"]
        default: return []
        }
    }
}

enum ToolTerminal {
    static func quote(_ argument:String) -> String {
        "'" + argument.replacingOccurrences(of:"'",with:"'\"'\"'") + "'"
    }
    @MainActor static func open(_ command:String, searchPath: String = InstalledTool.path) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".command")
        let shell = """
        #!/bin/zsh
        /bin/rm -f -- "$0"
        set -o pipefail
        export PATH=\(quote(searchPath)):"$PATH"
        \(command)
        exit $?
        """
        guard FileManager.default.createFile(atPath:temp.path, contents:Data((shell+"\n").utf8),
                                             attributes:[.posixPermissions:0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            _ = try await NSWorkspace.shared.open([temp],withApplicationAt:URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app"),configuration:NSWorkspace.OpenConfiguration())
        } catch {
            try? FileManager.default.removeItem(at:temp)
            throw error
        }
    }
}

enum SetupCLI {
    struct Result: Sendable {
        let status: Int32
        let output: String
        let diagnostics: String
        var object: [String:Any]? {
            for stream in [output,diagnostics] {
                if let json = (try? JSONSerialization.jsonObject(with:Data(stream.utf8))) as? [String:Any] { return json }
            }
            return nil
        }
    }

    static func run(_ path:String, _ args:[String], directory:URL? = nil, seconds:Int = 12,
                    mergeErrors:Bool = false, line: (@Sendable (String) async -> Void)? = nil) async throws -> Result {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath:InstalledTool.runtimePath(path))
        process.arguments = args
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = InstalledTool.path(for: path)
        env["LARKSUITE_CLI_NO_UPDATE_NOTIFIER"] = "1"
        env["LARKSUITE_CLI_NO_SKILLS_NOTIFIER"] = "1"
        process.environment = env
        let pipe = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = mergeErrors ? pipe : errors
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        try process.run()
        let readErrors = mergeErrors ? nil : Task.detached {
            var data = Data()
            while let bytes = try? errors.fileHandleForReading.read(upToCount:8_192), !bytes.isEmpty {
                if data.count < 256_000 { data.append(bytes) }
            }
            return String(decoding:data,as:UTF8.self)
        }
        DispatchQueue.global().asyncAfter(deadline:.now() + .seconds(seconds),execute:timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler(operation: {
            var output = ""
            for try await entry in pipe.fileHandleForReading.bytes.lines {
                if output.utf8.count < 256_000 { output += entry + "\n" }
                if let line { await line(entry) }
            }
            await Task.detached { process.waitUntilExit() }.value
            try Task.checkCancellation()
            let diagnostics = await readErrors?.value ?? ""
            return Result(status:process.terminationStatus,output:output,diagnostics:diagnostics)
        }, onCancel: {
            if process.isRunning { process.terminate() }
        })
    }
}

enum LarkConnection {
    static let scopes = ["search:docs:read","docx:document:readonly"]
    static let defaultProfile = "weisearch"
    enum State: Equatable {
        case unconfigured, login, missing([String]), ready, unavailable
    }
    static func arguments(_ args:[String], profile:String) -> [String] {
        profile.isEmpty ? args : ["--profile",profile] + args
    }
    static func completedUser(_ result:SetupCLI.Result) -> String? {
        guard result.status == 0, let payload = result.object,
              payload["event"] as? String == "authorization_complete",
              payload["error"] == nil, payload["ok"] as? Bool != false,
              let user = payload["user_open_id"] as? String,
              !user.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return user
    }
    static func status(_ path:String, profile:String, verify:Bool = true, expectedUser:String? = nil, identity: (@MainActor (String) -> Void)? = nil) async -> State {
        let flags = ["auth","status","--json"] + (verify ? ["--verify"] : [])
        guard let result = try? await SetupCLI.run(path,arguments(flags,profile:profile)),
              let object = result.object else { return .unavailable }
        if let error = object["error"] as? [String:Any] {
            if (error["subtype"] as? String) == "not_configured" { return .unconfigured }
            if (error["type"] as? String) == "authentication" { return .login }
            return .unavailable
        }
        guard result.status == 0 else { return .unavailable }
        let identities = object["identities"] as? [String:Any]
        guard let user = identities?["user"] as? [String:Any], user["available"] as? Bool == true else { return .login }
        if let expectedUser, user["openId"] as? String != expectedUser { return .unavailable }
        if let token = user["tokenStatus"] as? String, ["expired","invalid","revoked"].contains(token) { return .login }
        if verify, object["verified"] as? Bool != true { return .unavailable }
        if let identity { await identity(user["userName"] as? String ?? "") }
        let scope = user["scope"]
        let granted = Set(scope as? [String] ?? (scope as? String ?? "").components(separatedBy:CharacterSet(charactersIn:" ,\n\t")))
        let missing = scopes.filter { !granted.contains($0) }
        return missing.isEmpty ? .ready : .missing(missing)
    }
    static func verificationURL(in message:String) -> String? {
        let parts = message.split(whereSeparator:{ $0.isWhitespace || $0 == "\"" || $0 == "<" || $0 == ">" })
        for part in parts {
            guard let url = URL(string:String(part)), url.scheme == "https", let host = url.host?.lowercased(),
                  url.user == nil, url.password == nil,
                  ["feishu.cn","larksuite.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }) else { continue }
            return String(part)
        }
        return nil
    }
}

@MainActor final class FirstRunSetup: ObservableObject {
    struct ToolState {
        let path: String
        var runnable = false
        var login: Bool?
    }
    @Published private(set) var tools: [SetupTool:ToolState] = [:]
    @Published private(set) var scanning = false
    @Published private(set) var connecting = false
    @Published private(set) var lark: LarkConnection.State?
    @Published private(set) var link: String?
    @Published private(set) var qr: NSImage?
    @Published private(set) var note = ""
    enum LarkStep { case checking, application, documents }
    @Published private(set) var larkStep = LarkStep.checking
    @Published private(set) var larkExpiry: Date?
    @Published private(set) var larkProfiles = [String]()
    @Published private(set) var accountLabel = ""
    static var workBuddyDesktopOnly: Bool {
        ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path].contains {
            FileManager.default.fileExists(atPath: $0 + "/WorkBuddy.app")
        }
    }
    let prefs: Preferences
    private var connection: Task<Void?,Never>?
    private var pendingInstallVerification = Set<SetupTool>()

    init(prefs: Preferences) { self.prefs = prefs }

    static func probe(_ tool:SetupTool,path:String,versionTimeout: Int = 12) async -> ToolState {
        guard FileManager.default.isExecutableFile(atPath:path) else { return ToolState(path:"") }
        guard let version = try? await SetupCLI.run(path,["--version"],seconds:versionTimeout,mergeErrors:true), version.status == 0,
              !version.output.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return ToolState(path:path) }
        if tool == .lark {
            let requirements = [
                (["auth","status","--help"], ["--json","--verify"]),
                (["auth","login","--help"], ["--json","--scope","--no-wait","--device-code"]),
                (["config","init","--help"], ["--new","--name"])
            ]
            for (args, flags) in requirements {
                guard let help = try? await SetupCLI.run(path,args,seconds:6,mergeErrors:true), help.status == 0,
                      flags.allSatisfy({help.output.contains($0)}) else { return ToolState(path:path) }
            }
        }
        if tool == .codebuddy {
            guard let help = try? await SetupCLI.run(path, ["--help"], seconds: 12, mergeErrors:true),
                  help.status == 0, help.output.contains("--resume"), help.output.contains("stream-json") else { return ToolState(path:path) }
        }
        if tool == .opencode, version.output.range(of: #"(?<![0-9.])([2-9]|[1-9][0-9]+)\.\d+\."#,options:.regularExpression) != nil {
            guard let result = try? await SetupCLI.run(path, ["auth","list","--format","json","--standalone"], seconds: 10), result.status == 0,
                  let connections = try? JSONSerialization.jsonObject(with:Data(result.output.utf8)) as? [Any] else {
                return ToolState(path:path,runnable:true)
            }
            return ToolState(path:path,runnable:true,login:!connections.isEmpty)
        }
        return ToolState(path:path,runnable:true,login:await loginState(tool, path: path))
    }

    private static func loginState(_ tool: SetupTool, path: String) async -> Bool? {
        let args: [String]
        switch tool {
        case .codex: args = ["login","status"]
        case .claude: args = ["auth","status","--json"]
        case .opencode: args = ["auth","list"]
        default: return nil
        }
        guard let result = try? await SetupCLI.run(path,args,seconds:5,mergeErrors:tool == .codex) else { return nil }
        if tool == .claude {
            return result.object?["loggedIn"] as? Bool
        }
        if tool == .opencode {
            if result.status == 0, result.output.range(of:#"[1-9][0-9]*\s+(credentials?|environment variables?)"#,options:.regularExpression) != nil {
                return true
            }
            return nil
        }
        let report = result.output.lowercased()
        if report.contains("not logged in") { return false }
        if report.contains("logged in") && result.status == 0 { return true }
        return nil
    }

    private static func firstRunnable(_ tool: SetupTool, paths: [String], versionTimeout: Int = 12) async -> ToolState {
        for path in paths {
            let state = await probe(tool, path: path, versionTimeout: versionTimeout)
            if state.runnable { return state }
        }
        return ToolState(path: paths.first ?? "")
    }

    func refreshAgentLogin(_ tool: SetupTool) async {
        guard var state = tools[tool], state.runnable else { return }
        state = await Self.probe(tool, path: state.path)
        tools[tool] = state
    }

    func refreshLark(verify: Bool = true) async {
        let paths = toolCandidates(.lark)
        let state = await Self.firstRunnable(.lark, paths: paths)
        remember(state, for: .lark, preferredPath: paths.first)
        accountLabel = ""
        larkProfiles = []
        guard state.runnable else { lark = nil; return }
        if let profiles = try? await SetupCLI.run(state.path, ["profile","list"], seconds: 6),
           let entries = try? JSONSerialization.jsonObject(with:Data(profiles.output.utf8)) as? [[String:Any]] {
            larkProfiles = entries.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
        }
        lark = await LarkConnection.status(state.path, profile:prefs.larkProfile, verify:verify) { [weak self] in self?.accountLabel = $0 }
    }

    private func toolCandidates(_ tool: SetupTool) -> [String] {
        InstalledTool.candidates(tool.rawValue, override: prefs.toolPaths[tool.rawValue] ?? "")
    }

    private func remember(_ state: ToolState, for tool: SetupTool, preferredPath: String?) {
        tools[tool] = state
        if state.runnable, preferredPath != state.path {
            prefs.toolPaths[tool.rawValue] = state.path
        }
    }
    func agentReady(_ tool:SetupTool) -> Bool {
        guard let state = tools[tool], state.runnable, tool != .lark else { return false }
        if let login = state.login { return login }
        return [.opencode,.codebuddy].contains(tool) && prefs.confirmedAgentPaths[tool.rawValue] == state.path
    }
    func scan(verifyLark:Bool = true, agentsOnly:Bool = false) async {
        guard !connecting, !scanning else { return }
        scanning = true
        let candidates = (agentsOnly ? SetupTool.agents : SetupTool.allCases).map { ($0,toolCandidates($0)) }
        let profile = prefs.larkProfile
        let detected = await withTaskGroup(of:(SetupTool,ToolState).self,returning:[SetupTool:ToolState].self) { group in
            for (tool,paths) in candidates { group.addTask { (tool,await Self.firstRunnable(tool,paths:paths)) } }
            var found = [SetupTool:ToolState]()
            for await (tool,state) in group { found[tool] = state }
            return found
        }
        for (tool, paths) in candidates {
            if let state = detected[tool] { remember(state, for: tool, preferredPath: paths.first) }
        }
        if agentsOnly { scanning = false; return }
        if let cli = detected[.lark], cli.runnable {
            lark = await LarkConnection.status(cli.path,profile:profile,verify:verifyLark)
        } else { lark = nil }
        scanning = false
    }

    func needsInstallVerification(_ tool: SetupTool) -> Bool {
        pendingInstallVerification.contains(tool)
    }

    func install(_ tool:SetupTool, verifyLark: Bool = true) async -> Bool {
        if needsInstallVerification(tool) { return await verifyInstalled(tool, verifyLark: verifyLark) }
        guard let runtime = Bundle.main.url(forAuxiliaryExecutable: "web-search-node"),
              let npm = Bundle.main.resourceURL?.appendingPathComponent("npm/bin/npm-cli.js"),
              FileManager.default.isReadableFile(atPath: npm.path) else {
            note = "缺少安装组件，请重新安装 WeiSearch。"
            return false
        }
        let prefix = InstalledTool.installPrefix
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("WeiSearch-install-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        do {
            let result = try await SetupCLI.run(runtime.path, [
                npm.path, "install", "--global", "--prefix", prefix.path,
                "--cache", cache.path, "--registry", "https://registry.npmjs.org/",
                "--userconfig", "/dev/null", "--globalconfig", cache.appendingPathComponent("global.npmrc").path,
                "--no-audit", "--no-fund", "--include=optional", "--ignore-scripts=false", tool.package
            ], seconds: 240)
            guard result.status == 0 else {
                note = "\(tool.title) 安装失败。请检查网络和当前账号的目录权限后重试。"
                return false
            }
            pendingInstallVerification.insert(tool)
            if await verifyInstalled(tool, verifyLark: verifyLark) { return true }
            guard !Task.isCancelled else { return false }
            try await Task.sleep(for: .milliseconds(500))
            return await verifyInstalled(tool, verifyLark: verifyLark)
        } catch {
            note = "无法启动 \(tool.title) 安装，请重试。"
            return false
        }
    }

    private func verifyInstalled(_ tool: SetupTool, verifyLark: Bool) async -> Bool {
        let installed = await Self.firstRunnable(tool, paths: InstalledTool.managedCandidates(tool.rawValue),
                                                 versionTimeout: 20)
        guard installed.runnable else {
            note = "\(tool.title) 已下载，本机还没能运行它。可重新校验已安装的命令。"
            return false
        }
        pendingInstallVerification.remove(tool)
        tools[tool] = installed
        prefs.toolPaths[tool.rawValue] = installed.path
        if tool == .lark {
            lark = await LarkConnection.status(installed.path, profile: prefs.larkProfile, verify: verifyLark)
        }
        return true
    }
    func login(_ tool:SetupTool) async -> Bool {
        guard let state = tools[tool], state.runnable else { return false }
        do {
            let command = ([state.path]+tool.loginArguments).map(ToolTerminal.quote).joined(separator:" ")
            try await ToolTerminal.open("exec "+command, searchPath: InstalledTool.path(for: state.path))
            note = "在终端完成 \(tool.title) 的登录或服务配置。"
            return true
        } catch { note = "无法打开 \(tool.title) 的登录入口。"; return false }
    }
    private func showCode(_ url:String,path:String,instruction:String) async {
        guard !Task.isCancelled, link != url else { return }
        link = url
        note = instruction
        qr = nil
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? FileManager.default.removeItem(at:temporary) }
            let result = try await SetupCLI.run(path,["auth","qrcode",url,"--size","480","--output","authorization.png"],directory:temporary)
            if result.status == 0, link == url, !Task.isCancelled {
                qr = (try? Data(contentsOf:temporary.appendingPathComponent("authorization.png"))).flatMap(NSImage.init(data:))
            }
        } catch { /* The authorization link remains available. */ }
        if !Task.isCancelled, link == url, qr == nil {
            note = "无法生成二维码。请打开下面的飞书官方页面，完成后回到这里。"
        }
    }
    func connect(createApp: Bool = false, reauthorize: Bool = false) async -> Bool {
        guard !scanning, !connecting, let tool = tools[.lark], tool.runnable else { return false }
        connecting = true
        larkStep = .checking
        larkExpiry = nil
        note = "正在获取飞书授权链接…"
        let task = Task { [weak self] in await self?.connectLark(tool.path, createApp:createApp, reauthorize:reauthorize) }
        connection = task
        await task.value
        return task.isCancelled == false && lark == .ready && authorizationSucceeded
    }
    func cancel() {
        connection?.cancel()
        link = nil
        qr = nil
    }
    private var authorizationSucceeded = false
    private func connectLark(_ path:String, createApp:Bool, reauthorize:Bool) async {
        authorizationSucceeded = false
        defer { connecting = false; link = nil; qr = nil; connection = nil; larkExpiry = nil }
        do {
            var state = await LarkConnection.status(path,profile:prefs.larkProfile)
            try Task.checkCancellation()
            if state == .unconfigured {
                guard createApp, larkProfiles.isEmpty, prefs.larkProfile.isEmpty else {
                    lark = state
                    note = "请先确认飞书应用配置。"
                    return
                }
                larkStep = .application
                note = "正在获取飞书应用配置二维码…"

                let result = try await SetupCLI.run(path,["config","init","--new","--name",LarkConnection.defaultProfile],seconds:300,mergeErrors:true) { [weak self] text in
                    if let url = LarkConnection.verificationURL(in:text) {
                        await self?.showCode(url,path:path,instruction:"使用飞书扫码或打开链接，完成应用配置。")
                    }
                }
                try Task.checkCancellation()
                guard result.status == 0 else {
                    note = "飞书应用配置未完成。请检查扫码是否过期、网络或组织审批状态。"
                    return
                }
                prefs.larkProfile = LarkConnection.defaultProfile
                if !larkProfiles.contains(LarkConnection.defaultProfile) { larkProfiles.append(LarkConnection.defaultProfile) }
                link = nil
                qr = nil
                larkStep = .documents
                note = "应用已创建，正在获取新的文档授权码…"
                state = await LarkConnection.status(path,profile:prefs.larkProfile)
            }
            try Task.checkCancellation()
            lark = state
            if state == .ready && !reauthorize { authorizationSucceeded = true; note = "飞书已连接。"; return }
            if state == .unconfigured { note = "未找到完成配置的飞书应用，请重新检测。"; return }
            if state == .unavailable {
                note = "暂时无法验证飞书账号。请检查网络、CLI 版本或组织访问设置。"
                return
            }
            larkStep = .documents
            note = "应用已配置，正在获取文档授权码…"
            let missing: [String]
            if case let .missing(scopes) = state { missing = scopes } else { missing = LarkConnection.scopes }
            let profile = prefs.larkProfile
            let begin = try await SetupCLI.run(path,LarkConnection.arguments(["auth","login","--scope",missing.joined(separator:","),"--no-wait","--json"],profile:profile))
            guard begin.status == 0, let object = begin.object,
                  let value = (object["verification_url"] ?? object["verification_uri_complete"]) as? String, let url = LarkConnection.verificationURL(in:value),
                  let code = object["device_code"] as? String, !code.isEmpty else {
                let diagnostic = (begin.output + begin.diagnostics).lowercased()
                if diagnostic.contains("secret") && (diagnostic.contains("missing") || diagnostic.contains("not found")) {
                    note = "这台 Mac 缺少飞书应用凭据。请在本机重新配置飞书应用或联系管理员，然后重新检测。"
                } else {
                    note = "飞书未返回授权链接。请检查应用配置、网络或组织审批，再重新检测。"
                }
                return
            }
            try Task.checkCancellation()
            let expiration = min(max(object["expires_in"] as? Int ?? 300,30),600)
            larkExpiry = Date().addingTimeInterval(Double(expiration))
            await showCode(url,path:path,instruction:createApp ? "请用同一组织的飞书再扫一次新码，确认文档权限。不会重复创建应用。" : "请用飞书扫描此码，确认文档搜索和正文读取权限。不会创建应用。")
            try Task.checkCancellation()
            let result = try await SetupCLI.run(path,LarkConnection.arguments(["auth","login","--device-code",code,"--json"],profile:profile),seconds:expiration)
            try Task.checkCancellation()
            link = nil; qr = nil
            guard let authorizedUser = LarkConnection.completedUser(result) else {
                note = state == .ready ? "本次重新授权未完成。可重新检测原账号的授权状态。" : "飞书应用已保留。文档授权未完成，请重新扫码或检查组织审批状态。"
                return
            }
            note = "正在验证账号和文档权限…"
            lark = await LarkConnection.status(path,profile:profile,expectedUser:authorizedUser) { [weak self] in self?.accountLabel = $0 }
            try Task.checkCancellation()
            if lark == .ready { authorizationSucceeded = true; note = "飞书已连接，文档搜索和正文权限已验证。" }
            else { note = "授权已返回，但暂未验证通过。请重新检测或联系组织管理员。" }
        } catch is CancellationError {
            note = "已取消本次连接。"
        } catch {
            note = "无法完成飞书连接。请检查 CLI、网络或重新发起授权。"
        }
    }

}
