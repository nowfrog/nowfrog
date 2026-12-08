import XCTest
@testable import NowfrogCore

// SF src/core/player/controller.test.ts, describe "AutoMix DJ (passaggi)" with "Coda: prossimo passaggio", plus
// "cache delle analisi bloccata" of "AutoMix (passaggi)". The two cases about previews are not ported (no previews in
// the core player yet). SF's fake timers (vi.useFakeTimers) are DjFakeTimers driving the player's retry sleep.

/// Sleeps that end only when the test advances the clock (SF vi.advanceTimersByTimeAsync).
final class DjFakeTimers: @unchecked Sendable {
    private let lock = NSLock()
    private var nowMs: Double = 0
    private var nextId = 0
    private var cancelled: Set<Int> = []
    private var waiting: [(id: Int, at: Double, c: CheckedContinuation<Void, Never>)] = []

    func sleep(_ seconds: Double) async {
        let id = lock.withLock { () -> Int in
            nextId += 1
            return nextId
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let now = lock.withLock { () -> Bool in
                    if cancelled.contains(id) { return true }
                    waiting.append((id, nowMs + seconds * 1000, c))
                    return false
                }
                if now { c.resume() }
            }
        } onCancel: {
            self.cancel(id)
        }
    }

    private func cancel(_ id: Int) {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            cancelled.insert(id)
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { return nil }
            return waiting.remove(at: i).c
        }
        c?.resume()
    }

    /// Moves the clock on and ends the sleeps that are due.
    func advance(_ ms: Double) async {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            nowMs += ms
            let d = waiting.filter { $0.at <= nowMs }
            waiting.removeAll { $0.at <= nowMs }
            return d.map(\.c)
        }
        for c in due { c.resume() }
        for _ in 0..<20 { await Task.yield() }
    }
}

final class PlayerDjTransitionTests: XCTestCase {
    typealias Of = @Sendable (String) -> TrackAnalysis

    private var mixer: FakeMixer!
    private var plays: FakePlays!
    private var analyses: FakeAnalyses!
    private var player: PlayerController!
    private var clock: Clock64!
    private var timers: DjFakeTimers!
    private var errors: ErrorLog!

    private static let ctx = PlayContext(type: .playlist, id: "p1", title: "Mix")
    private static let albumCtx = PlayContext(type: .album, id: "a1", title: "Disco")
    private static let handoff = AutoMixDjSchedule.handoffSec
    /// Length of t2 in the handoff cases (s): short, it enters from t1 with the short beatmatch.
    private static let shortSec = 70.0
    /// Phrase of t2 (bar 16 at 125 BPM) between the end of the overlap and the return to rate 1.
    private static let t2EarlyExit = 0.2 + (16.0 * 4 * 60) / 125

    private func track(_ id: String, _ d: Int = 200, album: String? = nil) -> Track {
        Track(id: id, title: "Title \(id)", artists: ["A"], durationSec: d, albumId: album)
    }

    private func tracks(_ ids: String...) -> [Track] { ids.map { track($0) } }

    // MARK: fixtures

    /// SF v1Analysis.
    private static func v1(startSec: Double = 0, endSec: Double = 200) -> TrackAnalysis {
        TrackAnalysis(version: 1, loudnessLufs: -14, peak: 0.5, startSec: startSec, endSec: endSec, introEnergy: 0.3,
                      outroEnergy: 0.3, outroShape: .cut)
    }

    /// SF rhythmic: v3 with bars at `bpm` from the effective start (0.2 s), 200 s track, effective end 199.
    private static func rhythmic(bpm: Double = 128, endSec: Double = 199, confidence: Double = 0.95,
                                 sections: [TestAnalyses.SectionSpec]? = nil) -> TrackAnalysis {
        TestAnalyses.smartAnalysis(.init(bpm: bpm, startSec: 0.2, endSec: endSec, confidence: confidence, sections: sections))
    }

    /// SF rhythmicV2: v2 grids at `bpm` on intro and outro (90 s), phrases every 8 bars.
    private static func rhythmicV2(bpm: Double = 128, endSec: Double = 199, confidence: Double = 0.95) -> TrackAnalysis {
        let startSec = 0.2
        func phrasesOf(_ from: Double, _ to: Double) -> [Double] {
            var out: [Double] = []
            var t = from
            while t <= to {
                out.append(t)
                t += (8 * 4 * 60) / bpm
            }
            return out
        }
        let introTo = min(endSec, startSec + 90)
        let outroFrom = max(startSec, endSec - 90)
        let intro = BeatGrid(bpm: bpm, downbeatSec: startSec + 0.2, confidence: confidence, fromSec: startSec, toSec: introTo)
        let outro = BeatGrid(bpm: bpm, downbeatSec: outroFrom + 0.3, confidence: confidence, fromSec: outroFrom, toSec: endSec)
        var a = v1(startSec: startSec, endSec: endSec)
        a.version = 2
        a.rhythm = RhythmAnalysis(intro: intro, outro: outro, introPhrases: phrasesOf(intro.downbeatSec, introTo),
                                  outroPhrases: phrasesOf(outro.downbeatSec, endSec))
        return a
    }

    /// t2 (70 s, 125 BPM, effective end 69) enters in DJ from t1; bars reliable only before `reliableToSec`.
    private static func shortT2(_ reliableToSec: Double = .infinity) -> Of {
        { id in
            guard id == "t2" else { return rhythmic() }
            var a = rhythmic(bpm: 125, endSec: shortSec - 1)
            guard var s = a.structure else { return a }
            s.barConfidence = zip(s.bars, s.barConfidence).map { t, c in t < reliableToSec ? c : 0.3 }
            a.structure = s
            return a
        }
    }

    /// A track ending with a high chorus (128 BPM).
    private static func chorusOut() -> TrackAnalysis {
        rhythmic(sections: [.init(bars: 90, label: .verse, energy: .mid), .init(bars: 16, label: .chorus, energy: .high)])
    }

    /// A track whose best entry is the high chorus at 45.2 s (after a low intro and a low sung verse).
    private static func chorusIn() -> TrackAnalysis {
        rhythmic(sections: [.init(bars: 8, label: .intro, energy: .low), .init(bars: 16, label: .verse, energy: .low, vocal: 0.9),
                            .init(bars: 16, label: .chorus, energy: .high), .init(bars: 66, label: .verse, energy: .mid)])
    }

    private static let t1At128t2At125: Of = { id in id == "t1" ? rhythmic() : rhythmic(bpm: 125) }

    // MARK: harness

    /// SF djSetup: t1, t2, t3 with `of(id)` in cache; Transitions = AutoMix DJ (Full) or `mode`.
    private func djSetUp(_ of: Of = { _ in rhythmic() }, _ mode: TransitionMode = .dj, failingMemory: Bool = false,
                         mixMemory: String? = nil, cache: Bool = true) async {
        clock = Clock64()
        let c = clock!
        mixer = FakeMixer()
        plays = FakePlays()
        analyses = FakeAnalyses()
        timers = DjFakeTimers()
        errors = ErrorLog()
        if cache { for id in ["t1", "t2", "t3"] { await analyses.set(id, of(id)) } }
        await analyses.set(mixMemory: mixMemory)
        let m = mixer!, an = analyses!, log = errors!, t = timers!
        var deps = PlayerAutomix(getAnalysis: { id in await an.get(id) },
                                 saveAnalysis: { id, a in await an.save(id, a) },
                                 analyze: { id in try await m.analyze(id) },
                                 loadMixMemory: { await an.mixMemory },
                                 saveMixMemory: { raw in await an.saveMemory(raw) },
                                 onError: { e in log.add(e) })
        if failingMemory {
            deps.loadMixMemory = { throw URLError(.resourceUnavailable) }
            deps.saveMixMemory = { raw in
                await an.saveMemory(raw)
                throw URLError(.cannotWriteToFile)
            }
        }
        player = PlayerController(library: plays, output: mixer, automix: deps, now: { c.ms })
        await player.setSleeper { s in await t.sleep(s) }
        await player.setPlaybackSettings(PlaybackSettings(transition: mode, fadeSec: 6))
    }

    private func settle(analyses wait: Bool = true) async {
        for _ in 0..<6 {
            while let e = await mixer.takeQueued() { await player.transitionEvent(e) }
            if wait { await player.waitForAnalyses() }
            try? await Task.sleep(for: .milliseconds(3))
        }
    }

    private func nearEnd(_ pos: Double = 150, analyses wait: Bool = true) async {
        await mixer.set(pos: pos)
        await player.tick()
        await settle(analyses: wait)
    }

    private func emit(_ type: TransitionEvent.Kind, _ id: String) async {
        let e = TransitionEvent(type, nextId: id)
        await mixer.apply(e)
        await player.transitionEvent(e)
    }

    private func lastPlan() async -> (nextId: String, plan: TransitionPlan)? { await mixer.transitions.last }
    private func state() async -> PlayerState { await player.state }
    private func pending() async -> FakeMixer.Pending? { await mixer.pending }
    private func attempts() async -> Int { await mixer.calls.filter { $0 == "scheduleTransition" }.count }

    /// The scheduled plan as a DJ plan (fails if it is not).
    private func djOf(file: StaticString = #filePath, line: UInt = #line) async -> DjTransitionPlan? {
        guard case let .dj(p)? = await lastPlan()?.plan else {
            XCTFail("dj plan expected, got \(String(describing: await lastPlan()?.plan))", file: file, line: line)
            return nil
        }
        return p
    }

    /// A plan starting at an instant (crossfade or dj).
    private struct Timed {
        let outStartSec: Double
        let inOffsetSec: Double
        let mix: MixInfo?
    }

    private func timed(_ plan: TransitionPlan?, file: StaticString = #filePath, line: UInt = #line) -> Timed? {
        switch plan {
        case let .crossfade(p)?: return Timed(outStartSec: p.outStartSec, inOffsetSec: p.inOffsetSec, mix: p.mix)
        case let .dj(p)?: return Timed(outStartSec: p.outStartSec, inOffsetSec: p.inOffsetSec, mix: p.mix)
        default:
            XCTFail("crossfade or dj expected, got \(String(describing: plan))", file: file, line: line)
            return nil
        }
    }

    /// SF planInputFor: the input of planTransition as the controller prepares it (playlist, Crossfade 6 s, gain 1).
    private func planInput(_ mode: TransitionMode, _ current: TrackAnalysis, _ next: TrackAnalysis, notBeforeSec: Double,
                           fromUpNext: Bool = false, memory: MixMemory = .empty, currentLenSec: Double = 200,
                           nextLenSec: Double = 200, fromId: String = "t1", nextId: String = "t2") -> PlanInput {
        PlanInput(mode: mode, fadeSec: 6, current: PlanTrack(durationSec: currentLenSec, analysis: current),
                  next: PlanTrack(durationSec: nextLenSec, analysis: next),
                  context: PlanContext(type: "playlist", shuffle: false, repeatMode: .off), currentGain: 1,
                  wrapsAround: false, notBeforeSec: notBeforeSec, nextFromUpNext: fromUpNext, mixMemory: memory,
                  seed: AutoMixVariety.transitionSeed(fromId, nextId, memory.count))
    }

    private func expectedPlan(_ mode: TransitionMode, _ current: TrackAnalysis, _ next: TrackAnalysis, notBeforeSec: Double,
                              memory: MixMemory = .empty, currentLenSec: Double = 200, fromId: String = "t1",
                              nextId: String = "t2") -> TransitionPlan {
        AutoMixPlan.planTransition(planInput(mode, current, next, notBeforeSec: notBeforeSec, memory: memory,
                                             currentLenSec: currentLenSec, fromId: fromId, nextId: nextId))
    }

    /// SF enterT2: t1 → t2 (`lenSec`) in DJ with fake events; `done` at `doneAt` of t2 (default: end of the overlap).
    private func enterT2(_ of: @escaping Of, beforeDone: (FakeMixer) async -> Void = { _ in },
                         doneAt: ((DjTransitionPlan) -> Double)? = nil,
                         lenSec: Double = shortSec) async -> (first: DjTransitionPlan, settled: Double)? {
        await djSetUp(of)
        await mixer.set(decoded: "t2", lenSec)
        await player.play([track("t1"), track("t2", Int(lenSec)), track("t3")], startAt: 0, context: Self.ctx)
        await nearEnd()
        guard let first = await djOf() else { return nil }
        await emit(.start, "t2")
        await mixer.set(pos: 1)
        await emit(.mid, "t2")
        await mixer.set(pos: doneAt?(first) ?? first.inOffsetSec + first.rate * first.durationSec)
        await beforeDone(mixer)
        await emit(.done, "t2")
        await settle()
        return (first, AutoMixDjPlan.djSettlePositionSec(first))
    }

    // MARK: Queue: next transition

    func testQueuePreparingUntilTheNextIsLoadedThenDj() async {
        await djSetUp(Self.t1At128t2At125)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await settle()
        // the next is preloaded only near the end
        let loaded = await mixer.isLoaded("t2")
        XCTAssertFalse(loaded)
        var u = await state().upcomingTransition
        XCTAssertEqual(u, .preparing)
        await nearEnd()
        _ = await djOf()
        u = await state().upcomingTransition
        XCTAssertEqual(u, .dj)
    }

    func testQueueUncertainBpmDjExitWithTheWhyOfThePlan() async {
        await djSetUp { _ in Self.rhythmic(confidence: 0.45) }
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        guard let plan = await lastPlan()?.plan, case let .crossfade(p) = plan else { return XCTFail("crossfade expected") }
        XCTAssertNotNil(p.mix)
        let st = await state()
        XCTAssertEqual(st.upcomingTransition, UpcomingTransition.of(plan))
        XCTAssertEqual(st.upcomingReason, p.mix?.reason.map(TransitionReason.mix))
    }

    func testQueueShortBeatmatchAndReason() async {
        // t2 short (70 s): the long beatmatch does not fit, it enters with the short one
        await djSetUp(Self.shortT2())
        await mixer.set(decoded: "t2", Self.shortSec)
        await player.play([track("t1"), track("t2", Int(Self.shortSec)), track("t3")], startAt: 0, context: Self.ctx)
        await nearEnd()
        let short = await djOf()
        XCTAssertEqual(short?.mix?.style, .beatmatchShort)
        if let short { XCTAssertEqual(UpcomingTransition.of(.dj(short)), .djShort) }
        var u = await state().upcomingTransition
        XCTAssertEqual(u, .djShort)

        // towards the chorus: the why is the plan's, whatever style it chooses
        await djSetUp { id in id == "t1" ? Self.chorusOut() : Self.chorusIn() }
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let plan = await lastPlan()?.plan
        let t = timed(plan)
        XCTAssertEqual(t?.mix?.reason, .entry(.chorus))
        u = await state().upcomingTransition
        XCTAssertEqual(u, plan.flatMap { UpcomingTransition.of($0) })
        let r = await state().upcomingReason
        XCTAssertEqual(r, .mix(.entry(.chorus)))
    }

    func testQueueAnalysisRunningWithTheProvisionalPlanPreparingThenTheRealKind() async {
        await djSetUp(Self.t1At128t2At125)
        await analyses.remove("t2")
        await mixer.hold()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd(analyses: false)
        // provisional plan (without t2's analysis) already scheduled, but the analysis is running
        let count = await mixer.transitions.count
        XCTAssertGreaterThan(count, 0)
        var u = await state().upcomingTransition
        XCTAssertEqual(u, .preparing)
        // analysis failed: the provisional plan stays, shown for what it is
        await mixer.release(failing: true)
        await settle()
        u = await state().upcomingTransition
        let last = await lastPlan()?.plan
        XCTAssertEqual(u, last.flatMap { UpcomingTransition.of($0) })
        XCTAssertNotEqual(u, .preparing)
    }

    func testQueueAutoMixCrossfadeAlbumGaplessCrossfadeAndOffNoRow() async {
        await djSetUp({ _ in Self.rhythmic(confidence: 0.45) }, .automix)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        // AutoMix Safe without a reliable grid: the clean crossfade, with the why
        var st = await state()
        XCTAssertEqual(st.upcomingTransition, .crossfade)
        XCTAssertEqual(st.upcomingReason, .mix(.beatUnsure))
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 6))
        await settle()
        st = await state()
        XCTAssertNil(st.upcomingTransition)
        XCTAssertNil(st.upcomingReason)
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        st = await state()
        XCTAssertNil(st.upcomingTransition)
        await player.setPlaybackSettings(PlaybackSettings(transition: .dj, fadeSec: 6))
        await settle()
        st = await state()
        let last = await lastPlan()?.plan
        XCTAssertEqual(st.upcomingTransition, last.flatMap { UpcomingTransition.of($0) })

        await djSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: PlayContext(type: .album, id: "A", title: "Album"))
        await nearEnd()
        let plan = await lastPlan()?.plan
        guard case .gapless? = plan else { return XCTFail("gapless expected") }
        st = await state()
        XCTAssertEqual(st.upcomingTransition, .gapless)
    }

    func testQueueRepeatOneAndEndOfTheQueueNoRow() async {
        await djSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let dj = await djOf()
        var u = await state().upcomingTransition
        XCTAssertEqual(u, dj.flatMap { UpcomingTransition.of(.dj($0)) })
        await player.cycleRepeat()   // all
        await player.cycleRepeat()   // one
        await settle()
        let repeatMode = await state().queue.repeatMode
        XCTAssertEqual(repeatMode, .one)
        u = await state().upcomingTransition
        XCTAssertNil(u)
        await player.cycleRepeat()   // off
        await settle()
        await player.next()
        await settle()
        // t2 is the last: no next
        let cur = await state().queue.current?.id
        XCTAssertEqual(cur, "t2")
        u = await state().upcomingTransition
        XCTAssertNil(u)
    }

    // MARK: plans

    func testDjReliableGridsCandidatePlanScheduled() async {
        let of = Self.t1At128t2At125
        await djSetUp(of)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        guard let plan = await djOf() else { return }
        // the v3 plan with the exit in the last 45 s and the incoming track at 128/125
        XCTAssertEqual(TransitionPlan.dj(plan), expectedPlan(.dj, of("t1"), of("t2"), notBeforeSec: 151))
        XCTAssertNotNil(plan.mix)
        XCTAssertGreaterThanOrEqual(plan.outStartSec, 199 - 45)
        XCTAssertEqual(plan.rate, 128.0 / 125, accuracy: 1e-12)
        let pend = await pending(), analyzed = await mixer.analyzed
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        XCTAssertEqual(analyzed, [])
    }

    func testUncertainBpmFullWithADjExitSafeWithTheCleanCrossfade() async {
        let uncertain: Of = { _ in Self.rhythmic(confidence: 0.45) }
        await djSetUp(uncertain)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        var last = await lastPlan()?.plan
        XCTAssertEqual(last, expectedPlan(.dj, uncertain("t1"), uncertain("t2"), notBeforeSec: 151))

        await djSetUp(uncertain, .automix)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        last = await lastPlan()?.plan
        XCTAssertEqual(last, expectedPlan(.automix, uncertain("t1"), uncertain("t2"), notBeforeSec: 151))
        guard case let .crossfade(p)? = last else { return XCTFail("crossfade expected") }
        XCTAssertEqual(p.mix?.style, .crossfade)
        XCTAssertEqual(p.mix?.reason, .beatUnsure)
        XCTAssertNil(p.echo)
        XCTAssertNil(p.trick)
    }

    func testEngineRefusingASmartPlanCrossfadeFullWithEchoSafeWithout() async {
        let of = Self.t1At128t2At125
        for mode in [TransitionMode.dj, .automix] {
            await djSetUp(of, mode)
            await mixer.set(rejectDj: true)
            await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
            await nearEnd()
            // the candidate plan is a beatmatch, refused by the engine: AutoMix's clean crossfade
            let input = planInput(mode, of("t1"), of("t2"), notBeforeSec: 151)
            guard case .dj = AutoMixPlan.planTransition(input) else { return XCTFail("dj expected (\(mode))") }
            let clean = AutoMixPlan.planCleanCrossfade(input)
            guard case .crossfade = clean else { return XCTFail("crossfade expected") }
            let last = await lastPlan()
            XCTAssertEqual(last?.nextId, "t2")
            XCTAssertEqual(last?.plan, mode == .dj ? AutoMixPlan.withEchoOut(clean, input.current) : clean)
            XCTAssertNil(last?.plan.mix)
            if case let .crossfade(p)? = last?.plan { XCTAssertNil(p.trick) }
            let pend = await pending()
            XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        }
    }

    func testFourSecondFallbackThenDjRefusedRealAutoMixNotTheFallback() async {
        await djSetUp()
        await analyses.clear()
        await mixer.set(analysesFail: true)   // the analysis fails: the fallback stays
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        guard case let .crossfade(fallback)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertEqual(fallback.durationSec, 4, accuracy: 1e-9)

        // the analysis arrives but the engine refuses the dj: real AutoMix (with its length), not the fallback
        await mixer.set(rejectDj: true)
        await analyses.set("t1", Self.rhythmic())
        await analyses.set("t2", Self.rhythmic(bpm: 125))
        await player.setPlaybackSettings(PlaybackSettings(transition: .dj, fadeSec: 8))
        await settle()
        guard case let .crossfade(plan)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertGreaterThan(abs(plan.durationSec - 4), 1e-9)
        let pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
    }

    func testFullWithV1WithoutStructureRedoneOnceInV3AndSaved() async {
        await djSetUp { _ in Self.v1() }
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        // more requests while the analysis runs or is redone: no second analysis
        await player.tick()
        await player.playNext([])
        await player.setPlaybackSettings(PlaybackSettings(transition: .dj, fadeSec: 7))
        await settle()
        await nearEnd(160)
        let analyzed = await mixer.analyzed.sorted(), saved = await analyses.saved.sorted()
        XCTAssertEqual(analyzed, ["t1", "t2"])
        XCTAssertEqual(saved, ["t1", "t2"])
        for id in ["t1", "t2"] {
            let a = await analyses.cache[id]
            XCTAssertEqual(a?.version, AutoMixAnalysis.analysisVersion)
            XCTAssertTrue(hasStructure(a))
        }
        // silent audio in the fake engine: a new analysis without a grid, not redone any more
        let t2 = await analyses.cache["t2"]
        XCTAssertNil(t2?.rhythm?.intro)
        guard case let .crossfade(p)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertNotNil(p.mix)
    }

    func testSafeWithV1V2RedoneOnceInV3CrossfadeNoNewAnalysis() async {
        let old: Of = { id in id == "t1" ? Self.v1() : Self.rhythmicV2(bpm: 125) }
        await djSetUp(old, .automix)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await player.tick()
        await player.playNext([])
        await player.setPlaybackSettings(PlaybackSettings(transition: .automix, fadeSec: 7))
        await settle()
        await nearEnd(160)
        let analyzed = await mixer.analyzed.sorted(), saved = await analyses.saved.sorted()
        XCTAssertEqual(analyzed, ["t1", "t2"])
        XCTAssertEqual(saved, ["t1", "t2"])
        for id in ["t1", "t2"] {
            let a = await analyses.cache[id]
            XCTAssertEqual(a?.version, AutoMixAnalysis.analysisVersion)
            XCTAssertTrue(hasStructure(a))
        }
        let last = await lastPlan()?.plan
        XCTAssertNotNil(last?.mix)

        // Crossfade: any version will do
        await djSetUp(old, .fade)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let fadeAnalyzed = await mixer.analyzed, fadeSaved = await analyses.saved
        XCTAssertEqual(fadeAnalyzed, [])
        XCTAssertEqual(fadeSaved, [])
        guard case let .crossfade(p)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertEqual(p.durationSec, 6)
    }

    func testProvisionalThenV3PlanAtOnceWithoutMixThenTheCandidateOne() async {
        await djSetUp { id in id == "t2" ? Self.rhythmicV2(bpm: 125) : Self.rhythmic() }
        await mixer.hold()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd(analyses: false)
        // t2 has only the v2 (to redo): today's plan, scheduled at once, meanwhile it is analysed
        let provisional = await lastPlan()
        XCTAssertEqual(provisional?.nextId, "t2")
        XCTAssertNil(provisional?.plan.mix)
        var pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        var u = await state().upcomingTransition
        XCTAssertEqual(u, .preparing)

        await mixer.release()
        await settle()
        let t2 = await analyses.cache["t2"]
        XCTAssertEqual(t2?.version, AutoMixAnalysis.analysisVersion)
        let last = await lastPlan()?.plan
        XCTAssertNotNil(last?.mix)
        pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        u = await state().upcomingTransition
        XCTAssertEqual(u, last.flatMap { UpcomingTransition.of($0) })
    }

    func testV3ArrivedLateTheProvisionalStays() async {
        await djSetUp { id in id == "t2" ? Self.rhythmicV2(bpm: 125) : Self.rhythmic() }
        await mixer.hold()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd(analyses: false)
        let provisional = await lastPlan()
        let scheduled = await mixer.transitions.count
        // half a second from the provisional's start (within REPLAN_MIN_LEAD_SEC): it may have started already
        guard let t = timed(provisional?.plan) else { return }
        await mixer.set(pos: t.outStartSec - 0.5)
        await mixer.release()
        await settle()
        let t2 = await analyses.cache["t2"]
        XCTAssertEqual(t2?.version, AutoMixAnalysis.analysisVersion)
        let count = await mixer.transitions.count, last = await lastPlan(), pend = await pending()
        XCTAssertEqual(count, scheduled)
        XCTAssertEqual(last?.nextId, provisional?.nextId)
        XCTAssertEqual(last?.plan, provisional?.plan)
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
    }

    func testUpNextNeverFromTheChorus() async {
        let of: Of = { id in id == "t1" ? Self.chorusOut() : Self.chorusIn() }
        let startSec = Self.chorusIn().startSec
        let skip = AutoMixMixPoints.upNextMaxIntroSkipSec

        // from the context (playlist) the entry can be the chorus
        await djSetUp(of)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        var last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        if let t = timed(last?.plan) { XCTAssertGreaterThan(t.inOffsetSec, startSec + skip) }

        // from Play Next: from the start (at most after an empty intro of a few seconds)
        await djSetUp(of)
        await player.play(tracks("t1", "t3"), startAt: 0, context: Self.ctx)
        await player.playNext([track("t2")])
        await nearEnd()
        last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        guard let t = timed(last?.plan) else { return }
        XCTAssertNotNil(t.mix)
        XCTAssertLessThanOrEqual(t.inOffsetSec, startSec + skip)
    }

    func testStyleMemorySavedAtTheStartOfTheTransitionANewControllerChangesSeed() async {
        let of = Self.t1At128t2At125
        await djSetUp(of)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let firstPlan = await lastPlan()?.plan
        XCTAssertEqual(firstPlan, expectedPlan(.dj, of("t1"), of("t2"), notBeforeSec: 151))
        guard let style = firstPlan?.mix?.style else { return XCTFail("mix expected") }
        var saved = await analyses.savedMemories
        XCTAssertEqual(saved, [])

        await emit(.start, "t2")
        await settle()
        saved = await analyses.savedMemories
        XCTAssertEqual(saved.map { AutoMixVariety.parseMixMemory($0) }, [MixMemory(count: 1, recent: [style])])
        await emit(.mid, "t2")
        await emit(.done, "t2")
        await settle()
        saved = await analyses.savedMemories
        XCTAssertEqual(saved.count, 1)

        // same pair with the saved memory: seed of the second transition and the style just used penalised
        let raw = await analyses.mixMemory
        await djSetUp(of, mixMemory: raw)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let memory = AutoMixVariety.parseMixMemory(raw)
        XCTAssertNotEqual(AutoMixVariety.transitionSeed("t1", "t2", memory.count), AutoMixVariety.transitionSeed("t1", "t2", 0))
        let again = await lastPlan()?.plan
        XCTAssertEqual(again, expectedPlan(.dj, of("t1"), of("t2"), notBeforeSec: 151, memory: memory))
        XCTAssertNotEqual(again, firstPlan)
    }

    func testStyleMemoryUnreadableOrUnsavableStartEmptyAndGoOnInMemory() async {
        let of = Self.t1At128t2At125
        await djSetUp(of, failingMemory: true)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let first = await lastPlan()?.plan
        XCTAssertEqual(first, expectedPlan(.dj, of("t1"), of("t2"), notBeforeSec: 151))
        await emit(.start, "t2")
        await settle()
        let saved = await analyses.savedMemories
        XCTAssertEqual(saved.map { AutoMixVariety.parseMixMemory($0) },
                       [MixMemory(count: 1, recent: first?.mix.map { [$0.style] } ?? [])])
        let mixing = await state().mixing
        XCTAssertTrue(mixing)
        XCTAssertEqual(errors.count, 0)
    }

    func testPlanRedoneBeforeTheStartSameStyle() async {
        await djSetUp(Self.t1At128t2At125)
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let first = await lastPlan()
        let scheduled = await mixer.transitions.count
        // seek: the plan is cancelled and redone with the same transition count and the same analyses
        await player.seek(to: 100)
        await settle()
        let count = await mixer.transitions.count, last = await lastPlan(), saved = await analyses.savedMemories
        XCTAssertEqual(count, scheduled + 1)
        XCTAssertEqual(last?.nextId, first?.nextId)
        XCTAssertEqual(last?.plan, first?.plan)
        XCTAssertEqual(saved, [])
    }

    func testDjInAnAlbumInOrderGaplessScheduled() async {
        await djSetUp()
        await player.play(["t1", "t2", "t3"].map { track($0, album: "a1") }, startAt: 0, context: Self.albumCtx)
        await nearEnd()
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        guard case .gapless? = last?.plan else { return XCTFail("gapless expected") }
    }

    func testDjWithRepeatAllInAnAlbumTheRunRestartsFromTheTrackEnteredInDj() async {
        // t2 quiet (-20 LUFS: gain ~2), t1 at -14 (gain 1)
        await djSetUp { id in
            if id == "t1" { return Self.rhythmic(bpm: 125) }
            var a = Self.rhythmic()
            a.loudnessLufs = -20
            return a
        }
        await player.play(["t1", "t2"].map { track($0, album: "a1") }, startAt: 1, context: Self.albumCtx)
        await player.cycleRepeat()
        await nearEnd()
        var last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t1")
        guard let plan = await djOf() else { return }
        await emit(.start, "t1")
        await mixer.set(pos: 1)
        await emit(.mid, "t1")
        await emit(.done, "t1")
        await settle()
        await nearEnd()
        last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        XCTAssertGreaterThan(plan.outGain, 1.9)
        XCTAssertEqual(plan.inGain, 1, accuracy: 1e-9)
        // the new run starts from the plan's gain (1), not from t2's
        XCTAssertEqual(last?.plan, .gapless(GaplessPlan(outGain: plan.inGain, inGain: plan.inGain)))
    }

    // MARK: handoff (rate back to 1)

    func testExitNotBeforeTheRateIsBack() async {
        // t2 has a single exit (phrase at 30.92 s): after the end of the overlap but before the return to rate 1
        guard let (first, settled) = await enterT2(Self.shortT2(Self.t2EarlyExit + 1)) else { return }
        XCTAssertLessThan(first.inOffsetSec + first.rate * first.durationSec + 1, Self.t2EarlyExit)
        XCTAssertGreaterThan(settled + Self.handoff, Self.t2EarlyExit)
        let next = await lastPlan()
        XCTAssertEqual(next?.nextId, "t3")
        XCTAssertEqual(next?.plan.outGain ?? 0, first.inGain, accuracy: 1e-12)
        // no exit from 30.92: the transition after the handoff (at the end of the track)
        if let t = timed(next?.plan) { XCTAssertGreaterThanOrEqual(t.outStartSec, settled + Self.handoff) }
    }

    func testExitAfterTheRateIsBackDjAlsoFromTheTrackEnteredInDj() async {
        // t2 of 110 s (enters with the long beatmatch), t3 starting without voice: from t2 the short beatmatch
        let of: Of = { id in
            switch id {
            case "t1": Self.rhythmic()
            case "t2": Self.rhythmic(bpm: 125, endSec: 109)
            default: Self.rhythmic(bpm: 125, sections: [.init(bars: 103, label: .verse, energy: .mid, vocal: 0)])
            }
        }
        guard let (first, settled) = await enterT2(of, lenSec: 110) else { return }
        XCTAssertEqual(first.mix?.style, .beatmatch)
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t3")
        guard let plan = await djOf() else { return }
        XCTAssertGreaterThanOrEqual(plan.outStartSec, settled + Self.handoff)
    }

    func testSeekAfterADjEntryTheHandoffLimitIsReset() async {
        guard let (_, settled) = await enterT2(Self.shortT2(Self.t2EarlyExit + 1)) else { return }
        if let t = timed(await lastPlan()?.plan) { XCTAssertGreaterThanOrEqual(t.outStartSec, settled + Self.handoff) }
        await player.seek(to: 5)
        await settle()
        // after the seek the track plays at rate 1 (plain source): the phrase at 30.92 is valid again
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t3")
        if let t = timed(last?.plan) { XCTAssertLessThanOrEqual(t.outStartSec, Self.t2EarlyExit + 1e-6) }
    }

    func testPlanRefusedAfterADjEntryRetriedWhenTheHandoffIsOver() async {
        // the engine refuses the transitions from t2 until the handoff is over
        guard let (first, settled) = await enterT2(Self.shortT2(), beforeDone: { await $0.set(rejectBefore: .infinity) })
        else { return }
        await mixer.set(rejectBefore: settled + Self.handoff)
        let doneAt = first.inOffsetSec + first.rate * first.durationSec
        let loaded = await mixer.isLoaded("t3")
        XCTAssertTrue(loaded)
        var pend = await pending()
        XCTAssertNil(pend)
        var armed = await player.retryArmed
        XCTAssertTrue(armed)
        let tried = await attempts()

        // before the handoff no new attempt
        await timers.advance((settled - doneAt) * 500)
        await settle()
        var now = await attempts()
        XCTAssertEqual(now, tried)

        // after the handoff the timer retries and the transition is scheduled
        await mixer.set(pos: settled + 0.5)
        await timers.advance((settled - doneAt) * 1000 + 2_000)
        await settle()
        now = await attempts()
        XCTAssertEqual(now, tried + 1)
        pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t3", phase: .pending))
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t3")
        armed = await player.retryArmed
        XCTAssertFalse(armed)
    }

    func testPlanRefusedWithThePositionStillBeforeTheHandoffTheTimerIsReArmed() async {
        guard let (first, settled) = await enterT2(Self.shortT2(), beforeDone: { await $0.set(rejectBefore: .infinity) })
        else { return }
        await mixer.set(rejectBefore: settled + Self.handoff)
        let doneAt = first.inOffsetSec + first.rate * first.durationSec
        let tried = await attempts()
        // the timer fires, but the position (rate below 1, late clock) is still before the handoff: refused again
        await timers.advance((settled - doneAt) * 1000 + 2_000)
        await settle()
        // the candidate plan and then the clean crossfade (fallback), both refused
        var now = await attempts()
        XCTAssertEqual(now, tried + 2)
        var pend = await pending()
        XCTAssertNil(pend)
        let armed = await player.retryArmed
        XCTAssertTrue(armed)
        await mixer.set(pos: settled + 0.5)
        await timers.advance((settled - doneAt) * 1000 + 2_000)
        await settle()
        now = await attempts()
        XCTAssertEqual(now, tried + 3)
        pend = await pending()
        XCTAssertEqual(pend?.nextId, "t3")
    }

    func testPlanRefusedAfterTheHandoffOrWithThePlayerStoppedNoNewAttempt() async {
        // `done` late, already after the handoff: a refusal stays (the track ends normally)
        guard (await enterT2(Self.shortT2(), beforeDone: { await $0.set(rejectBefore: .infinity) },
                             doneAt: { AutoMixDjPlan.djSettlePositionSec($0) + 1 })) != nil else { return }
        var pend = await pending()
        XCTAssertNil(pend)
        var armed = await player.retryArmed
        XCTAssertFalse(armed)
        let tried = await attempts()
        await timers.advance(120_000)
        await settle()
        let now = await attempts()
        XCTAssertEqual(now, tried)

        // a seek resets the wait for the handoff (the engine restarts at rate 1): the timer goes
        guard await enterT2(Self.shortT2(), beforeDone: { await $0.set(rejectBefore: .infinity) }) != nil else { return }
        armed = await player.retryArmed
        XCTAssertTrue(armed)
        await player.seek(to: 5)
        await settle()
        armed = await player.retryArmed
        XCTAssertFalse(armed)
        pend = await pending()
        XCTAssertNil(pend)
    }

    func testPauseAndResumeInTheReturnRampHandoffLimitForgottenPlanRedone() async {
        guard await enterT2(Self.shortT2(Self.t2EarlyExit + 1), beforeDone: { await $0.set(rejectBefore: .infinity) }) != nil
        else { return }
        var pend = await pending()
        XCTAssertNil(pend)
        var armed = await player.retryArmed
        XCTAssertTrue(armed)

        // the pause removes the timer: the plan is redone from play()
        await player.togglePlayPause()
        armed = await player.retryArmed
        XCTAssertFalse(armed)
        await mixer.set(rejectBefore: nil)
        await player.togglePlayPause()
        await settle()
        // the engine restarted on a plain source: the phrase at 30.92 s (before the handoff) is available again
        pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t3", phase: .pending))
        if let t = timed(await lastPlan()?.plan) { XCTAssertLessThanOrEqual(t.outStartSec, Self.t2EarlyExit + 1e-6) }
        armed = await player.retryArmed
        XCTAssertFalse(armed)
    }

    func testFromDjToAutoMixWithATransitionBegunItEndsAsItWasThenTheSafePlan() async {
        let of = Self.shortT2()
        await djSetUp(of)
        await mixer.set(decoded: "t2", Self.shortSec)
        await player.play([track("t1"), track("t2", Int(Self.shortSec)), track("t3")], startAt: 0, context: Self.ctx)
        await nearEnd()
        guard let first = await djOf() else { return }
        await emit(.start, "t2")
        let scheduled = await mixer.transitions.count

        await player.setPlaybackSettings(PlaybackSettings(transition: .automix, fadeSec: 6))
        await settle()
        // a transition begun is not touched
        let count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled)
        await mixer.set(pos: 1)
        await emit(.mid, "t2")
        let doneAt = first.inOffsetSec + first.rate * first.durationSec
        await mixer.set(pos: doneAt)
        await emit(.done, "t2")
        await settle()

        let cur = await state().queue.current?.id, pend = await pending()
        XCTAssertEqual(cur, "t2")
        XCTAssertEqual(pend?.nextId, "t3")
        // the plan from t2 is AutoMix Safe's, not before the handoff, with the first transition's style in memory
        let notBeforeSec = max(doneAt + 1, AutoMixDjPlan.djSettlePositionSec(first) + Self.handoff)
        let memory = MixMemory(count: 1, recent: first.mix.map { [$0.style] } ?? [])
        let last = await lastPlan()?.plan
        XCTAssertEqual(last, expectedPlan(.automix, of("t2"), of("t3"), notBeforeSec: notBeforeSec, memory: memory,
                                          currentLenSec: Self.shortSec, fromId: "t2", nextId: "t3"))
    }

    // MARK: preload, plays, commands

    func testPreloadAt120sAlsoWithAutoMixSafe() async {
        for mode in [TransitionMode.dj, .automix] {
            await djSetUp({ _ in Self.rhythmic() }, mode)
            await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
            await nearEnd(70)   // 130 s to the end
            var loaded = await mixer.loaded
            XCTAssertFalse(loaded.contains("t2"))
            await nearEnd(100)   // 100 s to the end
            loaded = await mixer.loaded
            XCTAssertTrue(loaded.contains("t2"))
            let pend = await pending()
            XCTAssertEqual(pend?.nextId, "t2")
        }
        // with Crossfade the 60 s threshold stays
        await djSetUp({ _ in Self.rhythmic() }, .fade)
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd(100)
        let loaded = await mixer.loaded
        XCTAssertFalse(loaded.contains("t2"))
    }

    func testPlaysInDjStartClosesWithoutSkipMidOpensTheNew() async {
        await djSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        let startedAt = clock.ms
        await nearEnd()
        guard let out = await djOf()?.outStartSec else { return }

        clock.ms += 169_000
        await mixer.set(pos: out)
        await emit(.start, "t2")
        await settle()
        var closed = await plays.plays
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed.first?.trackId, "t1")
        XCTAssertEqual(closed.first?.startedAt, startedAt)
        XCTAssertEqual(closed.first?.listenedSec, out)
        XCTAssertEqual(closed.first?.counted, true)
        XCTAssertEqual(closed.first?.skipped, false)
        var cur = await state().queue.current?.id
        XCTAssertEqual(cur, "t1")

        clock.ms += 7_500
        await mixer.set(pos: 8)
        await emit(.mid, "t2")
        await settle()
        cur = await state().queue.current?.id
        XCTAssertEqual(cur, "t2")
        let started = await plays.started
        XCTAssertEqual(started.map(\.trackId), ["t1", "t2"])
        XCTAssertEqual(started.last?.startedAt, clock.ms)

        await emit(.done, "t2")
        await settle()
        closed = await plays.plays
        XCTAssertEqual(closed.count, 1)
        let ids = await mixer.plays.map(\.id)
        XCTAssertEqual(ids, ["t1"])
    }

    func testNextDuringADjTransitionCancelWithoutRestoreThenPlay() async {
        await djSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        guard let out = await djOf()?.outStartSec else { return }
        await mixer.set(pos: out + 1)
        await emit(.start, "t2")
        let before = await mixer.cancelOptions.count

        await player.next()
        await settle()

        let options = await mixer.cancelOptions
        XCTAssertGreaterThan(options.count, before)
        if options.count > before { XCTAssertEqual(options[before], false) }
        let calls = await mixer.calls
        XCTAssertLessThan(calls.lastIndex(of: "cancelTransition") ?? .max, calls.lastIndex(of: "play") ?? -1)
        let last = await mixer.plays.last, sounding = await mixer.sounding
        XCTAssertEqual(last?.id, "t2")
        XCTAssertEqual(sounding, "t2")
        let closed = await plays.plays
        XCTAssertEqual(closed.map(\.trackId), ["t1"])
        XCTAssertEqual(closed.map(\.skipped), [false])
    }

    func testRepeatOneWithDjNoTransition() async {
        await djSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await player.cycleRepeat()
        await player.cycleRepeat()
        await nearEnd()
        let repeatMode = await state().queue.repeatMode, calls = await mixer.calls
        XCTAssertEqual(repeatMode, .one)
        XCTAssertFalse(calls.contains("scheduleTransition"))
    }

    func testDjPlanAlreadyStartingNotReplaced() async {
        await djSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        guard let kept = await djOf() else { return }
        let scheduled = await mixer.transitions.count
        // 0.5 s from the DJ exit a different plan (Crossfade) does not replace the scheduled one
        await mixer.set(pos: kept.outStartSec - 0.5)
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 3))
        await settle()
        let count = await mixer.transitions.count, pend = await pending()
        XCTAssertEqual(count, scheduled)
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
    }

    // MARK: "AutoMix (passaggi)": blocked analysis cache

    func testAnalysisCacheBlockedTheTrackStartsAnywayWithGain1() async {
        clock = Clock64()
        let c = clock!
        mixer = FakeMixer()
        plays = FakePlays()
        let m = mixer!
        // the database is busy: the read never answers (within the test)
        let deps = PlayerAutomix(getAnalysis: { _ in
                                     try? await Task.sleep(for: .seconds(30))
                                     return nil
                                 },
                                 saveAnalysis: { _, _ in },
                                 analyze: { id in try await m.analyze(id) })
        player = PlayerController(library: plays, output: mixer, automix: deps, now: { c.ms })
        let began = Date()
        await player.play(tracks("t1"), startAt: 0, context: PlayContext(type: .playlist, id: "p1", title: "Mix"))
        let waited = Date().timeIntervalSince(began)
        XCTAssertGreaterThanOrEqual(waited, 0.45)
        XCTAssertLessThan(waited, 5)
        let ids = await mixer.plays
        XCTAssertEqual(ids, [.init(id: "t1", gain: 1)])
        let status = await player.state.status
        XCTAssertEqual(status, .playing)
    }
}
