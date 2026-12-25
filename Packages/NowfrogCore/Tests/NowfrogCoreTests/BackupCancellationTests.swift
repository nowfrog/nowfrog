import XCTest
@testable import NowfrogCore

/// A backup stopped on the way (nowfrog went to the background, the request was cancelled underneath, the user
/// cancelled) is an interruption: never a server error ("Unexpected answer: CancellationError()"), never a failed file.
final class BackupCancellationTests: XCTestCase {
    var server: FakeBackupServer!
    var docs: URL!
    var monitor: ConnectionMonitor!
    let now = Date(timeIntervalSince1970: 7_000)

    override func setUp() async throws {
        server = FakeBackupServer()
        docs = try makeTempDir(self)
        monitor = ConnectionMonitor(store: JSONFileStore(directory: try makeTempDir(self)))
    }

    func write(_ path: String, _ text: String) throws {
        let url = docs.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func client(_ transport: HTTPTransport, maxFileSize: Int = 90_000_000, partSize: Int = 32 << 20) -> BackupClient {
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: transport)
        return BackupClient(api: api, documents: docs, monitor: monitor, maxFileSize: maxFileSize, partSize: partSize)
    }

    func assertNoErrorRecorded(file: StaticString = #filePath, line: UInt = #line) async {
        let s = await monitor.status(.nowfrog)
        XCTAssertNil(s.lastError, file: file, line: line)
        if case .error = s.state { XCTFail("recorded as an error: \(s.state)", file: file, line: line) }
    }

    /// The device report: a big file goes in parts, nowfrog leaves the foreground between two parts.
    func testStoppedBetweenThePartsOfABigFileIsAnInterruption() async throws {
        try write("Voice Memos/long.m4a", String(repeating: "x", count: 25))
        server.maxBody = 10
        let server = self.server!
        let c = client(server.transport, maxFileSize: 10, partSize: 4)
        let r = await c.backup(now: now) { server.transport.requests.contains { $0.url.query?.contains("part=1") == true } }
        XCTAssertTrue(r.interrupted)
        XCTAssertEqual(r.failed, [])
        XCTAssertEqual(server.openUploads, 0, "the half-sent upload is dropped")
        await assertNoErrorRecorded()
        // and the next backup sends it
        let again = await c.backup(now: now)
        XCTAssertEqual(again, BackupReport(uploaded: 1, deleted: 0, failed: []))
    }

    /// URLSessionTransport answers a URLSession task cancelled underneath (not by this Swift task) with CancellationError.
    func testARequestCancelledUnderneathIsAnInterruption() async throws {
        try write("A/1.txt", "1")
        try write("B/2.txt", "2")
        let server = self.server!
        let transport = MockTransport { req in
            if req.method == "PUT", req.url.path.hasSuffix("B/2.txt") { throw CancellationError() }
            return try server.transport.handler(req)
        }
        let r = await client(transport).backup(now: now)
        XCTAssertTrue(r.interrupted)
        XCTAssertEqual(r.failed, [])
        await assertNoErrorRecorded()
    }

    /// Once stopping, what the network says next is the stop's doing (iOS cuts the connections of an app it suspends).
    func testAnErrorWhileStoppingIsAnInterruption() async throws {
        try write("A/1.txt", "1")
        let stop = StopFlag()
        let server = self.server!
        let transport = MockTransport { req in
            if req.method == "PUT" {
                stop.isOn = true
                throw APIError.offline
            }
            return try server.transport.handler(req)
        }
        let r = await client(transport).backup(now: now) { stop.isOn }
        XCTAssertTrue(r.interrupted)
        XCTAssertEqual(r.failed, [])
        let s = await monitor.status(.nowfrog)
        XCTAssertEqual(s.state, .neverSynced, "nothing recorded: neither offline nor an error")
    }

    /// A real server answer is still an error.
    func testAServerErrorIsStillAnError() async throws {
        try write("A/1.txt", "1")
        server.failUploadsOf = ["A/1.txt"]
        let r = await client(server.transport).backup(now: now)
        XCTAssertFalse(r.interrupted)
        XCTAssertEqual(r.failed, ["A/1.txt"])
        let s = await monitor.status(.nowfrog)
        XCTAssertEqual(s.state, .error("Server error 500"))
    }

    func testCancellationIsNeverWrappedAsAnUnexpectedAnswer() {
        XCTAssertNil(BackupClient.failure(CancellationError()))
        XCTAssertEqual(BackupClient.failure(APIError.offline), .offline)
        guard case .decoding? = BackupClient.failure(CocoaError(.fileReadNoPermission)) else { return XCTFail("not an answer") }
    }

    // MARK: Progress

    func testReportsProgressThroughEveryPhase() async throws {
        try write("Music/a.m4a", "aaaa")
        try write("Journal/b.md", "bb")
        server.put("gone.txt", Data("x".utf8))
        let seen = ProgressLog()
        let r = await client(server.transport).backup(now: now, progress: { seen.add($0) })
        XCTAssertEqual(r, BackupReport(uploaded: 2, deleted: 1, failed: []))
        let all = seen.all
        XCTAssertEqual(all.first?.phase, .preparing)
        XCTAssertTrue(all.contains { $0.phase == .uploading && $0.section == "Music" })
        XCTAssertTrue(all.contains { $0.phase == .uploading && $0.section == "Journal" })
        XCTAssertEqual(all.last?.phase, .finishing)
        XCTAssertEqual(all.last?.bytesSent, 6)
        XCTAssertEqual(all.last?.bytesTotal, 6)
        XCTAssertEqual(all.last?.filesDone, 2)
        XCTAssertEqual(all.last?.filesTotal, 2)
        XCTAssertFalse(all.contains { ($0.section ?? "").contains("a.m4a") }, "never a file name")
    }

    func testBigFilesReportEachPart() async throws {
        try write("Voice Memos/long.m4a", String(repeating: "x", count: 25))
        server.maxBody = 10
        let seen = ProgressLog()
        _ = await client(server.transport, maxFileSize: 10, partSize: 4).backup(now: now, progress: { seen.add($0) })
        let sent = seen.all.filter { $0.phase == .uploading }.map(\.bytesSent)
        XCTAssertEqual(Array(Set(sent)).sorted(), [0, 4, 8, 12, 16, 20, 24, 25])
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [BackupProgress] = []
    func add(_ p: BackupProgress) { lock.withLock { items.append(p) } }
    var all: [BackupProgress] { lock.withLock { items } }
}
