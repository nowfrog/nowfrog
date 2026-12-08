import XCTest
@testable import NowfrogCore

/// Web Audio AudioParam automation as SF's engine uses it (setValueAtTime, linearRampToValueAtTime,
/// setValueCurveAtTime, cancelScheduledValues): the App engine evaluates it on the audio clock for each deck's volume.
final class ParamAutomationTests: XCTestCase {
    func testWithoutEventsTheValueIsTheDefault() {
        let p = ParamAutomation(1)
        XCTAssertEqual(p.value(at: 0), 1)
        XCTAssertEqual(p.value(at: 100), 1)
    }

    func testSetValueHoldsFromItsTime() {
        var p = ParamAutomation(1)
        p.set(0.5, at: 10)
        XCTAssertEqual(p.value(at: 9.99), 1)
        XCTAssertEqual(p.value(at: 10), 0.5)
        XCTAssertEqual(p.value(at: 50), 0.5)
    }

    func testLinearRampFromThePreviousEvent() {
        var p = ParamAutomation(1)
        p.set(1, at: 10)
        p.linearRamp(to: 0, at: 12)
        XCTAssertEqual(p.value(at: 10), 1)
        XCTAssertEqual(p.value(at: 11), 0.5, accuracy: 1e-12)
        XCTAssertEqual(p.value(at: 11.5), 0.25, accuracy: 1e-12)
        XCTAssertEqual(p.value(at: 12), 0)
        XCTAssertEqual(p.value(at: 13), 0)
    }

    func testCurveIsPiecewiseLinearBetweenItsPointsAndHoldsTheLast() {
        var p = ParamAutomation(0)
        p.curve([0, 1, 0.5], from: 2, to: 4)
        XCTAssertEqual(p.value(at: 1), 0)
        XCTAssertEqual(p.value(at: 2), 0)
        XCTAssertEqual(p.value(at: 2.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(p.value(at: 3), 1, accuracy: 1e-6)
        XCTAssertEqual(p.value(at: 3.5), 0.75, accuracy: 1e-6)
        XCTAssertEqual(p.value(at: 4), 0.5, accuracy: 1e-6)
        XCTAssertEqual(p.value(at: 9), 0.5, accuracy: 1e-6)
    }

    func testRampAfterACurveStartsFromItsEnd() {
        var p = ParamAutomation(0)
        p.curve([0, 1], from: 0, to: 1)
        p.linearRamp(to: 0, at: 3)
        XCTAssertEqual(p.value(at: 2), 0.5, accuracy: 1e-6)
    }

    func testCancelRemovesTheEventsFromThatTimeAndKeepsTheEarlierOnes() {
        var p = ParamAutomation(1)
        p.set(0.2, at: 1)
        p.set(0.8, at: 5)
        p.cancel(from: 5)
        XCTAssertEqual(p.value(at: 6), 0.2)
        p.cancel(from: 0)
        XCTAssertEqual(p.value(at: 6), 1)   // back to the default: nothing scheduled
    }

    func testCancelAndHoldThenRampLikeSFSetParam() {
        // SF setParam(param, value, rampSec): cancelScheduledValues(0), setValueAtTime(current, now), linear ramp
        var p = ParamAutomation(1)
        p.curve([1, 0], from: 0, to: 10)
        let now = 4.0
        p.rampFromCurrent(to: 0.9, now: now, rampSec: 0.05)
        XCTAssertEqual(p.value(at: now), 0.6, accuracy: 1e-6)
        XCTAssertEqual(p.value(at: now + 0.05), 0.9, accuracy: 1e-9)
        XCTAssertEqual(p.value(at: 20), 0.9, accuracy: 1e-9)
        p.rampFromCurrent(to: 0.3, now: 30, rampSec: 0)
        XCTAssertEqual(p.value(at: 30), 0.3)
    }

    func testEventsAreKeptInTimeOrder() {
        var p = ParamAutomation(0)
        p.set(1, at: 5)
        p.set(2, at: 1)
        XCTAssertEqual(p.value(at: 2), 2)
        XCTAssertEqual(p.value(at: 6), 1)
    }

    func testRampWithoutAPreviousEventStartsFromTheDefaultAtTimeZero() {
        var p = ParamAutomation(1)
        p.linearRamp(to: 0, at: 2)
        XCTAssertEqual(p.value(at: 1), 0.5, accuracy: 1e-12)
    }

    func testEndTimeIsWhenTheLastEventIsOver() {
        var p = ParamAutomation(1)
        XCTAssertEqual(p.endTime, -.infinity)
        p.set(0.5, at: 3)
        XCTAssertEqual(p.endTime, 3)
        p.curve([0, 1], from: 4, to: 10)
        XCTAssertEqual(p.endTime, 10)
        p.linearRamp(to: 0, at: 6)   // an event inside the curve: the curve still ends last
        XCTAssertEqual(p.endTime, 10)
    }
}
