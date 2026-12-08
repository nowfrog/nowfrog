import XCTest
@testable import NowfrogCore

// SF src/core/automix/mixPlan.test.ts (26 cases).
final class MixPlanTests: XCTestCase {
    typealias MX = AutoMixMixPlan
    typealias MP = AutoMixMixPoints
    typealias ST = AutoMixStyles
    typealias O = TestAnalyses.Options
    typealias Sec = TestAnalyses.SectionSpec

    /// Silence at the end of the buffer, past the effective end (s).
    private let bufferTailSec = 2.5
    private let gains = AutoMixPlanShared.Gains(outGain: 1, inGain: 1)
    private let seeds: [UInt32] = Array(0..<20)
    private let playlist = PlanContext(type: "playlist", shuffle: false, repeatMode: .off)

    /// Intro of 16 bars, verse of 32, chorus at bar 48 and other sections: 112 bars.
    private let song = MixPointsTests.song
    /// The same sections without vocals.
    private var instrumental: [Sec] { song.map { var s = $0; s.vocal = 0; return s } }

    private let cutBeatStyles: [MixStyleId] = [.cut, .roll, .stutter, .loopBuild]

    private func smart(_ o: O) -> TrackAnalysis {
        let a = TestAnalyses.smartAnalysis(o)
        precondition(hasStructure(a), "fixture without structure")
        return a
    }

    private func inputOf(_ out: O, _ inc: O, _ over: (inout PlanInput) -> Void = { _ in }) -> PlanInput {
        let a = smart(out)
        let b = smart(inc)
        var i = PlanInput(mode: .dj, fadeSec: 6, current: PlanTrack(durationSec: a.endSec + bufferTailSec, analysis: a),
                          next: PlanTrack(durationSec: b.endSec + bufferTailSec, analysis: b), context: playlist)
        over(&i)
        return i
    }

    private func ctxOf(_ input: PlanInput) -> ST.StyleContext {
        ST.StyleContext(out: input.current.analysis!, inc: input.next!.analysis!, outLenSec: input.current.durationSec,
                        inLenSec: input.next!.durationSec, gains: gains)
    }

    private func listOf(_ input: PlanInput, _ memory: MixMemory = .empty) -> [MX.Candidate] {
        MX.candidates(ctxOf(input), input.notBeforeSec ?? 0, input.nextFromUpNext, memory)
    }

    private func with(_ input: PlanInput, _ over: (inout PlanInput) -> Void) -> PlanInput {
        var i = input
        over(&i)
        return i
    }

    private func smartPlan(_ input: PlanInput, _ level: MixLevel, file: StaticString = #filePath, line: UInt = #line) throws
        -> TransitionPlan {
        try XCTUnwrap(MX.planSmartTransition(input, level, gains), "v3 plan expected", file: file, line: line)
    }

    /// A mix (crossfade or dj) with its `mix`.
    private struct Mixed {
        var plan: TransitionPlan
        var mix: MixInfo
        var isDj: Bool { if case .dj = plan { true } else { false } }
        var outStartSec: Double { Self.outStart(plan) }
        var durationSec: Double {
            switch plan { case let .crossfade(p): p.durationSec; case let .dj(p): p.durationSec; default: 0 }
        }
        static func outStart(_ plan: TransitionPlan) -> Double {
            switch plan { case let .crossfade(p): p.outStartSec; case let .dj(p): p.outStartSec; default: .nan }
        }
    }

    private func mixed(_ plan: TransitionPlan, file: StaticString = #filePath, line: UInt = #line) throws -> Mixed {
        switch plan {
        case .crossfade, .dj: break
        default: XCTFail("expected a mix, got \(plan)", file: file, line: line); throw CancellationError()
        }
        let mix = try XCTUnwrap(plan.mix, "mix expected", file: file, line: line)
        return Mixed(plan: plan, mix: mix)
    }

    /// The plan without `mix`.
    private func withoutMix(_ plan: TransitionPlan) -> TransitionPlan {
        switch plan {
        case var .crossfade(p): p.mix = nil; return .crossfade(p)
        case var .dj(p): p.mix = nil; return .dj(p)
        default: return plan
        }
    }

    private func endEffOf(_ input: PlanInput) -> Double { min(input.current.analysis?.endSec ?? 0, input.current.durationSec) }

    /// Mean (sampled every 0.05 s) over the outgoing track of min(outgoing vocal, incoming vocal) in the overlap.
    private func vocalOverlap(_ plan: TransitionPlan, _ input: PlanInput) -> Double {
        let outStartSec: Double, durationSec: Double, inOffsetSec: Double, rate: Double
        switch plan {
        case let .crossfade(p):
            if case .cut? = p.trick { return 0 }
            (outStartSec, durationSec, inOffsetSec, rate) = (p.outStartSec, p.durationSec, p.inOffsetSec, 1)
        case let .dj(p): (outStartSec, durationSec, inOffsetSec, rate) = (p.outStartSec, p.durationSec, p.inOffsetSec, p.rate)
        default: return 0
        }
        let ctx = ctxOf(input)
        let os = ctx.out.structure!, ins = ctx.inc.structure!
        let step = 0.05
        var sum = 0.0
        var n = 0
        var t = outStartSec
        while t < outStartSec + durationSec {
            let ob = AutoMixStructure.barAt(os, t)
            let ib = AutoMixStructure.barAt(ins, inOffsetSec + rate * (t - outStartSec))
            let ov = ob < 0 ? 0 : os.barVocal[ob]
            let iv = ib < 0 ? 0 : ins.barVocal[ib]
            sum += min(ov, iv)
            n += 1
            t += step
        }
        return n > 0 ? sum / Double(n) : 0
    }

    // SCORE_WEIGHTS e soglie
    func testPlanValues() {
        XCTAssertEqual(MX.scoreWeights, MX.ScoreWeights(phrase: 3, energy: 2, tempo: 2, key: 2, vocal: 3, skip: 1.5,
                                                        confidence: 2, fit: 3))
        XCTAssertEqual(MX.safeMinScore, 0.6)
        XCTAssertEqual(MX.nearBestMargin, 0.05)
        XCTAssertEqual(MX.longOverlapSec, 8)
    }

    // candidates
    func testCandidatesSortedByDescendingScorePartsInZeroOneScoreFromTheFormula() {
        let list = listOf(inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song)))
        XCTAssertGreaterThan(list.count, 10)
        let w = MX.scoreWeights
        let sum = w.phrase + w.energy + w.tempo + w.key + w.vocal + w.skip + w.confidence + w.fit
        for (i, c) in list.enumerated() {
            if i > 0 { XCTAssertLessThanOrEqual(c.score, list[i - 1].score) }
            let p = c.parts
            for v in [p.phrase, p.energy, p.tempo, p.key, p.vocal, p.skip, p.confidence, p.fit] {
                XCTAssertGreaterThanOrEqual(v, 0)
                XCTAssertLessThanOrEqual(v, 1)
            }
            let weighted = w.phrase * p.phrase + w.energy * p.energy + w.tempo * p.tempo + w.key * p.key + w.vocal * p.vocal
                + w.skip * p.skip + w.confidence * p.confidence + w.fit * p.fit
            XCTAssertEqual(c.score, (p.base * weighted) / sum - p.variety, accuracy: 0.5e-9)
        }
        // the plain crossfade is always there
        XCTAssertTrue(list.contains { $0.style == .crossfade })
    }

    func testVarietyARecentStyleLosesPoints() throws {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song))
        let fresh = try XCTUnwrap(listOf(input).first { $0.style == .beatmatch })
        let used = try XCTUnwrap(listOf(input, MixMemory(count: 1, recent: [.beatmatch])).first { $0.style == .beatmatch })
        XCTAssertGreaterThan(used.parts.variety, 0)
        XCTAssertLessThan(used.score, fresh.score)
    }

    func testCutTricksThatWouldStartBeforeNotBeforeSecDropped() throws {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song))
        let ctx = ctxOf(input)
        let exit = try XCTUnwrap(MP.exitPoints(ctx.out, ctx.outLenSec, 0).first { $0.kind != .end })
        let entry = try XCTUnwrap(MP.entryPoints(ctx.inc, ctx.inLenSec, false).first { $0.kind != .start })
        let notBeforeSec = exit.sec - 0.1
        // without the filter the roll would start before notBeforeSec
        let roll = try XCTUnwrap(ST.buildStylePlan(.roll, exit, entry, ctx))
        XCTAssertLessThan(roll.outStartSec, notBeforeSec)
        let list = MX.candidates(ctx, notBeforeSec, false, .empty)
        for c in list { XCTAssertGreaterThanOrEqual(c.plan.outStartSec, notBeforeSec) }
        let atExit = list.filter { $0.exit.sec == exit.sec }
        XCTAssertTrue(atExit.contains { $0.style == .crossfade })
        XCTAssertFalse(atExit.contains { $0.style == .roll })
    }

    // planSmartTransition
    func testFullTwo128BpmSameKeyNoVocalsBeatmatchFromAPhrase() throws {
        let input = inputOf(O(bpm: 128, sections: instrumental), O(bpm: 128, sections: instrumental))
        let out = ctxOf(input).out.structure!
        for seed in seeds.prefix(10) {
            let plan = try mixed(smartPlan(with(input) { $0.seed = seed }, .full))
            XCTAssertTrue(plan.isDj)
            XCTAssertTrue([MixStyleId.beatmatch, .beatmatchShort].contains(plan.mix.style))
            XCTAssertGreaterThanOrEqual(plan.outStartSec, endEffOf(input) - MP.maxExitBeforeEndSec)
            let bar = out.bars.firstIndex { abs($0 - plan.outStartSec) < 1e-9 } ?? -1
            XCTAssertTrue(out.phrases.contains(bar))
        }
    }

    func testNoVocalsOverVocals() throws {
        // outgoing: vocals in the last 16 bars (sung outro); next: intro without vocals, vocals from the verse
        let outSections = Array(song.prefix(5)) + [Sec(bars: 16, label: .outro, energy: .low, vocal: 0.8)]
        let input = inputOf(O(bpm: 128, sections: outSections), O(bpm: 128, sections: song))
        for seed in seeds {
            let plan = try smartPlan(with(input) { $0.seed = seed }, .full)
            XCTAssertLessThanOrEqual(vocalOverlap(plan, input), 0.3)
        }
    }

    func testEntryAtTheChorus() throws {
        // next with a long low-energy intro and a high chorus
        let incSections = [
            Sec(bars: 32, label: .intro, energy: .low),
            Sec(bars: 16, label: .chorus, energy: .high),
            Sec(bars: 16, label: .verse, energy: .mid),
            Sec(bars: 16, label: .chorus, energy: .high),
            Sec(bars: 16, label: .outro, energy: .low),
        ]
        let outSections = Array(song.prefix(5)) + [Sec(bars: 16, label: .chorus, energy: .high)]
        let input = inputOf(O(bpm: 128, sections: outSections), O(bpm: 128, sections: incSections))
        let list = listOf(input)
        XCTAssertTrue(list.contains { $0.entry.kind == .section && $0.entry.section.label == .chorus })
        var chosen = 0
        for seed in seeds {
            let c = MX.chooseCandidate(list, .full, .empty, seed)
            let plan = try mixed(smartPlan(with(input) { $0.seed = seed }, .full))
            if let c, c.entry.kind == .section, c.entry.section.label == .chorus {
                chosen += 1
                XCTAssertEqual(plan.mix.reason, .entry(.chorus))
            }
        }
        XCTAssertGreaterThan(chosen, 0)
    }

    func testUpNextNeverPastTheEmptyIntro() throws {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, startSec: 1.5, sections: song)) { $0.nextFromUpNext = true }
        let startSec = input.next?.analysis?.startSec ?? 0
        for seed in seeds {
            for level in [MixLevel.safe, .full] {
                let plan = try mixed(smartPlan(with(input) { $0.seed = seed }, level))
                let inOffsetSec: Double = switch plan.plan {
                case let .crossfade(p): p.inOffsetSec
                case let .dj(p): p.inOffsetSec
                default: .nan
                }
                XCTAssertLessThanOrEqual(inOffsetSec, startSec + MP.upNextMaxIntroSkipSec)
            }
        }
    }

    func testKeyClashNoLongBeatmatch() throws {
        let input = inputOf(
            O(bpm: 128, sections: instrumental, key: KeyEstimate(tonic: 0, mode: .major, confidence: 0.8)),
            O(bpm: 128, sections: instrumental, key: KeyEstimate(tonic: 6, mode: .minor, confidence: 0.8)))
        for c in listOf(input) {
            if case let .dj(p) = c.plan { XCTAssertLessThanOrEqual(p.durationSec, MX.longOverlapSec) }
        }
        for seed in seeds {
            let plan = try mixed(smartPlan(with(input) { $0.seed = seed }, .full))
            if plan.isDj { XCTAssertLessThanOrEqual(plan.durationSec, MX.longOverlapSec) }
            XCTAssertNotEqual(plan.mix.reason, .keyMatch)
        }
    }

    func testSafeWithoutGridIsTodaysCrossfade() throws {
        let input = inputOf(O(sections: song, noGrid: true), O(sections: song, noGrid: true)) { $0.mode = .automix }
        let plan = try mixed(smartPlan(input, .safe))
        XCTAssertEqual(withoutMix(plan.plan), AutoMixPlan.planCleanCrossfade(input))
        XCTAssertEqual(plan.mix.style, .crossfade)
        XCTAssertEqual(plan.mix.reason, .beatUnsure)
        // and inside planTransition
        XCTAssertEqual(AutoMixPlan.planTransition(input), plan.plan)
    }

    func testFullWithoutGridNoInTempoStyle() throws {
        let cases = [
            inputOf(O(sections: song, noGrid: true), O(sections: song, noGrid: true)),
            inputOf(O(sections: song, noGrid: true), O(bpm: 128, sections: song)),
        ]
        for input in cases {
            for c in listOf(input) {
                if case .dj = c.plan { XCTFail("dj candidate") }
                XCTAssertFalse(cutBeatStyles.contains(c.style))
            }
            for seed in seeds.prefix(10) {
                let plan = try mixed(smartPlan(with(input) { $0.seed = seed }, .full))
                XCTAssertFalse(plan.isDj)
                XCTAssertFalse(cutBeatStyles.contains(plan.mix.style))
            }
        }
        // without a grid in the incoming track: no beat-matched mix
        let inNoGrid = inputOf(O(bpm: 128, sections: song), O(sections: song, noGrid: true))
        for c in listOf(inNoGrid) { if case .dj = c.plan { XCTFail("dj candidate") } }
    }

    func testSafeAboveThresholdSameCandidateAsFull() throws {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song))
        let memory = MixMemory(count: 3, recent: [.riser, .echo])
        for seed in seeds.prefix(10) {
            let safe = try mixed(smartPlan(with(input) { $0.seed = seed; $0.mixMemory = memory }, .safe))
            let full = try mixed(smartPlan(with(input) { $0.seed = seed; $0.mixMemory = memory }, .full))
            XCTAssertGreaterThanOrEqual(safe.mix.score, MX.safeMinScore)
            XCTAssertEqual(safe.plan, full.plan)
        }
    }

    func testSafeBelowThresholdTodaysCrossfadeWithSafeFallback() throws {
        // the grid is there but the bars are not very reliable (below SAFE_MIN_BAR_CONFIDENCE)
        let input = inputOf(O(bpm: 128, confidence: 0.6, sections: song), O(bpm: 128, confidence: 0.6, sections: song)) {
            $0.mode = .automix
        }
        let plan = try mixed(smartPlan(input, .safe))
        XCTAssertEqual(withoutMix(plan.plan), AutoMixPlan.planCleanCrossfade(input))
        XCTAssertEqual(plan.mix.style, .crossfade)
        XCTAssertEqual(plan.mix.reason, .safeFallback)
        XCTAssertNil(MX.chooseCandidate(listOf(input), .safe, .empty, 0))
        // Full mixes instead
        XCTAssertNotNil(MX.chooseCandidate(listOf(input), .full, .empty, 0))
    }

    func testStableSeedDifferentTransitions() throws {
        // far BPMs: no beat-matched mix, several similar styles
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 100, sections: song))
        let a = try smartPlan(with(input) { $0.seed = 7 }, .full)
        let b = try smartPlan(with(input) { $0.seed = 7 }, .full)
        XCTAssertEqual(a, b)

        let list = listOf(input)
        let near = list.filter { $0.score >= list[0].score - MX.nearBestMargin }
        XCTAssertGreaterThanOrEqual(Set(near.map(\.style)).count, 2)
        let styles = try Set(seeds.map { seed in try mixed(smartPlan(with(input) { $0.seed = seed }, .full)).mix.style })
        XCTAssertGreaterThanOrEqual(styles.count, 2)
    }

    func testNeverThreeTimesTheSameStyle() throws {
        let input = inputOf(O(bpm: 128, sections: instrumental), O(bpm: 128, sections: instrumental))
        let memory = MixMemory(count: 2, recent: [.beatmatch, .beatmatch])
        // without memory the long beat-matched mix wins
        XCTAssertEqual(listOf(input)[0].style, .beatmatch)
        for seed in seeds.prefix(10) {
            let plan = try mixed(smartPlan(with(input) { $0.seed = seed; $0.mixMemory = memory }, .full))
            XCTAssertNotEqual(plan.mix.style, .beatmatch)
        }
        // if it is the only valid one it stays
        let only = listOf(input, memory).filter { $0.style == .beatmatch }
        XCTAssertEqual(MX.chooseCandidate(only, .full, memory, 0)?.style, .beatmatch)
        XCTAssertNil(MX.chooseCandidate([], .full, memory, 0))
    }

    func testNoCutPast45Seconds() throws {
        let fixtures: [(O, O)] = [
            (O(bpm: 128, sections: song), O(bpm: 128, sections: song)),
            (O(bpm: 128, sections: instrumental), O(bpm: 128, sections: instrumental)),
            (O(bpm: 128, sections: song), O(bpm: 100, sections: song)),
            (O(bpm: 128, sections: song, outroShape: .fade), O(bpm: 128, sections: song)),
            (O(sections: song, noGrid: true), O(bpm: 128, sections: song)),
            (O(bpm: 128, sections: song), O(sections: song, noGrid: true)),
            (O(bpm: 90, endSec: 320, sections: song), O(bpm: 174, sections: song)),
            (O(bpm: 128, sections: song, key: KeyEstimate(tonic: 0, mode: .major, confidence: 0.8)),
             O(bpm: 128, sections: song, key: KeyEstimate(tonic: 6, mode: .minor, confidence: 0.8))),
        ]
        for (o, i) in fixtures {
            for notBeforeOffset in [nil, 30, 12] as [Double?] {
                let base = inputOf(o, i)
                let endEff = endEffOf(base)
                let notBeforeSec = notBeforeOffset.map { endEff - $0 }
                for seed in seeds.prefix(10) {
                    for level in [MixLevel.safe, .full] {
                        let plan = try mixed(smartPlan(with(base) { $0.seed = seed; $0.notBeforeSec = notBeforeSec }, level))
                        if case let .crossfade(p) = plan.plan, case let .cut(_, inAtSec, _)? = p.trick {
                            XCTAssertGreaterThanOrEqual(p.outStartSec + inAtSec, endEff - MP.maxExitBeforeEndSec - 1e-9)
                        } else {
                            XCTAssertGreaterThanOrEqual(plan.outStartSec, endEff - MP.maxExitBeforeEndSec - 1e-9)
                        }
                        // Safe's fallback crossfade is today's: notBeforeSec holds for v3 plans
                        if plan.mix.reason != .beatUnsure && plan.mix.reason != .safeFallback {
                            XCTAssertGreaterThanOrEqual(plan.outStartSec, notBeforeSec ?? 0)
                        }
                    }
                }
            }
        }
    }

    func testWithoutV3TodaysPlan() throws {
        func v2(_ o: O) -> TrackAnalysis {
            var a = TestAnalyses.smartAnalysis(o)
            a.version = 2
            a.structure = nil
            return a
        }
        let a = v2(O(bpm: 128, sections: song))
        let b = v2(O(bpm: 128, sections: song))
        var base = PlanInput(mode: .automix, fadeSec: 6, current: PlanTrack(durationSec: a.endSec + bufferTailSec, analysis: a),
                             next: PlanTrack(durationSec: b.endSec + bufferTailSec, analysis: b), context: playlist)
        base.seed = 3
        XCTAssertNil(MX.planSmartTransition(base, .safe, gains))
        XCTAssertNil(MX.planSmartTransition(base, .full, gains))
        // AutoMix: today's crossfade, without mix
        let automix = AutoMixPlan.planTransition(base)
        XCTAssertEqual(automix, AutoMixPlan.planCleanCrossfade(base))
        XCTAssertNil(automix.mix)
        // DJ: today's dj plan
        let djInput = with(base) { $0.mode = .dj }
        let dj = AutoMixPlan.planTransition(djInput)
        let djPlan = try XCTUnwrap(AutoMixDjPlan.planDjTransition(djInput, gains))
        XCTAssertEqual(dj, .dj(djPlan))
        // a single v3 track is not enough
        let half = with(base) { $0.current.analysis = TestAnalyses.smartAnalysis(O(bpm: 128, sections: song)) }
        XCTAssertNil(MX.planSmartTransition(half, .full, gains))
    }

    // planTransition con analisi v3
    func testSafeAndFullAutoMixCarryMixFadeAndOffDoNot() throws {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song)) { $0.seed = 1 }
        let fullInput = with(input) { $0.mode = .dj }
        let full = AutoMixPlan.planTransition(fullInput)
        XCTAssertEqual(full, MX.planSmartTransition(fullInput, .full, gains))
        _ = try mixed(full)
        let safeInput = with(input) { $0.mode = .automix }
        XCTAssertEqual(AutoMixPlan.planTransition(safeInput), MX.planSmartTransition(safeInput, .safe, gains))
        let fade = AutoMixPlan.planTransition(with(input) { $0.mode = .fade })
        if case let .crossfade(p) = fade { XCTAssertNil(p.mix) }
        XCTAssertEqual(AutoMixPlan.planTransition(with(input) { $0.mode = .off }), TransitionPlan.none)
    }

    func testAlbumInOrderAndRepeatOneTodaysRules() {
        let input = inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song))
        let album = PlanContext(type: "album", albumId: "A", shuffle: false, repeatMode: .off)
        guard case .gapless = AutoMixPlan.planTransition(with(input) { $0.context = album }) else {
            return XCTFail("gapless expected")
        }
        XCTAssertEqual(AutoMixPlan.planTransition(with(input) { $0.context.repeatMode = .one }), TransitionPlan.none)
    }

    // styleFit (lo stile adatto al momento, come un DJ)
    private func section(_ label: SectionLabel, _ energy: EnergyLevel) -> StructureSection {
        StructureSection(startBar: 0, label: label, energy: energy, density: 0.5)
    }

    private func levelOf(_ e: Double) -> EnergyLevel { e > 0.6 ? .high : e > 0.35 ? .mid : .low }

    private func exitAt(_ energy: Double, _ vocal: Double = 0.2) -> MP.ExitPoint {
        MP.ExitPoint(sec: 200, kind: .phrase, bar: 80, confidence: 0.9, energy: energy, vocal: vocal,
                     section: section(.outro, levelOf(energy)))
    }

    private func entryAt(_ energy: Double, _ over: (inout MP.EntryPoint) -> Void = { _ in }) -> MP.EntryPoint {
        var e = MP.EntryPoint(sec: 30, kind: .section, bar: 16, confidence: 0.9, energy: energy, vocal: 0.2,
                              section: section(.verse, levelOf(energy)), skippedSec: 30)
        over(&e)
        return e
    }

    /// The style with the highest styleFit (stable: on a tie the first in `styles`).
    private func best(_ exit: MP.ExitPoint, _ entry: MP.EntryPoint, _ styles: [MixStyleId]) -> MixStyleId {
        styles.enumerated().sorted { a, b in
            let fa = MX.styleFit(a.element, exit, entry), fb = MX.styleFit(b.element, exit, entry)
            return fa != fb ? fa > fb : a.offset < b.offset
        }[0].element
    }

    private let all: [MixStyleId] = [.beatmatch, .beatmatchShort, .riser, .dive, .echo, .crossfade, .cut, .roll, .stutter,
                                     .loopBuild, .brake, .tapeStop, .backspin]

    func testStyleFitAlwaysBetweenZeroAndOne() {
        for e1 in [0, 0.3, 0.6, 1] {
            for e2 in [0, 0.3, 0.6, 1] {
                for style in all {
                    let f = MX.styleFit(style, exitAt(e1, 1), entryAt(e2) { $0.kind = .start })
                    XCTAssertGreaterThanOrEqual(f, 0)
                    XCTAssertLessThanOrEqual(f, 1)
                }
            }
        }
    }

    func testStyleFitRiseTowardsAHighChorusABuildBeatsExitsAndCrossfade() {
        let exit = exitAt(0.3)
        let entry = entryAt(0.85) { $0.section = self.section(.chorus, .high) }
        XCTAssertTrue([MixStyleId.riser, .loopBuild, .roll].contains(best(exit, entry, all)))
        XCTAssertGreaterThan(MX.styleFit(.riser, exit, entry), MX.styleFit(.dive, exit, entry))
        XCTAssertGreaterThan(MX.styleFit(.loopBuild, exit, entry), MX.styleFit(.crossfade, exit, entry))
    }

    func testStyleFitDropFromALoadedPartExitInsteadOfBuild() {
        let exit = exitAt(0.85)
        let entry = entryAt(0.25)
        XCTAssertTrue([MixStyleId.echo, .dive, .brake, .tapeStop, .backspin].contains(best(exit, entry, all)))
        XCTAssertGreaterThan(MX.styleFit(.dive, exit, entry), MX.styleFit(.riser, exit, entry))
    }

    func testStyleFitTwoCalmPartsCrossfadeBeatsCutsAndStops() {
        let exit = exitAt(0.15)
        let entry = entryAt(0.2)
        XCTAssertGreaterThan(MX.styleFit(.crossfade, exit, entry), MX.styleFit(.cut, exit, entry))
        XCTAssertGreaterThan(MX.styleFit(.crossfade, exit, entry), MX.styleFit(.brake, exit, entry))
    }

    func testStyleFitTwoLoadedInstrumentalPartsLongBeatmatchOrCutNotCrossfade() {
        let exit = exitAt(0.8, 0.05)
        let entry = entryAt(0.8)
        XCTAssertTrue([MixStyleId.beatmatch, .beatmatchShort, .cut].contains(best(exit, entry, all)))
        XCTAssertGreaterThan(MX.styleFit(.beatmatch, exit, entry), MX.styleFit(.crossfade, exit, entry))
    }

    func testStyleFitWithVocalsTheLongBeatmatchIsWorthLessThanTheShortOne() {
        let exit = exitAt(0.6, 0.9)
        let entry = entryAt(0.6) { $0.vocal = 0.9 }
        XCTAssertGreaterThan(MX.styleFit(.beatmatchShort, exit, entry), MX.styleFit(.beatmatch, exit, entry))
    }

    // chooseCandidate: si sceglie tra gli stili, non tra le coppie di punti
    func testChooseCandidateAStyleWithManyNearPairsDoesNotCountMoreTimes() {
        let list = listOf(inputOf(O(bpm: 128, sections: song), O(bpm: 128, sections: song)))
        let top = list[0]
        // many copies of the best's style and a single candidate of another style, all near
        var other = top
        other.style = top.style == .echo ? .dive : .echo
        other.score = top.score - 0.01
        let crowd = Array(repeating: top, count: 30)
        var others = 0
        for seed: UInt32 in 0..<200 where MX.chooseCandidate(crowd + [other], .full, .empty, seed)?.style == other.style {
            others += 1
        }
        // uniform between the two styles: about half (before, at random among 31 candidates, about 1 in 31)
        XCTAssertGreaterThan(others, 60)
        XCTAssertLessThan(others, 140)
    }
}
