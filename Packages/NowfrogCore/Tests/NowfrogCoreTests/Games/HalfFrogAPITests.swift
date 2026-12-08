import XCTest
@testable import NowfrogCore

final class HalfFrogAPITests: XCTestCase {
    let base = URL(string: "https://halffrog.example.dev")!

    func api(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) -> (HalfFrogAPI, MockTransport) {
        let t = MockTransport(handler)
        return (HalfFrogAPI(api: APIClient(baseURL: base, auth: .bearer("tok"), transport: t)), t)
    }

    func testLoginReturnsBothTokens() async throws {
        let (a, t) = api { _ in MockTransport.json(200, #"{"token":"T","assetToken":"A"}"#) }
        let s = try await a.login(password: "pw")
        XCTAssertEqual(s, HalfFrogAPI.Tokens(token: "T", assetToken: "A"))
        XCTAssertEqual(t.requests[0].url.path, "/api/auth/login")
        XCTAssertEqual(String(decoding: t.requests[0].body ?? Data(), as: UTF8.self), #"{"password":"pw"}"#)
    }

    func testSyncStateMapsGamesAndTags() async throws {
        let body = #"""
        {"games":[{"id":"g1","timestamp":1500,"data":{"id":"g1","title":"Hades","_ts":1400}}],
         "tags":[{"id":"1","label":"VN","hidden":false,"timestamp":10}],
         "screenshots":[{"id":"g1_aabbccdd_jpg","game_id":"g1","filename":"g1_aabbccdd.jpg","timestamp":7,"updated_at":8}],
         "deletedGames":[{"id":"g2","timestamp":99,"updated_at":100}],"deletedScreenshots":[],"deletedTags":[],
         "cursor":1600,"full":false,"activity":[]}
        """#
        let (a, t) = api { _ in MockTransport.json(200, body) }
        let s = try await a.syncState(since: 1234)
        XCTAssertEqual(t.requests[0].url.query, "since=1234")
        XCTAssertEqual(s.games.first?.ts, 1500, "the row timestamp is authoritative")
        XCTAssertEqual(s.games.first?.title, "Hades")
        XCTAssertEqual(s.tags.first?.ts, 10)
        XCTAssertEqual(s.screenshots.first?.gameId, "g1")
        XCTAssertEqual(s.deletedGames, [MergeTombstone(id: "g2", timestamp: 99)])
        XCTAssertEqual(s.cursor, 1600)
        XCTAssertFalse(s.full)
    }

    func testPutGameResults() async throws {
        let (a, _) = api { _ in MockTransport.json(200, #"{"success":true,"timestamp":5,"updated_at":6,"accepted":false,"game":{"id":"g","title":"New"}}"#) }
        let r = try await a.putGame(GameRecord(raw: ["id": .string("g")]))
        XCTAssertEqual(r.outcome, .older(serverCopy: GameRecord(raw: ["id": .string("g"), "title": .string("New"), "_ts": .int(5)])))
        let (b, _) = api { _ in MockTransport.json(200, #"{"success":false,"rejected":"deleted","timestamp":9}"#) }
        let r2 = try await b.putGame(GameRecord(raw: ["id": .string("g")]))
        XCTAssertEqual(r2.outcome, .deleted)
        let (c, t) = api { _ in MockTransport.json(200, #"{"success":true,"timestamp":5,"accepted":true}"#) }
        let r3 = try await c.putGame(GameRecord(raw: ["id": .string("g/1")]))
        XCTAssertEqual(r3.outcome, .stored(timestamp: 5))
        XCTAssertEqual(t.requests[0].url.path, "/api/games")
    }

    func testDeleteGameEncodesTheIdAndSendsTheDeleteTime() async throws {
        let (a, t) = api { _ in MockTransport.json(200, #"{"success":true}"#) }
        let r = try await a.deleteGame(id: "a b/c", at: 77)
        XCTAssertEqual(r, .deleted)
        XCTAssertEqual(t.requests[0].method, "DELETE")
        XCTAssertEqual(t.requests[0].url.absoluteString, "https://halffrog.example.dev/api/games/a%20b%2Fc?ts=77")
    }

    func testIGDBErrorObjectIsAnErrorNotAnEmptyList() async throws {
        let (a, _) = api { _ in MockTransport.json(200, #"{"title":"Too Many Requests","status":429}"#) }
        do {
            _ = try await a.igdbSearch("zelda")
            XCTFail("expected an error")
        } catch let e as APIError {
            if case .server = e {} else { XCTFail("\(e)") }
        }
    }

    func testIGDBMapping() async throws {
        let body = #"""
        [{"id":1022,"name":"The Legend of Zelda","summary":"Link.","cover":{"image_id":"co1uii"},
          "genres":[{"name":"Adventure"}],"platforms":[{"name":"Nintendo Entertainment System","abbreviation":"NES"},{"name":"Wii U"}],
          "involved_companies":[{"company":{"name":"Nintendo EAD"},"developer":true,"publisher":false},
                                {"company":{"name":"Nintendo"},"developer":false,"publisher":true}],
          "first_release_date":509328000}]
        """#
        let (a, _) = api { _ in MockTransport.json(200, body) }
        let hits = try await a.igdbSearch("zelda")
        XCTAssertEqual(hits.count, 1)
        let h = hits[0]
        XCTAssertEqual(h.platformNames, ["NES", "Wii U"])
        XCTAssertEqual(h.year, 1986)
        var g = GameRecord.new(id: "x", title: "", nowMs: 1, today: "2026-01-01")
        h.apply(to: &g)
        XCTAssertEqual(g.title, "The Legend of Zelda")
        XCTAssertEqual(g.igdbId, 1022)
        XCTAssertEqual(g.developer, "Nintendo EAD")
        XCTAssertEqual(g.publisher, "Nintendo")
        XCTAssertEqual(g.platform, "NES")
        XCTAssertEqual(g.genres, ["Adventure"])
        XCTAssertEqual(g.releaseYear, 1986)
        XCTAssertEqual(g.releaseDate, "1986-02-21")
        XCTAssertEqual(g.coverUrl, "https://images.igdb.com/igdb/image/upload/t_cover_big/co1uii.jpg")
    }

    func testTimeToBeatFillsHours() throws {
        let d = try JSONDecoder().decode(IGDBGame.self, from: Data(#"{"id":1,"time_to_beat":{"normally":36000,"completely":90000,"hastily":20000}}"#.utf8))
        var g = GameRecord.new(id: "x", title: "X", nowMs: 1, today: "2026-01-01")
        d.applyTimeToBeat(to: &g)
        XCTAssertEqual(g.playtime, GamePlaytime(story: 10, storySides: nil, completionist: 25))
    }

    func testMultipartBody() {
        var m = Multipart(boundary: "B")
        m.add(name: "gameId", value: "g1")
        m.add(name: "file", filename: "a.jpg", mime: "image/jpeg", data: Data([1, 2]))
        let text = String(decoding: m.body, as: UTF8.self)
        XCTAssertEqual(m.contentType, "multipart/form-data; boundary=B")
        XCTAssertTrue(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"gameId\"\r\n\r\ng1\r\n--B\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"a.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n--B--\r\n"))
    }

    func testAssetURLCarriesTheTokenAndEncodesTheName() {
        let u = HalfFrogAPI.assetURL(base: base, kind: .saves, filename: "Myst (PC).zip", token: "A")
        XCTAssertEqual(u?.absoluteString, "https://halffrog.example.dev/assets/saves/Myst%20%28PC%29.zip?token=A")
    }

    func testJWTExpiry() {
        // {"sub":"admin","exp":1800000000}
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhZG1pbiIsImV4cCI6MTgwMDAwMDAwMH0.sig" // secrets-ok (fake JWT)
        XCTAssertEqual(JWTPeek.expiry(token), Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(JWTPeek.expiry("nope"))
    }

    func testScreenshotNameIsGameIdAndContentHash() {
        let data = Data("hello".utf8)
        // sha256("hello") = 2cf24dba…
        XCTAssertEqual(ScreenshotName.make(gameId: "g-1", data: data, ext: "JPG"), "g-1_2cf24dba.jpg")
        XCTAssertEqual(ScreenshotName.mime(forExtension: "png"), "image/png")
        XCTAssertEqual(ScreenshotName.mime(forExtension: "jpeg"), "image/jpeg")
    }
}
