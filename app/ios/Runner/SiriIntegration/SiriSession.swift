#if compiler(>=6.4)
import Foundation
import Security
import UIKit

/// A short-lived mirror lets an intent run before the Flutter engine exists.
/// Tokens are never stored in UserDefaults or in the Spotlight snapshot.
final class SiriSession {
    static let shared = SiriSession()
    #if OMI_SIRI_PROBE
    var beforeTokenLookup: (() -> Void)?
    var simulateKeychainDeleteFailureOnce = false
    var simulateKeychainDeleteFailuresRemaining = 0
    var simulateFirebaseTokenFailure = false
    #endif
    private let defaults: UserDefaults?
    private let keychainService = SiriStorageNamespace.current.keychainService
    private let keychainAccount = SiriStorageNamespace.current.keychainAccount
    private let configKey = SiriStorageNamespace.current.sessionConfigKey

    init(defaults: UserDefaults? = UserDefaults(suiteName: "group.com.friend-app-with-wearable.ios12")) {
        self.defaults = defaults
    }

    struct Config: Codable {
        let uid: String
        /// Optional for snapshots written before the generation was mirrored.
        let generation: Int64?
        let baseUrl: String
        let profile: String
        let appVersion: String
        let appBuild: String
        let deviceIdHash: String
        let expiresAtMs: Int64?
    }

    enum Failure: Error { case auth, invalidConfiguration, network, quota, rateLimited, server }

    func publish(_ input: SiriSessionConfig) throws {
        guard let defaults else { throw Failure.auth }
        guard !input.uid.isEmpty, let url = URL(string: input.baseUrl),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil else {
            throw Failure.invalidConfiguration
        }
        let config = Config(uid: input.uid, generation: input.generation,
                            baseUrl: input.baseUrl, profile: input.profile,
                            appVersion: input.appVersion, appBuild: input.appBuild,
                            deviceIdHash: input.deviceIdHash, expiresAtMs: input.tokenExpiresAtMs)
        let previous = currentConfig()
        if let previous, previous.uid != config.uid {
            clear()
        }
        try SafeDefaults.store(.data(try JSONEncoder().encode(config)), forKey: configKey, in: defaults)
        #if OMI_SIRI_PROBE
        // The isolated Spotlight simulator fixture has no signed Keychain
        // entitlement. It never makes a native API request.
        if SiriDebugProbe.spotlightModeActive { return }
        #endif
        SecItemDelete(keychainQuery() as CFDictionary)
        if let token = input.token, !token.isEmpty, let expiry = input.tokenExpiresAtMs,
           expiry > (CheckedIntegerConversion.epochMs()) + 60_000 {
            let bytes = Data(token.utf8)
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: keychainService,
                                       kSecAttrAccount as String: keychainAccount,
                                       kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                       kSecValueData as String: bytes]
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.auth }
        }
    }

    func currentConfig() -> Config? {
        guard let data = defaults?.data(forKey: configKey) else { return nil }
        return try? JSONDecoder().decode(Config.self, from: data)
    }

    func clear() {
        defaults?.removeObject(forKey: configKey)
        SecItemDelete(keychainQuery() as CFDictionary)
    }

    /// Revoke the engine-free credential independently of the pending-wipe
    /// marker. Keep the config until the queued wipe so either fence can deny
    /// requests even when the other persistence operation fails.
    @discardableResult
    func revokeMirroredTokenForSignOut() -> Bool {
        #if OMI_SIRI_PROBE
        if simulateKeychainDeleteFailuresRemaining > 0 {
            simulateKeychainDeleteFailuresRemaining -= 1
            return false
        }
        if simulateKeychainDeleteFailureOnce {
            simulateKeychainDeleteFailureOnce = false
            return false
        }
        #endif
        let status = SecItemDelete(keychainQuery() as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    func hasMirroredToken() -> Bool {
        #if OMI_SIRI_PROBE
        if SiriDebugProbe.spotlightModeActive { return true }
        #endif
        var query = keychainQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Whether the Siri session's owner is still the one mirrored in the shared
    /// defaults. Firebase Auth was removed with the external SDKs; the mirrored
    /// config (written by the Flutter engine on the same local principal) is the
    /// only ownership authority left. A missing config or a different uid denies
    /// the request; a matching one authorizes it.
    private func requireOwner(_ uid: String) throws {
        #if OMI_SIRI_PROBE
        if ProcessInfo.processInfo.arguments.contains("-omi-siri-probe") ||
           SiriDebugProbe.spotlightModeActive { return }
        #endif
        let current = currentConfig()?.uid
            ?? SiriSnapshotStore.shared.owner
        guard current == uid else {
            SiriSnapshotStore.shared.prepareForSignOut()
            throw Failure.auth
        }
        SiriSnapshotStore.shared.setAuthResolutionPending(false)
    }

    /// A pure check for callers already holding the snapshot lock.
    func hasCurrentOwner(_ uid: String) -> Bool {
        #if OMI_SIRI_PROBE
        if ProcessInfo.processInfo.arguments.contains("-omi-siri-probe") ||
           SiriDebugProbe.spotlightModeActive { return true }
        #endif
        return (currentConfig()?.uid ?? SiriSnapshotStore.shared.owner) == uid
    }

    func validateOwner(_ config: Config) throws {
        try requireOwner(config.uid)
        guard hasMirroredToken(), let current = currentConfig(), current.uid == config.uid,
              (current.generation ?? 0) == (config.generation ?? 0),
              SiriSnapshotStore.shared.generationForOwner(config.uid) == (config.generation ?? 0)
        else { throw Failure.auth }
    }

    func token(for config: Config) async throws -> String {
        #if OMI_SIRI_PROBE
        beforeTokenLookup?()
        #endif
        try validateOwner(config)
        try requireOwner(config.uid)
        // The mirrored Bearer in the Keychain is the only token source now;
        // there is no native Firebase user to mint a fresh one from.
        guard let expiry = config.expiresAtMs,
              expiry > (CheckedIntegerConversion.epochMs()) + 60_000 else {
            throw Failure.auth
        }
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { throw Failure.auth }
        try validateOwner(config)
        return token
    }

    func token() async throws -> String {
        guard let config = currentConfig() else { throw Failure.auth }
        return try await token(for: config)
    }

    private func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }
}

struct OmiNativeAPI {
    #if OMI_SIRI_PROBE
    static var testSession: URLSession?
    #endif
    static func terminalChatAnswer(_ line: String) throws -> String? {
        guard line.hasPrefix("done: ") else { return nil }
        let encoded = String(line.dropFirst(6))
        guard let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answer = object["text"] as? String,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw SiriSession.Failure.server }
        return answer
    }
    /// Mobile Ask 小蜗 uses the same authenticated, persistent chat stream as
    /// MessageProvider. Only a terminal done frame is a completed answer.
    func ask(question: String, owner config: SiriSession.Config) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await streamChatAnswer(question: question, owner: config) }
            group.addTask {
                try await Task.sleep(nanoseconds: 18_000_000_000)
                throw SiriSession.Failure.network
            }
            defer { group.cancelAll() }
            guard let answer = try await group.next() else { throw SiriSession.Failure.network }
            return answer
        }
    }
    private func streamChatAnswer(question: String, owner config: SiriSession.Config) async throws -> String {
        guard let base = URL(string: config.baseUrl),
              let url = URL(string: "/v2/messages", relativeTo: base)?.absoluteURL,
              url.host == base.host else { throw SiriSession.Failure.invalidConfiguration }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 18
        request.setValue("Bearer \(try await SiriSession.shared.token(for: config))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ios", forHTTPHeaderField: "X-App-Platform")
        request.setValue(config.deviceIdHash, forHTTPHeaderField: "X-Device-Id-Hash")
        request.setValue(config.appVersion, forHTTPHeaderField: "X-App-Version")
        request.setValue(config.appBuild, forHTTPHeaderField: "X-App-Build")
        request.httpBody = try SafeJSON.data(withJSONObject: ["text": question, "file_ids": []])
        try SiriSession.shared.validateOwner(config)
        #if OMI_SIRI_PROBE
        let session = Self.testSession ?? .shared
        #else
        let session = URLSession.shared
        #endif
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) }
        catch { throw SiriSession.Failure.network }
        try SiriSession.shared.validateOwner(config)
        guard let http = response as? HTTPURLResponse else { throw SiriSession.Failure.network }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw SiriSession.Failure.auth
        case 402: throw SiriSession.Failure.quota
        case 429: throw SiriSession.Failure.rateLimited
        default: throw SiriSession.Failure.server
        }
        do {
            for try await line in bytes.lines {
                try SiriSession.shared.validateOwner(config)
                if let answer = try Self.terminalChatAnswer(line) { return answer }
            }
        } catch SiriSession.Failure.auth { throw SiriSession.Failure.auth }
        catch SiriSession.Failure.server { throw SiriSession.Failure.server }
        catch { throw SiriSession.Failure.network }
        throw SiriSession.Failure.network
    }
    func request(method: String, path: String, body: [String: Any],
                 owner: SiriSession.Config? = nil) async throws -> [String: Any] {
        guard let config = owner ?? SiriSession.shared.currentConfig() else { throw SiriSession.Failure.auth }
        guard let base = URL(string: config.baseUrl),
              let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.host == base.host else { throw SiriSession.Failure.invalidConfiguration }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 8
        request.setValue("Bearer \(try await SiriSession.shared.token(for: config))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(String(Date().timeIntervalSince1970), forHTTPHeaderField: "X-Request-Start-Time")
        request.setValue("ios", forHTTPHeaderField: "X-App-Platform")
        request.setValue(config.deviceIdHash, forHTTPHeaderField: "X-Device-Id-Hash")
        request.setValue(config.appVersion, forHTTPHeaderField: "X-App-Version")
        request.setValue(config.appBuild, forHTTPHeaderField: "X-App-Build")
        request.httpBody = try SafeJSON.data(withJSONObject: body)
        try SiriSession.shared.validateOwner(config)
        let data: Data
        let response: URLResponse
        #if OMI_SIRI_PROBE
        let session = Self.testSession ?? .shared
        #else
        let session = URLSession.shared
        #endif
        do { (data, response) = try await session.data(for: request) }
        catch { throw SiriSession.Failure.network }
        try SiriSession.shared.validateOwner(config)
        guard let http = response as? HTTPURLResponse else { throw SiriSession.Failure.network }
        switch http.statusCode {
        case 200...299:
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let json = object as? [String: Any] else { throw SiriSession.Failure.server }
            return json
        case 401, 403: throw SiriSession.Failure.auth
        case 402: throw SiriSession.Failure.quota
        case 429: throw SiriSession.Failure.rateLimited
        default: throw SiriSession.Failure.server
        }
    }
}
#endif
