import XCTest
@testable import NowfrogCore

/// `nowfrog://` links the app opens (Info.plist CFBundleURLTypes): an item, or a whole section.
final class OpenLinkTests: XCTestCase {
    func testEveryItemRouteOpensAsThatItem() {
        let routes: [ItemRoute] = [
            .book("9f1c"), .movie(603, list: "watchlist"), .tvEpisode(show: "s1", episode: "1x02"),
            .rssArticle("https://example.com/a?b=1&c=2"), .reminder(UUID()), .financeAccount(UUID()),
            .explorePhoto("p1"), .smileMedia("k1"), .presence("scholar"),
        ]
        for r in routes {
            XCTAssertEqual(OpenLink(url: r.url), .item(r), r.string)
        }
    }

    func testWhatAssistantRoutesProduceOpens() throws {
        let route = try XCTUnwrap(AssistantRoutes.route(searchID: "books:9f1c"))
        XCTAssertEqual(OpenLink(string: route.string), .item(route))
    }

    func testASectionAloneOpensTheSection() {
        XCTAssertEqual(OpenLink(string: "nowfrog://open/books"), .section(.books))
        XCTAssertEqual(OpenLink(string: "nowfrog://open/books/"), .section(.books))
        XCTAssertEqual(OpenLink(string: "nowfrog://open/voiceMemos"), .section(.voiceMemos))
    }

    func testSchemeAndHostAreCaseInsensitive() {
        XCTAssertEqual(OpenLink(string: "NowFrog://Open/books/9f1c"), .item(.book("9f1c")))
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(OpenLink(string: "https://open/books/1"))
        XCTAssertNil(OpenLink(string: "nowfrog://other/books/1"))
        XCTAssertNil(OpenLink(string: "nowfrog://open/unknown"))
        XCTAssertNil(OpenLink(string: "nowfrog://open/"))
        XCTAssertNil(OpenLink(string: "nowfrog://youtube.bundle.js"))
        XCTAssertNil(OpenLink(string: "nowfrog://open/books/1/2"))
    }
}
