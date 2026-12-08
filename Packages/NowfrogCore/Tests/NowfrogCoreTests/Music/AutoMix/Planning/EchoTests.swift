import XCTest
@testable import NowfrogCore

// SF src/core/automix/echo.test.ts (10 cases).
final class EchoTests: XCTestCase {
    typealias E = AutoMixEcho
    private let curvePoints = AutoMixSchedule.curvePoints

    /// Analysis with the outro grid at `bpm` and reliability `confidence`; without bpm no grid.
    private func analysis(_ bpm: Double? = nil, _ confidence: Double = 0.9) -> TrackAnalysis {
        let grid = bpm.map { BeatGrid(bpm: $0, downbeatSec: 150.3, confidence: confidence, fromSec: 150, toSec: 240) }
        return TrackAnalysis(version: 2, loudnessLufs: -14, peak: 0.5, startSec: 0.2, endSec: 238, introEnergy: 0.5,
                             outroEnergy: 0.5, outroShape: .cut,
                             rhythm: RhythmAnalysis(intro: grid, outro: grid, introPhrases: [], outroPhrases: []))
    }

    // costanti
    func testEchoValues() {
        XCTAssertEqual(E.defaultDelaySec, 0.375)
        XCTAssertEqual(E.minDelaySec, 0.25)
        XCTAssertEqual(E.maxDelaySec, 0.75)
        XCTAssertEqual(E.minConfidence, 0.4)
        XCTAssertEqual(E.feedback, 0.55)
        XCTAssertEqual(E.maxFeedback, 0.9)
        XCTAssertEqual(E.send, 0.75)
        XCTAssertEqual(E.highpassHz, 250)
        XCTAssertEqual(E.tailFloor, 0.001)
        XCTAssertGreaterThanOrEqual(E.maxDelayNodeSec, E.maxDelaySec)
        XCTAssertGreaterThanOrEqual(E.maxDelayNodeSec, E.defaultDelaySec)
    }

    // echoDelaySec
    func testOneBeatOfTheOutgoingTrack() {
        XCTAssertEqual(E.echoDelaySec(120), 0.5, accuracy: 0.5e-12)
        XCTAssertEqual(E.echoDelaySec(128), 60 / 128, accuracy: 0.5e-12)
        XCTAssertEqual(E.echoDelaySec(100), 0.6, accuracy: 0.5e-12)
    }

    func testOutOfRangeDoubledOrHalvedStaysInTempo() {
        XCTAssertEqual(E.echoDelaySec(70), 30.0 / 70, accuracy: 0.5e-12)
        XCTAssertEqual(E.echoDelaySec(60), 0.5, accuracy: 0.5e-12)
        XCTAssertEqual(E.echoDelaySec(250), 0.48, accuracy: 0.5e-12)
        for bpm in [60.0, 75, 90, 128, 140, 174, 200] {
            let d = E.echoDelaySec(bpm)
            XCTAssertGreaterThanOrEqual(d, E.minDelaySec)
            XCTAssertLessThanOrEqual(d, E.maxDelaySec)
            let beats = d / (60 / bpm)
            XCTAssertTrue([0.25, 0.5, 1, 2, 4].contains { abs(beats - $0) < 1e-9 })
        }
    }

    func testWithoutValidBpmTheDefault() {
        XCTAssertEqual(E.echoDelaySec(), E.defaultDelaySec)
        XCTAssertEqual(E.echoDelaySec(0), E.defaultDelaySec)
        XCTAssertEqual(E.echoDelaySec(-120), E.defaultDelaySec)
        XCTAssertEqual(E.echoDelaySec(.nan), E.defaultDelaySec)
        XCTAssertEqual(E.echoDelaySec(.infinity), E.defaultDelaySec)
    }

    // echoOutFor
    func testBpmOfTheOutroGridIfReliableEnough() {
        XCTAssertEqual(E.echoOutFor(analysis(120)), EchoOut(delaySec: 0.5, feedback: E.feedback, send: E.send))
        XCTAssertEqual(E.echoOutFor(analysis(120, 0.5)).delaySec, 0.5, accuracy: 0.5e-12)
        XCTAssertEqual(E.echoOutFor(analysis(120, E.minConfidence)).delaySec, 0.5, accuracy: 0.5e-12)
    }

    func testUnsureMissingGridNoRhythmOrNoAnalysisDefaultDelay() {
        XCTAssertEqual(E.echoOutFor(analysis(120, 0.3)).delaySec, E.defaultDelaySec)
        XCTAssertEqual(E.echoOutFor(analysis()).delaySec, E.defaultDelaySec)
        var v1 = analysis(120)
        XCTAssertNotNil(v1.rhythm)
        v1.rhythm = nil
        v1.version = 1
        XCTAssertEqual(E.echoOutFor(v1).delaySec, E.defaultDelaySec)
        let fallback = EchoOut(delaySec: E.defaultDelaySec, feedback: E.feedback, send: E.send)
        XCTAssertEqual(E.echoOutFor(nil), fallback)
    }

    // validEcho
    func testValuesInDomainYesOutsideOrNonFiniteNo() {
        let ok = EchoOut(delaySec: 0.5, feedback: 0.45, send: 0.6)
        func with(_ f: (inout EchoOut) -> Void) -> EchoOut { var e = ok; f(&e); return e }
        XCTAssertTrue(E.validEcho(ok))
        XCTAssertTrue(E.validEcho(with { $0.delaySec = E.maxDelayNodeSec }))
        XCTAssertTrue(E.validEcho(with { $0.feedback = 0; $0.send = 0 }))
        XCTAssertFalse(E.validEcho(with { $0.delaySec = 0 }))
        XCTAssertFalse(E.validEcho(with { $0.delaySec = E.maxDelayNodeSec + 0.01 }))
        XCTAssertFalse(E.validEcho(with { $0.feedback = E.maxFeedback }))
        XCTAssertFalse(E.validEcho(with { $0.feedback = 1.2 }))
        XCTAssertFalse(E.validEcho(with { $0.feedback = -0.1 }))
        XCTAssertFalse(E.validEcho(with { $0.send = 1.01 }))
        let keys: [WritableKeyPath<EchoOut, Double>] = [\.delaySec, \.feedback, \.send]
        for key in keys {
            for bad in [Double.nan, .infinity, -.infinity] {
                XCTAssertFalse(E.validEcho(with { $0[keyPath: key] = bad }), "\(key)")
            }
        }
    }

    // echoTailSec
    func testRepeatsDownToMinus60DbPlusOneOfMargin() {
        XCTAssertEqual(E.echoTailSec(EchoOut(delaySec: 0.5, feedback: 0.45, send: 0.6)), 5, accuracy: 0.5e-12)
        XCTAssertLessThanOrEqual(pow(0.45, 9), E.tailFloor)
        XCTAssertGreaterThan(pow(0.45, 8), E.tailFloor)
        XCTAssertEqual(E.echoTailSec(EchoOut(delaySec: 0.4, feedback: 0, send: 0.6)), 0.8, accuracy: 0.5e-12)
    }

    // echoSendCurve
    private let echo = EchoOut(delaySec: 0.5, feedback: 0.45, send: 0.6)

    func testRisesFromZeroToOutGainTimesSendWhileTheDirectFalls() {
        let c = E.echoSendCurve(echo, outGain: 0.8, from: 0, points: curvePoints)
        XCTAssertEqual(c.count, curvePoints)
        XCTAssertEqual(c[0], 0)
        XCTAssertEqual(Double(c[curvePoints - 1]), 0.48, accuracy: 0.5e-6)
        for i in 1..<c.count { XCTAssertGreaterThan(c[i], c[i - 1]) }
        let third = Int(JSMath.round(Double(curvePoints - 1) / 3))
        XCTAssertEqual(Double(c[third]), 0.48 * sin(Double.pi / 6), accuracy: 0.5e-2)
    }

    func testFromAFractionResumeStartsFromThatFractionsValue() {
        let c = E.echoSendCurve(echo, outGain: 1, from: 0.5, points: curvePoints)
        XCTAssertEqual(Double(c[0]), 0.6 * 0.5.squareRoot(), accuracy: 0.5e-6)
        XCTAssertEqual(Double(c[curvePoints - 1]), 0.6, accuracy: 0.5e-6)
        XCTAssertEqual(Double(E.echoSendCurve(echo, outGain: 1, from: 2, points: curvePoints)[0]), 0.6, accuracy: 0.5e-6)
    }
}
