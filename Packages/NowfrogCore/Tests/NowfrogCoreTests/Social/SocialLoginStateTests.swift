import XCTest
@testable import NowfrogCore

/// The keychain in the app: empty until the login stores the Worker's device token.
final class SocialTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var token: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// "BufferBuddy always shows Login expired, even right after logging in" (2026-12-09), reproduced with the real
/// SocialAdapter and SyncEngine against a fake Worker that accepts only the device token.
final class SocialLoginStateTests: XCTestCase {
    static let deviceToken = "bbd1.device.signature" // secrets-ok (test value)

    func make(stateJSON: String = SocialSyncTests.stateJSON)
        throws -> (SocialTokenBox, MockTransport, ConnectionMonitor, SyncEngine) {
        let dir = try makeTempDir(self)
        let files = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let store = SocialStore(mirrors: MirrorStore(store: files), metaStore: files,
                                stagingDirectory: dir.appendingPathComponent("staging"),
                                activityDirectory: dir.appendingPathComponent("Social"), now: { Date() })
        let worker = MockTransport { req in
            guard req.headers["Authorization"] == "Bearer \(Self.deviceToken)" else { return MockTransport.json(401, #"{"error":"Invalid token"}"#) }
            switch req.url.path {
            case "/api/v2/version": return MockTransport.json(200, #"{"api":2}"#)
            case "/api/v2/state": return MockTransport.json(200, stateJSON)
            case "/api/v2/drafts": return MockTransport.json(200, SocialSyncTests.draftsJSON)
            case "/api/v2/activity": return MockTransport.json(200, "[]")
            default: return MockTransport.json(404, "{}")
            }
        }
        let box = SocialTokenBox()
        // Same as SocialStores.currentAPI: no token, no API.
        let adapter = SocialAdapter(store: store, uploader: NoUploads(), api: { [box, worker] in
            guard let token = box.token else { return nil }
            return SocialAPI(client: APIClient(baseURL: URL(string: "https://bb.dev")!, auth: .bearer(token), transport: worker))
        }, pendingChanges: { [] })
        let monitor = ConnectionMonitor(store: files)
        let engine = SyncEngine(queue: SyncQueue(store: files), monitor: monitor, adapters: [adapter], now: { Date() })
        return (box, worker, monitor, engine)
    }

    func testTheSyncBeforeTheFirstLoginNoLongerLocksBufferBuddyAsLoginExpired() async throws {
        let (box, worker, monitor, engine) = try make()

        // App launch before any login: "Sync all" includes BufferBuddy; without a token the adapter reports 401.
        await engine.sync(.bufferbuddy)
        var state = await monitor.status(.bufferbuddy).state
        XCTAssertEqual(state, .loginExpired)
        XCTAssertTrue(worker.requests.isEmpty, "no request reached the Worker: the token was missing, not refused")

        // The login stores a token the Worker accepts. Without clearing the state, the engine never asks the Worker:
        box.token = Self.deviceToken
        await engine.sync(.bufferbuddy)
        state = await monitor.status(.bufferbuddy).state
        XCTAssertEqual(state, .loginExpired, "the old bug: login expired forever")
        XCTAssertTrue(worker.requests.isEmpty)

        // What AppEnvironment.logIn(.bufferbuddy) now does before its sync.
        await monitor.recordLogin(.bufferbuddy)
        await engine.sync(.bufferbuddy)
        let s = await monitor.status(.bufferbuddy)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.health, .good)
        XCTAssertFalse(worker.requests.isEmpty)
        XCTAssertTrue(worker.requests.allSatisfy { $0.headers["Authorization"] == "Bearer \(Self.deviceToken)" })
    }

    func testARefusedTokenStillShowsLoginExpired() async throws {
        let (box, _, monitor, engine) = try make()
        box.token = "bbd1.revoked.device" // secrets-ok (test value)
        await engine.sync(.bufferbuddy)
        let state = await monitor.status(.bufferbuddy).state
        XCTAssertEqual(state, .loginExpired)
    }

    func testAChannelBufferRefusesIsAWarningNotARedStatus() async throws {
        let refused = SocialSyncTests.stateJSON.replacingOccurrences(
            of: #""last_fill":null"#,
            with: #""last_fill":{"at":"2026-12-09T18:42:36.197Z","filled":0,"failed":0,"queue_size":null,"slots":null,"reason":"error","error":"GraphQL error: Actor can not access the specified channels."}"#)
        XCTAssertNotEqual(refused, SocialSyncTests.stateJSON)
        let (box, _, monitor, engine) = try make(stateJSON: refused)
        box.token = Self.deviceToken
        await engine.sync(.bufferbuddy)
        let s = await monitor.status(.bufferbuddy)
        XCTAssertEqual(s.state, .synced)
        XCTAssertEqual(s.health, .good)
        XCTAssertEqual(s.warning, "Buffer: T needs attention")
    }
}

private struct NoUploads: SocialUploader {
    func upload(file: URL, mimeType: String, fileName: String, client: APIClient, version: Int) async throws -> SocialMedia {
        throw APIError.rejected(status: 400, message: "no uploads in this test")
    }
}
