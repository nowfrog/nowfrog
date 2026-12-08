import XCTest
@testable import NowfrogCore

actor SmileTestSession: SmileAISession {
    var tokenValue: String?
    init(token: String?) { tokenValue = token }
    nonisolated func baseURL() async -> URL? { URL(string: "https://smile.example.dev") }
    func token() -> String? { tokenValue }
}

final class SmileAIAdapterTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let gallery = #"{"items":[{"key":"ai/a.jpg","name":"a.jpg","type":"image","date":"2026-11-02T10:20:30.123Z","size":10,"etag":"e1","tag":null,"model":null,"categorized":false,"thumb":null}],"tags":[],"models":[]}"#
    static let shorts = #"{"items":[{"key":"tiky/s.mp4","name":"s.mp4","date":"2026-11-01T10:20:30.000Z","size":20,"etag":"e2"}]}"#
    static let storage = #"{"usedBytes":30,"maxBytes":1000,"remainingBytes":970}"#

    struct Rig {
        let engine: SyncEngine
        let store: SmileAIStore
        let queue: SyncQueue
        let monitor: ConnectionMonitor
        let transport: MockTransport
    }

    func rig(token: String? = "tok", _ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let monitor = ConnectionMonitor(store: state)
        let store = SmileAIStore(mirrors: MirrorStore(store: state), queue: queue, activityDirectory: dir.appendingPathComponent("SmileAI"),
                                 filesDirectory: dir.appendingPathComponent("files"), cacheDirectory: dir.appendingPathComponent("cache"),
                                 inboxDirectory: dir.appendingPathComponent("inbox"), now: { Self.now })
        let t = MockTransport(handler)
        let session = SmileTestSession(token: token)
        let adapter = SmileAIAdapter(store: store, queue: queue, session: session, transport: t,
                                     uploader: TransportSmileUploader(transport: t), now: { Self.now })
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [adapter], now: { Self.now })
        return Rig(engine: engine, store: store, queue: queue, monitor: monitor, transport: t)
    }

    /// The live server: no favourites or activity routes (static HTML / 405).
    static func live(_ r: HTTPRequest) -> HTTPResponse {
        switch (r.method, r.url.path) {
        case ("GET", "/api/storage-info"): return MockTransport.json(200, storage)
        case ("GET", "/api/ai"): return MockTransport.json(200, gallery)
        case ("GET", "/api/tiky"): return MockTransport.json(200, shorts)
        case ("GET", "/api/favorites"): return HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>".utf8))
        case ("POST", "/api/favorites"), ("POST", "/api/activity"): return MockTransport.json(405, "")
        case ("POST", "/api/upload"):
            let name = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value ?? ""
            let folder = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "folder" }?.value ?? ""
            return MockTransport.json(200, #"{"ok":true,"key":"\#(folder)/\#(name)","name":"\#(name)","size":\#(r.body?.count ?? 0)}"#)
        default: return MockTransport.json(200, #"{"ok":true}"#)
        }
    }

    func paths(_ r: Rig, from mark: Int = 0) -> [String] { r.transport.requests.dropFirst(mark).map { "\($0.method) \($0.url.path)" } }

    func testPullMirrorsGalleryShortsAndStorage() async throws {
        let r = try rig(Self.live)
        await r.engine.sync(.smileai)
        XCTAssertEqual(paths(r), ["GET /api/storage-info", "GET /api/ai", "GET /api/tiky", "GET /api/favorites"])
        XCTAssertEqual(r.transport.requests[0].headers["Authorization"], "Bearer tok")
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.media.map(\.key).sorted(), ["ai/a.jpg", "tiky/s.mp4"])
        XCTAssertEqual(snap.storage?.usedBytes, 30)
        let status = await r.monitor.status(.smileai)
        XCTAssertEqual(status.state, .synced)
    }

    func testPushesThenPulls() async throws {
        let r = try rig(Self.live)
        await r.engine.sync(.smileai)
        try await r.store.categorize("ai/a.jpg", tag: "landscape", model: "Flux", prompt: nil)
        try await r.store.delete("tiky/s.mp4")
        let up = try await r.store.stageUpload(data: Data([1, 2]), originalName: "new clip.mp4", folder: .tiky)
        let mark = r.transport.requests.count
        await r.engine.sync(.smileai)
        XCTAssertEqual(Array(paths(r, from: mark).prefix(3)), ["POST /api/categorize", "POST /api/sync", "POST /api/upload"])
        let pending = await r.queue.pending(for: .smileai)
        XCTAssertTrue(pending.isEmpty)
        let upload = try XCTUnwrap(r.transport.requests.first { $0.url.path == "/api/upload" })
        XCTAssertEqual(upload.body, Data([1, 2]))
        XCTAssertTrue(upload.url.absoluteString.contains("name=new%20clip.mp4"), upload.url.absoluteString)
        XCTAssertEqual(up.folder, .tiky)
    }

    func testUploadConflictRenamesAndRetriesOnce() async throws {
        let r = try rig { req in
            if req.method == "POST", req.url.path == "/api/upload" {
                let name = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value ?? ""
                if name == "dup.jpg" { return MockTransport.json(409, #"{"error":"File already exists: dup.jpg"}"#) }
            }
            return Self.live(req)
        }
        let up = try await r.store.stageUpload(data: Data([1]), originalName: "dup.jpg", folder: .ai)
        await r.engine.sync(.smileai)
        let uploads = r.transport.requests.filter { $0.url.path == "/api/upload" }
        XCTAssertEqual(uploads.count, 2)
        let old = await r.store.media(up.key)
        XCTAssertNil(old)
        XCTAssertTrue(uploads[1].url.absoluteString.contains("name=dup-2.jpg"), uploads[1].url.absoluteString)
        let pending = await r.queue.pending(for: .smileai)
        XCTAssertTrue(pending.isEmpty)
    }

    func testStorageFullIsSetAsideForSettings() async throws {
        let r = try rig { req in
            if req.url.path == "/api/upload" { return MockTransport.json(413, #"{"error":"Storage limit reached. Only 0 MB remaining."}"#) }
            return Self.live(req)
        }
        _ = try await r.store.stageUpload(data: Data([1]), originalName: "big.mp4", folder: .tiky)
        await r.engine.sync(.smileai)
        let failed = await r.queue.failed()
        XCTAssertEqual(failed.map(\.reason), ["Storage limit reached. Only 0 MB remaining."])
        let snap = await r.store.snapshot()
        XCTAssertTrue(snap.media.contains { $0.name == "big.mp4" && $0.pendingUpload }, "kept while the change can be retried")
    }

    func testFavoriteWithoutRouteIsKeptLocally() async throws {
        let r = try rig(Self.live)
        await r.engine.sync(.smileai)
        try await r.store.setFavorite("ai/a.jpg", true)
        await r.engine.sync(.smileai)
        let failed = await r.queue.failed()
        XCTAssertTrue(failed.isEmpty)
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.favorites, ["ai/a.jpg"])
    }

    func testFavoritesAndActivityOnThePatchedServer() async throws {
        let r = try rig { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/favorites"): return MockTransport.json(200, #"{"keys":[]}"#)
            case ("POST", "/api/favorites"), ("POST", "/api/activity"): return MockTransport.json(200, #"{"ok":true}"#)
            default: return Self.live(req)
            }
        }
        await r.engine.sync(.smileai)
        try await r.store.setFavorite("ai/a.jpg", true)
        let mark = r.transport.requests.count
        await r.engine.sync(.smileai)
        XCTAssertEqual(paths(r, from: mark).first, "POST /api/favorites")
        XCTAssertEqual(paths(r, from: mark).last, "POST /api/activity")
        let body = try JSONSerialization.jsonObject(with: r.transport.requests.last!.body!) as! [String: Any]
        XCTAssertEqual((body["events"] as? [[String: Any]])?.count, 1)
        let mark2 = r.transport.requests.count
        await r.engine.sync(.smileai)
        XCTAssertFalse(paths(r, from: mark2).contains("POST /api/activity"), "events are sent once")
    }

    func testUnauthorizedMarksLoginExpired() async throws {
        let r = try rig { _ in MockTransport.json(401, #"{"error":"Unauthorized"}"#) }
        await r.engine.sync(.smileai)
        let status = await r.monitor.status(.smileai)
        XCTAssertEqual(status.state, .loginExpired)
    }

    func testNoTokenIsUnauthorizedWithoutARequest() async throws {
        let r = try rig(token: nil, Self.live)
        await r.engine.sync(.smileai)
        XCTAssertTrue(r.transport.requests.isEmpty)
        let status = await r.monitor.status(.smileai)
        XCTAssertEqual(status.state, .loginExpired)
    }
}
