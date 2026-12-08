import XCTest
@testable import NowfrogCore

actor TestExploreSession: ExploreSession {
    var current: String?
    init(token: String?) { current = token }
    nonisolated func baseURL() async -> URL? { URL(string: "https://ex.example.dev") }
    func token() -> String? { current }
    func save(token: String?) { current = token }
}

final class ExploreITAdapterTests: XCTestCase {
    // {"sub":"admin","exp":4102444800}: far in the future
    static let longToken = "e30.eyJzdWIiOiJhZG1pbiIsImV4cCI6NDEwMjQ0NDgwMH0.s"
    // {"sub":"admin","exp":1800864000}: 10 days after `now`
    static let shortToken = "e30.eyJzdWIiOiJhZG1pbiIsImV4cCI6MTgwMDg2NDAwMH0.s"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    struct Rig {
        let engine: SyncEngine
        let store: ExploreStore
        let queue: SyncQueue
        let monitor: ConnectionMonitor
        let transport: MockTransport
        let session: TestExploreSession
    }

    func rig(token: String = longToken, _ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let monitor = ConnectionMonitor(store: state)
        let store = ExploreStore(mirrors: MirrorStore(store: state), queue: queue, activityDirectory: dir.appendingPathComponent("ExploreIT"),
                                 filesDirectory: dir.appendingPathComponent("files"), cacheDirectory: dir.appendingPathComponent("cache"),
                                 now: { Self.now })
        let t = MockTransport(handler)
        let session = TestExploreSession(token: token)
        let adapter = ExploreITAdapter(store: store, queue: queue, session: session, transport: t, now: { Self.now })
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [adapter], now: { Self.now })
        return Rig(engine: engine, store: store, queue: queue, monitor: monitor, transport: t, session: session)
    }

    static let photos = ##"[{"id":"w1","filename":"w1.jpg","hashtags":"#web","rating":0,"timestamp":10}]"##

    static func route(_ r: HTTPRequest) -> HTTPResponse {
        switch (r.method, r.url.path) {
        case ("GET", "/api/photos"): return MockTransport.json(200, photos)
        case ("GET", "/api/settings/row_texts"): return MockTransport.json(200, #"{"value":"{\"0\":\"cap\"}","timestamp":3}"#)
        case ("GET", "/api/settings/profile_photo_order"): return MockTransport.json(200, #"{"value":null,"timestamp":0}"#)
        case ("POST", "/api/photos"):
            return MockTransport.json(201, ##"{"id":"srv1","filename":"srv1.jpg","hashtags":"#up","rating":0,"timestamp":1800000000000}"##)
        case ("POST", "/api/auth/refresh"): return MockTransport.json(200, #"{"token":"fresh.token.x"}"#) // secrets-ok
        default: return MockTransport.json(200, #"{"success":true}"#)
        }
    }

    func testPullMirrorsEveryPhotoAndTheProfileSettings() async throws {
        let r = try rig(Self.route)
        await r.engine.sync(.exploreit)
        let paths = r.transport.requests.map { "\($0.method) \($0.url.path)" }
        XCTAssertEqual(paths, ["GET /api/photos", "GET /api/settings/row_texts", "GET /api/settings/profile_photo_order"])
        XCTAssertEqual(r.transport.requests[0].headers["Authorization"], "Bearer \(Self.longToken)")
        XCTAssertNil(r.transport.requests[0].url.query, "the whole library, not a page (B2)")
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.photos.map(\.id), ["w1"])
        XCTAssertEqual(snap.rowTexts, [0: "cap"])
        let status = await r.monitor.status(.exploreit)
        XCTAssertEqual(status.state, .synced)
    }

    func testUploadSendsMultipartWithTheClientIdThenRenames() async throws {
        let r = try rig { req in
            if req.method == "GET", req.url.path == "/api/photos" {
                return MockTransport.json(200, ##"[{"id":"srv1","filename":"srv1.jpg","hashtags":"#up","rating":0,"timestamp":1800000000000}]"##)
            }
            return Self.route(req)
        }
        guard case .added(let local) = try await r.store.addPhoto(data: Data("JPEGDATA".utf8), ext: "jpg", hashtags: "#up", rating: 0) else { return XCTFail() }
        await r.engine.sync(.exploreit)
        let upload = try XCTUnwrap(r.transport.requests.first { $0.method == "POST" && $0.url.path == "/api/photos" })
        XCTAssertTrue(upload.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let body = String(decoding: upload.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#"name="photo"; filename="\#(local.filename)""#), body)
        XCTAssertTrue(body.contains("Content-Type: image/jpeg"))
        XCTAssertTrue(body.contains("JPEGDATA"))
        XCTAssertTrue(body.contains("name=\"hashtags\"\r\n\r\n#up\r\n"))
        XCTAssertTrue(body.contains("name=\"rating\"\r\n\r\n0\r\n"))
        XCTAssertTrue(body.contains("name=\"id\"\r\n\r\n\(local.id)\r\n"), "the patched Worker keeps it, so a retry cannot duplicate")
        XCTAssertFalse(r.transport.requests.contains { $0.url.path.contains("upload-thumb") }, "the Worker makes thumbnails (B4)")
        let pending = await r.queue.pendingCount(for: .exploreit)
        XCTAssertEqual(pending, 0)
        let ids = await r.store.snapshot().photos.map(\.id)
        XCTAssertEqual(ids, ["srv1"])
        let cached = await r.store.localOriginal("srv1.jpg")
        XCTAssertNotNil(cached, "the uploaded file is kept as the original")
    }

    func testAnOfflineUploadStaysQueuedAndResumes() async throws {
        let r = try rig { _ in throw APIError.offline }
        _ = try await r.store.addPhoto(data: Data("a".utf8), ext: "jpg", hashtags: "", rating: 0)
        _ = try await r.store.addPhoto(data: Data("b".utf8), ext: "jpg", hashtags: "", rating: 0)
        await r.engine.sync(.exploreit)
        let left = await r.queue.pendingCount(for: .exploreit)
        XCTAssertEqual(left, 2)
        let files = await r.store.snapshot().photos.filter(\.pendingUpload).count
        XCTAssertEqual(files, 2)
    }

    func testPutAlwaysSendsHashtagsAndRating() async throws {
        let r = try rig(Self.route)
        await r.engine.sync(.exploreit)
        try await r.store.setLiked("w1", true)
        await r.engine.sync(.exploreit)
        let put = try XCTUnwrap(r.transport.requests.first { $0.method == "PUT" })
        XCTAssertEqual(put.url.path, "/api/photos/w1")
        let body = try JSONSerialization.jsonObject(with: put.body ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["hashtags"] as? String, "#web")
        XCTAssertEqual(body?["rating"] as? Int, 5)
        XCTAssertEqual((body?["timestamp"] as? NSNumber)?.int64Value, 1_800_000_000_000)
    }

    func testAPutForAPhotoDeletedElsewhereRemovesItHere() async throws {
        let r = try rig { req in
            if req.method == "PUT" { return MockTransport.json(404, #"{"error":"Photo not found"}"#) }
            if req.url.path == "/api/photos" { return MockTransport.json(200, "[]") }
            return Self.route(req)
        }
        try await r.store.merge(photos: [ExplorePhoto(id: "z", filename: "z.jpg", hashtags: "", rating: 0, timestamp: 1, createdAt: nil)], settings: [:])
        try await r.store.setLiked("z", true)
        await r.engine.sync(.exploreit)
        let failed = await r.queue.failed()
        XCTAssertEqual(failed.count, 0)
        let ids = await r.store.snapshot().photos.map(\.id)
        XCTAssertEqual(ids, [])
    }

    func testDeleteOfAnUnknownPhotoCountsAsDone() async throws {
        let r = try rig { req in
            if req.method == "DELETE" { return MockTransport.json(404, #"{"error":"Photo not found"}"#) }
            return Self.route(req)
        }
        try await r.store.merge(photos: [ExplorePhoto(id: "w1", filename: "w1.jpg", hashtags: "", rating: 0, timestamp: 1, createdAt: nil)], settings: [:])
        try await r.store.delete("w1")
        await r.engine.sync(.exploreit)
        XCTAssertTrue(r.transport.requests.contains { $0.method == "DELETE" && $0.url.path == "/api/photos/w1" })
        let failed = await r.queue.failed()
        XCTAssertEqual(failed.count, 0)
    }

    func testSettingPutSendsTheJSONStringAndItsTimestamp() async throws {
        let r = try rig(Self.route)
        try await r.store.saveProfile(order: ["a"], rowTexts: [1: "x"])
        await r.engine.sync(.exploreit)
        let puts = r.transport.requests.filter { $0.method == "PUT" }
        XCTAssertEqual(puts.map(\.url.path), ["/api/settings/row_texts", "/api/settings/profile_photo_order"])
        let body = try JSONSerialization.jsonObject(with: puts[0].body ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["value"] as? String, #"{"1":"x"}"#)
        XCTAssertEqual((body?["timestamp"] as? NSNumber)?.int64Value, 1_800_000_000_000)
    }

    func testTheTokenIsRenewedWhenFewerThan23DaysAreLeft() async throws {
        let r = try rig(token: Self.shortToken, Self.route)
        await r.engine.sync(.exploreit)
        XCTAssertEqual(r.transport.requests.first?.url.path, "/api/auth/refresh")
        let saved = await r.session.token()
        XCTAssertEqual(saved, "fresh.token.x")
        XCTAssertEqual(r.transport.requests[1].headers["Authorization"], "Bearer fresh.token.x")
    }

    func testUnauthorizedMarksTheLoginExpiredAndKeepsTheQueue() async throws {
        let r = try rig { _ in MockTransport.json(401, #"{"error":"Invalid token"}"#) }
        _ = try await r.store.addPhoto(data: Data("a".utf8), ext: "jpg", hashtags: "", rating: 0)
        await r.engine.sync(.exploreit)
        let s = await r.monitor.status(.exploreit)
        XCTAssertEqual(s.state, .loginExpired)
        let left = await r.queue.pendingCount(for: .exploreit)
        XCTAssertEqual(left, 1)
    }

    func testImageURLsEncodeTheFilenameAndNeverCarryTheToken() {
        let base = URL(string: "https://ex.example.dev")!
        XCTAssertEqual(ExploreITAPI.imageURL(base: base, variant: .thumb, filename: "a b.JPG").absoluteString,
                       "https://ex.example.dev/photos/thumb/a%20b.JPG")
        XCTAssertEqual(ExploreITAPI.imageURL(base: base, variant: .view, filename: "x.jpg").absoluteString,
                       "https://ex.example.dev/photos/view/x.jpg")
        XCTAssertEqual(ExploreITAPI.imageURL(base: base, variant: .original, filename: "../x.jpg").absoluteString,
                       "https://ex.example.dev/photos/..x.jpg")
    }

    func testImageRequestSendsTheTokenOnlyInTheHeader() {
        let base = URL(string: "https://ex.example.dev")!
        for variant in ExploreITAPI.ImageVariant.allCases {
            let r = ExploreITAPI.imageRequest(base: base, variant: variant, filename: "x.jpg", token: "tok123") // secrets-ok
            XCTAssertEqual(r.method, "GET")
            XCTAssertEqual(r.headers["Authorization"], "Bearer tok123")
            XCTAssertNil(r.url.query, "no ?token= in any image URL")
            XCTAssertFalse(r.url.absoluteString.contains("tok123"))
        }
    }

    func testLoginReturnsTheToken() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"token":"abc"}"#) }
        let api = ExploreITAPI(api: APIClient(baseURL: URL(string: "https://ex.example.dev")!, auth: .none, transport: t))
        let token = try await api.login(password: "pw")
        XCTAssertEqual(token, "abc")
        XCTAssertEqual(t.requests.first?.url.path, "/api/auth/login")
        XCTAssertEqual(String(decoding: t.requests.first?.body ?? Data(), as: UTF8.self), #"{"password":"pw"}"#)
    }
}
