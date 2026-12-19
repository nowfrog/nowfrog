import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
import NowfrogCore

/// The Games section as the screens see it: a copy of the store's library, refreshed on every change, the
/// collection's display options (kept on this device, like the web's localStorage) and every action.
@MainActor @Observable
final class GamesModel {
    private(set) var games: [GameRecord] = []
    private(set) var tags: [GameTag] = []
    private(set) var screenshots: [GameScreenshot] = []
    private(set) var loaded = false
    /// Moves when a play session is logged, changed or removed, here or by Claude: the screens showing activity reload.
    private(set) var activityRevision = 0
    /// Moves when a game or a list changes: the figures made from the whole library are computed again.
    private(set) var libraryRevision = 0
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    /// Short confirmation ("Game added"), like the web's toasts.
    var toast: String?

    // Collection options (web: halffrog-sort, halffrog-cols, halffrog-labels).
    // Saved by `savePrefs()` when the view sees a change (no didSet: init must not write them back).
    var sort: GameSort = .recent
    var reverse = false
    var columns = 3
    var showLabels = true
    var filter: GameStatus?
    var search = ""

    @ObservationIgnored let store: GamesStore
    @ObservationIgnored let session: GamesSession
    @ObservationIgnored let transport: any HTTPTransport
    @ObservationIgnored let searchIndex: SearchIndex
    @ObservationIgnored let images: GameImageLoader
    @ObservationIgnored let exportsDirectory: URL
    /// Set by AppEnvironment: syncs HalfFrog now (after a change, or from "Sync now").
    @ObservationIgnored var requestSync: (@MainActor () -> Void)?
    /// Set by AppEnvironment: a HalfFrog sync that starts now and is waited for.
    @ObservationIgnored var syncAndWait: (@MainActor () async -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var syncDebounce: Task<Void, Never>?
    let calendar = Calendar.autoupdatingCurrent

    init(store: GamesStore, session: GamesSession, transport: any HTTPTransport, searchIndex: SearchIndex,
         filesDirectory: URL, cacheDirectory: URL, exportsDirectory: URL) {
        self.store = store
        self.session = session
        self.transport = transport
        self.searchIndex = searchIndex
        self.exportsDirectory = exportsDirectory
        images = GameImageLoader(filesDirectory: filesDirectory, cacheDirectory: cacheDirectory, session: session)
        let d = UserDefaults.standard
        if let s = d.string(forKey: "games.sort"), let v = GameSort(rawValue: s) { sort = v }
        reverse = d.bool(forKey: "games.reverse")
        let c = d.integer(forKey: "games.columns")
        columns = c == 2 ? 2 : 3
        showLabels = d.object(forKey: "games.labels") == nil ? true : d.bool(forKey: "games.labels")
    }

    func savePrefs() {
        let d = UserDefaults.standard
        d.set(sort.rawValue, forKey: "games.sort")
        d.set(reverse, forKey: "games.reverse")
        d.set(columns, forKey: "games.columns")
        d.set(showLabels, forKey: "games.labels")
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let index = self.searchIndex
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                if self.games != snapshot.games || self.tags != snapshot.tags { self.libraryRevision += 1 }
                self.games = snapshot.games
                self.tags = snapshot.tags
                self.screenshots = snapshot.screenshots
                self.loaded = true
                if self.activityRevision != snapshot.activityRevision { self.activityRevision = snapshot.activityRevision }
                await index.replace(section: .games, items: GameSearch.items(snapshot.games, tags: snapshot.tags))
            }
        }
    }

    // MARK: Reading

    var options: GameQueryOptions { GameQueryOptions(search: search, filter: filter, sort: sort, reverse: reverse) }
    var sections: [GameSection] { GameQuery.run(games, tags: tags, options: options) }
    var counts: GameCounts { GameQuery.counts(games, tags: tags) }
    var visibleTags: [GameTag] { tags.filter { !$0.hidden }.sorted { $0.label.localizedLowercase < $1.label.localizedLowercase } }

    func game(_ id: String) -> GameRecord? { games.first { $0.id == id } }

    func screenshots(for gameId: String) -> [GameScreenshot] { screenshots.filter { $0.gameId == gameId } }

    func isTagHidden(_ label: String) -> Bool { tags.contains { $0.label == label && $0.hidden } }

    // MARK: Actions

    private func run(_ done: String? = nil, _ work: @escaping @Sendable (GamesStore) async throws -> Void) {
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
    func scheduleSync() {
        syncDebounce?.cancel()
        syncDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.requestSync?()
        }
    }

    func create(_ draft: GameRecord) async -> GameRecord? {
        do {
            let g = try await store.create(draft)
            toast = "Game added"
            scheduleSync()
            return g
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return nil
        }
    }

    func update(_ game: GameRecord) async -> Bool {
        do {
            try await store.update(game)
            toast = "Game updated"
            scheduleSync()
            return true
        } catch {
            errorMessage = AppEnvironment.describe(error)
            return false
        }
    }

    func setStatus(_ id: String, _ status: GameStatus) { run(status.label) { try await $0.setStatus(id, status) } }
    func setRating(_ id: String, _ rating: Double) { run { try await $0.setRating(id, rating) } }
    func setFavorite(_ id: String, _ on: Bool) { run(on ? "Added to favourites" : nil) { try await $0.setFavorite(id, on) } }
    func setHidden(_ id: String, _ on: Bool) { run(on ? "Game hidden" : "Game visible") { try await $0.setHidden(id, on) } }
    func delete(_ id: String) { run("Game deleted") { try await $0.delete(id) } }

    func createTag(_ label: String) { run("List created") { _ = try await $0.createTag(label: label) } }
    func renameTag(_ id: String, _ label: String) { run { try await $0.renameTag(id, to: label) } }
    func setTagHidden(_ id: String, _ on: Bool) { run { try await $0.setTagHidden(id, on) } }
    func deleteTag(_ id: String) { run("List deleted") { try await $0.deleteTag(id) } }

    func deleteScreenshot(_ filename: String) { run("Screenshot deleted") { try await $0.deleteScreenshot(filename) } }
    func removeSave(_ gameId: String) { run("Save removed") { try await $0.removeSave(gameId: gameId) } }

    func logSession(_ gameId: String, minutes: Int, at: Date) {
        run("Session logged") { _ = try await $0.logSession(gameId: gameId, minutes: minutes, at: at) }
    }

    func updateSession(_ id: UUID, minutes: Int, at: Date) {
        run("Session updated") { try await $0.replaceSession(id, minutes: minutes, at: at) }
    }

    func deleteSession(_ id: UUID) { run("Session deleted") { _ = try await $0.removeSession(id) } }

    /// For Claude's commands about a game this phone does not have yet.
    func refreshFromServer() async { await syncAndWait?() }

    func activity(for gameId: String) async -> [ActivityEvent] { await store.activity(for: gameId) }
    func allActivity() async -> [ActivityEvent] { await store.allActivity() }

    /// Screenshots from Photos or Files: HEIC becomes JPEG first (so names match the web's content hash),
    /// a thumbnail (≤ 480 px) is made on the phone, everything waits in the upload queue if offline.
    func addScreenshots(_ items: [Data], to gameId: String) async {
        var added = 0, dupes = 0
        for raw in items {
            let prepared = await Task.detached(priority: .userInitiated) { GameImageWork.screenshot(raw) }.value
            guard let prepared else { errorMessage = "One of the images could not be read."; continue }
            do {
                let r = try await store.addScreenshot(gameId: gameId, data: prepared.data, ext: prepared.ext, thumb: prepared.thumb)
                if case .added = r { added += 1 } else { dupes += 1 }
            } catch {
                errorMessage = AppEnvironment.describe(error)
            }
        }
        if added > 0 { toast = added == 1 ? "Screenshot added" : "\(added) screenshots added"; scheduleSync() }
        else if dupes > 0 { toast = "Screenshot already exists" }
    }

    /// A custom cover, resized to at most 528×792 JPEG q 0.86 like the web.
    func setCover(_ data: Data, for gameId: String) async {
        guard let jpeg = await Task.detached(priority: .userInitiated, operation: { GameImageWork.cover(data) }).value else {
            errorMessage = "The image could not be read."
            return
        }
        do {
            try await store.setCustomCover(gameId: gameId, jpeg: jpeg)
            toast = "Cover updated"
            scheduleSync()
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    func setCoverURL(_ url: String, for gameId: String) { run("Cover updated") { try await $0.setCoverURL(gameId: gameId, url: url) } }

    /// The save from Files (in-app) or the share sheet: any file; a ZIP goes up as it is, anything else (`.sav`,
    /// `.srm`, `.state`…) wrapped in a ZIP under its own name (`GameSaveArchive`). Replaces the game's save.
    func attachSave(from url: URL, to gameId: String) async {
        do {
            try await importSave(url, to: gameId)
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    /// `attachSave`, throwing (the share intake reports per item).
    func importSave(_ url: URL, to gameId: String) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let zip = try await Task.detached(priority: .userInitiated) { () throws -> Data in
            try GameSaveArchive.zip(try Data(contentsOf: url, options: .mappedIfSafe), filename: name)
        }.value
        try await store.attachSave(gameId: gameId, zip: zip)
        toast = "Save queued for upload"
        scheduleSync()
    }

    /// A game made from the share sheet's "New game…": only its title, like the web's quick add.
    func createGame(titled title: String) async throws -> GameRecord {
        let g = try await store.create(GameRecord.new(id: "", title: title, nowMs: 0, today: ""))
        toast = "Game added"
        scheduleSync()
        return g
    }

    /// Screenshots or a cover from a shared file (the share intake): the same preparation as the pickers.
    func importScreenshot(_ data: Data, to gameId: String) async throws {
        guard let prepared = await Task.detached(priority: .userInitiated, operation: { GameImageWork.screenshot(data) }).value else {
            throw GamesStoreError.invalid("The image could not be read.")
        }
        _ = try await store.addScreenshot(gameId: gameId, data: prepared.data, ext: prepared.ext, thumb: prepared.thumb)
        scheduleSync()
    }

    func importCover(_ data: Data, to gameId: String) async throws {
        guard let jpeg = await Task.detached(priority: .userInitiated, operation: { GameImageWork.cover(data) }).value else {
            throw GamesStoreError.invalid("The image could not be read.")
        }
        try await store.setCustomCover(gameId: gameId, jpeg: jpeg)
        scheduleSync()
    }

    /// Downloads the save (zip) to share or keep in Files.
    func downloadSave(_ game: GameRecord) async -> URL? {
        guard !game.saveFile.isEmpty else { return nil }
        if let url = await images.file(.asset(.saves, game.saveFile)) { return url }
        errorMessage = "The save could not be downloaded. Check the connection."
        return nil
    }

    /// The full-size original of a screenshot (downloaded on demand).
    func original(_ shot: GameScreenshot) async -> UIImage? {
        await images.image(.asset(.screenshots, shot.filename), px: 2400)
    }

    // MARK: Server

    private func api() async -> HalfFrogAPI? {
        guard let base = await session.baseURL() else { return nil }
        let token = await session.apiToken()
        return HalfFrogAPI(api: APIClient(baseURL: base, auth: token.map { .bearer($0) } ?? .none, transport: transport))
    }

    func logIn(password: String) async throws {
        guard let base = await session.baseURL() else { throw AppError.noServer }
        let api = HalfFrogAPI(api: APIClient(baseURL: base, auth: .none, transport: transport))
        let tokens = try await api.login(password: password)
        await session.save(apiToken: tokens.token, assetToken: tokens.assetToken)
    }

    func logOut() async {
        await session.clear()
    }

    func igdbSearch(_ query: String) async throws -> [IGDBGame] {
        guard let api = await api() else { throw AppError.noServer }
        return try await api.igdbSearch(query)
    }

    func igdbDetails(_ id: Int) async -> IGDBGame? {
        guard let api = await api() else { return nil }
        return try? await api.igdbDetails(id)
    }

    // MARK: Export

    /// Settings › Export CSV → Documents/Exports/halffrog-YYYY-MM-DD.csv (UTF-8 with BOM, like the web).
    func exportCSV() throws -> URL {
        let name = "halffrog-\(GameFormat.day(Date(), calendar: calendar)).csv"
        try FileManager.default.createDirectory(at: exportsDirectory, withIntermediateDirectories: true)
        let url = exportsDirectory.appendingPathComponent(name)
        try Data(GameCSV.make(games).utf8).write(to: url, options: .atomic)
        return url
    }
}

/// Image preparation off the main thread (ImageIO only: thread-safe).
enum GameImageWork {
    struct Screenshot: Sendable {
        let data: Data
        let ext: String
        let thumb: (data: Data, mime: String)?
    }

    static func screenshot(_ raw: Data) -> Screenshot? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil), let type = CGImageSourceGetType(src) as String? else { return nil }
        let ut = UTType(type)
        var data = raw
        var ext = "jpg"
        if ut == .png {
            ext = "png"
        } else if ut == .jpeg {
            ext = "jpg"
        } else if ut == .webP {
            ext = "webp"
        } else {
            // HEIC and anything else: JPEG, so the content hash (and the name) is the same as the web's would be.
            guard let jpeg = encode(src, as: UTType.jpeg.identifier, maxPx: nil, quality: 0.9) else { return nil }
            data = jpeg
        }
        let thumb: (data: Data, mime: String)?
        if let webp = encode(src, as: UTType.webP.identifier, maxPx: 480, quality: 0.82) {
            thumb = (data: webp, mime: "image/webp")
        } else if let jpeg = encode(src, as: UTType.jpeg.identifier, maxPx: 480, quality: 0.82) {
            // iOS may lack a WebP encoder: the patched Worker stores the real type under the .webp name.
            thumb = (data: jpeg, mime: "image/jpeg")
        } else {
            thumb = nil
        }
        return Screenshot(data: data, ext: ext, thumb: thumb)
    }

    static func cover(_ raw: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 528
        var h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 792
        if let o = props[kCGImagePropertyOrientation] as? NSNumber, (5...8).contains(o.intValue) { swap(&w, &h) }
        let scale = min(1, 528 / max(w, 1), 792 / max(h, 1))
        let maxPx = Int((max(w, h) * scale).rounded())
        return encode(src, as: UTType.jpeg.identifier, maxPx: maxPx, quality: 0.86)
    }

    /// Re-encodes the first frame, optionally downsampled so its longer side is `maxPx`.
    static func encode(_ src: CGImageSource, as type: String, maxPx: Int?, quality: Double) -> Data? {
        let supported = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        guard supported.contains(type) else { return nil }
        let image: CGImage?
        if let maxPx {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: max(1, maxPx)]
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 100_000]
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }
        guard let image else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
