import Foundation

public enum TVLibraryError: Error, Equatable, LocalizedError {
    /// The server sent a file with nothing in it while this phone has data: never taken as the truth.
    case emptyServerCopy
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .emptyServerCopy: return "The server sent an empty TVfrog file; the copy on this iPhone was kept."
        case .invalid(let why): return why
        }
    }
}

extension ActivityKind {
    public static let unwatched = ActivityKind(rawValue: "unwatched")
    public static let followed = ActivityKind(rawValue: "followed")
    public static let unfollowed = ActivityKind(rawValue: "unfollowed")
    public static let listed = ActivityKind(rawValue: "listed")
    public static let unlisted = ActivityKind(rawValue: "unlisted")
}

/// An episode list and how old it is; `error` when a refresh failed (the old list is still returned).
public struct TVEpisodeLoad: Equatable, Sendable {
    public var episodes: [Episode]
    public var fetchedAt: Date?
    public var error: APIError?
}

/// The TV Shows section's data on the phone: the last copy of the server file (MirrorStore), the user's changes
/// waiting to be sent (SyncQueue) applied on top, cached episode lists and screenshots, and the activity log.
/// The screens read `current()`; every change is queued first, so it survives being offline or a restart.
public actor TVLibrary {
    public static let opsKind = "tvfrog.ops"
    public static let uploadKind = "tvfrog.shot.upload"
    public static let deleteShotKind = "tvfrog.shot.delete"

    struct MirrorState: Codable, Sendable {
        var document: TVDocument
        var etag: String?
    }

    struct ShotUpload: Codable, Sendable {
        let show: ShowID
        let file: String
    }

    struct ShotDelete: Codable, Sendable {
        let show: ShowID
        let path: String
    }

    private let mirrors: MirrorStore
    private let queue: SyncQueue
    nonisolated public let activity: ActivityLog
    private let metadata: TVMetadataClient?
    /// Screenshots waiting to be uploaded (JPEG files), in Application Support.
    nonisolated public let uploads: URL
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var server = TVDocument()
    private var etag: String?
    private var merged = TVDocument()
    private var loaded = false
    private var serverCopy = false
    private var listeners = Broadcaster<TVDocument>()
    private var episodeCache: [String: (episodes: [Episode], at: Date)] = [:]
    private var shotCache: [String: [String]] = [:]

    public init(mirrors: MirrorStore, queue: SyncQueue, activity: ActivityLog, metadata: TVMetadataClient?, uploads: URL,
                now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.mirrors = mirrors
        self.queue = queue
        self.activity = activity
        self.metadata = metadata
        self.uploads = uploads
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    public func load() async {
        if let saved = await mirrors.loadDated([MirrorState].self, service: .tvfrog, collection: "library") {
            serverCopy = true
            if let state = saved.items.first {
                server = state.document
                etag = state.etag
            }
        }
        loaded = true
        await recompute(force: true)
    }

    private func ensureLoaded() async {
        if !loaded { await load() }
    }

    /// The file as the user sees it: the last server copy plus every change still waiting to be sent.
    public func current() async -> TVDocument {
        await ensureLoaded()
        return merged
    }

    /// The document now and after every change.
    public func changes() async -> AsyncStream<TVDocument> {
        await ensureLoaded()
        return listeners.subscribe(initial: merged)
    }

    /// Recomputes after a sync (changes the server refused for good drop out here).
    public func refresh() async {
        await ensureLoaded()
        await recompute()
    }

    public func serverState() async -> (document: TVDocument, etag: String?) {
        await ensureLoaded()
        return (server, etag)
    }

    /// True once a copy of the server file has been stored on this phone. Known from `load()` and the saves: asking
    /// the mirror would decode the whole library again (it ran after every sync).
    public func hasServerCopy() async -> Bool {
        await ensureLoaded()
        return serverCopy
    }

    public func today() -> String { TVDates.day(now(), calendar) }

    /// Sends the document to the screens only when it changed: every send redraws TV Shows and the Today card, and
    /// a sync with nothing new (the usual 304) used to send the same library two or three times.
    private func recompute(force: Bool = false) async {
        var doc = server
        let today = self.today()
        let decoder = JSONFileStore.makeDecoder()
        for change in await queue.pending(for: .tvfrog) where change.kind == Self.opsKind {
            if let batch = try? decoder.decode(TVOpBatch.self, from: change.payload) { doc.apply(batch, today: today) }
        }
        guard force || doc != merged else { return }
        merged = doc
        listeners.send(doc)
    }

    // MARK: Changing

    /// Queues the operations (one batch, sent together) and logs the activity.
    public func perform(_ ops: [TVOp], events: [ActivityEvent] = []) async throws {
        await ensureLoaded()
        guard !ops.isEmpty else { return }
        let batch = TVOpBatch(createdAt: now(), ops: ops)
        let payload = try JSONEncoder().encodeCompact(batch)
        try await queue.enqueue(PendingChange(service: .tvfrog, kind: Self.opsKind, payload: payload, createdAt: now()))
        try? activity.append(events)
        await recompute()
    }

    /// Stores the show's metadata first when the file does not have it yet (lists, Next Up and stats need it).
    private func ensureStored(_ show: ShowSnapshot) -> [TVOp] {
        guard merged.shows[show.id.key] == nil else { return [] }
        var s = show
        if s.addedDate == nil { s.addedDate = today() }
        return [.upsertShow(s)]
    }

    private func event(_ kind: ActivityKind, _ itemId: String, _ title: String, value: Decimal? = nil) -> ActivityEvent {
        ActivityEvent(section: .tvShows, kind: kind, itemId: itemId, title: title, at: now(), value: value)
    }

    /// Marks an episode watched now (its real date) and, when asked, the unwatched ones before it without a date
    /// (they were not watched now). Only the episode watched now goes in the activity log.
    public func markWatched(_ show: ShowSnapshot, episode: Episode, previous: [EpisodeKey] = []) async throws {
        await ensureLoaded()
        var ops = ensureStored(show)
        let earlier = previous.filter { $0 != episode.key && !merged.isWatched(show.id, $0) }
        if !earlier.isEmpty { ops.append(.watch(show: show.id, episodes: earlier, at: nil)) }
        ops.append(.watch(show: show.id, episodes: [episode.key], at: TVDates.timestamp(now())))
        let minutes = episode.runtime ?? show.runtimeMinutes
        let title = "\(show.name) · \(episode.key.code)" + (episode.name.isEmpty ? "" : " · \(episode.name)")
        try await perform(ops, events: [event(.watched, "\(show.id.key):\(episode.key.key)", title, value: minutes.map { Decimal($0) })])
    }

    public func unwatch(_ show: ShowSnapshot, episode: Episode) async throws {
        let title = "\(show.name) · \(episode.key.code)" + (episode.name.isEmpty ? "" : " · \(episode.name)")
        try await perform([.unwatch(show: show.id, episodes: [episode.key])],
                          events: [event(.unwatched, "\(show.id.key):\(episode.key.key)", title)])
    }

    /// Unticks a whole season (or any set of episodes) in one change.
    public func unwatch(_ show: ShowSnapshot, episodes: [EpisodeKey]) async throws {
        guard !episodes.isEmpty else { return }
        try await perform([.unwatch(show: show.id, episodes: episodes)],
                          events: [event(.unwatched, show.id.key, "\(show.name) · \(episodes.count) episodes")])
    }

    /// Marks several episodes watched without a date (e.g. a whole season caught up on).
    public func markWatchedUndated(_ show: ShowSnapshot, episodes: [EpisodeKey]) async throws {
        await ensureLoaded()
        let missing = episodes.filter { !merged.isWatched(show.id, $0) }
        guard !missing.isEmpty else { return }
        try await perform(ensureStored(show) + [.watch(show: show.id, episodes: missing, at: nil)])
    }

    public func setFollowed(_ show: ShowSnapshot, _ follow: Bool) async throws {
        await ensureLoaded()
        if follow {
            try await perform(ensureStored(show) + [.follow(show.id)], events: [event(.followed, show.id.key, show.name)])
        } else {
            try await perform([.unfollow(show.id)], events: [event(.unfollowed, show.id.key, show.name)])
        }
    }

    public func add(_ show: ShowSnapshot, toList list: String) async throws {
        await ensureLoaded()
        try await perform(ensureStored(show) + [.listAdd(list: list, show: show.id)],
                          events: [event(.listed, show.id.key, "\(show.name) → \(list)")])
    }

    public func remove(_ show: ShowSnapshot, fromList list: String) async throws {
        try await perform([.listRemove(list: list, show: show.id)], events: [event(.unlisted, show.id.key, "\(show.name) ← \(list)")])
    }

    /// Names are the lists' identity: a name that differs only by case from an existing list is refused.
    public func createList(_ name: String) async throws {
        await ensureLoaded()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TVLibraryError.invalid("Enter a name.") }
        guard !merged.lists.keys.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw TVLibraryError.invalid("A list with that name already exists.")
        }
        try await perform([.listCreate(clean)], events: [event(.created, "list:\(clean)", clean)])
    }

    public func deleteList(_ name: String) async throws {
        await ensureLoaded()
        guard !TVDocument.protectedLists.contains(name) else { throw TVLibraryError.invalid("\(name) can't be deleted.") }
        guard merged.lists[name] != nil else { return }
        try await perform([.listDelete(name)], events: [event(.deleted, "list:\(name)", name)])
    }

    /// Fresh metadata for shows already in the file (Refresh all, or a stale snapshot).
    public func store(_ snapshots: [ShowSnapshot]) async throws {
        try await perform(snapshots.map { .upsertShow($0) })
    }

    /// Removes `showData` entries nobody uses any more.
    public func prune(_ ids: [ShowID]) async throws {
        try await perform(ids.map { .pruneShow($0) })
    }

    // MARK: Sync (the adapter)

    /// A fresh server copy. Changes still waiting are applied on top again, so nothing flickers back.
    public func replaceServer(_ doc: TVDocument, etag: String?) async throws {
        await ensureLoaded()
        if doc.isEmpty && !server.isEmpty { throw TVLibraryError.emptyServerCopy }
        // The same file again (a server that does not answer 304): nothing to write or redraw.
        if serverCopy && doc == server && etag == self.etag {
            await recompute()
            return
        }
        server = doc
        self.etag = etag
        if (try? await mirrors.save([MirrorState(document: doc, etag: etag)], service: .tvfrog, collection: "library")) != nil {
            serverCopy = true
        }
        await recompute()
    }

    /// The server applied `batch`: our copy does the same. `etag` is the server's new version only when our copy was
    /// exactly the server's before the batch; otherwise nil, so the next pull downloads the whole file.
    func acknowledge(_ batch: TVOpBatch, etag: String?) async {
        await ensureLoaded()
        server.apply(batch, today: today())
        self.etag = etag
        if (try? await mirrors.save([MirrorState(document: server, etag: etag)], service: .tvfrog, collection: "library")) != nil {
            serverCopy = true
        }
        await recompute()
    }

    // MARK: Episodes

    /// How long a cached episode list is trusted: running shows change, ended ones rarely do.
    func maxAge(_ id: ShowID) -> TimeInterval {
        let status = merged.show(id)?.status ?? ""
        return ["Ended", "Cancelled"].contains(status) ? 14 * 86400 : 12 * 3600
    }

    private func cachedEntry(_ id: ShowID) async -> (episodes: [Episode], at: Date)? {
        if let hit = episodeCache[id.key] { return hit }
        // One read for the list and its date (it used to decode each file twice).
        guard let saved = await mirrors.loadDated([Episode].self, service: .tvfrog, collection: "episodes-\(id.key)") else { return nil }
        if let hit = episodeCache[id.key] { return hit }
        episodeCache[id.key] = (saved.items, saved.savedAt)
        return (saved.items, saved.savedAt)
    }

    /// The shows among `ids` whose episode list is missing or older than `maxAge` (the ones worth a request).
    public func staleEpisodeLists(_ ids: [ShowID]) async -> [ShowID] {
        await ensureLoaded()
        var out: [ShowID] = []
        for id in ids {
            if let c = await cachedEntry(id), now().timeIntervalSince(c.at) < maxAge(id) { continue }
            out.append(id)
        }
        return out
    }

    /// The cached list, or a fresh one when it is missing, old or `force`d. Offline: the cached list and the error.
    public func loadEpisodes(_ id: ShowID, force: Bool) async -> TVEpisodeLoad {
        await ensureLoaded()
        let cached = await cachedEntry(id)
        if !force, let c = cached, now().timeIntervalSince(c.at) < maxAge(id) {
            return TVEpisodeLoad(episodes: c.episodes, fetchedAt: c.at, error: nil)
        }
        guard let metadata else { return TVEpisodeLoad(episodes: cached?.episodes ?? [], fetchedAt: cached?.at, error: .offline) }
        do {
            let eps = try await metadata.fetchEpisodes(id, snapshot: merged.show(id))
            await storeEpisodes(eps, for: id)
            return TVEpisodeLoad(episodes: eps, fetchedAt: now(), error: nil)
        } catch {
            return TVEpisodeLoad(episodes: cached?.episodes ?? [], fetchedAt: cached?.at,
                                 error: (error as? APIError) ?? .decoding(String(describing: error)))
        }
    }

    public func storeEpisodes(_ episodes: [Episode], for id: ShowID) async {
        episodeCache[id.key] = (episodes, now())
        try? await mirrors.save(episodes, service: .tvfrog, collection: "episodes-\(id.key)")
    }

    /// Every cached list for these shows (read from disk the first time), for Next Up, Calendar and search offline.
    public func cachedEpisodes(for ids: [ShowID]) async -> [String: [Episode]] {
        var out: [String: [Episode]] = [:]
        for id in ids { if let c = await cachedEntry(id) { out[id.key] = c.episodes } }
        return out
    }

    /// The lists already in memory.
    public func cachedEpisodes() -> [String: [Episode]] { episodeCache.mapValues(\.episodes) }

    // MARK: Screenshots

    public func screenshots(_ id: ShowID) async -> [String] {
        if let hit = shotCache[id.key] { return hit }
        let list = await mirrors.load([String].self, service: .tvfrog, collection: "shots-\(id.key)")
        shotCache[id.key] = list
        return list
    }

    public func setScreenshots(_ files: [String], for id: ShowID) async {
        shotCache[id.key] = files
        try? await mirrors.save(files, service: .tvfrog, collection: "shots-\(id.key)")
    }

    /// Keeps the JPEG on the phone and queues its upload (one request per image, as the web app does).
    public func queueScreenshotUpload(_ id: ShowID, jpeg: Data) async throws {
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).jpg"
        let url = uploads.appendingPathComponent(name)
        try jpeg.write(to: url, options: .atomic)
        do {
            let payload = try JSONEncoder().encodeCompact(ShotUpload(show: id, file: name))
            try await queue.enqueue(PendingChange(service: .tvfrog, kind: Self.uploadKind, payload: payload, createdAt: now()))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    public func queueScreenshotDelete(_ id: ShowID, path: String) async throws {
        let payload = try JSONEncoder().encodeCompact(ShotDelete(show: id, path: path))
        try await queue.enqueue(PendingChange(service: .tvfrog, kind: Self.deleteShotKind, payload: payload, createdAt: now()))
        await setScreenshots(await screenshots(id).filter { $0 != path }, for: id)
    }

    /// Local files of the uploads still waiting for this show.
    public func pendingUploads(_ id: ShowID) async -> [URL] {
        let decoder = JSONDecoder()
        return await queue.pending(for: .tvfrog).filter { $0.kind == Self.uploadKind }.compactMap { change in
            guard let u = try? decoder.decode(ShotUpload.self, from: change.payload), u.show == id else { return nil }
            return uploads.appendingPathComponent(u.file)
        }
    }

    func uploaded(_ id: ShowID, path: String, file: String) async {
        try? FileManager.default.removeItem(at: uploads.appendingPathComponent(file))
        var list = await screenshots(id)
        if !list.contains(path) { list.append(path) }
        await setScreenshots(list, for: id)
    }
}

/// Sends the TV Shows section's queued changes to TVfrog and refreshes the mirror (SyncEngine).
public struct TVfrogAdapter: ServiceAdapter {
    public let service: ServiceID = .tvfrog
    let library: TVLibrary
    /// nil when not logged in.
    let api: @Sendable () async -> TVfrogAPI?

    public init(library: TVLibrary, api: @escaping @Sendable () async -> TVfrogAPI?) {
        self.library = library
        self.api = api
    }

    public func push(_ change: PendingChange) async throws {
        guard let api = await api() else { throw APIError.unauthorized }
        let decoder = JSONFileStore.makeDecoder()
        switch change.kind {
        case TVLibrary.opsKind:
            let batch = try decoder.decode(TVOpBatch.self, from: change.payload)
            do {
                let result = try await api.send(batch)
                let ours = await library.serverState().etag
                let inStep = !result.duplicate && result.before != nil && result.before == ours
                await library.acknowledge(batch, etag: inStep ? result.etag : nil)
            } catch APIError.rejected(let status, _) where status == 404 {
                try await pushWholeFile(batch, api)
            }
        case TVLibrary.uploadKind:
            let item = try decoder.decode(TVLibrary.ShotUpload.self, from: change.payload)
            let url = library.uploads.appendingPathComponent(item.file)
            // The file is gone only after a successful upload: nothing left to send.
            guard let data = try? Data(contentsOf: url) else { return }
            let path = try await api.uploadScreenshot(item.show, jpeg: data)
            await library.uploaded(item.show, path: path, file: item.file)
        case TVLibrary.deleteShotKind:
            let item = try decoder.decode(TVLibrary.ShotDelete.self, from: change.payload)
            try await api.deleteScreenshot(item.show, path: item.path)
        default:
            throw TVLibraryError.invalid("Unknown change \(change.kind)")
        }
    }

    /// Before `ops.php` is deployed: download the file, apply the batch, send it straight back with If-Match.
    /// Never sends anything built on a failed download (the web app's data-loss bug).
    private func pushWholeFile(_ batch: TVOpBatch, _ api: TVfrogAPI) async throws {
        guard let fetched = try await api.fetchDocument(etag: nil) else { throw APIError.server(status: 304) }
        let local = await library.serverState().document
        if fetched.document.isEmpty && !local.isEmpty {
            throw APIError.decoding(TVLibraryError.emptyServerCopy.errorDescription ?? "empty file")
        }
        var doc = fetched.document
        doc.apply(batch, today: await library.today())
        do {
            try await api.postWholeDocument(doc, ifMatch: fetched.etag)
        } catch APIError.rejected(let status, _) where status == 412 {
            // Someone saved in between: try again on the next sync.
            throw APIError.server(status: 412)
        }
        try await library.replaceServer(doc, etag: nil)
    }

    public func pull() async throws {
        guard let api = await api() else { throw APIError.unauthorized }
        let etag = await library.serverState().etag
        guard let fetched = try await api.fetchDocument(etag: etag) else {
            await library.refresh()
            return
        }
        do {
            try await library.replaceServer(fetched.document, etag: fetched.etag)
        } catch let error as TVLibraryError {
            throw APIError.decoding(error.errorDescription ?? "\(error)")
        }
    }
}
