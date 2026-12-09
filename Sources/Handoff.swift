import ImageIO
import UniformTypeIdentifiers
import AppKit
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
    if ["model_not_found", "model is not supported"].contains(where: detail.contains) { return "当前账号不支持所选模型，请检查模型设置" }
    if ["401", "403", "unauthorized", "authentication", "login", "api key"].contains(where: detail.contains) { return "认证或访问权限错误" }
    if ["quota", "429", "rate limit", "credit"].contains(where: detail.contains) { return "额度或速率限制" }
    if ["connect", "timed out", "timeout", "network", "transport"].contains(where: detail.contains) { return "上游网络连接失败" }
    return nil
}

@MainActor final class AgentHandoff: ObservableObject {
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VibeCoding/Handoffs")
    private func failure(_ message: String) -> NSError {
        NSError(domain: "AgentHandoff", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func file(_ key: UUID) -> URL { folder.appendingPathComponent(key.uuidString + ".json") }
    func hasRecord(key: UUID) -> Bool { FileManager.default.fileExists(atPath: file(key).path) }
    func sessionID(key: UUID) -> String? { (try? record(key))?.session }
    func latestSessionKey() -> UUID? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return nil }
        return files.compactMap { url -> (UUID, Date)? in
            guard url.pathExtension == "json", let key = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let entry = try? record(key), entry.session != nil, entry.completed != nil,
                  let date = entry.createdAt ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) else { return nil }
            return (key, date)
        }.max { $0.1 < $1.1 }?.0
    }
    private func record(_ key: UUID) throws -> HandoffRecord {
        try JSONDecoder().decode(HandoffRecord.self, from: Data(contentsOf: file(key)))
    }
    func submit(key: UUID, agent: String, executable: String, workspace: URL, prompt: String, images: [URL], model: String = "") async throws -> String {
        if FileManager.default.fileExists(atPath: file(key).path) {
            let previous = try record(key)
            guard previous.completed == true, let id = previous.session else {
                let nextStep = previous.session == nil ? "请在 Agent 历史中核对本次提交。" : "可打开原会话查看。"
                throw failure((previous.failureReason ?? "已有提交，首轮未确认成功") + "。" + nextStep)
            }
            return id
        }
        guard let tool = SetupTool(rawValue:agent), tool != .lark else { throw failure("未知 Agent") }
        let binary = InstalledTool.resolve(agent,override:executable)
        guard FileManager.default.isExecutableFile(atPath:binary) else { throw failure("找不到可执行文件") }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = InstalledTool.path(for: binary)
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
        let process = Process()
        process.environment = env
        process.currentDirectoryURL = workspace
        process.executableURL = URL(fileURLWithPath: binary)
        let override = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelArguments = override.isEmpty ? [] : ["--model", override]
        switch tool {
        case .codex:
            process.arguments = ["exec","--skip-git-repo-check","--json"] + modelArguments + attachments.flatMap { ["--image",$0.path] } + ["--","-"]
        case .claude:
            process.arguments = ["-p","--input-format","stream-json","--output-format","stream-json","--verbose","--session-id",candidate] + modelArguments
        case .codebuddy:
            process.arguments = ["-p","--input-format","stream-json","--output-format","stream-json","--verbose"] + modelArguments
        case .opencode:
            process.arguments = ["run","--format","json"] + modelArguments + attachments.flatMap { ["--file",$0.path] } + ["--"]
        case .lark: throw failure("未知 Agent")
        }
        process.standardInput = try FileHandle(forReadingFrom: stdin)
        let pipe = Pipe()
        process.standardOutput = pipe
        let diagnostics = Pipe()
        process.standardError = diagnostics
        try JSONEncoder().encode(entry).write(to: file(key), options: .withoutOverwriting)
        do { try process.run() } catch { try FileManager.default.removeItem(at: file(key)); throw error }
        let diagnosticResult = Task.detached { () -> String? in
            var category: String?
            while let bytes = try? diagnostics.fileHandleForReading.read(upToCount: 8192), !bytes.isEmpty {
                if let found = agentErrorCategory(String(decoding: bytes, as: UTF8.self)) { category = found }
            }
            return category
        }
        let deadline = Task {
            try await Task.sleep(nanoseconds: 600_000_000_000)
            if process.isRunning { process.terminate() }
        }
        defer { deadline.cancel() }
        var reportedError: String?
        for try await line in pipe.fileHandleForReading.bytes.lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let error = event["error"] as? [String: Any]
            let detail = event["message"] as? String ?? error?["message"] as? String
                ?? (error?["data"] as? [String: Any])?["message"] as? String ?? event["result"] as? String ?? ""
            if ["error","turn.failed"].contains(event["type"] as? String ?? "") || event["is_error"] as? Bool == true {
                reportedError = agentErrorCategory(detail) ?? "Agent 报告执行失败"
            }
            if event["type"] as? String == "turn.completed" { reportedError = nil }
            guard entry.session == nil else { continue }
            let id = event[tool == .codex ? "thread_id" : tool == .opencode ? "sessionID" : "session_id"]
            let session = id as? String ?? (tool == .codebuddy ? event["sessionId"] as? String : nil)
            if let session, validSession(session,tool) {
                entry.session = session
                try JSONEncoder().encode(entry).write(to: file(key), options:.atomic)
            }
        }
        await Task.detached { process.waitUntilExit() }.value
        let stderrCategory = await diagnosticResult.value
        guard process.terminationStatus == 0, reportedError == nil, let id = entry.session else {
            let reason = reportedError ?? stderrCategory ?? "Agent 首轮未完成（退出码 \(process.terminationStatus)）"
            entry.failureReason = reason
            entry.completed = false
            try JSONEncoder().encode(entry).write(to: file(key), options: .atomic)
            throw failure(reason + (entry.session == nil ? "。请在 Agent 历史中核对本次提交。" : "。已保留会话，可打开原会话查看。"))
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
    func reopen(key: UUID) async throws {
        let entry = try record(key)
        guard entry.completed != nil else { throw failure("会话还未完成交接，请稍后再打开。") }
        guard let tool = SetupTool(rawValue:entry.agent), let id = entry.session, validSession(id,tool) else {
            throw failure("提交结果待确认，请在 Agent 历史中查看。")
        }
        if tool == .codex, NSWorkspace.shared.open(URL(string:"codex://threads/"+id)!) { return }
        let arguments: [String]
        switch tool {
        case .codex: arguments = ["resume",id]
        case .opencode: arguments = ["--session",id]
        case .claude, .codebuddy: arguments = ["--resume",id]
        case .lark: throw failure("未知 Agent")
        }
        try await ToolTerminal.open("cd -- " + ToolTerminal.quote(entry.workspace.path) + " || exit 1\nexec "
                                    + ([entry.executable]+arguments).map(ToolTerminal.quote).joined(separator:" "),
                                    searchPath: InstalledTool.path(for: entry.executable))
    }
}
