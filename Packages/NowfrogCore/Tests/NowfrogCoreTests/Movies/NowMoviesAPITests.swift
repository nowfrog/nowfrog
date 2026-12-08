import XCTest
@testable import NowfrogCore

final class NowMoviesAPITests: XCTestCase {
    let base = URL(string: "https://example.org/nowmovies/")!

    func api(_ transport: MockTransport, token: String? = "tok") -> NowMoviesAPI {
        NowMoviesAPI(baseURL: base, token: token, transport: transport)
    }

    func body(_ r: HTTPRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: r.body ?? Data())) as? [String: Any] ?? [:]
    }

    func testManifestAndListAreConditionalStaticReads() async throws {
        let t = MockTransport { r in
            if r.url.path.hasSuffix("manifest.json") {
                if r.headers["If-None-Match"] == "\"m1\"" { return HTTPResponse(status: 304) }
                return HTTPResponse(status: 200, headers: ["Etag": "\"m1\""], body: Data(MoviesFixtures.manifest.utf8))
            }
            if r.url.path.hasSuffix("liste/watchlist.json") {
                return HTTPResponse(status: 200, headers: ["ETag": "\"w1\""], body: Data(MoviesFixtures.watchlist.utf8))
            }
            return HTTPResponse(status: 404)
        }
        let a = api(t)
        let first = try await a.manifest(etag: nil)
        XCTAssertEqual(first.value?.count, 6)
        XCTAssertEqual(first.etag, "\"m1\"")
        let second = try await a.manifest(etag: "\"m1\"")
        XCTAssertNil(second.value, "not modified")
        XCTAssertEqual(second.etag, "\"m1\"")

        let list = try await a.list("watchlist", etag: nil)
        XCTAssertEqual(list.value?.map(\.id), [155])
        XCTAssertEqual(list.etag, "\"w1\"")
        let missing = try await a.list("ghost", etag: nil)
        XCTAssertEqual(missing.value, [], "a list without its file reads as empty")

        let first2 = t.requests[0]
        XCTAssertEqual(first2.method, "GET")
        XCTAssertTrue(first2.url.absoluteString.hasPrefix("https://example.org/nowmovies/liste/manifest.json"))
        XCTAssertNil(first2.headers["Authorization"], "public files need no token")
    }

    func testFallsBackToLastModifiedWhenThereIsNoETag() async throws {
        let stamp = "Fri, 23 Oct 2026 20:06:50 GMT"
        let t = MockTransport { r in
            if r.headers["If-Modified-Since"] == stamp { return HTTPResponse(status: 304) }
            return HTTPResponse(status: 200, headers: ["Last-Modified": stamp], body: Data(MoviesFixtures.manifest.utf8))
        }
        let first = try await api(t).manifest(etag: nil)
        XCTAssertEqual(first.etag, "lm:" + stamp)
        let second = try await api(t).manifest(etag: first.etag)
        XCTAssertNil(second.value)
        XCTAssertNil(t.requests[1].headers["If-None-Match"])
    }

    func testLoginReturnsTheToken() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true,"token":"abc.def","expires_at":"2027-06-01T00:00:00Z"}"#) } // secrets-ok
        let session = try await api(t, token: nil).login(password: "pw") // secrets-ok
        XCTAssertEqual(session.token, "abc.def")
        let r = t.requests[0]
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://example.org/nowmovies/admin/api.php?action=token_login")
        XCTAssertEqual(body(r)["password"] as? String, "pw")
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

    func testSearchAndPreview() async throws {
        let t = MockTransport { r in
            if r.url.query?.contains("tmdb_search") == true {
                return MockTransport.json(200, #"{"ok":true,"results":[{"id":603,"title":"Matrix","original_title":"The Matrix","year":"1999","release_date":"1999-03-31","poster_path":"/p.jpg","overview":"x"}]}"#)
            }
            if r.url.query?.contains("tmdb_movie") == true {
                return MockTransport.json(200, #"{"ok":true,"movie":{"id":603,"original_title":"The Matrix","runtime":136,"cast":[{"id":1,"name":"Keanu","character":"Neo","profile_path":null}]}}"#)
            }
            return MockTransport.json(200, #"{"ok":true,"tmdb_id":603}"#)
        }
        let a = api(t)
        let results = try await a.search("matrix")
        XCTAssertEqual(results.first?.id, 603)
        XCTAssertEqual(results.first?.originalTitle, "The Matrix")
        XCTAssertEqual(results.first?.year, "1999")
        XCTAssertEqual(results.first?.posterPath, "/p.jpg")
        let movie = try await a.tmdbMovie(603)
        XCTAssertEqual(movie.cast.first?.name, "Keanu")
        let id = try await a.resolve("tt0133093")
        XCTAssertEqual(id, 603)
        XCTAssertEqual(t.requests[0].headers["Authorization"], "Bearer tok")
        XCTAssertEqual(t.requests[0].headers["X-NowMovies-Token"], "tok", "fallback when the host strips Authorization")
        XCTAssertEqual(body(t.requests[0])["query"] as? String, "matrix")
        XCTAssertEqual(body(t.requests[1])["id"] as? Int, 603)
    }

    func testPushSendsEachChangeToItsAction() async throws {
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true}"#) }
        let a = api(t)
        let dir = try makeTempDir(self)
        try await a.push(.add(.init(list: "watchlist", movie: MoviesFixtures.movie(1, "A"), rating: nil, addedDate: "2026-12-08")), uploads: dir)
        try await a.push(.move(.init(id: 1, from: "watchlist", to: "seen_in_2026", rating: "8", addedDate: "2026-12-08")), uploads: dir)
        try await a.push(.setRating(id: 1, rating: nil), uploads: dir)
        try await a.push(.createList(MovieList(slug: "horror", name: "Horror", description: "Boo", color: "#ff2d55")), uploads: dir)
        try await a.push(.updateList(slug: "horror", name: nil, color: "#000000", description: nil), uploads: dir)
        try await a.push(.reorderLists(["b", "a"]), uploads: dir)

        let actions = t.requests.map { $0.url.query ?? "" }
        XCTAssertEqual(actions, ["action=add", "action=move", "action=set_rating", "action=create_list", "action=update_list", "action=reorder_lists"])
        let add = body(t.requests[0])
        XCTAssertEqual(add["list"] as? String, "watchlist")
        XCTAssertEqual(add["tmdb_id"] as? Int, 1)
        XCTAssertEqual(add["added_date"] as? String, "2026-12-08")
        XCTAssertNil(add["rating"], "absent rating keeps the film's rating")
        let move = body(t.requests[1])
        XCTAssertEqual(move["from"] as? String, "watchlist")
        XCTAssertEqual(move["to"] as? String, "seen_in_2026")
        XCTAssertEqual(move["rating"] as? String, "8")
        let rating = body(t.requests[2])
        XCTAssertTrue(rating["rating"] is NSNull, "null clears the rating")
        let create = body(t.requests[3])
        XCTAssertEqual(create["slug"] as? String, "horror")
        XCTAssertEqual(create["color"] as? String, "#ff2d55")
        let update = body(t.requests[4])
        XCTAssertEqual(update["color"] as? String, "#000000")
        XCTAssertNil(update["name"])
        XCTAssertEqual(body(t.requests[5])["slugs"] as? [String], ["b", "a"])
        XCTAssertEqual(t.requests[0].headers["Content-Type"], "application/json")
    }

    func testUploadSendsOneMultipartRequestPerImageAndClearsTheFiles() async throws {
        let dir = try makeTempDir(self)
        try Data([0xFF, 0xD8, 0xFF]).write(to: dir.appendingPathComponent("1a2b3c4d_one.jpg"))
        try Data([0x89, 0x50]).write(to: dir.appendingPathComponent("5e6f7a8b_two.png"))
        let t = MockTransport { _ in MockTransport.json(200, #"{"ok":true,"uploaded":["screenshots/1/x_one.jpg"],"screenshots":[]}"#) }
        try await api(t).push(.uploadScreenshots(id: 1, files: ["1a2b3c4d_one.jpg", "5e6f7a8b_two.png"]), uploads: dir)
        XCTAssertEqual(t.requests.count, 2)
        let r = t.requests[0]
        XCTAssertEqual(r.url.query, "action=upload_screenshots")
        let type = try XCTUnwrap(r.headers["Content-Type"])
        XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary="))
        let text = String(decoding: r.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"tmdb_id\"\r\n\r\n1\r\n"))
        XCTAssertTrue(text.contains("name=\"screenshots[]\"; filename=\"one.jpg\""))
        XCTAssertTrue(text.contains("Content-Type: image/jpeg"))
        XCTAssertTrue(String(decoding: t.requests[1].body ?? Data(), as: UTF8.self).contains("Content-Type: image/png"))
        XCTAssertFalse(fileExists(dir.appendingPathComponent("1a2b3c4d_one.jpg")), "sent files are removed")
        XCTAssertFalse(fileExists(dir.appendingPathComponent("5e6f7a8b_two.png")))
    }

    func testUploadRetrySendsOnlyWhatIsLeft() async throws {
        let dir = try makeTempDir(self)
        try Data([1]).write(to: dir.appendingPathComponent("1a2b3c4d_one.jpg"))
        try Data([2]).write(to: dir.appendingPathComponent("5e6f7a8b_two.jpg"))
        let calls = MockTransport { r in
            String(decoding: r.body ?? Data(), as: UTF8.self).contains("two.jpg")
                ? HTTPResponse(status: 503) : MockTransport.json(200, #"{"ok":true}"#)
        }
        do {
            try await api(calls).push(.uploadScreenshots(id: 1, files: ["1a2b3c4d_one.jpg", "5e6f7a8b_two.jpg"]), uploads: dir)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 503))
        }
        XCTAssertFalse(fileExists(dir.appendingPathComponent("1a2b3c4d_one.jpg")))
        XCTAssertTrue(fileExists(dir.appendingPathComponent("5e6f7a8b_two.jpg")))
        let retry = MockTransport { _ in MockTransport.json(200, #"{"ok":true}"#) }
        try await api(retry).push(.uploadScreenshots(id: 1, files: ["1a2b3c4d_one.jpg", "5e6f7a8b_two.jpg"]), uploads: dir)
        XCTAssertEqual(retry.requests.count, 1)
        // Everything already sent: nothing to do.
        try await api(retry).push(.uploadScreenshots(id: 1, files: ["1a2b3c4d_one.jpg"]), uploads: dir)
        XCTAssertEqual(retry.requests.count, 1)
    }

    func testServerRefusalIsRejected() async throws {
        let t = MockTransport { _ in MockTransport.json(409, #"{"error":"This list cannot be deleted"}"#) }
        do {
            try await api(t).push(.deleteList(slug: "favourites"), uploads: try makeTempDir(self))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .rejected(status: 409, message: "This list cannot be deleted"))
        }
    }
}
