import SwiftUI
import UIKit
import NowfrogCore

/// The Shop section (FrogShop) as the screens see it: the catalog (server copy + queued changes), login, photos.
/// Reads work offline from the mirror; every change is queued and sent by the sync engine.
@MainActor @Observable
final class ShopModel {
    private(set) var catalog = ShopCatalog.empty
    private(set) var loggedIn = false
    private(set) var lastPull: Date?
    private(set) var pending = 0
    /// Set by a screen that wants the root to switch view (after a sale: the trash, like the web page).
    var requestedTab: ShopTab?
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    @ObservationIgnored let store: ShopStore
    @ObservationIgnored private(set) var adapter: ShopSyncAdapter!
    @ObservationIgnored let photos: ShopPhotoLoader
    @ObservationIgnored private weak var env: AppEnvironment?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var indexTask: Task<Void, Never>?

    init(folders: LocalFolders, mirrors: MirrorStore, queue: SyncQueue) {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("shop-photos", isDirectory: true)
        let uploads = folders.stateDirectory.appendingPathComponent("shop-uploads", isDirectory: true)
        store = ShopStore(mirrors: mirrors, stateStore: JSONFileStore(directory: folders.stateDirectory), queue: queue,
                          activityDirectory: folders.url(.shop), uploadsDirectory: uploads, photoCacheDirectory: caches)
        photos = ShopPhotoLoader(cache: caches, uploads: uploads)
        adapter = ShopSyncAdapter(store: store) { [weak self] in await self?.api() }
        photos.fetch = { [weak self] id in
            guard let api = await self?.api() else { throw APIError.unauthorized }
            return try await api.photo(id)
        }
    }

    /// Called once by AppEnvironment after it is fully built.
    func attach(_ env: AppEnvironment) {
        self.env = env
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            await store.cleanUploads()
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.catalog = snapshot
                self.lastPull = await store.lastPull()
                self.pending = await self.env?.queue.pendingCount(for: .frogshop) ?? 0
                self.reindex(snapshot)
            }
        }
        Task { await refreshLogin() }
    }

    /// The global search learns every item (debounced: the catalog can change several times in a row).
    private func reindex(_ snapshot: ShopCatalog) {
        indexTask?.cancel()
        guard let search = env?.search else { return }
        indexTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let items = await Task.detached(priority: .utility) { snapshot.searchItems() }.value
            await search.replace(section: .shop, items: items)
        }
    }

    // MARK: Session

    func api() async -> FrogShopAPI? {
        guard let env, let base = env.endpoints.url(.frogshop),
              let token = await env.credentials.token(for: .frogshop) else { return nil }
        return FrogShopAPI(baseURL: base, session: token, transport: env.transport)
    }

    var hasServer: Bool { env?.endpoints.url(.frogshop) != nil }

    func refreshLogin() async {
        guard let env else { return }
        loggedIn = await env.isLoggedIn(.frogshop)
        guard loggedIn, let api = await api() else { return }
        // Sliding renewal (server update): keep the fresher cookie when the server sends one.
        if let renewed = try? await api.checkSession() {
            await env.credentials.setToken(renewed, for: .frogshop)
        }
    }

    func logIn(password: String) async throws {
        guard let env else { return }
        try await env.logIn(.frogshop, password: password)
        loggedIn = true
        await sync(showingProgress: true)
    }

    func logOut() async {
        guard let env else { return }
        if let api = await api() { try? await api.logout() }
        if let host = env.endpoints.url(.frogshop)?.host {
            for cookie in HTTPCookieStorage.shared.cookies ?? [] where host.hasSuffix(cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        await env.logOut(.frogshop)
        loggedIn = false
    }

    // MARK: Sync

    var isSyncing = false
    /// The bar under the page picker: the sync's stage while it runs, then its result or error for a few seconds.
    /// Only syncs the person asked for (Sync Now, pull to refresh) or that upload photos show it; the quiet ones after
    /// each small change don't.
    private(set) var progress: TaskProgress?
    @ObservationIgnored private var progressClear: Task<Void, Never>?

    func sync(showingProgress: Bool = false) async {
        guard let env, !isSyncing else { return }
        isSyncing = true
        if showingProgress {
            progressClear?.cancel()
            progress = .running("Starting")
            let outcome = await env.sync(.frogshop) { [weak self] p in await self?.setProgress(p) }
            let result = ShopSyncReport.result(outcome, changes: await store.lastPullChanges())
            progress = result
            if let result { clearProgress(after: result.phase == .failed ? 12 : 6) }
        } else {
            await env.sync(.frogshop)
        }
        isSyncing = false
        pending = await env.queue.pendingCount(for: .frogshop)
        if case .loginExpired = env.statuses[.frogshop]?.state { loggedIn = false }
    }

    private func setProgress(_ p: TaskProgress) {
        guard isSyncing else { return }
        progress = p
    }

    private func clearProgress(after seconds: Double) {
        progressClear?.cancel()
        progressClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.progress = nil
        }
    }

    func dismissProgress() {
        progressClear?.cancel()
        if progress?.isRunning != true { progress = nil }
    }

    var statusLine: String {
        guard let env else { return "" }
        let status = env.statuses[.frogshop] ?? ConnectionStatus()
        return status.summary(now: Date())
    }

    /// Fetches one item's details (listings, prices, every photo) when online; silent offline.
    func refreshItem(_ id: Int) async {
        try? await adapter.refreshItem(id)
    }

    /// Live search on the server, for items an old server's copy can't reach (no container, not in the trash).
    func serverSearch(_ text: String) async -> [FrogShopAPI.ListRow] {
        guard !catalog.snapshot.complete, text.count >= 2, let api = await api() else { return [] }
        return (try? await api.search(text)) ?? []
    }

    // MARK: Changes

    /// Queues a change and starts sending it; errors (validation, a full disk) are shown.
    func perform(_ op: ShopOperation) {
        let store = self.store
        Task {
            do {
                try await store.perform(op)
                await self.sync()
            } catch {
                self.errorMessage = Self.describe(error)
            }
        }
    }

    func create(title: String, containerId: Int?, link: String?, photos: [Data]) async throws -> Int {
        let id = try await store.create(title: title, containerId: containerId, link: link)
        for jpeg in photos { try await store.addPhoto(itemId: id, jpeg: jpeg) }
        // Photos take a while on a mobile network: show the bar ("Sending changes… 2/5").
        Task { await sync(showingProgress: !photos.isEmpty) }
        return id
    }

    func addPhotos(_ images: [Data], to itemId: Int) {
        let store = self.store
        Task {
            do {
                for data in images {
                    guard let jpeg = await ShopImages.thumbnailJPEG(from: data) else {
                        throw FrogShopError.invalid("That photo can't be read.")
                    }
                    try await store.addPhoto(itemId: itemId, jpeg: jpeg)
                }
                await self.sync(showingProgress: true)
            } catch {
                self.errorMessage = Self.describe(error)
            }
        }
    }

    func attachLink(_ url: String, to itemId: Int) async throws {
        try await store.attachLink(itemId: itemId, url: url)
        Task { await sync() }
    }

    /// The current id of something created here (local until the server numbers it).
    func currentId(_ id: Int) async -> Int { await store.serverId(for: id) }

    func activity() async -> [ActivityEvent] { await store.activityEvents() }

    static func describe(_ error: Error) -> String {
        if let e = error as? ShopLinkParser.Failure { return e.errorDescription ?? "\(e)" }
        if let e = error as? FrogShopError { return e.errorDescription ?? "\(e)" }
        return AppEnvironment.describe(error)
    }
}

/// Thumbnails: `Caches/shop-photos/<id>.jpg`, downloaded with the session cookie when first shown;
/// photos not uploaded yet come from the uploads folder. Missing offline → placeholder.
@MainActor
final class ShopPhotoLoader {
    let cache: URL
    let uploads: URL
    var fetch: (@Sendable (Int) async throws -> Data)?
    private var memory = NSCache<NSNumber, UIImage>()
    private var inFlight: [Int: Task<UIImage?, Never>] = [:]

    init(cache: URL, uploads: URL) {
        self.cache = cache
        self.uploads = uploads
        memory.countLimit = 300
    }

    /// A server photo already in memory (photos waiting to upload are read from disk, never cached here).
    func cached(_ photo: ShopPhoto) -> UIImage? {
        photo.localFile == nil ? memory.object(forKey: NSNumber(value: photo.id)) : nil
    }

    func image(for photo: ShopPhoto) async -> UIImage? {
        if let file = photo.localFile {
            return await Self.read(uploads.appendingPathComponent(file)).flatMap(UIImage.init(data:))
        }
        if let hit = memory.object(forKey: NSNumber(value: photo.id)) { return hit }
        if let running = inFlight[photo.id] { return await running.value }
        let id = photo.id
        let url = cache.appendingPathComponent("\(id).jpg")
        let fetch = self.fetch
        let task = Task<UIImage?, Never> {
            if let data = await Self.read(url), let image = UIImage(data: data) { return image }
            guard let fetch, let data = try? await fetch(id), !data.isEmpty else { return nil }
            await Self.write(data, to: url)
            return UIImage(data: data)
        }
        inFlight[id] = task
        let image = await task.value
        inFlight[id] = nil
        if let image { memory.setObject(image, forKey: NSNumber(value: id)) }
        return image
    }

    nonisolated static func read(_ url: URL) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    nonisolated static func write(_ data: Data, to url: URL) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }.value
    }
}

/// Photos are sent like the web page did: the long side at most 400 px, JPEG quality 0.85.
enum ShopImages {
    static let maxSide: CGFloat = 400

    nonisolated static func thumbnailJPEG(from data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let image = UIImage(data: data) else { return nil }
            return resized(image)
        }.value
    }

    nonisolated static func resized(_ image: UIImage) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.85)
    }
}
