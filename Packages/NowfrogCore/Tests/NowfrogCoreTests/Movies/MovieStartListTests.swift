import XCTest
@testable import NowfrogCore

/// Movies › Settings › "Open On": which list the section shows when it opens.
final class MovieStartListTests: XCTestCase {
    private func catalog() -> MovieCatalog {
        MovieCatalog(lists: [
            MovieList(slug: "favourites"), MovieList(slug: "watchlist"), MovieList(slug: "seen_in_2024"),
            MovieList(slug: "seen_in_2025"), MovieList(slug: "cronenberg"),
        ])
    }

    func testRawValuesRoundTrip() {
        for choice: MovieStartList in [.lastOpened, .newestWatched, .list("watchlist"), .list("cronenberg")] {
            XCTAssertEqual(MovieStartList(rawValue: choice.rawValue), choice)
        }
        XCTAssertEqual(MovieStartList.lastOpened.rawValue, "", "the stored default keeps today's behaviour")
        XCTAssertEqual(MovieStartList(rawValue: ""), .lastOpened)
        XCTAssertEqual(MovieStartList(rawValue: "watchlist"), .list("watchlist"))
    }

    func testLastOpenedKeepsTheLastListOrFallsBack() {
        let c = catalog()
        XCTAssertEqual(c.startList(.lastOpened, lastOpened: "cronenberg")?.slug, "cronenberg")
        XCTAssertEqual(c.startList(.lastOpened, lastOpened: "")?.slug, "seen_in_2025", "first open: the newest diary")
        XCTAssertEqual(c.startList(.lastOpened, lastOpened: "deleted")?.slug, "seen_in_2025")
    }

    func testFixedListWinsOverTheLastOpened() {
        let c = catalog()
        XCTAssertEqual(c.startList(.list("watchlist"), lastOpened: "cronenberg")?.slug, "watchlist")
        XCTAssertEqual(c.startList(.list("seen_in_2024"), lastOpened: "")?.slug, "seen_in_2024")
    }

    func testNewestWatchedFollowsTheNewYear() {
        var c = catalog()
        XCTAssertEqual(c.startList(.newestWatched, lastOpened: "watchlist")?.slug, "seen_in_2025")
        c.lists.append(MovieList(slug: "seen_in_2026"))
        XCTAssertEqual(c.startList(.newestWatched, lastOpened: "watchlist")?.slug, "seen_in_2026")
    }

    func testMissingListFallsBackToTheLastOpenedThenTheDefault() {
        let c = catalog()
        XCTAssertEqual(c.startList(.list("deleted"), lastOpened: "cronenberg")?.slug, "cronenberg",
                       "a list that no longer exists: where the user was last")
        XCTAssertEqual(c.startList(.list("deleted"), lastOpened: "")?.slug, "seen_in_2025")
        let noDiary = MovieCatalog(lists: [MovieList(slug: "watchlist"), MovieList(slug: "favourites")])
        XCTAssertEqual(noDiary.startList(.newestWatched, lastOpened: "")?.slug, "favourites")
        XCTAssertNil(MovieCatalog().startList(.list("watchlist"), lastOpened: "watchlist"))
    }

    func testChoiceStillAvailable() {
        let c = catalog()
        XCTAssertTrue(c.isAvailable(.lastOpened))
        XCTAssertTrue(c.isAvailable(.newestWatched))
        XCTAssertTrue(c.isAvailable(.list("cronenberg")))
        XCTAssertFalse(c.isAvailable(.list("deleted")))
    }
}
