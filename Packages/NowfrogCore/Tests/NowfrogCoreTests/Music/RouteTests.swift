import XCTest
@testable import NowfrogCore

final class RouteTests: XCTestCase {
    func testSeedSurvivesRoundTrip() throws {
        let r = MusicRoute.album(id: "MPREb_1", seed: AlbumSummary(id: "MPREb_1", title: "A", artists: ["X"], artworkUrl: "u"))
        let back = try JSONDecoder().decode(MusicRoute.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
    }

    /// SF `src/core/visual/tabChrome.ts` dark routes: album, playlist, liked, mix, ytplaylist, stats.
    func testDarkChrome() {
        XCTAssertTrue(MusicRoute.album(id: "a", seed: nil).isDarkChrome)
        XCTAssertTrue(MusicRoute.playlist(id: 1).isDarkChrome)
        XCTAssertTrue(MusicRoute.liked.isDarkChrome)
        XCTAssertTrue(MusicRoute.ytplaylist(id: "p", seed: nil).isDarkChrome)
        XCTAssertFalse(MusicRoute.artist(id: "a", seed: nil).isDarkChrome)
        XCTAssertFalse(MusicRoute.discography(artistId: "a", ref: "r", title: "t").isDarkChrome)
        // SF: Profile and Stats don't darken the tab bar (only the CoverHero pages do), even if Stats is always dark
        XCTAssertFalse(MusicRoute.profile.isDarkChrome)
        XCTAssertFalse(MusicRoute.stats.isDarkChrome)
        XCTAssertFalse(MusicRoute.darkChrome(path: []))
        XCTAssertTrue(MusicRoute.darkChrome(path: [.artist(id: "a", seed: nil), .album(id: "b", seed: nil)]))
        XCTAssertFalse(MusicRoute.darkChrome(path: [.album(id: "b", seed: nil), .artist(id: "a", seed: nil)]))
        XCTAssertTrue(MusicRoute.mix(id: "daily:1").isDarkChrome)
        XCTAssertFalse(MusicRoute.mood(params: "p", title: "Relax").isDarkChrome)
    }

    func testDiscoveryRoutesRoundTrip() throws {
        for r in [MusicRoute.mix(id: "weekly"), .mood(params: "ggMPOg1", title: "Relax")] {
            XCTAssertEqual(try JSONDecoder().decode(MusicRoute.self, from: JSONEncoder().encode(r)), r)
        }
    }

    // SF `tapGuard.test.ts`
    func testFirstTapAccepted() { var g = TapGuard(); XCTAssertTrue(g.accept(1000)) }
    func testSecondTapWithinIntervalDropped() {
        var g = TapGuard()
        XCTAssertTrue(g.accept(1000)); XCTAssertFalse(g.accept(1000)); XCTAssertFalse(g.accept(1499))
    }
    func testAcceptedAgainAfterInterval() {
        var g = TapGuard()
        XCTAssertTrue(g.accept(1000)); XCTAssertTrue(g.accept(1500)); XCTAssertFalse(g.accept(1700))
    }
    func testDroppedTapsDoNotExtend() {
        var g = TapGuard()
        XCTAssertTrue(g.accept(0)); XCTAssertFalse(g.accept(300)); XCTAssertFalse(g.accept(450)); XCTAssertTrue(g.accept(500))
    }
    func testClockGoingBack() {
        var g = TapGuard()
        XCTAssertTrue(g.accept(10_000)); XCTAssertTrue(g.accept(2_000)); XCTAssertFalse(g.accept(2_100))
    }
    func testInterval() { XCTAssertEqual(TapGuard.navigationIntervalMs, 500) }
}
