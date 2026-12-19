import XCTest
@testable import NowfrogCore

/// Records pushes and pulls; can be scripted to throw for a given change kind.
actor FakeAdapter: ServiceAdapter {
    nonisolated let service: ServiceID
    private(set) var pushed: [String] = []
    private(set) var pulls = 0
    var failures: [String: APIError] = [:]

    init(_ service: ServiceID) { self.service = service }

    func fail(_ kind: String, with error: APIError?) { failures[kind] = error }

    func push(_ change: PendingChange) async throws {
        pushed.append(change.kind)
        if let e = failures[change.kind] { throw e }
    }

    func pull() async throws { pulls += 1 }
}

final class SyncTests: XCTestCase {
    func change(_ kind: String, _ service: ServiceID = .bookfrog) -> PendingChange {
        PendingChange(id: UUID(), service: service, kind: kind, payload: Data("{}".utf8), createdAt: Date(), attempts: 0)
    }

    func setup() throws -> (SyncQueue, ConnectionMonitor, FakeAdapter, SyncEngine, URL) {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let queue = SyncQueue(store: store)
        let monitor = ConnectionMonitor(store: store)
        let adapter = FakeAdapter(.bookfrog)
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [adapter], now: { Date(timeIntervalSince1970: 5) })
        return (queue, monitor, adapter, engine, dir)
    }

    func testQueuePersistsAndIsFIFO() async throws {
        let dir = try makeTempDir(self)
        let q = SyncQueue(store: JSONFileStore(directory: dir))
        try await q.enqueue(change("a"))
        try await q.enqueue(change("b"))
        try await q.enqueue(change("x", .tvfrog))
        let reopened = SyncQueue(store: JSONFileStore(directory: dir))
        let kinds = await reopened.pending(for: .bookfrog).map(\.kind)
        XCTAssertEqual(kinds, ["a", "b"])
    }

    func testPushesInOrderThenPulls() async throws {
        let (q, m, a, engine, _) = try setup()
        try await q.enqueue(change("a")); try await q.enqueue(change("b"))
        await engine.sync(.bookfrog)
        let pushed = await a.pushed, pulls = await a.pulls
        XCTAssertEqual(pushed, ["a", "b"])
        XCTAssertEqual(pulls, 1)
        let left = await q.pending(for: .bookfrog)
        XCTAssertTrue(left.isEmpty)
        let s = await m.status(.bookfrog)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.lastSync, Date(timeIntervalSince1970: 5))
    }

    func testRejectedMovesToFailedAndContinues() async throws {
        let (q, m, a, engine, _) = try setup()
        await a.fail("b", with: .rejected(status: 409, message: "dup"))
        for k in ["a", "b", "c"] { try await q.enqueue(change(k)) }
        await engine.sync(.bookfrog)
        let pushed = await a.pushed
        XCTAssertEqual(pushed, ["a", "b", "c"])
        let failed = await q.failed()
        XCTAssertEqual(failed.map(\.change.kind), ["b"])
        XCTAssertEqual(failed.first?.reason, "dup")
        let state = await m.status(.bookfrog).state
        XCTAssertEqual(state, .synced)
    }

    func testUnauthorizedStopsAndKeepsQueue() async throws {
        let (q, m, a, engine, _) = try setup()
        await a.fail("a", with: .unauthorized)
        try await q.enqueue(change("a")); try await q.enqueue(change("b"))
        await engine.sync(.bookfrog)
        let pushed = await a.pushed, pulls = await a.pulls
        XCTAssertEqual(pushed, ["a"])
        XCTAssertEqual(pulls, 0)
        let left = await q.pending(for: .bookfrog)
        XCTAssertEqual(left.map(\.kind), ["a", "b"])
        XCTAssertEqual(left.first?.attempts, 0) // review fix 5: 401 is not an attempt
        let state = await m.status(.bookfrog).state
        XCTAssertEqual(state, .loginExpired)
    }

    func testOfflineStopsAndKeepsQueue() async throws {
        let (q, m, a, engine, _) = try setup()
        await a.fail("a", with: .offline)
        try await q.enqueue(change("a"))
        await engine.sync(.bookfrog)
        let left = await q.pending(for: .bookfrog).count
        XCTAssertEqual(left, 1)
        let state = await m.status(.bookfrog).state
        XCTAssertEqual(state, .offline)
    }

    // An interrupted request (screen closed, refresh cancelled) is not a failure: the change stays queued.
    func testCancellationKeepsTheChangeQueuedAndRecordsNoError() async throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let queue = SyncQueue(store: store)
        let monitor = ConnectionMonitor(store: store)
        struct Cancelled: ServiceAdapter {
            let service = ServiceID.tvfrog
            func push(_ change: PendingChange) async throws { throw CancellationError() }
            func pull() async throws { throw CancellationError() }
        }
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [Cancelled()], now: { Date() })
        try await queue.enqueue(change("a", .tvfrog))
        await engine.sync(.tvfrog)
        let pending = await queue.pending(for: .tvfrog)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.attempts, 0)
        let failed = await queue.failed().count
        XCTAssertEqual(failed, 0)
        let state = await monitor.status(.tvfrog).state
        if case .error = state { XCTFail("cancellation recorded as an error: \(state)") }
    }

    /// Claude's command for a game the phone lacks: a sync already running may have read the server too early.
    func testSyncAfreshWaitsForTheRunningSyncThenSyncsAgain() async throws {
        actor Gate: ServiceAdapter {
            nonisolated let service = ServiceID.halffrog
            private(set) var started = 0
            private(set) var finished = 0
            private var open = false
            func release() { open = true }
            func push(_ change: PendingChange) async throws {}
            func pull() async throws {
                started += 1
                while !open { try await Task.sleep(nanoseconds: 5_000_000) }
                finished += 1
            }
        }
        let store = JSONFileStore(directory: try makeTempDir(self))
        let gate = Gate()
        let engine = SyncEngine(queue: SyncQueue(store: store), monitor: ConnectionMonitor(store: store), adapters: [gate], now: { Date() })
        let running = Task { await engine.sync(.halffrog) }
        while await gate.started == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        await engine.sync(.halffrog) // skipped: one is running
        let skipped = await gate.started
        XCTAssertEqual(skipped, 1)
        let afresh = Task { await engine.syncAfresh(.halffrog) }
        try await Task.sleep(nanoseconds: 30_000_000)
        await gate.release()
        await afresh.value
        await running.value
        let finished = await gate.finished
        XCTAssertEqual(finished, 2)
    }

    func testPullFailureRecorded() async throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let monitor = ConnectionMonitor(store: store)
        struct PullFails: ServiceAdapter {
            let service = ServiceID.tvfrog
            func push(_ change: PendingChange) async throws {}
            func pull() async throws { throw APIError.server(status: 500) }
        }
        let engine = SyncEngine(queue: SyncQueue(store: store), monitor: monitor, adapters: [PullFails()], now: { Date() })
        await engine.sync(.tvfrog)
        let state = await monitor.status(.tvfrog).state
        XCTAssertEqual(state, .error("Server error 500"))
    }

    func testRetryFailedRequeues() async throws {
        let (q, _, a, engine, _) = try setup()
        await a.fail("b", with: .rejected(status: 422, message: "bad"))
        try await q.enqueue(change("b"))
        await engine.sync(.bookfrog)
        let failedID = await q.failed().first!.change.id
        await q.retryFailed(failedID)
        let failed = await q.failed(), pending = await q.pending(for: .bookfrog)
        XCTAssertTrue(failed.isEmpty)
        XCTAssertEqual(pending.map(\.kind), ["b"])
    }
}
