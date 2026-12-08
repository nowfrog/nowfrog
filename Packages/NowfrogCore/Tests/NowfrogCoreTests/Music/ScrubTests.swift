import XCTest
@testable import NowfrogCore

/// Now Playing scrubber (SF `player.tsx` Scrubber): relative drag, rubber band, hold after release, tick animation.
final class ScrubTests: XCTestCase {
    func testRelativeDragNeverJumps() {
        // finger lands at 80 % of the bar while the song is at 25 %: nothing moves until it moves
        let d = Scrub.drag(start: 0.25, translationX: 0, width: 300)
        XCTAssertEqual(d.fraction, 0.25); XCTAssertEqual(d.overshoot, 0)
        let m = Scrub.drag(start: 0.25, translationX: 30, width: 300)
        XCTAssertEqual(m.fraction, 0.35, accuracy: 1e-9)
        XCTAssertEqual(Scrub.drag(start: 0.5, translationX: 10, width: 0).fraction, 0.5)   // no width: stays
    }
    func testRubberBand() {
        XCTAssertEqual(Scrub.rubberBand(0), 0)
        XCTAssertEqual(Scrub.rubberBand(0.25), 0.05 * (1 - 1 / 2), accuracy: 1e-12)
        XCTAssertEqual(Scrub.rubberBand(-0.25), -0.025, accuracy: 1e-12)
        XCTAssertLessThan(Scrub.rubberBand(100), Scrub.maxOvershoot)
        let d = Scrub.drag(start: 0.9, translationX: 90, width: 300)   // raw 1.2
        XCTAssertEqual(d.fraction, 1)
        XCTAssertEqual(d.overshoot, Scrub.rubberBand(0.2), accuracy: 1e-12)
    }
    func testTrackGeometry() {
        let rest = Scrub.track(thick: 0, overshoot: 0, width: 300)
        XCTAssertEqual(rest.height, 5); XCTAssertEqual(rest.scaleX, 1); XCTAssertEqual(rest.translateX, 0); XCTAssertEqual(rest.fillOpacity, 0.75)
        let active = Scrub.track(thick: 1, overshoot: -0.02, width: 300)
        XCTAssertEqual(active.height, 10); XCTAssertEqual(active.scaleX, 1 + 0.03 + 0.02, accuracy: 1e-12)
        XCTAssertEqual(active.translateX, -3, accuracy: 1e-12); XCTAssertEqual(active.fillOpacity, 1)
    }
    func testHoldsReleasedValue() {
        var s = Scrub.State()
        let seq = s.seek(to: 95)
        XCTAssertEqual(s.shown(position: 12), 95)          // engine still at 12: the bar stays where released
        XCTAssertFalse(s.release(seq: seq - 1))             // an older seek finishing does not release
        XCTAssertTrue(s.release(seq: seq))                  // caller clears after 700 ms
        s.clearHold(seq: seq)
        XCTAssertEqual(s.shown(position: 95.4), 95.4)
        // a newer seek in the meantime keeps its own hold
        let a = s.seek(to: 10); let b = s.seek(to: 20)
        s.clearHold(seq: a)
        XCTAssertEqual(s.shown(position: 0), 20)
        s.clearHold(seq: b)
        XCTAssertEqual(s.shown(position: 0), 0)
        XCTAssertEqual(Scrub.settleMs, 700)
    }
    func testDragWinsOverHold() {
        var s = Scrub.State()
        _ = s.seek(to: 50)
        s.drag = 70
        XCTAssertEqual(s.shown(position: 10), 70)
    }
    func testSnapsLargeJumps() {
        XCTAssertTrue(Scrub.animatesTick(from: 10, to: 11, playing: true, interacting: false))
        XCTAssertTrue(Scrub.animatesTick(from: 10, to: 11.5, playing: true, interacting: false))
        XCTAssertFalse(Scrub.animatesTick(from: 10, to: 12, playing: true, interacting: false))   // seek / jump
        XCTAssertFalse(Scrub.animatesTick(from: 10, to: 9, playing: true, interacting: false))    // backwards
        XCTAssertFalse(Scrub.animatesTick(from: 10, to: 11, playing: false, interacting: false))  // paused
        XCTAssertFalse(Scrub.animatesTick(from: 10, to: 11, playing: true, interacting: true))    // finger or hold
    }
    func testVoiceOverStep() {
        XCTAssertEqual(Scrub.voiceOverTarget(shown: 95, step: 1, duration: 100), 100)
        XCTAssertEqual(Scrub.voiceOverTarget(shown: 5, step: -1, duration: 100), 0)
        XCTAssertEqual(Scrub.voiceOverTarget(shown: 50, step: 1, duration: 100), 60)
    }
}
