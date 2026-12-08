import XCTest
@testable import NowfrogCore

actor TestSession: HalfFrogSession {
    var api: String?
    var asset: String?
    init(api: String?, asset: String?) { self.api = api; self.asset = asset }
    nonisolated func baseURL() async -> URL? { URL(string: "https://hf.example.dev") }
    func apiToken() -> String? { api }
    func assetToken() -> String? { asset }
    func save(apiToken: String?, assetToken: String?) { api = apiToken; asset = assetToken }
}

final class HalfFrogAdapterTests: XCTestCase {
    // exp far in the future: {"sub":"admin","exp":4102444800}
    static let longToken = "e30.eyJzdWIiOiJhZG1pbiIsImV4cCI6NDEwMjQ0NDgwMH0.s"
    static let stateBody = #"{"games":[{"id":"w1","timestamp":10,"data":{"id":"w1","title":"From web"}}],"tags":[],"screenshots":[],"deletedGames":[],"deletedScreenshots":[],"deletedTags":[],"cursor":99,"full":true}"#

    struct Rig {
        let engine: SyncEngine
        let store: GamesStore
        let queue: SyncQueue
        let monitor: ConnectionMonitor
        let transport: MockTransport
        let session: TestSession
        let dir: URL
    }

    func rig(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let monitor = ConnectionMonitor(store: state)
        let store = GamesStore(mirrors: MirrorStore(store: state), queue: queue, activityDirectory: dir.appendingPathComponent("Games"),
                               filesDirectory: dir.appendingPathComponent("files"), cacheDirectory: dir.appendingPathComponent("cache"),
                               now: { Date(timeIntervalSince1970: 1_800_000_000) }, calendar: Calendar(identifier: .gregorian))
        let t = MockTransport(handler)
        let session = TestSession(api: Self.longToken, asset: Self.longToken)
        let adapter = HalfFrogAdapter(store: store, queue: queue, session: session, transport: t,
                                      now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [adapter], now: { Date(timeIntervalSince1970: 1_800_000_000) })
        return Rig(engine: engine, store: store, queue: queue, monitor: monitor, transport: t, session: session, dir: dir)
    }

    static func route(_ r: HTTPRequest) -> HTTPResponse {
        switch (r.method, r.url.path) {
        case ("POST", "/api/games"): return MockTransport.json(200, #"{"success":true,"timestamp":1800000000000,"accepted":true}"#)
        case ("GET", "/api/sync/state"): return MockTransport.json(200, stateBody)
        case ("POST", "/api/activity/batch"): return MockTransport.json(404, #"{"error":"Not found"}"#)
        default: return MockTransport.json(200, #"{"success":true}"#)
        }
    }

    func testCreateSyncsThenPullsTheWebsGames() async throws {
        let r = try rig(Self.route)
        _ = try await r.store.create(GameRecord.new(id: "n1", title: "Native", nowMs: 0, today: ""))
        await r.engine.sync(.halffrog)
        let paths = r.transport.requests.map { "\($0.method) \($0.url.path)" }
        XCTAssertEqual(paths, ["POST /api/games", "GET /api/sync/state", "POST /api/activity/batch"])
        XCTAssertEqual(r.transport.requests[0].headers["Authorization"], "Bearer \(Self.longToken)")
        let sent = String(decoding: r.transport.requests[0].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(sent.contains(#""title":"Native""#), sent)
        let web = await r.store.game("w1")
        XCTAssertEqual(web?.title, "From web")
        let cursor = await r.store.cursor
        XCTAssertEqual(cursor, 99)
        let status = await r.monitor.status(.halffrog)
        XCTAssertEqual(status.state, .pending(1))
        // full state without n1 would push it again, but n1 was just sent: it is queued again only by the merge
        let left = await r.queue.pending(for: .halffrog).map(\.kind)
        XCTAssertEqual(left, ["game.put"], "a full pull re-sends games the server lacks (n1 is not in this fake state)")
    }

    func testUnauthorizedStopsAndMarksLoginExpired() async throws {
        let r = try rig { _ in MockTransport.json(401, #"{"error":"Invalid token"}"#) }
        _ = try await r.store.create(GameRecord.new(id: "n1", title: "Native", nowMs: 0, today: ""))
        await r.engine.sync(.halffrog)
        let s = await r.monitor.status(.halffrog)
        XCTAssertEqual(s.state, .loginExpired)
        let left = await r.queue.pendingCount(for: .halffrog)
        XCTAssertEqual(left, 1)
    }

    func testUploadsSendTheStagedFileAndMoveItToTheCache() async throws {
        let r = try rig(Self.route)
        _ = try await r.store.create(GameRecord.new(id: "g1", title: "Portal", nowMs: 0, today: ""))
        let added = try await r.store.addScreenshot(gameId: "g1", data: Data("img".utf8), ext: "jpg", thumb: (Data("t".utf8), "image/jpeg"))
        guard case .added(let name) = added else { return XCTFail() }
        await r.engine.sync(.halffrog)
        let uploads = r.transport.requests.filter { $0.url.path == "/api/screenshots" || $0.url.path == "/api/thumbs" }
        XCTAssertEqual(uploads.count, 2)
        let body = String(decoding: uploads[0].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"filename\"\r\n\r\n\(name)\r\n"))
        XCTAssertTrue(body.contains("name=\"gameId\"\r\n\r\ng1\r\n"))
        let thumbBody = String(decoding: uploads[1].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(thumbBody.contains(GameScreenshot.thumbName(name)))
        XCTAssertTrue(fileExists(r.dir.appendingPathComponent("cache/screenshots/\(name)")))
        XCTAssertFalse(fileExists(r.dir.appendingPathComponent("files/screenshots/\(name)")))
    }

    func testOlderWriteWithoutTheServerCopyForcesAFullPull() async throws {
        let r = try rig { req in
            if req.url.path == "/api/games" { return MockTransport.json(200, #"{"success":true,"timestamp":5,"accepted":false}"#) }
            return HalfFrogAdapterTests.route(req)
        }
        _ = try await r.store.create(GameRecord.new(id: "n1", title: "Native", nowMs: 0, today: ""))
        try await r.store.merge(HalfFrogAPI.SyncState(games: [], tags: [], screenshots: [], deletedGames: [], deletedScreenshots: [],
                                                      deletedTags: [], cursor: 50, full: false), pending: ["n1"])
        await r.engine.sync(.halffrog)
        let state = r.transport.requests.first { $0.url.path == "/api/sync/state" }
        XCTAssertEqual(state?.url.query, "since=0")
    }

    func testTokensAreRefreshedWhenCloseToExpiry() async throws {
        // exp = 1800000000 + 1 day
        let soon = "e30." + Data(#"{"exp":1800086400}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") + ".s"
        let r = try rig { req in
            if req.url.path == "/api/auth/refresh" { return MockTransport.json(200, #"{"token":"NEW","assetToken":"NEWA"}"#) }
            return HalfFrogAdapterTests.route(req)
        }
        await r.session.save(apiToken: soon, assetToken: HalfFrogAdapterTests.longToken)
        await r.engine.sync(.halffrog)
        let api = await r.session.apiToken()
        XCTAssertEqual(api, "NEW")
        let last = r.transport.requests.first { $0.url.path == "/api/sync/state" }
        XCTAssertEqual(last?.headers["Authorization"], "Bearer NEW")
    }

    func testActivityIsSentOnceTheRouteExists() async throws {
        let r = try rig { req in
            if req.url.path == "/api/activity/batch" { return MockTransport.json(200, #"{"success":true}"#) }
            return HalfFrogAdapterTests.route(req)
        }
        _ = try await r.store.create(GameRecord.new(id: "n1", title: "Native", nowMs: 0, today: ""))
        await r.engine.sync(.halffrog)
        await r.engine.sync(.halffrog)
        let posts = r.transport.requests.filter { $0.url.path == "/api/activity/batch" }
        XCTAssertEqual(posts.count, 1, "events already sent are not sent again")
        let body = String(decoding: posts[0].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#""kind":"created""#), body)
        XCTAssertTrue(body.contains(#""section":"games""#), body)
    }
}
