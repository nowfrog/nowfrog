import XCTest
@testable import NowfrogCore

/// In-memory copy of the nowfrog Worker backup API (worker/src/backup.ts).
final class FakeBackupServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    /// Uploads in parts still open: id → path, the file's hash, the parts so far.
    private var uploads: [String: (path: String, sha: String, parts: [Int: Data])] = [:]
    var failUploadsOf: Set<String> = []
    /// Largest body the fake accepts in one request (the Workers limit, made small).
    var maxBody = Int.max
    var openUploads: Int { lock.withLock { uploads.count } }

    var paths: [String] { lock.withLock { files.keys.sorted() } }
    func put(_ path: String, _ data: Data) { lock.withLock { files[path] = data } }

    lazy var transport = MockTransport { [unowned self] req in try self.handle(req) }

    private func handle(_ req: HTTPRequest) throws -> HTTPResponse {
        // the limit is on the file's bytes (one-request files and parts), not on the small JSON that ends an upload
        if req.headers["Content-Type"] == "application/octet-stream", (req.body?.count ?? 0) > maxBody {
            return MockTransport.json(413, #"{"error":"Too large"}"#)
        }
        let parts = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let s = parts.scheme! + "://" + parts.host! + parts.percentEncodedPath
        let prefix = "https://nf.example/backup/files/"
        let uploadPrefix = "https://nf.example/backup/uploads/"
        if s.hasPrefix(uploadPrefix) {
            let path = PathEncoding.decodeSegments(String(s.dropFirst(uploadPrefix.count)))
            return try upload(req, path: path, query: query)
        }
        if s == "https://nf.example/backup/manifest" {
            let entries = lock.withLock { files.map { BackupEntry(path: $0.key, sha256: SHA256.hex($0.value), size: $0.value.count) } }
            return HTTPResponse(status: 200, headers: [:], body: try JSONEncoder().encode(entries))
        }
        guard s.hasPrefix(prefix) else { return MockTransport.json(404, #"{"error":"Not found"}"#) }
        let path = PathEncoding.decodeSegments(String(s.dropFirst(prefix.count)))
        switch req.method {
        case "PUT":
            if failUploadsOf.contains(path) { return MockTransport.json(500, "{}") }
            let body = req.body ?? Data()
            guard req.headers["x-sha256"] == SHA256.hex(body) else { return MockTransport.json(400, #"{"error":"Hash mismatch"}"#) }
            put(path, body)
            return HTTPResponse(status: 204, headers: [:], body: Data())
        case "DELETE":
            lock.withLock { files[path] = nil }
            return HTTPResponse(status: 204, headers: [:], body: Data())
        case "GET":
            guard let d = lock.withLock({ files[path] }) else { return MockTransport.json(404, #"{"error":"Not found"}"#) }
            if let o = query["offset"].flatMap(Int.init), let l = query["length"].flatMap(Int.init) {
                lock.withLock { pieceReads += 1 }
                return HTTPResponse(status: 200, headers: [:], body: d.subdata(in: min(o, d.count)..<min(o + l, d.count)))
            }
            guard d.count <= maxBody else { return MockTransport.json(500, #"{"error":"Too big to send whole"}"#) }
            return HTTPResponse(status: 200, headers: [:], body: d)
        default:
            return MockTransport.json(404, "{}")
        }
    }

    var pieceReads = 0

    private func upload(_ req: HTTPRequest, path: String, query: [String: String]) throws -> HTTPResponse {
        switch (req.method, query["uploadId"]) {
        case ("POST", nil):
            guard let sha = req.headers["x-sha256"] else { return MockTransport.json(400, "{}") }
            let id = UUID().uuidString
            lock.withLock { uploads[id] = (path, sha, [:]) }
            return MockTransport.json(200, #"{"uploadId":"\#(id)"}"#)
        case ("PUT", let id?):
            let body = req.body ?? Data()
            guard let n = query["part"].flatMap(Int.init), req.headers["x-sha256"] == SHA256.hex(body),
                  lock.withLock({ uploads[id]?.path == path }) else { return MockTransport.json(400, "{}") }
            lock.withLock { uploads[id]!.parts[n] = body }
            return MockTransport.json(200, #"{"partNumber":\#(n),"etag":"e\#(n)"}"#)
        case ("POST", let id?) where query["complete"] != nil:
            struct Done: Decodable { struct P: Decodable { let partNumber: Int; let etag: String }; let parts: [P] }
            let done = try JSONDecoder().decode(Done.self, from: req.body ?? Data())
            guard let u = lock.withLock({ uploads.removeValue(forKey: id) }) else { return MockTransport.json(400, "{}") }
            var whole = Data()
            for p in done.parts { whole.append(u.parts[p.partNumber] ?? Data()) }
            put(path, whole)
            return HTTPResponse(status: 204, headers: [:], body: Data())
        case ("DELETE", let id?):
            lock.withLock { uploads[id] = nil }
            return HTTPResponse(status: 204, headers: [:], body: Data())
        default:
            return MockTransport.json(404, "{}")
        }
    }
}

final class BackupClientTests: XCTestCase {
    var server: FakeBackupServer!
    var docs: URL!
    var monitor: ConnectionMonitor!
    var client: BackupClient!
    let now = Date(timeIntervalSince1970: 7_000)

    override func setUp() async throws {
        server = FakeBackupServer()
        docs = try makeTempDir(self)
        monitor = ConnectionMonitor(store: JSONFileStore(directory: try makeTempDir(self)))
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        client = BackupClient(api: api, documents: docs, monitor: monitor)
    }

    func write(_ path: String, _ text: String) throws {
        let url = docs.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func puts() -> Int { server.transport.requests.filter { $0.method == "PUT" }.count }

    func testFirstBackupUploadsAllSecondNothing() async throws {
        try write("Journal/2026/12/a.md", "hello")
        try write("Counters/counters.json", "{}")
        let r1 = await client.backup(now: now)
        XCTAssertEqual(r1, BackupReport(uploaded: 2, deleted: 0, failed: []))
        XCTAssertEqual(server.paths, ["Counters/counters.json", "Journal/2026/12/a.md"])
        let r2 = await client.backup(now: now)
        XCTAssertEqual(r2, BackupReport(uploaded: 0, deleted: 0, failed: []))
        XCTAssertEqual(puts(), 2)
        let s = await monitor.status(.nowfrog)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.lastSync, now)
    }

    func testChangedFileReuploadedDeletedFileRemoved() async throws {
        try write("RSS/feeds.opml", "v1")
        try write("Reminders/list.json", "[]")
        _ = await client.backup(now: now)
        try write("RSS/feeds.opml", "v2")
        try FileManager.default.removeItem(at: docs.appendingPathComponent("Reminders/list.json"))
        let r = await client.backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 1, deleted: 1, failed: []))
        XCTAssertEqual(server.paths, ["RSS/feeds.opml"])
    }

    func testUnicodePathIsEncodedInURL() async throws {
        try write("Voice Memos/Idea città 🐸.m4a", "x")
        _ = await client.backup(now: now)
        let put = server.transport.requests.first { $0.method == "PUT" }!
        XCTAssertEqual(put.url.absoluteString,
                       "https://nf.example/backup/files/Voice%20Memos/Idea%20citt%C3%A0%20%F0%9F%90%B8.m4a")
        XCTAssertEqual(server.paths, ["Voice Memos/Idea città 🐸.m4a"])
    }

    func testOneFailureDoesNotStopOthers() async throws {
        try write("A/1.txt", "1"); try write("B/2.txt", "2"); try write("C/3.txt", "3")
        server.failUploadsOf = ["B/2.txt"]
        let r = await client.backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 2, deleted: 0, failed: ["B/2.txt"]))
        XCTAssertEqual(server.paths, ["A/1.txt", "C/3.txt"])
        let s = await monitor.status(.nowfrog)
        XCTAssertEqual(s.state, .error("Server error 500"))
    }

    func testManifestUnauthorizedRecordsLoginExpired() async throws {
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"),
                            transport: MockTransport { _ in MockTransport.json(401, "{}") })
        let c = BackupClient(api: api, documents: docs, monitor: monitor)
        try write("A/1.txt", "1")
        let r = await c.backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 0, deleted: 0, failed: []))
        let state = await monitor.status(.nowfrog).state
        XCTAssertEqual(state, .loginExpired)
    }

    // MARK: Files over the one-request limit

    func bigClient() -> BackupClient {
        server.maxBody = 10
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        return BackupClient(api: api, documents: docs, monitor: monitor, maxFileSize: 10, partSize: 4)
    }

    func testAFileOverTheLimitIsSentInPartsNotLeftOut() async throws {
        let text = "a long voice memo, 33 bytes long!"
        try write("Voice Memos/long.m4a", text)
        try write("small.txt", "hi")
        let r = await bigClient().backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 2, deleted: 0, failed: []))
        XCTAssertEqual(server.paths, ["Voice Memos/long.m4a", "small.txt"])
        let manifest = try JSONDecoder().decode([BackupEntry].self,
                                                from: try await server.transport.send(HTTPRequest(method: "GET", url: URL(string: "https://nf.example/backup/manifest")!)).body)
        XCTAssertEqual(manifest.first { $0.path == "Voice Memos/long.m4a" }?.sha256, SHA256.hex(Data(text.utf8)))
        XCTAssertEqual(server.openUploads, 0)
        // unchanged: not sent again
        let again = await bigClient().backup(now: now)
        XCTAssertEqual(again.uploaded, 0)
    }

    func testAFailedPartDropsTheUploadAndTriesNextTime() async throws {
        try write("big.bin", String(repeating: "x", count: 25))
        server.maxBody = 3 // every part is refused
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        let r = await BackupClient(api: api, documents: docs, monitor: monitor, maxFileSize: 10, partSize: 4).backup(now: now)
        XCTAssertEqual(r.failed, ["big.bin"])
        XCTAssertEqual(server.openUploads, 0, "the half-sent upload is dropped")
        XCTAssertTrue(server.paths.isEmpty)
    }

    func testABigFileIsRestoredInPieces() async throws {
        let big = Data((0..<23).map { UInt8($0) })
        server.put("Music/set.m4a", big)
        server.put("a.txt", Data("ok".utf8))
        let written = try await bigClient().restore(into: docs)
        XCTAssertEqual(written, 2)
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("Music/set.m4a")), big)
        XCTAssertEqual(server.pieceReads, 6)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: docs.appendingPathComponent("Music").path)
        XCTAssertEqual(leftovers, ["set.m4a"], "no half-written file stays behind")
    }

    func testRestoreSkipsExistingFiles() async throws {
        server.put("Journal/x.md", Data("remote".utf8))
        server.put("Wardrobe/Items/shirt.json", Data("{}".utf8))
        try write("Journal/x.md", "local")
        let target = try makeTempDir(self)
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Journal"), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: target.appendingPathComponent("Journal/x.md"))
        let written = try await client.restore(into: target)
        XCTAssertEqual(written, 1)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Journal/x.md"), encoding: .utf8), "local")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Wardrobe/Items/shirt.json"), encoding: .utf8), "{}")
    }
}
