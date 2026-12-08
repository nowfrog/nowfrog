import XCTest
@testable import NowfrogCore

final class GameRecordTests: XCTestCase {
    static let sample = #"""
    {"id":"world-of-goo-8","igdbId":1234,"title":"World of Goo","platform":"Wii","status":"completed",
     "rating":8.5,"releaseYear":2008,"releaseDate":"2008-10-13","addedDate":"2024-09-30","startedDate":"",
     "completedDate":"2015-03-01","completedDateEstimated":true,"developer":"2D Boy","publisher":"2D Boy",
     "genres":["Puzzle","Indie"],"format":"Physical","playtime":{"story":6,"completionist":12},
     "summary":"Goo.","notes":"","cover":"cover_8.png","coverUrl":"https://images.igdb.com/x.jpg",
     "favorite":false,"hidden":false,"tags":["VN"],"saveFile":"World of Goo (Wii).zip",
     "_added":1727654400000,"_ts":1796000000000,"futureField":{"a":[1,2]}}
    """#

    func decode(_ text: String) throws -> GameRecord {
        try JSONDecoder().decode(GameRecord.self, from: Data(text.utf8))
    }

    func testReadsEveryKnownField() throws {
        let g = try decode(Self.sample)
        XCTAssertEqual(g.id, "world-of-goo-8")
        XCTAssertEqual(g.igdbId, 1234)
        XCTAssertEqual(g.title, "World of Goo")
        XCTAssertEqual(g.platform, "Wii")
        XCTAssertEqual(g.status, .completed)
        XCTAssertEqual(g.rating, 8.5)
        XCTAssertEqual(g.releaseYear, 2008)
        XCTAssertEqual(g.completedDate, "2015-03-01")
        XCTAssertTrue(g.completedDateEstimated)
        XCTAssertEqual(g.genres, ["Puzzle", "Indie"])
        XCTAssertEqual(g.playtime, GamePlaytime(story: 6, storySides: nil, completionist: 12))
        XCTAssertEqual(g.tags, ["VN"])
        XCTAssertEqual(g.saveFile, "World of Goo (Wii).zip")
        XCTAssertEqual(g.added, 1_727_654_400_000)
        XCTAssertEqual(g.ts, 1_796_000_000_000)
        XCTAssertEqual(g.format, "Physical")
    }

    func testUnknownKeysSurviveEditsAndRoundTrips() throws {
        var g = try decode(Self.sample)
        g.title = "World of Goo HD"
        g.rating = 9
        g.playtime = GamePlaytime(story: 7, storySides: 9, completionist: nil)
        let data = try JSONEncoder().encode(g)
        let back = try JSONDecoder().decode([String: JSONValue].self, from: data)
        XCTAssertEqual(back["futureField"], .object(["a": .array([.int(1), .int(2)])]))
        XCTAssertEqual(back["completedDateEstimated"], .bool(true))
        XCTAssertEqual(back["format"], .string("Physical"))
        XCTAssertEqual(back["title"], .string("World of Goo HD"))
        // whole ratings are stored as integers, like the web app
        XCTAssertEqual(back["rating"], .int(9))
        XCTAssertEqual(back["playtime"], .object(["story": .int(7), "storySides": .int(9)]))
    }

    func testMissingFieldsHaveSafeDefaults() throws {
        let g = try decode(#"{"id":"x"}"#)
        XCTAssertEqual(g.title, "")
        XCTAssertEqual(g.status, .backlog)
        XCTAssertEqual(g.rating, 0)
        XCTAssertNil(g.igdbId)
        XCTAssertEqual(g.genres, [])
        XCTAssertNil(g.playtime)
        XCTAssertFalse(g.hidden)
        XCTAssertNil(g.ts)
    }

    func testNumericIdsAndStringNumbersAreTolerated() throws {
        let g = try decode(#"{"id":42,"rating":"7.5","releaseYear":"1999","_ts":"1700"}"#)
        XCTAssertEqual(g.id, "42")
        XCTAssertEqual(g.rating, 7.5)
        XCTAssertEqual(g.releaseYear, 1999)
        XCTAssertEqual(g.ts, 1700)
    }

    func testEmptyPlaytimeIsNull() throws {
        var g = try decode(Self.sample)
        g.playtime = GamePlaytime(story: nil, storySides: nil, completionist: nil)
        XCTAssertNil(g.playtime)
        XCTAssertEqual(g.raw["playtime"], .null)
    }

    func testUnknownStatusIsKeptButReadsAsBacklog() throws {
        let g = try decode(#"{"id":"a","status":"wishlist"}"#)
        XCTAssertEqual(g.status, .backlog)
        XCTAssertEqual(g.raw["status"], .string("wishlist"))
    }

    func testNewGameHasTheWebAppShape() {
        let g = GameRecord.new(id: "u1", title: "Hades", nowMs: 1_800_000_000_000, today: "2027-01-15")
        XCTAssertEqual(g.id, "u1")
        XCTAssertEqual(g.status, .backlog)
        XCTAssertEqual(g.addedDate, "2027-01-15")
        XCTAssertEqual(g.added, 1_800_000_000_000)
        XCTAssertEqual(g.ts, 1_800_000_000_000)
        XCTAssertEqual(g.raw["tags"], .array([]))
        XCTAssertEqual(g.raw["favorite"], .bool(false))
        XCTAssertEqual(g.raw["igdbId"], .null)
    }
}

final class HalfFrogMergeTests: XCTestCase {
    // tests/sync-cases.json from HalfFrog, verbatim (now = 1000000).
    static let cases = #"""
    [
     {"name":"local only","local":[{"id":"a","_ts":900000}],"remote":[],"tombstones":[],"pending":[],"expect":{"push":["a"],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"remote only","local":[],"remote":[{"id":"b","_ts":900000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["b"],"deleteLocal":[],"deferred":[]}},
     {"name":"local newer","local":[{"id":"c","_ts":950000}],"remote":[{"id":"c","_ts":900000}],"tombstones":[],"pending":[],"expect":{"push":["c"],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"remote newer","local":[{"id":"d","_ts":900000}],"remote":[{"id":"d","_ts":950000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["d"],"deleteLocal":[],"deferred":[]}},
     {"name":"equal","local":[{"id":"e","_ts":900000}],"remote":[{"id":"e","_ts":900000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"deleted after local edit","local":[{"id":"f","_ts":900000}],"remote":[],"tombstones":[{"id":"f","timestamp":950000}],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":["f"],"deferred":[]}},
     {"name":"edited after delete","local":[{"id":"g","_ts":980000}],"remote":[],"tombstones":[{"id":"g","timestamp":950000}],"pending":[],"expect":{"push":["g"],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"deleted and absent","local":[],"remote":[],"tombstones":[{"id":"h","timestamp":950000}],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"pending vs remote","local":[{"id":"i","_ts":900000}],"remote":[{"id":"i","_ts":950000}],"tombstones":[],"pending":["i"],"expect":{"push":[],"pull":[],"deleteLocal":[],"deferred":["i"]}},
     {"name":"pending vs delete","local":[{"id":"j","_ts":900000}],"remote":[],"tombstones":[{"id":"j","timestamp":990000}],"pending":["j"],"expect":{"push":[],"pull":[],"deleteLocal":[],"deferred":["j"]}},
     {"name":"clock far ahead","local":[{"id":"k","_ts":999999999}],"remote":[{"id":"k","_ts":1000030}],"tombstones":[],"pending":[],"expect":{"push":["k"],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"no _ts uses _added","local":[{"id":"l","_added":800000}],"remote":[{"id":"l","_ts":900000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["l"],"deleteLocal":[],"deferred":[]}},
     {"name":"no time at all","local":[{"id":"m"}],"remote":[{"id":"m","_ts":1}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["m"],"deleteLocal":[],"deferred":[]}},
     {"name":"tombstone but still remote","local":[{"id":"n","_ts":900000}],"remote":[{"id":"n","_ts":970000}],"tombstones":[{"id":"n","timestamp":940000}],"pending":[],"expect":{"push":[],"pull":["n"],"deleteLocal":[],"deferred":[]}},
     {"name":"equal to deletion","local":[{"id":"o","_ts":950000}],"remote":[],"tombstones":[{"id":"o","timestamp":950000}],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":["o"],"deferred":[]}},
     {"name":"delta absent","full":false,"local":[{"id":"p","_ts":900000}],"remote":[],"tombstones":[],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"delta newer remote","full":false,"local":[{"id":"q","_ts":900000}],"remote":[{"id":"q","_ts":950000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["q"],"deleteLocal":[],"deferred":[]}},
     {"name":"delta newer local","full":false,"local":[{"id":"r","_ts":960000}],"remote":[{"id":"r","_ts":950000}],"tombstones":[],"pending":[],"expect":{"push":["r"],"pull":[],"deleteLocal":[],"deferred":[]}},
     {"name":"delta tombstone","full":false,"local":[{"id":"s","_ts":900000}],"remote":[],"tombstones":[{"id":"s","timestamp":950000}],"pending":[],"expect":{"push":[],"pull":[],"deleteLocal":["s"],"deferred":[]}},
     {"name":"delta remote only","full":false,"local":[],"remote":[{"id":"t","_ts":950000}],"tombstones":[],"pending":[],"expect":{"push":[],"pull":["t"],"deleteLocal":[],"deferred":[]}}
    ]
    """#

    struct Case: Decodable {
        struct Tomb: Decodable { let id: String; let timestamp: Int64 }
        struct Expect: Decodable { let push, pull, deleteLocal, deferred: [String] }
        let name: String
        let full: Bool?
        let local, remote: [GameRecord]
        let tombstones: [Tomb]
        let pending: [String]
        let expect: Expect
    }

    func testAllWebVectors() throws {
        let cases = try JSONDecoder().decode([Case].self, from: Data(Self.cases.utf8))
        XCTAssertEqual(cases.count, 20)
        for c in cases {
            let plan = HalfFrogMerge.plan(local: c.local, remote: c.remote,
                                          tombstones: c.tombstones.map { MergeTombstone(id: $0.id, timestamp: $0.timestamp) },
                                          pending: Set(c.pending), full: c.full ?? true, now: 1_000_000)
            XCTAssertEqual(plan.push.map(\.id).sorted(), c.expect.push, c.name)
            XCTAssertEqual(plan.pull.map(\.id).sorted(), c.expect.pull, c.name)
            XCTAssertEqual(plan.deleteLocal.sorted(), c.expect.deleteLocal, c.name)
            XCTAssertEqual(plan.deferred.sorted(), c.expect.deferred, c.name)
        }
    }

    func testInvalidTimeDoesNotFallBackToAdded() throws {
        let g = try JSONDecoder().decode(GameRecord.self, from: Data(#"{"id":"x","_ts":-5,"_added":800}"#.utf8))
        XCTAssertEqual(HalfFrogMerge.rawTime(g), 0)
    }
}

final class SaveFileNameTests: XCTestCase {
    // tests/save-names.json from HalfFrog, verbatim.
    static let cases: [(String, String, String)] = [
        ("Super Mario Odyssey", "Switch", "Super Mario Odyssey (Switch).zip"),
        ("Grand Theft Auto: Vice City", "PC", "Grand Theft Auto - Vice City (PC).zip"),
        ("Opus:The Day We Found Earth", "Switch", "Opus - The Day We Found Earth (Switch).zip"),
        ("Marvel's Spider-Man / Miles Morales", "PS5", "Marvel's Spider-Man - Miles Morales (PS5).zip"),
        ("Halo Infinite", "Xbox Series X|S", "Halo Infinite (Xbox Series XS).zip"),
        ("What the Car? \"Deluxe\" *2*", "iOS", "What the Car Deluxe 2 (iOS).zip"),
        ("Bit.Trip Presents... Runner2: Future Legend of Rhythm Alien", "Switch",
         "Bit.Trip Presents... Runner2 - Future Legend of Rhythm Alien (Switch).zip"),
        ("Chrono Trigger", "", "Chrono Trigger.zip"),
        ("  Portal   2  ", " PC ", "Portal 2 (PC).zip"),
        ("Mr. Driller.", "DS", "Mr. Driller (DS).zip"),
        ("", "PC", "Salvataggio (PC).zip"),
        ("Cent Cinquante Mots Tres Longs Pour Un Titre Interminabile Che Non Finisce Mai Davvero Mai", "PC",
         "Cent Cinquante Mots Tres Longs Pour Un Titre Interminabile Che Non Finisce (PC).zip"),
        ("Assassin's Creed: Odyssée", "PC", "Assassin's Creed - Odyssée (PC).zip"),
    ]

    func testWebVectors() {
        for (title, platform, expect) in Self.cases {
            XCTAssertEqual(SaveFileName.make(title: title, platform: platform), expect, title)
        }
    }

    func testDuplicateTitleAndPlatformGetADistinctName() {
        // Two games with the same title and platform must not share (and delete) one R2 object.
        let taken: Set<String> = ["Myst (PC).zip"]
        XCTAssertEqual(SaveFileName.unique(title: "Myst", platform: "PC", gameId: "abc123-def", taken: taken),
                       "Myst (PC) [abc123].zip")
        XCTAssertEqual(SaveFileName.unique(title: "Myst", platform: "iOS", gameId: "abc123-def", taken: taken),
                       "Myst (iOS).zip")
    }
}
