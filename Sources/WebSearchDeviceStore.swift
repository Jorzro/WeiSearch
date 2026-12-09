import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum WebSearchDeviceStore {
    enum StoreError: Error { case unavailable, malformed, migrationRequired }
    static var isAvailable: Bool { SecureEnclave.isAvailable }

    private struct Envelope: Codable {
        let version: Int
        let deviceKey: Data
        let ephemeralPublicKey: Data
        let ciphertext: Data
    }

    private static func location(for provider: WebSearchProvider) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask, appropriateFor: nil, create: false)
        let bundle = Bundle.main.bundleIdentifier ?? "cn.waneyzai.LingSearchDesk"
        return support.appendingPathComponent(bundle, isDirectory: true)
            .appendingPathComponent("WebSearchCredentials", isDirectory: true)
            .appendingPathComponent(provider.rawValue + ".sealed", isDirectory: false)
    }

    static func contains(_ provider: WebSearchProvider) -> Bool {
        guard let url = try? location(for: provider) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func save(_ key: String, for provider: WebSearchProvider) throws {
        guard isAvailable,
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           .privateKeyUsage, nil)
        else { throw StoreError.unavailable }
        let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeralKey = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeralKey.sharedSecretFromKeyAgreement(with: deviceKey.publicKey)
        let sealed = try AES.GCM.seal(Data(key.utf8), using: encryptionKey(secret, provider),
                                      authenticating: purpose(provider))
        guard let ciphertext = sealed.combined else { throw StoreError.malformed }
        let envelope = Envelope(version: 2, deviceKey: deviceKey.dataRepresentation,
                                ephemeralPublicKey: ephemeralKey.publicKey.x963Representation, ciphertext: ciphertext)
        // Verify this Mac can read the replacement silently before overwriting an existing Key.
        let context = LAContext()
        context.interactionNotAllowed = true
        guard try decrypt(envelope, for: provider, context: context) == key else { throw StoreError.malformed }
        let file = try location(for: provider)
        let directory = file.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try JSONEncoder().encode(envelope).write(to: file, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func readWithoutPrompt(_ provider: WebSearchProvider) throws -> String {
        let envelope = try readEnvelope(for: provider)
        if envelope.version == 1 { throw StoreError.migrationRequired }
        guard envelope.version == 2 else { throw StoreError.malformed }
        let context = LAContext()
        context.interactionNotAllowed = true
        return try decrypt(envelope, for: provider, context: context)
    }

    static func unlockLegacyKey(_ provider: WebSearchProvider) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let envelope = try readEnvelope(for: provider)
            guard envelope.version == 1 else { throw StoreError.malformed }
            let context = LAContext()
            context.localizedReason = "迁移 WeiSearch 中保存的\(provider.title) API Key"
            return try decrypt(envelope, for: provider, context: context)
        }.value
    }

    private static func readEnvelope(for provider: WebSearchProvider) throws -> Envelope {
        try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: location(for: provider)))
    }

    private static func decrypt(_ envelope: Envelope, for provider: WebSearchProvider, context: LAContext) throws -> String {
        let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.deviceKey,
                                                                      authenticationContext: context)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: envelope.ephemeralPublicKey)
        let secret = try deviceKey.sharedSecretFromKeyAgreement(with: peer)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext),
                                   using: encryptionKey(secret, provider), authenticating: purpose(provider))
        guard let key = String(data: data, encoding: .utf8), !key.isEmpty else { throw StoreError.malformed }
        return key
    }

    private static func encryptionKey(_ secret: SharedSecret, _ provider: WebSearchProvider) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("WeiSearch device storage v1".utf8),
                                       sharedInfo: purpose(provider), outputByteCount: 32)
    }

    private static func purpose(_ provider: WebSearchProvider) -> Data {
        Data(provider.rawValue.utf8)
    }
}
