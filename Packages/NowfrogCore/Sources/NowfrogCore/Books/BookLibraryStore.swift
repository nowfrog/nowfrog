import Foundation

/// The Books section's state on the phone.
///
/// The server copy (last pull) is mirrored in `MirrorStore`; what the screens see is that copy with every queued
/// change applied on top, so offline edits show at once and survive a refresh. Each edit is queued as a
/// `BookChange` for `BookFrogAdapter` and recorded in `Documents/Books/activity.jsonl`.
public actor BookLibraryStore {
    private struct Meta: Codable, Sendable {
        var rev: String?
        var eventsCursor: Int
    }

    private let mirrors: MirrorStore
    private let queue: SyncQueue
    public nonisolated let activity: ActivityLog
    public nonisolated let pendingCoverDirectory: URL
    private let now: @Sendable () -> Date

    private var server = BookLibrary()
    private var meta = Meta(rev: nil, eventsCursor: 0)
    public private(set) var library = BookLibrary()
    private var broadcaster = Broadcaster<BookLibrary>()
    /// Events already in the log (read once, then kept up to date).
    private var knownEvents: [ActivityEvent]?
    /// Set by `load` or by the first server copy, whichever comes first (a late `load` must not undo a pull).
    private var loaded = false

    public init(mirrors: MirrorStore, queue: SyncQueue, activityDirectory: URL, pendingCoverDirectory: URL,
                now: @escaping @Sendable () -> Date) {
        self.mirrors = mirrors
        self.queue = queue
        self.activity = ActivityLog(directory: activityDirectory)
        self.pendingCoverDirectory = pendingCoverDirectory
        self.now = now
    }

    public var serverRev: String? { meta.rev }
    public var eventsCursor: Int { meta.eventsCursor }

    /// Reads the mirror and replays the queue. Call once before using the store.
    public func load() async {
        guard !loaded else { return }
        loaded = true
        server.books = await mirrors.load([Book].self, service: .bookfrog, collection: "books")
        server.lists = await mirrors.load([BookList].self, service: .bookfrog, collection: "lists")
        meta = await mirrors.load([Meta].self, service: .bookfrog, collection: "meta").first ?? Meta(rev: nil, eventsCursor: 0)
        await recompute()
    }

    public func changes() -> AsyncStream<BookLibrary> {
        broadcaster.subscribe(initial: library)
    }

    public func lastSync() async -> Date? {
        await mirrors.savedAt(service: .bookfrog, collection: "books")
    }

    // MARK: Server side (called by the adapter)

    /// A fresh copy from the server; queued changes stay applied on top.
    public func applyServer(books: [Book], lists: [BookList], rev: String?) async {
        server = BookLibrary(books: books, lists: lists)
        loaded = true
        meta.rev = rev
        try? await mirrors.save(books, service: .bookfrog, collection: "books")
        try? await mirrors.save(lists, service: .bookfrog, collection: "lists")
        await saveMeta()
        await backfillActivity()
        await recompute()
    }

    /// The server said nothing changed: only the queue may have.
    public func refreshFromQueue() async {
        await recompute()
    }

    /// A cover reached the server: the book points at it and the local copy of the image goes.
    public func coverUploaded(bookId: String, file: String, cover: String) async {
        if let i = server.books.firstIndex(where: { $0.id == bookId }) {
            server.books[i].cover = cover
            try? await mirrors.save(server.books, service: .bookfrog, collection: "books")
        }
        try? FileManager.default.removeItem(at: pendingCoverDirectory.appendingPathComponent(file))
        await recompute()
    }

    public func pendingCoverData(file: String) -> Data? {
        try? Data(contentsOf: pendingCoverDirectory.appendingPathComponent(file))
    }

    /// Events recorded on the server (web edits, other devices) that the log does not have yet.
    public func mergeServerEvents(_ events: [ActivityEvent], cursor: Int) async {
        let fresh = BookActivity.newServerEvents(events, existing: logEvents())
        await record(fresh, send: false)
        meta.eventsCursor = cursor
        await saveMeta()
    }

    // MARK: Edits

    @discardableResult
    public func addBook(_ book: Book) async throws -> Book {
        var b = book
        guard !b.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BookError.invalid("Title is required.") }
        if b.added == nil { b.added = now() }
        if library.book(b.id) != nil { throw BookError.invalid("A book with this id already exists.") }
        try await enqueue([.createBook(b)])
        await record(BookActivity.events(old: nil, new: b, at: now()))
        return b
    }

    /// Sends only what differs from the current copy.
    public func updateBook(_ book: Book) async throws {
        guard let old = library.book(book.id) else { throw BookError.notFound }
        guard !book.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BookError.invalid("Title is required.") }
        let fields = book.diff(from: old)
        guard !fields.isEmpty else { return }
        try await enqueue([.patchBook(id: book.id, fields: fields)])
        await record(BookActivity.events(old: old, new: book, at: now()))
    }

    public func setStatus(_ id: String, _ status: ReadingStatus) async throws {
        guard let old = library.book(id) else { throw BookError.notFound }
        try await updateBook(BookActivity.withStatus(old, status, at: now()))
    }

    public func setProgress(_ id: String, page: Int) async throws {
        guard let old = library.book(id) else { throw BookError.notFound }
        try await updateBook(BookActivity.withProgress(old, page: page, at: now()))
    }

    public func deleteBook(_ id: String) async throws {
        guard library.book(id) != nil else { throw BookError.notFound }
        try await enqueue([.deleteBook(id: id)])
        try? FileManager.default.removeItem(at: pendingCoverURLUnchecked(id))
    }

    /// Keeps the image until it is uploaded; the screens show it meanwhile (`pendingCoverURL`).
    public func setCover(_ id: String, jpeg: Data) async throws {
        guard library.book(id) != nil else { throw BookError.notFound }
        let fm = FileManager.default
        try fm.createDirectory(at: pendingCoverDirectory, withIntermediateDirectories: true)
        let url = pendingCoverURLUnchecked(id)
        try jpeg.write(to: url, options: .atomic)
        do {
            try await enqueue([.uploadCover(bookId: id, file: url.lastPathComponent)])
        } catch {
            try? fm.removeItem(at: url)
            throw error
        }
    }

    public func removeCover(_ id: String) async throws {
        guard let b = library.book(id) else { throw BookError.notFound }
        try? FileManager.default.removeItem(at: pendingCoverURLUnchecked(id))
        var changes: [BookChange] = []
        if !b.cover.isEmpty { changes.append(.deleteCover(bookId: id)) }
        if !b.coverUrl.isEmpty { changes.append(.patchBook(id: id, fields: ["coverUrl": .string("")])) }
        try await enqueue(changes)
    }

    public func pendingCoverURL(_ id: String) -> URL? {
        let url = pendingCoverURLUnchecked(id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func pendingCoverURLUnchecked(_ id: String) -> URL {
        let safe = String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            .map(Character.init))
        return pendingCoverDirectory.appendingPathComponent("\(safe.isEmpty ? "book" : safe).jpg")
    }

    // MARK: Lists

    @discardableResult
    public func createList(name: String) async throws -> BookList {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BookError.invalid("The list needs a name.") }
        let id = UUID().uuidString.lowercased()
        try await enqueue([.createList(id: id, name: clean)])
        return library.lists.first { $0.id == id } ?? BookList(id: id, name: clean, bookIds: [], created: 0)
    }

    public func renameList(_ id: String, name: String) async throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BookError.invalid("The list needs a name.") }
        guard library.lists.contains(where: { $0.id == id }) else { throw BookError.notFound }
        try await enqueue([.renameList(id: id, name: clean)])
    }

    public func deleteList(_ id: String) async throws {
        try await enqueue([.deleteList(id: id)])
    }

    public func reorderLists(_ ids: [String]) async throws {
        try await enqueue([.reorderLists(ids: ids)])
    }

    public func addBooks(_ bookIds: [String], to listId: String) async throws {
        guard !bookIds.isEmpty else { return }
        try await enqueue([.addToList(listId: listId, bookIds: bookIds)])
    }

    public func removeBooks(_ bookIds: [String], from listId: String) async throws {
        guard !bookIds.isEmpty else { return }
        try await enqueue([.removeFromList(listId: listId, bookIds: bookIds)])
    }

    public func reorderList(_ listId: String, bookIds: [String]) async throws {
        try await enqueue([.reorderList(listId: listId, bookIds: bookIds)])
    }

    /// The book's "Lists" sheet: adds and removes so that the book is in exactly `listIds`.
    public func setLists(for bookId: String, listIds: Set<String>) async throws {
        var changes: [BookChange] = []
        for l in library.lists where listIds.contains(l.id) && !l.bookIds.contains(bookId) {
            changes.append(.addToList(listId: l.id, bookIds: [bookId]))
        }
        for l in library.lists where !listIds.contains(l.id) && l.bookIds.contains(bookId) {
            changes.append(.removeFromList(listId: l.id, bookIds: [bookId]))
        }
        try await enqueue(changes)
    }

    public func clearLibrary() async throws {
        try await enqueue([.clearLibrary])
    }

    // MARK: Internals

    private func enqueue(_ changes: [BookChange]) async throws {
        let at = now()
        for c in changes { try await queue.enqueue(c.pendingChange(at: at)) }
        await recompute()
    }

    private func recompute() async {
        var lib = server
        for pending in await queue.pending(for: .bookfrog) {
            guard let change = try? BookChange(pending) else { continue }
            change.apply(to: &lib, now: pending.createdAt)
        }
        if lib != library {
            library = lib
        }
        broadcaster.send(library)
    }

    private func saveMeta() async {
        try? await mirrors.save([meta], service: .bookfrog, collection: "meta")
    }

    private func logEvents() -> [ActivityEvent] {
        if let knownEvents { return knownEvents }
        let read = (try? activity.read().events) ?? []
        knownEvents = read
        return read
    }

    /// Appends to the log and, unless the events came from the server, queues them for it.
    private func record(_ events: [ActivityEvent], send: Bool = true) async {
        guard !events.isEmpty else { return }
        let before = logEvents()
        do {
            try activity.append(events)
            knownEvents = before + events
        } catch {
            return
        }
        if send, let pending = try? BookChange.addEvents(events).pendingChange(at: now()) {
            try? await queue.enqueue(pending)
        }
    }

    private func backfillActivity() async {
        let events = BookActivity.backfill(books: server.books, existing: logEvents())
        await record(events, send: false)
    }
}
