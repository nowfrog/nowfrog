import XCTest
@testable import NowfrogCore

final class BookFrogAdapterTests: XCTestCase {
    private typealias F = BookFixtures
    private let base = URL(string: "https://example.test/bookfrog/")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func action(_ r: HTTPRequest) -> String {
        URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value ?? ""
    }

    private func body(_ r: HTTPRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.body)) as? [String: Any])
    }

    private func makeStore(_ dir: URL) async -> (BookLibraryStore, SyncQueue) {
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let now = self.now
        let store = BookLibraryStore(mirrors: MirrorStore(store: state), queue: queue,
                                     activityDirectory: dir.appendingPathComponent("Books"),
                                     pendingCoverDirectory: dir.appendingPathComponent("covers"), now: { now })
        await store.load()
        return (store, queue)
    }

    func testLoginSendsPasswordToBridge() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"token":"tok","expiresAt":"2027-12-01T00:00:00Z"}"#) }
        let s = try await BookFrogAPI.login(baseURL: base, password: "pw", deviceName: "iPhone", transport: t)
        XCTAssertEqual(s.token, "tok")
        let r = t.requests[0]
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.path, "/bookfrog/bridge.php")
        XCTAssertEqual(action(r), "login")
        XCTAssertEqual(try body(r)["deviceName"] as? String, "iPhone")
    }

    func testWrongPasswordIsUnauthorized() async {
        let t = MockTransport { _ in MockTransport.json(403, #"{"error":"Wrong password"}"#) }
        do {
            _ = try await BookFrogAPI.login(baseURL: base, password: "bad", deviceName: "x", transport: t)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }

    func testPushSendsTokenAndChange() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true,"rev":"r"}"#) }
        let api = BookFrogAPI(baseURL: base, token: "tok", transport: t)
        _ = try await api.push(.patchBook(id: "a", fields: ["notes": .string("n"), "edition": .null]), coverData: nil)
        let r = t.requests[0]
        XCTAssertEqual(action(r), "patchBook")
        XCTAssertEqual(r.headers["X-Auth-Token"], "tok")
        XCTAssertEqual(r.headers["Authorization"], "Bearer tok")
        let b = try body(r)
        XCTAssertEqual(b["id"] as? String, "a")
        let fields = try XCTUnwrap(b["fields"] as? [String: Any])
        XCTAssertEqual(fields["notes"] as? String, "n")
        XCTAssertTrue(fields["edition"] is NSNull)
    }

    func testPushWithoutTokenIsUnauthorizedWithoutNetwork() async {
        let t = MockTransport { _ in MockTransport.json(200, "{}") }
        let api = BookFrogAPI(baseURL: base, token: nil, transport: t)
        do {
            _ = try await api.push(.deleteBook(id: "a"), coverData: nil)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
        XCTAssertEqual(t.requests.count, 0)
    }

    func testAdapterUploadsPendingCover() async throws {
        let dir = try makeTempDir(self)
        let (store, queue) = await makeStore(dir)
        await store.applyServer(books: [F.book("a", "A")], lists: [], rev: "r1")
        try await store.setCover("a", jpeg: Data([1, 2, 3]))
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true,"cover":"cover_a_9.jpg","rev":"r2"}"#) }
        let adapter = BookFrogAdapter(store: store) { [base] in BookFrogAPI(baseURL: base, token: "tok", transport: t) }
        let change = await queue.pending(for: .bookfrog)[0]
        try await adapter.push(change)
        let r = t.requests[0]
        XCTAssertEqual(action(r), "uploadCover")
        XCTAssertEqual(try body(r)["dataUrl"] as? String, "data:image/jpeg;base64,AQID")
        let cover = await store.library.books[0].cover
        XCTAssertEqual(cover, "cover_a_9.jpg")
        let pending = await store.pendingCoverURL("a")
        XCTAssertNil(pending)
    }

    func testAdapterPullsLibraryAndEvents() async throws {
        let dir = try makeTempDir(self)
        let (store, _) = await makeStore(dir)
        let t = MockTransport { r in
            let a = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value
            if a == "library" {
                return MockTransport.json(200, """
                {"rev":"r5","serverTime":1,"books":[{"id":"a","title":"A","status":"reading"}],
                 "lists":[{"id":"l","name":"L","bookIds":["a"],"created":1.5}]}
                """)
            }
            return MockTransport.json(200, """
            {"events":[{"id":"6E2A9F2C-1A55-4C5E-9E0B-2B0D4C1A0001","section":"books","kind":"started","itemId":"a",
              "title":"A","at":"2027-01-10T10:00:00Z"}],"next":1}
            """)
        }
        let adapter = BookFrogAdapter(store: store) { [base] in BookFrogAPI(baseURL: base, token: nil, transport: t) }
        try await adapter.pull()
        let lib = await store.library
        XCTAssertEqual(lib.books.map(\.title), ["A"])
        XCTAssertEqual(lib.lists.map(\.name), ["L"])
        let log = try ActivityLog(directory: dir.appendingPathComponent("Books")).read().events
        XCTAssertEqual(log.map(\.kind), [.bookStarted])
        let cursor = await store.eventsCursor
        XCTAssertEqual(cursor, 1)

        // Second pull: the server says nothing changed.
        let t2 = MockTransport { r in
            let a = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value
            return a == "library" ? MockTransport.json(200, #"{"rev":"r5","unchanged":true}"#) : MockTransport.json(200, #"{"events":[],"next":1}"#)
        }
        let again = BookFrogAdapter(store: store) { [base] in BookFrogAPI(baseURL: base, token: nil, transport: t2) }
        try await again.pull()
        let q = URLComponents(url: t2.requests[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(q.first { $0.name == "rev" }?.value, "r5")
        let titles = await store.library.books.map(\.title)
        XCTAssertEqual(titles, ["A"])
    }

    func testPullFallsBackToTheOldAPIWhenTheBridgeIsMissing() async throws {
        let dir = try makeTempDir(self)
        let (store, _) = await makeStore(dir)
        let t = MockTransport { r in
            if r.url.path.hasSuffix("bridge.php") { return HTTPResponse(status: 404, body: Data("<html>Not Found</html>".utf8)) }
            let a = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value
            return a == "getBooks" ? MockTransport.json(200, #"{"books":[{"id":"a","title":"Old API"}]}"#)
                                   : MockTransport.json(200, #"{"lists":[]}"#)
        }
        let adapter = BookFrogAdapter(store: store) { [base] in BookFrogAPI(baseURL: base, token: nil, transport: t) }
        try await adapter.pull()
        let titles = await store.library.books.map(\.title)
        XCTAssertEqual(titles, ["Old API"])
    }

    func testLookupParsesBridgeAnswer() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"source":"google","items":[{"volumeInfo":{"title":"Dune"}}]}"#) }
        let api = BookFrogAPI(baseURL: base, token: "tok", transport: t)
        let drafts = try await api.lookup(isbn: "978-0-441")
        XCTAssertEqual(drafts.map(\.title), ["Dune"])
        XCTAssertEqual(try body(t.requests[0])["isbn"] as? String, "9780441")
        XCTAssertEqual(api.coverURL("cover 1.jpg")?.absoluteString, "https://example.test/bookfrog/covers/cover%201.jpg")
        XCTAssertNil(api.coverURL(""))
    }
}
