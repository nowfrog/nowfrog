import XCTest
@testable import NowfrogCore

// SF src/core/automix/tricks.test.ts (16 cases).
final class TricksTests: XCTestCase {
    typealias K = AutoMixTricks
    typealias TV = AutoMixTricks.TimedValue
    private let curvePoints = AutoMixSchedule.curvePoints
    private let nyq = 24000.0

    private func grid(bpm: Double = 120, downbeatSec: Double = 100, confidence: Double = 0.9, fromSec: Double = 100,
                      toSec: Double = 200) -> BeatGrid {
        BeatGrid(bpm: bpm, downbeatSec: downbeatSec, confidence: confidence, fromSec: fromSec, toSec: toSec)
    }

    private func analysis(intro: BeatGrid? = nil, outro: BeatGrid? = nil, startSec: Double = 0.5, outE: Double = 0.5,
                          inE: Double = 0.5, shape: OutroShape = .cut) -> TrackAnalysis {
        TrackAnalysis(version: 2, loudnessLufs: -14, peak: 0.5, startSec: startSec, endSec: 199, introEnergy: inE,
                      outroEnergy: outE, outroShape: shape,
                      rhythm: RhythmAnalysis(intro: intro, outro: outro, introPhrases: [], outroPhrases: []))
    }

    private func score(_ trick: DjTrick, _ durationSec: Double, outStartSec: Double = 150) -> TrickScore {
        K.trickScore(trick, outStartSec: outStartSec, durationSec: durationSec, outGain: 0.8, inGain: 1.2, openHz: nyq,
                     points: curvePoints)
    }

    private func sum(_ xs: [Double]) -> Double { xs.reduce(0, +) }

    // scelta del trucco
    func testFadingOutroRiserDiveEcho() {
        XCTAssertEqual(K.trickPool(analysis(shape: .fade), analysis()), [.trick(.riser), .trick(.dive), .echo])
    }

    func testStrongEndAndStrongStartInTempoTricksOrTheOnesWithoutTempo() {
        XCTAssertEqual(K.trickPool(analysis(outro: grid()), analysis()),
                       [.trick(.cut), .trick(.roll), .trick(.stutter), .trick(.loopBuild), .trick(.backspin)])
        XCTAssertEqual(K.trickPool(analysis(), analysis()), [.trick(.backspin), .trick(.brake), .trick(.tapeStop)])
    }

    func testStrongEndAndSoftStartSoftEnd() {
        XCTAssertEqual(K.trickPool(analysis(outro: grid()), analysis(inE: 0.001)),
                       [.trick(.brake), .trick(.roll), .trick(.loopBuild), .echo])
        XCTAssertEqual(K.trickPool(analysis(), analysis(inE: 0.001)), [.trick(.brake), .trick(.tapeStop), .echo])
        XCTAssertEqual(K.trickPool(analysis(outE: 0.001), analysis()), [.trick(.riser), .trick(.dive), .trick(.tapeStop), .echo])
    }

    func testWithoutAnalysisOnlyEchoChoiceInTurnFromLengths() {
        XCTAssertEqual(K.trickPool(nil, analysis()), [.echo])
        let out = analysis(outro: grid())
        XCTAssertEqual(K.chooseTrick(out, analysis(), 200, 100), .trick(.cut))
        XCTAssertEqual(K.chooseTrick(out, analysis(), 201, 100), .trick(.roll))
        XCTAssertEqual(K.chooseTrick(out, analysis(), 201, 100), .trick(.roll))
        XCTAssertEqual(K.chooseTrick(out, analysis(), .nan, 100), .trick(.cut))
    }

    // durate e posizioni
    func testLengthUpToTheAttack() {
        XCTAssertEqual(K.trickLengthSec(.brake, 0), K.brakeSec)
        XCTAssertEqual(K.trickLengthSec(.tapeStop, 0), K.tapeStopSec)
        XCTAssertEqual(K.trickLengthSec(.backspin, 0), K.backspinSec)
        XCTAssertEqual(K.trickLengthSec(.cut, 0.5), K.cutSec)
        XCTAssertEqual(K.trickLengthSec(.roll, 0.5), 4)
        XCTAssertEqual(K.trickLengthSec(.stutter, 0.5), 2)
        XCTAssertEqual(K.trickLengthSec(.loopBuild, 0.5), 8)
    }

    func testStartTheLastBarStartWithTheTrickOverByTheEnd() {
        XCTAssertEqual(K.trickStartSec(grid(), 150, 4, 0)!, 146, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickStartSec(grid(), 150.9, 4, 0)!, 146, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickStartSec(nil, 150.9, 4, 0)!, 146.9, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickStartSec(grid(confidence: 0.2), 150.9, 4, 0)!, 146.9, accuracy: 0.5e-9)
        XCTAssertNil(K.trickStartSec(grid(), 3, 4, 0))
    }

    func testEntryIntroDownbeatMovedBackByTheTrickLength() {
        let a = analysis(intro: grid(downbeatSec: 0.6, fromSec: 0.5, toSec: 90))
        XCTAssertEqual(K.trickInOffsetSec(a, 1.6), 1, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickInOffsetSec(a, 0.5), 0.1, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickInOffsetSec(analysis(startSec: 3), 1.6), 1.4, accuracy: 0.5e-9)
        XCTAssertEqual(K.trickInOffsetSec(analysis(startSec: 0.5), 1.6), 0)
    }

    func testValidTrick() {
        XCTAssertTrue(K.validTrick(.fade(kind: .riser), 5, 100))
        XCTAssertTrue(K.validTrick(.cut(kind: .brake, inAtSec: K.brakeSec, beatSec: 0), K.brakeSec + K.slamSec, 100))
        XCTAssertFalse(K.validTrick(.cut(kind: .brake, inAtSec: K.brakeSec, beatSec: 0), K.brakeSec + 0.01, 100))
        XCTAssertFalse(K.validTrick(.cut(kind: .brake, inAtSec: .nan, beatSec: 0), 2, 100))
        XCTAssertTrue(K.validTrick(.cut(kind: .roll, inAtSec: 4, beatSec: 0.5), 4.05, 100))
        XCTAssertFalse(K.validTrick(.cut(kind: .roll, inAtSec: 3, beatSec: 0.5), 4.05, 100))
        XCTAssertFalse(K.validTrick(.cut(kind: .roll, inAtSec: 0, beatSec: 0), 4.05, 100))
        XCTAssertFalse(K.validTrick(.cut(kind: .backspin, inAtSec: K.backspinSec, beatSec: 0), 1.05, 1))
    }

    // partiture
    func testBrakeFullUntilFadeFromThenZeroRateToEndRateNewMutedUntilAttack() {
        let d = K.brakeSec + K.slamSec
        let s = score(.cut(kind: .brake, inAtSec: K.brakeSec, beatSec: 0), d)
        XCTAssertEqual(s.outRate, [TV(atSec: 0, value: 1), TV(atSec: K.brakeSec, value: K.brakeEndRate)])
        for i in 0..<curvePoints {
            let t = (d * Double(i)) / Double(curvePoints - 1)
            if t <= K.brakeFadeFrom * K.brakeSec { XCTAssertEqual(Double(s.outGain[i]), 0.8, accuracy: 0.5e-6) }
            if t >= K.brakeSec { XCTAssertEqual(s.outGain[i], 0) }
            if t < K.brakeSec - 1e-9 { XCTAssertEqual(s.inGain[i], 0) } else { XCTAssertEqual(Double(s.inGain[i]), 1.2, accuracy: 0.5e-6) }
        }
        XCTAssertEqual(s.shots, [])
    }

    func testRollStutterLoopRepeatsFromTheSamePointOneAfterTheOtherWithHighPass() {
        let cases: [(CutTrickKind, [Double])] = [(.roll, K.rollPatternBeats), (.stutter, K.stutterPatternBeats),
                                                 (.loopBuild, K.loopBuildPatternBeats)]
        for (kind, pattern) in cases {
            let inAt = sum(pattern) * 0.5
            let s = score(.cut(kind: kind, inAtSec: inAt, beatSec: 0.5), inAt + K.slamSec)
            XCTAssertEqual(s.shots.count, pattern.count)
            XCTAssertTrue(s.shots.allSatisfy { $0.fromSec == 150 && !$0.reverse })
            let last = s.shots[s.shots.count - 1]
            XCTAssertEqual(last.atSec + last.durationSec, inAt, accuracy: 0.5e-12)
            XCTAssertEqual(Double(s.outGain[0]), 0.8, accuracy: 0.5e-6)
            XCTAssertTrue(s.outGain.dropFirst().allSatisfy { $0 == 0 })
            XCTAssertEqual(s.shotHp?.first, TimedHz(atSec: 0, hz: K.trickSweepFromHz))
        }
    }

    func testStutterEighthSlicesPlayedForGateOfTheRepeat() {
        let s = score(.cut(kind: .stutter, inAtSec: 2, beatSec: 0.5), 2.05)
        let first = s.shots[0]
        XCTAssertEqual(first.durationSec, 0.25)
        XCTAssertEqual(first.lenSec, 0.25)
        XCTAssertEqual(first.envelope[first.envelope.count - 1].atSec, 0.25 * K.stutterGate, accuracy: 0.5e-12)
        let last = s.shots[s.shots.count - 1]
        XCTAssertEqual(last.envelope[last.envelope.count - 1].atSec, 0.125 * K.stutterGate, accuracy: 0.5e-12)
        XCTAssertEqual(last.envelope[2].atSec, 0.125 * K.stutterGate - K.shotEdgeSec, accuracy: 0.5e-12)
    }

    func testBackspinMusicBeforeTheStartBackwardsFasterAndFaster() {
        let s = score(.cut(kind: .backspin, inAtSec: K.backspinSec, beatSec: 0), K.backspinSec + K.slamSec)
        XCTAssertEqual(s.shots.count, 1)
        let shot = s.shots[0]
        XCTAssertTrue(shot.reverse)
        XCTAssertEqual(shot.fromSec, 150 - K.backspinAudioSec, accuracy: 0.5e-12)
        XCTAssertEqual(shot.lenSec, K.backspinAudioSec)
        XCTAssertEqual(shot.rate, [TV(atSec: 0, value: 1), TV(atSec: K.backspinSec, value: K.backspinTopRate)])
        XCTAssertEqual(K.backspinAudioSec, (K.backspinSec * (1 + K.backspinTopRate)) / 2, accuracy: 0.5e-12)
    }

    func testCutOutgoingDropsToZeroInCutSec() {
        let s = score(.cut(kind: .cut, inAtSec: K.cutSec, beatSec: 0.5), K.cutSec + K.slamSec)
        XCTAssertEqual(Double(s.outGain[0]), 0.8, accuracy: 0.5e-6)
        XCTAssertEqual(s.outGain[curvePoints - 1], 0)
        XCTAssertEqual(Double(s.inGain[curvePoints - 1]), 1.2, accuracy: 0.5e-6)
    }

    func testRiserAndDiveEqualPowerWithRisingHighPassOrClosingLowPass() {
        let riser = score(.fade(kind: .riser), 6)
        XCTAssertEqual(Double(riser.outGain[0]), 0.8, accuracy: 0.5e-6)
        XCTAssertEqual(Double(riser.outGain[curvePoints - 1]), 0, accuracy: 0.5e-6)
        XCTAssertEqual(Double(riser.inGain[curvePoints - 1]), 1.2, accuracy: 0.5e-6)
        XCTAssertEqual(riser.outHp?[0], TimedHz(atSec: 0, hz: K.trickSweepFromHz))
        XCTAssertEqual(riser.outHp?[curvePoints - 1], TimedHz(atSec: 6, hz: K.riserHpToHz))
        XCTAssertNil(riser.outLp)
        let dive = score(.fade(kind: .dive), 6)
        XCTAssertEqual(dive.outLp?[0], TimedHz(atSec: 0, hz: nyq))
        XCTAssertEqual(dive.outLp?[curvePoints - 1], TimedHz(atSec: 6, hz: K.diveLpToHz))
        XCTAssertNil(dive.outHp)
    }

    func testLogSweepEqualStepsInOctaves() {
        let pts = K.logSweep(10, 14, 20, 2000, 5)
        XCTAssertEqual(pts[0], TimedHz(atSec: 10, hz: 20))
        XCTAssertEqual(pts[4], TimedHz(atSec: 14, hz: 2000))
        XCTAssertEqual(pts[2].hz, (20.0 * 2000).squareRoot(), accuracy: 0.5e-9)
    }

    func testAllCutTricksHaveFiniteOrderedScores() {
        for kind in CutTrickKind.allCases {
            let inAt = K.trickLengthSec(kind, 0.5)
            let s = score(.cut(kind: kind, inAtSec: inAt, beatSec: 0.5), inAt + K.slamSec)
            XCTAssertTrue((s.outGain + s.inGain).allSatisfy { $0.isFinite })
            for shot in s.shots {
                XCTAssertGreaterThan(shot.durationSec, 0)
                XCTAssertTrue(shot.envelope.indices.allSatisfy { $0 == 0 || shot.envelope[$0].atSec >= shot.envelope[$0 - 1].atSec })
            }
        }
    }
}
