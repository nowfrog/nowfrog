import XCTest
@testable import NowfrogCore

/// With the full-screen cover there is no small cover to fly: Now Playing slides, opening and closing, whatever the
/// mini player measured (the big square is hidden behind the full cover, so a flight would shrink the cover on screen).
final class FullCoverPassageTests: XCTestCase {
    func testFullCoverNeverFlies() {
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .flight, fullCover: true), .slide)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .slide, fullCover: true), .slide)
        XCTAssertEqual(CoverFlight.closePassage(.fade, opened: .flight, fullCover: true), .fade)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .fade, fullCover: true), .fade)
    }

    func testWithoutFullCoverTheOpeningPassageCloses() {
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .flight, fullCover: false), .flight)
        XCTAssertEqual(CoverFlight.closePassage(.full, opened: .slide, fullCover: false), .slide)
    }

    func testEntranceWithFullCoverSlides() {
        XCTAssertEqual(CoverFlight.entrancePassage(opened: .flight, fullCover: true), .slide)
        XCTAssertEqual(CoverFlight.entrancePassage(opened: .flight, fullCover: false), .flight)
        XCTAssertEqual(CoverFlight.entrancePassage(opened: .fade, fullCover: true), .fade)
        XCTAssertEqual(CoverFlight.entrancePassage(opened: .slide, fullCover: true), .slide)
    }
}
