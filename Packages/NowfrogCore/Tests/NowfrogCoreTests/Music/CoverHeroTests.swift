import XCTest
@testable import NowfrogCore

/// SF `visual/coverHero.test.ts` (CSS gradient strings replaced by their stops) and `parallax.test.ts`.
final class CoverHeroTests: XCTestCase {
    func eq(_ m: CoverHero.Motion, _ ty: Double, _ s: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(m.translateY, ty, file: file, line: line); XCTAssertEqual(m.scale, s, file: file, line: line)
    }
    func testMotionAtRest() { eq(CoverHero.motion(scrolled: 0, height: 390, elastic: true), 0, 1); eq(CoverHero.motion(scrolled: 0, height: 390, elastic: false), 0, 1) }
    func testMotionScrollUpStaysOnScreen() { eq(CoverHero.motion(scrolled: 120, height: 390, elastic: true), 120, 1); eq(CoverHero.motion(scrolled: 120, height: 390, elastic: false), 120, 1) }
    func testMotionPullStretches() {
        let h = 390.0, pull = 80.0, m = CoverHero.motion(scrolled: -pull, height: h, elastic: true)
        XCTAssertEqual(m.scale, (h + pull) / h, accuracy: 1e-9)
        XCTAssertEqual(pull + m.translateY - (m.scale - 1) * h / 2, 0, accuracy: 1e-9)
        XCTAssertEqual(pull + m.translateY + (m.scale - 1) * h / 2, pull, accuracy: 1e-9)
    }
    func testMotionNoElastic() { eq(CoverHero.motion(scrolled: -80, height: 390, elastic: false), 0, 1) }
    func testMotionInvalid() { eq(CoverHero.motion(scrolled: .nan, height: 390, elastic: true), 0, 1); eq(CoverHero.motion(scrolled: -50, height: 0, elastic: true), 0, 1) }

    func testScrollEffects() {
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: 0, range: 200).blur, 0)
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: -60, range: 200).dim, 0)
        let half = CoverHero.scrollEffects(scrolled: 100, range: 200)
        XCTAssertEqual(half.blur, 0.5, accuracy: 1e-9); XCTAssertEqual(half.dim, CoverHero.maxDim / 2, accuracy: 1e-9)
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: 200, range: 200).dim, CoverHero.maxDim)
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: 5000, range: 200).blur, 1)
        XCTAssertGreaterThan(CoverHero.maxDim, 0); XCTAssertLessThanOrEqual(CoverHero.maxDim, 0.4)
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: .nan, range: 200).blur, 0)
        XCTAssertEqual(CoverHero.scrollEffects(scrolled: 100, range: 0).blur, 0)
    }
    func testTopBarProgress() {
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 0, buttonsBottom: 400, range: 24), 0)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 376, buttonsBottom: 400, range: 24), 0)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 388, buttonsBottom: 400, range: 24), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 400, buttonsBottom: 400, range: 24), 1)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 900, buttonsBottom: 400, range: 24), 1)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: .nan, buttonsBottom: 400, range: 24), 0)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 500, buttonsBottom: .nan, range: 24), 0)
    }
    func testTopBarBackground() {
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 0, titleTop: 150, buttonsBottom: 250), 0)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 150, titleTop: 150, buttonsBottom: 250), 0)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 200, titleTop: 150, buttonsBottom: 250), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 250, titleTop: 150, buttonsBottom: 250), 1)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 900, titleTop: 150, buttonsBottom: 250), 1)
        XCTAssertEqual(CoverHero.topBarProgress(scrolled: 226, buttonsBottom: 250, range: 24), 0)
        XCTAssertGreaterThan(CoverHero.topBarBackgroundProgress(scrolled: 226, titleTop: 150, buttonsBottom: 250), 0.7)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 500, titleTop: 150, buttonsBottom: .nan), 0)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: .nan, titleTop: 150, buttonsBottom: 250), 0)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 99, titleTop: 150, buttonsBottom: 100), 0)
        XCTAssertEqual(CoverHero.topBarBackgroundProgress(scrolled: 100, titleTop: 150, buttonsBottom: 100), 1)
    }
    func testConstantsAndSpacer() {
        XCTAssertEqual(CoverHero.topScrimAlpha, 0.25); XCTAssertEqual(CoverHero.topScrimBelow, 20)
        XCTAssertEqual(CoverHero.spacerHeight(coverSize: 393, top: 103), 393 - 103 - CoverHero.textOverlap)
        XCTAssertEqual(CoverHero.spacerHeight(coverSize: 100, top: 200), 0)
    }
    func testFadeStops() {
        let title = CoverHero.fadeAbove / (CoverHero.fadeAbove + CoverHero.fadeSolid)
        let stops = CoverHero.fadeStops()
        XCTAssertEqual(stops.first { abs($0.location - title) < 1e-9 }?.alpha, CoverHero.fadeTitleAlpha)
        XCTAssertGreaterThanOrEqual(CoverHero.fadeTitleAlpha, 0.8)
        XCTAssertEqual(stops.first?.alpha, 0); XCTAssertEqual(stops.first?.location, 0)
        XCTAssertEqual(stops.last?.alpha, 1); XCTAssertEqual(stops.last?.location, 1)
        for i in 1..<stops.count {
            XCTAssertGreaterThanOrEqual(stops[i].alpha, stops[i - 1].alpha); XCTAssertGreaterThan(stops[i].location, stops[i - 1].location)
        }
    }
    func testFullCover() {
        let g = CoverHero.fullCoverGeometry(screenWidth: 393, titleTop: 476)
        XCTAssertEqual(g.side, 476 + CoverHero.fullCoverBelowTitle); XCTAssertGreaterThan(g.side, 393)
        for (w, top) in [(393.0, 476.0), (430, 200), (393, .nan), (393, -5)] {
            let g = CoverHero.fullCoverGeometry(screenWidth: w, titleTop: top)
            XCTAssertGreaterThan(g.fadeBottom, g.side); XCTAssertEqual(g.fadeBottom - g.fadeTop, CoverHero.fullCoverFadeBand)
            XCTAssertGreaterThanOrEqual(g.side, w)
        }
        XCTAssertEqual(CoverHero.fullCoverGeometry(screenWidth: 393, titleTop: .nan).side, 393)
        XCTAssertEqual(CoverHero.fullCoverGeometry(screenWidth: 430, titleTop: 200).side, 430)
    }
    func testHeaderMotion() {
        eq(CoverHero.headerMotion(scrolled: 0, height: 300, parallax: true), 0, 1); eq(CoverHero.headerMotion(scrolled: 0, height: 300, parallax: false), 0, 1)
        XCTAssertEqual(CoverHero.headerParallax, 0.5)
        eq(CoverHero.headerMotion(scrolled: 100, height: 300, parallax: true), 50, 1)
        eq(CoverHero.headerMotion(scrolled: 600, height: 300, parallax: true), 300, 1)
        eq(CoverHero.headerMotion(scrolled: 100, height: 300, parallax: false), 0, 1)
        let h = 300.0, pull = 60.0, m = CoverHero.headerMotion(scrolled: -pull, height: h, parallax: true)
        XCTAssertEqual(m.scale, (h + pull) / h, accuracy: 1e-9); XCTAssertEqual(m.translateY, -pull / 2)
        XCTAssertEqual(pull + m.translateY - (m.scale - 1) * h / 2, 0, accuracy: 1e-9)
        XCTAssertEqual(CoverHero.headerMotion(scrolled: -30, height: 300, parallax: false), CoverHero.headerMotion(scrolled: -30, height: 300, parallax: true))
        eq(CoverHero.headerMotion(scrolled: .nan, height: 300, parallax: true), 0, 1)
        eq(CoverHero.headerMotion(scrolled: -50, height: 0, parallax: true), 0, 1)
        eq(CoverHero.headerMotion(scrolled: -50, height: -10, parallax: true), 0, 1)
        eq(CoverHero.headerMotion(scrolled: 50, height: .infinity, parallax: true), 0, 1)
    }
}
