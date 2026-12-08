import XCTest
@testable import NowfrogCore

/// The offline mirror + queued changes + activity log of the TV Shows section, and its sync adapter.
final class TVLibraryTests: XCTestCase {
    struct Env {
        let dir: URL
        let queue: SyncQueue
        let mirrors: MirrorStore
        let library: TVLibrary
        let activity: ActivityLog
    }

    let now = ISO8601DateFormatter().date(from: "2026-12-10T21:00:00Z")!

    func utc() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func make(_ dir: URL? = nil, metadata: TVMetadataClient? = nil) throws -> Env {
        let dir = try dir ?? makeTempDir(self)
        let store = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: store)
        let mirrors = MirrorStore(store: store)
        let activity = ActivityLog(directory: dir.appendingPathComponent("TV Shows"))
        let now = self.now
        let library = TVLibrary(mirrors: mirrors, queue: queue, activity: activity, metadata: metadata,
                                uploads: dir.appendingPathComponent("uploads"), now: { now }, calendar: utc())
        return Env(dir: dir, queue: queue, mirrors: mirrors, library: library, activity: activity)
    }

    func seeded() async throws -> Env {
        let env = try make()
        try await env.library.replaceServer(try TVDocument.decode(Data(TVDocumentTests.sample.utf8)), etag: "\"v1\"")
        return env
    }

    func show(_ d: TVDocument, _ key: String) -> ShowSnapshot { d.shows[key]! }

    func testChangesShowAtOnceAreQueuedAndSurviveARestart() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        try await env.library.setFollowed(s, true)
        var doc = await env.library.current()
        XCTAssertTrue(doc.isFollowed(.number(4)))
        let pending = await env.queue.pending(for: .tvfrog)
        XCTAssertEqual(pending.map(\.kind), [TVLibrary.opsKind])

        let reopened = try make(env.dir)
        await reopened.library.load()
        doc = await reopened.library.current()
        XCTAssertTrue(doc.isFollowed(.number(4)))
        XCTAssertEqual(doc.followed.count, 3)
        let events = try env.activity.read().events
        XCTAssertEqual(events.map(\.kind.rawValue), ["followed"])
        XCTAssertEqual(events.first?.section, .tvShows)
    }

    func testMarkWatchedDatesOnlyTheEpisodeWatchedNow() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        let ep = Episode(season: 2, number: 3, name: "Finale", runtime: 50)
        try await env.library.markWatched(s, episode: ep, previous: [EpisodeKey(season: 2, number: 1), EpisodeKey(season: 2, number: 2)])
        let doc = await env.library.current()
        XCTAssertEqual(doc.watched["4"]?["2-3"], .stamp("2026-12-10T21:00:00Z"))
        XCTAssertEqual(doc.watched["4"]?["2-1"], .flag)
        XCTAssertEqual(doc.watched["4"]?["2-2"], .flag)
        XCTAssertEqual(doc.watched["4"]?["2-3"]?.date, now)
        let events = try env.activity.read().events
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].kind, .watched)
        XCTAssertEqual(events[0].itemId, "4:2-3")
        XCTAssertEqual(events[0].title, "Example Show · S02E03 · Finale")
        XCTAssertEqual(events[0].value, 50)
        XCTAssertEqual(events[0].at, now)

        try await env.library.unwatch(s, episode: ep)
        let after = await env.library.current()
        XCTAssertNil(after.watched["4"]?["2-3"])
        XCTAssertEqual(try env.activity.read().events.last?.kind.rawValue, "unwatched")
    }

    func testAShowNotYetInTheFileIsStoredFirst() async throws {
        let env = try await seeded()
        var fresh = ShowSnapshot(id: .number(77), name: "Fresh")
        fresh.addedDate = nil
        try await env.library.add(fresh, toList: "Watchlist")
        let doc = await env.library.current()
        XCTAssertEqual(doc.lists["Watchlist"]?.last, .number(77))
        XCTAssertEqual(doc.shows["77"]?.addedDate, "2026-12-10")
    }

    func testPullKeepsPendingChangesOnTop() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        try await env.library.add(s, toList: "Watchlist")
        var server = try TVDocument.decode(Data(TVDocumentTests.sample.utf8))
        server.followed = []
        try await env.library.replaceServer(server, etag: "\"v2\"")
        let doc = await env.library.current()
        XCTAssertEqual(doc.followed, [])
        XCTAssertTrue(doc.lists["Watchlist"]?.contains(.number(4)) == true)
        let state = await env.library.serverState()
        XCTAssertEqual(state.etag, "\"v2\"")
    }

    func testAnEmptyServerFileNeverReplacesTheLocalCopy() async throws {
        let env = try await seeded()
        do {
            try await env.library.replaceServer(TVDocument(), etag: nil)
            XCTFail("should refuse")
        } catch {
            XCTAssertEqual(error as? TVLibraryError, .emptyServerCopy)
        }
        let doc = await env.library.current()
        XCTAssertFalse(doc.isEmpty)
        // A brand-new install may take an empty file.
        let fresh = try make()
        try await fresh.library.replaceServer(TVDocument(), etag: nil)
    }

    func testListRules() async throws {
        let env = try await seeded()
        do { try await env.library.createList("  seen "); XCTFail() } catch { XCTAssertEqual(error as? TVLibraryError, .invalid("A list with that name already exists.")) }
        do { try await env.library.createList("   "); XCTFail() } catch { XCTAssertEqual(error as? TVLibraryError, .invalid("Enter a name.")) }
        do { try await env.library.deleteList("Seen"); XCTFail() } catch { XCTAssertEqual(error as? TVLibraryError, .invalid("Seen can't be deleted.")) }
        try await env.library.createList(" To Finish ")
        var doc = await env.library.current()
        XCTAssertEqual(doc.displayListNames, ["Favourites", "Watchlist", "Seen", "To Finish", "My Picks"])
        try await env.library.deleteList("My Picks")
        doc = await env.library.current()
        XCTAssertNil(doc.lists["My Picks"])
    }

    // MARK: Adapter

    func adapter(_ env: Env, _ t: MockTransport, token: String? = "tok") -> TVfrogAdapter {
        let api = TVfrogAPI(baseURL: URL(string: "https://example.test/tvfrog/")!, token: token ?? "", transport: t)
        let hasToken = token != nil
        return TVfrogAdapter(library: env.library, api: { hasToken ? api : nil })
    }

    func testAdapterSendsOpsAndAcknowledges() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        try await env.library.setFollowed(s, true)
        let t = MockTransport { req in
            // "before" matches our copy's version, so our copy plus the batch is exactly the server's v3.
            if req.url.path.hasSuffix("ops.php") { return MockTransport.json(200, #"{"success":true,"before":"\"v1\"","etag":"\"v3\""}"#) }
            return HTTPResponse(status: 304)
        }
        let engine = SyncEngine(queue: env.queue, monitor: ConnectionMonitor(store: JSONFileStore(directory: env.dir)),
                                adapters: [adapter(env, t)], now: { Date() })
        await engine.sync(.tvfrog)
        let left = await env.queue.pending(for: .tvfrog)
        XCTAssertTrue(left.isEmpty)
        let state = await env.library.serverState()
        XCTAssertTrue(state.document.isFollowed(.number(4)))
        // The pull asked "changed since v3?" and kept the copy on 304.
        XCTAssertEqual(t.requests.last?.headers["If-None-Match"], "\"v3\"")
        let doc = await env.library.current()
        XCTAssertTrue(doc.isFollowed(.number(4)))
    }

    func testAnotherWritersChangeIsNotMaskedByTheOpsETag() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        try await env.library.setFollowed(s, true)
        // The web app saved in between: the server was at v7, not our v1.
        let t = MockTransport { req in
            if req.url.path.hasSuffix("ops.php") { return MockTransport.json(200, #"{"success":true,"before":"\"v7\"","etag":"\"v8\""}"#) }
            return HTTPResponse(status: 200, headers: ["ETag": "\"v8\""], body: Data(TVDocumentTests.sample.utf8))
        }
        let a = adapter(env, t)
        for change in await env.queue.pending(for: .tvfrog) { try await a.push(change) }
        try await a.pull()
        let get = try XCTUnwrap(t.requests.last)
        XCTAssertNil(get.headers["If-None-Match"], "must download the whole file")
    }

    func testAdapterFallsBackToTheWholeFileWhenOpsIsNotDeployed() async throws {
        let env = try await seeded()
        let s = show(await env.library.current(), "4")
        try await env.library.setFollowed(s, true)
        let serverFile = TVDocumentTests.sample
        let t = MockTransport { req in
            if req.url.path.hasSuffix("ops.php") { return MockTransport.json(404, "Not Found") }
            if req.method == "GET" { return HTTPResponse(status: 200, headers: ["ETag": "\"v9\""], body: Data(serverFile.utf8)) }
            return MockTransport.json(200, #"{"success":true}"#)
        }
        let a = adapter(env, t)
        for change in await env.queue.pending(for: .tvfrog) { try await a.push(change) }
        let post = try XCTUnwrap(t.requests.first { $0.method == "POST" && $0.url.path.hasSuffix("data_handler.php") })
        XCTAssertEqual(post.headers["If-Match"], "\"v9\"")
        let sent = try TVDocument.decode(post.body ?? Data())
        XCTAssertTrue(sent.isFollowed(.number(4)))
        XCTAssertEqual(sent.listOrder, ["Watchlist", "Seen", "My Picks", "Favourites"])
    }

    func testAdapterWithoutLoginIsUnauthorized() async throws {
        let env = try await seeded()
        let t = MockTransport { _ in MockTransport.json(200, "{}") }
        do {
            try await adapter(env, t, token: nil).pull()
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
        XCTAssertTrue(t.requests.isEmpty)
    }

    func testScreenshotUploadsWaitInTheQueue() async throws {
        let env = try await seeded()
        try await env.library.queueScreenshotUpload(.string("al-1111"), jpeg: Data([1, 2, 3]))
        let waiting = await env.library.pendingUploads(.string("al-1111"))
        XCTAssertEqual(waiting.count, 1)
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true,"file":"screenshots/al-1111/x_1.jpg"}"#) }
        let a = adapter(env, t)
        for change in await env.queue.pending(for: .tvfrog) { try await a.push(change) }
        let body = String(decoding: t.requests.first?.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("al-1111"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: waiting[0].path))
        let cached = await env.library.screenshots(.string("al-1111"))
        XCTAssertEqual(cached, ["screenshots/al-1111/x_1.jpg"])
    }

    // MARK: Episodes cache

    func testEpisodesAreCachedAndServedOffline() async throws {
        let calls = LockedCounter()
        let t = MockTransport { req in
            calls.increment()
            if calls.value > 1 { throw APIError.offline }
            return MockTransport.json(200, #"[{"season":1,"number":1,"name":"Pilot","airdate":"2020-01-01","airstamp":null}]"#)
        }
        let env = try make(metadata: TVMetadataClient(transport: t, pageDelay: 0))
        try await env.library.replaceServer(try TVDocument.decode(Data(TVDocumentTests.sample.utf8)), etag: nil)
        let first = await env.library.loadEpisodes(.number(4), force: false)
        XCTAssertEqual(first.episodes.map(\.name), ["Pilot"])
        XCTAssertNil(first.error)
        let cached = await env.library.loadEpisodes(.number(4), force: false)
        XCTAssertEqual(calls.value, 1, "fresh cache: no request")
        XCTAssertEqual(cached.episodes.count, 1)
        let forced = await env.library.loadEpisodes(.number(4), force: true)
        XCTAssertEqual(forced.episodes.count, 1, "offline: the cached list stays")
        XCTAssertEqual(forced.error, .offline)
        let all = await env.library.cachedEpisodes()
        XCTAssertEqual(all["4"]?.count, 1)
    }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func increment() { lock.withLock { n += 1 } }
}
