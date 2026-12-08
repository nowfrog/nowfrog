import Foundation

/// The Movies section's own activity kinds (design §6b); "watched" is shared.
public enum MoviesActivity {
    public static let added = ActivityKind(rawValue: "added")
    public static let rated = ActivityKind(rawValue: "rated")
}

/// The Movies section's data: the server's lists mirrored on the phone (`MirrorStore`), with the changes still in
/// the queue applied on top, so the screens work offline and show every change at once.
/// Each change is recorded in `Documents/Movies/activity.jsonl` when it is made.
public actor MoviesStore {
    public let activity: ActivityLog
    /// Screenshots waiting to be uploaded (internal state, not user files).
    public nonisolated let uploadsDirectory: URL
    private let mirrors: MirrorStore
    private let queue: SyncQueue
    private let search: SearchIndex?
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    /// The last copy read from the server.
    private var server = MovieCatalog()
    private var etags: [String: String] = [:]
    /// The server copy plus the queued changes: what the screens show.
    public private(set) var catalog = MovieCatalog()
    public private(set) var lastPulled: Date?
    private var pendingFiles: [Int: [String]] = [:]
    private var loaded = false
    private var listeners = Broadcaster<MovieCatalog>()

    private struct ETag: Codable, Sendable {
        var key: String
        var value: String
    }

    public init(mirrors: MirrorStore, queue: SyncQueue, activityDirectory: URL, uploadsDirectory: URL,
                search: SearchIndex?, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.mirrors = mirrors
        self.queue = queue
        self.activity = ActivityLog(directory: activityDirectory)
        self.uploadsDirectory = uploadsDirectory
        self.search = search
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    /// Reads the mirror (offline copy) once.
    public func load() async {
        guard !loaded else { return }
        loaded = true
        let lists = await mirrors.load([MovieList].self, service: .nowmovies, collection: "lists")
        var movies: [String: [Movie]] = [:]
        for l in lists {
            movies[l.slug] = await mirrors.load([Movie].self, service: .nowmovies, collection: Self.collection(l.slug))
        }
        server = MovieCatalog(lists: lists, movies: movies)
        let tags = await mirrors.load([ETag].self, service: .nowmovies, collection: "etags")
        etags = Dictionary(tags.map { ($0.key, $0.value) }, uniquingKeysWith: { _, b in b })
        lastPulled = await mirrors.savedAt(service: .nowmovies, collection: "lists")
        await recompute()
    }

    /// The catalog now and after every change.
    public func changes() async -> AsyncStream<MovieCatalog> {
        await load()
        return listeners.subscribe(initial: catalog)
    }

    /// Screenshots of the film still waiting to be uploaded.
    public func pendingUploads(for id: Int) -> [URL] {
        (pendingFiles[id] ?? []).map { uploadsDirectory.appendingPathComponent($0) }
    }

    /// Changes not yet on the server.
    public func pendingCount() async -> Int {
        await queue.pendingCount(for: .nowmovies)
    }

    static func collection(_ slug: String) -> String { "list-\(slug)" }

    // MARK: Sync

    /// Downloads what changed (ETags), saves the mirror, re-applies the queued changes.
    public func pull(api: NowMoviesAPI) async throws {
        await load()
        let haveLists = !server.lists.isEmpty
        let manifest = try await api.manifest(etag: haveLists ? etags["manifest"] : nil)
        let lists = manifest.value ?? server.lists
        var tags: [String: String] = [:]
        if let t = manifest.etag { tags["manifest"] = t }
        var movies: [String: [Movie]] = [:]
        var changed: [String] = []
        for l in lists {
            let mirrored = server.movies[l.slug]
            let fetched = try await api.list(l.slug, etag: mirrored == nil ? nil : etags[l.slug])
            if let value = fetched.value {
                movies[l.slug] = value
                if value != mirrored { changed.append(l.slug) }
            } else {
                movies[l.slug] = mirrored ?? []
            }
            if let t = fetched.etag { tags[l.slug] = t }
        }
        for slug in changed {
            try await mirrors.save(movies[slug] ?? [], service: .nowmovies, collection: Self.collection(slug))
        }
        try await mirrors.save(lists, service: .nowmovies, collection: "lists")
        try await mirrors.save(tags.map { ETag(key: $0.key, value: $0.value) }.sorted { $0.key < $1.key },
                               service: .nowmovies, collection: "etags")
        server = MovieCatalog(lists: lists, movies: movies)
        etags = tags
        lastPulled = now()
        await recompute()
    }

    /// Rebuilds the catalog from the server copy and the queue (after a sync sent or set aside changes).
    public func recompute() async {
        var c = server
        var files: [Int: [String]] = [:]
        for pending in await queue.pending(for: .nowmovies) {
            guard let change = try? MoviesChange(pending) else { continue }
            c.apply(change)
            if case .uploadScreenshots(let id, let names) = change { files[id, default: []] += names }
        }
        catalog = c
        pendingFiles = files
        listeners.send(c)
        await search?.replace(section: .movies, items: c.searchItems())
    }

    // MARK: Changing

    /// Applies the change on the phone, queues it for the server and records the activity.
    public func perform(_ change: MoviesChange) async throws {
        await load()
        let before = catalog
        try await queue.enqueue(try change.pendingChange(createdAt: now()))
        record(change, before: before)
        await recompute()
    }

    /// Adds (or refreshes) a film in a list. A film new to the list gets today's date unless one is given.
    public func add(_ movie: Movie, to list: String, rating: String?, date: String?) async throws {
        await load()
        let isNew = catalog.movie(movie.id, in: list) == nil
        let day = date ?? (isNew ? today() : nil)
        try await perform(.add(.init(list: list, movie: movie, rating: rating, addedDate: day)))
    }

    /// "Watched it": moves the film out of `from` into `to` in one step, dated `date` (default today).
    public func markWatched(id: Int, from: String, to: String, rating: String?, date: String?) async throws {
        try await perform(.move(.init(id: id, from: from, to: to, rating: rating, addedDate: date ?? today())))
    }

    /// Keeps the images in the uploads folder and queues them; they are sent with the next sync.
    public func queueScreenshots(id: Int, images: [(name: String, data: Data)]) async throws {
        guard !images.isEmpty else { return }
        try FileManager.default.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)
        var names: [String] = []
        do {
            for image in images {
                let name = "\(UUID().uuidString.prefix(8).lowercased())_\(Self.safeFileName(image.name))"
                try image.data.write(to: uploadsDirectory.appendingPathComponent(name), options: .atomic)
                names.append(name)
            }
            try await perform(.uploadScreenshots(id: id, files: names))
        } catch {
            for n in names { try? FileManager.default.removeItem(at: uploadsDirectory.appendingPathComponent(n)) }
            throw error
        }
    }

    /// `IMG 1.PNG` → `IMG_1.png` (the server keeps only `[A-Za-z0-9._-]`).
    static func safeFileName(_ name: String) -> String {
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent
        let clean = String(stem.map { ch -> Character in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") ? ch : "_"
        })
        let base = clean.isEmpty ? "screenshot" : clean
        return ext.isEmpty ? "\(base).jpg" : "\(base).\(ext)"
    }

    public func today() -> String { MovieDates.string(now(), calendar: calendar) }

    // MARK: Activity

    private func record(_ change: MoviesChange, before: MovieCatalog) {
        var events: [ActivityEvent] = []
        func rated(id: Int, title: String, rating: String?) {
            guard let new = MovieRating.normalized(rating), new != MovieRating.normalized(before.rating(for: id)),
                  let v = MovieRating.value(new) else { return }
            events.append(ActivityEvent(section: .movies, kind: MoviesActivity.rated, itemId: String(id), title: title,
                                        at: now(), value: Decimal(v)))
        }
        func listed(_ slug: String, id: Int, title: String, rating: String?, date: String?) {
            let watched = (before.list(slug)?.kind ?? MovieList(slug: slug).kind) == .watched
            let value = MovieRating.value(rating ?? before.rating(for: id)).map { Decimal($0) }
            events.append(ActivityEvent(section: .movies, kind: watched ? .watched : MoviesActivity.added,
                                        itemId: String(id), title: title, at: eventDate(date),
                                        value: watched ? value : nil))
            rated(id: id, title: title, rating: rating)
        }
        switch change {
        case .add(let a):
            listed(a.list, id: a.movie.id, title: a.movie.title, rating: a.rating, date: a.addedDate)
        case .move(let m):
            let title = before.record(m.id)?.title ?? "Movie \(m.id)"
            listed(m.to, id: m.id, title: title, rating: m.rating, date: m.addedDate)
        case .setRating(let id, let rating):
            rated(id: id, title: before.record(id)?.title ?? "Movie \(id)", rating: rating)
        default:
            break
        }
        try? activity.append(events)
    }

    /// Today's watch is dated now; a watch logged for another day is dated on that day.
    private func eventDate(_ ymd: String?) -> Date {
        guard let ymd, ymd != today(), let d = MovieDates.date(ymd) else { return now() }
        return d
    }
}

/// The NowMovies connection for the sync engine: sends queued changes, then refreshes the mirror.
public struct MoviesAdapter: ServiceAdapter {
    public let service: ServiceID = .nowmovies
    public let store: MoviesStore
    /// Built when needed: the address and login can change while the app runs.
    public let api: @Sendable () async -> NowMoviesAPI?

    public init(store: MoviesStore, api: @escaping @Sendable () async -> NowMoviesAPI?) {
        self.store = store
        self.api = api
    }

    public func push(_ change: PendingChange) async throws {
        guard let api = await api() else { throw APIError.offline }
        // Writes need the bridge login; until then changes wait in the queue.
        guard api.token != nil else { throw APIError.unauthorized }
        try await api.push(try MoviesChange(change), uploads: store.uploadsDirectory)
    }

    public func pull() async throws {
        guard let api = await api() else {
            throw APIError.rejected(status: 0, message: MoviesError.notConfigured.errorDescription ?? "")
        }
        try await store.pull(api: api)
    }
}
