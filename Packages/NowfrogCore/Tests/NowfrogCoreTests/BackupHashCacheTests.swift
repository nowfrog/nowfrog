import XCTest
@testable import NowfrogCore

/// Answers "stop?": yes from the question after the `after`-th on, or only to that one (`once`: nowfrog was in the
/// background for a moment).
final class StopAfter: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    private let after: Int
    private let once: Bool
    init(_ after: Int, once: Bool = false) { self.after = after; self.once = once }
    func ask() -> Bool { lock.withLock { asked += 1; return once ? asked == after + 1 : asked > after } }
}

final class BackupHashCacheTests: XCTestCase {
    var docs: URL!
    var file: URL!

    override func setUp() async throws {
        docs = try makeTempDir(self)
        file = try makeTempDir(self).appendingPathComponent("state/backup-hashes.json")
    }

    private func url(_ path: String) -> URL { docs.appendingPathComponent(path) }

    private func put(_ path: String, _ text: String, modified: TimeInterval? = nil) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url(path).path)
        }
    }

    private func scan() throws -> (entries: [BackupEntry], hashed: Int) {
        let cache = BackupHashCache(file: file)
        let e = try BackupPlanner.scan(documents: docs, cache: cache)
        return (e, cache.filesHashed)
    }

    func testUnchangedFilesAreNotReadAgain() throws {
        try put("a/1.txt", "one")
        try put("a/2.txt", "two")
        try put("b.txt", "three")
        let first = try scan()
        XCTAssertEqual(first.hashed, 3)
        let second = try scan()
        XCTAssertEqual(second.hashed, 0)
        XCTAssertEqual(second.entries, first.entries)
        XCTAssertEqual(second.entries, try BackupPlanner.scan(documents: docs))
    }

    func testSizeOrDateChangeReadsTheFileAgain() throws {
        try put("a", "one", modified: 1000)
        try put("b", "two", modified: 1000)
        try put("c", "six", modified: 1000)
        _ = try scan()
        try put("a", "ONE", modified: 2000) // same size, other date
        try put("b", "two!", modified: 1000) // same date, other size
        let r = try scan()
        XCTAssertEqual(r.hashed, 2)
        XCTAssertEqual(r.entries, try BackupPlanner.scan(documents: docs))
    }

    func testVanishedFilesArePruned() throws {
        try put("a", "one")
        try put("b", "two")
        _ = try scan()
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"b\""))
        try FileManager.default.removeItem(at: url("b"))
        XCTAssertEqual(try scan().entries.map(\.path), ["a"])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("\"b\""))
    }

    func testDamagedCacheIsIgnored() throws {
        try put("a", "one")
        let plain = try BackupPlanner.scan(documents: docs)
        _ = try scan()
        for bad in ["", "{oops", "[]", #"{"version":99,"files":{}}"#] {
            try Data(bad.utf8).write(to: file)
            let r = try scan()
            XCTAssertEqual(r.entries, plain)
            XCTAssertEqual(r.hashed, 1)
            XCTAssertEqual(try scan().hashed, 0)
        }
    }

    func testInterruptedScanGoesOnFromThere() throws {
        for i in 0..<10 { try put("f\(i)", "text \(i)") }
        var checks = 0
        let cache = BackupHashCache(file: file)
        XCTAssertThrowsError(try BackupPlanner.scan(documents: docs, cache: cache) {
            checks += 1
            if checks > 12 { throw CancellationError() }
        })
        let done = cache.filesHashed
        XCTAssertGreaterThan(done, 0)
        XCTAssertLessThan(done, 10)
        let r = try scan()
        XCTAssertEqual(r.hashed, 10 - done)
        XCTAssertEqual(r.entries, try BackupPlanner.scan(documents: docs))
    }

    func testContentsAlwaysCarryTheirOwnHash() throws {
        try put("a", "one", modified: 1000)
        let cache = BackupHashCache(file: nil)
        _ = try BackupPlanner.scan(documents: docs, cache: cache)
        XCTAssertEqual(try cache.contents("a", at: url("a")).sha256, SHA256.hex(Data("one".utf8)))
        try put("a", "ONE", modified: 2000)
        let r = try cache.contents("a", at: url("a"))
        XCTAssertEqual(r.sha256, SHA256.hex(r.data))
        XCTAssertEqual(r.data, Data("ONE".utf8))
    }
}

/// A backup stopped halfway: nothing is lost on the server, and the next one finishes the job.
final class BackupInterruptionTests: XCTestCase {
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
        client = BackupClient(api: api, documents: docs, monitor: monitor,
                              hashCache: try makeTempDir(self).appendingPathComponent("hashes.json"))
        for i in 0..<6 { try Data("file \(i)".utf8).write(to: docs.appendingPathComponent("f\(i)")) }
    }

    private func count(_ method: String) -> Int { server.transport.requests.filter { $0.method == method }.count }

    /// An incomplete local list would make every file not seen yet look deleted.
    func testInterruptedScanDeletesNothing() async throws {
        _ = await client.backup(now: now)
        server.put("gone", Data("deleted on the phone".utf8))
        let before = server.paths
        // the scan asks once per file (nothing is read: unchanged)
        for after in 0..<6 {
            for once in [true, false] {
                let stop = StopAfter(after, once: once)
                let r = await client.backup(now: now.addingTimeInterval(60)) { stop.ask() }
                XCTAssertEqual(r, BackupReport(uploaded: 0, deleted: 0, failed: [], interrupted: true), "after \(after)")
                XCTAssertEqual(server.paths, before)
            }
        }
        // stopped once the scan is complete, before the deletes
        let stop = StopAfter(6)
        let late = await client.backup(now: now.addingTimeInterval(60)) { stop.ask() }
        XCTAssertEqual(late, BackupReport(uploaded: 0, deleted: 0, failed: [], interrupted: true))
        XCTAssertEqual(server.paths, before)
        XCTAssertEqual(count("DELETE"), 0)
        let s = await monitor.status(.nowfrog)
        XCTAssertEqual(s.lastSync, now) // the interrupted ones do not count as backups, nor as errors
        XCTAssertEqual(s.state, .synced)
        let r = await client.backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 0, deleted: 1, failed: []))
    }

    func testStoppedBetweenUploadsGoesOnNextTime() async throws {
        server.put("gone", Data("x".utf8))
        // stops once two files are up: the scan is complete, the rest of the uploads and the deletes wait
        let server = self.server!
        let r1 = await client.backup(now: now) { server.transport.requests.filter { $0.method == "PUT" }.count >= 2 }
        XCTAssertEqual(r1, BackupReport(uploaded: 2, deleted: 0, failed: [], interrupted: true))
        XCTAssertEqual(server.paths, ["f0", "f1", "gone"])
        let r2 = await client.backup(now: now)
        XCTAssertEqual(r2, BackupReport(uploaded: 4, deleted: 1, failed: []))
        XCTAssertEqual(server.paths, ["f0", "f1", "f2", "f3", "f4", "f5"])
        XCTAssertEqual(count("PUT"), 6)
    }

    func testCancelledTaskIsInterrupted() async throws {
        _ = await client.backup(now: now)
        server.put("gone", Data("x".utf8))
        let client = self.client!, now = self.now
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await client.backup(now: now)
        }
        task.cancel()
        let r = await task.value
        XCTAssertEqual(r, BackupReport(uploaded: 0, deleted: 0, failed: [], interrupted: true))
        XCTAssertEqual(count("DELETE"), 0)
    }

    /// The server refuses bytes that do not match their hash: a file written between the scan and its upload still goes.
    func testFileChangedAfterTheScanIsUploadedWithItsOwnHash() async throws {
        let docs = self.docs!, server = self.server!
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: MockTransport { req in
            if req.url.absoluteString.hasSuffix("backup/manifest") {
                let f = docs.appendingPathComponent("f3")
                try Data("FILE 3".utf8).write(to: f)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5000)], ofItemAtPath: f.path)
            }
            return try server.transport.handler(req)
        })
        let r = await BackupClient(api: api, documents: docs, monitor: monitor).backup(now: now)
        XCTAssertEqual(r, BackupReport(uploaded: 6, deleted: 0, failed: []))
    }

    /// A remembered hash that turned out wrong is refused by the server, then computed again: never stuck.
    func testRefusedHashIsForgotten() async throws {
        let cacheURL = try makeTempDir(self).appendingPathComponent("hashes.json")
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        let client = BackupClient(api: api, documents: docs, monitor: monitor, hashCache: cacheURL)
        let cache = BackupHashCache(file: cacheURL)
        cache.store("f0", BackupHashCache.Stamp(docs.appendingPathComponent("f0"))!, String(repeating: "0", count: 64))
        cache.save()
        let r1 = await client.backup(now: now)
        XCTAssertEqual(r1.failed, ["f0"])
        let r2 = await client.backup(now: now)
        XCTAssertEqual(r2, BackupReport(uploaded: 1, deleted: 0, failed: []))
    }
}
