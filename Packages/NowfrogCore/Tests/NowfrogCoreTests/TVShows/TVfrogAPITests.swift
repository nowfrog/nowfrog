import XCTest
@testable import NowfrogCore

/// The TVfrog PHP endpoints (`/tvfrog/admin/api/*.php`, header `X-Auth-Token`).
final class TVfrogAPITests: XCTestCase {
    let base = URL(string: "https://example.test/tvfrog/")!

    func api(_ t: MockTransport, token: String? = "tok") -> TVfrogAPI { TVfrogAPI(baseURL: base, token: token, transport: t) }

    func testLoginSendsPasswordAndDeviceAndReturnsTheToken() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true,"token":"abc123"}"#) }  // secrets-ok (fake)
        let token = try await TVfrogAPI.login(baseURL: base, password: "pw", deviceName: "nowfrog iPhone", transport: t)
        XCTAssertEqual(token, "abc123")
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.url.absoluteString, "https://example.test/tvfrog/admin/api/auth.php")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body ?? Data()) as? [String: String])
        XCTAssertEqual(body, ["action": "login", "password": "pw", "deviceName": "nowfrog iPhone"])
        XCTAssertNil(req.headers["X-Auth-Token"])
    }

    func testWrongPasswordIsUnauthorized() async {
        let t = MockTransport { _ in MockTransport.json(401, #"{"success":false,"message":"Invalid password."}"#) }
        do {
            _ = try await TVfrogAPI.login(baseURL: base, password: "x", deviceName: "d", transport: t)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }

    func testFetchDocumentSendsTheTokenAndUsesTheETag() async throws {
        let t = MockTransport { req in
            if req.headers["If-None-Match"] == "\"v1\"" { return HTTPResponse(status: 304) }
            return HTTPResponse(status: 200, headers: ["Etag": "\"v1\""], body: Data(TVDocumentTests.sample.utf8))
        }
        let a = api(t)
        let first = try await a.fetchDocument(etag: nil)
        XCTAssertEqual(first?.etag, "\"v1\"")
        XCTAssertEqual(first?.document.followed.count, 2)
        XCTAssertEqual(t.requests[0].headers["X-Auth-Token"], "tok")
        XCTAssertTrue(t.requests[0].url.absoluteString.hasPrefix("https://example.test/tvfrog/admin/api/data_handler.php?v="))
        let again = try await a.fetchDocument(etag: "\"v1\"")
        XCTAssertNil(again)
    }

    func testCompressedOrWeakETagsAreNormalized() async throws {
        let t = MockTransport { _ in HTTPResponse(status: 200, headers: ["ETag": "W/\"v1-gzip\""], body: Data(TVDocumentTests.sample.utf8)) }
        let first = try await api(t).fetchDocument(etag: nil)
        XCTAssertEqual(first?.etag, "\"v1\"")
        XCTAssertEqual(TVfrogAPI.normalizeETag("\"abc\""), "\"abc\"")
        XCTAssertEqual(TVfrogAPI.normalizeETag("\"abc-br\""), "\"abc\"")
    }

    func testFetchRejectsAnythingThatIsNotTheFile() async {
        let t = MockTransport { _ in MockTransport.json(200, "null") }
        do {
            _ = try await api(t).fetchDocument(etag: nil)
            XCTFail("should throw")
        } catch {
            guard case APIError.decoding = error else { return XCTFail("\(error)") }
        }
    }

    func testSendOpsPostsTheBatch() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true,"applied":1,"duplicate":false,"before":"\"v1\"","etag":"\"v2\""}"#) }
        let batch = TVOpBatch(createdAt: Date(timeIntervalSince1970: 0), ops: [.follow(.number(4))])
        let result = try await api(t).send(batch)
        XCTAssertEqual(result.etag, "\"v2\"")
        XCTAssertEqual(result.before, "\"v1\"")
        XCTAssertFalse(result.duplicate)
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url.absoluteString, "https://example.test/tvfrog/admin/api/ops.php")
        XCTAssertEqual(req.headers["Content-Type"], "application/json")
        let decoded = try JSONFileStore.makeDecoder().decode(TVOpBatch.self, from: req.body ?? Data())
        XCTAssertEqual(decoded, batch)
    }

    func testSendOpsFailureMessageIsARejection() async {
        let t = MockTransport { _ in MockTransport.json(400, #"{"success":false,"message":"Protected list."}"#) }
        do {
            _ = try await api(t).send(TVOpBatch(createdAt: Date(), ops: [.listDelete("Seen")]))
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? APIError, .rejected(status: 400, message: "Protected list."))
        }
    }

    func testPostWholeDocumentUsesIfMatch() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"success":true}"#) }
        let doc = try TVDocument.decode(Data(TVDocumentTests.sample.utf8))
        try await api(t).postWholeDocument(doc, ifMatch: "\"v1\"")
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.headers["If-Match"], "\"v1\"")
        XCTAssertEqual(try TVDocument.decode(req.body ?? Data()), doc)
    }

    func testScreenshots() async throws {
        let t = MockTransport { req in
            if req.method == "GET" { return MockTransport.json(200, #"{"success":true,"files":["screenshots/al-1/a_1.jpg","screenshots/al-1/b_2.jpg"]}"#) }
            let text = String(decoding: req.body ?? Data(), as: UTF8.self)
            if text.contains("name=\"action\"") { return MockTransport.json(200, #"{"success":true}"#) }
            return MockTransport.json(200, #"{"success":true,"file":"screenshots/al-1/c_3.jpg"}"#)
        }
        let a = api(t)
        let files = try await a.screenshots(.string("al-1"))
        XCTAssertEqual(files, ["screenshots/al-1/a_1.jpg", "screenshots/al-1/b_2.jpg"])
        XCTAssertEqual(t.requests[0].url.absoluteString, "https://example.test/tvfrog/admin/api/screenshots.php?show=al-1")
        XCTAssertEqual(a.fileURL("screenshots/al-1/a_1.jpg").absoluteString, "https://example.test/tvfrog/screenshots/al-1/a_1.jpg")

        let saved = try await a.uploadScreenshot(.string("al-1"), jpeg: Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(saved, "screenshots/al-1/c_3.jpg")
        let up = t.requests[1]
        let type = try XCTUnwrap(up.headers["Content-Type"])
        XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: up.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"show\"\r\n\r\nal-1\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"shot.jpg\"\r\nContent-Type: image/jpeg"))

        try await a.deleteScreenshot(.string("al-1"), path: "screenshots/al-1/a_1.jpg")
        let del = String(decoding: t.requests[2].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(del.contains("name=\"name\"\r\n\r\na_1.jpg\r\n"))
        XCTAssertTrue(del.contains("name=\"action\"\r\n\r\ndelete\r\n"))
    }
}
