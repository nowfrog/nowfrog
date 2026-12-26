import SwiftUI
import UIKit
import NowfrogCore

/// The Books section (BookFrog client) as the screens see it: the store's library, the grid settings and every
/// action. Edits go to the store (shown at once, queued for the server) and then trigger a sync.
@MainActor @Observable
final class BooksModel {
    private(set) var library = BookLibrary()
    private(set) var loggedIn = false
    private(set) var lastSync: Date?
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    /// A short confirmation shown at the bottom (the web app's toast).
    var toast: String?
    /// Bumped when a cover changes on the phone, so cover views reload the pending image.
    private(set) var coverRevision = 0

    // Grid settings, kept like the web app's localStorage.
    var columns: Int = BooksModel.storedColumns() {
        didSet { UserDefaults.standard.set(columns, forKey: "books.columns") }
    }
    var showLabels: Bool = UserDefaults.standard.object(forKey: "books.labels") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showLabels, forKey: "books.labels") }
    }
    var sort: BookSort = BookSort(rawValue: UserDefaults.standard.string(forKey: "books.sort") ?? "") ?? .title {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "books.sort") }
    }
    var filter: BookFilter = .all
    var searchText = ""

    @ObservationIgnored let store: BookLibraryStore
    @ObservationIgnored let adapter: BookFrogAdapter
    @ObservationIgnored let covers: BookCoverCache
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private let credentials: any CredentialStore
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let exportsFolder: URL
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var started = false
    /// The library has been read once in this process (the widgets tell "no books" from "not read yet").
    private(set) var loaded = false
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(folders: LocalFolders, mirrors: MirrorStore, queue: SyncQueue, search: SearchIndex,
         credentials: any CredentialStore, transport: any HTTPTransport) {
        let store = BookLibraryStore(
            mirrors: mirrors, queue: queue, activityDirectory: folders.url(.books),
            pendingCoverDirectory: folders.stateDirectory.appendingPathComponent("bookfrog-covers", isDirectory: true),
            now: { Date() })
        self.store = store
        self.search = search
        self.credentials = credentials
        self.transport = transport
        self.exportsFolder = folders.url(.exports)
        self.covers = BookCoverCache()
        let creds = credentials
        let net = transport
        self.adapter = BookFrogAdapter(store: store) {
            guard let base = BooksModel.endpoint() else { return nil }
            return BookFrogAPI(baseURL: base, token: await creds.token(for: .bookfrog), transport: net)
        }
    }

    private static func storedColumns() -> Int {
        let n = UserDefaults.standard.integer(forKey: "books.columns")
        return n == 2 ? 2 : 3
    }

    /// The same address the rest of the app uses: the Settings override, else the bundled `services.json`.
    nonisolated static func endpoint() -> URL? {
        if let s = UserDefaults.standard.string(forKey: "endpoint.bookfrog"), let u = URL(string: s), u.scheme == "https" {
            return u
        }
        guard let url = Bundle.main.url(forResource: "services", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let endpoints = try? ServiceEndpoints.decode(data) else { return nil }
        return endpoints.url(.bookfrog)
    }

    func attach(engine: SyncEngine) {
        self.engine = engine
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let search = self.search
        Task { [weak self] in
            await store.load()
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.library = snapshot
                self.loaded = true
                self.lastSync = await store.lastSync()
                await search.replace(section: .books, items: BookSearch.items(snapshot.books))
            }
        }
        Task { await refreshLogin() }
    }

    func refreshLogin() async {
        loggedIn = await credentials.token(for: .bookfrog) != nil
    }

    // MARK: Derived

    var visibleBooks: [Book] {
        BookQuery.results(library.books, filter: filter, search: searchText, sort: sort)
    }

    var stats: LibraryStats { LibraryStats(books: library.books) }

    func book(_ id: String) -> Book? { library.book(id) }

    func api() async -> BookFrogAPI? {
        guard let base = Self.endpoint() else { return nil }
        return BookFrogAPI(baseURL: base, token: await credentials.token(for: .bookfrog), transport: transport)
    }

    /// Where a book's cover comes from: the image waiting to upload, the server's file, or the external link.
    func coverSource(_ b: Book) async -> BookCoverSource? {
        if let local = await store.pendingCoverURL(b.id) { return .local(local) }
        if !b.cover.isEmpty, let base = Self.endpoint() {
            let api = BookFrogAPI(baseURL: base, token: nil, transport: transport)
            if let url = api.coverURL(b.cover) { return .remote(url, key: "c-" + b.cover) }
        }
        let link = b.coverUrl.trimmingCharacters(in: .whitespaces)
        if !link.isEmpty, let url = URL(string: link.hasPrefix("http:") ? "https:" + link.dropFirst(5) : link),
           url.scheme == "https" {
            return .remote(url, key: "u-" + String(SHA256.hex(Data(link.utf8)).prefix(32)))
        }
        return nil
    }

    // MARK: Sync

    /// Sends the queue soon; edits made while a sync runs are sent by a second pass.
    func requestSync() {
        if syncTask != nil {
            syncAgain = true
            return
        }
        syncTask = Task { [weak self] in
            repeat {
                self?.syncAgain = false
                try? await Task.sleep(for: .milliseconds(400))
                await self?.engine?.sync(.bookfrog)
            } while self?.syncAgain == true
            self?.syncTask = nil
            await self?.refreshLogin()
        }
    }

    func refresh() async {
        await engine?.sync(.bookfrog)
        lastSync = await store.lastSync()
    }

    // MARK: Login

    func logIn(password: String) async throws {
        guard let base = Self.endpoint() else { throw AppError.noServer }
        let session = try await BookFrogAPI.login(baseURL: base, password: password, deviceName: UIDevice.current.name,
                                                  transport: transport)
        await credentials.setToken(session.token, for: .bookfrog)
        loggedIn = true
    }

    // MARK: Edits

    private func run(_ success: String? = nil, covers: Bool = false,
                     _ work: @escaping @Sendable (BookLibraryStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
                if covers { self?.coverRevision += 1 }
                if let success { self?.show(success) }
                self?.requestSync()
            } catch {
                self?.errorMessage = AppEnvironment.describe(error)
            }
        }
    }

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Saves the editor: a new book is created, an existing one patched; lists and cover follow.
    func save(_ book: Book, isNew: Bool, listIds: Set<String>, coverJPEG: Data?, removeServerCover: Bool = false) {
        let message = isNew ? "Book added" : "Book updated"
        run(message, covers: coverJPEG != nil || removeServerCover) { store in
            if isNew {
                try await store.addBook(book)
            } else {
                // Same task as the patch, so the cover is gone before the new link (if any) is saved.
                if removeServerCover { try await store.removeCover(book.id) }
                try await store.updateBook(book)
            }
            try await store.setLists(for: book.id, listIds: listIds)
            if let coverJPEG { try await store.setCover(book.id, jpeg: coverJPEG) }
        }
    }

    func setStatus(_ b: Book, _ status: ReadingStatus) {
        let id = b.id
        run { try await $0.setStatus(id, status) }
    }

    func setProgress(_ b: Book, page: Int) {
        let id = b.id
        run { try await $0.setProgress(id, page: page) }
    }

    func update(_ b: Book) {
        run { try await $0.updateBook(b) }
    }

    func toggleFavorite(_ b: Book) {
        var edited = b
        edited.favorite.toggle()
        update(edited)
    }

    func toggleWishlist(_ b: Book) {
        var edited = b
        edited.wishlist.toggle()
        update(edited)
    }

    func setRating(_ b: Book, _ rating: Int) {
        var edited = b
        edited.rating = rating
        update(edited)
    }

    func delete(_ b: Book) {
        let id = b.id
        run("Book deleted") { try await $0.deleteBook(id) }
    }

    func setCover(_ b: Book, jpeg: Data) {
        let id = b.id
        run(covers: true) { try await $0.setCover(id, jpeg: jpeg) }
    }

    func removeCover(_ b: Book) {
        let id = b.id
        run(covers: true) { try await $0.removeCover(id) }
    }

    func setLists(for b: Book, _ ids: Set<String>) {
        let id = b.id
        run { try await $0.setLists(for: id, listIds: ids) }
    }

    // MARK: Lists

    func createList(_ name: String, adding bookIds: [String] = []) {
        run("List created") { store in
            let list = try await store.createList(name: name)
            try await store.addBooks(bookIds, to: list.id)
        }
    }

    func renameList(_ l: BookList, _ name: String) {
        let id = l.id
        run { try await $0.renameList(id, name: name) }
    }

    func deleteList(_ l: BookList) {
        let id = l.id
        run("List deleted") { try await $0.deleteList(id) }
    }

    func moveLists(from: IndexSet, to: Int) {
        var ids = library.lists.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        let order = ids
        run { try await $0.reorderLists(order) }
    }

    func add(_ bookIds: [String], to l: BookList) {
        let id = l.id
        run(bookIds.count == 1 ? "Added to \(l.name)" : "\(bookIds.count) books added") { try await $0.addBooks(bookIds, to: id) }
    }

    func remove(_ bookIds: [String], from l: BookList) {
        let id = l.id
        run { try await $0.removeBooks(bookIds, from: id) }
    }

    func moveBooks(in l: BookList, from: IndexSet, to: Int) {
        var ids = library.books(in: l).map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        let id = l.id
        let order = ids
        run { try await $0.reorderList(id, bookIds: order) }
    }

    func clearLibrary() {
        run("Library cleared") { try await $0.clearLibrary() }
    }

    // MARK: Lookup (online)

    private func onlineAPI() async throws -> BookFrogAPI {
        guard let api = await api() else { throw AppError.noServer }
        guard api.token != nil else { throw BooksError.loginNeeded }
        return api
    }

    func lookup(isbn: String) async throws -> [BookDraft] {
        try await onlineAPI().lookup(isbn: isbn)
    }

    func lookup(title: String) async throws -> [BookDraft] {
        try await onlineAPI().lookup(title: title)
    }

    /// Open Library covers: by ISBN first, then other editions found by title and author.
    func findCovers(isbn: String, title: String, author: String) async -> [URL] {
        var urls: [URL] = []
        if let byISBN = OpenLibraryCovers.isbnURL(isbn), await Self.isImage(byISBN) { urls.append(byISBN) }
        if !title.isEmpty, let data = try? await Self.fetch(OpenLibraryCovers.searchURL(title: title, author: author)),
           let found = try? OpenLibraryCovers.parseSearch(data) {
            urls += found.filter { !urls.contains($0) }
        }
        return urls
    }

    nonisolated static func fetch(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url)
        r.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: r)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw APIError.server(status: 0) }
        return data
    }

    nonisolated static func isImage(_ url: URL) async -> Bool {
        var r = URLRequest(url: url)
        r.httpMethod = "HEAD"
        r.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: r), let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode) && (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("image")
    }

    // MARK: Export / import

    func exportCSV() throws -> URL {
        let url = try exportURL(BookExport.fileName("bookfrog", "csv", date: Date()))
        try Data(BookExport.csv(library.books).utf8).write(to: url, options: .atomic)
        return url
    }

    /// The web app's ZIP: data, lists and every cover it can get (cached or downloaded).
    func exportZIP() async throws -> URL {
        let lib = library
        var files: [String: Data] = [:]
        for b in lib.books where !b.cover.isEmpty && files[b.cover] == nil {
            if let source = await coverSource(b), let data = await covers.data(for: source) { files[b.cover] = data }
        }
        let zip = try BookExport.zipBackup(books: lib.books, lists: lib.lists, covers: files, date: Date())
        let url = try exportURL(BookExport.fileName("bookfrog-backup", "zip", date: Date()))
        try zip.write(to: url, options: .atomic)
        return url
    }

    private func exportURL(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: exportsFolder, withIntermediateDirectories: true)
        return exportsFolder.appendingPathComponent(name)
    }

    /// Restores a BookBuddy/BookFrog JSON or a BookFrog ZIP on the server (needs the network and the login).
    func importBackup(from url: URL) async throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let isZip = data.prefix(2) == Data([0x50, 0x4B])
        let backup = isZip
            ? try BookImport.parseZip(data, inflate: { compressed, _ in try (compressed as NSData).decompressed(using: .zlib) as Data },
                                      now: Date())
            : try BookImport.parse(data, now: Date())
        let api = try await onlineAPI()
        _ = try await api.importBooks(backup.books)
        var uploaded = 0
        for b in backup.books {
            guard !b.cover.isEmpty, let image = backup.covers[b.cover] else { continue }
            if (try? await api.push(.uploadCover(bookId: b.id, file: ""), coverData: image)) != nil { uploaded += 1 }
        }
        if let lists = backup.lists { try await api.importLists(lists) }
        requestSync()
        return isZip ? "Imported \(backup.books.count) books, \(uploaded) covers" : "Imported \(backup.books.count) books"
    }

    /// Downloads every cover into the cache so the grid works offline.
    func cacheAllCovers() async -> Int {
        var n = 0
        for b in library.books {
            if let source = await coverSource(b), await covers.data(for: source) != nil { n += 1 }
        }
        return n
    }

    // MARK: Stats

    func readingStats() async -> ReadingStats {
        let log = store.activity
        let events = await Task.detached { (try? log.read().events) ?? [] }.value
        return BookStats.compute(books: library.books, events: events, now: Date(), calendar: .autoupdatingCurrent)
    }

    func recentActivity(limit: Int = 30) async -> [ActivityEvent] {
        let log = store.activity
        let events = await Task.detached { (try? log.read().events) ?? [] }.value
        return Array(events.sorted { $0.at > $1.at }.prefix(limit))
    }
}

enum BooksError: LocalizedError {
    case loginNeeded

    var errorDescription: String? {
        switch self {
        case .loginNeeded: return "Log in to BookFrog first (Settings › Connections › BookFrog)."
        }
    }
}
