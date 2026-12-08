import XCTest
@testable import NowfrogCore

final class ConnectionSummaryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 100_000)

    func s(_ state: ConnectionState, ago: TimeInterval? = nil) -> ConnectionStatus {
        ConnectionStatus(state: state, lastSync: ago.map { now.addingTimeInterval(-$0) })
    }

    func testSummaries() {
        XCTAssertEqual(s(.neverSynced).summary(now: now), "Not connected")
        XCTAssertEqual(s(.synced, ago: 20).summary(now: now), "Synced · just now")
        XCTAssertEqual(s(.synced, ago: 120).summary(now: now), "Synced · 2 min ago")
        XCTAssertEqual(s(.synced, ago: 3 * 3600).summary(now: now), "Synced · 3 h ago")
        XCTAssertEqual(s(.synced, ago: 2 * 86_400).summary(now: now), "Synced · 2 d ago")
        XCTAssertEqual(s(.pending(3)).summary(now: now), "3 pending")
        XCTAssertEqual(s(.pending(1)).summary(now: now), "1 pending")
        XCTAssertEqual(s(.loginExpired).summary(now: now), "Login expired · tap to fix")
        XCTAssertEqual(s(.offline, ago: 120).summary(now: now), "Offline · last sync 2 min ago")
        XCTAssertEqual(s(.offline).summary(now: now), "Offline")
        XCTAssertEqual(s(.error("Server error 502")).summary(now: now), "Error: Server error 502")
    }

    func testHealth() {
        XCTAssertEqual(s(.synced).health, .good)
        XCTAssertEqual(s(.pending(2)).health, .busy)
        XCTAssertEqual(s(.offline).health, .busy)
        XCTAssertEqual(s(.neverSynced).health, .idle)
        XCTAssertEqual(s(.loginExpired).health, .bad)
        XCTAssertEqual(s(.error("x")).health, .bad)
    }
}

final class FolderUsageTests: XCTestCase {
    func testCountsNestedFiles() throws {
        let dir = try makeTempDir(self)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try Data(count: 10).write(to: dir.appendingPathComponent("a/x"))
        try Data(count: 5).write(to: dir.appendingPathComponent("a/b/y"))
        XCTAssertEqual(FolderUsage.bytes(in: dir), 15)
        XCTAssertEqual(FolderUsage.bytes(in: dir.appendingPathComponent("missing")), 0)
    }

    func testFormat() {
        XCTAssertEqual(FolderUsage.format(0), "0 KB")
        XCTAssertEqual(FolderUsage.format(1_500), "2 KB")
        XCTAssertEqual(FolderUsage.format(2_400_000), "2.4 MB")
        XCTAssertEqual(FolderUsage.format(3_100_000_000), "3.1 GB")
    }
}

final class NowfrogAccountTests: XCTestCase {
    func testLoginSendsPasswordAndReturnsToken() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"token":"abc.def","expiresAt":"2027-03-08T10:00:00.000Z"}"#) } // secrets-ok: fake token
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .none, transport: t)
        let session = try await NowfrogAccount.login(api: api, password: "pw")
        XCTAssertEqual(session.token, "abc.def")
        XCTAssertEqual(t.requests.first?.url.absoluteString, "https://nf.example/auth/login")
        XCTAssertEqual(t.requests.first?.method, "POST")
        XCTAssertEqual(String(data: t.requests.first!.body!, encoding: .utf8), #"{"password":"pw"}"#)
    }

    func testWrongPasswordIsUnauthorized() async {
        let t = MockTransport { _ in MockTransport.json(401, #"{"error":"Wrong password"}"#) }
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .none, transport: t)
        do {
            _ = try await NowfrogAccount.login(api: api, password: "x")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }
}
