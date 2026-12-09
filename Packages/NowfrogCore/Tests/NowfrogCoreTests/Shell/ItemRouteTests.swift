import XCTest
@testable import NowfrogCore

final class ItemRouteTests: XCTestCase {
    func testRoundTripForEverySection() {
        for section in AppSection.allCases {
            let r = ItemRoute(section: section, id: "abc-123")
            XCTAssertEqual(ItemRoute(string: r.string), r, "\(section)")
            XCTAssertEqual(ItemRoute(url: r.url), r, "\(section)")
        }
    }

    func testTextForm() {
        XCTAssertEqual(ItemRoute.book("9f1c").string, "nowfrog://open/books/9f1c")
        XCTAssertEqual(ItemRoute.movie(603, list: "watchlist").string, "nowfrog://open/movies/603?ctx=watchlist")
    }

    func testIdsWithReservedCharactersSurvive() {
        // RSS article ids are often the article URL; a list slug can hold anything.
        let id = "https://example.com/a/b?c=1&d=2#frag ü"
        let r = ItemRoute(section: .rss, id: id, context: "x/y?z=1&ctx=2")
        let parsed = ItemRoute(string: r.string)
        XCTAssertEqual(parsed?.id, id)
        XCTAssertEqual(parsed?.context, "x/y?z=1&ctx=2")
        XCTAssertFalse(r.string.dropFirst("nowfrog://open/".count).contains("#"))
    }

    func testRejectsWhatIsNotARoute() {
        XCTAssertNil(ItemRoute(string: "https://open/books/1"))
        XCTAssertNil(ItemRoute(string: "nowfrog://other/books/1"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/unknown/1"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/books/"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/books"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/books/1/2"))
        XCTAssertNil(ItemRoute(string: ""))
    }

    func testUnknownQueryItemsAreIgnoredAndEmptyContextIsNil() {
        XCTAssertEqual(ItemRoute(string: "nowfrog://open/games/g1?foo=bar"), ItemRoute.game("g1"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/games/g1?ctx=")?.context)
    }

    func testSearchIDSplitsAtTheFirstColon() {
        let r = ItemRoute(searchID: "rss:https://example.com/x:y")
        XCTAssertEqual(r?.section, .rss)
        XCTAssertEqual(r?.id, "https://example.com/x:y")
        XCTAssertNil(ItemRoute(searchID: "nosection"))
        XCTAssertNil(ItemRoute(searchID: "books:"))
        XCTAssertNil(ItemRoute(searchID: "planets:1"))
    }

    func testTypedAccessors() {
        let u = UUID()
        XCTAssertEqual(ItemRoute.counter(u).uuid, u)
        XCTAssertEqual(ItemRoute.reminder(u).uuid, u)
        XCTAssertEqual(ItemRoute.subscription(u).uuid, u)
        XCTAssertEqual(ItemRoute.voiceMemo(u).uuid, u)
        XCTAssertEqual(ItemRoute.shopItem(42).intID, 42)
        XCTAssertEqual(ItemRoute.movie(603, list: nil).intID, 603)
        XCTAssertNil(ItemRoute.movie(603, list: nil).context)
        XCTAssertNil(ItemRoute.book("abc").intID)
        XCTAssertNil(ItemRoute.book("abc").uuid)

        let start = Date(timeIntervalSince1970: 1_765_000_000)
        let e = ItemRoute.event(u, start: start)
        XCTAssertEqual(e.section, .calendar)
        XCTAssertEqual(e.uuid, u)
        XCTAssertEqual(e.contextDate, start)
        XCTAssertEqual(ItemRoute(string: e.string)?.contextDate, start)
    }

    func testSheetsAndPrivacy() {
        XCTAssertTrue(ItemRoute.reminder(UUID()).opensAsSheet)
        XCTAssertTrue(ItemRoute.subscription(UUID()).opensAsSheet)
        XCTAssertTrue(ItemRoute.book("b").opensAsSheet)
        XCTAssertTrue(ItemRoute.event(UUID(), start: Date()).opensAsSheet)
        XCTAssertFalse(ItemRoute.game("g").opensAsSheet)
        XCTAssertFalse(ItemRoute.movie(1, list: nil).opensAsSheet)
        XCTAssertTrue(ItemRoute(section: .journal, id: "e1").isPrivate)
        XCTAssertTrue(ItemRoute(section: .exploreit, id: "e1").isPrivate)
        XCTAssertTrue(ItemRoute(section: .smileai, id: "e1").isPrivate)
        XCTAssertFalse(ItemRoute.game("g").isPrivate)
    }
}
