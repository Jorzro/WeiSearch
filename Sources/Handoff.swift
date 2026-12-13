import CFNetwork
import SQLite3
import ImageIO
import UniformTypeIdentifiers
import AppKit
import Darwin
import Foundation

private struct HandoffRecord: Codable {
    var agent: String
    var executable: String
    var workspace: URL
    var createdAt: Date?
    var failureReason: String?
    var completed: Bool?
    var session: String?
}

private func agentErrorCategory(_ text: String) -> String? {
    let detail = text.lowercased()
    if detail.contains("api_key_expired") || (detail.contains("api key") && detail.contains("expired")) {
        return "API Key 已过期，请更新当前服务商的密钥"
    }
    if ["model_not_found", "model is not supported", "unknown model", "model_not_supported"].contains(where: detail.contains) { return "当前工具或账号不支持所选模型，请检查 CLI 版本和模型设置" }
    if ["401", "403", "unauthorized", "authentication", "login", "api key"].contains(where: detail.contains) { return "认证或访问权限错误" }
    if ["quota", "429", "rate limit", "credit"].contains(where: detail.contains) { return "额度或速率限制" }
    if ["connect", "timed out", "timeout", "network", "transport"].contains(where: detail.contains) { return "上游网络连接失败" }
    return nil
}

/// GUI launches don't inherit terminal proxy exports. Codex's WebSocket client
/// needs an explicit proxy to follow a local macOS proxy. Respect user overrides.
private func useSystemProxyForCodex(_ env: inout [String: String]) {
    guard ["HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"].allSatisfy({ env[$0] == nil }),
          let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
          let url = URL(string: "https://chatgpt.com"),
          let first = (CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as NSArray).firstObject as? NSDictionary,
          first[kCFProxyTypeKey] as? String == kCFProxyTypeHTTPS as String,
          let host = first[kCFProxyHostNameKey] as? String, ["localhost", "127.0.0.1", "::1"].contains(host),
          let port = first[kCFProxyPortNumberKey] as? Int, (1...65535).contains(port) else { return }
    let address = host == "::1" ? "[::1]" : host
    env["HTTPS_PROXY"] = "http://\(address):\(port)"
    let exceptions = (settings as NSDictionary)[kCFNetworkProxiesExceptionsList] as? [String] ?? []
    let local = ["localhost", "127.0.0.1", "::1"]
    let bypass = exceptions.map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }
    let existing = env["NO_PROXY"] ?? env["no_proxy"] ?? ""
    env["NO_PROXY"] = ([existing] + local + bypass).filter { !$0.isEmpty }.joined(separator: ",")
}

/// Some Codex builds publish thread.started before the desktop can display
/// the first message. Probe only this thread's readiness, never its contents.
/// Missing or changed local indexes fall back to CLI activity / completion.
private func codexThreadVisible(_ id: String, home: URL) -> Bool {
    let index = home.appendingPathComponent("state_5.sqlite")
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(index.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
    var statement: OpaquePointer?
    let query = "SELECT 1 FROM threads WHERE id = ? AND length(first_user_message) > 0"
    return id.withCString { value in
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK
            && sqlite3_bind_text(statement, 1, value, -1, nil) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW
    }
}

@MainActor final class AgentHandoff: ObservableObject {
    private let folder: URL
    private var processes: [UUID: Process] = [:]
    private var readyToOpen = Set<UUID>()
    var hasActiveTasks: Bool { processes.values.contains { $0.isRunning } }

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VibeCoding/Handoffs")) {
        self.folder = folder
    }

    func terminateRunningProcess() {
        for process in processes.values where process.isRunning { process.terminate() }
    }
    static func requiresVerification(_ error: Error) -> Bool {
        let native = error as NSError
        return native.domain == "AgentHandoff" && native.code == 2
    }
    private func failure(_ message: String, reverify: Bool = false) -> NSError {
        NSError(domain: "AgentHandoff", code: reverify ? 2 : 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func file(_ key: UUID) -> URL { folder.appendingPathComponent(key.uuidString + ".json") }
    func hasRecord(key: UUID) -> Bool { FileManager.default.fileExists(atPath: file(key).path) }
    func sessionID(key: UUID) -> String? { (try? record(key))?.session }
    func failed(key: UUID) -> Bool { (try? record(key))?.completed == false }
    func latestSessionKey() -> UUID? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return nil }
        return files.compactMap { url -> (UUID, Date)? in
            guard url.pathExtension == "json", let key = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let entry = try? record(key), let tool = SetupTool(rawValue: entry.agent),
                  let id = entry.session, validSession(id, tool),
                  let date = entry.createdAt ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) else { return nil }
            return (key, date)
        }.max { $0.1 < $1.1 }?.0
    }
    private func record(_ key: UUID) throws -> HandoffRecord {
        try JSONDecoder().decode(HandoffRecord.self, from: Data(contentsOf: file(key)))
    }
    func submit(key: UUID, agent: String, executable: String, workspace: URL, prompt: String, images: [URL], model: String = "", expectedReply: String? = nil,
                onProgress: @MainActor (String) -> Void = { _ in },
                onSession: @MainActor (String) -> Void = { _ in },
                onCodexReady: @MainActor () -> Void = {}) async throws -> String {
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: file(key).path) {
            let previous = try record(key)
            guard previous.completed == true, let id = previous.session else {
                let nextStep = previous.session == nil ? "请在 Agent 历史中核对本次提交。" : "可打开原会话查看。"
                throw failure((previous.failureReason ?? "已有提交，首轮未确认成功") + "。" + nextStep)
            }
            return id
        }
        guard let tool = SetupTool(rawValue:agent), tool.available else { throw failure("此 Agent 暂不支持新任务") }
        let testing = expectedReply != nil
        let binary = executable
        guard FileManager.default.isExecutableFile(atPath:binary) else { throw failure("找不到可执行文件") }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = InstalledTool.path(for: binary)
        env["PWD"] = workspace.path
        if tool == .codex { useSystemProxyForCodex(&env) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var entry = HandoffRecord(agent: agent, executable: binary, workspace: workspace, createdAt: Date())
        let candidate = UUID().uuidString.lowercased()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        for image in images where !FileManager.default.isReadableFile(atPath: image.path) { throw failure("无法读取图片") }
        let attachments = try await Task.detached {
            try images.enumerated().map { index, url -> URL in
                if ["png","jpeg","jpg","gif","webp"].contains(url.pathExtension.lowercased()) { return url }
                let destination = temp.appendingPathComponent("attachment-\(index).png")
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let output = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileReadCorruptFile) }
                CGImageDestinationAddImageFromSource(output, source, 0, nil)
                guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
                return destination
            }
        }.value
        let input: Data = try await Task.detached {
            if tool == .codex || tool == .opencode { return Data(prompt.utf8) }
            var content: [[String: Any]] = []
            for image in attachments {
                let mime = ["png":"image/png","jpg":"image/jpeg","jpeg":"image/jpeg","gif":"image/gif","webp":"image/webp"][image.pathExtension.lowercased()]
                guard let mime else { throw CocoaError(.fileReadUnsupportedScheme) }
                content.append(["type":"image","source":["type":"base64","media_type":mime,"data":try Data(contentsOf: image).base64EncodedString()]])
            }
            content.append(["type":"text","text":prompt])
            return try JSONSerialization.data(withJSONObject:["type":"user","message":["role":"user","content":content]]) + Data([10])
        }.value
        let stdin = temp.appendingPathComponent("input")
        try input.write(to: stdin)
        let output = temp.appendingPathComponent("output")
        let diagnostics = temp.appendingPathComponent("diagnostics")
        try Data().write(to: output)
        try Data().write(to: diagnostics)
        let stdout = try FileHandle(forWritingTo: output)
        let stderr = try FileHandle(forWritingTo: diagnostics)
        let outputReader = try FileHandle(forReadingFrom: output)
        let diagnosticReader = try FileHandle(forReadingFrom: diagnostics)
        defer {
            for handle in [stdout, stderr, outputReader, diagnosticReader] { try? handle.close() }
        }
        let process = Process()
        process.environment = env
        process.currentDirectoryURL = workspace
        process.executableURL = URL(fileURLWithPath: binary)
        let override = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelArguments = override.isEmpty ? [] : ["--model", override]
        switch tool {
        case .codex:
            let options = testing ? ["--ephemeral","--sandbox","read-only"] : []
            process.arguments = ["exec","--skip-git-repo-check","--json"] + options + modelArguments + attachments.flatMap { ["--image",$0.path] } + ["--","-"]
        case .claude:
            let options = testing ? ["--no-session-persistence","--tools","","--strict-mcp-config"] : []
            process.arguments = ["-p","--input-format","stream-json","--output-format","stream-json","--verbose","--session-id",candidate] + options + modelArguments
        case .codebuddy:
            process.arguments = ["-p","--input-format","stream-json","--output-format","stream-json","--verbose"] + modelArguments
        case .opencode:
            let options = testing ? ["--archived"] : []
            process.arguments = ["run","--standalone","--format","json"] + options + modelArguments + attachments.flatMap { ["--file",$0.path] } + ["--"]
        case .lark: throw failure("未知 Agent")
        }
        process.standardInput = try FileHandle(forReadingFrom: stdin)
        // Regular files let us stop waiting even when a CLI child inherits its output.
        process.standardOutput = stdout
        process.standardError = stderr
        try Task.checkCancellation()
        try JSONEncoder().encode(entry).write(to: file(key), options: .withoutOverwriting)
        do { try process.run() } catch { try FileManager.default.removeItem(at: file(key)); throw error }
        processes[key] = process
        defer { processes[key] = nil; readyToOpen.remove(key) }
        let codexHome = env["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        var announced = false
        var hasActivity = false
        var confirmed = false
        var waitingNotice = false
        var reportedError: String?
        var invalidConnection = false
        var testReply = ""
        func receive(_ line: Data.SubSequence) throws {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            let error = event["error"] as? [String: Any]
            let kind = event["type"] as? String ?? ""
            let subtype = event["subtype"] as? String ?? ""
            let errors = event["errors"] as? [String] ?? []
            let failed = ["error", "turn.failed"].contains(kind) || event["is_error"] as? Bool == true
                || (kind == "result" && (subtype.hasPrefix("error") || !errors.isEmpty))
            if tool == .codex, kind.hasPrefix("item."), let item = event["item"] as? [String: Any],
               let type = item["type"] as? String, type != "error" { hasActivity = true }
            if testing, !failed {
                if tool == .codex, kind == "item.completed", let item = event["item"] as? [String: Any],
                   item["type"] as? String == "agent_message" { testReply = item["text"] as? String ?? "" }
                if (tool == .claude || tool == .codebuddy), kind == "result" { testReply = event["result"] as? String ?? "" }
                if tool == .opencode, kind == "text", let part = event["part"] as? [String: Any] {
                    testReply += part["text"] as? String ?? ""
                }
            }
            if failed {
                // WorkBuddy can exit 0 with result.errors, and OpenCode can put
                // the HTTP status only in error.data. Never surface raw payloads.
                let data = error?["data"] as? [String: Any]
                let details: [String?] = [event["message"] as? String, event["result"] as? String,
                    event["error"] as? String, error?["message"] as? String, data?["message"] as? String,
                    (data?["statusCode"] as? NSNumber)?.stringValue, data?["responseBody"] as? String,
                    errors.joined(separator: " ")]
                let detail = details.compactMap { $0 }.joined(separator: " ")
                if kind == "error", tool == .codex, detail.lowercased().contains("reconnecting") {
                    onProgress("正在重连 \(tool.title)…")
                    return
                }
                let category = agentErrorCategory(detail)
                invalidConnection = category != nil && category != "上游网络连接失败"
                if tool == .codebuddy, category == "认证或访问权限错误" {
                    reportedError = "WorkBuddy 命令行未登录或无权限，请在命令行执行 /login"
                } else {
                    reportedError = category ?? reportedError ?? "Agent 报告执行失败"
                }
            } else if tool == .codex && kind == "turn.completed" {
                reportedError = nil
                confirmed = true
            } else if (tool == .claude || tool == .codebuddy) && kind == "result" {
                confirmed = true
            } else if tool == .opencode, kind == "step_finish",
                      let part = event["part"] as? [String: Any], part["reason"] as? String == "stop" {
                confirmed = true
            }
            guard entry.session == nil else { return }
            let id = event[tool == .codex ? "thread_id" : tool == .opencode ? "sessionID" : "session_id"]
            let session = id as? String ?? (tool == .codebuddy ? event["sessionId"] as? String : nil)
            if let session, validSession(session,tool) {
                entry.session = session
                try JSONEncoder().encode(entry).write(to: file(key), options:.atomic)
            }
        }
        let clock = ContinuousClock()
        // A long first turn is normal. Bound only the wait for a session ID.
        let started = clock.now
        let startupDeadline = started.advanced(by: .seconds(90))
        var nextProbe = started
        var indexedAt: ContinuousClock.Instant?
        var pending = Data()
        func readEvents() throws {
            guard let bytes = try outputReader.read(upToCount: 65536), !bytes.isEmpty else { return }
            pending.append(bytes)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 10) {
                try receive(pending[start..<newline])
                start = pending.index(after: newline)
            }
            pending.removeSubrange(..<start)
        }
        func drainOutput() throws {
            let offset = try outputReader.offset()
            let end = try outputReader.seekToEnd()
            try outputReader.seek(toOffset: offset)
            while try outputReader.offset() < end {
                let before = try outputReader.offset()
                try readEvents()
                if try outputReader.offset() == before { break }
            }
            if !pending.isEmpty { try receive(pending[...]); pending.removeAll() }
        }
        do {
            while process.isRunning {
                try Task.checkCancellation()
                try readEvents()
                if let reportedError { throw failure(reportedError) }
                if testing, clock.now >= started.advanced(by: .seconds(150)) {
                    throw failure("测试超时，请检查网络和服务状态")
                }
                if let id = entry.session, !announced {
                    announced = true
                    onSession(id)
                }
                if tool == .codex, let id = entry.session, !readyToOpen.contains(key), clock.now >= nextProbe {
                    nextProbe = clock.now.advanced(by: .milliseconds(400))
                    if indexedAt == nil, !hasActivity, !confirmed,
                       await Task.detached(operation: { codexThreadVisible(id, home: codexHome) }).value {
                        indexedAt = clock.now
                    }
                    try Task.checkCancellation()
                    // Desktop can retain the initial snapshot of an exec thread.
                    // Prefer its first output, but never wait out a long generation.
                    let ready = indexedAt.map { clock.now >= $0.advanced(by: .seconds(4)) } ?? false
                    if ready || hasActivity || confirmed {
                        readyToOpen.insert(key)
                        onCodexReady()
                    }
                }
                if !waitingNotice, entry.session == nil, clock.now >= started.advanced(by: .seconds(6)) {
                    waitingNotice = true
                    onProgress("等待 \(tool.title) 返回会话编号，请查看是否有系统权限或登录提示。")
                }
                if entry.session == nil && clock.now >= startupDeadline {
                    throw failure(reportedError ?? "90 秒内未收到会话编号，请检查系统权限、登录和网络")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            try drainOutput()
        } catch {
            let cancelled = error is CancellationError
            if process.isRunning {
                process.terminate()
                await Task.detached {
                    try? await Task.sleep(for: .milliseconds(500))
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }.value
            }
            // The CLI can publish the ID between a stop request and termination.
            try? drainOutput()
            let reason = cancelled ? "已停止 Agent 任务" : reportedError ?? error.localizedDescription
            entry.failureReason = reason
            entry.completed = false
            try JSONEncoder().encode(entry).write(to: file(key), options: .atomic)
            throw failure(reason + "。", reverify: invalidConnection)
        }
        let diagnosticSize = try diagnosticReader.seekToEnd()
        try diagnosticReader.seek(toOffset: diagnosticSize > 65536 ? diagnosticSize - 65536 : 0)
        let stderrCategory = agentErrorCategory(String(decoding: try diagnosticReader.readToEnd() ?? Data(), as: UTF8.self))
        guard process.terminationStatus == 0, reportedError == nil, confirmed, let id = entry.session else {
            let reason = reportedError ?? stderrCategory ?? (process.terminationStatus == 0
                ? "未收到 Agent 首轮完成回执" : "Agent 首轮未完成（退出码 \(process.terminationStatus)）")
            entry.failureReason = reason
            entry.completed = false
            try JSONEncoder().encode(entry).write(to: file(key), options: .atomic)
            let next = entry.session == nil ? "。请在 Agent 历史中核对本次提交。" : "。已保留会话，可打开原会话查看。"
            throw failure(reason + (testing ? "。" : next), reverify: invalidConnection || (stderrCategory != nil && stderrCategory != "上游网络连接失败"))
        }
        if let expectedReply, testReply.trimmingCharacters(in:.whitespacesAndNewlines) != expectedReply {
            throw failure("没有收到预期测试回复，请检查所选模型。")
        }
        entry.completed = true
        try JSONEncoder().encode(entry).write(to: file(key), options:.atomic)
        return id
    }
    private func validSession(_ id:String, _ tool:SetupTool) -> Bool {
        if tool == .opencode { return id.range(of:#"^ses_[A-Za-z0-9_-]{1,128}$"#,options:.regularExpression) != nil }
        if tool == .codebuddy { return id.range(of:#"^[A-Za-z0-9][A-Za-z0-9_:-]{0,127}$"#,options:.regularExpression) != nil }
        return UUID(uuidString:id) != nil
    }
    func openLiveCodex(key: UUID) -> Bool {
        guard let entry = try? record(key), entry.agent == "codex",
              let id = entry.session, validSession(id, .codex),
              let url = URL(string: "codex://threads/" + id),
              NSWorkspace.shared.urlForApplication(toOpen:url) != nil else { return false }
        return NSWorkspace.shared.open(url)
    }

    func reopen(key: UUID) async throws {
        let entry = try record(key)
        guard let tool = SetupTool(rawValue:entry.agent), let id = entry.session, validSession(id,tool) else {
            throw failure("提交结果待确认，请在 Agent 历史中查看。")
        }
        if tool == .codex, processes[key] != nil, !readyToOpen.contains(key) {
            throw failure("正在准备会话内容，请稍后打开。")
        }
        if tool == .codex, openLiveCodex(key: key) { return }
        // Don't start a competing interactive writer on a live CLI session.
        guard processes[key] == nil else {
            throw failure("会话已创建，首轮仍在命令行执行。结束后可在终端继续。")
        }
        let arguments: [String]
        switch tool {
        case .codex: arguments = ["resume",id]
        case .opencode: arguments = ["--session",id]
        case .claude, .codebuddy: arguments = ["--resume",id]
        case .lark: throw failure("未知 Agent")
        }
        guard FileManager.default.isExecutableFile(atPath: entry.executable) else {
            throw failure("原会话对应的命令行工具已移除，请重新配置。")
        }
        try await ToolTerminal.open("cd -- " + ToolTerminal.quote(entry.workspace.path) + " || exit 1\nexec "
                                    + ([entry.executable]+arguments).map(ToolTerminal.quote).joined(separator:" "),
                                    searchPath: InstalledTool.path(for: entry.executable))
    }
}
