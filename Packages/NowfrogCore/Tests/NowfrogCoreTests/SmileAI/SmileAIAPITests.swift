import XCTest
@testable import NowfrogCore

/// The SmileAI cloud API (dossier §3.2). Fixtures use synthetic names only.
final class SmileAIAPITests: XCTestCase {
    static let base = URL(string: "https://smile.example.dev")!

    func api(_ t: MockTransport, token: String? = "tok") -> SmileAIAPI {
        SmileAIAPI(api: APIClient(baseURL: Self.base, auth: token.map { .bearer($0) } ?? .none, transport: t))
    }

    func testLoginReturnsToken() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"token":"abc123"}"#) } // secrets-ok
        let token = try await api(t, token: nil).login(password: "pw")
        XCTAssertEqual(token, "abc123")
        let r = t.requests[0]
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.path, "/api/login")
        XCTAssertEqual(String(decoding: r.body ?? Data(), as: UTF8.self), #"{"password":"pw"}"#)
        XCTAssertNil(r.headers["Authorization"])
    }

    func testWrongPasswordIsUnauthorized() async {
        let t = MockTransport { _ in MockTransport.json(401, #"{"error":"Wrong password"}"#) }
        do {
            _ = try await api(t, token: nil).login(password: "x")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }

    func testStorageInfo() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"usedBytes":1048576,"maxBytes":9500000000,"remainingBytes":9498951424}"#) }
        let s = try await api(t).storage()
        XCTAssertEqual(s.usedBytes, 1_048_576)
        XCTAssertEqual(s.maxBytes, 9_500_000_000)
        XCTAssertEqual(t.requests[0].headers["Authorization"], "Bearer tok")
        XCTAssertEqual(t.requests[0].url.path, "/api/storage-info")
    }

    static let galleryBody = #"""
    {"items":[
      {"key":"ai/sample one.jpg","name":"sample one.jpg","type":"image","date":"2026-11-02T10:20:30.123Z","size":2048,"etag":"e1","tag":"landscape","model":"Flux","categorized":true,"thumb":null},
      {"key":"ai/clip.mp4","name":"clip.mp4","type":"video","date":"2026-11-01T08:00:00.000Z","size":4096,"etag":"e2","tag":null,"model":null,"categorized":false,"thumb":null}
    ],"tags":["landscape"],"models":["Flux"]}
    """#

    func testGalleryDecodesItemsWithFractionalDates() async throws {
        let t = MockTransport { _ in MockTransport.json(200, Self.galleryBody) }
        let g = try await api(t).gallery()
        XCTAssertEqual(g.items.count, 2)
        let first = g.items[0]
        XCTAssertEqual(first.key, "ai/sample one.jpg")
        XCTAssertEqual(first.folder, .ai)
        XCTAssertEqual(first.kind, .image)
        XCTAssertEqual(first.tag, "landscape")
        XCTAssertEqual(first.model, "Flux")
        XCTAssertTrue(first.categorized)
        XCTAssertEqual(first.date.timeIntervalSince1970, 1_793_614_830.123, accuracy: 0.001)
        XCTAssertEqual(g.items[1].kind, .video)
        XCTAssertNil(g.items[1].tag)
        XCTAssertFalse(g.promptsSupported, "the live server has no prompt key")
    }

    func testGalleryWithPromptKeyMeansPatchedServer() async throws {
        let body = #"{"items":[{"key":"ai/a.png","name":"a.png","type":"image","date":"2026-11-02T10:20:30Z","size":1,"etag":"e","tag":null,"model":null,"categorized":false,"prompt":"a quiet lake at dawn"}],"tags":[],"models":[]}"#
        let t = MockTransport { _ in MockTransport.json(200, body) }
        let g = try await api(t).gallery()
        XCTAssertTrue(g.promptsSupported)
        XCTAssertEqual(g.items[0].prompt, "a quiet lake at dawn")
    }

    func testShortsDecode() async throws {
        let body = #"{"items":[{"key":"tiky/short 1.mov","name":"short 1.mov","date":"2026-10-01T00:00:00.000Z","size":99,"etag":"t1"}]}"#
        let t = MockTransport { _ in MockTransport.json(200, body) }
        let s = try await api(t).shorts()
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].folder, .tiky)
        XCTAssertEqual(s[0].kind, .video)
        XCTAssertEqual(s[0].key, "tiky/short 1.mov")
        XCTAssertTrue(s[0].categorized, "shorts have nothing to tag")
    }

    func testCategorizeSendsNameTagModelPrompt() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true}"#) }
        try await api(t).categorize(name: "a.png", tag: "portrait", model: nil, prompt: "")
        let r = t.requests[0]
        XCTAssertEqual(r.url.path, "/api/categorize")
        let obj = try JSONSerialization.jsonObject(with: r.body!) as! [String: Any]
        XCTAssertEqual(obj["name"] as? String, "a.png")
        XCTAssertEqual(obj["tag"] as? String, "portrait")
        XCTAssertTrue(obj["model"] is NSNull)
        XCTAssertTrue(obj["prompt"] is NSNull, "an empty prompt clears it")
    }

    func testDeleteOfMissingFileCountsAsDone() async throws {
        let t = MockTransport { _ in MockTransport.json(404, #"{"error":"File not found"}"#) }
        try await api(t).delete(name: "gone.jpg")
        XCTAssertEqual(t.requests[0].url.path, "/api/delete")
    }

    func testShortsDeleteUsesTheLoggedSyncAction() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true,"deleted":1}"#) }
        try await api(t).deleteShorts(names: ["s.mp4"])
        let obj = try JSONSerialization.jsonObject(with: t.requests[0].body!) as! [String: Any]
        XCTAssertEqual(t.requests[0].url.path, "/api/sync")
        XCTAssertEqual(obj["action"] as? String, "tiky-delete-files")
        XCTAssertEqual(obj["names"] as? [String], ["s.mp4"])
    }

    func testUploadIsARawBodyWithNameAndFolder() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true,"key":"tiky/my clip.mp4","name":"my clip.mp4","size":3}"#) }
        let r = try await api(t).upload(Data([1, 2, 3]), name: "my clip.mp4", folder: .tiky, mime: "video/mp4")
        XCTAssertEqual(r, SmileUploadResult(key: "tiky/my clip.mp4", name: "my clip.mp4", size: 3))
        let req = t.requests[0]
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.url.path, "/api/upload")
        let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(q.first { $0.name == "name" }?.value, "my clip.mp4")
        XCTAssertEqual(q.first { $0.name == "folder" }?.value, "tiky")
        XCTAssertEqual(req.headers["Content-Type"], "video/mp4")
        XCTAssertEqual(req.body, Data([1, 2, 3]))
    }

    func testUploadErrorsMapToRejected() throws {
        XCTAssertThrowsError(try SmileAIAPI.parseUpload(MockTransport.json(413, #"{"error":"Storage limit reached. Only 3 MB remaining."}"#))) {
            XCTAssertEqual($0 as? APIError, .rejected(status: 413, message: "Storage limit reached. Only 3 MB remaining."))
        }
        XCTAssertThrowsError(try SmileAIAPI.parseUpload(MockTransport.json(409, #"{"error":"File already exists: a.jpg"}"#))) {
            XCTAssertEqual($0 as? APIError, .rejected(status: 409, message: "File already exists: a.jpg"))
        }
        XCTAssertThrowsError(try SmileAIAPI.parseUpload(MockTransport.json(401, #"{"error":"Unauthorized"}"#))) {
            XCTAssertEqual($0 as? APIError, .unauthorized)
        }
        XCTAssertThrowsError(try SmileAIAPI.parseUpload(MockTransport.json(500, #"{"error":"boom"}"#))) {
            XCTAssertEqual($0 as? APIError, .server(status: 500))
        }
    }

    func testUploadRequestForTheAppUploader() throws {
        let r = try SmileAIAPI.uploadRequest(base: Self.base, token: "tok", name: "a#b.jpg", folder: .ai, mime: "image/jpeg")
        XCTAssertEqual(r.headers["Authorization"], "Bearer tok")
        XCTAssertEqual(r.headers["Content-Type"], "image/jpeg")
        XCTAssertTrue(r.url.absoluteString.contains("name=a%23b.jpg"), r.url.absoluteString)
    }

    func testFavoritesNilWhenTheRouteIsMissing() async throws {
        // Unpatched Pages project: unknown paths fall through to the static site (HTML) or 404/405.
        let html = MockTransport { _ in HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<!DOCTYPE html>".utf8)) }
        let fav1 = try await api(html).favorites()
        XCTAssertNil(fav1)
        let missing = MockTransport { _ in MockTransport.json(404, "{}") }
        let fav2 = try await api(missing).favorites()
        XCTAssertNil(fav2)
        let ok = MockTransport { _ in MockTransport.json(200, #"{"keys":["ai/a.png","tiky/b.mp4"]}"#) }
        let fav3 = try await api(ok).favorites()
        XCTAssertEqual(fav3, ["ai/a.png", "tiky/b.mp4"])
    }

    func testSetFavoriteReportsMissingRoute() async throws {
        let missing = MockTransport { _ in MockTransport.json(405, "") }
        let sent1 = try await api(missing).setFavorite(key: "ai/a.png", on: true)
        XCTAssertFalse(sent1)
        let ok = MockTransport { _ in MockTransport.json(200, #"{"ok":true}"#) }
        let sent2 = try await api(ok).setFavorite(key: "ai/a.png", on: true)
        XCTAssertTrue(sent2)
        let obj = try JSONSerialization.jsonObject(with: ok.requests[0].body!) as! [String: Any]
        XCTAssertEqual(ok.requests[0].url.path, "/api/favorites")
        XCTAssertEqual(obj["key"] as? String, "ai/a.png")
        XCTAssertEqual(obj["favorite"] as? Bool, true)
    }

    func testMediaURLPercentEncodesEverySegment() {
        // Bug 11: '#', spaces and '?' in names must not break the URL.
        let url = SmileAIAPI.mediaURL(base: Self.base, key: "ai/my #1 pic?.jpg")
        XCTAssertEqual(url.absoluteString, "https://smile.example.dev/media/ai/my%20%231%20pic%3F.jpg")
        let nested = SmileAIAPI.mediaURL(base: URL(string: "https://smile.example.dev/")!, key: "tiky/àè.mp4")
        XCTAssertEqual(nested.absoluteString, "https://smile.example.dev/media/tiky/%C3%A0%C3%A8.mp4")
    }
}

final class SmileNamesTests: XCTestCase {
    func testSanitizeMatchesTheServer() {
        XCTAssertEqual(SmileNames.sanitize(#"a<b>c:d"e/f\g|h?i*j.jpg"#), "a_b_c_d_e_f_g_h_i_j.jpg")
        XCTAssertEqual(SmileNames.sanitize("tab\tname.png"), "tab_name.png")
        XCTAssertEqual(SmileNames.sanitize("plain name (1).mp4"), "plain name (1).mp4")
    }

    func testUniqueAddsASuffixBeforeTheExtension() {
        XCTAssertEqual(SmileNames.unique("a.jpg", taken: []), "a.jpg")
        XCTAssertEqual(SmileNames.unique("a.jpg", taken: ["a.jpg"]), "a-2.jpg")
        XCTAssertEqual(SmileNames.unique("a.jpg", taken: ["a.jpg", "a-2.jpg"]), "a-3.jpg")
        XCTAssertEqual(SmileNames.unique("noext", taken: ["noext"]), "noext-2")
    }

    func testKindsAndMimes() {
        XCTAssertEqual(SmileNames.kind("x.JPG"), .image)
        XCTAssertEqual(SmileNames.kind("x.mov"), .video)
        XCTAssertNil(SmileNames.kind("x.txt"))
        XCTAssertEqual(SmileNames.mime("x.mov"), "video/quicktime")
        XCTAssertEqual(SmileNames.mime("x.mp4"), "video/mp4")
        XCTAssertEqual(SmileNames.mime("x.png"), "image/png")
        XCTAssertEqual(SmileNames.mime("x.jpeg"), "image/jpeg")
        XCTAssertTrue(SmileNames.accepts("x.mp4", folder: .tiky))
        XCTAssertFalse(SmileNames.accepts("x.jpg", folder: .tiky), "Shorts take videos only")
        XCTAssertTrue(SmileNames.accepts("x.jpg", folder: .ai))
        XCTAssertTrue(SmileNames.accepts("x.webm", folder: .ai))
        XCTAssertFalse(SmileNames.accepts("x.heic", folder: .ai), "the server lists only jpg/png/gif/webp images")
    }

    func testStorageFormat() {
        let s = SmileStorage(usedBytes: 524_288_000, maxBytes: 9_500_000_000, remainingBytes: 8_975_712_000)
        XCTAssertEqual(SmileFormat.storage(s), "500 MB / 8.8 GB")
        XCTAssertEqual(s.fraction, 524_288_000.0 / 9_500_000_000.0, accuracy: 1e-9)
        XCTAssertFalse(s.nearlyFull)
        XCTAssertTrue(SmileStorage(usedBytes: 95, maxBytes: 100, remainingBytes: 5).nearlyFull)
    }
}
