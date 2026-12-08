import XCTest
@testable import NowfrogCore

/// M3 review fixes: close mode, visible cover square, big cover while loading, flyer target following the drag.
final class NowPlayingFixTests: XCTestCase {
    let w = WindowSize(width: 390, height: 844)

    // #2 SF player.tsx:341 closeMode = transitions === 'fade' ? 'fade' : passage
    func testCloseFadesWhenTransitionsTurnedFadeWhileOpen() {
        XCTAssertEqual(CoverFlight.closePassage(.fade, opened: .flight), .fade)
        XCTAssertEqual(CoverFlight.closePassage(.fade, opened: .slide), .fade)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .flight), .flight)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .slide), .slide)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .fade), .fade)
    }

    // #5 SF player.tsx:927-951 squareAt(centre, side × (big ? 1 : 0.8))
    func testRestingCoverIsTheVisibleSquare() {
        let box = FlightRect(x: 28, y: 100, width: 319, height: 267)
        XCTAssertEqual(CoverFlight.restingCover(box: box, side: 267, big: true), FlightRect(x: 54, y: 100, width: 267, height: 267))
        let paused = CoverFlight.restingCover(box: box, side: 267, big: false)
        XCTAssertEqual(paused.width, 213.6, accuracy: 1e-9)
        XCTAssertEqual(paused.midX, box.midX, accuracy: 1e-9)
        XCTAssertEqual(paused.midY, box.midY, accuracy: 1e-9)
    }

    // SF coverSideFor: round(min(width − 56, height × 0.4))
    func testCoverSide() {
        XCTAssertEqual(CoverFlight.coverSide(w), 334)
        XCTAssertEqual(CoverFlight.coverSide(WindowSize(width: 375, height: 667)), 267)
        XCTAssertEqual(CoverFlight.coverSide(WindowSize(width: 430, height: 932)), 373)
    }

    // #7 SF player.tsx:903 big = playing || loading
    func testCoverStaysBigWhileLoading() {
        XCTAssertTrue(CoverFlight.coverIsBig(.playing))
        XCTAssertTrue(CoverFlight.coverIsBig(.loading))
        XCTAssertFalse(CoverFlight.coverIsBig(.paused))
        XCTAssertFalse(CoverFlight.coverIsBig(.idle))
        XCTAssertFalse(CoverFlight.coverIsBig(.error))
    }

    // #3 the flyer goes to the cover offset by the sheet's drag (SF offsetRect(target, 0, dragY)); no cover yet → it
    // holds on the mini artwork
    func testFlyerFollowsTheDraggedSheet() {
        let mini = FlightRect(x: 20, y: 780, width: 40, height: 40)
        let cover = FlightRect(x: 28, y: 150, width: 334, height: 334)
        XCTAssertEqual(CoverFlight.flyerRect(mini: mini, cover: nil, dragY: 0, t: 0.7), mini)
        XCTAssertEqual(CoverFlight.flyerRect(mini: mini, cover: cover, dragY: 0, t: 0), mini)
        XCTAssertEqual(CoverFlight.flyerRect(mini: mini, cover: cover, dragY: 120, t: 1), FlightRect(x: 28, y: 270, width: 334, height: 334))
        let mid = CoverFlight.flyerRect(mini: mini, cover: cover, dragY: 100, t: 0.5)
        XCTAssertEqual(mid.y, (780 + 250) / 2, accuracy: 1e-9)
    }
}
