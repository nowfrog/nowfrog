import UIKit
import AuthenticationServices
import Security
import NowfrogCore

/// Full-size photos and videos from Google Drive (read-only), and moving deleted photos to the Drive trash (the
/// `drive` scope, asked for the first time Andrea deletes). Sign-in: OAuth PKCE in ASWebAuthenticationSession,
/// refresh token in the Keychain. The client id comes from the build-time services.json (`google.iosClientId`);
/// without it the section shows thumbnails only. Originals are cached on disk (LRU, size cap in Settings › Photos).
@MainActor @Observable
final class PhotoOriginals {
    let config: GoogleOAuthConfig?
    private(set) var connected = false
    private(set) var connecting = false
    /// Connected with the scope that can move files to the Drive trash.
    private(set) var canDelete = false
    var lastError: String?
    /// The cache cap in MB (Settings › Photos).
    var capMB: Int {
        didSet {
            UserDefaults.standard.set(capMB, forKey: "photos.originalsCapMB")
            cache.capBytes = capMB * 1_000_000
            cache.trim()
        }
    }

    @ObservationIgnored let cache: LRUDiskCache
    @ObservationIgnored private let tokens = KeychainGoogleTokens()
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let idsURL: URL
    @ObservationIgnored private var client: GoogleDriveClient?
    @ObservationIgnored private var auth: ASWebAuthenticationSession?
    @ObservationIgnored private let anchor = AuthAnchor()

    init(cacheDirectory: URL, stateDirectory: URL, transport: any HTTPTransport) {
        let data = Bundle.main.url(forResource: "services", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        config = GoogleOAuthConfig.make(data.flatMap(ServiceEndpoints.googleClientID))
        let cap = UserDefaults.standard.integer(forKey: "photos.originalsCapMB")
        capMB = cap > 0 ? cap : 1000
        cache = LRUDiskCache(directory: cacheDirectory, capBytes: (cap > 0 ? cap : 1000) * 1_000_000)
        self.transport = transport
        idsURL = stateDirectory.appendingPathComponent("photos-drive-ids.json")
        Task { await self.restore() }
    }

    private func restore() async {
        guard let config else { return }
        let ids = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: idsURL))) ?? [:]
        let url = idsURL
        client = GoogleDriveClient(config: config, transport: transport, tokens: tokens, cachedIDs: ids, persist: { ids in
            if let d = try? JSONEncoder().encode(ids) { try? d.write(to: url, options: .atomic) }
        })
        let t = await tokens.load()
        connected = t != nil
        canDelete = t?.canTrash ?? false
    }

    // MARK: Sign-in

    /// Signs in; `forDeleting` asks for the trash scope on top of what Google granted already.
    func connect(forDeleting: Bool = false) async {
        guard let config else {
            lastError = "Google Drive is not set up in this build."
            return
        }
        connecting = true
        defer { connecting = false }
        let pkce = PKCE.random()
        let state = UUID().uuidString
        let url = GoogleOAuth.authorizationURL(config, pkce: pkce, state: state, forDeleting: forDeleting)
        do {
            let redirect: URL = try await withCheckedThrowingContinuation { cont in
                let s = ASWebAuthenticationSession(url: url, callbackURLScheme: config.redirectScheme) { url, error in
                    if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? GoogleDriveError.auth("cancelled")) }
                }
                s.presentationContextProvider = anchor
                s.prefersEphemeralWebBrowserSession = false
                auth = s
                if !s.start() { cont.resume(throwing: GoogleDriveError.auth("could not open the sign-in page")) }
            }
            auth = nil
            guard let code = GoogleOAuth.code(from: redirect, state: state) else { throw GoogleDriveError.auth("no code") }
            let t = try await GoogleOAuth.exchange(code: code, pkce: pkce, config: config, transport: transport)
            await tokens.save(t)
            if client == nil { await restore() }
            _ = try await client?.libraryRoot()
            connected = true
            canDelete = t.canTrash
            lastError = forDeleting && !t.canTrash ? "Google did not grant permission to delete. Try again and allow it." : nil
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            auth = nil
        } catch {
            auth = nil
            let t = await tokens.load()
            connected = t != nil
            canDelete = t?.canTrash ?? false
            lastError = error.localizedDescription
        }
    }

    func disconnect() async {
        await tokens.save(nil)
        await client?.forgetCache()
        connected = false
        canDelete = false
    }

    /// Drive said the tokens cannot delete (scope narrowed in the Google account) or lost the connection.
    func deleteRefused(_ e: GoogleDriveError) {
        switch e {
        case .needsReconnect: canDelete = false
        case .notConnected: connected = false; canDelete = false
        default: break
        }
    }

    /// The Drive client that trashes deleted photos (throws when Drive is not set up or not connected).
    func trashClient() throws -> GoogleDriveClient {
        try readyClient()
    }

    /// Finds the library folder again (after Andrea moved it).
    func relocateLibrary() async {
        await client?.forgetCache()
        do {
            _ = try await client?.libraryRoot()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func readyClient() throws -> GoogleDriveClient {
        guard config != nil else { throw GoogleDriveError.notConfigured }
        guard connected, let client else { throw GoogleDriveError.notConnected }
        return client
    }

    // MARK: Files

    /// The original's bytes (cached). The disk cache is read and written off the main thread (an original is
    /// megabytes: reading it on the main actor stalled the viewer's opening and its gestures).
    func data(for p: PhotoEntry) async throws -> Data {
        let cache = self.cache, id = p.id
        let hit = await Task.detached(priority: .userInitiated) { () -> Data? in
            cache.url(for: id).flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        }.value
        if let hit { return hit }
        let client = try readyClient()
        do {
            let d = try await client.download(path: p.path)
            Task.detached(priority: .utility) { _ = try? cache.store(d, key: id) }
            return d
        } catch GoogleDriveError.notConnected {
            connected = false
            throw GoogleDriveError.notConnected
        }
    }

    /// A local file of the original (videos: downloaded whole, then played; cached like photos).
    func file(for p: PhotoEntry) async throws -> URL {
        let ext = (p.fileName as NSString).pathExtension.lowercased()
        let key = p.id + (ext.isEmpty ? "" : "." + ext)
        let cache = self.cache
        if let u = await Task.detached(priority: .userInitiated, operation: { cache.url(for: key) }).value { return u }
        let client = try readyClient()
        if !p.isVideo {
            let d = try await data(for: p)
            return try await Task.detached(priority: .userInitiated) { try cache.store(d, key: key) }.value
        }
        for attempt in 0..<2 {
            let (url, headers) = try await client.mediaRequest(path: p.path)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (tmp, response) = try await URLSession.shared.download(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                return try await Task.detached(priority: .userInitiated) { try cache.adopt(tmp, key: key) }.value
            }
            try? FileManager.default.removeItem(at: tmp)
            if status == 404 && attempt == 0 {
                await client.invalidate(path: p.path)
                continue
            }
            throw status == 401 ? GoogleDriveError.notConnected : GoogleDriveError.http(status)
        }
        throw GoogleDriveError.notFound(p.path)
    }

    func cacheSize() -> Int { cache.totalBytes() }
    func clearCache() { cache.removeAll() }
}

/// The window ASWebAuthenticationSession presents on.
final class AuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}

/// Google tokens in the Keychain (this device only), as JSON.
actor KeychainGoogleTokens: GoogleTokenStoring {
    private let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: "com.nowfrog.app.google",
                                        kSecAttrAccount as String: "drive"]

    func load() -> GoogleTokens? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(GoogleTokens.self, from: d)
    }

    func save(_ tokens: GoogleTokens?) {
        SecItemDelete(query as CFDictionary)
        guard let tokens, let d = try? JSONEncoder().encode(tokens) else { return }
        var q = query
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
