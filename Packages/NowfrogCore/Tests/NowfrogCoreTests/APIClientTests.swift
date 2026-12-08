import XCTest
@testable import NowfrogCore

final class APIClientTests: XCTestCase {
    struct Item: Codable, Equatable { let id: Int }

    func client(_ auth: AuthScheme, base: String = "https://x.dev/api/", _ t: MockTransport) -> APIClient {
        APIClient(baseURL: URL(string: base)!, auth: auth, transport: t)
    }

    func testBearerHeaderAdded() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"id":1}"#) }
        let item: Item = try await client(.bearer("tok"), t).get("games")
        XCTAssertEqual(item, Item(id: 1))
        XCTAssertEqual(t.requests.first?.headers["Authorization"], "Bearer tok")
    }

    func testCookieHeaderAdded() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"id":1}"#) }
        let _: Item = try await client(.cookie(name: "sid", value: "abc"), t).get("x")
        XCTAssertEqual(t.requests.first?.headers["Cookie"], "sid=abc")
    }

    func testBaseURLPrefixKeptAndQuery() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"id":1}"#) }
        let _: Item = try await client(.none, t).get("games", query: ["q": "a b"])
        XCTAssertEqual(t.requests.first?.url.absoluteString, "https://x.dev/api/games?q=a%20b")
    }

    func testSendEncodesJSONBody() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"id":2}"#) }
        let item: Item = try await client(.none, t).send("POST", "games", body: Item(id: 2))
        XCTAssertEqual(item, Item(id: 2))
        XCTAssertEqual(t.requests.first?.method, "POST")
        XCTAssertEqual(t.requests.first?.headers["Content-Type"], "application/json")
        XCTAssertEqual(t.requests.first?.body, Data(#"{"id":2}"#.utf8))
    }

    func testStatusMapping() async {
        for (status, body, expected) in [
            (401, "{}", APIError.unauthorized),
            (403, "{}", APIError.unauthorized),
            (409, #"{"error":"dup"}"#, APIError.rejected(status: 409, message: "dup")),
            (404, "not json", APIError.rejected(status: 404, message: "not json")),
            (503, "{}", APIError.server(status: 503)),
        ] {
            let t = MockTransport { _ in MockTransport.json(status, body) }
            do {
                let _: Item = try await client(.none, t).get("x")
                XCTFail("expected \(expected)")
            } catch {
                XCTAssertEqual(error as? APIError, expected, "status \(status)")
            }
        }
    }

    func testDecodingErrorMapped() async {
        let t = MockTransport { _ in MockTransport.json(200, #"{"nope":1}"#) }
        do {
            let _: Item = try await client(.none, t).get("x")
            XCTFail("expected decoding error")
        } catch {
            guard case .decoding = error as? APIError else { return XCTFail("\(error)") }
        }
    }

    func testEncodeSegments() {
        XCTAssertEqual(PathEncoding.encodeSegments("Voice Memos/Idea città 🐸.m4a"),
                       "Voice%20Memos/Idea%20citt%C3%A0%20%F0%9F%90%B8.m4a")
        XCTAssertEqual(PathEncoding.decodeSegments("Voice%20Memos/Idea%20citt%C3%A0%20%F0%9F%90%B8.m4a"),
                       "Voice Memos/Idea città 🐸.m4a")
    }
}
