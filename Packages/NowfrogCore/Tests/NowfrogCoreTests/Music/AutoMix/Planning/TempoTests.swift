import XCTest
@testable import NowfrogCore

// SF src/core/automix/tempo.test.ts (8 cases).
final class TempoTests: XCTestCase {
    typealias T = AutoMixTempo
    /// Overlap at 1.05 from 100 to 115, then a ramp to 1 by 125.
    private let points = [RatePoint(at: 100, rate: 1.05), RatePoint(at: 115, rate: 1.05), RatePoint(at: 125, rate: 1)]

    func testStretchLag() {
        XCTAssertEqual(T.stretchLagSec, 0.08)
    }

    // rateAt
    func testPiecewiseLinearConstantBeforeFirstAndAfterLast() {
        XCTAssertEqual(T.rateAt(points, 50), 1.05)
        XCTAssertEqual(T.rateAt(points, 100), 1.05)
        XCTAssertEqual(T.rateAt(points, 110), 1.05)
        XCTAssertEqual(T.rateAt(points, 120), 1.025, accuracy: 0.5e-12)
        XCTAssertEqual(T.rateAt(points, 125), 1)
        XCTAssertEqual(T.rateAt(points, 500), 1)
    }

    func testNoPointsSpeedOne() {
        XCTAssertEqual(T.rateAt([], 3), 1)
    }

    // integrateRate
    func testExactTrapezoidsWithEndsInsideSegments() {
        XCTAssertEqual(T.integrateRate(points, 100, 115), 15.75, accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 115, 125), 10.25, accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 110, 120), 5.25 + 5.1875, accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 90, 100), 10.5, accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 125, 135), 10, accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 120, 110), -T.integrateRate(points, 110, 120), accuracy: 0.5e-12)
        XCTAssertEqual(T.integrateRate(points, 110, 110), 0)
    }

    // modello della posizione
    func testConstantSpeedAfterTenSecondsOffsetPlusTenAndAHalf() {
        let m = StretchModel(startAt: 20, offsetSec: 30, points: [RatePoint(at: 20, rate: 1.05)])
        XCTAssertEqual(T.heardPositionAt(m, 30), 40.5, accuracy: 0.5e-12)
        XCTAssertEqual(T.heardPositionAt(m, 10), 30)
    }

    func testRampFromOnePointZeroFiveToOneInTenSeconds() {
        let m = StretchModel(startAt: 0, offsetSec: 5, points: [RatePoint(at: 0, rate: 1.05), RatePoint(at: 10, rate: 1)])
        XCTAssertEqual(T.heardPositionAt(m, 10), 15.25, accuracy: 0.5e-12)
    }

    func testInverseTimeAtPositionOfHeardPosition() {
        let models = [
            StretchModel(startAt: 100, offsetSec: 40, points: points),
            StretchModel(startAt: 108, offsetSec: 48.4, points: [RatePoint(at: 108, rate: 0.95), RatePoint(at: 115, rate: 0.95),
                                                                  RatePoint(at: 125, rate: 1)]),
            StretchModel(startAt: 3, offsetSec: 0, points: [RatePoint(at: 3, rate: 1)]),
        ]
        for m in models {
            var t = m.startAt
            while t < 160 {
                XCTAssertLessThan(abs(T.timeAtPosition(m, T.heardPositionAt(m, t)) - t), 1e-9)
                t += 0.37
            }
        }
        XCTAssertEqual(T.timeAtPosition(models[0], 10), 100)
    }

    func testSourceOffsetStretchedAndPlain() {
        let stretched = StretchModel(startAt: 0, offsetSec: 12, points: [RatePoint(at: 0, rate: 1.03), RatePoint(at: 15, rate: 1)])
        XCTAssertEqual(T.stretchSourceOffset(stretched, 0.08), 12 + 1.03 * 0.08, accuracy: 0.5e-12)
        XCTAssertEqual(T.stretchSourceOffset(stretched, T.stretchLagSec), 12 + 1.03 * T.stretchLagSec, accuracy: 0.5e-12)
        let plain = StretchModel(startAt: 0, offsetSec: 12, points: [RatePoint(at: 0, rate: 1)])
        XCTAssertEqual(T.stretchSourceOffset(plain, 0.08), 12)
    }
}
