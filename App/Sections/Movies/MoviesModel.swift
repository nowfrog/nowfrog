import SwiftUI
import NowfrogCore

/// How the Movies section reaches NowMovies: the address (Settings override, else the bundled `services.json`)
/// and the login token in the Keychain. Read each time, so a new address or login applies at once.
struct MoviesAccess: Sendable {
    let credentials: any CredentialStore
    let transport: any HTTPTransport
    let bundled: URL?

    init(credentials: any CredentialStore, transport: any HTTPTransport) {
        self.credentials = credentials
        self.transport = transport
        var url: URL?
        if let file = Bundle.main.url(forResource: "services", withExtension: "json"),
           let data = try? Data(contentsOf: file), let endpoints = try? ServiceEndpoints.decode(data) {
            url = endpoints.url(.nowmovies)
        }
        bundled = url
    }

    /// Same rule as `AppEnvironment.setEndpoint`: an https override in UserDefaults wins.
    var baseURL: URL? {
        if let s = UserDefaults.standard.string(forKey: "endpoint.\(ServiceID.nowmovies.rawValue)"),
           let u = URL(string: s), u.scheme == "https" {
            return u
        }
        return bundled
    }

    func api() async -> NowMoviesAPI? {
        guard let base = baseURL else { return nil }
        return NowMoviesAPI(baseURL: base, token: await credentials.token(for: .nowmovies), transport: transport)
    }
}

/// The Movies section as the screens see it. Every change is applied at once (offline too), queued, and sent by
/// the sync engine; reads come from the mirror and refresh from the server's list files.
@MainActor @Observable
final class MoviesModel {
    private(set) var catalog = MovieCatalog()
    private(set) var loaded = false
    private(set) var refreshing = false
    private(set) var loggedIn = false
    private(set) var pending = 0
    private(set) var lastPulled: Date?
    /// "Now in Cinemas": TMDB's films playing in Italy, from the Caches folder until the next download.
    private(set) var cinemas: CinemaListing?
    private(set) var cinemasState: CinemasState = .idle
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    @ObservationIgnored let store: MoviesStore
    @ObservationIgnored let access: MoviesAccess
    @ObservationIgnored let adapter: MoviesAdapter
    /// Set by `AppEnvironment.start`: sends the queue now.
    @ObservationIgnored var syncHandler: (@MainActor () async -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private let cinemaCache: CinemaCache?

    init(folders: LocalFolders, mirrors: MirrorStore, queue: SyncQueue, search: SearchIndex,
         credentials: any CredentialStore, transport: any HTTPTransport) {
        let store = MoviesStore(mirrors: mirrors, queue: queue, activityDirectory: folders.url(.movies),
                                uploadsDirectory: folders.stateDirectory.appendingPathComponent("movies-uploads", isDirectory: true),
                                search: search, now: { Date() }, calendar: .autoupdatingCurrent)
        let access = MoviesAccess(credentials: credentials, transport: transport)
        self.store = store
        self.access = access
        self.adapter = MoviesAdapter(store: store, api: { await access.api() })
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        cinemaCache = caches.map { CinemaCache(directory: $0.appendingPathComponent("Movies", isDirectory: true)) }
        cinemas = cinemaCache?.load()
    }

    var baseURL: URL? { access.baseURL }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.catalog = snapshot
                self.loaded = true
                self.pending = await store.pendingCount()
                self.lastPulled = await store.lastPulled
            }
        }
        Task { await refreshLogin() }
    }

    func refreshLogin() async {
        loggedIn = await access.credentials.token(for: .nowmovies) != nil
    }

    /// Sends queued changes and downloads what changed. Without a login the lists are still refreshed.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await refreshLogin()
        if let syncHandler { await syncHandler() }
        // The engine skips the pull while the login is missing or expired: the lists are public, read them anyway.
        if !loggedIn || pending > 0, let api = await access.api() {
            try? await store.pull(api: api)
        }
        await store.recompute()
    }

    // MARK: Actions

    func add(_ movie: Movie, to list: String, rating: String?, date: String?, screenshots: [(name: String, data: Data)] = []) {
        let store = self.store
        run {
            try await store.add(movie, to: list, rating: rating, date: date)
            try await store.queueScreenshots(id: movie.id, images: screenshots)
        }
    }

    func markWatched(_ movie: Movie, from: String, to: String, rating: String?, date: String?) {
        let store = self.store
        let id = movie.id
        run { try await store.markWatched(id: id, from: from, to: to, rating: rating, date: date) }
    }

    func copy(_ movie: Movie, to list: String) {
        add(movie, to: list, rating: nil, date: nil)
    }

    func remove(_ movie: Movie, from list: String) { perform(.remove(list: list, id: movie.id)) }

    func removeEverywhere(_ movie: Movie, deleteScreenshots: Bool) {
        perform(.removeEverywhere(id: movie.id, deleteScreenshots: deleteScreenshots))
    }

    func setRating(_ movie: Movie, _ rating: String?) {
        let clean = rating.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        if let clean, MovieRating.value(clean) == nil {
            errorMessage = "Enter a rating from 0 to 10, like 7 or 7.5."
            return
        }
        perform(.setRating(id: movie.id, rating: clean.flatMap(MovieRating.normalized)))
    }

    func setDate(_ movie: Movie, in list: String, _ date: Date?) {
        perform(.setAddedDate(list: list, id: movie.id, date: date.map { MovieDates.string($0, calendar: .autoupdatingCurrent) }))
    }

    func addScreenshots(_ movie: Movie, _ images: [(name: String, data: Data)]) {
        let store = self.store
        let id = movie.id
        run { try await store.queueScreenshots(id: id, images: images) }
    }

    func deleteScreenshot(_ movie: Movie, path: String) { perform(.deleteScreenshot(id: movie.id, path: path)) }

    func refreshMetadata(_ ids: [Int]) {
        guard !ids.isEmpty else { return }
        // The bridge takes 50 films per call.
        stride(from: 0, to: ids.count, by: 50).forEach { start in
            perform(.refresh(ids: Array(ids[start..<min(start + 50, ids.count)])))
        }
    }

    func createList(name: String, color: String, description: String) -> String? {
        let slug = MovieList.slug(fromName: name)
        guard !slug.isEmpty else {
            errorMessage = "Give the list a name with letters or numbers."
            return nil
        }
        if catalog.list(slug) != nil {
            errorMessage = "A list called \(MovieList.humanize(slug)) already exists."
            return nil
        }
        perform(.createList(MovieList(slug: slug, name: name.trimmingCharacters(in: .whitespaces), description: description,
                                      color: color)))
        return slug
    }

    func updateList(_ list: MovieList, name: String, color: String, description: String) {
        perform(.updateList(slug: list.slug, name: name.trimmingCharacters(in: .whitespaces), color: color,
                            description: description))
    }

    func deleteList(_ list: MovieList) {
        guard list.canDelete else {
            errorMessage = "\(list.displayName) can't be deleted."
            return
        }
        perform(.deleteList(slug: list.slug))
    }

    func reorderLists(_ slugs: [String]) { perform(.reorderLists(slugs)) }

    func pendingUploads(for id: Int) async -> [URL] { await store.pendingUploads(for: id) }

    // MARK: TMDB (online, through the bridge)

    func searchTMDB(_ query: String) async throws -> [MovieSearchResult] {
        guard let api = await access.api() else { throw MoviesError.notConfigured }
        return try await api.search(query)
    }

    func preview(_ id: Int) async throws -> Movie {
        if let known = catalog.record(id) { return known }
        guard let api = await access.api() else { throw MoviesError.notConfigured }
        return try await api.tmdbMovie(id)
    }

    func resolve(_ input: String) async throws -> Int {
        switch MovieInput.parse(input) {
        case .tmdb(let id): return id
        case .imdb(let tt):
            if let local = catalog.lists.lazy.flatMap({ self.catalog.movies(in: $0.slug) }).first(where: { $0.imdbId == tt }) {
                return local.id
            }
            guard let api = await access.api() else { throw MoviesError.notConfigured }
            return try await api.resolve(tt)
        case .text:
            throw MoviesError.notConfigured
        }
    }

    func today() -> String { MovieDates.string(Date(), calendar: .autoupdatingCurrent) }

    // MARK: Now in Cinemas

    enum CinemasState: Equatable {
        case idle, loading, needsLogin, serverOutdated, failed(String)
    }

    /// The films now in cinemas, filtered again for today (the cached list may be a few hours old).
    var cinemaFilms: [CinemaFilm] {
        guard let cinemas else { return [] }
        return NowInCinemas.filter(cinemas.films, minimumDate: cinemas.minimumDate, now: Date(), calendar: .autoupdatingCurrent)
    }

    func cinemaFilm(_ id: Int) -> CinemaFilm? { cinemas?.films.first { $0.id == id } }

    /// Downloads the list again when the cached one is 12 hours old (or `force`). Needs the NowMovies login.
    func refreshCinemas(force: Bool = false) async {
        guard cinemasState != .loading else { return }
        guard force || NowInCinemas.needsRefresh(cinemas, now: Date()) else { return }
        cinemasState = .loading
        guard let api = await access.api(), api.token != nil else {
            cinemasState = .needsLogin
            return
        }
        do {
            let listing = try await api.nowPlaying(now: Date(), calendar: .autoupdatingCurrent)
            cinemas = listing
            try? cinemaCache?.save(listing)
            cinemasState = .idle
        } catch APIError.unauthorized {
            cinemasState = .needsLogin
        } catch APIError.rejected(_, let message) where message.localizedCaseInsensitiveContains("unknown action") {
            cinemasState = .serverOutdated
        } catch {
            cinemasState = .failed(AppEnvironment.describe(error))
        }
    }

    /// Adds a film from the cinema shelf to the watchlist, dated today.
    func addToWatchlist(_ film: CinemaFilm) {
        guard let slug = catalog.watchlist?.slug else {
            errorMessage = "There is no watchlist in NowMovies yet."
            return
        }
        add(film.placeholder, to: slug, rating: nil, date: today())
    }

    // MARK: Helpers

    private func perform(_ change: MoviesChange) {
        let store = self.store
        run { try await store.perform(change) }
    }

    /// Changes run one after another, in the order they were made (a new year list before the watch logged in
    /// it); sending them is started separately so a slow network never delays the next change.
    private func run(_ work: @escaping @Sendable () async throws -> Void) {
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            do {
                try await work()
            } catch {
                self?.errorMessage = AppEnvironment.describe(error)
            }
            guard let self else { return }
            self.pending = await self.store.pendingCount()
            Task { [weak self] in
                guard let self else { return }
                guard let sync = self.syncHandler else { return }
                await sync()
                // A change made while another sync was running waits for the next one: send it now.
                if await self.store.pendingCount() > 0, self.loggedIn { await sync() }
                self.pending = await self.store.pendingCount()
            }
        }
    }
}
