import XCTest
@testable import NowfrogCore

// SF src/core/automix/djSchedule.test.ts (27 cases).
final class DjScheduleTests: XCTestCase {
    typealias DS = AutoMixDjSchedule
    private let curvePoints = AutoMixSchedule.curvePoints
    private let anchor = SourceAnchor(ctxTime: 50, offsetSec: 190)
    private let nyquist = 24000.0

    /// 8 bars at 128 BPM (15 s) from 200, incoming at 1.05 from 4 s, return in 15 s.
    private func plan(_ over: (inout DjTransitionPlan) -> Void = { _ in }) -> DjTransitionPlan {
        var p = DjTransitionPlan(outStartSec: 200, durationSec: 15, inOffsetSec: 4, rate: 1.05, beatRatio: 1, bars: 8,
                                 returnSec: 15, bassSwapAtSec: 7.5, bassSwapSec: 60.0 / 128, outGain: 0.8, inGain: 1.2,
                                 outPeak: 0.5, inPeak: 0.5)
        over(&p)
        return p
    }

    private func plan(rate: Double) -> DjTransitionPlan { plan { $0.rate = rate } }

    private func span(_ over: (inout DjTransitionPlan) -> Void = { _ in }, positionSec: Double = 100,
                      file: StaticString = #filePath, line: UInt = #line) throws -> DjSpan {
        try XCTUnwrap(DS.normalizeDj(plan(over), positionSec, 240, 200), "expected a span, got nil", file: file, line: line)
    }

    private func span(rate: Double) throws -> DjSpan { try span { $0.rate = rate } }

    /// The transition as a phase-5 crossfade, to compare the times.
    private func asCrossfade(_ s: DjSpan) -> TransitionSpan {
        TransitionSpan(kind: .crossfade, outStartSec: s.outStartSec, durationSec: s.durationSec, inOffsetSec: s.inOffsetSec,
                       outGain: s.outGain, inGain: s.inGain)
    }

    /// Value at t of a series of points with linear ramps (constant outside).
    private func valueAt(_ points: [(at: Double, db: Double)], _ t: Double) -> Double {
        if t <= points[0].at { return points[0].db }
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if t <= b.at { return b.at == a.at ? b.db : a.db + ((b.db - a.db) * (t - a.at)) / (b.at - a.at) }
        }
        return points[points.count - 1].db
    }

    private func valueAt(_ points: [DS.BassPoint], _ t: Double) -> Double { valueAt(points.map { ($0.at, $0.db) }, t) }
    private func hzAt(_ points: [SweepPoint], _ t: Double) -> Double { valueAt(points.map { ($0.at, $0.hz) }, t) }

    private func increasing(_ points: [SweepPoint], file: StaticString = #filePath, line: UInt = #line) {
        for i in 1..<points.count {
            XCTAssertGreaterThan(points[i].at, points[i - 1].at, file: file, line: line)
            XCTAssertGreaterThanOrEqual(points[i].hz, points[i - 1].hz, file: file, line: line)
        }
    }

    // costanti
    func testHandoffAndBassValues() {
        XCTAssertEqual(DS.handoffSec, 0.02)
        XCTAssertEqual(DS.handoffMarginSec, 0.01)
        XCTAssertEqual(DS.bassShelfHz, 180)
        XCTAssertEqual(DS.bassCutDb, -30)
    }

    // normalizeDj
    func testOnTimePlanThePlansFields() {
        let p = plan()
        XCTAssertEqual(DS.normalizeDj(p, 100, 240, 200),
                       DjSpan(outStartSec: p.outStartSec, durationSec: p.durationSec, inOffsetSec: p.inOffsetSec, rate: p.rate,
                              beatRatio: p.beatRatio, bars: p.bars, returnSec: p.returnSec, bassSwapAtSec: p.bassSwapAtSec,
                              bassSwapSec: p.bassSwapSec, outGain: p.outGain, inGain: p.inGain, outPeak: p.outPeak,
                              inPeak: p.inPeak))
        XCTAssertNotNil(DS.normalizeDj(plan(rate: (128 * 1.08) / 128), 100, 240, 200))
        XCTAssertNotNil(DS.normalizeDj(plan(rate: 0.92), 100, 240, 200))
        XCTAssertNotNil(DS.normalizeDj(plan(rate: 1.07), 100, 240, 200))
        XCTAssertEqual(DS.normalizeDj(plan { $0.rate = 1; $0.returnSec = 0 }, 100, 240, 200)?.returnSec, 0)
    }

    func testInvalidValuesNil() {
        // `bars` is an Int in Swift: it cannot be NaN or infinite, so it is not in the list
        let numeric: [WritableKeyPath<DjTransitionPlan, Double>] = [
            \.outStartSec, \.durationSec, \.inOffsetSec, \.rate, \.returnSec, \.bassSwapAtSec, \.bassSwapSec, \.outGain,
            \.inGain, \.outPeak, \.inPeak,
        ]
        for key in numeric {
            for bad in [Double.nan, .infinity, -.infinity] {
                XCTAssertNil(DS.normalizeDj(plan { $0[keyPath: key] = bad }, 100, 240, 200), "\(key) = \(bad)")
            }
        }
        XCTAssertNil(DS.normalizeDj(plan(rate: 1.081), 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan(rate: 0.919), 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.durationSec = 0 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.outGain = -0.1 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.inPeak = -1 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.inOffsetSec = -1 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.beatRatio = 3 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.returnSec = 0 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.bassSwapAtSec = 16 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.bassSwapSec = 0 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan(), .nan, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan(), 100, 0, 200))
        XCTAssertNil(DS.normalizeDj(plan(), 100, 240, .nan))
    }

    func testTransitionPastTheEndOfEitherBufferNil() {
        XCTAssertNil(DS.normalizeDj(plan(), 100, 214, 200))
        XCTAssertNotNil(DS.normalizeDj(plan(), 100, 215, 200))
        XCTAssertNil(DS.normalizeDj(plan(), 100, 240, 36))
        XCTAssertNil(DS.normalizeDj(plan(), 100, 240, 35.125 + AutoMixDjPlan.djMinTailSec - 0.001))
        XCTAssertNotNil(DS.normalizeDj(plan(), 100, 240, 35.125 + AutoMixDjPlan.djMinTailSec))
    }

    func testDefensiveChecksMaxStretchBassSwapEndReturnRamp() {
        XCTAssertNotNil(DS.normalizeDj(plan { $0.durationSec = 45 }, 100, 300, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.durationSec = 45; $0.returnSec = 15.001 }, 100, 300, 200))
        XCTAssertNotNil(DS.normalizeDj(plan { $0.durationSec = 30; $0.returnSec = AutoMixDjPlan.djMaxStretchSec - 30 }, 100, 300, 200))
        XCTAssertNotNil(DS.normalizeDj(plan { $0.durationSec = 50; $0.rate = 1; $0.returnSec = 15 }, 100, 300, 200))
        let beat = 60.0 / 128
        XCTAssertNotNil(DS.normalizeDj(plan { $0.bassSwapAtSec = 15 - beat }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.bassSwapAtSec = 15 - beat + 0.001 }, 100, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan { $0.bassSwapAtSec = 15 }, 100, 240, 200))
        XCTAssertEqual(DS.handoffSec + DS.handoffMarginSec, 0.03)
        XCTAssertNil(DS.normalizeDj(plan { $0.returnSec = 0.03 }, 100, 240, 200))
        XCTAssertEqual(DS.normalizeDj(plan { $0.returnSec = 0.031 }, 100, 240, 200)?.returnSec, 0.031)
    }

    func testLatePlanOutStartDoesNotMoveTooLateNil() {
        XCTAssertEqual(DS.normalizeDj(plan(), 203, 240, 200)?.outStartSec, 200)
        XCTAssertNotNil(DS.normalizeDj(plan(), 215 - AutoMixSchedule.minLateTransitionSec, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan(), 215 - AutoMixSchedule.minLateTransitionSec + 0.01, 240, 200))
        XCTAssertNil(DS.normalizeDj(plan(), 230, 240, 200))
    }

    // djTimes
    func testTimesEqualToTransitionTimesForStartMiddleAndEnd() throws {
        let s = try span()
        let times = try DS.djTimes(s, anchor)
        let ref = AutoMixSchedule.transitionTimes(asCrossfade(s), anchor)
        XCTAssertEqual(times.startAt, ref.startAt)
        XCTAssertEqual(times.midAt, ref.midAt)
        XCTAssertEqual(times.doneAt, ref.doneAt)
        XCTAssertEqual(times.startAt, 60)
        XCTAssertEqual(times.doneAt, 75)
        XCTAssertEqual(times.inStartAt, 60)
        XCTAssertEqual(times.inOffsetSec, 4)
        XCTAssertEqual(times.rampFrom, 0)
    }

    func testSpeedPoints() throws {
        let times = try DS.djTimes(try span(), anchor)
        XCTAssertEqual(times.inModel, StretchModel(startAt: 60, offsetSec: 4, points: [
            RatePoint(at: 60, rate: 1.05), RatePoint(at: 75, rate: 1.05), RatePoint(at: 90, rate: 1),
        ]))
        XCTAssertTrue(times.stretched)
        XCTAssertEqual(times.inSourceOffsetSec, 4 + 1.05 * AutoMixTempo.stretchLagSec, accuracy: 0.5e-12)
        XCTAssertEqual(try DS.djTimes(try span(), anchor, lagSec: 0.1).inSourceOffsetSec, 4 + 1.05 * 0.1, accuracy: 0.5e-12)
    }

    func testHandoffBeforeTheEndOfTheRamp() throws {
        for rate in [1.05, 0.95] {
            let times = try DS.djTimes(try span(rate: rate), anchor)
            let handoffAt = try XCTUnwrap(times.handoffAt, "expected a handoff")
            XCTAssertEqual(handoffAt, 90 - DS.handoffSec - DS.handoffMarginSec, accuracy: 0.5e-12)
            let atEnd = AutoMixTempo.rateAt(times.inModel.points, handoffAt + DS.handoffSec)
            XCTAssertNotEqual(atEnd, 1)
            if rate > 1 { XCTAssertGreaterThan(atEnd, 1) } else { XCTAssertLessThan(atEnd, 1) }
            XCTAssertEqual(times.handoffOffsetSec, AutoMixTempo.heardPositionAt(times.inModel, handoffAt))
            if rate > 1 { XCTAssertEqual(times.handoffOffsetSec, 4 + 15.75 + 15.375 - 0.03, accuracy: 0.5e-5) }
            XCTAssertEqual(times.settledAt, handoffAt + DS.handoffSec, accuracy: 0.5e-12)
        }
    }

    func testHandoffInClosedFormModelPositionThirtyMsBeforeTheEndOfTheRamp() throws {
        XCTAssertEqual(try DS.djTimes(try span(), anchor).handoffOffsetSec, 35.125 - 0.03 * (1 + (0.05 * 0.015) / 15),
                       accuracy: 0.5e-12)
        let settle095 = 4 + 0.95 * 15 + (15 * 1.95) / 2
        XCTAssertEqual(try DS.djTimes(try span(rate: 0.95), anchor).handoffOffsetSec,
                       settle095 - 0.03 * (1 - (0.05 * 0.015) / 15), accuracy: 0.5e-12)
    }

    func testAtTheEightPercentLimitsExactTimesOffsetsAndHandoff() throws {
        for rate in [0.92, (128 * 1.08) / 128] {
            let times = try DS.djTimes(try span(rate: rate), anchor)
            XCTAssertTrue(times.stretched)
            XCTAssertEqual(times.inModel.points, [RatePoint(at: 60, rate: rate), RatePoint(at: 75, rate: rate), RatePoint(at: 90, rate: 1)])
            XCTAssertEqual(times.inSourceOffsetSec, 4 + rate * AutoMixTempo.stretchLagSec, accuracy: 0.5e-12)
            XCTAssertEqual(times.handoffAt!, 90 - 0.03, accuracy: 0.5e-12)
            XCTAssertEqual(times.settledAt, 90 - 0.01, accuracy: 0.5e-12)
            let settle = 4 + rate * 15 + (15 * (rate + 1)) / 2
            XCTAssertEqual(times.handoffOffsetSec, settle - 0.03 * (1 + ((rate - 1) * 0.015) / 15), accuracy: 0.5e-12)
            let atEnd = AutoMixTempo.rateAt(times.inModel.points, (times.handoffAt ?? .nan) + DS.handoffSec)
            XCTAssertEqual(atEnd, 1 + ((rate - 1) * DS.handoffMarginSec) / 15, accuracy: 0.5e-12)
            XCTAssertNotEqual(atEnd, 1)
            XCTAssertEqual(AutoMixTempo.heardPositionAt(times.inModel, 67.5), 4 + rate * 7.5, accuracy: 0.5e-12)
        }
    }

    func testAnchorPastTheEndOfTheOverlapThrows() throws {
        let s = try span()
        XCTAssertEqual(try DS.djTimes(s, SourceAnchor(ctxTime: 10, offsetSec: 215)).rampFrom, 1)
        XCTAssertThrowsError(try DS.djTimes(s, SourceAnchor(ctxTime: 10, offsetSec: 215.001)))
        XCTAssertThrowsError(try DS.djTimes(s, SourceAnchor(ctxTime: 10, offsetSec: .nan)))
    }

    func testRateThatIsOneInFloat32TreatedAsOneWithoutStretch() throws {
        let r = 1 + 1e-9
        XCTAssertNotEqual(r, 1)
        XCTAssertEqual(JSMath.fround(r), 1)
        let s = try span(rate: r)
        XCTAssertEqual(s.rate, 1)
        XCTAssertEqual(s.returnSec, 0)
        let times = try DS.djTimes(s, anchor)
        XCTAssertFalse(times.stretched)
        XCTAssertNil(times.handoffAt)
        XCTAssertEqual(times.inSourceOffsetSec, 4)
        let next = 1 + Double(Float.ulpOfOne)
        XCTAssertNotEqual(JSMath.fround(next), 1)
        XCTAssertEqual(JSMath.fround(1 + ((next - 1) * DS.handoffMarginSec) / 15), 1)
        XCTAssertEqual(try span(rate: next).rate, 1)
        XCTAssertEqual(try span(rate: next).returnSec, 0)
        XCTAssertFalse(try DS.djTimes(try span(rate: next), anchor).stretched)
    }

    func testSpeedAtTheEndOfTheHandoffThatIsOneInFloat32TreatedAsOne() throws {
        let endRate = { (r: Double, returnSec: Double) in
            JSMath.fround(1 + ((JSMath.fround(r) - 1) * DS.handoffMarginSec) / returnSec)
        }
        XCTAssertEqual(endRate(1.00008, 15), 1)
        XCTAssertGreaterThan(endRate(1.0001, 15), 1)
        XCTAssertEqual(try span(rate: 1.00008).rate, 1)
        XCTAssertEqual(try span(rate: 1.00008).returnSec, 0)
        XCTAssertEqual(try span(rate: 1.0001).rate, 1.0001)
        XCTAssertEqual(try span(rate: 1.0001).returnSec, 15)
        XCTAssertTrue(try DS.djTimes(try span(rate: 1.0001), anchor).stretched)
        XCTAssertGreaterThan(endRate(1.00008, 5), 1)
        XCTAssertEqual(try span { $0.rate = 1.00008; $0.returnSec = 5 }.rate, 1.00008)
    }

    func testRateOneNoHandoffNotStretchedSettledAtIsDoneAt() throws {
        let times = try DS.djTimes(try span { $0.rate = 1; $0.returnSec = 0 }, anchor)
        XCTAssertNil(times.handoffAt)
        XCTAssertFalse(times.stretched)
        XCTAssertEqual(times.settledAt, times.doneAt)
        XCTAssertEqual(times.inSourceOffsetSec, 4)
        XCTAssertEqual(AutoMixTempo.heardPositionAt(times.inModel, 70), 14, accuracy: 0.5e-12)
    }

    func testResumeMidwayBeatsStillAligned() throws {
        let s = try span()
        let continuous = try DS.djTimes(s, anchor)
        let pause = 7.0
        let resumed = try DS.djTimes(s, SourceAnchor(ctxTime: 64 + pause, offsetSec: 204))
        XCTAssertEqual(resumed.inStartAt, 71)
        XCTAssertEqual(resumed.inOffsetSec, 4 + 1.05 * 4, accuracy: 0.5e-12)
        XCTAssertEqual(resumed.rampFrom, 4.0 / 15, accuracy: 0.5e-12)
        XCTAssertEqual(resumed.rampFrom, AutoMixSchedule.transitionTimes(asCrossfade(s), SourceAnchor(ctxTime: 71, offsetSec: 204)).rampFrom)
        XCTAssertEqual(resumed.doneAt, continuous.doneAt + pause)
        var t = resumed.inStartAt
        while t < 130 {
            let now = AutoMixTempo.heardPositionAt(resumed.inModel, t)
            let before = AutoMixTempo.heardPositionAt(continuous.inModel, t - pause)
            XCTAssertLessThan(abs(now - before), 1e-9)
            t += 0.29
        }
        XCTAssertEqual(resumed.handoffAt!, (continuous.handoffAt ?? 0) + pause, accuracy: 0.5e-9)
        XCTAssertLessThan(abs(resumed.handoffOffsetSec - continuous.handoffOffsetSec), 1e-9)
    }

    func testLatePlanIncomingStartsFromInOffsetPlusThreeTimesRate() throws {
        let s = try XCTUnwrap(DS.normalizeDj(plan(), 203, 240, 200))
        let times = try DS.djTimes(s, SourceAnchor(ctxTime: 10, offsetSec: 203))
        XCTAssertEqual(times.startAt, 7)
        XCTAssertEqual(times.inStartAt, 10)
        XCTAssertEqual(times.inOffsetSec, 4 + 3 * 1.05, accuracy: 0.5e-12)
        XCTAssertEqual(times.rampFrom, 3.0 / 15, accuracy: 0.5e-12)
        XCTAssertEqual(times.doneAt, 22)
    }

    // djGainCurves
    func testCurvesNeverClipPeaksOneGainsOne() throws {
        for from in [0, 0.3] {
            let c = DS.djGainCurves(try span { $0.outGain = 1; $0.inGain = 1; $0.outPeak = 1; $0.inPeak = 1 }, from)
            XCTAssertEqual(c.out.count, curvePoints)
            XCTAssertEqual(c.in.count, curvePoints)
            for i in 0..<curvePoints { XCTAssertLessThanOrEqual(Double(c.out[i]) * 1 + Double(c.in[i]) * 1, 1 + 1e-6) }
            XCTAssertEqual(c.in[curvePoints - 1], 1)
            if from == 0 { XCTAssertEqual(c.out[0], 1) }
        }
    }

    func testPeaksHalfHeadroomOneEverywhereEqualPowerCurves() throws {
        for from in [0, 0.4] {
            let c = DS.djGainCurves(try span { $0.outGain = 1; $0.inGain = 1; $0.outPeak = 0.5; $0.inPeak = 0.5 }, from)
            XCTAssertEqual(c.out, AutoMixSchedule.equalPowerCurve(.out, 1, from: from))
            XCTAssertEqual(c.in, AutoMixSchedule.equalPowerCurve(.in, 1, from: from))
        }
    }

    func testEndsExactlyOutGainAndInGainOneArrayPerCurve() throws {
        let c = DS.djGainCurves(try span(), 0)
        XCTAssertEqual(Double(c.out[0]), JSMath.fround(0.8))
        XCTAssertEqual(Double(c.in[curvePoints - 1]), JSMath.fround(1.2))
        // SF also checks each Float32Array owns its own ArrayBuffer: two Swift arrays are always distinct values
        XCTAssertEqual(c.out.count, curvePoints)
        XCTAssertEqual(c.in.count, curvePoints)
        for i in 0..<curvePoints { XCTAssertLessThanOrEqual(Double(c.out[i]) * 0.5 + Double(c.in[i]) * 0.5, 1 + 1e-6) }
    }

    // djBassPoints
    func testBassIncomingCutBeforeTheSwapAndZeroAfterOutgoingTheOpposite() throws {
        let times = try DS.djTimes(try span(), anchor)
        XCTAssertEqual(times.bassSwapAt, 67.5)
        XCTAssertEqual(times.bassSwapEnd, 67.5 + 60.0 / 128, accuracy: 0.5e-12)
        let inc = DS.djBassPoints(times, .in)
        let out = DS.djBassPoints(times, .out)
        for pts in [inc, out] {
            for i in 1..<pts.count { XCTAssertGreaterThan(pts[i].at, pts[i - 1].at) }
        }
        XCTAssertEqual(inc[0].at, times.inStartAt)
        XCTAssertEqual(valueAt(inc, 60), DS.bassCutDb)
        XCTAssertEqual(valueAt(inc, times.bassSwapAt), DS.bassCutDb)
        XCTAssertEqual(valueAt(inc, times.bassSwapEnd), 0)
        XCTAssertEqual(valueAt(inc, 80), 0)
        XCTAssertEqual(valueAt(out, 60), 0)
        XCTAssertEqual(valueAt(out, times.bassSwapAt), 0)
        XCTAssertEqual(valueAt(out, times.bassSwapEnd), DS.bassCutDb)
        XCTAssertEqual(valueAt(out, 80), DS.bassCutDb)
    }

    func testResumeDuringOrAfterTheSwapStartsFromThatInstantsValue() throws {
        let s = try span()
        let during = try DS.djTimes(s, SourceAnchor(ctxTime: 100, offsetSec: 207.5 + 30.0 / 128))
        let inc = DS.djBassPoints(during, .in)
        XCTAssertEqual(inc[0].at, 100)
        XCTAssertEqual(inc[0].db, DS.bassCutDb / 2, accuracy: 0.5e-9)
        XCTAssertEqual(inc[inc.count - 1].db, 0)
        let after = try DS.djTimes(s, SourceAnchor(ctxTime: 100, offsetSec: 210))
        XCTAssertEqual(DS.djBassPoints(after, .in), [DS.BassPoint(at: 100, db: 0)])
        XCTAssertEqual(DS.djBassPoints(after, .out), [DS.BassPoint(at: 100, db: DS.bassCutDb)])
    }

    // djSweepPoints
    func testSweepConstants() {
        XCTAssertEqual(DS.sweepHpIdleHz, 0)
        XCTAssertEqual(DS.sweepOutFromHz, 20)
        XCTAssertEqual(DS.sweepOutToHz, 2200)
        XCTAssertEqual(DS.sweepOutStartFraction, 0.5)
        XCTAssertEqual(DS.sweepInFromHz, 200)
        XCTAssertEqual(DS.sweepInEndFraction, 0.5)
        XCTAssertEqual(DS.sweepQDb, 3)
    }

    func testOutgoingTransparentUntilHalfwayThenLogSweepToTheEnd() throws {
        let times = try DS.djTimes(try span(), anchor)
        let out = DS.djSweepPoints(times, .out, nyquist)
        increasing(out)
        XCTAssertEqual(out[0], SweepPoint(at: 60, hz: DS.sweepHpIdleHz))
        XCTAssertEqual(out.count, curvePoints + 1)
        XCTAssertEqual(hzAt(out, 67.5), DS.sweepHpIdleHz)
        XCTAssertEqual(out[out.count - 1], SweepPoint(at: 75, hz: DS.sweepOutToHz))
        XCTAssertEqual(hzAt(out, 80), DS.sweepOutToHz)
        let step = 7.5 / Double(curvePoints - 1)
        for i in [1, 21, 42, 62] {
            let p = out[1 + i]
            XCTAssertEqual(p.at, 67.5 + Double(i) * step, accuracy: 0.5e-9)
            XCTAssertEqual(p.hz, 20 * pow(110, Double(i) / Double(curvePoints - 1)), accuracy: 0.5e-9)
        }
        XCTAssertGreaterThan(hzAt(out, 71.25), 195)
        XCTAssertLessThan(hzAt(out, 71.25), 225)
    }

    func testIncomingFrom200HzAtTheStartFullyOpenHalfway() throws {
        let times = try DS.djTimes(try span(), anchor)
        let inc = DS.djSweepPoints(times, .in, nyquist)
        increasing(inc)
        XCTAssertEqual(inc[0], SweepPoint(at: 60, hz: DS.sweepInFromHz))
        XCTAssertEqual(inc.count, curvePoints)
        XCTAssertEqual(inc[inc.count - 1], SweepPoint(at: 67.5, hz: nyquist))
        XCTAssertEqual(hzAt(inc, 70), nyquist)
        let mid = hzAt(inc, 63.75)
        XCTAssertGreaterThan(mid, 2050)
        XCTAssertLessThan(mid, 2350)
    }

    func testResumeDuringTheSweepFromThatInstantsValueThenTheLaterPoints() throws {
        let s = try span()
        let during = try DS.djTimes(s, SourceAnchor(ctxTime: 100, offsetSec: 211.25))
        let out = DS.djSweepPoints(during, .out, nyquist)
        increasing(out)
        XCTAssertEqual(out[0].at, 100)
        XCTAssertEqual(out[0].hz, 20 * 110.0.squareRoot(), accuracy: 0.5e-9)
        XCTAssertEqual(out[out.count - 1], SweepPoint(at: during.doneAt, hz: DS.sweepOutToHz))
        for p in out.dropFirst() { XCTAssertGreaterThan(p.at, 100) }
        XCTAssertEqual(DS.djSweepPoints(during, .in, nyquist), [SweepPoint(at: 100, hz: nyquist)])
        let early = try DS.djTimes(s, SourceAnchor(ctxTime: 100, offsetSec: 203.75))
        let inc = DS.djSweepPoints(early, .in, nyquist)
        XCTAssertEqual(inc[0].at, 100)
        XCTAssertEqual(inc[0].hz, 200 * 120.0.squareRoot(), accuracy: 0.5e-6)
        XCTAssertEqual(inc[inc.count - 1].hz, nyquist)
        let out2 = DS.djSweepPoints(early, .out, nyquist)
        XCTAssertEqual(out2[0], SweepPoint(at: 100, hz: DS.sweepHpIdleHz))
        XCTAssertEqual(out2[out2.count - 1], SweepPoint(at: early.doneAt, hz: DS.sweepOutToHz))
    }

    func testResumeAtTheEndOfTheOverlapOnePoint() throws {
        let end = try DS.djTimes(try span(), SourceAnchor(ctxTime: 100, offsetSec: 215))
        XCTAssertEqual(DS.djSweepPoints(end, .out, nyquist), [SweepPoint(at: 100, hz: DS.sweepOutToHz)])
        XCTAssertEqual(DS.djSweepPoints(end, .in, nyquist), [SweepPoint(at: 100, hz: nyquist)])
    }
}
