import XCTest
@testable import NowfrogCore

/// The TVfrog data file (`data/app_data.json`): ids of two JSON types, watched values of two formats, list order.
final class TVDocumentTests: XCTestCase {
    static let sample = """
    {"userLists":{"Watchlist":[64501],"Seen":[4,169,"al-1111"],"My Picks":[4],"Favourites":[169]},
     "followedShows":[64501,"al-1401"],
     "watchedEpisodes":{"4":{"1-1":"2017-07-30","1-2":true,"1-3":"2026-12-09T21:14:05Z"},"al-1111":["1-1","1-2"]},
     "showData":{"4":{"id":4,"name":"Example Show","image":{"medium":"https://img/m.jpg","original":"https://img/o.jpg"},
       "genres":["Drama"],"premiered":"2020-01-01","ended":null,"status":"Running","runtime":null,"averageRuntime":45,
       "network":"Example Net","country":"US","rating":7.8,"summary":"<p>Hi <b>there</b></p>","url":"https://www.tvmaze.com/shows/4",
       "cast":[{"id":1,"name":"A. Actor","character":"Role","image":null}],"episodeCount":24,"seasonCount":2,
       "added_date":"2026-01-02","futureField":{"x":1}},
      "al-1111":{"id":"al-1111","name":"Anime","image":{"medium":"https://a/m.jpg","original":"https://a/o.jpg"},"genres":[],
       "premiered":"2021-04-01","ended":null,"status":"Running","runtime":null,"averageRuntime":null,"network":"",
       "country":"JP","rating":8,"summary":"","url":"","cast":[{"id":"7","name":"Hero","character":"MAIN","image":"x"}],
       "episodeCount":12,"seasonCount":1,"source":"anilist","added_date":"2025-05-05"}},
     "somethingNew":[1,2]}
    """

    func doc() throws -> TVDocument { try TVDocument.decode(Data(Self.sample.utf8)) }

    func testShowIDsKeepTheirJSONType() throws {
        let d = try doc()
        XCTAssertEqual(d.lists["Seen"], [.number(4), .number(169), .string("al-1111")])
        XCTAssertEqual(d.followed, [.number(64501), .string("al-1401")])
        XCTAssertEqual(ShowID(key: "4"), .number(4))
        XCTAssertEqual(ShowID(key: "al-9"), .string("al-9"))
        // A number written as a string is the same show (the web app compared strictly and could miss it).
        XCTAssertEqual(ShowID.string("4"), ShowID.number(4))
        XCTAssertEqual(Set([ShowID.string("4"), ShowID.number(4)]).count, 1)
        XCTAssertEqual(ShowID.string("al-1111").source, .anilist)
        XCTAssertEqual(ShowID.string("mal-5").source, .jikan)
        XCTAssertEqual(ShowID.string("kitsu-5").source, .kitsu)
        XCTAssertEqual(ShowID.number(5).source, .tvmaze)
        XCTAssertEqual(ShowID.string("kitsu-5").sourceID, "5")
    }

    func testListOrderFollowsTheFile() throws {
        let d = try doc()
        XCTAssertEqual(d.listOrder, ["Watchlist", "Seen", "My Picks", "Favourites"])
        // Display: Favourites, Watchlist, Seen, To Finish first, then the others in file order.
        XCTAssertEqual(d.displayListNames, ["Favourites", "Watchlist", "Seen", "My Picks"])
    }

    func testWatchedReadsBothFormatsAndLegacyArrays() throws {
        let d = try doc()
        XCTAssertEqual(d.watched["4"]?["1-1"], .stamp("2017-07-30"))
        XCTAssertEqual(d.watched["4"]?["1-2"], .flag)
        XCTAssertEqual(d.watched["al-1111"]?["1-2"], .flag)
        XCTAssertEqual(d.watchedKeys(.number(4)), ["1-1", "1-2", "1-3"])
        XCTAssertTrue(d.isWatched(.string("al-1111"), EpisodeKey(season: 1, number: 1)))
        XCTAssertFalse(d.isWatched(.number(4), EpisodeKey(season: 2, number: 1)))
    }

    func testOnlyRealDatesCount() throws {
        // Owner decision: the old day-only dates are fake (imported at random); real dates start with nowfrog.
        XCTAssertNil(WatchMark.flag.date)
        XCTAssertNil(WatchMark.stamp("2017-07-30").date)
        XCTAssertEqual(WatchMark.stamp("2026-12-09T21:14:05Z").date, ISO8601DateFormatter().date(from: "2026-12-09T21:14:05Z"))
        XCTAssertNotNil(WatchMark.stamp("2026-12-09T21:14:05.123Z").date)
        // A day-only date on or after the go-live day is honoured (noon UTC).
        XCTAssertEqual(WatchMark.stamp("2026-12-10").date, ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z"))
        XCTAssertNil(WatchMark.stamp("garbage").date)
    }

    func testSnapshotDecodesAndKeepsUnknownFields() throws {
        let d = try doc()
        let s = try XCTUnwrap(d.shows["4"])
        XCTAssertEqual(s.name, "Example Show")
        XCTAssertEqual(s.id, .number(4))
        XCTAssertEqual(s.image?.medium, "https://img/m.jpg")
        XCTAssertEqual(s.runtimeMinutes, 45)
        XCTAssertEqual(s.rating, 7.8)
        XCTAssertEqual(s.year, "2020")
        XCTAssertEqual(s.addedDate, "2026-01-02")
        XCTAssertEqual(s.plainSummary, "Hi there")
        XCTAssertEqual(s.cast.first?.image, nil)
        XCTAssertEqual(s.extra["futureField"], .object(["x": .int(1)]))
        let a = try XCTUnwrap(d.shows["al-1111"])
        XCTAssertEqual(a.rating, 8)
        XCTAssertEqual(a.cast.first?.name, "Hero")
        XCTAssertEqual(a.runtimeMinutes, nil)
        XCTAssertEqual(d.extra["somethingNew"], .array([.int(1), .int(2)]))
    }

    func testServerJSONRoundTripsWithOrderAndTypes() throws {
        let d = try doc()
        let data = try d.serverJSON()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("nowfrogListOrder"))
        let again = try TVDocument.decode(data)
        XCTAssertEqual(again, d)
        XCTAssertEqual(again.listOrder, ["Watchlist", "Seen", "My Picks", "Favourites"])
        // Numbers stay numbers, the old date strings stay as they were.
        XCTAssertTrue(text.contains("\"Seen\":[4,169,\"al-1111\"]"), text)
        XCTAssertTrue(text.contains("\"1-1\":\"2017-07-30\""), text)
        XCTAssertTrue(text.contains("\"ended\":null"), text)
    }

    func testMirrorCodableKeepsListOrder() throws {
        let d = try doc()
        let data = try JSONFileStore.makeEncoder().encode(d)
        let back = try JSONFileStore.makeDecoder().decode(TVDocument.self, from: data)
        XCTAssertEqual(back, d)
        XCTAssertEqual(back.listOrder, d.listOrder)
    }

    func testMissingKeysAreEmptyAndNonObjectsAreRejected() throws {
        let d = try TVDocument.decode(Data("{}".utf8))
        XCTAssertTrue(d.lists.isEmpty && d.followed.isEmpty && d.watched.isEmpty && d.shows.isEmpty)
        XCTAssertTrue(d.isEmpty)
        XCTAssertThrowsError(try TVDocument.decode(Data("null".utf8)))
        XCTAssertThrowsError(try TVDocument.decode(Data("[1]".utf8)))
    }

    func testKeyOrderScannerHandlesEscapesAndNesting() throws {
        let json = #"{"a":{"x":1},"userLists":{"b\"q":[1,{"z":"}"}],"c":[],"é":[]},"z":2}"#
        XCTAssertEqual(JSONKeyOrder.keys(of: "userLists", in: Data(json.utf8)), ["b\"q", "c", "é"])
        XCTAssertEqual(JSONKeyOrder.keys(of: "missing", in: Data(json.utf8)), [])
        XCTAssertEqual(JSONKeyOrder.keys(of: "userLists", in: Data(#"{"userLists":{"Ab":[]}}"#.utf8)), ["Ab"])
    }

    func testEpisodeKeyParses() {
        XCTAssertEqual(EpisodeKey("9-13"), EpisodeKey(season: 9, number: 13))
        XCTAssertNil(EpisodeKey("x-1"))
        XCTAssertEqual(EpisodeKey(season: 1, number: 2).key, "1-2")
        XCTAssertEqual(EpisodeKey(season: 1, number: 2).code, "S01E02")
    }
}
