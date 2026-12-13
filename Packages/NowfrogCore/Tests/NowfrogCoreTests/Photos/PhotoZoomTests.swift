import XCTest
@testable import NowfrogCore

final class PhotoZoomTests: XCTestCase {
    func testLadderOrder() {
        XCTAssertEqual(PhotoZoom.ladder(), [.all(columns: 3), .all(columns: 5), .all(columns: 7), .all(columns: 9), .months, .years])
        XCTAssertEqual(PhotoZoom.ladder(cards: false), [.all(columns: 3), .all(columns: 5), .all(columns: 7), .all(columns: 9)])
    }

    func testNeighboursWalkTheLadderBothWays() {
        XCTAssertEqual(PhotoZoom.neighbour(of: .all(columns: 3), out: true), .all(columns: 5))
        XCTAssertEqual(PhotoZoom.neighbour(of: .all(columns: 9), out: true), .months)
        XCTAssertEqual(PhotoZoom.neighbour(of: .months, out: true), .years)
        XCTAssertNil(PhotoZoom.neighbour(of: .years, out: true))
        XCTAssertEqual(PhotoZoom.neighbour(of: .years, out: false), .months)
        XCTAssertEqual(PhotoZoom.neighbour(of: .months, out: false), .all(columns: 9))
        XCTAssertNil(PhotoZoom.neighbour(of: .all(columns: 3), out: false))
        // A collection's grid (no cards) stops at 9.
        XCTAssertNil(PhotoZoom.neighbour(of: .all(columns: 9), out: true, cards: false))
        // A stored count off the steps snaps first.
        XCTAssertEqual(PhotoZoom.neighbour(of: .all(columns: 4), out: true), .all(columns: 5))
    }

    func testReleasedNeedsTheThresholdAndMovesOneLevel() {
        XCTAssertNil(PhotoZoom.released(at: .all(columns: 5), scale: 0.95))
        XCTAssertNil(PhotoZoom.released(at: .all(columns: 5), scale: 1.05))
        XCTAssertEqual(PhotoZoom.released(at: .all(columns: 5), scale: 0.3), .all(columns: 7))
        XCTAssertEqual(PhotoZoom.released(at: .all(columns: 5), scale: 3), .all(columns: 3))
        XCTAssertEqual(PhotoZoom.released(at: .all(columns: 9), scale: 0.8), .months)
        XCTAssertEqual(PhotoZoom.released(at: .months, scale: 0.8), .years)
        XCTAssertEqual(PhotoZoom.released(at: .months, scale: 1.2), .all(columns: 9))
        XCTAssertEqual(PhotoZoom.released(at: .years, scale: 1.2), .months)
        XCTAssertNil(PhotoZoom.released(at: .years, scale: 0.5))
        XCTAssertNil(PhotoZoom.released(at: .all(columns: 3), scale: 2))
    }

    func testLiveBounds() {
        let five = PhotoZoom.liveBounds(of: .all(columns: 5))
        XCTAssertEqual(five.upper, 5.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(five.lower, 5.0 / 7, accuracy: 1e-9)
        let three = PhotoZoom.liveBounds(of: .all(columns: 3))
        XCTAssertEqual(three.upper, 1)
        let nine = PhotoZoom.liveBounds(of: .all(columns: 9))
        XCTAssertEqual(nine.lower, 1 / PhotoZoom.cardStretch, accuracy: 1e-9)
        XCTAssertEqual(PhotoZoom.liveBounds(of: .all(columns: 9), cards: false).lower, 1)
        let years = PhotoZoom.liveBounds(of: .years)
        XCTAssertEqual(years.lower, 1)
        XCTAssertEqual(years.upper, PhotoZoom.cardStretch)
        let months = PhotoZoom.liveBounds(of: .months)
        XCTAssertEqual(months.lower, 1 / PhotoZoom.cardStretch, accuracy: 1e-9)
        XCTAssertEqual(months.upper, PhotoZoom.cardStretch)
    }

    func testRubberBand() {
        XCTAssertEqual(PhotoZoom.rubberBand(1.2, lower: 0.8, upper: 1.5), 1.2)
        XCTAssertEqual(PhotoZoom.rubberBand(2.5, lower: 0.8, upper: 1.5), 1.7, accuracy: 1e-9)
        XCTAssertEqual(PhotoZoom.rubberBand(0.3, lower: 0.8, upper: 1.5), 0.7, accuracy: 1e-9)
        XCTAssertEqual(PhotoZoom.rubberBand(-10, lower: 0.8, upper: 1.5), 0.25)
    }

    func testAnchoredOffsetKeepsThePointUnderTheFingers() {
        // Block 1000...1400, its middle (1200) at 300 pt from the top: offset 900.
        XCTAssertEqual(PhotoZoom.anchoredOffset(blockMinY: 1000, blockHeight: 400, fraction: 0.5, screenY: 300,
                                                minOffset: -100, maxOffset: 5000), 900)
        // Clamped at the top and the bottom of the scrollable range.
        XCTAssertEqual(PhotoZoom.anchoredOffset(blockMinY: 0, blockHeight: 100, fraction: 0, screenY: 400,
                                                minOffset: -100, maxOffset: 5000), -100)
        XCTAssertEqual(PhotoZoom.anchoredOffset(blockMinY: 9000, blockHeight: 100, fraction: 1, screenY: 0,
                                                minOffset: -100, maxOffset: 5000), 5000)
        // Content shorter than the screen: the top wins.
        XCTAssertEqual(PhotoZoom.anchoredOffset(blockMinY: 50, blockHeight: 10, fraction: 1, screenY: 0,
                                                minOffset: -100, maxOffset: -300), -100)
    }

    func testFractionRoundTrip() {
        let f = PhotoZoom.fraction(at: 1300, blockMinY: 1000, blockHeight: 400)
        XCTAssertEqual(f, 0.75)
        XCTAssertEqual(PhotoZoom.fraction(at: 10, blockMinY: 1000, blockHeight: 400), 0)
        XCTAssertEqual(PhotoZoom.fraction(at: 5000, blockMinY: 1000, blockHeight: 400), 1)
        XCTAssertEqual(PhotoZoom.fraction(at: 5, blockMinY: 0, blockHeight: 0), 0)
        // A point read at the fraction of one block and written at the same fraction of another stays at its screen y.
        let off = PhotoZoom.anchoredOffset(blockMinY: 200, blockHeight: 190, fraction: f, screenY: 420,
                                           minOffset: -1000, maxOffset: 10000)
        XCTAssertEqual(200 + f * 190 - off, 420, accuracy: 1e-9)
    }

    func testGridBlock() {
        // 9 columns, cells 43 wide 1 apart: positions 10...30 are rows 1...3.
        let b = PhotoZoom.gridBlock(first: 10, last: 30, columns: 9, side: 43, spacing: 1)
        XCTAssertEqual(b.minY, 44)
        XCTAssertEqual(b.height, 3 * 44 - 1)
        let one = PhotoZoom.gridBlock(first: 4, last: 4, columns: 5, side: 80, spacing: 1)
        XCTAssertEqual(one.minY, 0)
        XCTAssertEqual(one.height, 80)
    }

    func testCardStack() {
        let s = PhotoCardStack(heights: [44, 190, 190, 44, 190], spacing: 12, top: 0, bottom: 12)
        XCTAssertEqual(s.minY(0), 0)
        XCTAssertEqual(s.minY(1), 56)
        XCTAssertEqual(s.minY(2), 258)
        XCTAssertEqual(s.maxY(4), s.minY(4) + 190)
        XCTAssertEqual(s.contentHeight, s.maxY(4) + 12)
        XCTAssertEqual(s.row(at: -50), 0)
        XCTAssertEqual(s.row(at: 55), 0)
        XCTAssertEqual(s.row(at: 56), 1)
        XCTAssertEqual(s.row(at: 10_000), 4)
        XCTAssertEqual(s.rows(from: 250, to: 300), 2...2)
        XCTAssertEqual(s.rows(from: 0, to: 300), 0...2)
        XCTAssertNil(PhotoCardStack(heights: [], spacing: 12, top: 12, bottom: 12).row(at: 0))
        XCTAssertEqual(PhotoCardStack(heights: [], spacing: 12, top: 12, bottom: 12).contentHeight, 24)
    }
}
