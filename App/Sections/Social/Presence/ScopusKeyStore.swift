import Foundation
import Security

/// The owner's Elsevier (Scopus) API key, in this phone's Keychain only: never in a file, a log, the backup or the
/// nowfrog server. It is sent only to api.elsevier.com (ScopusPhoneClient).
enum ScopusKeyStore {
    private static let service = "com.nowfrog.app.keys"
    private static let account = "scopus-api-key"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    nonisolated static func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// nil or empty removes the key.
    nonisolated static func save(_ key: String?) {
        SecItemDelete(baseQuery as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
        var query = baseQuery
        query[kSecValueData as String] = Data(key.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }
}
