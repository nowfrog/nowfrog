import XCTest
@testable import NowfrogCore

/// Final review fixes (foundations).
final class ReviewFixBackupTests: XCTestCase {
    func make(_ server: FakeBackupServer, docs: URL, allowDeletes: Bool, maxFileSize: Int = 90_000_000) async throws -> (BackupClient, ConnectionMonitor) {
        let monitor = ConnectionMonitor(store: JSONFileStore(directory: try makeTempDir(self)))
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        return (BackupClient(api: api, documents: docs, monitor: monitor, allowDeletes: allowDeletes, maxFileSize: maxFileSize), monitor)
    }

    // Critical: a fresh install (empty Documents) must not wipe the remote backup.
    func testNoDeletesWhenNotAllowed() async throws {
        let server = FakeBackupServer()
        server.put("Journal/a.md", Data("a".utf8))
        let docs = try makeTempDir(self)
        let (client, _) = try await make(server, docs: docs, allowDeletes: false)
        let r = await client.backup(now: Date())
        XCTAssertEqual(r.deleted, 0)
        XCTAssertEqual(server.paths, ["Journal/a.md"])
    }

    // Files over the one-request limit are backed up in parts (they used to be left out), and still end in "synced".
    func testOversizedFilesBackedUpInParts() async throws {
        let server = FakeBackupServer()
        let docs = try makeTempDir(self)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("V"), withIntermediateDirectories: true)
        try Data(count: 50).write(to: docs.appendingPathComponent("V/big.m4a"))
        try Data(count: 5).write(to: docs.appendingPathComponent("V/small.m4a"))
        let (client, monitor) = try await make(server, docs: docs, allowDeletes: true, maxFileSize: 10)
        let r = await client.backup(now: Date())
        XCTAssertEqual(r.uploaded, 2)
        XCTAssertEqual(r.tooLarge, [])
        XCTAssertEqual(server.paths, ["V/big.m4a", "V/small.m4a"])
        XCTAssertEqual(r.failed, [])
        let state = await monitor.status(.nowfrog).state
        XCTAssertEqual(state, .synced)
    }
}

final class ReviewFixQueueTests: XCTestCase {
    // Important 2: a corrupt queue is reported, not silently reset.
    func testCorruptQueueReported() async throws {
        let dir = try makeTempDir(self)
        try Data("{oops".utf8).write(to: dir.appendingPathComponent("queue.json"))
        let q = SyncQueue(store: JSONFileStore(directory: dir))
        let health = await q.health
        XCTAssertEqual(health, .recoveredFromCorruption)
    }

    // Important 2: an unreadable queue is never overwritten.
    func testUnreadableQueueRefusesWrites() async throws {
        let dir = try makeTempDir(self)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("queue.json"), withIntermediateDirectories: true)
        let q = SyncQueue(store: JSONFileStore(directory: dir))
        let health = await q.health
        XCTAssertEqual(health, .unreadable)
        do {
            try await q.enqueue(PendingChange(service: .bookfrog, kind: "a", payload: Data(), createdAt: Date()))
            XCTFail("expected throw")
        } catch {}
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("queue.json").path, isDirectory: &isDir) && isDir.boolValue)
    }
}

/// Adapter whose push suspends, to expose concurrent syncs.
actor SlowAdapter: ServiceAdapter {
    nonisolated let service = ServiceID.bookfrog
    private(set) var pushed: [String] = []
    var error: Error?
    func setError(_ e: Error?) { error = e }
    func push(_ change: PendingChange) async throws {
        pushed.append(change.kind)
        try await Task.sleep(for: .milliseconds(50))
        if let error { throw error }
    }
    func pull() async throws {}
}

final class ReviewFixEngineTests: XCTestCase {
    func setup(_ adapter: ServiceAdapter) throws -> (SyncQueue, ConnectionMonitor, SyncEngine) {
        let store = JSONFileStore(directory: try makeTempDir(self))
        let q = SyncQueue(store: store), m = ConnectionMonitor(store: store)
        return (q, m, SyncEngine(queue: q, monitor: m, adapters: [adapter], now: { Date() }))
    }
    func change(_ k: String) -> PendingChange { PendingChange(service: .bookfrog, kind: k, payload: Data(), createdAt: Date()) }

    // Important 3: a change that keeps failing with server/decoding errors stops blocking after maxAttempts.
    func testRepeatedServerErrorMovesToFailed() async throws {
        let a = SlowAdapter(); await a.setError(APIError.server(status: 500))
        let (q, _, engine) = try setup(a)
        try await q.enqueue(change("x"))
        for _ in 0..<SyncEngine.maxAttempts { await engine.sync(.bookfrog) }
        let failed = await q.failed().map(\.change.kind), pending = await q.pendingCount(for: .bookfrog)
        XCTAssertEqual(failed, ["x"]); XCTAssertEqual(pending, 0)
    }

    // Important 3: a non-API error (bad payload) is a permanent rejection.
    func testNonAPIErrorIsRejected() async throws {
        struct Boom: Error {}
        let a = SlowAdapter(); await a.setError(Boom())
        let (q, _, engine) = try setup(a)
        try await q.enqueue(change("x")); try await q.enqueue(change("y"))
        await engine.sync(.bookfrog)
        let failed = await q.failed().map(\.change.kind)
        XCTAssertEqual(failed, ["x", "y"])
    }

    // Important 4: two overlapping syncs of one service push each change once.
    func testOverlappingSyncsPushOnce() async throws {
        let a = SlowAdapter()
        let (q, _, engine) = try setup(a)
        try await q.enqueue(change("x"))
        async let s1: Void = engine.sync(.bookfrog)
        async let s2: Void = engine.sync(.bookfrog)
        _ = await (s1, s2)
        let pushed = await a.pushed
        XCTAssertEqual(pushed, ["x"])
    }

    // Important 5: while the login is expired, nothing is pushed and attempts are not counted.
    func testLoginExpiredSkipsService() async throws {
        let a = SlowAdapter(); await a.setError(APIError.unauthorized)
        let (q, m, engine) = try setup(a)
        try await q.enqueue(change("x"))
        await engine.sync(.bookfrog)
        await engine.sync(.bookfrog)
        let pushed = await a.pushed, attempts = await q.pending(for: .bookfrog).first?.attempts
        XCTAssertEqual(pushed, ["x"])
        XCTAssertEqual(attempts, 0)
        let state = await m.status(.bookfrog).state
        XCTAssertEqual(state, .loginExpired)
    }
}
