import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
import NowfrogCore

/// The ExploreIT section as the screens see it: the store's library, the Explore sort order (kept on this device,
/// like the PWA's localStorage), the per-launch shuffle seed and every action.
@MainActor @Observable
final class ExploreModel {
    /// The running model, for the Shortcuts action (it hands photos over through the inbox, then asks for a sync).
    @ObservationIgnored static weak var live: ExploreModel?

    private(set) var photos: [ExplorePhoto] = []
    private(set) var rowTexts: [Int: String] = [:]
    private(set) var order: [String] = []
    private(set) var loaded = false
    /// Every photo in the Explore order (whole library: bug B2).
    private(set) var explore: [ExplorePhoto] = []
    private(set) var tags: [ExploreTagSummary] = []
    private(set) var liked: [ExplorePhoto] = []
    private(set) var uploadsWaiting = 0
    /// Photos being prepared for upload (HEIC → JPEG); the share button is disabled meanwhile (bug B13).
    private(set) var preparing: (done: Int, total: Int)?

    var sort: ExploreSort = ExploreModel.savedSort() {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: "exploreit.sort")
            rebuild()
        }
    }

    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    var toast: String?

    /// A new order every launch, stable while the app runs (the PWA's session seed).
    let seed = ExploreOrder.newSeed()

    @ObservationIgnored let store: ExploreStore
    @ObservationIgnored let session: ExploreSessionStore
    @ObservationIgnored let transport: any HTTPTransport
    @ObservationIgnored let searchIndex: SearchIndex
    @ObservationIgnored let images: ExploreImageLoader
    @ObservationIgnored let inbox: ExploreInbox
    /// Set by AppEnvironment: syncs ExploreIT now and returns when it is done.
    @ObservationIgnored var syncHandler: (@MainActor () async -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var syncDebounce: Task<Void, Never>?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    private var byId: [String: ExplorePhoto] = [:]

    init(store: ExploreStore, session: ExploreSessionStore, transport: any HTTPTransport, searchIndex: SearchIndex,
         filesDirectory: URL, cacheDirectory: URL, inbox: ExploreInbox) {
        self.store = store
        self.session = session
        self.transport = transport
        self.searchIndex = searchIndex
        self.inbox = inbox
        images = ExploreImageLoader(filesDirectory: filesDirectory, cacheDirectory: cacheDirectory, session: session)
        Self.live = self
    }

    nonisolated static func savedSort() -> ExploreSort {
        UserDefaults.standard.string(forKey: "exploreit.sort").flatMap(ExploreSort.init(rawValue:)) ?? .random
    }

    /// Where the Shortcuts action leaves photos: `Application Support/nowfrog/exploreit-inbox`.
    nonisolated static func inboxDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog", isDirectory: true)
            .appendingPathComponent("exploreit-inbox", isDirectory: true)
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let index = self.searchIndex
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.apply(snapshot)
                await index.replace(section: .exploreit, items: await store.searchItems())
            }
        }
        activeObserver = Self.observeActivation { [weak self] in self?.becameActive() }
        becameActive()
    }

    /// Formed outside the main actor: NotificationCenter calls the block itself.
    nonisolated private static func observeActivation(_ action: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in action() }
        }
    }

    /// Photos added from Shortcuts while the app was closed become uploads now.
    func becameActive() {
        Task { [weak self] in
            guard let self else { return }
            if await self.importInbox() > 0 { self.scheduleSync() }
        }
    }

    private func apply(_ snapshot: ExploreStore.Snapshot) {
        photos = snapshot.photos
        rowTexts = snapshot.rowTexts
        order = snapshot.order
        byId = Dictionary(snapshot.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        uploadsWaiting = snapshot.photos.filter(\.pendingUpload).count
        loaded = true
        rebuild()
    }

    private func rebuild() {
        explore = ExploreOrder.sorted(photos, by: sort, seed: seed)
        tags = ExploreTags.summaries(photos)
        let apiOrder = photos.sorted { $0.timestamp != $1.timestamp ? $0.timestamp > $1.timestamp : $0.id < $1.id }
        liked = ExploreProfile.liked(apiOrder, order: order)
    }

    // MARK: Reading

    func photo(_ id: String) -> ExplorePhoto? { byId[id] }

    /// A tag's page: the whole tag, always session-shuffled like the web's TagView.
    func photos(tagged tag: String) -> [ExplorePhoto] {
        ExploreOrder.sorted(ExploreOrder.tagged(photos, tag), by: .random, seed: seed)
    }

    // MARK: Actions

    private func run(_ done: String? = nil, _ work: @escaping @Sendable (ExploreStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
                if let done { self?.toast = done }
                self?.scheduleSync()
            } catch {
                self?.errorMessage = AppEnvironment.describe(error)
            }
        }
    }

    /// Sends changes a moment after the last one (a burst of likes goes in one sync).
    func scheduleSync() {
        syncDebounce?.cancel()
        syncDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.syncHandler?()
        }
    }

    func syncNow() async { await syncHandler?() }

    func toggleLike(_ id: String) {
        guard let p = photo(id) else { return }
        let liked = !p.liked
        run { try await $0.setLiked(id, liked) }
    }

    func setHashtags(_ id: String, _ text: String) { run("Tags saved") { try await $0.setHashtags(id, text) } }
    func delete(_ id: String) { run("Photo deleted") { try await $0.delete(id) } }

    func saveProfile(order: [String], rowTexts: [Int: String]) async -> Bool {
        do {
            try await store.saveProfile(order: order, rowTexts: rowTexts)
            toast = "Profile saved"
            scheduleSync()
            return true
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return false
        }
    }

    func allActivity() async -> [ActivityEvent] { await store.allActivity() }

    // MARK: Uploads

    /// Bulk add: each photo is prepared (HEIC → JPEG), staged and queued; they upload one by one, offline-safe.
    /// Returns how many were added (duplicates of a photo still waiting are skipped).
    @discardableResult
    func add(_ items: [Data], hashtags: String, rating: Int) async -> Int {
        guard preparing == nil, !items.isEmpty else { return 0 }
        preparing = (0, items.count)
        defer { preparing = nil }
        var added = 0, dupes = 0, unreadable = 0
        for (i, raw) in items.enumerated() {
            let prepared = await Task.detached(priority: .userInitiated) { ExploreImageWork.prepare(raw) }.value
            preparing = (i + 1, items.count)
            guard let prepared else { unreadable += 1; continue }
            do {
                switch try await store.addPhoto(data: prepared.data, ext: prepared.ext, hashtags: hashtags, rating: rating) {
                case .added: added += 1
                case .duplicate: dupes += 1
                }
            } catch {
                errorMessage = AppEnvironment.describe(error)
            }
        }
        if added > 0 {
            toast = added == 1 ? "Photo added · uploading" : "\(added) photos added · uploading"
            scheduleSync()
        } else if dupes > 0 {
            toast = "Already waiting to upload"
        }
        if unreadable > 0 { errorMessage = unreadable == 1 ? "One file is not an image nowfrog can read." : "\(unreadable) files are not images nowfrog can read." }
        return added
    }

    /// Takes whatever the Shortcuts action left in the inbox.
    @discardableResult
    func importInbox() async -> Int {
        do {
            return try await store.importInbox(inbox)
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return 0
        }
    }

    // MARK: Server

    func logIn(password: String) async throws {
        guard let base = await session.baseURL() else { throw AppError.noServer }
        let api = ExploreITAPI(api: APIClient(baseURL: base, auth: .none, transport: transport))
        await session.save(token: try await api.login(password: password))
    }

    func logOut() async {
        await session.clear()
    }

    /// The original file (downloaded on demand), for Save / Share.
    func original(_ photo: ExplorePhoto) async -> URL? {
        if let url = await images.originalFile(photo.filename) { return url }
        errorMessage = "The photo could not be downloaded. Check the connection."
        return nil
    }
}

/// Image preparation off the main thread (ImageIO only: thread-safe).
enum ExploreImageWork {
    struct Prepared: Sendable {
        let data: Data
        let ext: String
    }

    /// JPEG, PNG, WebP and GIF go as they are; HEIC and anything else become JPEG so the PC side can read them
    /// (bug B26). The orientation is applied while re-encoding.
    nonisolated static func prepare(_ raw: Data) -> Prepared? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil), let type = CGImageSourceGetType(src) as String?,
              CGImageSourceGetCount(src) > 0 else { return nil }
        let ut = UTType(type)
        if ut == .jpeg { return Prepared(data: raw, ext: "jpg") }
        if ut == .png { return Prepared(data: raw, ext: "png") }
        if ut == .webP { return Prepared(data: raw, ext: "webp") }
        if ut == .gif { return Prepared(data: raw, ext: "gif") }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 100_000]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Prepared(data: out as Data, ext: "jpg")
    }
}
