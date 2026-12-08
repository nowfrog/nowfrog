import XCTest
@testable import NowfrogCore

/// In-memory copy of the nowfrog Worker backup API (worker/src/backup.ts).
final class FakeBackupServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    var failUploadsOf: Set<String> = []

    var paths: [String] { lock.withLock { files.keys.sorted() } }
    func put(_ path: String, _ data: Data) { lock.withLock { files[path] = data } }

    lazy var transport = MockTransport { [unowned self] req in try self.handle(req) }

    private func handle(_ req: HTTPRequest) throws -> HTTPResponse {
        let s = req.url.absoluteString
        let prefix = "https://nf.example/backup/files/"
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
            return HTTPResponse(status: 200, headers: [:], body: d)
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
