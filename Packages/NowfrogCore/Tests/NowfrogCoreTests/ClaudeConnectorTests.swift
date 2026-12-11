import XCTest
@testable import NowfrogCore

final class ClaudeConnectorTests: XCTestCase {
    func testConnectorURLIsTheWorkerMCPPath() {
        XCTAssertEqual(ClaudeConnector.connectorURL(base: URL(string: "https://w.example")!).absoluteString, "https://w.example/mcp")
        XCTAssertEqual(ClaudeConnector.connectorURL(base: URL(string: "https://w.example/")!).absoluteString, "https://w.example/mcp")
    }

    func testSharePayloadTakesHTTPSServicesWithATokenOnly() throws {
        let urls: [ServiceID: URL] = [
            .tvfrog: URL(string: "https://tv.example/tvfrog/")!,
            .bookfrog: URL(string: "http://plain.example/")!,
            .frogshop: URL(string: "https://fs.example/")!,
            .nowmovies: URL(string: "https://nm.example/")!,
            .nowfrog: URL(string: "https://w.example/")!,
        ]
        let tokens: [ServiceID: String] = [.tvfrog: "a", .bookfrog: "b", .frogshop: "c", .nowfrog: "own"]
        let payload = ClaudeConnector.sharePayload(urls: urls, tokens: tokens)
        XCTAssertEqual(Set(payload.keys), ["tvfrog", "frogshop"], "no http, no missing token, never the nowfrog token itself")
        XCTAssertEqual(payload["tvfrog"], ClaudeConnector.SharedService(url: "https://tv.example/tvfrog/", token: "a"))
    }

    func testShareRowsSayWhatIsMissing() {
        let payload = ["tvfrog": ClaudeConnector.SharedService(url: "https://tv.example/", token: "a"),
                       "bookfrog": ClaudeConnector.SharedService(url: "https://b.example/", token: "b")]
        let shared = ["tvfrog": true, "smileai": true]
        let rows = ClaudeConnector.shareRows(payload: payload, shared: shared)
        XCTAssertEqual(rows.map(\.id), ClaudeConnector.shareable, "every shareable service, in order")
        let state = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.state) })
        XCTAssertEqual(state[.tvfrog], .shared)
        XCTAssertEqual(state[.bookfrog], .notShared, "a login on the phone the Worker does not have yet")
        XCTAssertEqual(state[.nowmovies], .notLoggedIn, "public lists: never logged in, so nothing to share")
        XCTAssertEqual(state[.smileai], .shared, "the Worker's copy counts even if this iPhone lost its token")
        XCTAssertNil(ClaudeConnector.ShareRowState.shared.caption)
        XCTAssertEqual(ClaudeConnector.ShareRowState.notLoggedIn.caption, "Not logged in on this iPhone")
        XCTAssertEqual(ClaudeConnector.ShareRowState.notShared.caption, "Logged in — tap Share connections")
        XCTAssertTrue(ClaudeConnector.ShareRowState.notLoggedIn.canLogIn)
        XCTAssertFalse(ClaudeConnector.ShareRowState.notShared.canLogIn)
        XCTAssertTrue(ClaudeConnector.needsShare(rows))
        XCTAssertFalse(ClaudeConnector.needsShare(ClaudeConnector.shareRows(payload: [:], shared: [:])))
    }

    func testAPIRoundTrips() async throws {
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/connector/settings"):
                return MockTransport.json(200, #"{"sections":{"voiceMemos":false,"wardrobe":true,"finance":false},"financeAmounts":false}"#)
            case ("PUT", "/connector/settings"): return MockTransport.json(200, String(decoding: req.body ?? Data(), as: UTF8.self))
            case ("GET", "/connector/grants"):
                return MockTransport.json(200, #"{"grants":[{"id":"g1","clientName":"Claude","createdAt":"2026-12-10T10:00:00Z","lastUsedAt":"2026-12-10T11:00:00Z"}]}"#)
            case ("DELETE", "/connector/grants/g1"): return HTTPResponse(status: 204, body: Data())
            case ("GET", "/connector/audit"):
                return MockTransport.json(200, #"{"entries":[{"at":"2026-12-10T11:00:00.000Z","grantId":"g1","client":"Claude","tool":"tv_library","kind":"read","args":"{}","ok":true,"ms":120},{"at":"2026-12-10T11:01:00.000Z","grantId":"g1","client":"Claude","tool":"social_publish_now","kind":"pending","args":"{}","ok":false,"error":"boom","ms":5}]}"#)
            case ("PUT", "/connector/connections"): return MockTransport.json(200, #"{"services":{"tvfrog":true,"bookfrog":false}}"#)
            case ("GET", "/connector/connections"): return MockTransport.json(200, #"{"services":{"tvfrog":true}}"#)
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = ClaudeConnectorAPI(api: APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker))
        var s = try await api.settings()
        XCTAssertTrue(s.sections.wardrobe)
        XCTAssertFalse(s.financeAmounts)
        s.financeAmounts = true
        s.sections.finance = true
        let saved = try await api.save(s)
        XCTAssertTrue(saved.financeAmounts)
        let put = try XCTUnwrap(worker.requests.first { $0.method == "PUT" && $0.url.path == "/connector/settings" })
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(put.body)) as? [String: Any]
        XCTAssertEqual(body?["financeAmounts"] as? Bool, true)
        XCTAssertEqual((body?["sections"] as? [String: Bool])?["finance"], true)

        let grants = try await api.grants()
        XCTAssertEqual(grants.map(\.clientName), ["Claude"])
        try await api.revoke(grants[0].id)
        XCTAssertTrue(worker.requests.contains { $0.method == "DELETE" && $0.url.path == "/connector/grants/g1" })

        let audit = try await api.audit(days: 7)
        XCTAssertEqual(audit.map(\.tool), ["tv_library", "social_publish_now"])
        XCTAssertEqual(audit[1].error, "boom")
        XCTAssertNotEqual(audit[0].id, audit[1].id)
        XCTAssertTrue(worker.requests.contains { $0.url.path == "/connector/audit" && ($0.url.query ?? "").contains("days=7") })

        let shared = try await api.share(["tvfrog": .init(url: "https://tv.example/", token: "a")])
        XCTAssertEqual(shared["tvfrog"], true)
        let now = try await api.sharedServices()
        XCTAssertEqual(now["tvfrog"], true)
    }
}
