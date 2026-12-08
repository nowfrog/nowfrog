import XCTest
@testable import NowfrogCore

// SF src/core/automix/schedule.test.ts (20 cases).
final class ScheduleTests: XCTestCase {
    typealias S = AutoMixSchedule
    private let curvePoints = AutoMixSchedule.curvePoints

    private func crossfadePlan(outStartSec: Double = 190, durationSec: Double = 6, inOffsetSec: Double = 2,
                               outGain: Double = 0.8, inGain: Double = 0.5, echo: EchoOut? = nil,
                               trick: DjTrick? = nil) -> CrossfadePlan {
        CrossfadePlan(outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: inOffsetSec, outGain: outGain,
                      inGain: inGain, echo: echo, trick: trick)
    }

    private func crossfade(outStartSec: Double = 190, durationSec: Double = 6, inOffsetSec: Double = 2,
                           echo: EchoOut? = nil) -> TransitionPlan {
        .crossfade(crossfadePlan(outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: inOffsetSec, echo: echo))
    }

    private let gapless = TransitionPlan.gapless(GaplessPlan(outGain: 0.7, inGain: 0.9))

    // normalizeTransition
    func testDjPlanNoTransition() {
        let dj = DjTransitionPlan(outStartSec: 190, durationSec: 6, inOffsetSec: 2, rate: 1.02, beatRatio: 1, bars: 8,
                                  returnSec: 15, bassSwapAtSec: 7.5, bassSwapSec: 0.47, outGain: 0.8, inGain: 0.5,
                                  outPeak: 0.5, inPeak: 0.5)
        XCTAssertNil(S.normalizeTransition(.dj(dj), 100, 200, 180))
    }

    func testCrossfadeOnTimeUnchanged() {
        XCTAssertEqual(S.normalizeTransition(crossfade(), 100, 200, 180),
                       TransitionSpan(kind: .crossfade, outStartSec: 190, durationSec: 6, inOffsetSec: 2, outGain: 0.8, inGain: 0.5))
    }

    func testCrossfadeWithEchoPassesIfValidOtherwiseDropped() {
        let echo = EchoOut(delaySec: 0.5, feedback: 0.45, send: 0.6)
        let span = S.normalizeTransition(crossfade(echo: echo), 100, 200, 180)
        XCTAssertEqual(span?.echo, echo)
        XCTAssertEqual(S.normalizeTransition(crossfade(echo: echo), 192, 200, 180)?.echo, echo)
        var badEcho = echo
        badEcho.feedback = 1
        let bad = S.normalizeTransition(crossfade(echo: badEcho), 100, 200, 180)
        XCTAssertNotNil(bad)
        XCTAssertNil(bad?.echo)
        XCTAssertNil(S.normalizeTransition(crossfade(), 100, 200, 180)?.echo)
    }

    func testGaplessTransitionAndBufferEndCoincideZeroLength() {
        XCTAssertEqual(S.normalizeTransition(gapless, 100, 200, 180),
                       TransitionSpan(kind: .gapless, outStartSec: 200, durationSec: 0, inOffsetSec: 0, outGain: 0.7, inGain: 0.9))
    }

    func testGaplessWithTrackAlreadyOverDropped() {
        XCTAssertNil(S.normalizeTransition(gapless, 200, 200, 180))
    }

    func testLatePlanStartsNowWithTheRemainingLength() {
        let span = S.normalizeTransition(crossfade(), 192, 200, 180)
        XCTAssertNotNil(span)
        XCTAssertEqual(span?.outStartSec, 192)
        XCTAssertEqual(span!.durationSec, 4, accuracy: 0.5e-9)
        XCTAssertEqual(span?.inOffsetSec, 2)
    }

    func testLatePlanWithLessThanMinLateLeftDropped() {
        let late = 196 - S.minLateTransitionSec + 0.01
        XCTAssertNil(S.normalizeTransition(crossfade(), late, 200, 180))
        XCTAssertNil(S.normalizeTransition(crossfade(), 196, 200, 180))
        XCTAssertNotNil(S.normalizeTransition(crossfade(), 196 - S.minLateTransitionSec - 0.01, 200, 180))
    }

    func testTransitionDoesNotGoPastTheEndOfTheOutgoingBuffer() {
        let span = S.normalizeTransition(crossfade(outStartSec: 197, durationSec: 6), 10, 200, 180)
        XCTAssertEqual(span?.outStartSec, 197)
        XCTAssertEqual(span!.durationSec, 3, accuracy: 0.5e-9)
    }

    func testEntryPointLimitedToTheNewTrack() {
        XCTAssertEqual(S.normalizeTransition(crossfade(inOffsetSec: -3), 10, 200, 180)?.inOffsetSec, 0)
        XCTAssertNil(S.normalizeTransition(crossfade(inOffsetSec: 500), 10, 200, 180))
    }

    func testInvalidValuesDropped() {
        XCTAssertNil(S.normalizeTransition(crossfade(), 10, .nan, 180))
        XCTAssertNil(S.normalizeTransition(crossfade(), 10, 200, 0))
        XCTAssertNil(S.normalizeTransition(crossfade(durationSec: 0), 10, 200, 180))
        XCTAssertNil(S.normalizeTransition(crossfade(outStartSec: .nan), 10, 200, 180))
        XCTAssertNil(S.normalizeTransition(.crossfade(crossfadePlan(inGain: .nan)), 10, 200, 180))
        XCTAssertNil(S.normalizeTransition(.gapless(GaplessPlan(outGain: -1, inGain: 0.9)), 10, 200, 180))
    }

    // transitionTimes
    private let span = TransitionSpan(kind: .crossfade, outStartSec: 190, durationSec: 6, inOffsetSec: 2, outGain: 0.8, inGain: 0.5)

    func testBeforeTheTransitionTimesFromTheOutgoingSourceStart() {
        let t = S.transitionTimes(span, SourceAnchor(ctxTime: 10, offsetSec: 30))
        XCTAssertEqual(t.startAt, 170)
        XCTAssertEqual(t.midAt, 173)
        XCTAssertEqual(t.doneAt, 176)
        XCTAssertEqual(t.inStartAt, 170)
        XCTAssertEqual(t.inOffsetSec, 2)
        XCTAssertEqual(t.rampFrom, 0)
    }

    func testGaplessNewTrackStartsExactlyAtTheEndOfTheBuffer() {
        let g = S.normalizeTransition(gapless, 50, 200.123, 180)!
        let anchor = SourceAnchor(ctxTime: 12.345, offsetSec: 37.5)
        let t = S.transitionTimes(g, anchor)
        XCTAssertEqual(t.inStartAt, anchor.ctxTime + (200.123 - anchor.offsetSec))
        XCTAssertEqual(t.startAt, t.inStartAt)
        XCTAssertEqual(t.midAt, t.inStartAt)
        XCTAssertEqual(t.doneAt, t.inStartAt)
        XCTAssertEqual(t.inOffsetSec, 0)
    }

    func testResumeMidTransitionSameRelativeTimesAndAlignedNewTrack() {
        let t = S.transitionTimes(span, SourceAnchor(ctxTime: 500, offsetSec: 192))
        XCTAssertEqual(t.inStartAt, 500)
        XCTAssertEqual(t.inOffsetSec, 4)
        XCTAssertEqual(t.rampFrom, 2.0 / 6, accuracy: 0.5e-12)
        XCTAssertEqual(t.startAt, 498)
        XCTAssertEqual(t.midAt, 501)
        XCTAssertEqual(t.doneAt, 504)
    }

    // equalPowerCurve
    func testConstantPowerOutCosInSinWithGain() {
        let out = S.equalPowerCurve(.out, 0.8)
        let inc = S.equalPowerCurve(.in, 0.5)
        XCTAssertEqual(out.count, curvePoints)
        XCTAssertEqual(Double(out[0]), 0.8, accuracy: 0.5e-6)
        XCTAssertEqual(Double(out[curvePoints - 1]), 0, accuracy: 0.5e-6)
        XCTAssertEqual(Double(inc[0]), 0, accuracy: 0.5e-6)
        XCTAssertEqual(Double(inc[curvePoints - 1]), 0.5, accuracy: 0.5e-6)
        for i in 0..<curvePoints {
            let p = pow(Double(out[i]) / 0.8, 2) + pow(Double(inc[i]) / 0.5, 2)
            XCTAssertEqual(p, 1, accuracy: 0.5e-5)
        }
    }

    func testFromAFractionOnlyTheRemainingPartOfTheCurve() {
        let out = S.equalPowerCurve(.out, 1, from: 1.0 / 3)
        XCTAssertEqual(Double(out[0]), cos(Double.pi / 6), accuracy: 0.5e-6)
        XCTAssertEqual(Double(out[out.count - 1]), 0, accuracy: 0.5e-6)
        let inc = S.equalPowerCurve(.in, 1, from: 1.0 / 3)
        XCTAssertEqual(Double(inc[0]), sin(Double.pi / 6), accuracy: 0.5e-6)
    }

    func testArrayOfItsOwn() {
        // SF checks the Float32Array owns its whole ArrayBuffer; a Swift [Float] always does: only the length is left.
        let c = S.equalPowerCurve(.in, 1)
        XCTAssertEqual(c.count, curvePoints)
        c.withUnsafeBufferPointer { XCTAssertEqual($0.count * MemoryLayout<Float>.size, c.count * 4) }
    }

    // phaseAt
    private let times = TransitionTimes(startAt: 10, midAt: 13, doneAt: 16, inStartAt: 10, inOffsetSec: 0, rampFrom: 0)

    func testPhasesInOrderOnTheClock() {
        XCTAssertEqual(S.phaseAt(times, 9.9), .pending)
        XCTAssertEqual(S.phaseAt(times, 10), .start)
        XCTAssertEqual(S.phaseAt(times, 12.9), .start)
        XCTAssertEqual(S.phaseAt(times, 13), .mid)
        XCTAssertEqual(S.phaseAt(times, 16), .done)
    }

    func testGaplessStartMidAndDoneAtTheSameTime() {
        var g = times
        g.midAt = 10
        g.doneAt = 10
        XCTAssertEqual(S.phaseAt(g, 9.99), .pending)
        XCTAssertEqual(S.phaseAt(g, 10), .done)
    }

    // normalizeTransition: trucchi da DJ
    private let brake = DjTrick.cut(kind: .brake, inAtSec: 1.6, beatSec: 0)
    private var trickPlan: CrossfadePlan {
        CrossfadePlan(outStartSec: 190, durationSec: 1.65, inOffsetSec: 0, outGain: 1, inGain: 1, trick: brake)
    }

    func testTrickPassesIfTheTransitionStartsAsPlanned() {
        XCTAssertEqual(S.normalizeTransition(.crossfade(trickPlan), 100, 200, 180)?.trick, brake)
    }

    func testLateOrCutPlanStaysACrossfadeWithoutTrick() {
        XCTAssertNil(S.normalizeTransition(.crossfade(trickPlan), 190.5, 200, 180)?.trick)
        XCTAssertNil(S.normalizeTransition(.crossfade(trickPlan), 100, 191, 180)?.trick)
        var other = trickPlan
        other.trick = .cut(kind: .brake, inAtSec: 3, beatSec: 0)
        XCTAssertNil(S.normalizeTransition(.crossfade(other), 100, 200, 180)?.trick)
    }
}
