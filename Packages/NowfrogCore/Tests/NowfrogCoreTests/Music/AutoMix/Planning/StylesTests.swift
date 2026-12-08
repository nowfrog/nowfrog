import XCTest
@testable import NowfrogCore

// SF src/core/automix/styles.test.ts (21 cases).
final class StylesTests: XCTestCase {
    typealias ST = AutoMixStyles
    typealias MP = AutoMixMixPoints
    typealias O = TestAnalyses.Options

    func smart(_ o: O = O()) -> TrackAnalysis {
        let a = TestAnalyses.smartAnalysis(o)
        precondition(hasStructure(a), "fixture without structure")
        return a
    }

    private let song = MixPointsTests.song
    /// Silence at the end of the buffer, past the effective end (s).
    private let bufferTailSec = 2.5
    private let gains = AutoMixPlanShared.Gains(outGain: 0.9, inGain: 1.1)
    private let allStyles: [MixStyleId] = [.beatmatch, .beatmatchShort, .riser, .dive, .echo, .crossfade, .cut, .roll,
                                           .stutter, .loopBuild, .brake, .tapeStop, .backspin]
    private let cutStyles: [CutTrickKind] = [.cut, .roll, .stutter, .loopBuild, .brake, .tapeStop, .backspin]

    private func ctxOf(_ out: TrackAnalysis, _ inc: TrackAnalysis) -> ST.StyleContext {
        ST.StyleContext(out: out, inc: inc, outLenSec: out.endSec + bufferTailSec, inLenSec: inc.endSec + bufferTailSec,
                        gains: gains)
    }

    /// First exit on a phrase or section (not 'end').
    private func firstExit(_ ctx: ST.StyleContext) throws -> MP.ExitPoint {
        try XCTUnwrap(MP.exitPoints(ctx.out, ctx.outLenSec, 0).first { $0.kind != .end }, "fixture without exits")
    }

    private func entries(_ ctx: ST.StyleContext) -> [MP.EntryPoint] { MP.entryPoints(ctx.inc, ctx.inLenSec, false) }
    private func endEffOf(_ ctx: ST.StyleContext) -> Double { min(ctx.out.endSec, ctx.outLenSec) }

    private func crossfadeOf(_ plan: ST.StylePlan?, _ what: String = "crossfade expected") throws -> CrossfadePlan {
        guard case let .crossfade(p)? = plan else { XCTFail(what); throw CancellationError() }
        return p
    }

    private func requireDj(_ plan: ST.StylePlan?) throws -> DjTransitionPlan {
        guard case let .dj(p)? = plan else { XCTFail("dj plan expected"); throw CancellationError() }
        return p
    }

    // STYLE_SPECS
    func testAllStylesRequirementsConsistentWithTheTricks() {
        XCTAssertEqual(ST.allStyles.map(\.rawValue).sorted(), allStyles.map(\.rawValue).sorted())
        for style in allStyles {
            let spec = ST.spec(style)
            XCTAssertGreaterThan(spec.base, 0)
            XCTAssertLessThanOrEqual(spec.base, 1)
            let timed = style == .beatmatch || style == .beatmatchShort
            XCTAssertEqual(spec.needsTempo, timed)
            XCTAssertEqual(spec.needsInBeat, timed)
        }
        for kind in cutStyles {
            XCTAssertEqual(ST.spec(MixStyleId(rawValue: kind.rawValue)!).needsOutBeat,
                           AutoMixTricks.needsBeat.contains(DjTrickKind(rawValue: kind.rawValue)!))
        }
        XCTAssertTrue(ST.spec(.beatmatch).long)
        XCTAssertFalse(ST.spec(.crossfade).long)
        XCTAssertEqual(ST.beatmatchBars, [16, 32])
        XCTAssertEqual(ST.shortBars, [4, 8])
        XCTAssertEqual(ST.shortMixMinSec, 6)
    }

    // djPlanAt
    private var base: AutoMixDjPlan.DjPlanAtInput {
        AutoMixDjPlan.DjPlanAtInput(outStartSec: 100, bars: 16, outBpm: 128, inBpm: 128, inOffsetSec: 0, outEndSec: 200,
                                    inEndSec: 200, gains: gains, outPeak: 0.5, inPeak: 0.6)
    }

    func testPlanAtGivenPoints() throws {
        let plan = try XCTUnwrap(AutoMixDjPlan.djPlanAt(base))
        XCTAssertEqual(plan.outStartSec, 100)
        XCTAssertEqual(plan.inOffsetSec, 0)
        XCTAssertEqual(plan.bars, 16)
        XCTAssertEqual(plan.rate, 1)
        XCTAssertEqual(plan.returnSec, 0)
        XCTAssertEqual(plan.durationSec, 30, accuracy: 0.5e-9)
        XCTAssertEqual(plan.outGain, 0.9)
        XCTAssertEqual(plan.inGain, 1.1)
        XCTAssertEqual(plan.outPeak, 0.5)
        XCTAssertEqual(plan.inPeak, 0.6)
    }

    func testNilPastTheEndWithoutTailFarBpmOrNegativeEntry() {
        var b = base; b.outEndSec = 129
        XCTAssertNil(AutoMixDjPlan.djPlanAt(b))
        b = base; b.inEndSec = 49
        XCTAssertNil(AutoMixDjPlan.djPlanAt(b))
        b = base; b.inBpm = 100
        XCTAssertNil(AutoMixDjPlan.djPlanAt(b))
        b = base; b.inOffsetSec = -1
        XCTAssertNil(AutoMixDjPlan.djPlanAt(b))
    }

    // buildStylePlan: beatmatch
    func testBeatmatchBetweenTwo128Bpm() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit = try firstExit(ctx)
        let entry = entries(ctx)[0]
        let plan = try requireDj(ST.buildStylePlan(.beatmatch, exit, entry, ctx))
        XCTAssertEqual(plan.outStartSec, exit.sec)
        XCTAssertEqual(plan.inOffsetSec, entry.sec)
        XCTAssertTrue(ST.beatmatchBars.contains(plan.bars))
        XCTAssertEqual(plan.rate, 1)
        XCTAssertGreaterThanOrEqual(plan.durationSec, AutoMixDjPlan.djMinSec)
        XCTAssertLessThanOrEqual(plan.durationSec, AutoMixDjPlan.djMaxSec)
        XCTAssertLessThanOrEqual(plan.outStartSec + plan.durationSec, endEffOf(ctx))
        XCTAssertEqual(plan.outGain, gains.outGain)
        XCTAssertEqual(plan.inGain, gains.inGain)
    }

    func testBeatmatchFrom128On124BpmRateAbout128Over124() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 124, sections: song)))
        let plan = try requireDj(ST.buildStylePlan(.beatmatch, try firstExit(ctx), entries(ctx)[0], ctx))
        XCTAssertEqual(plan.rate, 128.0 / 124, accuracy: 0.5e-6)
        XCTAssertEqual(plan.beatRatio, 1)
        XCTAssertGreaterThan(plan.returnSec, 0)
    }

    func testBeatmatchShortFourOrEightBarsTheLongestThatFits() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let plan = try requireDj(ST.buildStylePlan(.beatmatchShort, try firstExit(ctx), entries(ctx)[0], ctx))
        XCTAssertEqual(plan.bars, 8)
        XCTAssertGreaterThanOrEqual(plan.durationSec, ST.shortMixMinSec)
    }

    func testBeatmatchWithEntryAtTheChorus() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let chorus = try XCTUnwrap(entries(ctx).first { $0.kind == .section && $0.section.label == .chorus })
        let plan = try requireDj(ST.buildStylePlan(.beatmatch, try firstExit(ctx), chorus, ctx))
        let s = ctx.inc.structure!
        let chorusStart = s.sections.first { $0.label == .chorus }?.startBar ?? -1
        XCTAssertEqual(plan.inOffsetSec, s.bars[chorusStart])
        let inEnd = min(ctx.inc.endSec, ctx.inLenSec)
        XCTAssertLessThanOrEqual(AutoMixDjPlan.djSettlePositionSec(plan), inEnd - AutoMixDjPlan.djMinTailSec)
    }

    func testBeatmatchUnsureBarsInTheOverlapNil() throws {
        var inc = smart(O(bpm: 128, sections: song))
        inc.structure!.barConfidence[5] = 0.3
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), inc)
        let exit = try firstExit(ctx)
        let entry = entries(ctx)[0]
        XCTAssertNil(ST.buildStylePlan(.beatmatch, exit, entry, ctx))
        let short = ST.buildStylePlan(.beatmatchShort, exit, entry, ctx)
        if case let .dj(p)? = short { XCTAssertEqual(p.bars, 4) } else { XCTFail("short dj plan expected") }

        var ctx2 = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit2 = try firstExit(ctx2)
        ctx2.out.structure!.barConfidence[(exit2.bar ?? 0) + 2] = 0.3
        XCTAssertNil(ST.buildStylePlan(.beatmatch, exit2, entries(ctx2)[0], ctx2))
        XCTAssertNil(ST.buildStylePlan(.beatmatchShort, exit2, entries(ctx2)[0], ctx2))
    }

    func testBeatmatchFarBpmNil() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 100, sections: song)))
        XCTAssertNil(ST.buildStylePlan(.beatmatch, try firstExit(ctx), entries(ctx)[0], ctx))
        XCTAssertNil(ST.buildStylePlan(.beatmatchShort, try firstExit(ctx), entries(ctx)[0], ctx))
    }

    func testBeatmatchEndExitNil() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song, outroShape: .fade)), smart(O(bpm: 128, sections: song)))
        let end = try XCTUnwrap(MP.exitPoints(ctx.out, ctx.outLenSec, 0).first { $0.kind == .end })
        XCTAssertNil(ST.buildStylePlan(.beatmatch, end, entries(ctx)[0], ctx))
        XCTAssertNil(ST.buildStylePlan(.beatmatchShort, end, entries(ctx)[0], ctx))
    }

    func testBeatmatchOffGridEntryNil() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(sections: song, noGrid: true)))
        XCTAssertNil(ST.buildStylePlan(.beatmatch, try firstExit(ctx), entries(ctx)[0], ctx))
    }

    // buildStylePlan: trucchi a taglio
    func testCutAtAPhraseExitTheAttackFallsOnTheExitPoint() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit = try firstExit(ctx)
        let entry = try XCTUnwrap(entries(ctx).first { $0.kind != .start })
        let plan = try crossfadeOf(ST.buildStylePlan(.cut, exit, entry, ctx), "cut expected")
        guard case let .cut(kind, inAtSec, beatSec)? = plan.trick, kind == .cut else { return XCTFail("cut expected") }
        XCTAssertEqual(plan.outStartSec + inAtSec, exit.sec, accuracy: 0.5e-9)
        XCTAssertEqual(plan.inOffsetSec, entry.sec - inAtSec, accuracy: 0.5e-9)
        XCTAssertEqual(beatSec, 60.0 / 128, accuracy: 0.5e-9)
        XCTAssertTrue(AutoMixTricks.validTrick(plan.trick!, plan.durationSec, plan.outStartSec))
    }

    func testRollFromABarStartEntryMovedBackByTheAttack() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit = try firstExit(ctx)
        let entry = entries(ctx)[1]
        let plan = try crossfadeOf(ST.buildStylePlan(.roll, exit, entry, ctx), "roll expected")
        guard case .cut? = plan.trick else { return XCTFail("roll expected") }
        let bars = ctx.out.structure!.bars
        XCTAssertTrue(bars.contains { abs($0 - plan.outStartSec) < 1e-6 })
        XCTAssertGreaterThanOrEqual(plan.inOffsetSec, 0)
    }

    func testEntryBeforeTheAttackNil() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let start = entries(ctx)[0]
        XCTAssertEqual(start.sec, 0)
        XCTAssertNil(ST.buildStylePlan(.brake, try firstExit(ctx), start, ctx))
    }

    func testBackspinTooCloseToZeroNilTheBrakeFits() throws {
        let out = smart(O(bpm: 120, sections: song))
        let ctx = ctxOf(out, smart(O(bpm: 120, sections: song)))
        let s = out.structure!
        let early = MP.ExitPoint(sec: s.bars[1], kind: .phrase, bar: 1, confidence: s.barConfidence[1], energy: 0.2,
                                 vocal: 0.1, section: s.sections[0])
        let entry = entries(ctx)[1]
        XCTAssertNil(ST.buildStylePlan(.backspin, early, entry, ctx))
        XCTAssertNotNil(try crossfadeOf(ST.buildStylePlan(.brake, early, entry, ctx)))
        XCTAssertNotNil(try crossfadeOf(ST.buildStylePlan(.backspin, try firstExit(ctx), entry, ctx)))
    }

    func testInTempoTricksWithoutOutroGridNilBrakeYes() {
        let ctx = ctxOf(smart(O(sections: song, noGrid: true)), smart(O(bpm: 128, sections: song)))
        let exits = MP.exitPoints(ctx.out, ctx.outLenSec, 0)
        let entry = entries(ctx)[1]
        for exit in exits {
            for kind in [MixStyleId.cut, .roll, .stutter, .loopBuild] {
                XCTAssertNil(ST.buildStylePlan(kind, exit, entry, ctx))
            }
        }
        XCTAssertTrue(exits.contains { ST.buildStylePlan(.brake, $0, entry, ctx) != nil })
    }

    func testEndExitTheTransitionEndsByTheEffectiveEnd() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song, outroShape: .fade)), smart(O(bpm: 128, sections: song)))
        let end = try XCTUnwrap(MP.exitPoints(ctx.out, ctx.outLenSec, 0).first { $0.kind == .end })
        let entry = entries(ctx)[1]
        for kind in cutStyles {
            let plan = try crossfadeOf(ST.buildStylePlan(MixStyleId(rawValue: kind.rawValue)!, end, entry, ctx),
                                       "\(kind): crossfade expected")
            XCTAssertLessThanOrEqual(plan.outStartSec + plan.durationSec, endEffOf(ctx) + 1e-9)
            XCTAssertEqual(plan.trick?.kind.rawValue, kind.rawValue)
        }
    }

    // buildStylePlan: crossfade, eco, riser e dive
    func testRiserBetweenFourAndEightSecondsWithEcho() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit = try firstExit(ctx)
        let plan = try crossfadeOf(ST.buildStylePlan(.riser, exit, entries(ctx)[0], ctx))
        XCTAssertGreaterThanOrEqual(plan.durationSec, AutoMixTricks.fadeTrickMinSec)
        XCTAssertLessThanOrEqual(plan.durationSec, AutoMixTricks.fadeTrickMaxSec)
        XCTAssertNotNil(plan.echo)
        XCTAssertEqual(plan.trick?.kind, .riser)
        XCTAssertEqual(plan.outStartSec, exit.sec)
    }

    func testEchoAndCrossfadeFromTheExitPointCrossfadeWithoutEchoOrTrick() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song)), smart(O(bpm: 128, sections: song)))
        let exit = try firstExit(ctx)
        let entry = entries(ctx)[2]
        let echo = try crossfadeOf(ST.buildStylePlan(.echo, exit, entry, ctx))
        let plain = try crossfadeOf(ST.buildStylePlan(.crossfade, exit, entry, ctx))
        XCTAssertNotNil(echo.echo)
        XCTAssertNil(echo.trick)
        XCTAssertNil(plain.echo)
        XCTAssertNil(plain.trick)
        for p in [echo, plain] {
            XCTAssertEqual(p.outStartSec, exit.sec)
            XCTAssertEqual(p.inOffsetSec, entry.sec)
        }
    }

    func testEndExitCrossfadesEndAtTheEffectiveEnd() throws {
        let ctx = ctxOf(smart(O(bpm: 128, sections: song, outroShape: .fade)), smart(O(bpm: 128, sections: song)))
        let end = try XCTUnwrap(MP.exitPoints(ctx.out, ctx.outLenSec, 0).first { $0.kind == .end })
        for style in [MixStyleId.riser, .dive, .echo, .crossfade] {
            let plan = try crossfadeOf(ST.buildStylePlan(style, end, entries(ctx)[0], ctx), "\(style): crossfade expected")
            XCTAssertEqual(plan.outStartSec + plan.durationSec, endEffOf(ctx), accuracy: 0.5e-9)
        }
    }

    // buildStylePlan: limiti del motore
    func testEveryNonNilPlanPassesNormalizeTransitionOrNormalizeDj() {
        let fixtures: [O] = [
            O(bpm: 128, sections: song),
            O(bpm: 124, startSec: 0.4, sections: song, outroShape: .fade),
            O(bpm: 120),
            O(bpm: 64, sections: song),
            O(bpm: 128, endSec: 60),
            O(sections: song, noGrid: true),
            O(bpm: 126, confidence: 0.55, sections: song),
        ]
        let songs = fixtures.map { smart($0) }
        var built: [MixStyleId: Int] = [:]
        for out in songs {
            for inc in songs {
                let ctx = ctxOf(out, inc)
                let endEff = endEffOf(ctx)
                let limit = AutoMixPlanShared.maxDurationFraction * min(ctx.outLenSec, ctx.inLenSec)
                let ins = MP.entryPoints(inc, ctx.inLenSec, false) + MP.entryPoints(inc, ctx.inLenSec, true)
                for exit in MP.exitPoints(out, ctx.outLenSec, 0) {
                    for entry in ins {
                        for style in allStyles {
                            guard let plan = ST.buildStylePlan(style, exit, entry, ctx) else { continue }
                            built[style, default: 0] += 1
                            let w = "\(style) \(exit.kind)@\(exit.sec) -> \(entry.kind)@\(entry.sec)"
                            XCTAssertGreaterThanOrEqual(plan.outStartSec, 0, w)
                            XCTAssertLessThanOrEqual(plan.outStartSec + plan.durationSec, endEff + 1e-9, w)
                            XCTAssertLessThanOrEqual(plan.durationSec, limit + 1e-9, w)
                            switch plan {
                            case let .dj(p):
                                XCTAssertNotNil(AutoMixDjSchedule.normalizeDj(p, 0, ctx.outLenSec, ctx.inLenSec), w)
                            case let .crossfade(p):
                                guard let span = AutoMixSchedule.normalizeTransition(.crossfade(p), 0, ctx.outLenSec, ctx.inLenSec)
                                else { XCTFail("\(w): refused by normalizeTransition"); continue }
                                XCTAssertEqual(span.outStartSec, p.outStartSec, w)
                                XCTAssertEqual(span.durationSec, p.durationSec, accuracy: 0.5e-9, w)
                                XCTAssertEqual(span.inOffsetSec, p.inOffsetSec, w)
                                if let trick = p.trick { XCTAssertEqual(span.trick, trick, w) }
                                if let echo = p.echo { XCTAssertEqual(span.echo, echo, w) }
                            }
                        }
                    }
                }
            }
        }
        for style in allStyles { XCTAssertGreaterThan(built[style] ?? 0, 0, "\(style)") }
    }
}
