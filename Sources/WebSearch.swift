import CFNetwork
import Foundation
import Security

enum WebSearchProvider: String, CaseIterable, Encodable, Identifiable, Sendable {
    case baidu, tavily, bocha, brave, exa

    var id: Self { self }

    var title: String {
        switch self {
        case .baidu: return "百度千帆"
        case .tavily: return "Tavily"
        case .bocha: return "博查 Web Search"
        case .brave: return "Brave Search"
        case .exa: return "Exa"
        }
    }

    var apiKeyURL: URL {
        switch self {
        case .baidu: return URL(string: "https://console.bce.baidu.com/qianfan/ais/console/apiKey")!
        case .tavily: return URL(string: "https://app.tavily.com/home")!
        case .bocha: return URL(string: "https://open.bochaai.com/api-keys")!
        case .brave: return URL(string: "https://api-dashboard.search.brave.com/app/keys")!
        case .exa: return URL(string: "https://dashboard.exa.ai/api-keys")!
        }
    }

    var networkHost: String {
        switch self {
        case .baidu: return "qianfan.baidubce.com"
        case .tavily: return "api.tavily.com"
        case .bocha: return "api.bocha.cn"
        case .brave: return "api.search.brave.com"
        case .exa: return "mcp.exa.ai"
        }
    }
}

@MainActor enum WebSearchCredentials {
    enum AccessError: Error {
        case missing, approvalRequired, deviceMigrationRequired, deviceUnavailable, unavailable
    }
    private static var sessionKeys: [WebSearchProvider: String] = [:]
    private static var attemptedLegacyMigrations: Set<WebSearchProvider> = []
    private static let isAdHocSigned: Bool = {
        var running: SecCode?
        var bundle: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &bundle) == errSecSuccess, let bundle,
              SecCodeCopySigningInformation(bundle, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        // CSCommon.h defines kSecCodeSignatureAdhoc, which isn't imported into Swift.
        let adHocSignatureFlag: UInt32 = 0x0002
        return flags.uint32Value & adHocSignatureFlag != 0
    }()

    private static var prefersDeviceStorage: Bool {
        isAdHocSigned && WebSearchDeviceStore.isAvailable
    }

    static func useForSession(_ key: String, for provider: WebSearchProvider) {
        sessionKeys[provider] = key
    }

    static func isUsingSessionKey(for provider: WebSearchProvider) -> Bool {
        sessionKeys[provider] != nil
    }

    static func usesDeviceStorage(for provider: WebSearchProvider) -> Bool {
        WebSearchDeviceStore.contains(provider)
    }

    static func migrateDeviceKey(for provider: WebSearchProvider) async -> Bool {
        if case .success = keyWithoutPrompt(for: provider) { return true }
        let legacyKey = try? await WebSearchDeviceStore.unlockLegacyKey(provider)
        guard !Task.isCancelled else { return false }
        // A replacement may have been saved while the system dialog was open.
        switch keyWithoutPrompt(for: provider) {
        case .success: return true
        case .failure(.deviceMigrationRequired):
            guard let legacyKey, case .success = saveOnDevice(legacyKey, for: provider) else { return false }
            return true
        case .failure: return false
        }
    }

    private static func accountPreference(_ provider: WebSearchProvider) -> String {
        "webSearchKeychainAccount." + provider.rawValue
    }

    private static func item(_ provider: WebSearchProvider, replacement: UUID? = nil) -> [String: Any] {
        let active = replacement ?? UserDefaults.standard.string(forKey: accountPreference(provider)).flatMap(UUID.init)
        let account = active.map { provider.rawValue + "." + $0.uuidString } ?? provider.rawValue
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "cn.waneyzai.LingSearchDesk") + ".WebSearch",
            kSecAttrAccount as String: account
        ]
    }

    static func key(for provider: WebSearchProvider) -> String? {
        if sessionKeys[provider] != nil || usesDeviceStorage(for: provider) {
            return try? keyWithoutPrompt(for: provider).get()
        }
        guard let key = try? read(item(provider)).get() else { return nil }
        migrateReadableLegacyKey(key, for: provider)
        return key
    }

    static func keyForSearch(for provider: WebSearchProvider) -> Result<String, AccessError> {
        let result = keyWithoutPrompt(for: provider)
        if case .success(let key) = result, sessionKeys[provider] == nil {
            migrateReadableLegacyKey(key, for: provider)
        }
        return result
    }

    private static func migrateReadableLegacyKey(_ key: String, for provider: WebSearchProvider) {
        guard prefersDeviceStorage, !usesDeviceStorage(for: provider),
              attemptedLegacyMigrations.insert(provider).inserted else { return }
        _ = saveOnDevice(key, for: provider)
    }

    static func authorizeLegacyKey(for provider: WebSearchProvider) -> Bool {
        guard !usesDeviceStorage(for: provider),
              case .success(let key) = read(item(provider)),
              case .success = save(key, for: provider) else { return false }
        return true
    }

    static func keyWithoutPrompt(for provider: WebSearchProvider) -> Result<String, AccessError> {
        if let key = sessionKeys[provider] { return .success(key) }
        if usesDeviceStorage(for: provider) {
            do {
                return .success(try WebSearchDeviceStore.readWithoutPrompt(provider))
            } catch WebSearchDeviceStore.StoreError.migrationRequired {
                return .failure(.deviceMigrationRequired)
            } catch {
                return .failure(.deviceUnavailable)
            }
        }
        return withoutPrompt { read(item(provider)) } ?? .failure(.unavailable)
    }

    private static func read(_ item: [String: Any]) -> Result<String, AccessError> {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        switch status {
        case errSecSuccess:
            guard let data = value as? Data,
                  let key = String(data: data, encoding: .utf8), !key.isEmpty else { return .failure(.missing) }
            return .success(key)
        default:
            return .failure(accessError(for: status))
        }
    }

    private static func accessError(for status: OSStatus) -> AccessError {
        switch status {
        case errSecItemNotFound: return .missing
        case errSecAuthFailed, errSecInteractionNotAllowed, errSecInteractionRequired: return .approvalRequired
        default: return .unavailable
        }
    }

    private static func withoutPrompt<T>(_ operation: () -> T) -> T? {
        // Existing items use the file-based login keychain. LAContext does not
        // suppress its signing-change ACL dialog, so scope this process flag
        // to the synchronous lookup and restore it before any settings action.
        var wasAllowed = DarwinBoolean(true)
        guard SecKeychainGetUserInteractionAllowed(&wasAllowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return nil }
        defer { _ = SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue) }
        return operation()
    }

    static func hasKey(for provider: WebSearchProvider) -> Bool {
        if sessionKeys[provider] != nil || usesDeviceStorage(for: provider) { return true }
        return withoutPrompt { SecItemCopyMatching(item(provider) as CFDictionary, nil) == errSecSuccess } ?? false
    }

    static func save(_ key: String, for provider: WebSearchProvider) -> Result<Void, AccessError> {
        let stores: [(String, WebSearchProvider) -> Result<Void, AccessError>]
        if usesDeviceStorage(for: provider) || prefersDeviceStorage {
            // A locally signed build cannot promise future access to a login
            // keychain item created under the current build's designated requirement.
            stores = [saveOnDevice]
        } else if !WebSearchDeviceStore.isAvailable {
            stores = [saveToKeychain]
        } else {
            stores = [saveToKeychain, saveOnDevice]
        }
        for store in stores {
            if case .success = store(key, provider) {
                sessionKeys.removeValue(forKey: provider)
                return .success(())
            }
        }
        return .failure(.unavailable)
    }

    private static func saveOnDevice(_ key: String, for provider: WebSearchProvider) -> Result<Void, AccessError> {
        do {
            try WebSearchDeviceStore.save(key, for: provider)
            return .success(())
        } catch {
            return .failure(.unavailable)
        }
    }

    private static func saveToKeychain(_ key: String, for provider: WebSearchProvider) -> Result<Void, AccessError> {
        withoutPrompt {
            let current = item(provider)
            let replacement: UUID?
            switch read(current) {
            case .success, .failure(.missing): replacement = nil
            // A legacy item can be writable while its read ACL still trusts the
            // older build. Store a user-supplied key separately in that case.
            case .failure(.approvalRequired): replacement = UUID()
            case .failure(let error): return .failure(error)
            }
            let target = replacement.map { item(provider, replacement: $0) } ?? current
            let status = write(key, to: target)
            guard status == errSecSuccess else { return .failure(accessError(for: status)) }
            guard case .success(let saved) = read(target), saved == key else {
                if replacement != nil { SecItemDelete(target as CFDictionary) }
                return .failure(.unavailable)
            }
            if let replacement {
                UserDefaults.standard.set(replacement.uuidString, forKey: accountPreference(provider))
            }
            return .success(())
        } ?? .failure(.unavailable)
    }

    private static func write(_ key: String, to query: [String: Any]) -> OSStatus {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var entry = query
        entry[kSecValueData as String] = data
        return SecItemAdd(entry as CFDictionary, nil)
    }
}

struct WebSearchBatch {
    var state: SearchSourceState = .hidden
    var provider: WebSearchProvider?
    var hits: [SearchHit] = []
    var notice: String?
    var needsSettings = false
    var recovery: WebSearchRecovery?
}

struct WebSearchRecovery: Identifiable {
    enum Authorization {
        case deviceMigration, legacyKeychain
    }

    let id: UUID
    let provider: WebSearchProvider
    let query: String
    var authorization: Authorization?
}

enum WebSearchFailure: String, Error, Sendable {
    case auth, quota, timeout, network, format, service, input, helper

    func message(for provider: WebSearchProvider) -> String {
        switch self {
        case .auth:
            switch provider {
            case .baidu: return "请核对千帆 API Key 和百度 AI 搜索资源。"
            case .brave: return "请核对 API Key 是否属于 Brave Search 方案。"
            default: return "凭据未获授权，请核对该供应商的 API Key。"
            }
        case .quota: return "额度不足或达到限流，请在服务商后台查看用量。"
        case .timeout: return "网页搜索超时，请重试。"
        case .network: return "无法连接搜索服务，请检查网络。"
        case .format: return "搜索服务返回了无法显示的结果。"
        case .service: return "搜索服务暂不可用，请稍后重试。"
        case .input: return "请输入有效的网页搜索词。"
        case .helper: return "网页搜索组件不可用，请重新安装 WeiSearch。"
        }
    }
}

enum WebSearchLink {
    static func permits(_ url: URL) -> Bool {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              let rawHost = url.host?.lowercased() else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host.contains(".") && !host.hasSuffix(".localhost") && !host.hasSuffix(".local")
            && !host.contains(":") && host.contains(where: \.isLetter)
    }
}

enum WebSearchService {
    private struct Request: Encodable, Sendable {
        let provider: WebSearchProvider
        let apiKey: String
        let query: String
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private struct Response: Decodable {
        struct Hit: Decodable {
            let title: String
            let url: URL
            let snippet: String
        }
        let hits: [Hit]?
        let error: String?
    }

    static func search(_ query: String, with provider: WebSearchProvider, key: String) async throws -> (hits: [SearchHit], usesProviderOrder: Bool) {
        guard let runtime = Bundle.main.url(forAuxiliaryExecutable: "web-search-node"),
              let script = Bundle.main.resourceURL?.appendingPathComponent("WebSearchMCP/search.mjs"),
              FileManager.default.isExecutableFile(atPath: runtime.path) else { throw WebSearchFailure.helper }
        let intent = SearchQuery(query)
        let request = try JSONEncoder().encode(Request(provider: provider, apiKey: key, query: intent.webText))
        let child = WebSearchProcess()
        return try await withTaskCancellationHandler {
            let data = try await Task.detached(priority: .utility) {
                try child.run(runtime: runtime, script: script, request: request, host: provider.networkHost)
            }.value
            try Task.checkCancellation()
            guard let reply = try? JSONDecoder().decode(Response.self, from: data) else { throw WebSearchFailure.format }
            if let error = reply.error { throw WebSearchFailure(rawValue: error) ?? .service }
            guard let providerHits = reply.hits else { throw WebSearchFailure.format }
            let hits: [SearchHit] = providerHits.compactMap { hit in
                guard WebSearchLink.permits(hit.url), let domain = hit.url.host else { return nil }
                return SearchHit(id: "web:" + hit.url.absoluteString, title: hit.title, snippet: hit.snippet,
                                 location: domain, url: hit.url, isCloud: false, isWeb: true)
            }
            if hits.isEmpty, !providerHits.isEmpty { throw WebSearchFailure.format }
            return intent.rankWeb(hits)
        } onCancel: {
            child.cancel()
        }
    }
}

/// Synchronizes child launch and cancellation. All pipe I/O runs off the main actor.
private final class WebSearchProcess: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private var cancelled = false

    func run(runtime: URL, script: URL, request: Data, host: String) throws -> Data {
        let input = Pipe(), output = Pipe()
        process.executableURL = runtime
        process.arguments = [script.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Keep the helper independent of user Node startup flags or injected modules.
        var environment = ProcessInfo.processInfo.environment
        for name in ["NODE_OPTIONS", "NODE_PATH", "NODE_DEBUG", "NODE_DEBUG_NATIVE", "BRAVE_API_KEY"] {
            environment.removeValue(forKey: name)
        }
        environment["NODE_USE_ENV_PROXY"] = "1"
        if let proxy = Self.systemProxy(for: host) {
            environment["https_proxy"] = proxy
            environment["HTTPS_PROXY"] = proxy
        }
        process.environment = environment
        let reader = output.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd,F_SETFL,fcntl(fd,F_GETFL) | O_NONBLOCK) != -1 else { throw WebSearchFailure.helper }
        try lock.withLock {
            if cancelled { throw CancellationError() }
            do { try process.run() } catch { throw WebSearchFailure.helper }
        }
        defer {
            try? reader.close()
            if process.isRunning { kill(process.processIdentifier,SIGKILL) }
        }
        try input.fileHandleForWriting.write(contentsOf: request)
        try input.fileHandleForWriting.close()
        // The web helper times out at 19 s. Bound the native wait as well,
        // including a child that exits without closing its inherited pipes.
        let deadline = ContinuousClock.now.advanced(by:.seconds(22))
        var data = Data(), bytes = [UInt8](repeating:0,count:32768)
        while true {
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw WebSearchFailure.timeout }
            let exited = !process.isRunning
            let count = Darwin.read(fd,&bytes,bytes.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno != EAGAIN { throw WebSearchFailure.helper }
            if count > 0 {
                guard data.count + count <= 8_000_000 else { throw WebSearchFailure.format }
                data.append(contentsOf:bytes.prefix(count))
            } else if exited { break }
            else { Thread.sleep(forTimeInterval:0.025) }
        }
        guard process.terminationStatus == 0 else { throw WebSearchFailure.helper }
        return data
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }

    private static func systemProxy(for host: String) -> String? {
        guard let url = URL(string: "https://" + host),
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let list = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue()
                as? [[String: Any]],
              let proxy = list.first,
              let type = proxy[kCFProxyTypeKey as String] as? String,
              [kCFProxyTypeHTTP as String, kCFProxyTypeHTTPS as String].contains(type),
              let server = proxy[kCFProxyHostNameKey as String] as? String,
              let port = proxy[kCFProxyPortNumberKey as String] as? Int else { return nil }
        var address = URLComponents()
        address.scheme = "http"
        address.host = server
        address.port = port
        return address.url?.absoluteString
    }
}
