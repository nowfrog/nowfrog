import SwiftUI
import UIKit
import Photos
import PhotosUI
import NowfrogCore

/// The SmileAI section as the screens see it: a copy of the store's snapshot, the gallery's filters, upload progress
/// and every action. Changes are made in the store (offline first) and sent by the sync engine.
@MainActor @Observable
final class SmileAIModel {
    private(set) var media: [SmileMedia] = []
    private(set) var favorites: Set<String> = []
    private(set) var storage: SmileStorage?
    /// R2 of the whole Cloudflare account (every app's bucket), from the nowfrog Worker: the free 10 GB are shared.
    private(set) var account: CloudStorage? = SmileAIModel.savedAccount()
    /// What the storage bars show: the whole account when the Worker answered, else SmileAI's own count.
    var shownStorage: SmileStorage? { account?.asSmile ?? storage }
    private(set) var lastPullAt: Date?
    private(set) var loaded = false
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    var toast: String?

    // Gallery options, kept on this device (web: chips are per session; columns are new).
    var filter = SmileGalleryFilter()
    var showTagChips = false
    var columns = 3
    /// Shorts uploaded in this session come first in the feed (web).
    var freshShorts: [String] = []
    /// Shorts options (web: AP toggle, mute starts on).
    var autoplayNext = false
    var muted = true
    /// Files being prepared before they enter the queue (video export, HEIC → JPEG).
    private(set) var preparing = 0

    @ObservationIgnored let store: SmileAIStore
    @ObservationIgnored let session: SmileAIAppSession
    @ObservationIgnored let transport: any HTTPTransport
    @ObservationIgnored let searchIndex: SearchIndex
    @ObservationIgnored let loader: SmileMediaLoader
    let progress: SmileUploadProgress
    /// Set by AppEnvironment: the nowfrog Worker (storage of the whole account).
    @ObservationIgnored var nowfrogAPI: (@MainActor () async -> APIClient?)?
    @ObservationIgnored private var accountAskedAt: Date?
    /// Set by AppEnvironment: syncs SmileAI now.
    @ObservationIgnored var requestSync: (@MainActor () -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var syncDebounce: Task<Void, Never>?

    init(store: SmileAIStore, session: SmileAIAppSession, transport: any HTTPTransport, searchIndex: SearchIndex,
         progress: SmileUploadProgress) {
        self.store = store
        self.session = session
        self.transport = transport
        self.searchIndex = searchIndex
        self.progress = progress
        loader = SmileMediaLoader(store: store, session: session)
        let d = UserDefaults.standard
        let c = d.integer(forKey: "smileai.columns")
        columns = (2...4).contains(c) ? c : 3
        autoplayNext = d.bool(forKey: "smileai.autoplayNext")
    }

    func savePrefs() {
        UserDefaults.standard.set(columns, forKey: "smileai.columns")
        UserDefaults.standard.set(autoplayNext, forKey: "smileai.autoplayNext")
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let index = self.searchIndex
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.media = snapshot.media
                self.favorites = snapshot.favorites
                self.storage = snapshot.storage
                self.lastPullAt = snapshot.lastPullAt
                self.loaded = true
                self.warmThumbnails()
                await index.replace(section: .smileai, items: await store.searchItems())
            }
        }
        // Files left by the Shortcuts action: picked up now and every time the app comes back.
        Task { await ingestInbox() }
        activeObserver = Self.observeActive { [weak self] in
            Task { await self?.ingestInbox() }
            self?.warmThumbnails()
        }
    }

    /// Asks the Worker for the account's storage (at most every 5 minutes; the figures move slowly). Kept on the
    /// phone, so the bar shows the last figures offline.
    func refreshAccountStorage() async {
        if let at = accountAskedAt, Date().timeIntervalSince(at) < 300 { return }
        accountAskedAt = Date()
        guard let api = await nowfrogAPI?(), let s: CloudStorage = try? await api.get("storage") else { return }
        account = s
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "smileai.accountStorage") }
    }

    private static func savedAccount() -> CloudStorage? {
        UserDefaults.standard.data(forKey: "smileai.accountStorage").flatMap { try? JSONDecoder().decode(CloudStorage.self, from: $0) }
    }

    /// The gallery's thumbnails made ahead, on Wi-Fi (Shorts have no tiles).
    private func warmThumbnails() {
        let shortKeys = Set(self.shorts.map(\.key))
        loader.warmUp(media.filter { !shortKeys.contains($0.key) })
    }

    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    /// Formed outside the main actor (NotificationCenter calls it on the main queue).
    nonisolated static func observeActive(_ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    func ingestInbox() async {
        let result = await store.ingestInbox()
        if result.staged > 0 {
            toast = result.staged == 1 ? "1 file from Shortcuts queued" : "\(result.staged) files from Shortcuts queued"
            scheduleSync(now: true)
        }
        if !result.refused.isEmpty {
            errorMessage = "Not uploaded (wrong type or too large): \(result.refused.joined(separator: ", "))"
        }
    }

    // MARK: Reading

    var gallery: [SmileMedia] { SmileQuery.gallery(media, favorites: favorites, filter: filter) }
    var untagged: [SmileMedia] { SmileQuery.untagged(media) }
    var tags: [String] { SmileQuery.tags(media) }
    var models: [String] { SmileQuery.models(media) }
    var shorts: [SmileMedia] { SmileQuery.shorts(media) }
    var counts: SmileCounts { SmileQuery.counts(media, favorites: favorites) }
    var uploadsWaiting: [SmileMedia] { media.filter(\.pendingUpload) }

    func item(_ key: String) -> SmileMedia? { media.first { $0.key == key } }
    func isFavorite(_ key: String) -> Bool { favorites.contains(key) }

    func shortsOrder() -> [SmileMedia] {
        var rng = SystemRandomNumberGenerator()
        return SmileQuery.shortsOrder(shorts, first: freshShorts, using: &rng)
    }

    // MARK: Actions

    private func run(_ done: String? = nil, _ work: @escaping @Sendable (SmileAIStore) async throws -> Void) {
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

    /// Sends changes a moment after the last one (a burst of edits goes in one sync).
    func scheduleSync(now: Bool = false) {
        syncDebounce?.cancel()
        syncDebounce = Task { [weak self] in
            if !now { try? await Task.sleep(for: .seconds(1.5)) }
            guard !Task.isCancelled else { return }
            self?.requestSync?()
        }
    }

    func categorize(_ key: String, tag: String, model: String, prompt: String) async -> Bool {
        do {
            try await store.categorize(key, tag: tag, model: model, prompt: prompt)
            scheduleSync()
            return true
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return false
        }
    }

    func delete(_ key: String) { run("Deleted") { try await $0.delete(key) } }

    func toggleFavorite(_ key: String) {
        let on = !isFavorite(key)
        run(on ? "Added to favourites" : nil) { try await $0.setFavorite(key, on) }
    }

    func recordWatched(_ key: String, seconds: Int) {
        let store = self.store
        Task { await store.recordWatched(key, seconds: seconds) }
    }

    // MARK: Uploads

    /// Prepares and queues picked files: videos are made faststart (playable while downloading), images the server
    /// would not list (HEIC…) become JPEG. Everything waits in the queue when offline.
    func upload(_ files: [SmilePickedFile], to folder: SmileFolder) async {
        var queued = 0
        var problems: [String] = []
        for file in files {
            preparing += 1
            let prepared = await SmileUploadPrep.prepare(file, for: folder)
            preparing -= 1
            guard let prepared else { problems.append(file.name); continue }
            do {
                let m = try await store.stageUpload(file: prepared.url, originalName: prepared.name, folder: folder, move: prepared.temporary)
                if folder == .tiky { freshShorts.insert(m.key, at: 0) }
                queued += 1
            } catch {
                problems.append(AppEnvironment.describe(error))
            }
            if file.temporary { try? FileManager.default.removeItem(at: file.url) }
        }
        if queued > 0 {
            toast = queued == 1 ? "1 upload queued" : "\(queued) uploads queued"
            scheduleSync(now: true)
        }
        if !problems.isEmpty { errorMessage = "Not uploaded: " + problems.joined(separator: "; ") }
    }

    /// Items picked in Photos, read as files (keeping their names), then prepared and queued.
    func importPicked(_ items: [PhotosPickerItem], to folder: SmileFolder) async {
        var files: [SmilePickedFile] = []
        preparing += 1
        for item in items {
            let isMovie = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
            if isMovie, let t = try? await item.loadTransferable(type: SmileMovieTransfer.self) {
                files.append(t.file)
            } else if !isMovie, let t = try? await item.loadTransferable(type: SmileImageTransfer.self) {
                files.append(t.file)
            } else {
                errorMessage = "One of the items could not be read from Photos."
            }
        }
        preparing -= 1
        await upload(files, to: folder)
    }

    // MARK: Share and save

    func shareFile(_ m: SmileMedia) async -> URL? {
        if let url = await loader.file(m) { return url }
        errorMessage = "The file could not be downloaded. Check the connection."
        return nil
    }

    func saveToPhotos(_ m: SmileMedia) async {
        guard let url = await shareFile(m) else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorMessage = "nowfrog may not add to Photos. Allow it in Settings › nowfrog › Photos."
            return
        }
        let isVideo = m.isVideo
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            }
            toast = "Saved to Photos"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Account

    func logIn(password: String) async throws {
        guard let base = await session.baseURL() else { throw AppError.noServer }
        let token = try await SmileAIAPI(api: APIClient(baseURL: base, auth: .none, transport: transport)).login(password: password)
        await session.save(token: token)
    }

    /// Forgets the token and the mirror; uploads still waiting stay queued for the next login.
    func logOut() async {
        await session.save(token: nil)
    }
}
