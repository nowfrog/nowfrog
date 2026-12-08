import Foundation
import Security
import NowfrogCore

/// Login tokens, one Keychain item per service. Passwords are never stored.
actor KeychainCredentialStore: CredentialStore {
    private let keychainService = "com.nowfrog.app.tokens"

    func token(for service: ServiceID) -> String? {
        var query = baseQuery(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setToken(_ token: String?, for service: ServiceID) {
        SecItemDelete(baseQuery(service) as CFDictionary)
        guard let token else { return }
        var query = baseQuery(service)
        query[kSecValueData as String] = Data(token.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    private func baseQuery(_ service: ServiceID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: service.rawValue]
    }
}
