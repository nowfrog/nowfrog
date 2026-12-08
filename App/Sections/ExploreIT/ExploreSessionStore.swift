import Foundation
import NowfrogCore

/// ExploreIT's server address and token. The token is the service's normal Keychain token (Settings ›
/// Connections shows it); the password is never stored: the Worker renews the token (`/api/auth/refresh`).
actor ExploreSessionStore: ExploreSession {
    private let credentials: any CredentialStore

    init(credentials: any CredentialStore) {
        self.credentials = credentials
    }

    /// Same rule as `AppEnvironment`: an https address set in Settings, else the bundled `services.json`.
    nonisolated func baseURL() async -> URL? { Self.endpoint() }

    nonisolated static func endpoint() -> URL? {
        if let s = UserDefaults.standard.string(forKey: "endpoint.\(ServiceID.exploreit.rawValue)"),
           let u = URL(string: s), u.scheme == "https" { return u }
        guard let url = Bundle.main.url(forResource: "services", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? ServiceEndpoints.decode(data) else { return nil }
        return decoded.url(.exploreit)
    }

    func token() async -> String? { await credentials.token(for: .exploreit) }

    func save(token: String?) async {
        guard let token else { return }
        await credentials.setToken(token, for: .exploreit)
    }

    func clear() async {
        await credentials.setToken(nil, for: .exploreit)
    }
}
