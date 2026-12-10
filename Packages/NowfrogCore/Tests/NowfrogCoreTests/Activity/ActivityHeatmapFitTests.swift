import XCTest
@testable import NowfrogCore

final class ActivityHeatmapFitTests: XCTestCase {
    /// Width the visible columns take: n squares and the n - 1 gaps between them.
    private func used(_ fit: ActivityHeatmapFit, gap: Double = 3) -> Double {
        Double(fit.visible) * fit.cell + Double(fit.visible - 1) * gap
    }

    func testIPhoneWidthShowsTheColumnsThatFitAndFillsItExactly() {
        // 375 pt iPhone: 16 pt page padding, 16 pt card padding, ~31 pt of weekday labels.
        let fit = ActivityHeatmapFit.make(width: 280, total: 53, preferred: 14)
        XCTAssertEqual(fit.visible, 16)
        XCTAssertEqual(fit.cell, 283.0 / 16 - 3, accuracy: 0.0001)
        XCTAssertEqual(used(fit), 280, accuracy: 0.0001)
        XCTAssertTrue(fit.scrolls)
        XCTAssertEqual(fit.contentWidth, 53 * fit.cell + 52 * 3, accuracy: 0.0001)
    }

    func testEveryWidthIsFilledWithSquaresNoSmallerThanPreferred() {
        for preferred in [12.0, 13, 14, 15, 16] {
            for w in stride(from: 150.0, through: 685, by: 0.5) {
                let fit = ActivityHeatmapFit.make(width: w, total: 53, preferred: preferred)
                XCTAssertEqual(used(fit), w, accuracy: 0.0001, "width \(w) preferred \(preferred)")
                XCTAssertLessThanOrEqual(fit.visible, 53)
                XCTAssertGreaterThanOrEqual(fit.cell, preferred - 0.0001, "width \(w)")
                // One more column would not have fitted at the preferred size.
                XCTAssertGreaterThan(Double(fit.visible + 1) * (preferred + 3) - 3, w, "width \(w)")
            }
        }
    }

    func testAllWeeksShownWhenTheyFitAtTheMinimumSize() {
        // 53 × 10 + 52 × 3 = 686.
        let exact = ActivityHeatmapFit.make(width: 686, total: 53, preferred: 14)
        XCTAssertEqual(exact.visible, 53)
        XCTAssertEqual(exact.cell, 10, accuracy: 0.0001)
        XCTAssertFalse(exact.scrolls)

        let wide = ActivityHeatmapFit.make(width: 1000, total: 53, preferred: 14)
        XCTAssertEqual(wide.visible, 53)
        XCTAssertEqual(used(wide), 1000, accuracy: 0.0001)
        XCTAssertEqual(wide.contentWidth, 1000, accuracy: 0.0001)

        // Just under: back to scrolling at the preferred size, never squeezing 53 columns below the minimum.
        let under = ActivityHeatmapFit.make(width: 685, total: 53, preferred: 14)
        XCTAssertEqual(under.visible, 40)
        XCTAssertTrue(under.scrolls)
        XCTAssertGreaterThanOrEqual(under.cell, 14)
    }

    func testFewColumnsStretchToTheWidth() {
        let fit = ActivityHeatmapFit.make(width: 280, total: 5, preferred: 14)
        XCTAssertEqual(fit.visible, 5)
        XCTAssertEqual(used(fit), 280, accuracy: 0.0001)
        XCTAssertFalse(fit.scrolls)
    }

    func testTinyAndUnknownWidths() {
        // Before the first layout pass: the preferred size, one column, nothing to divide.
        let unknown = ActivityHeatmapFit.make(width: 0, total: 53, preferred: 14)
        XCTAssertEqual(unknown.cell, 14)
        XCTAssertEqual(unknown.visible, 1)
        XCTAssertEqual(ActivityHeatmapFit.make(width: -5, total: 53, preferred: 14), unknown)

        // Narrower than one preferred square: one square, as wide as there is room.
        let tiny = ActivityHeatmapFit.make(width: 8, total: 53, preferred: 14)
        XCTAssertEqual(tiny.visible, 1)
        XCTAssertEqual(tiny.cell, 8, accuracy: 0.0001)

        let none = ActivityHeatmapFit.make(width: 280, total: 0, preferred: 14)
        XCTAssertEqual(none.visible, 0)
        XCTAssertEqual(none.cell, 14)
        XCTAssertEqual(none.contentWidth, 0)
    }

    func testCustomGap() {
        let fit = ActivityHeatmapFit.make(width: 300, total: 53, preferred: 12, gap: 2)
        XCTAssertEqual(fit.visible, 21) // floor(302 / 14)
        XCTAssertEqual(used(fit, gap: 2), 300, accuracy: 0.0001)
        XCTAssertEqual(fit.gap, 2)
    }
}
