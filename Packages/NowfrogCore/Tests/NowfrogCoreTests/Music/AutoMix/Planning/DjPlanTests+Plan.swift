import XCTest
@testable import NowfrogCore

// SF src/core/automix/djPlan.test.ts, describe "planTransition con dj" (10 cases): they need AutoMixPlan.planTransition.
extension DjPlanTests {
    typealias P = AutoMixPlan

    private func albumTracks(_ i: inout PlanInput) {
        i.context = Self.album
        i.current = PlanTrack(durationSec: 240, analysis: Self.rhythmic(), albumId: "A")
        var o = RhythmicOptions(); o.endSec = 199
        i.next = PlanTrack(durationSec: 200, analysis: Self.rhythmic(o), albumId: "A")
    }

    private func crossfadeOf(_ plan: TransitionPlan, file: StaticString = #filePath, line: UInt = #line) throws -> CrossfadePlan {
        guard case let .crossfade(p) = plan else {
            XCTFail("expected crossfade, got \(plan)", file: file, line: line)
            throw CancellationError()
        }
        return p
    }

    private func isDj(_ plan: TransitionPlan) -> Bool { if case .dj = plan { true } else { false } }

    func testPlanTransitionReliableGridsDjPlanWithTheCrossfadeGains() throws {
        let i = input()
        guard case let .dj(plan) = P.planTransition(i) else { return XCTFail("dj expected") }
        XCTAssertEqual(plan.outGain, P.gainFor(i.current.analysis))
        XCTAssertEqual(plan.inGain, P.gainFor(i.next?.analysis))
        guard case let .dj(kept) = P.planTransition(input { $0.currentGain = 0.7 }) else { return XCTFail("dj expected") }
        XCTAssertEqual(kept.outGain, 0.7)
    }

    func testPlanTransitionProvisionalPlanExitAtMostMaxExitBeforeEndSecBeforeTheEffectiveEnd() throws {
        // only exit phrase ~80 s before the effective end (238 s): today's DJ would take it
        let early = 148.3 + 5 * bar(128)
        var o = RhythmicOptions(); o.outroPhrases = [early]
        let i = input(out: o)
        XCTAssertEqual(try dj(i).outStartSec, early, accuracy: 0.5e-9)
        // no phrase in the last 45 s: no dj, whatever lower notBeforeSec
        for notBeforeSec in [nil, 0, 100] as [Double?] {
            var j = i; j.notBeforeSec = notBeforeSec
            XCTAssertFalse(isDj(P.planTransition(j)))
        }
        // with the usual phrases the exit stays in the last 45 s
        guard case let .dj(plan) = P.planTransition(input()) else { return XCTFail("dj expected") }
        XCTAssertGreaterThanOrEqual(plan.outStartSec, 238 - AutoMixMixPoints.maxExitBeforeEndSec)
    }

    func testPlanTransitionAlbumInOrderGaplessEvenWithPerfectGrids() {
        let plan = P.planTransition(input(albumTracks))
        guard case .gapless = plan else { return XCTFail("gapless expected") }
        XCTAssertEqual(plan, P.planTransition(input { self.albumTracks(&$0); $0.mode = .automix }))
        // Repeat all from the last to the first: the mix is there, and it is dj
        XCTAssertTrue(isDj(P.planTransition(input { self.albumTracks(&$0); $0.wrapsAround = true })))
    }

    func testPlanTransitionUnsureDjADjExitBeatRollOnTheLastBarThatFitsWithTheReason() throws {
        var o = RhythmicOptions(); o.confidence = 0.45
        let uncertain = input { $0.current = PlanTrack(durationSec: 241, analysis: Self.rhythmic(o)) }
        let plan = try crossfadeOf(P.planTransition(uncertain))
        XCTAssertEqual(plan.djReason, .beat)
        XCTAssertNil(plan.echo)
        // strong end and strong start, known tempo: roll; 8 beats at 128 BPM = 3.75 s
        XCTAssertEqual(plan.trick, .cut(kind: .roll, inAtSec: (8 * 60) / 128, beatSec: 60.0 / 128))
        XCTAssertEqual(plan.durationSec, (8 * 60) / 128 + AutoMixTricks.slamSec, accuracy: 0.5e-12)
        // last bar start (148.3 + k · 1.875) with the roll over by the effective end (238)
        XCTAssertEqual(plan.outStartSec, 148.3 + 45 * bar(128), accuracy: 0.5e-9)
        XCTAssertLessThanOrEqual(plan.outStartSec + (8 * 60) / 128, 238)
        // the new track attacks on one of its downbeats: entry moved back by the roll's length
        XCTAssertEqual(plan.inOffsetSec + (8 * 60) / 128, 0.4 + 2 * bar(128), accuracy: 0.5e-9)
    }

    func testPlanTransitionFarBpmReasonWithBothBpmWithoutRhythmTapeStopWithoutAnalysisOnlyEcho() throws {
        var o = RhythmicOptions(); o.bpm = 128
        var n = RhythmicOptions(); n.bpm = 100
        let far = try crossfadeOf(P.planTransition(input(out: o, inc: n)))
        XCTAssertEqual(far.djReason, .tempo(outBpm: 128, inBpm: 100))

        let old = PlanTrack(durationSec: 240, analysis: Self.v1(Self.rhythmic()))
        let oldPlan = try crossfadeOf(P.planTransition(input { $0.current = old }))
        XCTAssertEqual(oldPlan.djReason, .analysis)
        XCTAssertEqual(oldPlan.trick, .cut(kind: .tapeStop, inAtSec: AutoMixTricks.tapeStopSec, beatSec: 0))
        // without a grid the stop ends at the effective end
        XCTAssertEqual(oldPlan.outStartSec, 238 - AutoMixTricks.tapeStopSec, accuracy: 0.5e-9)

        let bare = PlanTrack(durationSec: 240)
        var barePlan = try crossfadeOf(P.planTransition(input { $0.current = bare }))
        XCTAssertNil(barePlan.trick)
        XCTAssertEqual(barePlan.echo?.delaySec, AutoMixEcho.defaultDelaySec)
        barePlan.echo = nil
        var expected = try crossfadeOf(P.planTransition(input { $0.current = bare; $0.mode = .automix }))
        expected.djReason = .analysis
        XCTAssertEqual(barePlan, expected)
    }

    func testPlanTransitionFadingTailRiserOrDiveWithEchoBetweenFadeTrickMinAndMax() throws {
        for (d, kind) in [(241.0, FadeTrickKind.riser), (242.0, .dive)] {
            var o = RhythmicOptions(); o.soft = true; o.confidence = 0.45
            var n = RhythmicOptions(); n.soft = true
            let plan = try crossfadeOf(P.planTransition(
                input({ $0.current = PlanTrack(durationSec: d, analysis: Self.rhythmic(o)) }, inc: n)))
            XCTAssertEqual(plan.trick, .fade(kind: kind))
            XCTAssertNotNil(plan.echo)
            XCTAssertGreaterThanOrEqual(plan.durationSec, AutoMixTricks.fadeTrickMinSec)
            XCTAssertLessThanOrEqual(plan.durationSec, AutoMixTricks.fadeTrickMaxSec)
            XCTAssertEqual(plan.outStartSec + plan.durationSec, 238, accuracy: 0.5e-9)
        }
    }

    func testPlanTransitionSamePairAlwaysSameExitDifferentPairsDifferentExits() {
        var n = RhythmicOptions(); n.bpm = 90
        let kinds: [String] = [240.0, 241, 242, 243, 244].map { d in
            let plan = P.planTransition(input({ $0.current = PlanTrack(durationSec: d, analysis: Self.rhythmic()) }, inc: n))
            switch plan {
            case let .crossfade(p): return p.trick?.kind.rawValue ?? "nil"
            case .dj: return "dj"
            case .gapless: return "gapless"
            case .none: return "none"
            }
        }
        XCTAssertEqual(kinds, ["cut", "roll", "stutter", "loopBuild", "backspin"])
        XCTAssertEqual(P.planTransition(input(inc: n)), P.planTransition(input(inc: n)))
    }

    func testPlanTransitionAutoMixAndFadeNeverEchoDjInTempoAndGaplessNoEcho() throws {
        var o = RhythmicOptions(); o.confidence = 0.45
        let uncertain = input(out: o)
        for mode in [TransitionMode.automix, .fade] {
            var i = uncertain; i.mode = mode
            XCTAssertNil(try crossfadeOf(P.planTransition(i)).echo)
        }
        // dj and gapless plans have no echo field at all
        XCTAssertTrue(isDj(P.planTransition(input())))
        guard case .gapless = P.planTransition(input(albumTracks)) else { return XCTFail("gapless expected") }
    }

    func testWithEchoOutAddsTheEchoOnlyToACrossfade() throws {
        var o = RhythmicOptions(); o.confidence = 0.45
        let i = input(out: o)
        var am = i; am.mode = .automix
        let automix = P.planTransition(am)
        var expected = try crossfadeOf(automix)
        expected.echo = AutoMixEcho.echoOutFor(i.current.analysis)
        XCTAssertEqual(P.withEchoOut(automix, i.current), .crossfade(expected))
        XCTAssertEqual(P.withEchoOut(.none, i.current), TransitionPlan.none)
        let dj = P.planTransition(input())
        XCTAssertEqual(P.withEchoOut(dj, i.current), dj)
    }

    func testPlanTransitionRepeatOneNoneWithDj() {
        XCTAssertEqual(P.planTransition(input { $0.context = PlanContext(type: "playlist", shuffle: false, repeatMode: .one) }),
                       TransitionPlan.none)
        XCTAssertEqual(P.planTransition(input { $0.next = nil }), TransitionPlan.none)
    }
}
