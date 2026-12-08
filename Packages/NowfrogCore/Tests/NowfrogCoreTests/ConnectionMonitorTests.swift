import XCTest
@testable import NowfrogCore

final class ConnectionMonitorTests: XCTestCase {
    func monitor(_ dir: URL) -> ConnectionMonitor { ConnectionMonitor(store: JSONFileStore(directory: dir)) }

    func testDefaultsNeverSynced() async throws {
        let m = monitor(try makeTempDir(self))
        for id in ServiceID.allCases {
            let s = await m.status(id)
            XCTAssertEqual(s.state, .neverSynced, id.rawValue)
            XCTAssertNil(s.lastSync)
        }
    }

    func testSuccessWithPendingShowsPending() async throws {
        let m = monitor(try makeTempDir(self))
        let t = Date(timeIntervalSince1970: 1_000)
        await m.recordSuccess(.bookfrog, at: t, pending: 3)
        var s = await m.status(.bookfrog)
        XCTAssertEqual(s.state, .pending(3))
        await m.recordSuccess(.bookfrog, at: t, pending: 0)
        s = await m.status(.bookfrog)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.lastSync, t)
    }

    func testUnauthorizedShowsLoginExpired() async throws {
        let m = monitor(try makeTempDir(self))
        await m.recordFailure(.smileai, error: .unauthorized, pending: 2)
        let s = await m.status(.smileai)
        XCTAssertEqual(s.state, .loginExpired)
    }

    func testOfflineKeepsLastSync() async throws {
        let m = monitor(try makeTempDir(self))
        let t = Date(timeIntervalSince1970: 2_000)
        await m.recordSuccess(.halffrog, at: t, pending: 0)
        await m.recordFailure(.halffrog, error: .offline, pending: 0)
        let s = await m.status(.halffrog)
        XCTAssertEqual(s.state, .offline)
        XCTAssertEqual(s.lastSync, t)
    }

    func testServerErrorShowsMessage() async throws {
        let m = monitor(try makeTempDir(self))
        await m.recordFailure(.tvfrog, error: .server(status: 502), pending: 1)
        let s = await m.status(.tvfrog)
        XCTAssertEqual(s.state, .error("Server error 502"))
        XCTAssertEqual(s.lastError, "Server error 502")
    }

    func testPersistsAcrossInstances() async throws {
        let dir = try makeTempDir(self)
        await monitor(dir).recordSuccess(.frogshop, at: Date(timeIntervalSince1970: 3_000), pending: 1)
        let s = await monitor(dir).status(.frogshop)
        XCTAssertEqual(s.state, .pending(1))
    }

    func testUpdatesStreamEmitsOnChange() async throws {
        let m = monitor(try makeTempDir(self))
        let stream = await m.updates()
        var it = stream.makeAsyncIterator()
        _ = await it.next() // current snapshot
        await m.recordSuccess(.exploreit, at: Date(timeIntervalSince1970: 1), pending: 0)
        let next = await it.next()
        XCTAssertEqual(next?[.exploreit]?.state, .synced)
    }

    func testCatalogHasEveryService() {
        XCTAssertEqual(Set(ServiceCatalog.all.map(\.id)), Set(ServiceID.allCases))
        XCTAssertEqual(ServiceCatalog.descriptor(.tvfrog).platform, .bluehost)
        XCTAssertEqual(ServiceCatalog.descriptor(.halffrog).platform, .cloudflare)
    }

    func testInMemoryCredentials() async {
        let c = InMemoryCredentialStore()
        await c.setToken("t", for: .halffrog)
        let t1 = await c.token(for: .halffrog)
        XCTAssertEqual(t1, "t")
        await c.setToken(nil, for: .halffrog)
        let t2 = await c.token(for: .halffrog)
        XCTAssertNil(t2)
    }
}

final class ServiceEndpointsTests: XCTestCase {
    func testDecodeIgnoresUnknownKeys() throws {
        let e = try ServiceEndpoints.decode(Data(#"{"halffrog":"https://h.example/","zzz":"https://z/"}"#.utf8))
        XCTAssertEqual(e.url(.halffrog)?.absoluteString, "https://h.example/")
        XCTAssertNil(e.url(.tvfrog))
        XCTAssertEqual(e.urls.count, 1)
    }
}
