import Foundation
import NowfrogCore

/// SmileAI's server address and token. The token is the service's Keychain token (Settings › Connections shows
/// it); the password is never stored.
actor SmileAIAppSession: SmileAISession {
    private let credentials: any CredentialStore

    init(credentials: any CredentialStore) {
        self.credentials = credentials
    }

    nonisolated func baseURL() async -> URL? { Self.endpoint() }

    /// Same rule as `AppEnvironment`: an https address set in Settings, else the bundled `services.json`.
    nonisolated static func endpoint() -> URL? {
        if let s = UserDefaults.standard.string(forKey: "endpoint.\(ServiceID.smileai.rawValue)"),
           let u = URL(string: s), u.scheme == "https" { return u }
        guard let url = Bundle.main.url(forResource: "services", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? ServiceEndpoints.decode(data) else { return nil }
        return decoded.url(.smileai)
    }

    func token() async -> String? { await credentials.token(for: .smileai) }

    func save(token: String?) async { await credentials.setToken(token, for: .smileai) }
}

/// Where SmileAI keeps its files. Shared by the app and the Shortcuts action (which only writes the inbox).
enum SmileAIPaths {
    static var folders: LocalFolders {
        let fm = FileManager.default
        return LocalFolders(documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                            support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    }

    /// Uploads waiting to go (never purged by the system).
    static var files: URL { folders.stateDirectory.appendingPathComponent("smileai-files", isDirectory: true) }
    /// Files handed over by Shortcuts, picked up when the app is active.
    static var inbox: URL { folders.stateDirectory.appendingPathComponent("smileai-inbox", isDirectory: true) }
    /// Originals already on the server, downloaded or just uploaded (the system may empty it).
    static var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("smileai", isDirectory: true)
    }
    static var thumbs: URL { cache.appendingPathComponent("thumbs", isDirectory: true) }
}
