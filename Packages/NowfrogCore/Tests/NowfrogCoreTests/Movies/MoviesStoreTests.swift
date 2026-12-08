import XCTest
@testable import NowfrogCore

final class MoviesStoreTests: XCTestCase {
    struct Env {
        let store: MoviesStore
        let queue: SyncQueue
        let mirrors: MirrorStore
        let search: SearchIndex
        let activityDir: URL
        let uploads: URL
        let state: URL
    }

    let today = ISO8601DateFormatter().date(from: "2026-12-08T10:00:00Z")!

    func makeEnv(state: URL? = nil) throws -> Env {
        let root = try makeTempDir(self)
        let stateDir = state ?? root.appendingPathComponent("state")
        let json = JSONFileStore(directory: stateDir)
        let queue = SyncQueue(store: json)
        let mirrors = MirrorStore(store: json)
        let search = SearchIndex()
        let activity = root.appendingPathComponent("Movies")
        let uploads = stateDir.appendingPathComponent("movies-uploads")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome")!
        let now = today
        let store = MoviesStore(mirrors: mirrors, queue: queue, activityDirectory: activity, uploadsDirectory: uploads,
                                search: search, now: { now }, calendar: cal)
        return Env(store: store, queue: queue, mirrors: mirrors, search: search, activityDir: activity, uploads: uploads,
                   state: stateDir)
    }

    func server(etagHits: Bool = false) -> MockTransport {
        MockTransport { r in
            let path = r.url.path
            if path.hasSuffix("manifest.json") {
                if r.headers["If-None-Match"] == "m1" { return HTTPResponse(status: 304) }
                return HTTPResponse(status: 200, headers: ["ETag": "m1"], body: Data(MoviesFixtures.manifest.utf8))
            }
            if path.hasSuffix("favourites.json") {
                if r.headers["If-None-Match"] == "f1" { return HTTPResponse(status: 304) }
                return HTTPResponse(status: 200, headers: ["ETag": "f1"], body: Data(MoviesFixtures.favourites.utf8))
            }
            if path.hasSuffix("watchlist.json") {
                return HTTPResponse(status: 200, headers: ["ETag": "w1"], body: Data(MoviesFixtures.watchlist.utf8))
            }
            if path.hasSuffix("seen_in_2025.json") {
                return HTTPResponse(status: 200, body: Data(MoviesFixtures.seen2025.utf8))
            }
            if path.hasSuffix(".json") { return HTTPResponse(status: 200, body: Data("[]".utf8)) }
            return MockTransport.json(200, #"{"ok":true}"#)
        }
    }

    func api(_ t: MockTransport, token: String? = "tok") -> NowMoviesAPI {
        NowMoviesAPI(baseURL: URL(string: "https://example.org/nowmovies/")!, token: token, transport: t)
    }

    func testPullFillsTheCatalogMirrorAndSearch() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        let c = await env.store.catalog
        XCTAssertEqual(c.lists.count, 6)
        XCTAssertEqual(c.count(in: "seen_in_2025"), 3)
        let hits = await env.search.search("matrix", sections: [.movies])
        XCTAssertEqual(hits.first?.items.first?.id, "movies:603")

        // A new store reads the mirror offline.
        let reopened = try makeEnv(state: env.state)
        await reopened.store.load()
        let offline = await reopened.store.catalog
        XCTAssertEqual(offline, c)
        let lastSync = await reopened.store.lastPulled
        XCTAssertNotNil(lastSync)
    }

    func testSecondPullUsesETagsAndKeepsUnchangedLists() async throws {
        let env = try makeEnv()
        let t = server()
        try await env.store.pull(api: api(t))
        let before = t.requests.count
        try await env.store.pull(api: api(t))
        let second = Array(t.requests.dropFirst(before))
        XCTAssertEqual(second.first { $0.url.path.hasSuffix("manifest.json") }?.headers["If-None-Match"], "m1")
        XCTAssertEqual(second.first { $0.url.path.hasSuffix("favourites.json") }?.headers["If-None-Match"], "f1")
        let c = await env.store.catalog
        XCTAssertEqual(c.count(in: "favourites"), 2, "304 keeps the mirrored copy")
    }

    func testChangesApplyAtOnceAreQueuedAndSurviveAPull() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        try await env.store.perform(.setRating(id: 603, rating: "6,5"))
        var c = await env.store.catalog
        XCTAssertEqual(c.record(603)?.rating, "6.5")
        let pending = await env.queue.pending(for: .nowmovies)
        XCTAssertEqual(pending.map(\.kind), ["movies.setRating"])

        // A pull before the change is sent must not undo it on screen.
        try await env.store.pull(api: api(server()))
        c = await env.store.catalog
        XCTAssertEqual(c.record(603)?.rating, "6.5")
    }

    func testMarkWatchedRecordsActivity() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        try await env.store.markWatched(id: 155, from: "watchlist", to: "seen_in_2026", rating: "8", date: "2026-12-08")
        let c = await env.store.catalog
        XCTAssertNil(c.movie(155, in: "watchlist"))
        XCTAssertEqual(c.movie(155, in: "seen_in_2026")?.addedDate, "2026-12-08")
        let events = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(events.map(\.kind), [.watched, MoviesActivity.rated])
        XCTAssertEqual(events.first?.section, .movies)
        XCTAssertEqual(events.first?.itemId, "155")
        XCTAssertEqual(events.first?.title, "The Dark Knight")
        XCTAssertEqual(events.first?.at, today, "watched today: the moment it was logged")
        XCTAssertEqual(events.last?.value, 8)
    }

    func testAddRecordsAddedOrWatchedAndFillsToday() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        let film = MoviesFixtures.movie(42, "New Film", year: 2026)
        try await env.store.add(film, to: "watchlist", rating: nil, date: nil)
        try await env.store.add(film, to: "seen_in_2025", rating: nil, date: "2025-05-05")
        let c = await env.store.catalog
        XCTAssertEqual(c.movie(42, in: "watchlist")?.addedDate, "2026-12-08", "new to the list: today, phone's day")
        XCTAssertEqual(c.movie(42, in: "seen_in_2025")?.addedDate, "2025-05-05")
        let events = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(events.map(\.kind), [MoviesActivity.added, .watched])
        XCTAssertEqual(events.last?.at, MovieDates.date("2025-05-05"), "a past watch is dated on its day")
        let pending = await env.queue.pending(for: .nowmovies)
        let sent = try pending.map(MoviesChange.init)
        XCTAssertEqual(sent.first, .add(.init(list: "watchlist", movie: film, rating: nil, addedDate: "2026-12-08")))
    }

    func testRatingIsRecordedOnlyWhenItChanges() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        try await env.store.perform(.setRating(id: 603, rating: "9"))
        try await env.store.perform(.setRating(id: 603, rating: "7"))
        try await env.store.perform(.setRating(id: 603, rating: nil))
        let events = try ActivityLog(directory: env.activityDir).read().events
        XCTAssertEqual(events.map(\.value), [7])
    }

    func testScreenshotsWaitInTheUploadsFolder() async throws {
        let env = try makeEnv()
        try await env.store.pull(api: api(server()))
        try await env.store.queueScreenshots(id: 603, images: [(name: "IMG 1.PNG", data: Data([1, 2, 3]))])
        let waiting = await env.store.pendingUploads(for: 603)
        XCTAssertEqual(waiting.count, 1)
        XCTAssertTrue(waiting[0].lastPathComponent.hasSuffix("IMG_1.png"), waiting[0].lastPathComponent)
        XCTAssertTrue(fileExists(waiting[0]))
    }

    func testAdapterPushesThenPullsThroughTheEngine() async throws {
        let env = try makeEnv()
        let t = server()
        try await env.store.pull(api: api(t))
        try await env.store.perform(.remove(list: "favourites", id: 603))
        let monitor = ConnectionMonitor(store: JSONFileStore(directory: env.state))
        let token = api(t)
        let adapter = MoviesAdapter(store: env.store, api: { token })
        let engine = SyncEngine(queue: env.queue, monitor: monitor, adapters: [adapter], now: { Date() })
        await engine.sync(.nowmovies)
        XCTAssertTrue(t.requests.contains { $0.url.query == "action=remove" })
        let left = await env.queue.pending(for: .nowmovies)
        XCTAssertTrue(left.isEmpty)
        let state = await monitor.status(.nowmovies).state
        XCTAssertEqual(state, .synced)
        // The server still has it (the mock ignores writes), so the pulled catalog shows it again.
        let c = await env.store.catalog
        XCTAssertNotNil(c.movie(603, in: "favourites"))
    }

    func testWithoutALoginChangesWait() async throws {
        let env = try makeEnv()
        let t = server()
        try await env.store.perform(.deleteList(slug: "cronenberg"))
        let monitor = ConnectionMonitor(store: JSONFileStore(directory: env.state))
        let noToken = api(t, token: nil)
        let engine = SyncEngine(queue: env.queue, monitor: monitor,
                                adapters: [MoviesAdapter(store: env.store, api: { noToken })], now: { Date() })
        await engine.sync(.nowmovies)
        XCTAssertFalse(t.requests.contains { $0.url.path.hasSuffix("api.php") })
        let left = await env.queue.pending(for: .nowmovies)
        XCTAssertEqual(left.count, 1)
        let state = await monitor.status(.nowmovies).state
        XCTAssertEqual(state, .loginExpired)
    }
}
