import SwiftUI
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import NowfrogCore

/// Lets the archiver (built before the environment exists) reach the Music YouTube engine, started on first use.
final class SavedYouTubeLink: @unchecked Sendable {
    @MainActor var provider: (@MainActor () async -> YouTubeClient?)?

    @MainActor func client() async -> YouTubeClient? { await provider?() }
}

/// Library › Saved: links and files kept on the phone for offline reading and viewing (Documents/Saved/<id>/).
/// Downloads run one at a time, on the phone; links Claude sends wait for Andrea's tap first.
@MainActor @Observable
final class SavedModel {
    let store: SavedStore
    @ObservationIgnored let archiver: SavedArchiver
    @ObservationIgnored let youtubeLink = SavedYouTubeLink()

    private(set) var items: [SavedItem] = []
    private(set) var loaded = false
    /// 0…1 while an item's big files download.
    private(set) var progress: [String: Double] = [:]
    private(set) var bytesUsed = 0
    /// "Importing 2 of 5" while the "+" adds photos, videos or files.
    private(set) var importing: (done: Int, total: Int)?
    var toast: String?
    var errorMessage: String?
    /// Sites signed in from Saved (Instagram), refreshed when the settings open.
    private(set) var signedIn: Set<SavedLoginSite> = []

    /// The nowfrog Worker (Claude's `save_link` inbox); nil when not logged in.
    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var texts: [String: String] = [:]
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(directory: URL, search: SearchIndex) {
        store = SavedStore(directory: directory)
        let resolver = SavedSystemResolver()
        let link = youtubeLink
        archiver = SavedArchiver(store: store, transport: SavedNoRedirects.transport(),
                                 downloader: SavedDownloader(resolver: resolver),
                                 youtube: SavedYouTubeEngine(client: { await link.client() }),
                                 muxer: SavedAVMuxer(), renderer: SavedWebRenderer(resolver: resolver), resolver: resolver,
                                 sessions: SavedSessionStore(), sessionTransport: SavedNoRedirects.cookielessTransport(),
                                 harvester: SavedWebHarvester(resolver: resolver))
        self.search = search
    }

    // MARK: Lifecycle

    func start() {
        Task {
            await archiver.setProgressHandler { id, value in
                Task { @MainActor [weak self] in self?.progress[id] = value }
            }
            await reload()
            await refreshSignIns()
            for item in items.reversed() where item.state == .queued || item.state == .downloading { enqueue(item.id) }
            await drainInbox()
        }
    }

    func becameActive() {
        Task {
            await drainInbox()
            for item in items.reversed() where item.state == .queued { enqueue(item.id) }
        }
    }

    func reload() async {
        _ = try? await store.load()
        items = await store.all()
        loaded = true
        await refreshStats()
    }

    func refreshStats() async {
        bytesUsed = (try? await store.bytesUsed()) ?? 0
        var found: [String: String] = [:]
        for item in items {
            if let t = await store.text(of: item.id, maxCharacters: SavedSearch.maxBodyCharacters) { found[item.id] = t }
        }
        texts = found
        await search.replace(section: .saved, items: SavedSearch.items(items) { found[$0] })
    }

    /// The saved text of an item (article body, caption), for the list's full-text search.
    func fullText(_ id: String) -> String? { texts[id] }

    private func put(_ item: SavedItem) {
        if let i = items.firstIndex(where: { $0.id == item.id }) {
            items[i] = item
        } else {
            items.insert(item, at: 0)
            items.sort { $0.savedAt > $1.savedAt }
        }
    }

    func item(_ id: String) -> SavedItem? { items.first { $0.id == id } }

    func fileURL(_ file: SavedFile, of item: SavedItem) -> URL {
        store.folder(for: item.id).appendingPathComponent(file.path)
    }

    // MARK: Adding

    func add(_ url: URL, title: String?, tags: [String], origin: SavedOrigin) async throws {
        let item = try await archiver.add(url: url, title: title, tags: tags, origin: origin)
        put(item)
        if item.state == .queued || item.state == .failed || item.state == .partial { enqueue(item.id) }
        if item.state == .awaitingApproval { await refreshStats() }
    }

    /// Keeps a copy of a file (the share sheet, Shortcuts, the "+" and Claude all come through here). `awaitingApproval`:
    /// a file Claude sent waits for Save or Ignore, like Claude's links.
    @discardableResult
    func importFile(_ file: URL, title: String?, origin: SavedOrigin, refresh: Bool = true,
                    awaitingApproval: Bool = false) async throws -> SavedItem {
        let type = UTType(filenameExtension: file.pathExtension)
        let kind: SavedKind
        if type?.conforms(to: .pdf) == true { kind = .pdf }
        else if type?.conforms(to: .image) == true { kind = .image }
        else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true { kind = .video }
        else { kind = .file }
        let item = try await archiver.importFile(at: file, kind: kind, title: title, origin: origin, awaitingApproval: awaitingApproval)
        put(item)
        if refresh { await refreshStats() }
        return item
    }

    /// A file Claude sent with `saved_add_file`: kept, waiting for Andrea's Save.
    private func importSent(_ file: SavedInbox.File, _ data: Data) async throws {
        let copy = try await Task.detached(priority: .userInitiated) { try SavedImport.write(data, named: file.filename) }.value
        defer { SavedImport.discard(copy) }
        var item = try await importFile(copy, title: file.title, origin: .claude, refresh: false, awaitingApproval: true)
        if !file.tags.isEmpty, let tagged = try? await store.update(item.id, { $0.tags = file.tags }) {
            item = tagged
            put(item)
        }
    }

    /// "+" › Photo or Video: the originals from Photos (name, quality and metadata kept), one item each.
    func importPicked(_ picks: [PhotosPickerItem]) async {
        await importBatch(picks.count, name: { "Item \($0 + 1)" }) { i in
            let pick = picks[i]
            let isMovie = pick.supportedContentTypes.contains { $0.conforms(to: .movie) }
            let copy: URL?
            if isMovie {
                copy = try await pick.loadTransferable(type: SavedPickedMovie.self)?.url
            } else {
                copy = try await pick.loadTransferable(type: SavedPickedImage.self)?.url
            }
            guard let copy else { throw SavedImport.Failure(message: "not readable from Photos") }
            defer { SavedImport.discard(copy) }
            try await self.importFile(copy, title: nil, origin: .app, refresh: false)
        }
    }

    /// "+" › File: anything chosen in Files, copied into Saved (the original stays where it is).
    func importDocuments(_ urls: [URL]) async {
        await importBatch(urls.count, name: { urls[$0].lastPathComponent }) { i in
            let url = urls[i]
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let readable = try await Task.detached(priority: .userInitiated) { try SavedImport.materialize(url) }.value
            try await self.importFile(readable, title: nil, origin: .app, refresh: false)
        }
    }

    /// One at a time with "Importing n of m"; a toast for what was added, an alert naming what was not.
    private func importBatch(_ count: Int, name: (Int) -> String, _ one: (Int) async throws -> Void) async {
        guard count > 0 else { return }
        var added = 0
        var failed: [String] = []
        for i in 0..<count {
            importing = (i, count)
            do {
                try await one(i)
                added += 1
            } catch {
                failed.append("\(name(i)): \(error.localizedDescription)")
            }
        }
        importing = nil
        await refreshStats()
        if added > 0 { toast = added == 1 ? "Saved" : "\(added) items saved" }
        if !failed.isEmpty {
            errorMessage = "Not imported (\(failed.count)):\n" + failed.prefix(5).joined(separator: "\n")
                + (failed.count > 5 ? "\n…" : "")
        }
    }

    /// Links Claude saved with `save_link`: kept as "waiting for approval" until Andrea taps Save.
    func drainInbox() async {
        guard !draining, let api = await api?() else { return }
        draining = true
        defer { draining = false }
        do {
            let taken = try await SavedInbox.drain(api, take: { @Sendable link in
                try await self.add(link.url, title: link.title, tags: link.tags, origin: .claude)
            }, takeFile: { @Sendable file, data in
                try await self.importSent(file, data)
            })
            if taken > 0 {
                await refreshStats()
                toast = "Claude sent \(taken) item\(taken == 1 ? "" : "s") to Saved"
            }
        } catch {
            // offline or an older Worker: the links stay in the inbox for the next time
        }
    }

    // MARK: Claude's links

    var awaitingApproval: [SavedItem] { items.filter { $0.state == .awaitingApproval } }

    func approve(_ item: SavedItem) async {
        guard let approved = try? await archiver.approve(item.id) else { return }
        put(approved)
        enqueue(approved.id)
    }

    func ignore(_ item: SavedItem) async {
        await delete(item)
    }

    // MARK: Downloading

    func retry(_ item: SavedItem) { enqueue(item.id) }

    private func enqueue(_ id: String) {
        guard !pending.contains(id) else { return }
        pending.append(id)
        if worker == nil {
            worker = Task { await runQueue() }
        }
    }

    private func runQueue() async {
        beginBackgroundTime()
        while !pending.isEmpty {
            let id = pending.removeFirst()
            guard var current = item(id), current.state != .awaitingApproval else { continue }
            current.state = .downloading
            put(current)
            let result = await archiver.archive(id)
            progress[id] = nil
            if let result { put(result) }
            if result?.state == .queued {
                // offline: the rest waits for the next return to the app
                pending.removeAll()
            }
        }
        worker = nil
        await refreshStats()
        endBackgroundTime()
    }

    private func beginBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Saved downloads") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTime() }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Sign-ins and diagnostics

    func refreshSignIns() async {
        var found: Set<SavedLoginSite> = []
        for site in SavedLoginSite.allCases {
            if await SavedLogins.isSignedIn(site) { found.insert(site) }
        }
        signedIn = found
    }

    func signOut(_ site: SavedLoginSite) async {
        await SavedLogins.signOut(site)
        await refreshSignIns()
        toast = "Signed out of \(site.title)"
    }

    /// The item's diagnostics as text for the clipboard: no cookies, tokens or signed addresses.
    func diagnosticsReport(_ item: SavedItem) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String ?? "?") + " (" + (info["CFBundleVersion"] as? String ?? "?") + ")"
        let device = UIDevice.current
        var report = SavedDiagnostics.report(item, app: version, system: "\(device.systemName) \(device.systemVersion)")
        report += "\nSigned in: " + (signedIn.isEmpty ? "none" : signedIn.map(\.title).sorted().joined(separator: ", "))
        return report
    }

    func copyDiagnostics(_ item: SavedItem) {
        UIPasteboard.general.string = diagnosticsReport(item)
        toast = "Diagnostics copied"
    }

    // MARK: Marks

    func setRead(_ item: SavedItem, _ value: Bool) async {
        if let updated = try? await store.update(item.id, { $0.isRead = value }) { put(updated) }
    }

    func setFavorite(_ item: SavedItem, _ value: Bool) async {
        if let updated = try? await store.update(item.id, { $0.isFavorite = value }) { put(updated) }
    }

    func setTags(_ item: SavedItem, _ raw: String) async {
        let tags = SavedQuery.parseTags(raw)
        if let updated = try? await store.update(item.id, { $0.tags = tags }) {
            put(updated)
            await refreshStats()
        }
    }

    func delete(_ item: SavedItem) async {
        pending.removeAll { $0 == item.id }
        do {
            try await store.delete(item.id)
            items.removeAll { $0.id == item.id }
            await search.remove(id: "saved:\(item.id)")
            bytesUsed = (try? await store.bytesUsed()) ?? bytesUsed
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Actions

    /// Photos and videos of the item (gallery, downloaded video).
    func media(of item: SavedItem) -> [SavedFile] {
        SavedMediaPick.eligible(item, for: .photos)
    }

    /// `files`: the ones chosen in the picker (all the item's photos and videos when nil).
    func saveToPhotos(_ item: SavedItem, files chosen: [SavedFile]? = nil) async {
        let files = (chosen ?? media(of: item)).filter { SavedMediaTarget.photos.accepts($0.role) }
        guard !files.isEmpty else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorMessage = "nowfrog may not add to Photos. Allow it in Settings › nowfrog › Photos."
            return
        }
        let entries = files.map { (url: fileURL($0, of: item), video: $0.role == .video) }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for e in entries {
                    if e.video {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: e.url)
                    } else {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: e.url)
                    }
                }
            }
            toast = entries.count == 1 ? "Saved to Photos" : "\(entries.count) items saved to Photos"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Hands the item's photos (ExploreIT) or photos and videos (SmileAI) to the share intake, the same path as the
    /// share sheet: uploads go through each section's queue. `smile`: SmileAI's AI Photos or Shorts for the videos
    /// (photos always go to AI Photos); the choice becomes the next default. `files`: the ones chosen in the picker
    /// (all the item's photos and videos when nil).
    func send(_ item: SavedItem, to destination: ShareDestination, smile: SmileFolder? = nil, files chosen: [SavedFile]? = nil) async {
        let inbox = ShareIntake.writableInbox()
        let files = chosen ?? media(of: item)
        var count = 0
        do {
            switch destination {
            case .exploreIT, .smileAI:
                for file in files where file.role == .image || file.role == .video {
                    if destination == .exploreIT && file.role != .image { continue }
                    let kind: ShareItemKind = file.role == .video ? .video : .image
                    let folder = destination == .smileAI ? SmileUploadTarget.resolve(smile, isVideo: kind == .video, remembered: nil) : nil
                    try inbox.addFile(at: fileURL(file, of: item), move: false, filename: (file.path as NSString).lastPathComponent,
                                      kind: kind, destination: destination, origin: .shareSheet, smileFolder: folder)
                    count += 1
                }
            case .socialQueue, .movies:
                guard let link = item.link else { return }
                try inbox.addLink(link, title: item.title, destination: destination, origin: .shareSheet)
                count = 1
            default:
                return
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        guard count > 0 else {
            errorMessage = destination == .exploreIT ? "No photos to upload" : "No photos or videos to upload"
            return
        }
        if destination == .smileAI, let smile, files.contains(where: { $0.role == .video }) {
            SmileUploadTarget.remember(smile, isVideo: true, in: ShareContainer.defaults())
        }
        await env?.shareIntake.process()
    }

    func canAddToWatchlist(_ item: SavedItem) -> Bool { SavedTrailer.watchlistTarget(item) != nil }

    /// A film page goes to Movies as the share sheet sends it; a trailer is looked up on TMDB by its title and year.
    func addToWatchlist(_ item: SavedItem) async {
        guard let target = SavedTrailer.watchlistTarget(item), let env else { return }
        switch target {
        case .link:
            await send(item, to: .movies)
        case .search(let film):
            do {
                let results = try await env.movies.searchTMDB(film.title)
                let match = results.first { r in film.year.map { y in r.year == String(y) } ?? true } ?? results.first
                guard let match else {
                    errorMessage = "“\(film.title)” was not found on TMDB"
                    return
                }
                let movie = try await env.movies.preview(match.id)
                env.movies.add(movie, to: "watchlist", rating: nil, date: nil)
                toast = "Added to Watchlist: \(match.title)"
            } catch {
                errorMessage = AppEnvironment.describe(error)
            }
        }
    }
}
