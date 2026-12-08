import XCTest
@testable import NowfrogCore

// SF src/core/automix/djPlan.test.ts (41 cases): 31 here, the 10 of "planTransition con dj" in DjPlanTests+Plan.swift.
final class DjPlanTests: XCTestCase {
    typealias D = AutoMixDjPlan

    /// Length (s) of a bar (4 beats).
    static func bar(_ bpm: Double) -> Double { (4 * 60) / bpm }
    func bar(_ bpm: Double) -> Double { Self.bar(bpm) }

    struct RhythmicOptions {
        var bpm: Double?
        /// BPM of the intro grid, if different (default `bpm`).
        var introBpm: Double?
        var startSec: Double?
        var endSec: Double?
        /// Hard energies (clean strong end, strong start) or soft ones (fade, quiet start).
        var soft = false
        var confidence: Double?
        var introDownbeat: Double?
        var outroDownbeat: Double?
        var introPhrases: [Double]?
        var outroPhrases: [Double]?
        var peak: Double?
    }

    /// Phrase starts: downbeats every 8 bars from `from`, up to `to`.
    static func phrasesOf(_ from: Double, _ to: Double, _ bpm: Double) -> [Double] {
        var out: [Double] = []
        var t = from
        while t <= to { out.append(t); t += 8 * bar(bpm) }
        return out
    }

    /// v2 analysis with grids at `bpm` on the intro and the outro and phrases every 8 bars.
    static func rhythmic(_ o: RhythmicOptions = RhythmicOptions()) -> TrackAnalysis {
        let bpm = o.bpm ?? 128
        let introBpm = o.introBpm ?? bpm
        let startSec = o.startSec ?? 0.2
        let endSec = o.endSec ?? 238
        let confidence = o.confidence ?? 0.95
        let introTo = min(endSec, startSec + 90)
        let outroFrom = max(startSec, endSec - 90)
        let intro = BeatGrid(bpm: introBpm, downbeatSec: o.introDownbeat ?? startSec + 0.2, confidence: confidence,
                             fromSec: startSec, toSec: introTo)
        let outro = BeatGrid(bpm: bpm, downbeatSec: o.outroDownbeat ?? outroFrom + 0.3, confidence: confidence,
                             fromSec: outroFrom, toSec: endSec)
        return TrackAnalysis(
            version: 2, loudnessLufs: -14, peak: o.peak ?? 0.5, startSec: startSec, endSec: endSec,
            introEnergy: o.soft ? 0.01 : 0.5, outroEnergy: o.soft ? 0.01 : 0.5, outroShape: o.soft ? .fade : .cut,
            rhythm: RhythmAnalysis(intro: intro, outro: outro,
                                   introPhrases: o.introPhrases ?? phrasesOf(intro.downbeatSec, introTo, introBpm),
                                   outroPhrases: o.outroPhrases ?? phrasesOf(outro.downbeatSec, endSec, bpm)))
    }

    /// The same analysis as a v1 read from the cache (no rhythm).
    static func v1(_ a: TrackAnalysis) -> TrackAnalysis {
        var b = a
        XCTAssertNotNil(b.rhythm)
        b.rhythm = nil
        b.version = 1
        return b
    }

    static let playlist = PlanContext(type: "playlist", shuffle: false, repeatMode: .off)
    static let album = PlanContext(type: "album", albumId: "A", shuffle: false, repeatMode: .off)
    static let gains = AutoMixPlanShared.Gains(outGain: 0.8, inGain: 1.2)

    /// Outgoing track: 240 s (effective end 238); incoming: 200 s (effective end 199).
    static func input(_ over: (inout PlanInput) -> Void = { _ in }, out: RhythmicOptions = RhythmicOptions(),
                      inc: RhythmicOptions = RhythmicOptions()) -> PlanInput {
        var incOptions = inc
        if incOptions.endSec == nil { incOptions.endSec = 199 }
        var i = PlanInput(mode: .dj, fadeSec: 6, current: PlanTrack(durationSec: 240, analysis: rhythmic(out)),
                          next: PlanTrack(durationSec: 200, analysis: rhythmic(incOptions)), context: playlist)
        over(&i)
        return i
    }

    func input(_ over: (inout PlanInput) -> Void = { _ in }, out: RhythmicOptions = RhythmicOptions(),
               inc: RhythmicOptions = RhythmicOptions()) -> PlanInput {
        Self.input(over, out: out, inc: inc)
    }

    func rhythmic(_ o: RhythmicOptions = RhythmicOptions()) -> TrackAnalysis { Self.rhythmic(o) }

    func dj(_ i: PlanInput, file: StaticString = #filePath, line: UInt = #line) throws -> DjTransitionPlan {
        try XCTUnwrap(D.planDjTransition(i, Self.gains), "expected a dj plan, got nil", file: file, line: line)
    }

    func barsOf(_ plan: DjTransitionPlan, _ outBpm: Double) -> Double { plan.durationSec / bar(outBpm) }

    private func opts(bpm: Double? = nil, introBpm: Double? = nil, startSec: Double? = nil, endSec: Double? = nil,
                      soft: Bool = false, confidence: Double? = nil, introDownbeat: Double? = nil,
                      outroDownbeat: Double? = nil, introPhrases: [Double]? = nil, outroPhrases: [Double]? = nil,
                      peak: Double? = nil) -> RhythmicOptions {
        RhythmicOptions(bpm: bpm, introBpm: introBpm, startSec: startSec, endSec: endSec, soft: soft, confidence: confidence,
                        introDownbeat: introDownbeat, outroDownbeat: outroDownbeat, introPhrases: introPhrases,
                        outroPhrases: outroPhrases, peak: peak)
    }

    // costanti
    func testPlanValues() {
        XCTAssertEqual(D.djMaxRateDelta, 0.08)
        XCTAssertEqual(D.djBars, [4, 8, 16, 32])
        XCTAssertEqual(D.djMinSec, 12)
        XCTAssertEqual(D.djMaxSec, 45)
        XCTAssertEqual(D.djReturnBars, 8)
        XCTAssertEqual(D.djMaxRateSlope, 0.005)
        XCTAssertEqual(D.djMinTailSec, 20)
        XCTAssertEqual(D.djMaxStretchSec, 60)
        XCTAssertEqual(D.rateSnapDriftSec, 0.005)
    }

    // tempoMatch
    func testSameTempoRangeRatioOne() {
        let m = D.tempoMatch(128, 125)
        XCTAssertEqual(m?.beatRatio, 1)
        XCTAssertEqual(m!.rate, 1.024, accuracy: 0.5e-10)
        XCTAssertNil(D.tempoMatch(120, 100))
    }

    func testRatioTwoToOne() {
        XCTAssertEqual(D.tempoMatch(140, 70)?.rate, 1)
        XCTAssertEqual(D.tempoMatch(140, 70)?.beatRatio, 2)
        XCTAssertEqual(D.tempoMatch(70, 140)?.rate, 1)
        XCTAssertEqual(D.tempoMatch(70, 140)?.beatRatio, 0.5)
        let m = D.tempoMatch(140, 72)
        XCTAssertEqual(m?.beatRatio, 2)
        XCTAssertEqual(m!.rate, 0.97222, accuracy: 0.5e-5)
    }

    func testEightPercentLimitIncludedInvalidValuesNil() {
        XCTAssertEqual(D.tempoMatch(128 * 1.08, 128)!.rate, 1.08, accuracy: 0.5e-10)
        XCTAssertEqual(D.tempoMatch(128 * 0.92, 128)!.rate, 0.92, accuracy: 0.5e-10)
        XCTAssertEqual(D.tempoMatch(128 * 1.07, 128)!.rate, 1.07, accuracy: 0.5e-10)
        XCTAssertNil(D.tempoMatch(128 * 1.081, 128))
        XCTAssertNil(D.tempoMatch(128 * 0.919, 128))
        XCTAssertNil(D.tempoMatch(0, 128))
        XCTAssertNil(D.tempoMatch(128, .nan))
        XCTAssertNil(D.tempoMatch(.infinity, 128))
    }

    // planDjTransition: quando si ricade su AutoMix (null)
    func testUnsureGridNil() {
        XCTAssertNil(D.planDjTransition(input(out: opts(confidence: 0.45)), Self.gains))
        XCTAssertNil(D.planDjTransition(input(inc: opts(confidence: 0.45)), Self.gains))
        XCTAssertNotNil(D.planDjTransition(input(), Self.gains))
    }

    func testMissingGridNil() {
        var noOutro = input()
        noOutro.current.analysis?.rhythm?.outro = nil
        XCTAssertNil(D.planDjTransition(noOutro, Self.gains))
        var noIntro = input()
        noIntro.next?.analysis?.rhythm?.intro = nil
        XCTAssertNil(D.planDjTransition(noIntro, Self.gains))
    }

    func testV1AnalysisWithoutRhythmNil() {
        XCTAssertNil(D.planDjTransition(input { $0.current = PlanTrack(durationSec: 240, analysis: Self.v1(Self.rhythmic())) }, Self.gains))
        let inV1 = Self.v1(rhythmic(opts(endSec: 199)))
        XCTAssertNil(D.planDjTransition(input { $0.next = PlanTrack(durationSec: 200, analysis: inV1) }, Self.gains))
        XCTAssertNil(D.planDjTransition(input { $0.current = PlanTrack(durationSec: 240) }, Self.gains))
        XCTAssertNil(D.planDjTransition(input { $0.next = nil }, Self.gains))
    }

    func testIncompatibleBpmNil() {
        XCTAssertNil(D.planDjTransition(input(out: opts(bpm: 128), inc: opts(bpm: 100)), Self.gains))
        XCTAssertNil(D.planDjTransition(input(out: opts(bpm: 128), inc: opts(bpm: 128 * 0.92)), Self.gains))
    }

    func testLengthUnderDjMinSecNil() {
        let short = { PlanTrack(durationSec: 40, analysis: Self.rhythmic(RhythmicOptions(endSec: 39))) }
        XCTAssertNil(D.planDjTransition(input { $0.current = short(); $0.next = short() }, Self.gains))
    }

    // planDjTransition: punti del passaggio
    func testExitOnAPhraseStartTheLastWithEndWithinEndSec() throws {
        let i = input()
        let phrases = i.current.analysis?.rhythm?.outroPhrases ?? []
        let plan = try dj(i)
        XCTAssertEqual(plan.durationSec, 15, accuracy: 0.5e-9)
        XCTAssertEqual(phrases.last!, 223.3, accuracy: 0.5e-9)
        XCTAssertTrue(phrases.contains(plan.outStartSec))
        XCTAssertEqual(plan.outStartSec, 208.3, accuracy: 0.5e-9)
        XCTAssertLessThanOrEqual(plan.outStartSec + plan.durationSec, 238)
    }

    func testNotBeforeSecPhraseNotBeforePastTheLastUsefulPhraseNil() throws {
        let phrases = input().current.analysis?.rhythm?.outroPhrases ?? []
        let p208 = phrases[4]
        XCTAssertEqual(p208, 208.3, accuracy: 0.5e-9)
        XCTAssertEqual(try dj(input { $0.notBeforeSec = 200 }).outStartSec, p208)
        XCTAssertEqual(try dj(input { $0.notBeforeSec = p208 }).outStartSec, p208)
        XCTAssertNil(D.planDjTransition(input { $0.notBeforeSec = 215 }, Self.gains))
        XCTAssertNil(D.planDjTransition(input { $0.notBeforeSec = 230 }, Self.gains))
    }

    func testExitNotBeforeTheStartOfTheOutroRegion() throws {
        XCTAssertNil(D.planDjTransition(input(out: opts(outroPhrases: [100, 115, 130, 145])), Self.gains))
        XCTAssertEqual(try dj(input(out: opts(outroPhrases: [130, 145, 160]))).outStartSec, 160)
    }

    func testEntryOnADownbeatFirstPhraseAtOrAfterStartElseTheGrid() throws {
        XCTAssertEqual(try dj(input()).inOffsetSec, 0.4, accuracy: 0.5e-9)
        XCTAssertEqual(try dj(input(inc: opts(startSec: 2, introPhrases: [1, 16, 31]))).inOffsetSec, 16)
        let noPhrases = try dj(input(inc: opts(startSec: 3, introDownbeat: 0.4, introPhrases: [])))
        XCTAssertEqual(noPhrases.inOffsetSec, 0.4 + 2 * bar(128), accuracy: 0.5e-9)
        XCTAssertEqual(try dj(input(inc: opts(startSec: 4.15, introDownbeat: 0.4, introPhrases: []))).inOffsetSec, 4.15,
                       accuracy: 0.5e-9)
    }

    // planDjTransition: durata in battute
    func testHard128BpmEightBarsSoftSixteen() throws {
        let hard = try dj(input())
        XCTAssertEqual(barsOf(hard, 128), 8, accuracy: 0.5e-9)
        XCTAssertEqual(hard.bars, 8)
        XCTAssertEqual(hard.durationSec, 15, accuracy: 0.5e-9)
        let soft = try dj(input(out: opts(soft: true), inc: opts(soft: true)))
        XCTAssertEqual(soft.bars, 16)
        XCTAssertEqual(soft.durationSec, 30, accuracy: 0.5e-9)
    }

    func testSoft174BpmThirtyTwoBars() throws {
        let plan = try dj(input(out: opts(bpm: 174, soft: true), inc: opts(bpm: 174, soft: true)))
        XCTAssertEqual(plan.bars, 32)
        XCTAssertEqual(plan.durationSec, 32 * bar(174), accuracy: 0.5e-9)
        XCTAssertLessThanOrEqual(plan.durationSec, D.djMaxSec)
    }

    func testNinetySecondTracksSoftEightBars() throws {
        let plan = try dj(input {
            $0.current = PlanTrack(durationSec: 90, analysis: Self.rhythmic(RhythmicOptions(endSec: 89, soft: true)))
            $0.next = PlanTrack(durationSec: 90, analysis: Self.rhythmic(RhythmicOptions(endSec: 89, soft: true)))
        })
        XCTAssertEqual(plan.bars, 8)
        XCTAssertEqual(plan.durationSec, 15, accuracy: 0.5e-9)
    }

    func testOnATieFewerBarsWin() throws {
        let bpm = 240 / 4.75
        var i = input(out: opts(bpm: bpm), inc: opts(bpm: bpm))
        i.next?.analysis?.introEnergy = 0.01
        XCTAssertEqual(try dj(i).bars, 4)
        i.current.analysis?.outroShape = .fade
        XCTAssertEqual(try dj(i).bars, 8)
    }

    // planDjTransition: velocita'
    func testRatioTwoToOneOutgoingBarsSpeedOne() throws {
        let plan = try dj(input(out: opts(bpm: 140), inc: opts(bpm: 70)))
        XCTAssertEqual(plan.beatRatio, 2)
        XCTAssertEqual(plan.rate, 1)
        XCTAssertEqual(plan.returnSec, 0)
        XCTAssertEqual(plan.durationSec, Double(plan.bars) * bar(140), accuracy: 0.5e-9)
        let slow = try dj(input(out: opts(bpm: 70), inc: opts(bpm: 140)))
        XCTAssertEqual(slow.beatRatio, 0.5)
        let near = try dj(input(out: opts(bpm: 140), inc: opts(bpm: 72)))
        XCTAssertEqual(near.beatRatio, 2)
        XCTAssertEqual(near.rate, 140.0 / 144, accuracy: 0.5e-9)
    }

    func testAlignmentRateTimesRatioTimesInBpmEqualsOutBpmAndDownbeatsCoincide() throws {
        let cases: [(outBpm: Double, inBpm: Double, ratio: Double)] = [(128 * 1.03, 128, 1), (140, 72, 2), (70, 144, 0.5)]
        for c in cases {
            let plan = try dj(input(out: opts(bpm: c.outBpm), inc: opts(bpm: c.inBpm)))
            XCTAssertEqual(plan.beatRatio, c.ratio)
            XCTAssertEqual(plan.rate * plan.beatRatio * c.inBpm, c.outBpm, accuracy: 0.5e-9)
            let outBar = bar(c.outBpm)
            let inBarClock = bar(c.inBpm) / plan.rate
            XCTAssertEqual(inBarClock, plan.beatRatio * outBar, accuracy: 0.5e-9)
            let step = max(1, plan.beatRatio)
            var checked = 0
            var k = 0.0
            while k * outBar <= plan.durationSec + 1e-9 {
                let j = k / plan.beatRatio
                XCTAssertEqual(j, j.rounded())
                XCTAssertEqual(j * inBarClock, k * outBar, accuracy: 0.5e-9)
                checked += 1
                k += step
            }
            XCTAssertGreaterThan(checked, 1)
        }
    }

    func testReturnRate106At128BpmFifteenSeconds() throws {
        let plan = try dj(input(out: opts(bpm: 128 * 1.06), inc: opts(bpm: 128)))
        XCTAssertEqual(plan.rate, 1.06, accuracy: 0.5e-9)
        XCTAssertEqual(plan.returnSec, 15, accuracy: 0.5e-9)
    }

    func testReturnLimitedBySlopeRate106At180BpmTwelveSeconds() throws {
        let plan = try dj(input(out: opts(bpm: 180 * 1.06), inc: opts(bpm: 180)))
        XCTAssertLessThan(Double(D.djReturnBars) * bar(180), 12)
        XCTAssertEqual(plan.returnSec, 12, accuracy: 0.5e-9)
    }

    func testAtTheLimitRate108At180BpmSixteenSecondsWithinMaxStretch() throws {
        let plan = try dj(input(out: opts(bpm: 180 * 1.08), inc: opts(bpm: 180)))
        XCTAssertEqual(plan.rate, 1.08, accuracy: 0.5e-9)
        XCTAssertEqual(plan.returnSec, 16, accuracy: 0.5e-9)
        XCTAssertLessThanOrEqual(plan.durationSec + plan.returnSec, D.djMaxStretchSec)
    }

    func testRate10001SnapsToOneRate1001Stays() throws {
        let snapped = try dj(input(out: opts(bpm: 128 * 1.0001), inc: opts(bpm: 128)))
        XCTAssertEqual(snapped.durationSec, 15, accuracy: 0.5e-2)
        XCTAssertEqual(snapped.rate, 1)
        XCTAssertEqual(snapped.returnSec, 0)
        let kept = try dj(input(out: opts(bpm: 128 * 1.001), inc: opts(bpm: 128)))
        XCTAssertEqual(kept.rate, 1.001, accuracy: 0.5e-9)
        XCTAssertEqual(kept.returnSec, 15, accuracy: 0.5e-9)
    }

    func testLengthPlusReturnBeyondMaxStretchFewerBars() throws {
        let plan = try dj(input(out: opts(bpm: 62 * 1.06, soft: true), inc: opts(bpm: 62, soft: true)))
        XCTAssertEqual(plan.bars, 4)
        XCTAssertLessThanOrEqual(plan.durationSec + plan.returnSec, D.djMaxStretchSec)
        XCTAssertEqual(try dj(input(out: opts(bpm: 62, soft: true), inc: opts(bpm: 62, soft: true))).bars, 8)
    }

    // planDjTransition: coda del brano che entra
    func testIncomingTrackTooShortNil() {
        let short = { (introPhrases: [Double]) in
            Self.input { $0.next = PlanTrack(durationSec: 60, analysis: Self.rhythmic(RhythmicOptions(endSec: 59, introPhrases: introPhrases))) }
        }
        XCTAssertNil(D.planDjTransition(short([30.4]), Self.gains))
        XCTAssertNotNil(D.planDjTransition(short([4.15]), Self.gains))
    }

    func testShortTailFewerBarsIfEnough() throws {
        XCTAssertEqual(try dj(input(out: opts(soft: true), inc: opts(soft: true))).bars, 16)
        let next = PlanTrack(durationSec: 100, analysis: rhythmic(opts(endSec: 99, soft: true, introPhrases: [55])))
        let tight = try dj(input({ $0.next = next }, out: opts(soft: true)))
        XCTAssertEqual(tight.bars, 8)
        XCTAssertLessThanOrEqual(D.djSettlePositionSec(tight), 99 - D.djMinTailSec)
    }

    func testTailMeasuredOnTheEffectiveEndOrTheBufferTheSmaller() {
        var next = PlanTrack(durationSec: 60, analysis: rhythmic(opts(endSec: 199, introPhrases: [30.4])))
        XCTAssertNil(D.planDjTransition(input { $0.next = next }, Self.gains))
        next.durationSec = 200
        XCTAssertNotNil(D.planDjTransition(input { $0.next = next }, Self.gains))
    }

    func testIncomingOverlapInsideTheIntroGrid() throws {
        let from = { (p: Double, soft: Bool) in
            Self.input(out: RhythmicOptions(soft: soft), inc: RhythmicOptions(soft: soft, introPhrases: [p]))
        }
        let introTo = from(0, false).next?.analysis?.rhythm?.intro?.toSec
        XCTAssertEqual(introTo!, 90.2, accuracy: 0.5e-9)
        XCTAssertNil(D.planDjTransition(from(80, false), Self.gains))
        XCTAssertEqual(try dj(from(75, false)).inOffsetSec, 75)
        let soft = try dj(from(70, true))
        XCTAssertEqual(soft.bars, 8)
        XCTAssertLessThanOrEqual(soft.inOffsetSec + soft.rate * soft.durationSec, introTo ?? 0)
    }

    func testDjSettlePositionSec() {
        XCTAssertEqual(D.djSettlePositionSec(inOffsetSec: 4, rate: 1.05, durationSec: 15, returnSec: 10), 30, accuracy: 0.5e-9)
        XCTAssertEqual(D.djSettlePositionSec(inOffsetSec: 4, rate: 1, durationSec: 15, returnSec: 0), 19)
    }

    // planDjTransition: bassi, guadagni e picchi
    func testBassSwapAtTheMiddleOnABarBoundaryOneBeatLong() throws {
        let plan = try dj(input())
        XCTAssertEqual(plan.bars, 8)
        XCTAssertEqual(plan.bassSwapAtSec, 4 * bar(128), accuracy: 0.5e-9)
        XCTAssertEqual(plan.bassSwapSec, 60.0 / 128, accuracy: 0.5e-9)
    }

    func testGainsPassedPeaksOfTheAnalysisBeforeTheGain() throws {
        let plan = try dj(input(out: opts(peak: 0.9), inc: opts(peak: 0.4)))
        XCTAssertEqual(plan.outGain, Self.gains.outGain)
        XCTAssertEqual(plan.inGain, Self.gains.inGain)
        XCTAssertEqual(plan.outPeak, 0.9)
        XCTAssertEqual(plan.inPeak, 0.4)
    }
}
