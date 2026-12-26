import SwiftUI
import NowfrogCore

/// The TV Shows section (TVfrog, standard edition) as the screens see it: the library's document (server copy plus
/// queued changes), the cached episode lists, login state. Every change goes through `TVLibrary` (queued first, so
/// it works offline) and then asks for a sync.
@MainActor @Observable
final class TVShowsModel {
    struct RefreshProgress: Equatable {
        var done: Int
        var total: Int
    }

    private(set) var doc = TVDocument()
    private(set) var episodes: [String: [Episode]] = [:]
    /// Next Up and Calendar, worked out off the main thread after each change (see `scheduleDerived`).
    private(set) var derived = TVDerived()
    private(set) var loggedIn = false
    private(set) var hasServerCopy = false
    private(set) var loadingShows: Set<String> = []
    private(set) var refreshProgress: RefreshProgress?
    private(set) var isSyncing = false
    /// Moves the countdowns and "aired" checks along; bumped when the screens appear.
    private(set) var now = Date()
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let library: TVLibrary
    @ObservationIgnored let metadata: TVMetadataClient
    @ObservationIgnored let api: @Sendable () async -> TVfrogAPI?
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private let credentials: any CredentialStore
    /// Set by AppEnvironment: runs the SyncEngine for TVfrog.
    @ObservationIgnored var syncHandler: (@MainActor () async -> Void)?
    @ObservationIgnored private var started = false
    /// The library has been read once in this process (the widgets tell "no shows" from "not read yet").
    private(set) var loaded = false
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var derivedTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var followedTask: Task<Void, Never>?
    @ObservationIgnored private var changesDuringSync = 0
    @ObservationIgnored private var cachedKeys: Set<String> = []
    @ObservationIgnored private var refreshedFollowed: Set<String> = []

    init(library: TVLibrary, metadata: TVMetadataClient, search: SearchIndex, credentials: any CredentialStore,
         api: @escaping @Sendable () async -> TVfrogAPI?) {
        self.library = library
        self.metadata = metadata
        self.search = search
        self.credentials = credentials
        self.api = api
    }

    func start() {
        guard !started else { return }
        started = true
        let library = self.library
        Task { [weak self] in
            for await snapshot in await library.changes() {
                guard let self else { return }
                if self.doc != snapshot {
                    self.doc = snapshot
                    self.scheduleDerived()
                }
                await self.loadCachedEpisodes()
                self.loaded = true
                self.scheduleIndex()
                // Newly followed shows (here, on the web or the first download) get their episodes.
                if snapshot.followed.contains(where: { !self.refreshedFollowed.contains($0.key) }) {
                    self.refreshFollowedEpisodes()
                }
            }
        }
        Task { await refreshLoginState() }
    }

    func refreshLoginState() async {
        loggedIn = await credentials.token(for: .tvfrog) != nil
        hasServerCopy = await library.hasServerCopy()
    }

    func tick() {
        now = Date()
        scheduleDerived()
    }

    // MARK: Reading

    func show(_ id: ShowID) -> ShowSnapshot? { doc.show(id) }

    func episodes(for id: ShowID) -> [Episode] { episodes[id.key] ?? [] }

    func watched(_ id: ShowID) -> Set<EpisodeKey> { doc.watchedSet(id) }

    /// Stored, not computed: these used to be worked out from every cached episode inside each redraw of TV Shows and
    /// Today, on the main thread, again after every episode list that arrived.
    var nextUp: [TVSchedule.NextUpItem] { derived.nextUp }

    var upcoming: [TVSchedule.UpcomingItem] { derived.upcoming }

    var followedShows: [ShowSnapshot] {
        doc.followed.compactMap { doc.show($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func shows(inList list: String) -> [ShowSnapshot] {
        (doc.lists[list] ?? []).compactMap { doc.show($0) }
    }

    func progress(_ id: ShowID) -> TVSchedule.Progress? {
        guard let eps = episodes[id.key], !eps.isEmpty else { return nil }
        return TVSchedule.progress(eps, watched: doc.watchedSet(id), source: id.source, now: now, calendar: calendar)
    }

    /// Reads the episode lists already on the phone for every show in the file (Next Up, Calendar, search offline):
    /// the followed shows first (Next Up and Calendar need only those), then the rest; each group lands in one change.
    private func loadCachedEpisodes() async {
        let ids = doc.shows.values.map(\.id).filter { !cachedKeys.contains($0.key) }
        guard !ids.isEmpty else { return }
        for id in ids { cachedKeys.insert(id.key) }
        let followed = Set(doc.followed.map(\.key))
        let first = ids.filter { followed.contains($0.key) }
        let rest = ids.filter { !followed.contains($0.key) }
        for group in [first, rest] where !group.isEmpty {
            let found = await library.cachedEpisodes(for: group)
            var next = episodes
            for (key, eps) in found where next[key] == nil { next[key] = eps }
            if next.count != episodes.count {
                episodes = next
                scheduleDerived()
            }
        }
    }

    /// Fresh episode lists for the followed shows whose cache is missing or old (one at a time: the sources
    /// rate-limit). Shows with a fresh list are not touched: this runs each time TV Shows appears, and it used to
    /// reload every followed show then, each one redrawing the screens and redoing Next Up.
    func refreshFollowedEpisodes() {
        guard followedTask == nil, !doc.followed.isEmpty else { return }
        let ids = doc.followed
        for id in ids { refreshedFollowed.insert(id.key) }
        let library = self.library
        followedTask = Task { [weak self] in
            let stale = await library.staleEpisodeLists(ids)
            for id in stale {
                guard let self, !Task.isCancelled else { break }
                await self.loadEpisodes(id, force: false)
            }
            self?.followedTask = nil
        }
    }

    /// The show's episodes: the cached list when fresh enough, else from its source.
    func loadEpisodes(_ id: ShowID, force: Bool) async {
        loadingShows.insert(id.key)
        defer { loadingShows.remove(id.key) }
        let result = await library.loadEpisodes(id, force: force)
        if !result.episodes.isEmpty || episodes[id.key] == nil { setEpisodes(result.episodes, for: id) }
        if force, let error = result.error, error != .offline {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    /// One show's list; nothing happens when it is the same list (no redraw, no Next Up pass, no re-index).
    private func setEpisodes(_ eps: [Episode], for id: ShowID) {
        guard episodes[id.key] != eps else { return }
        episodes[id.key] = eps
        scheduleDerived()
        scheduleIndex()
    }

    /// A show from a search result: the copy in the file if any, else fetched from its source.
    func fetchShow(_ id: ShowID) async throws -> ShowSnapshot {
        if let s = doc.show(id) { return s }
        let (snapshot, eps) = try await metadata.fetchShow(id)
        if let eps {
            await library.storeEpisodes(eps, for: id)
            setEpisodes(eps, for: id)
        }
        return snapshot
    }

    /// New metadata (and episodes) for one show already in the file.
    func refreshShow(_ id: ShowID) async {
        loadingShows.insert(id.key)
        defer { loadingShows.remove(id.key) }
        do {
            let (snapshot, eps) = try await metadata.fetchShow(id)
            if doc.show(id) != nil { try await library.store([snapshot]) }
            if let eps {
                await library.storeEpisodes(eps, for: id)
                setEpisodes(eps, for: id)
            } else {
                await loadEpisodes(id, force: true)
            }
            requestSync()
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    // MARK: Refresh all (web: "Refresh all shows")

    func refreshAll() {
        guard refreshTask == nil else { return }
        let ids = doc.shows.values.map(\.id).sorted { $0.key < $1.key }
        refreshProgress = RefreshProgress(done: 0, total: ids.count)
        refreshTask = Task { [weak self] in
            var batch: [ShowSnapshot] = []
            var failures = 0
            for (index, id) in ids.enumerated() {
                guard let self, !Task.isCancelled else { break }
                do {
                    let (snapshot, eps) = try await self.metadata.fetchShow(id)
                    batch.append(snapshot)
                    if let eps {
                        await self.library.storeEpisodes(eps, for: id)
                        self.setEpisodes(eps, for: id)
                    } else {
                        await self.loadEpisodes(id, force: true)
                    }
                } catch {
                    failures += 1
                }
                if batch.count >= 20 {
                    await self.storeBatch(batch)
                    batch.removeAll()
                }
                self.refreshProgress = RefreshProgress(done: index + 1, total: ids.count)
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard let self else { return }
            await self.storeBatch(batch)
            self.refreshProgress = nil
            self.refreshTask = nil
            self.scheduleIndex()
            if failures > 0 { self.errorMessage = "\(failures) shows could not be refreshed; their old details were kept." }
        }
    }

    func cancelRefreshAll() {
        refreshTask?.cancel()
    }

    private func storeBatch(_ items: [ShowSnapshot]) async {
        guard !items.isEmpty else { return }
        do {
            try await library.store(items)
            requestSync()
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    // MARK: Changes

    func markWatched(_ show: ShowSnapshot, _ episode: Episode, previous: [EpisodeKey] = []) {
        run { try await $0.markWatched(show, episode: episode, previous: previous) }
    }

    func unwatch(_ show: ShowSnapshot, _ episode: Episode) {
        run { try await $0.unwatch(show, episode: episode) }
    }

    func markSeason(_ show: ShowSnapshot, _ season: TVSchedule.SeasonGroup, watched: Bool) {
        let keys = season.episodes
            .filter { TVSchedule.isAired($0, source: show.id.source, now: now, calendar: calendar) }
            .map(\.key)
        if watched {
            run { try await $0.markWatchedUndated(show, episodes: keys) }
        } else {
            let marked = season.episodes.map(\.key).filter { doc.isWatched(show.id, $0) }
            run { try await $0.unwatch(show, episodes: marked) }
        }
    }

    func setFollowed(_ show: ShowSnapshot, _ follow: Bool) {
        run { try await $0.setFollowed(show, follow) }
        if follow { Task { await loadEpisodes(show.id, force: false) } }
    }

    func setInList(_ show: ShowSnapshot, _ list: String, _ inList: Bool) {
        if inList {
            run { try await $0.add(show, toList: list) }
        } else {
            run { try await $0.remove(show, fromList: list) }
        }
    }

    func createList(_ name: String) async -> String? {
        do {
            try await library.createList(name)
            requestSync()
            return nil
        } catch {
            return AppEnvironment.describe(error)
        }
    }

    func deleteList(_ name: String) {
        run { try await $0.deleteList(name) }
    }

    /// Removes cached show details nobody uses any more (not in a list, not followed, nothing watched).
    func pruneOrphans() {
        let ids = doc.orphanShowKeys.map(ShowID.init(key:))
        guard !ids.isEmpty else { return }
        run { try await $0.prune(ids) }
    }

    private func run(_ work: @escaping @Sendable (TVLibrary) async throws -> Void) {
        let library = self.library
        Task { [weak self] in
            do {
                try await work(library)
                self?.requestSync()
            } catch {
                self?.errorMessage = AppEnvironment.describe(error)
            }
        }
    }

    // MARK: Screenshots (shows in Seen)

    func screenshots(_ id: ShowID) async -> (remote: [URL], pending: [URL], paths: [String]) {
        let cached = await library.screenshots(id)
        let pending = await library.pendingUploads(id)
        guard let api = await api() else { return ([], pending, cached) }
        return (cached.map { api.fileURL($0) }, pending, cached)
    }

    func reloadScreenshots(_ id: ShowID) async {
        guard let api = await api() else { return }
        do {
            let files = try await api.screenshots(id)
            await library.setScreenshots(files, for: id)
        } catch {
            // Offline: the cached list stays.
        }
    }

    func uploadScreenshot(_ id: ShowID, jpeg: Data) async {
        do {
            try await library.queueScreenshotUpload(id, jpeg: jpeg)
            requestSync()
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    func deleteScreenshot(_ id: ShowID, path: String) async {
        do {
            try await library.queueScreenshotDelete(id, path: path)
            requestSync()
        } catch {
            errorMessage = AppEnvironment.describe(error)
        }
    }

    // MARK: Sync

    /// Sends the queued changes shortly after the last one (taps in a row go together).
    func requestSync() {
        if isSyncing { changesDuringSync += 1 }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard let syncHandler, !isSyncing else { return }
        isSyncing = true
        changesDuringSync = 0
        await syncHandler()
        await library.refresh()
        await refreshLoginState()
        isSyncing = false
        // Changes made while the sync ran were not in its snapshot of the queue.
        if changesDuringSync > 0 { requestSync() }
    }

    // MARK: Derived data

    /// Next Up and Calendar for the current library, worked out off the main thread. Changes come in bursts (a sync,
    /// the episode lists at start-up), so a short pause lets one pass cover the burst; the screens are only told
    /// when the result differs.
    private func scheduleDerived() {
        derivedTask?.cancel()
        derivedTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            let doc = self.doc
            let episodes = self.episodes
            let now = self.now
            let calendar = self.calendar
            let result = await Task.detached(priority: .userInitiated) {
                TVDerived.compute(doc, episodes: episodes, now: now, calendar: calendar)
            }.value
            guard !Task.isCancelled else { return }
            if self.derived != result { self.derived = result }
        }
    }

    // MARK: Search

    private func scheduleIndex() {
        indexTask?.cancel()
        let doc = self.doc
        let episodes = self.episodes
        let search = self.search
        indexTask = Task.detached(priority: .utility) {
            // Several lists often arrive in a row: index once they settle.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            let items = TVSearchItems.items(doc, episodes: episodes)
            guard !Task.isCancelled else { return }
            await search.replace(section: .tvShows, items: items)
        }
    }
}
