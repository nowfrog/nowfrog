import XCTest
@testable import NowfrogCore

/// An adapter whose pull works and that reports a non-blocking warning (BufferBuddy: a Buffer channel needs attention).
actor LoginWarningAdapter: ServiceAdapter {
    nonisolated let service: ServiceID
    private(set) var pulls = 0
    var note: String?

    init(_ service: ServiceID, warning: String?) {
        self.service = service
        self.note = warning
    }

    func push(_ change: PendingChange) async throws {}
    func pull() async throws { pulls += 1 }
    func warning() async -> String? { note }
}

final class ConnectionLoginAndWarningTests: XCTestCase {
    func make(warning: String?) throws -> (ConnectionMonitor, LoginWarningAdapter, SyncEngine) {
        let store = JSONFileStore(directory: try makeTempDir(self))
        let monitor = ConnectionMonitor(store: store)
        let adapter = LoginWarningAdapter(.bufferbuddy, warning: warning)
        let engine = SyncEngine(queue: SyncQueue(store: store), monitor: monitor, adapters: [adapter], now: { Date(timeIntervalSince1970: 9) })
        return (monitor, adapter, engine)
    }

    // The red BufferBuddy dot: a sync before the first login (no token) records "login expired", and the engine then
    // skips the service until the login clears that state. BufferBuddy's login never cleared it.
    func testALoginClearsLoginExpiredSoTheNextSyncRuns() async throws {
        let (monitor, adapter, engine) = try make(warning: nil)
        await monitor.recordFailure(.bufferbuddy, error: .unauthorized, pending: 0)
        await engine.sync(.bufferbuddy)
        var pulls = await adapter.pulls
        XCTAssertEqual(pulls, 0, "a login-expired service is skipped until the user logs in")

        await monitor.recordLogin(.bufferbuddy)
        let afterLogin = await monitor.status(.bufferbuddy).state
        XCTAssertNotEqual(afterLogin, .loginExpired)
        await engine.sync(.bufferbuddy)
        pulls = await adapter.pulls
        XCTAssertEqual(pulls, 1)
        let s = await monitor.status(.bufferbuddy)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.health, .good)
    }

    func testRecordLoginKeepsOtherStates() async throws {
        let (monitor, _, _) = try make(warning: nil)
        await monitor.recordSuccess(.bufferbuddy, at: Date(timeIntervalSince1970: 1), pending: 2)
        await monitor.recordLogin(.bufferbuddy)
        let s = await monitor.status(.bufferbuddy)
        XCTAssertEqual(s.state, .pending(2))
        XCTAssertEqual(s.lastSync, Date(timeIntervalSince1970: 1))
    }

    // The server answers but some Buffer channels need attention: green, with the warning in the line.
    func testAWarningKeepsTheConnectionGreen() async throws {
        let (monitor, _, engine) = try make(warning: "Buffer: 1 channel needs attention")
        await engine.sync(.bufferbuddy)
        let s = await monitor.status(.bufferbuddy)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.warning, "Buffer: 1 channel needs attention")
        XCTAssertEqual(s.health, .good)
        XCTAssertEqual(s.summary(now: Date(timeIntervalSince1970: 10)), "Synced · just now · Buffer: 1 channel needs attention")
    }

    func testAFailureOrACleanSyncDropsTheWarning() async throws {
        let (monitor, _, _) = try make(warning: nil)
        await monitor.recordSuccess(.bufferbuddy, at: Date(), pending: 0, warning: "w")
        await monitor.recordFailure(.bufferbuddy, error: .offline, pending: 0)
        var s = await monitor.status(.bufferbuddy)
        XCTAssertNil(s.warning)
        await monitor.recordSuccess(.bufferbuddy, at: Date(), pending: 0, warning: "w")
        await monitor.recordSuccess(.bufferbuddy, at: Date(), pending: 0)
        s = await monitor.status(.bufferbuddy)
        XCTAssertNil(s.warning)
    }

    // Older connections.json files have no warning key.
    func testOldStatusFilesStillDecode() throws {
        let json = #"{"state":{"synced":{}},"lastSync":5}"#
        let s = try JSONDecoder().decode(ConnectionStatus.self, from: Data(json.utf8))
        XCTAssertEqual(s.state, .synced)
        XCTAssertNil(s.warning)
    }

    // Adapters that know nothing about warnings keep working (default: none).
    func testAdaptersWithoutWarningsReportNone() async {
        struct Plain: ServiceAdapter {
            let service = ServiceID.tvfrog
            func push(_ change: PendingChange) async throws {}
            func pull() async throws {}
        }
        let w = await Plain().warning()
        XCTAssertNil(w)
    }
}
