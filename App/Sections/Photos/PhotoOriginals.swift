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
            applyCap()
        }
    }
    /// Keep every photo's original on this iPhone: no cap, the whole library downloads on Wi-Fi (Settings › Photos).
    var keepAll: Bool {
        didSet {
            UserDefaults.standard.set(keepAll, forKey: "photos.keepAllOriginals")
            applyCap()
        }
    }
    /// The background download of originals (Wi-Fi only, newest first, up to the cap).
    let prefetch = PhotoOriginalsPrefetch()
    /// Called after a successful sign-in (edits waiting for Drive are written then).
    @ObservationIgnored var onConnected: (@MainActor () -> Void)?

    /// The cap in bytes (`LRUDiskCache.unlimited` when keeping everything).
    var capBytes: Int { keepAll ? LRUDiskCache.unlimited : capMB * 1_000_000 }

    @ObservationIgnored let cache: LRUDiskCache
    /// Videos being streamed, kept in part (and whole videos larger than the cap): next to the cache, in Caches.
    @ObservationIgnored let videoParts: URL
    /// Videos playing from Drive right now (the background download steps aside meanwhile).
    @ObservationIgnored private var streaming = 0
    @ObservationIgnored private let tokens = KeychainGoogleTokens()
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let idsURL: URL
    @ObservationIgnored private var client: GoogleDriveClient?
    @ObservationIgnored private var auth: ASWebAuthenticationSession?
    @ObservationIgnored private let anchor = AuthAnchor()
    /// One download per photo: the viewer, its neighbours and the background download share it.
    @ObservationIgnored private var inflight: [String: Task<URL?, Error>] = [:]
    /// Downloads the person is waiting for (the background download pauses meanwhile).
    @ObservationIgnored private(set) var userWaits = 0
    /// Originals the person asked for: no shared URL cache (the files go to our own cache).
    @ObservationIgnored private let userSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()
    /// The background download: never on cellular or Low Data Mode, background service class, two at a time.
    @ObservationIgnored private let prefetchSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.allowsExpensiveNetworkAccess = false
        c.allowsConstrainedNetworkAccess = false
        c.allowsCellularAccess = false
        c.networkServiceType = .background
        c.httpMaximumConnectionsPerHost = 2
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    init(cacheDirectory: URL, stateDirectory: URL, transport: any HTTPTransport) {
        let data = Bundle.main.url(forResource: "services", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        config = GoogleOAuthConfig.make(data.flatMap(ServiceEndpoints.googleClientID))
        let cap = UserDefaults.standard.integer(forKey: "photos.originalsCapMB")
        let all = UserDefaults.standard.bool(forKey: "photos.keepAllOriginals")
        capMB = cap > 0 ? cap : 1000
        keepAll = all
        cache = LRUDiskCache(directory: cacheDirectory, capBytes: all ? LRUDiskCache.unlimited : (cap > 0 ? cap : 1000) * 1_000_000)
        videoParts = cacheDirectory.deletingLastPathComponent().appendingPathComponent("video-parts", isDirectory: true)
        self.transport = transport
        idsURL = stateDirectory.appendingPathComponent("photos-drive-ids.json")
        prefetch.originals = self
        Task { await self.restore() }
    }

    private func applyCap() {
        let cache = self.cache, cap = capBytes
        cache.capBytes = cap
        Task.detached(priority: .utility) { cache.trim() }
        prefetch.capChanged()
    }

    private func restore() async {
        guard let config else { return }
        let url = idsURL
        let ids = await Task.detached(priority: .utility) {
            (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
        }.value
        client = GoogleDriveClient(config: config, transport: transport, tokens: tokens, cachedIDs: ids, persist: { ids in
            if let d = try? JSONEncoder().encode(ids) { try? d.write(to: url, options: .atomic) }
        })
        let t = await tokens.load()
        connected = t != nil
        canDelete = t?.canTrash ?? false
        if connected { await indexLibrary() }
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
            Task { await self.indexLibrary(force: !forDeleting) }
            onConnected?()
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
        prefetch.stop()
        await tokens.save(nil)
        await client?.forgetCache()
        connected = false
        canDelete = false
    }

    /// Drive said the tokens cannot delete (scope narrowed in the Google account) or lost the connection.
    func deleteRefused(_ e: GoogleDriveError) {
        switch e {
        case .needsReconnect: canDelete = false
        case .notConnected: connected = false; canDelete = false; prefetch.stop()
        default: break
        }
    }

    /// The Drive client that trashes deleted photos (throws when Drive is not set up or not connected).
    func trashClient() throws -> GoogleDriveClient {
        try readyClient()
    }

    /// The read-only Drive client for other readers of the same connection (Time Spent's Google Takeout import);
    /// throws when Drive is not set up or not connected. No other scope is ever asked for.
    func driveClient() throws -> GoogleDriveClient {
        try readyClient()
    }

    /// Finds the library folder again (after Andrea moved it).
    func relocateLibrary() async {
        await client?.forgetCache()
        do {
            _ = try await client?.libraryRoot()
            lastError = nil
            await indexLibrary(force: true)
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

    /// The original's file in the disk cache, downloaded first when needed (a download task: streamed to disk, never
    /// held in memory). While the person waits for one, the background download steps aside.
    func localURL(for p: PhotoEntry) async throws -> URL {
        if let u = await cachedURL(p) { return u }
        userWaits += 1
        prefetch.pause(except: p.id)
        defer {
            userWaits -= 1
            prefetch.resume()
        }
        guard let u = try await fetch(p, background: false) else { throw GoogleDriveError.notFound(p.path) }
        return u
    }

    /// The cached original (touched as used), read off the main thread; nil when it is not on the phone.
    func cachedURL(_ p: PhotoEntry) async -> URL? {
        let cache = self.cache, id = p.id
        return await Task.detached(priority: .userInitiated) { cache.url(for: id) }.value
    }

    /// Starts fetching an original the person is about to see (the tap that opens the viewer); the viewer's own load
    /// joins it.
    func warmUp(_ p: PhotoEntry) {
        guard connected, !p.isVideo else { return }
        Task { _ = try? await localURL(for: p) }
    }

    /// Downloads an original into the cache; one download per photo at a time (a second caller joins it). In the
    /// background (`background`): the Wi-Fi-only session, low priority, cancellable, back-dated, and only if it fits
    /// under the cap (nil when refused).
    func fetch(_ p: PhotoEntry, background: Bool) async throws -> URL? {
        if let running = inflight[p.id] {
            if let u = try? await running.value { return u }
            if background || Task.isCancelled { return nil }
        }
        let client = try readyClient()
        let cache = self.cache
        let session = background ? prefetchSession : userSession
        let task = Task<URL?, Error>(priority: background ? .utility : .userInitiated) {
            try await Self.download(p, client: client, cache: cache, session: session, background: background)
        }
        inflight[p.id] = task
        defer { if inflight[p.id] == task { inflight[p.id] = nil } }
        do {
            if background {
                return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            }
            return try await task.value
        } catch GoogleDriveError.notConnected {
            connected = false
            throw GoogleDriveError.notConnected
        }
    }

    /// GET `alt=media` with a download task, then into the cache. A 404 re-resolves the path once (the id map was
    /// stale), a 401 refreshes the token once.
    nonisolated private static func download(_ p: PhotoEntry, client: GoogleDriveClient, cache: LRUDiskCache,
                                             session: URLSession, background: Bool) async throws -> URL? {
        var refreshed = false, reresolved = false
        while true {
            try Task.checkCancellation()
            let (url, headers) = try await client.mediaRequest(path: p.path)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            if background {
                req.allowsExpensiveNetworkAccess = false
                req.allowsConstrainedNetworkAccess = false
            }
            let (tmp, response) = try await session.download(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                // A prefetched original counts as used on its capture date: it goes before anything opened.
                let lastUse = background ? min(p.takenDate() ?? Date(timeIntervalSince1970: 0), Date()) : nil
                return try cache.adopt(tmp, key: p.id, lastUse: lastUse, onlyIfFits: background)
            }
            try? FileManager.default.removeItem(at: tmp)
            if status == 404 && !reresolved {
                reresolved = true
                await client.invalidate(path: p.path)
                continue
            }
            if status == 401 && !refreshed {
                refreshed = true
                _ = try await client.authorizationHeaders(forceRefresh: true)
                continue
            }
            switch status {
            case 401: throw GoogleDriveError.notConnected
            case 404: throw GoogleDriveError.notFound(p.path)
            default: throw GoogleDriveError.http(status)
            }
        }
    }

    /// The original's bytes (sharing, sending, key photos): the cached file, memory-mapped off the main thread.
    func data(for p: PhotoEntry) async throws -> Data {
        let u = try await localURL(for: p)
        return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: u, options: .mappedIfSafe) }.value
    }

    /// The original decoded at most `maxPixel` on its long side, display-ready (decoded straight from the cached file,
    /// off the main thread, so setting it on screen costs nothing).
    func image(for p: PhotoEntry, maxPixel: CGFloat, priority: TaskPriority = .userInitiated) async throws -> UIImage? {
        let u = try await localURL(for: p)
        return await Task.detached(priority: priority) { downsample(url: u, maxPixel: maxPixel)?.preparingForDisplay() }.value
    }

    /// A local file of the original. A video is downloaded whole (trimming, sharing) unless it is on the phone
    /// already; one larger than the cache's cap is kept with the partial downloads instead (the cache would evict it
    /// at once: that left the player a deleted file, the crossed-out play button).
    func file(for p: PhotoEntry) async throws -> URL {
        guard p.isVideo else { return try await localURL(for: p) }
        if let u = await cachedVideoURL(p) { return u }
        let key = VideoFormat.cacheKey(id: p.id, fileName: p.fileName)
        let cache = self.cache, parts = videoParts, path = p.path
        let client = try readyClient()
        userWaits += 1
        prefetch.pause(except: nil)
        defer {
            userWaits -= 1
            prefetch.resume()
        }
        var refreshed = false, reresolved = false
        while true {
            let (url, headers) = try await client.mediaRequest(path: p.path)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (tmp, response) = try await userSession.download(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                return try await Task.detached(priority: .userInitiated) { () throws -> URL in
                    let size = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.intValue ?? 0
                    if cache.capBytes != LRUDiskCache.unlimited && size > cache.capBytes {
                        return try VideoPartialFile.adoptWhole(tmp, directory: parts, key: key, path: path)
                    }
                    guard let u = try cache.adopt(tmp, key: key) else { throw GoogleDriveError.notFound(path) }
                    VideoPartialFile.discard(directory: parts, key: key)
                    return u
                }.value
            }
            try? FileManager.default.removeItem(at: tmp)
            if status == 404 && !reresolved {
                reresolved = true
                await client.invalidate(path: p.path)
                continue
            }
            if status == 401 && !refreshed {
                refreshed = true
                _ = try await client.authorizationHeaders(forceRefresh: true)
                continue
            }
            switch status {
            case 401: throw GoogleDriveError.notConnected
            case 404: throw GoogleDriveError.notFound(p.path)
            default: throw GoogleDriveError.http(status)
            }
        }
    }

    /// A video whole on the phone (the cache, or a complete partial download), touched as used; nil otherwise.
    func cachedVideoURL(_ p: PhotoEntry) async -> URL? {
        let cache = self.cache, parts = videoParts, path = p.path
        let key = VideoFormat.cacheKey(id: p.id, fileName: p.fileName)
        return await Task.detached(priority: .userInitiated) {
            cache.url(for: key) ?? VideoPartialFile.completeURL(directory: parts, key: key, path: path)
        }.value
    }

    /// A stream that plays the video while it downloads (and keeps what it fetched). The three most recently played
    /// partial videos are kept.
    func videoStream(for p: PhotoEntry) async throws -> PhotoVideoStream {
        let client = try readyClient()
        let cache = self.cache, parts = videoParts
        return try await Task.detached(priority: .userInitiated) {
            let s = try PhotoVideoStream(entry: p, partsDirectory: parts, cache: cache, client: client)
            VideoPartialFile.prune(directory: parts, keep: 3)
            return s
        }.value
    }

    /// A video started or stopped playing from Drive: the background download pauses meanwhile.
    func videoStreaming(_ on: Bool) {
        if on {
            streaming += 1
            prefetch.pause(except: nil)
        } else if streaming > 0 {
            streaming -= 1
            prefetch.resume()
        }
    }

    /// The file's page on Google Drive (which plays formats the iPhone can't).
    func driveWebURL(for p: PhotoEntry) async throws -> URL {
        GoogleDriveClient.webViewURL(try await readyClient().fileID(path: p.path))
    }

    /// Bytes of originals on the phone (the folder is listed once, off the main thread).
    func cacheSize() async -> Int {
        let cache = self.cache, parts = videoParts
        return await Task.detached(priority: .utility) { cache.totalBytes() + VideoPartialFile.totalBytes(directory: parts) }.value
    }

    func clearCache() async {
        let cache = self.cache, parts = videoParts
        await Task.detached(priority: .userInitiated) {
            cache.removeAll()
            try? FileManager.default.removeItem(at: parts)
        }.value
        prefetch.cacheCleared()
    }

    /// Lists the library folder on Drive once (ids of every photo), so opening a photo asks Drive for nothing but its
    /// bytes. Runs after connecting and when the last listing is older than six hours; then the background download starts.
    func indexLibrary(force: Bool = false) async {
        guard connected, let client else { return }
        let last = UserDefaults.standard.double(forKey: "photos.driveIndexedAt")
        let ids = await client.cachedIDs()
        if force || ids.count < 2 || Date().timeIntervalSince1970 - last > 6 * 3600 {
            if (try? await client.indexLibrary()) != nil {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "photos.driveIndexedAt")
            }
        }
        prefetch.indexReady()
    }

    /// The photos a grid shows now: their originals are downloaded first (Wi-Fi only, in the background).
    func focus(_ entries: [PhotoEntry]) {
        prefetch.focus(entries)
    }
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
