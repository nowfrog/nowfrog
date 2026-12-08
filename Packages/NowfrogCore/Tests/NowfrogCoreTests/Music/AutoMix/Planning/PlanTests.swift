import Foundation
import XCTest
@testable import NowfrogCore

// SF src/core/automix/plan.test.ts (31 cases).
final class PlanTests: XCTestCase {
    typealias P = AutoMixPlan

    /// toBeCloseTo(x) with the default 2 digits.
    private let close2 = 0.005

    private struct A {
        var version = 1, loudnessLufs = -14.0, peak = 0.5, startSec = 0.0, endSec = 200.0, introEnergy = 0.1
        var outroEnergy = 0.1, outroShape = OutroShape.cut
    }

    private func analysis(_ over: (inout A) -> Void = { _ in }) -> TrackAnalysis {
        var a = A()
        over(&a)
        return TrackAnalysis(version: a.version, loudnessLufs: a.loudnessLufs, peak: a.peak, startSec: a.startSec,
                             endSec: a.endSec, introEnergy: a.introEnergy, outroEnergy: a.outroEnergy, outroShape: a.outroShape)
    }

    private let playlist = PlanContext(type: "playlist", shuffle: false, repeatMode: .off)
    private let album = PlanContext(type: "album", albumId: "A", shuffle: false, repeatMode: .off)

    private func input(_ over: (inout PlanInput) -> Void = { _ in }) -> PlanInput {
        var i = PlanInput(mode: .automix, fadeSec: 6, current: PlanTrack(durationSec: 200, analysis: analysis()),
                          next: PlanTrack(durationSec: 180, analysis: analysis { $0.endSec = 180 }), context: playlist)
        over(&i)
        return i
    }

    private func crossfade(_ plan: TransitionPlan, file: StaticString = #filePath, line: UInt = #line) throws -> CrossfadePlan {
        guard case let .crossfade(p) = plan else {
            XCTFail("expected crossfade, got \(plan)", file: file, line: line)
            throw CancellationError()
        }
        return p
    }

    private func gapless(_ plan: TransitionPlan, file: StaticString = #filePath, line: UInt = #line) throws -> GaplessPlan {
        guard case let .gapless(p) = plan else {
            XCTFail("expected gapless, got \(plan)", file: file, line: line)
            throw CancellationError()
        }
        return p
    }

    private func isGapless(_ plan: TransitionPlan) -> Bool { if case .gapless = plan { true } else { false } }
    private func isCrossfade(_ plan: TransitionPlan) -> Bool { if case .crossfade = plan { true } else { false } }

    private func db(_ gain: Double) -> Double { 20 * log10(gain) }

    private func track(_ durationSec: Double, _ analysis: TrackAnalysis? = nil, albumId: String? = nil) -> PlanTrack {
        PlanTrack(durationSec: durationSec, analysis: analysis, albumId: albumId)
    }

    // planTransition
    func testAlbumInOrderGapless() {
        let plan = P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -20 }, albumId: "A")
            $0.next = self.track(180, self.analysis { $0.loudnessLufs = -8 }, albumId: "A")
        })
        XCTAssertTrue(isGapless(plan))
        // without albumId on the tracks the album context is enough
        XCTAssertTrue(isGapless(P.planTransition(input { $0.context = self.album })))
        // also with Fade
        XCTAssertTrue(isGapless(P.planTransition(input { $0.mode = .fade; $0.context = self.album })))
    }

    func testShuffledAlbumNoGapless() {
        var shuffled = album; shuffled.shuffle = true
        XCTAssertTrue(isCrossfade(P.planTransition(input { $0.context = shuffled })))
        // and with Off no transition
        XCTAssertEqual(P.planTransition(input { $0.mode = .off; $0.context = shuffled }), TransitionPlan.none)
    }

    func testAlbumInOrderButNextFromAnotherAlbumNoGapless() {
        let plan = P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis(), albumId: "A")
            $0.next = self.track(180, self.analysis { $0.endSec = 180 }, albumId: "B")
        })
        XCTAssertTrue(isCrossfade(plan))
        // track without albumId but context of another album
        XCTAssertTrue(isCrossfade(P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis(), albumId: "B")
        })))
    }

    func testRepeatOneNone() {
        var one = playlist; one.repeatMode = .one
        var albumOne = album; albumOne.repeatMode = .one
        XCTAssertEqual(P.planTransition(input { $0.context = one }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.mode = .fade; $0.context = one }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.context = albumOne }), TransitionPlan.none)
    }

    func testRepeatAllFromTheLastToTheFirst() {
        // the next of the last track is the first: the plan does not tell them apart, the mix is there
        var all = playlist; all.repeatMode = .all
        XCTAssertTrue(isCrossfade(P.planTransition(input { $0.context = all })))
    }

    func testOffNoneWithAlbumInOrderGaplessAndGainOne() {
        XCTAssertEqual(P.planTransition(input { $0.mode = .off }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input {
            $0.mode = .off
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -20 })
            $0.albumRunGain = 2
        }), .gapless(GaplessPlan(outGain: 1, inGain: 1)))
    }

    func testFadeSliderLength() throws {
        let plan = try crossfade(P.planTransition(input { $0.mode = .fade; $0.fadeSec = 9 }))
        XCTAssertEqual(plan.durationSec, 9)
        // from the effective end, the new track from the start of the buffer
        XCTAssertEqual(plan.outStartSec, 200 - 9)
        XCTAssertEqual(plan.inOffsetSec, 0)
        let trimmed = try crossfade(P.planTransition(input {
            $0.mode = .fade; $0.fadeSec = 5
            $0.current = self.track(200, self.analysis { $0.endSec = 190 })
        }))
        XCTAssertEqual(trimmed.outStartSec, 185)
        // without analysis: at the end of the buffer, gains 1
        let raw = try crossfade(P.planTransition(input {
            $0.mode = .fade; $0.fadeSec = 12; $0.current = self.track(200); $0.next = self.track(180)
        }))
        XCTAssertEqual(raw, CrossfadePlan(outStartSec: 188, durationSec: 12, inOffsetSec: 0, outGain: 1, inGain: 1))
    }

    func testShortTrackThirtyPercentLimit() throws {
        // next of 20 s: at most 6 s even if the slider says 12
        let fade = try crossfade(P.planTransition(input {
            $0.mode = .fade; $0.fadeSec = 12
            $0.next = self.track(20, self.analysis { $0.endSec = 20 })
        }))
        XCTAssertEqual(fade.durationSec, 6, accuracy: close2)
        XCTAssertEqual(fade.outStartSec, 194, accuracy: close2)
        // long AutoMix (fade-out and soft entry) on a current track of 15 s: at most 4.5 s
        let auto = try crossfade(P.planTransition(input {
            $0.current = self.track(15, self.analysis { $0.endSec = 15; $0.outroShape = .fade; $0.outroEnergy = 0.005 })
            $0.next = self.track(180, self.analysis { $0.introEnergy = 0.005 })
        }))
        XCTAssertEqual(auto.durationSec, 4.5, accuracy: close2)
        XCTAssertEqual(auto.outStartSec, 10.5, accuracy: close2)
    }

    func testAutoMixWithoutAnalysisFourSecondFade() throws {
        let plan = try crossfade(P.planTransition(input { $0.current = self.track(200); $0.next = self.track(180) }))
        XCTAssertEqual(plan, CrossfadePlan(outStartSec: 196, durationSec: P.automixFallbackSec, inOffsetSec: 0, outGain: 1,
                                           inGain: 1))
        XCTAssertEqual(P.automixFallbackSec, 4)
        // one of the two missing is enough
        let currentMissing = try crossfade(P.planTransition(input { $0.current = self.track(200) }))
        XCTAssertEqual(currentMissing.durationSec, 4)
        XCTAssertEqual(currentMissing.outStartSec, 196)
        XCTAssertEqual(currentMissing.inOffsetSec, 0)
        let nextMissing = try crossfade(P.planTransition(input { $0.next = self.track(180) }))
        XCTAssertEqual(nextMissing.durationSec, 4)
        XCTAssertEqual(nextMissing.inOffsetSec, 0)
    }

    func testAutoMixCleanEndShortTransitionFadeOutLong() throws {
        let strong = 0.25 // about -12 dBFS RMS
        let soft = 0.01 // -40 dBFS RMS
        let cut = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.outroShape = .cut; $0.outroEnergy = strong })
            $0.next = self.track(180, self.analysis { $0.introEnergy = strong })
        }))
        XCTAssertGreaterThanOrEqual(cut.durationSec, 1)
        XCTAssertLessThanOrEqual(cut.durationSec, 3)
        let fade = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.outroShape = .fade; $0.outroEnergy = soft })
            $0.next = self.track(180, self.analysis { $0.introEnergy = soft })
        }))
        XCTAssertGreaterThanOrEqual(fade.durationSec, 6)
        XCTAssertLessThanOrEqual(fade.durationSec, 10)
        // mixed cases: in between
        let mixed = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.outroShape = .fade; $0.outroEnergy = soft })
            $0.next = self.track(180, self.analysis { $0.introEnergy = strong })
        }))
        XCTAssertGreaterThan(mixed.durationSec, cut.durationSec)
        XCTAssertLessThan(mixed.durationSec, fade.durationSec)
        XCTAssertEqual(P.automixMinSec, 1)
        XCTAssertEqual(P.automixMaxSec, 10)
    }

    func testAutoMixSkipsTheFinalAndInitialSilence() throws {
        let plan = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis {
                $0.startSec = 1; $0.endSec = 190; $0.outroShape = .cut; $0.outroEnergy = 0.25
            })
            $0.next = self.track(180, self.analysis { $0.startSec = 2.5; $0.introEnergy = 0.25 })
        }))
        XCTAssertEqual(plan.outStartSec + plan.durationSec, 190, accuracy: close2)
        XCTAssertEqual(plan.inOffsetSec, 2.5)
        // entry never past half of the new track
        let late = try crossfade(P.planTransition(input {
            $0.next = self.track(180, self.analysis { $0.startSec = 120; $0.endSec = 180 })
        }))
        XCTAssertEqual(late.inOffsetSec, 90)
        // start of the transition never before the effective start of the current track
        let tiny = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis {
                $0.startSec = 100; $0.endSec = 102; $0.outroShape = .fade; $0.outroEnergy = 0.005
            })
            $0.next = self.track(180, self.analysis { $0.introEnergy = 0.005 })
        }))
        XCTAssertEqual(tiny.outStartSec, 100)
        XCTAssertEqual(tiny.durationSec, 2)
    }

    func testNoNextNone() {
        XCTAssertEqual(P.planTransition(input { $0.next = nil }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.mode = .fade; $0.next = nil }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.context = self.album; $0.next = nil }), TransitionPlan.none)
    }

    func testUnknownDurationWithoutAnalysisNone() {
        XCTAssertEqual(P.planTransition(input { $0.mode = .fade; $0.current = self.track(0) }), TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.next = self.track(.nan) }), TransitionPlan.none)
    }

    func testLoudnessLevellingWithFadeAndAutoMix() throws {
        let plan = try crossfade(P.planTransition(input {
            $0.mode = .fade
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -18; $0.peak = 0.3 })
            $0.next = self.track(180, self.analysis { $0.loudnessLufs = -10; $0.peak = 0.9 })
        }))
        XCTAssertEqual(db(plan.outGain), 4, accuracy: close2)
        XCTAssertEqual(db(plan.inGain), -4, accuracy: close2)
    }

    func testAlbumInOrderGainOfTheFirstTrack() throws {
        let run = P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -20; $0.peak = 0.2 })
            $0.next = self.track(180, self.analysis { $0.loudnessLufs = -8 })
            $0.albumRunGain = 0.7
        })
        XCTAssertEqual(run, .gapless(GaplessPlan(outGain: 0.7, inGain: 0.7)))
        // without albumRunGain the current track opens the run: its gain for both
        let first = try gapless(P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -20; $0.peak = 0.2 })
            $0.next = self.track(180, self.analysis { $0.loudnessLufs = -8 })
        }))
        XCTAssertEqual(db(first.outGain), 6, accuracy: close2)
        XCTAssertEqual(first.inGain, first.outGain)
    }

    // planTransition: correzioni della revisione
    func testAlbumInOrderTheRunGainDoesNotClipTheNewTrack() throws {
        // the run starts quiet (-25 LUFS, peak 0.1): run gain 2.0; the new track has peak 1
        let runGain = P.gainFor(analysis { $0.loudnessLufs = -25; $0.peak = 0.1 })
        XCTAssertEqual(runGain, 2, accuracy: 0.05)
        let plan = try gapless(P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -25; $0.peak = 0.1 })
            $0.next = self.track(180, self.analysis { $0.loudnessLufs = -10; $0.peak = 1 })
            $0.albumRunGain = runGain
        }))
        XCTAssertEqual(plan.inGain, 1)
        XCTAssertEqual(plan.outGain, runGain, accuracy: close2)
        // the current track too: with peak 0.8 at most 1.25
        let out = try gapless(P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.peak = 0.8 })
            $0.albumRunGain = 2
        }))
        XCTAssertEqual(out.outGain, 1.25, accuracy: close2)
    }

    func testAlbumInOrderNextWithoutAnalysisDoesNotPassOne() {
        // run gain 2 (+6 dB): the new track has an unknown peak, no blind boost
        XCTAssertEqual(P.planTransition(input {
            $0.context = self.album
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -25; $0.peak = 0.1 })
            $0.next = self.track(180)
            $0.albumRunGain = 2
        }), .gapless(GaplessPlan(outGain: 2, inGain: 1)))
        // the current track without analysis too (and without currentGain): outGain at most 1
        XCTAssertEqual(P.planTransition(input {
            $0.context = self.album; $0.current = self.track(200); $0.next = self.track(180); $0.albumRunGain = 2
        }), .gapless(GaplessPlan(outGain: 1, inGain: 1)))
        // a run gain under 1 stays as it is
        XCTAssertEqual(P.planTransition(input { $0.context = self.album; $0.next = self.track(180); $0.albumRunGain = 0.7 }),
                       .gapless(GaplessPlan(outGain: 0.7, inGain: 0.7)))
    }

    func testRepeatAllInAnAlbumFromTheLastToTheFirstThereIsTheMix() {
        var repeatAll = album; repeatAll.repeatMode = .all
        XCTAssertTrue(isGapless(P.planTransition(input { $0.context = repeatAll })))
        XCTAssertTrue(isCrossfade(P.planTransition(input { $0.context = repeatAll; $0.wrapsAround = true })))
        XCTAssertEqual(P.planTransition(input { $0.mode = .off; $0.context = repeatAll; $0.wrapsAround = true }),
                       TransitionPlan.none)
    }

    func testCurrentGainWinsForOutGain() throws {
        let fade = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.loudnessLufs = -20; $0.peak = 0.1 })
            $0.currentGain = 1.3
        }))
        XCTAssertEqual(fade.outGain, 1.3)
        XCTAssertEqual(P.planTransition(input { $0.context = self.album; $0.albumRunGain = 0.7; $0.currentGain = 0.9 }),
                       .gapless(GaplessPlan(outGain: 0.9, inGain: 0.7)))
        XCTAssertEqual(P.planTransition(input { $0.mode = .off; $0.context = self.album; $0.currentGain = 0.9 }),
                       .gapless(GaplessPlan(outGain: 0.9, inGain: 1)))
    }

    func testAlbumContextIfTheCurrentTrackHasAnAlbumIdTheNextMustHaveTheSame() {
        let current = track(200, analysis(), albumId: "A")
        XCTAssertTrue(isCrossfade(P.planTransition(input { $0.context = self.album; $0.current = current })))
        XCTAssertTrue(isGapless(P.planTransition(input {
            $0.context = self.album; $0.current = current; $0.next = self.track(180, self.analysis(), albumId: "A")
        })))
    }

    func testAutoMixWithoutAnalysisOfTheNextFourSecondsFromTheEffectiveEnd() throws {
        let plan = try crossfade(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.endSec = 190 }); $0.next = self.track(180)
        }))
        XCTAssertEqual(plan.durationSec, 4)
        XCTAssertEqual(plan.outStartSec, 186)
        XCTAssertEqual(plan.inOffsetSec, 0)
    }

    func testNonFiniteValuesGainOneOffsetZero() throws {
        XCTAssertEqual(P.gainFor(analysis { $0.loudnessLufs = .nan }), 1)
        XCTAssertEqual(P.gainFor(analysis { $0.peak = .infinity }), 1)
        let plan = try crossfade(P.planTransition(input { $0.next = self.track(180, self.analysis { $0.startSec = .nan }) }))
        XCTAssertEqual(plan.inOffsetSec, 0)
    }

    func testEndSecBeforeStartSecNone() {
        XCTAssertEqual(P.planTransition(input {
            $0.current = self.track(200, self.analysis { $0.startSec = 50; $0.endSec = 40 })
        }), TransitionPlan.none)
    }

    func testEndSecPastTheDurationStopsAtTheEndOfTheBuffer() throws {
        let plan = try crossfade(P.planTransition(input {
            $0.mode = .fade; $0.fadeSec = 5; $0.current = self.track(200, self.analysis { $0.endSec = 210 })
        }))
        XCTAssertEqual(plan.outStartSec, 195)
        XCTAssertEqual(plan.outStartSec + plan.durationSec, 200)
    }

    func testInvalidFadeSecOrOutsideOneToTwelve() throws {
        XCTAssertEqual(try crossfade(P.planTransition(input { $0.mode = .fade; $0.fadeSec = .nan })).durationSec, 6)
        XCTAssertEqual(try crossfade(P.planTransition(input { $0.mode = .fade; $0.fadeSec = 30 })).durationSec, 12)
        XCTAssertEqual(try crossfade(P.planTransition(input { $0.mode = .fade; $0.fadeSec = 0 })).durationSec, 1)
        XCTAssertEqual(try crossfade(P.planTransition(input { $0.mode = .fade; $0.fadeSec = -3 })).durationSec, 1)
    }

    // gainFor
    func testGainForWithoutAnalysisOne() {
        XCTAssertEqual(P.gainFor(nil), 1)
    }

    func testGainForBringsTheLoudnessToTheTarget() {
        XCTAssertEqual(P.loudnessTargetLufs, -14)
        XCTAssertEqual(P.gainFor(analysis { $0.loudnessLufs = -14 }), 1, accuracy: close2)
        XCTAssertEqual(db(P.gainFor(analysis { $0.loudnessLufs = -17; $0.peak = 0.1 })), 3, accuracy: close2)
        XCTAssertEqual(db(P.gainFor(analysis { $0.loudnessLufs = -11 })), -3, accuracy: close2)
    }

    func testGainForSixDbLimitsAndPeak() {
        XCTAssertEqual(P.maxGainDb, 6)
        XCTAssertEqual(db(P.gainFor(analysis { $0.loudnessLufs = -30; $0.peak = 0.1 })), 6, accuracy: close2)
        XCTAssertEqual(db(P.gainFor(analysis { $0.loudnessLufs = -2; $0.peak = 1 })), -6, accuracy: close2)
        // +6 dB wanted, but the peak 0.8 allows at most 1.25
        let g = P.gainFor(analysis { $0.loudnessLufs = -25; $0.peak = 0.8 })
        XCTAssertEqual(g, 1.25, accuracy: close2)
        XCTAssertLessThanOrEqual(g * 0.8, 1)
        // peak already above 1: the gain goes under 1 even if the loudness would ask to raise
        XCTAssertEqual(P.gainFor(analysis { $0.loudnessLufs = -20; $0.peak = 1.25 }), 0.8, accuracy: close2)
    }

    // automixSoftness
    func testAutomixSoftnessZeroHardOneSoftAndTheAutoMixLengthFollowsIt() {
        let hard = analysis { $0.outroShape = .cut; $0.outroEnergy = 0.5; $0.introEnergy = 0.5 }
        let soft = analysis { $0.outroShape = .fade; $0.outroEnergy = 0.5; $0.introEnergy = 0.01 }
        XCTAssertEqual(AutoMixPlanShared.automixSoftness(hard, hard), 0)
        XCTAssertEqual(AutoMixPlanShared.automixSoftness(soft, soft), 1)
        // clean strong exit (0), quiet entry (1)
        XCTAssertEqual(AutoMixPlanShared.automixSoftness(hard, soft), 0.5)
        for (o, i) in [(hard, hard), (soft, soft), (hard, soft), (analysis(), analysis())] {
            XCTAssertEqual(P.automixDurationSec(o, i),
                           P.automixMinSec + (P.automixMaxSec - P.automixMinSec) * AutoMixPlanShared.automixSoftness(o, i),
                           accuracy: 0.5e-12)
        }
    }

    // planCleanCrossfade
    func testPlanCleanCrossfadeIsTodaysAutoMixCrossfadeAlsoFromDjMode() {
        let cases: [(inout PlanInput) -> Void] = [
            { _ in },
            { $0.current = self.track(200, self.analysis {
                $0.startSec = 1; $0.endSec = 190; $0.outroShape = .fade; $0.outroEnergy = 0.01
            }) },
            { $0.next = self.track(180) },
            { $0.current = self.track(200); $0.next = self.track(180) },
            { $0.currentGain = 0.7 },
        ]
        for over in cases {
            let automix = P.planTransition(input { over(&$0); $0.mode = .automix })
            XCTAssertEqual(P.planCleanCrossfade(input { over(&$0); $0.mode = .automix }), automix)
            XCTAssertEqual(P.planCleanCrossfade(input { over(&$0); $0.mode = .dj }), automix)
            XCTAssertEqual(P.planCleanCrossfade(input { over(&$0); $0.mode = .fade; $0.fadeSec = 12 }), automix)
        }
    }

    func testPlanCleanCrossfadeNoNextOrUnknownDurationNone() {
        XCTAssertEqual(P.planCleanCrossfade(input { $0.next = nil }), TransitionPlan.none)
        XCTAssertEqual(P.planCleanCrossfade(input { $0.next = self.track(.nan) }), TransitionPlan.none)
    }
}
