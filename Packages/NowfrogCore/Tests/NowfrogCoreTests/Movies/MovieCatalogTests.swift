import XCTest
@testable import NowfrogCore

final class MovieCatalogTests: XCTestCase {
    func catalog() throws -> MovieCatalog {
        let lists = try NowMoviesFormat.decodeManifest(Data(MoviesFixtures.manifest.utf8))
        return MovieCatalog(lists: lists, movies: [
            "favourites": try NowMoviesFormat.decodeList(Data(MoviesFixtures.favourites.utf8)),
            "watchlist": try NowMoviesFormat.decodeList(Data(MoviesFixtures.watchlist.utf8)),
            "seen_in_2025": try NowMoviesFormat.decodeList(Data(MoviesFixtures.seen2025.utf8)),
            "seen_before_2024": [MoviesFixtures.movie(603, "The Matrix", year: 1999, rating: "9", added: "2016-05-01")],
        ])
    }

    // MARK: Reading

    func testNavigationGroupsLikeTheWebApp() throws {
        let c = try catalog()
        XCTAssertEqual(c.favourites?.slug, "favourites")
        XCTAssertEqual(c.watchlist?.slug, "watchlist")
        XCTAssertEqual(c.watchedLists.map(\.slug), ["seen_before_2024", "seen_in_2025"], "sorted by slug")
        XCTAssertEqual(c.collections.map(\.slug), ["cronenberg", "legacy_list"], "manifest order")
        XCTAssertEqual(c.movies(in: "nope"), [])
        XCTAssertEqual(c.count(in: "seen_in_2025"), 3)
    }

    func testCrossListMapAndMergedRecord() throws {
        let c = try catalog()
        XCTAssertEqual(c.lists(containing: 603), ["favourites", "seen_in_2025", "seen_before_2024"], "manifest order")
        XCTAssertEqual(c.otherLists(containing: 603, excluding: "favourites").map(\.slug), ["seen_in_2025", "seen_before_2024"])
        XCTAssertEqual(c.screenshots(for: 603), ["screenshots/603/abc_IMG_1.png"])
        // The richest record wins for the detail screen (the favourites copy has no cast).
        XCTAssertEqual(c.record(603)?.cast.first?.name, "Keanu Reeves")
        XCTAssertNil(c.record(1))
    }

    func testSearchAcrossListsDedupesAndTags() throws {
        let c = try catalog()
        let hits = c.search("matrix")
        XCTAssertEqual(hits.map(\.movie.id), [603])
        XCTAssertEqual(Set(hits[0].lists), ["favourites", "seen_in_2025", "seen_before_2024"])
        XCTAssertEqual(c.search("k").count, 0, "needs two characters like the web overlay")
        XCTAssertEqual(c.search("keanu").map(\.movie.id).sorted(), [603, 9999])
    }

    func testWatchedUnionAndWatchEvents() throws {
        let c = try catalog()
        XCTAssertEqual(c.allWatched().map(\.id).sorted(), [105, 603, 9999])
        // Bug 20: a film seen in two years counts once in the total, but both watches count in the timeline.
        XCTAssertEqual(c.watchEvents().filter { $0.id == 603 }.compactMap(\.addedDate).sorted(), ["2016-05-01", "2025-02-01"])
    }

    func testSearchItemsForTheGlobalIndex() throws {
        let items = try catalog().searchItems()
        XCTAssertEqual(items.count, 5, "one per film")
        let matrix = try XCTUnwrap(items.first { $0.id == "movies:603" })
        XCTAssertEqual(matrix.section, .movies)
        XCTAssertEqual(matrix.title, "The Matrix")
        XCTAssertTrue(matrix.subtitle.contains("1999"))
        XCTAssertTrue(matrix.subtitle.contains("Favourites"))
        XCTAssertTrue(matrix.body.contains("Keanu Reeves"))
        XCTAssertNotNil(matrix.date)
    }

    // MARK: Changes applied locally (same rules as the server)

    func testAddNewFilmSetsDateAndTakesRatingFromOtherLists() throws {
        var c = try catalog()
        let snapshot = MoviesFixtures.movie(238, "Il Padrino", year: 1972)
        c.apply(.add(.init(list: "cronenberg", movie: snapshot, rating: nil, addedDate: "2026-12-08")))
        let added = try XCTUnwrap(c.movies(in: "cronenberg").first)
        XCTAssertEqual(added.addedDate, "2026-12-08")
        XCTAssertEqual(added.rating, "10", "rating from favourites")
    }

    func testReAddKeepsDateAndSyncsRatingEverywhere() throws {
        var c = try catalog()
        let snapshot = MoviesFixtures.movie(603, "The Matrix (refreshed)", year: 1999)
        c.apply(.add(.init(list: "seen_in_2025", movie: snapshot, rating: "8,5", addedDate: nil)))
        let m = try XCTUnwrap(c.movies(in: "seen_in_2025").first { $0.id == 603 })
        XCTAssertEqual(m.title, "The Matrix (refreshed)")
        XCTAssertEqual(m.addedDate, "2025-02-01")
        XCTAssertEqual(m.rating, "8.5")
        XCTAssertEqual(m.screenshots, ["screenshots/603/abc_IMG_1.png"])
        XCTAssertEqual(c.movies(in: "favourites").first { $0.id == 603 }?.rating, "8.5")
        XCTAssertEqual(c.movies(in: "seen_before_2024").first?.rating, "8.5")
    }

    func testMoveIsOneStepAndKeepsTheFilm() throws {
        var c = try catalog()
        c.apply(.move(.init(id: 155, from: "watchlist", to: "seen_in_2025", rating: "8", addedDate: "2026-12-07")))
        XCTAssertTrue(c.movies(in: "watchlist").isEmpty)
        let moved = try XCTUnwrap(c.movies(in: "seen_in_2025").first { $0.id == 155 })
        XCTAssertEqual(moved.title, "The Dark Knight")
        XCTAssertEqual(moved.rating, "8")
        XCTAssertEqual(moved.addedDate, "2026-12-07")
        // A film missing from the source is left alone (replayed or stale change).
        c.apply(.move(.init(id: 42, from: "watchlist", to: "favourites", rating: nil, addedDate: "2026-12-07")))
        XCTAssertNil(c.movies(in: "favourites").first { $0.id == 42 })
    }

    func testRemoveAndRemoveEverywhere() throws {
        var c = try catalog()
        c.apply(.remove(list: "favourites", id: 603))
        XCTAssertEqual(c.lists(containing: 603).sorted(), ["seen_before_2024", "seen_in_2025"])
        c.apply(.removeEverywhere(id: 603, deleteScreenshots: false))
        XCTAssertEqual(c.lists(containing: 603), [])
    }

    func testSetRatingAppliesToEveryList() throws {
        var c = try catalog()
        c.apply(.setRating(id: 603, rating: "7/10"))
        XCTAssertEqual(c.lists(containing: 603).compactMap { slug in c.movies(in: slug).first { $0.id == 603 }?.rating }, ["7", "7", "7"])
        c.apply(.setRating(id: 603, rating: nil))
        XCTAssertNil(c.record(603)?.rating)
    }

    func testSetAddedDateTouchesOnlyThatList() throws {
        var c = try catalog()
        c.apply(.setAddedDate(list: "seen_in_2025", id: 603, date: "2025-03-03"))
        XCTAssertEqual(c.movies(in: "seen_in_2025").first { $0.id == 603 }?.addedDate, "2025-03-03")
        XCTAssertEqual(c.movies(in: "seen_before_2024").first?.addedDate, "2016-05-01")
    }

    func testDeleteScreenshotRemovesItFromEveryList() throws {
        // Bug 10: the old server removed the path from one list only.
        var c = try catalog()
        c.apply(.add(.init(list: "favourites", movie: c.record(603)!, rating: nil, addedDate: nil)))
        XCTAssertEqual(c.movies(in: "favourites").first { $0.id == 603 }?.screenshots.count, 1)
        c.apply(.deleteScreenshot(id: 603, path: "screenshots/603/abc_IMG_1.png"))
        XCTAssertEqual(c.screenshots(for: 603), [])
    }

    func testListChanges() throws {
        var c = try catalog()
        c.apply(.createList(MovieList(slug: "horror", name: "Horror", description: "Boo", color: "#ff2d55")))
        XCTAssertEqual(c.list("horror")?.color, "#ff2d55")
        XCTAssertEqual(c.movies(in: "horror"), [])
        c.apply(.createList(MovieList(slug: "horror", color: "#000000")))
        XCTAssertEqual(c.list("horror")?.color, "#ff2d55", "creating an existing list changes nothing")

        c.apply(.updateList(slug: "horror", name: "", color: "#34c759", description: "Scary"))
        XCTAssertNil(c.list("horror")?.name)
        XCTAssertEqual(c.list("horror")?.color, "#34c759")
        XCTAssertEqual(c.list("horror")?.description, "Scary")

        c.apply(.reorderLists(["horror", "watchlist", "ghost"]))
        XCTAssertEqual(Array(c.lists.map(\.slug).prefix(3)), ["horror", "watchlist", "favourites"])

        c.apply(.deleteList(slug: "horror"))
        XCTAssertNil(c.list("horror"))
        c.apply(.deleteList(slug: "favourites"))
        XCTAssertNotNil(c.list("favourites"), "protected")
    }

    func testChangesRoundTripThroughPendingChange() throws {
        let changes: [MoviesChange] = [
            .add(.init(list: "x", movie: MoviesFixtures.movie(1, "A"), rating: "7", addedDate: "2026-01-01")),
            .move(.init(id: 1, from: "watchlist", to: "seen_in_2026", rating: nil, addedDate: "2026-01-02")),
            .remove(list: "x", id: 1),
            .removeEverywhere(id: 1, deleteScreenshots: true),
            .setRating(id: 1, rating: nil),
            .setAddedDate(list: "x", id: 1, date: "2026-01-03"),
            .uploadScreenshots(id: 1, files: ["a.jpg"]),
            .deleteScreenshot(id: 1, path: "screenshots/1/a.jpg"),
            .createList(MovieList(slug: "x", name: "X", description: "d", color: "#ffffff")),
            .updateList(slug: "x", name: nil, color: "#000000", description: nil),
            .deleteList(slug: "x"),
            .reorderLists(["b", "a"]),
            .refresh(ids: [1, 2]),
        ]
        for change in changes {
            let pending = try change.pendingChange(createdAt: Date(timeIntervalSince1970: 0))
            XCTAssertEqual(pending.service, .nowmovies)
            XCTAssertTrue(pending.kind.hasPrefix("movies."), pending.kind)
            XCTAssertEqual(try MoviesChange(pending), change)
        }
    }
}
