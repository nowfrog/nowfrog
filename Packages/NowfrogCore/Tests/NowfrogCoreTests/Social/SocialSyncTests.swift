import XCTest
@testable import NowfrogCore

private final class FakeUploader: SocialUploader, @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }

    func upload(file: URL, mimeType: String, fileName: String, client: APIClient, version: Int) async throws -> SocialMedia {
        lock.withLock { _count += 1 }
        return SocialMedia(url: "https://bb.dev/media/uploads/\(fileName)", type: mimeType.hasPrefix("video") ? .video : .image)
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

private func html() -> HTTPResponse {
    HTTPResponse(status: 200, headers: ["Content-Type": "text/html;charset=utf-8"], body: Data("<!DOCTYPE html><html></html>".utf8))
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class SocialSyncTests: XCTestCase {
    func makeStore() throws -> (SocialStore, URL) {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let store = SocialStore(mirrors: MirrorStore(store: state), metaStore: state,
                                stagingDirectory: dir.appendingPathComponent("staging"),
                                activityDirectory: dir.appendingPathComponent("Social"), now: { t0 })
        return (store, dir)
    }

    static func api(_ t: MockTransport) -> SocialAPI {
        SocialAPI(client: APIClient(baseURL: URL(string: "https://bb.dev")!, auth: .bearer("tok"), transport: t))
    }

    static let stateJSON = #"""
    {"api":2,"organization_id":"o","active_channel_id":"tt","daily_cron_enabled":false,"cron_hour_utc":8,"last_fill_at":null,
     "plan":{"name":"free","max_channels":3,"max_queue_per_channel":10},"organizations":[],
     "channels":[{"id":"tt","service":"tiktok","name":"t","display_name":"T","avatar":null,"channel_type":"profile","descriptor":null,
       "label":null,"kind":null,"scheduling_type":"automatic","scheduling_type_override":null,"filler_enabled":true,"max_queue":10,
       "is_queue_paused":false,"is_disconnected":false,"retired_at":null,"missing_since":null,"last_synced_at":null,"last_fill":null,
       "counts":{"pending":0,"failed":0,"queued":1,"sending":0,"published":0,"overdue":0,"archive":1,"total":1}}]}
    """#

    static let draftsJSON = #"""
    {"drafts":[{"id":7,"client_id":null,"text":"Sent one","channel_id":"tt","channel_name":"T","channel_service":"tiktok","tags":[],
      "media":[],"scheduled_at":"2027-01-01T09:00:00.000Z","platform_metadata":{},"created_at":"2026-12-30T09:00:00.000Z",
      "updated_at":null,"posted_at":"2026-12-31T09:00:00.000Z","published_at":null,"buffer_post_id":"b","status":"queued",
      "last_error":null,"attempts":0}],"total":1,"page":1,"limit":500,"total_pages":1}
    """#

    func v2Transport() -> MockTransport {
        MockTransport { req in
            switch req.url.path {
            case "/api/v2/version": return MockTransport.json(200, #"{"api":2}"#)
            case "/api/v2/state": return MockTransport.json(200, Self.stateJSON)
            case "/api/v2/drafts": return MockTransport.json(200, Self.draftsJSON)
            case "/api/v2/activity": return MockTransport.json(200, #"[{"id":1,"action":"Queued","details":"x","created_at":"2026-12-31T09:00:00.000Z","channel_id":"tt","draft_id":7}]"#)
            default: return MockTransport.json(201, "{}")
            }
        }
    }

    func testPullStoresOfflineCopyAndWritesActivity() async throws {
        let (store, dir) = try makeStore()
        let t = v2Transport()
        let adapter = SocialAdapter(store: store, uploader: FakeUploader(), api: { [t] in Self.api(t) }, pendingChanges: { [] })
        try await adapter.pull()
        let snap = await store.snapshot()
        XCTAssertEqual(snap.state.channels.map(\.id), ["tt"])
        XCTAssertEqual(snap.drafts.map(\.serverId), [7])
        let log = await store.log()
        XCTAssertEqual(log.first?.draftId, 7)
        let events = try ActivityLog(directory: dir.appendingPathComponent("Social")).read().events
        XCTAssertEqual(events.map(\.kind), [.queued, .published])
        let recent = await store.activity()
        XCTAssertEqual(recent.map(\.kind), [.published, .queued])

        // A second store over the same files reads the copy offline, and activity is not written twice.
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let again = SocialStore(mirrors: MirrorStore(store: state), metaStore: state, stagingDirectory: dir.appendingPathComponent("staging"),
                                activityDirectory: dir.appendingPathComponent("Social"), now: { t0 })
        await again.load()
        let offline = await again.snapshot()
        XCTAssertEqual(offline.drafts.count, 1)
        let adapter2 = SocialAdapter(store: again, uploader: FakeUploader(), api: { [t] in Self.api(t) }, pendingChanges: { [] })
        try await adapter2.pull()
        XCTAssertEqual(try ActivityLog(directory: dir.appendingPathComponent("Social")).read().events.count, 2)
    }

    func testCreateUploadsStagedMediaOnceAndSendsClientId() async throws {
        let (store, dir) = try makeStore()
        await store.load()
        let src = dir.appendingPathComponent("pick.mp4")
        try Data([0, 1]).write(to: src)
        let staged = try await store.stage(file: src, type: .video, mimeType: "video/mp4")
        let input = SocialDraftInput(clientId: "6f1c2a1e-1111-4222-8333-944455556666", text: "Hi", channelId: "tt",
                                     media: [.local(staged)], scheduledAt: Date(timeIntervalSince1970: 1_900_000_000))
        let change = try await store.record(.create(input))
        let shown = await store.snapshot()
        XCTAssertEqual(shown.drafts.first?.localMedia, [staged])

        let uploader = FakeUploader()
        let attempts = AttemptCounter()
        let t = MockTransport { req in
            if req.url.path == "/api/v2/version" { return MockTransport.json(200, #"{"api":2}"#) }
            // The first attempt times out after the upload: the retry must not upload again.
            if attempts.next() == 1 { throw APIError.offline }
            return MockTransport.json(201, "{}")
        }
        let adapter = SocialAdapter(store: store, uploader: uploader, api: { [t] in Self.api(t) }, pendingChanges: { [] })
        do { try await adapter.push(change); XCTFail("expected offline") } catch {}
        try await adapter.push(change)
        XCTAssertEqual(uploader.count, 1)
        let post = try XCTUnwrap(t.requests.last)
        XCTAssertEqual(post.url.path, "/api/v2/drafts")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: post.body ?? Data()) as? [String: Any])
        XCTAssertEqual(body["client_id"] as? String, input.clientId)
        XCTAssertEqual(body["scheduled_at"] as? String, "2030-03-17T17:46:40.000Z")
        let media = try XCTUnwrap(body["media"] as? [[String: Any]])
        XCTAssertEqual(media.first?["url"] as? String, "https://bb.dev/media/uploads/\(staged.fileName)")

        // Once the server has it and the queue is empty, the staged file goes away.
        await store.setPending([])
        await store.cleanupStaging()
        let stagedURL = await store.stagedURL(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedURL.path))
    }

    func testFirstVersionFallbacks() async throws {
        let (store, _) = try makeStore()
        await store.load()
        let t = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/v2/version"): return html() // the old Worker's static-site fallback
            case ("POST", "/api/drafts"): return MockTransport.json(200, #"{"id":42,"text":"Hi"}"#)
            default: return MockTransport.json(200, #"{"success":true}"#)
            }
        }
        let adapter = SocialAdapter(store: store, uploader: FakeUploader(), api: { [t] in Self.api(t) }, pendingChanges: { [] })
        let create = try await store.record(.create(SocialDraftInput(clientId: "abcdefgh-1", text: "Hi", channelId: "tt", tags: ["a", "b"])))
        try await adapter.push(create)
        let resolved = await store.resolve("c-abcdefgh-1")
        XCTAssertEqual(resolved, "42")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: t.requests.last?.body ?? Data()) as? [String: Any])
        XCTAssertEqual(body["tags"] as? String, "a,b")

        let edit = try await store.record(.update(ref: "c-abcdefgh-1", patch: SocialDraftPatch(text: "Hey")))
        try await adapter.push(edit)
        XCTAssertEqual(t.requests.last?.method, "PUT")
        XCTAssertEqual(t.requests.last?.url.path, "/api/drafts/42")

        // Never the old Clear Archive (it deletes unsent drafts).
        let clear = try await store.record(.clearArchive(channelId: nil))
        do {
            try await adapter.push(clear)
            XCTFail("expected a refusal")
        } catch APIError.rejected(let status, let message) {
            XCTAssertEqual(status, 400)
            XCTAssertTrue(message.contains("BufferBuddy 2"))
        }
        XCTAssertFalse(t.requests.contains { $0.url.path == "/api/drafts/clear-archive" })
    }

    func testLoginPageMeansLoggedOutAndLoginFallsBack() async throws {
        let t = MockTransport { req in
            switch req.url.path {
            case "/api/v2/state": return html()
            case "/api/v2/auth/device": return html()
            case "/api/login": return MockTransport.json(200, #"{"token":"legacy"}"#) // secrets-ok
            default: return MockTransport.json(404, "{}")
            }
        }
        do {
            _ = try await Self.api(t).state(version: 2)
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
        let client = APIClient(baseURL: URL(string: "https://bb.dev")!, auth: .none, transport: t)
        let token = try await SocialAPI.login(client: client, password: "pw", deviceName: "iPhone")
        XCTAssertEqual(token, "legacy")
    }

    func testV2LoginReturnsDeviceToken() async throws {
        let t = MockTransport { req in
            if req.url.path == "/api/v2/auth/device" { return MockTransport.json(200, #"{"token":"bbd1.x.y","device_id":"x","api":2}"#) } // secrets-ok
            return MockTransport.json(404, "{}")
        }
        let client = APIClient(baseURL: URL(string: "https://bb.dev")!, auth: .none, transport: t)
        let token = try await SocialAPI.login(client: client, password: "pw", deviceName: "iPhone")
        XCTAssertEqual(token, "bbd1.x.y")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: t.requests[0].body ?? Data()) as? [String: Any])
        XCTAssertEqual(body["device_name"] as? String, "iPhone")
    }

    func testOptimisticViewKeepsPendingChangesAcrossPull() async throws {
        let (store, _) = try makeStore()
        let change = try await store.record(.create(SocialDraftInput(clientId: "c1-local-x", text: "Offline", channelId: "tt")))
        let t = v2Transport()
        let adapter = SocialAdapter(store: store, uploader: FakeUploader(), api: { [t] in Self.api(t) },
                                    pendingChanges: { [change] })
        try await adapter.pull()
        let refs = await store.snapshot().drafts.map(\.ref)
        XCTAssertEqual(Set(refs), ["7", "c-c1-local-x"])
    }
}
