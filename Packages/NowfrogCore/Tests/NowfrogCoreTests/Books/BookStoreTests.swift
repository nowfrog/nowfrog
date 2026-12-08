import XCTest
@testable import NowfrogCore

final class BookStoreTests: XCTestCase {
    private typealias F = BookFixtures
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Env {
        let store: BookLibraryStore
        let queue: SyncQueue
        let mirrors: MirrorStore
        let dir: URL
        var activityDir: URL { dir.appendingPathComponent("Books") }
    }

    private func makeEnv(_ dir: URL? = nil) async throws -> Env {
        let dir = try dir ?? makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let mirrors = MirrorStore(store: state)
        let now = self.now
        let store = BookLibraryStore(mirrors: mirrors, queue: queue,
                                     activityDirectory: dir.appendingPathComponent("Books"),
                                     pendingCoverDirectory: dir.appendingPathComponent("state/bookfrog-covers"),
                                     now: { now })
        await store.load()
        return Env(store: store, queue: queue, mirrors: mirrors, dir: dir)
    }

    private func kinds(_ q: SyncQueue) async -> [String] { await q.pending(for: .bookfrog).map(\.kind) }

    func testAddBookQueuesCreateAndRecordsActivity() async throws {
        let env = try await makeEnv()
        let added = try await env.store.addBook(F.book("n", "New", pages: 10))
        XCTAssertEqual(added.added, now)
        let lib = await env.store.library
        XCTAssertEqual(lib.books.map(\.id), ["n"])
        let kinds = await kinds(env.queue)
        XCTAssertEqual(kinds, ["book.create", "events.add"])
        let log = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(log.map(\.kind), [.bookAdded])
        XCTAssertEqual(log.first?.section, .books)
    }

    func testUpdateSendsOnlyChangedFields() async throws {
        let env = try await makeEnv()
        var server = F.book("a", "A")
        server["location"] = .string("Shelf")
        await env.store.applyServer(books: [server], lists: [], rev: "r1")
        var edited = await env.store.library.books[0]
        edited.notes = "Great"
        try await env.store.updateBook(edited)
        let pending = await env.queue.pending(for: .bookfrog)
        XCTAssertEqual(pending.map(\.kind), ["book.patch"])
        XCTAssertEqual(try BookChange(pending[0]), .patchBook(id: "a", fields: ["notes": .string("Great")]))
        // Nothing changed: nothing queued.
        try await env.store.updateBook(edited)
        let count = await env.queue.pendingCount(for: .bookfrog)
        XCTAssertEqual(count, 1)
    }

    func testStatusAndProgressRecordEvents() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A", pages: 200)], lists: [], rev: "r1")
        try await env.store.setStatus("a", .reading)
        try await env.store.setProgress("a", page: 50)
        try await env.store.setProgress("a", page: 200)
        let book = await env.store.library.books[0]
        XCTAssertEqual(book.status, .read)
        XCTAssertEqual(book.finishedAt, now)
        let log = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(log.map(\.kind), [.bookStarted, .read, .read, .bookFinished])
        XCTAssertEqual(log.compactMap(\.value), [50, 150])
    }

    func testServerRefreshKeepsPendingChanges() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A")], lists: [], rev: "r1")
        var edited = await env.store.library.books[0]
        edited.title = "Mine"
        try await env.store.updateBook(edited)
        _ = try await env.store.addBook(F.book("n", "Offline"))
        // The server still has the old state.
        await env.store.applyServer(books: [F.book("a", "A"), F.book("w", "From web")], lists: [], rev: "r2")
        let lib = await env.store.library
        XCTAssertEqual(lib.books.map(\.title), ["Mine", "From web", "Offline"])
        let rev = await env.store.serverRev
        XCTAssertEqual(rev, "r2")
    }

    func testReloadFromMirror() async throws {
        let dir = try makeTempDir(self)
        let first = try await makeEnv(dir)
        await first.store.applyServer(books: [F.book("a", "A")], lists: [BookList(id: "l", name: "L", bookIds: ["a"], created: 1)], rev: "r1")
        _ = try await first.store.addBook(F.book("n", "N"))
        let second = try await makeEnv(dir)
        let lib = await second.store.library
        XCTAssertEqual(lib.books.map(\.id), ["a", "n"])
        XCTAssertEqual(lib.lists.map(\.name), ["L"])
        let rev = await second.store.serverRev
        XCTAssertEqual(rev, "r1")
    }

    func testDeleteRemovesFromListsAndQueues() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A")], lists: [BookList(id: "l", name: "L", bookIds: ["a"], created: 1)], rev: "r1")
        try await env.store.deleteBook("a")
        let lib = await env.store.library
        XCTAssertEqual(lib.books, [])
        XCTAssertEqual(lib.lists[0].bookIds, [])
        let kinds = await kinds(env.queue)
        XCTAssertEqual(kinds, ["book.delete"])
    }

    func testCoverIsKeptLocallyUntilUploaded() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A")], lists: [], rev: "r1")
        try await env.store.setCover("a", jpeg: Data([0xFF, 0xD8, 0xFF, 0x01]))
        let url = await env.store.pendingCoverURL("a")
        XCTAssertNotNil(url)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(url)), Data([0xFF, 0xD8, 0xFF, 0x01]))
        let kinds = await kinds(env.queue)
        XCTAssertEqual(kinds, ["cover.upload"])
        await env.store.coverUploaded(bookId: "a", file: "a.jpg", cover: "cover_a_1.jpg")
        let after = await env.store.pendingCoverURL("a")
        XCTAssertNil(after)
        let cover = await env.store.library.books[0].cover
        XCTAssertEqual(cover, "cover_a_1.jpg")
    }

    func testListMembershipDiff() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A")],
                                    lists: [BookList(id: "l1", name: "1", bookIds: ["a"], created: 1),
                                            BookList(id: "l2", name: "2", bookIds: [], created: 2)], rev: "r1")
        try await env.store.setLists(for: "a", listIds: ["l2"])
        let pending = try await env.queue.pending(for: .bookfrog).map { try BookChange($0) }
        XCTAssertEqual(pending, [.addToList(listId: "l2", bookIds: ["a"]), .removeFromList(listId: "l1", bookIds: ["a"])])
        let lists = await env.store.library.lists
        XCTAssertEqual(lists.map(\.bookIds), [[], ["a"]])
        let created = try await env.store.createList(name: "  New  ")
        XCTAssertEqual(created.name, "New")
        do {
            _ = try await env.store.createList(name: "   ")
            XCTFail("empty name accepted")
        } catch {}
    }

    func testBackfillAndServerEventsMergeIntoLog() async throws {
        let env = try await makeEnv()
        await env.store.applyServer(books: [F.book("a", "A", added: 1_700_000_000_000)], lists: [], rev: "r1")
        var log = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(log.map(\.kind), [.bookAdded])
        await env.store.applyServer(books: [F.book("a", "A", added: 1_700_000_000_000)], lists: [], rev: "r2")
        let web = ActivityEvent(section: .books, kind: .bookFinished, itemId: "a", title: "A", at: now, value: nil)
        await env.store.mergeServerEvents([web], cursor: 7)
        await env.store.mergeServerEvents([web], cursor: 7)
        log = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(log.map(\.kind), [.bookAdded, .bookFinished])
        let cursor = await env.store.eventsCursor
        XCTAssertEqual(cursor, 7)
    }

    func testSearchItems() {
        var b = F.book("a", "Dune", authors: ["Frank Herbert"])
        b.series = "Dune Chronicles"
        b.isbn = "9780441013593"
        let items = BookSearch.items([b])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, "books:a")
        XCTAssertEqual(items[0].section, .books)
        XCTAssertEqual(items[0].title, "Dune")
        XCTAssertEqual(items[0].subtitle, "Frank Herbert")
        XCTAssertTrue(items[0].body.contains("Dune Chronicles"))
        XCTAssertTrue(items[0].body.contains("9780441013593"))
    }
}
