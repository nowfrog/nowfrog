import XCTest
@testable import NowfrogCore

func makeGame(_ id: String, _ title: String, platform: String = "PC", status: GameStatus = .backlog, rating: Double = 0,
              year: Int = 0, added: Int64 = 0, completed: String = "", tags: [String] = [], hidden: Bool = false,
              developer: String = "", genres: [String] = []) -> GameRecord {
    var g = GameRecord.new(id: id, title: title, nowMs: added, today: "2026-01-01")
    g.platform = platform
    g.status = status
    g.rating = rating
    g.releaseYear = year
    g.completedDate = completed
    g.tags = tags
    g.hidden = hidden
    g.developer = developer
    g.genres = genres
    return g
}

final class GameLibraryTests: XCTestCase {
    let tags = [GameTag(id: "1", label: "VN", hidden: false, ts: 1), GameTag(id: "2", label: "Secret", hidden: true, ts: 1)]

    lazy var games: [GameRecord] = [
        makeGame("a", "Alan Wake", platform: "PC", status: .completed, rating: 9, year: 2010, added: 30, completed: "2024-05-01",
                 developer: "Remedy", genres: ["Shooter"]),
        makeGame("b", "Blade Runner", platform: "PC", status: .playing, rating: 0, year: 1997, added: 10),
        makeGame("c", "Chrono Trigger", platform: "SNES", status: .completed, rating: 10, year: 1995, added: 20, completed: "2020-01-01",
                 genres: ["Role-playing (RPG)"]),
        makeGame("d", "Doki Doki", platform: "PC", status: .backlog, rating: 7.5, year: 0, added: 40, tags: ["VN"]),
        makeGame("e", "Hidden One", platform: "PC", status: .backlog, added: 50, hidden: true),
        makeGame("f", "Tagged Away", platform: "iOS", status: .completed, added: 60, tags: ["Secret"]),
    ]

    func ids(_ sections: [GameSection]) -> [String] { sections.flatMap { $0.games.map(\.id) } }

    func testHiddenGamesAndHiddenTagsAreLeftOut() {
        let visible = GameQuery.visible(games, tags: tags)
        XCTAssertEqual(visible.map(\.id), ["a", "b", "c", "d"])
    }

    func testStatsCountVisibleGamesOnly() {
        let c = GameQuery.counts(games, tags: tags)
        XCTAssertEqual(c, GameCounts(total: 4, playing: 1, completed: 2, backlog: 1))
    }

    func testDefaultSortIsNewestAdded() {
        let r = GameQuery.run(games, tags: tags, options: GameQueryOptions())
        XCTAssertEqual(ids(r), ["d", "a", "c", "b"])
        XCTAssertNil(r.first?.header)
    }

    func testFilterAndSearchOverTitlePlatformDeveloperGenres() {
        var o = GameQueryOptions()
        o.filter = .completed
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["a", "c"])
        o.filter = nil
        o.search = "remedy"
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["a"])
        o.search = "snes"
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["c"])
        o.search = "rpg"
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["c"])
        o.search = "chrono trig"
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["c"])
    }

    func testMissingValuesSortLastInBothDirections() {
        var o = GameQueryOptions(sort: .rating)
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["c", "a", "d", "b"])
        o.reverse = true
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["d", "a", "c", "b"])
        o = GameQueryOptions(sort: .year)
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["a", "b", "c", "d"])
        o.reverse = true
        XCTAssertEqual(ids(GameQuery.run(games, tags: tags, options: o)), ["c", "b", "a", "d"])
    }

    func testSectionsForPlatformYearAndRating() {
        let byPlatform = GameQuery.run(games, tags: tags, options: GameQueryOptions(sort: .platform))
        XCTAssertEqual(byPlatform.map(\.header), ["PC", "SNES"])
        XCTAssertEqual(byPlatform[0].games.map(\.id), ["a", "b", "d"])
        let byRating = GameQuery.run(games, tags: tags, options: GameQueryOptions(sort: .rating))
        XCTAssertEqual(byRating.map(\.header), ["10", "9", "7.5", "Unrated"])
        let byYear = GameQuery.run(games, tags: tags, options: GameQueryOptions(sort: .year))
        XCTAssertEqual(byYear.last?.header, "Unknown")
    }

    func testTitleSortIgnoresCaseAndAccents() {
        let list = [makeGame("1", "zelda"), makeGame("2", "Ägypten"), makeGame("3", "Banjo")]
        let r = GameQuery.run(list, tags: [], options: GameQueryOptions(sort: .title))
        XCTAssertEqual(ids(r), ["2", "3", "1"])
    }

    func testCompletedSortUsesTheDateString() {
        let r = GameQuery.run(games, tags: tags, options: GameQueryOptions(sort: .completed))
        XCTAssertEqual(ids(r), ["a", "c", "b", "d"])
    }

    func testUnratedCompletedAndReviseQueue() {
        var list = games
        list.append(makeGame("g", "Unrated Done", status: .completed))
        XCTAssertEqual(GameQuery.rateQueue(list, tags: tags).map(\.id), ["g"])
        XCTAssertEqual(GameQuery.rateQueue(games, tags: tags).map(\.id), [])
        XCTAssertEqual(GameQuery.reviseQueue(games, tags: tags).map(\.id), ["c", "a"])
    }

    func testPlatformsComeFromTheDataPlusTheWebList() {
        let p = GameQuery.platformChoices(games + [makeGame("x", "X", platform: "xboxsx")])
        XCTAssertEqual(Array(p.prefix(3)), ["PC", "iOS", "3DS"])
        XCTAssertTrue(p.contains("xboxsx"))
        XCTAssertTrue(p.contains("SNES"))
        XCTAssertEqual(p.filter { $0 == "PC" }.count, 1)
    }

    func testTagSummariesShowVisibleGamesAndUpToFourCovers() {
        let s = GameQuery.tagSummaries(games, tags: tags)
        XCTAssertEqual(s.map(\.tag.label), ["VN"])
        XCTAssertEqual(s.first?.games.map(\.id), ["d"])
    }

    func testDuplicateTitleIsFoundCaseInsensitively() {
        XCTAssertEqual(GameQuery.duplicate(of: "alan wake", in: games)?.id, "a")
        XCTAssertNil(GameQuery.duplicate(of: "Alan Wake 2", in: games))
    }

    func testCSVMatchesTheWebExport() {
        var g = makeGame("a", "Say \"Hi\"", platform: "PC", status: .completed, rating: 8, year: 2001, genres: ["A", "B"])
        g.playtime = GamePlaytime(story: 5, storySides: nil, completionist: 9)
        g.tags = ["VN"]
        g.addedDate = "2025-01-02"
        let csv = GameCSV.make([g])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}Title,Platform,Status,Rating,Year,Developer,Publisher,Genres,Format,Tags,HLTB Story,HLTB Sides,HLTB 100%,Added,Notes\n"))
        XCTAssertTrue(csv.hasSuffix(#""Say ""Hi""","PC","completed","8","2001","","","A; B","","VN","5","","9","2025-01-02","""#), csv)
    }

    func testSearchItemsSkipHiddenGames() {
        let items = GameSearch.items(games, tags: tags)
        XCTAssertEqual(items.map(\.id).sorted(), ["games:a", "games:b", "games:c", "games:d"])
        let a = items.first { $0.id == "games:a" }!
        XCTAssertEqual(a.section, .games)
        XCTAssertEqual(a.subtitle, "PC · 2010 · Completed")
        XCTAssertTrue(a.body.contains("Remedy"))
    }

    func testCoverSourcesPreferIGDBThenOwnCopy() {
        var g = makeGame("a", "A")
        XCTAssertEqual(GameCover.sources(g), [])
        g.cover = "cover_a.jpg"
        XCTAssertEqual(GameCover.sources(g), [.asset("cover_a.jpg")])
        g.coverUrl = "https://images.igdb.com/igdb/image/upload/t_cover_big/abc.jpg"
        XCTAssertEqual(GameCover.sources(g), [.remote(URL(string: "https://images.igdb.com/igdb/image/upload/t_cover_big/abc.jpg")!),
                                              .asset("cover_a.jpg")])
    }

    func testStarsAndDates() {
        XCTAssertEqual(GameFormat.ratingText(7.5), "7.5")
        XCTAssertEqual(GameFormat.ratingText(8), "8")
        XCTAssertEqual(GameFormat.ratingText(0), "Unrated")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome")!
        XCTAssertEqual(GameFormat.day(Date(timeIntervalSince1970: 1_800_000_000), calendar: cal), "2027-01-15")
        XCTAssertEqual(GameFormat.parseDay("2015-03-01", calendar: cal).map { cal.component(.month, from: $0) }, 3)
        XCTAssertNil(GameFormat.parseDay("", calendar: cal))
    }
}
