import Foundation
import Security
import NowfrogCore

/// HalfFrog's server address and tokens for the Games section. The API token is the service's normal Keychain
/// token (Settings › Connections shows it); the asset token (for image URLs) is a second Keychain item.
/// The password itself is never stored: the patched Worker renews the token (`/api/auth/refresh`).
actor GamesSession: HalfFrogSession {
    private let credentials: any CredentialStore
    private let assetItem = GamesKeychainItem(account: "halffrog.asset")

    init(credentials: any CredentialStore) {
        self.credentials = credentials
    }

    /// Same rule as `AppEnvironment`: an https address set in Settings, else the bundled `services.json`.
    nonisolated func baseURL() async -> URL? { Self.endpoint() }

    nonisolated static func endpoint() -> URL? {
        if let s = UserDefaults.standard.string(forKey: "endpoint.\(ServiceID.halffrog.rawValue)"),
           let u = URL(string: s), u.scheme == "https" { return u }
        guard let url = Bundle.main.url(forResource: "services", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? ServiceEndpoints.decode(data) else { return nil }
        return decoded.url(.halffrog)
    }

    func apiToken() async -> String? { await credentials.token(for: .halffrog) }

    /// Only while logged in: after a logout or a server change the old asset token is never sent.
    func assetToken() async -> String? {
        guard await credentials.token(for: .halffrog) != nil else { return nil }
        return assetItem.read()
    }

    /// nil keeps the current value.
    func save(apiToken: String?, assetToken: String?) async {
        if let apiToken { await credentials.setToken(apiToken, for: .halffrog) }
        if let assetToken { assetItem.write(assetToken) }
    }

    func clear() async {
        await credentials.setToken(nil, for: .halffrog)
        assetItem.write(nil)
    }
}

/// One generic-password Keychain item next to the service tokens.
struct GamesKeychainItem: Sendable {
    let account: String
    let service = "com.nowfrog.app.tokens"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String?) {
        SecItemDelete(query as CFDictionary)
        guard let value else { return }
        var q = query
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
