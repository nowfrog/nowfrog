import XCTest
@testable import NowfrogCore

// SF src/core/player/controller.test.ts, describe "AutoMix (passaggi)": the transition cases whose logic is in the
// controller. The fake engine follows SF's FakeEngine; events the engine emits inside a call (`done` in cancel, seek,
// pause) are queued and delivered by settle(), as the app delivers them (one ordered stream, after the call).

/// SF FakeEngine as a MixingOutput.
actor FakeMixer: MixingOutput {
    enum Phase: Equatable { case pending, start, mid }
    struct Pending: Equatable {
        var nextId: String; var phase: Phase; var id: Int? = nil
        /// The id is not compared: the tests name the transition by track and phase.
        static func == (a: Pending, b: Pending) -> Bool { a.nextId == b.nextId && a.phase == b.phase }
    }
    struct PlayCall: Equatable { let id: String; let gain: Double? }

    var loaded: Set<String> = []
    var decoded: [String: Double] = [:]
    /// Ids given to scheduleTransition, in order.
    var transitionIds: [Int] = []
    var pos: Double = 0
    var sounding: String?
    var currentId: String?
    /// Track made current by load, started by the next play().
    private var staged: String?
    var plays: [PlayCall] = []
    var seeks: [Double] = []
    var releases: [String] = []
    var preloads: [String] = []
    var calls: [String] = []
    var trackGains: [Double] = []
    var transitions: [(nextId: String, plan: TransitionPlan)] = []
    var cancels = 0
    var cancelOptions: [Bool] = []
    var scheduleFailures = 0
    var rejectDj = false
    /// SF rejectBefore: schedules refused while the position is before this (nil = never).
    var rejectBefore: Double?
    func set(rejectBefore p: Double?) { rejectBefore = p }
    func set(rejectDj on: Bool) { rejectDj = on }
    /// SF `analyzeTrack = async () => false`: the analyses give nothing.
    var analysesFail = false
    func set(analysesFail on: Bool) { analysesFail = on }
    var pending: Pending?
    var completeOnPause = false
    var analyzed: [String] = []
    /// Tracks whose analysis fails.
    var failing: Set<String> = []
    func set(failing ids: Set<String>) { failing = ids }
    /// SF analyzeFrames (a long analysis): analyses wait until release().
    private var held: [CheckedContinuation<Void, Never>]?
    /// Events emitted inside a call, delivered by settle().
    private(set) var queued: [TransitionEvent] = []

    func set(pos p: Double) { pos = p }
    func set(scheduleFailures n: Int) { scheduleFailures = n }
    func set(completeOnPause on: Bool) { completeOnPause = on }
    func set(decoded id: String, _ d: Double) { decoded[id] = d }

    func load(_ track: Track) async throws {
        calls.append("load")
        loaded.insert(track.id)
        pending = nil   // the engine drops the transition
        staged = track.id
        pos = 0
    }

    func play() async {
        if let id = staged {
            staged = nil
            plays.append(PlayCall(id: id, gain: trackGains.last))
            calls.append("play")
            pending = nil
            currentId = id
            sounding = id
        } else {
            calls.append("resume")
            sounding = currentId
        }
    }

    func pause() async {
        calls.append("pause")
        if completeOnPause, let p = pending {
            if p.phase == .pending { emitInside(.start, p.nextId) }
            if pending?.phase == .start { emitInside(.mid, p.nextId) }
            if pending?.phase == .mid { emitInside(.done, p.nextId) }
        }
        sounding = nil
    }

    func stop() async {
        calls.append("stop")
        sounding = nil
        pending = nil
        currentId = nil
        staged = nil
    }

    func seek(to s: Double) async {
        seeks.append(s)
        if let p = pending, p.phase == .mid { emitInside(.done, p.nextId) }
        pending = nil
        pos = s
    }

    var position: Double { pos }
    var duration: Double { currentId.flatMap { decoded[$0] } ?? 200 }

    func preload(_ track: Track) async throws {
        preloads.append(track.id)
        loaded.insert(track.id)
    }

    func isLoaded(_ trackId: String) async -> Bool { loaded.contains(trackId) }

    func durationOf(_ trackId: String) async -> Double? { loaded.contains(trackId) ? decoded[trackId] ?? 200 : nil }

    func release(_ trackId: String) async {
        releases.append(trackId)
        loaded.remove(trackId)
        if let p = pending, p.nextId == trackId, p.phase != .mid { pending = nil }
    }

    func setTrackGain(_ gain: Double) async { trackGains.append(gain) }

    func scheduleTransition(id: Int, nextId: String, plan: TransitionPlan) async -> Bool {
        calls.append("scheduleTransition")
        transitionIds.append(id)
        if let p = pending, p.phase != .pending { return false }   // already begun: not replaced
        pending = nil
        if scheduleFailures > 0 {
            scheduleFailures -= 1
            return false
        }
        if let r = rejectBefore, pos < r { return false }
        if rejectDj, case .dj = plan { return false }
        guard loaded.contains(nextId) else { return false }
        transitions.append((nextId, plan))
        pending = Pending(nextId: nextId, phase: .pending, id: id)
        return true
    }

    func cancelTransition(restoreGain: Bool) async {
        calls.append("cancelTransition")
        cancels += 1
        cancelOptions.append(restoreGain)
        // after `mid` the incoming track stays: `done`
        if let p = pending, p.phase == .mid { emitInside(.done, p.nextId) }
        pending = nil
    }

    /// The engine drops the transition by itself, without events.
    func dropTransition() { pending = nil }

    /// Applies an event to the fake's state (as the engine does when it emits it).
    func apply(_ e: TransitionEvent) {
        guard let p = pending, p.nextId == e.nextId else { return }
        switch e.type {
        case .done:
            pending = nil
            currentId = e.nextId
            if sounding != nil { sounding = e.nextId }
        case .start: pending?.phase = .start
        case .mid: pending?.phase = .mid
        }
    }

    private func emitInside(_ type: TransitionEvent.Kind, _ id: String) {
        let e = TransitionEvent(type, nextId: id, transitionId: pending?.id)
        apply(e)
        queued.append(e)
    }

    func takeQueued() -> TransitionEvent? { queued.isEmpty ? nil : queued.removeFirst() }

    /// SF analyzeTrack on the fake: 4800 zero samples at 48 kHz through the real analyzer.
    func hold() { held = held ?? [] }

    func release(failing: Bool = false) {
        if failing { analysesFail = true }
        let waiting = held ?? []
        held = nil
        for c in waiting { c.resume() }
    }

    func analyze(_ id: String) async throws -> TrackAnalysis? {
        analyzed.append(id)
        if held != nil { await withCheckedContinuation { held?.append($0) } }
        if failing.contains(id) { throw URLError(.cannotDecodeContentData) }
        if analysesFail { return nil }
        guard loaded.contains(id) else { return nil }
        let analyzer = try AutoMixAnalysis.createAnalyzer(sampleRate: 48_000, durationSec: decoded[id] ?? 200)
        try analyzer.push([Float](repeating: 0, count: 4800), nil)
        return try analyzer.finish()
    }
}

/// SF FakeLibrary: provisional rows and closed plays.
actor FakePlays: PlayStore {
    struct Started: Equatable { let id: Int64; let trackId: String; let startedAt: Int64 }
    var started: [Started] = []
    var plays: [Play] = []

    func startPlay(_ t: Track, startedAt: Int64, context: PlayContext?) async throws -> Int64 {
        let row = Started(id: Int64(started.count + 1), trackId: t.id, startedAt: startedAt)
        started.append(row)
        return row.id
    }

    func finishPlay(_ playId: Int64?, _ t: Track, _ p: Play) async throws { plays.append(p) }
}

/// SF FakeAutomix: the analysis cache and the style memory.
actor FakeAnalyses {
    var cache: [String: TrackAnalysis] = [:]
    var mixMemory: String?
    var savedMemories: [String] = []
    func set(mixMemory raw: String?) { mixMemory = raw }
    func saveMemory(_ raw: String) {
        savedMemories.append(raw)
        mixMemory = raw
    }
    func clear() { cache = [:] }
    func remove(_ id: String) { cache[id] = nil }
    var saved: [String] = []
    var reads: [String] = []
    func set(_ id: String, _ a: TrackAnalysis) { cache[id] = a }
    func get(_ id: String) -> TrackAnalysis? {
        reads.append(id)
        return cache[id]
    }
    func save(_ id: String, _ a: TrackAnalysis) {
        saved.append(id)
        cache[id] = a
    }
}

final class PlayerTransitionTests: XCTestCase {
    private var mixer: FakeMixer!
    private var plays: FakePlays!
    private var analyses: FakeAnalyses!
    private var player: PlayerController!
    private var clock: Clock64!
    private var ext: FakeExtender!
    private var errors: ErrorLog!

    private static let ctx = PlayContext(type: .playlist, id: "p1", title: "Mix")
    private static let albumCtx = PlayContext(type: .album, id: "a1", title: "Disco")

    private func track(_ id: String, _ d: Int = 200, album: String? = nil) -> Track {
        Track(id: id, title: "Title \(id)", artists: ["A"], durationSec: d, albumId: album)
    }

    private func tracks(_ ids: String...) -> [Track] { ids.map { track($0) } }

    /// SF `analysis(extra)`: v1 values + v3 with empty rhythm and a test structure without grid.
    private func analysis(loudness: Double = -14, peak: Double = 0.5, outroShape: OutroShape = .cut,
                          introEnergy: Double = 0.3) -> TrackAnalysis {
        TrackAnalysis(version: 3, loudnessLufs: loudness, peak: peak, startSec: 0, endSec: 200, introEnergy: introEnergy,
                      outroEnergy: 0.3, outroShape: outroShape,
                      rhythm: RhythmAnalysis(intro: nil, outro: nil, introPhrases: [], outroPhrases: []),
                      structure: TestAnalyses.testStructure(.init(startSec: 0, endSec: 200, noGrid: true)))
    }

    private func start(automix: Bool = true, cached: [String: TrackAnalysis] = [:],
                       settings: PlaybackSettings? = nil, extender: Bool = false) async {
        clock = Clock64()
        let c = clock!
        mixer = FakeMixer()
        plays = FakePlays()
        analyses = FakeAnalyses()
        for (id, a) in cached { await analyses.set(id, a) }
        ext = FakeExtender()
        errors = ErrorLog()
        let m = mixer!, an = analyses!, log = errors!
        let deps = PlayerAutomix(getAnalysis: { id in await an.get(id) },
                                 saveAnalysis: { id, a in await an.save(id, a) },
                                 analyze: { id in try await m.analyze(id) },
                                 onError: { e in log.add(e) })
        player = PlayerController(library: plays, output: mixer, extender: extender ? ext : nil,
                                  automix: automix ? deps : nil, now: { c.ms })
        if let settings { await player.setPlaybackSettings(settings) }
    }

    /// t1, t2, t3 analysed in cache; AutoMix on.
    private func analyzedSetUp(_ a: TrackAnalysis? = nil) async {
        let x = a ?? analysis()
        await start(cached: ["t1": x, "t2": x, "t3": x])
    }

    private func settle() async {
        for _ in 0..<6 {
            while let e = await mixer.takeQueued() { await player.transitionEvent(e) }
            await player.waitForAnalyses()
            try? await Task.sleep(for: .milliseconds(3))
        }
    }

    /// Near the end of the current track: tick preloads the next one, then analysis and plan.
    private func nearEnd(_ pos: Double = 190) async {
        await mixer.set(pos: pos)
        await player.tick()
        await settle()
    }

    private func emit(_ type: TransitionEvent.Kind, _ id: String) async {
        let e = TransitionEvent(type, nextId: id)
        await mixer.apply(e)
        await player.transitionEvent(e)
    }

    private func lastPlan() async -> (nextId: String, plan: TransitionPlan)? { await mixer.transitions.last }
    private func state() async -> PlayerState { await player.state }
    private func pending() async -> FakeMixer.Pending? { await mixer.pending }
    private func current() async -> String? { await player.state.queue.current?.id }

    // MARK: cases

    func testNextLoadedAutoMixPlanScheduled() async {
        await analyzedSetUp(analysis(outroShape: .fade, introEnergy: 0.01))
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd(150)
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t2")
        guard case let .crossfade(p)? = last?.plan else { return XCTFail("crossfade expected") }
        XCTAssertGreaterThan(p.durationSec, 6)
        let pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
    }

    func testNextNotLoadedNormalEnd() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await settle()
        let calls = await mixer.calls
        XCTAssertFalse(calls.contains("scheduleTransition"))
        await player.trackEnded("t1")
        await settle()
        let cur = await current(), playIds = await mixer.plays.map(\.id), st = await state()
        XCTAssertEqual(cur, "t2")
        XCTAssertEqual(playIds, ["t1", "t2"])
        XCTAssertEqual(st.status, .playing)
    }

    func testMissingAnalysisFallbackAtOnceThenThePlanOfTheAnalysis() async {
        await start()
        // long analyses: the plan of the analysis comes after the fallback
        await mixer.hold()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await mixer.set(pos: 150)
        await player.tick()
        let first = await mixer.transitions.first
        // next loaded, analyses missing: AutoMix without analysis = 4 s crossfade at the end of the buffer
        XCTAssertEqual(first?.nextId, "t2")
        XCTAssertEqual(first?.plan, .crossfade(CrossfadePlan(outStartSec: 196, durationSec: 4, inOffsetSec: 0,
                                                             outGain: 1, inGain: 1)))
        await mixer.release()
        await settle()
        let count = await mixer.transitions.count
        XCTAssertGreaterThan(count, 1)
        let last = await lastPlan()
        XCTAssertNotEqual(last?.plan, first?.plan)
        let pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
    }

    func testAnalysisComputedOnceAndSaved() async {
        await start()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        // more requests while the analysis runs or is done: no second analysis
        await player.tick()
        await player.playNext([])
        await player.setPlaybackSettings(PlaybackSettings(transition: .automix, fadeSec: 7))
        await settle()
        var analyzed = await mixer.analyzed.sorted(), saved = await analyses.saved.sorted()
        XCTAssertEqual(analyzed, ["t1", "t2"])
        XCTAssertEqual(saved, ["t1", "t2"])
        let t2 = await analyses.cache["t2"]
        XCTAssertEqual(t2?.version, AutoMixAnalysis.analysisVersion)
        XCTAssertTrue(hasStructure(t2))

        // transition to t2, then near the end of t2: only t3 is analysed
        await emit(.start, "t2")
        await emit(.mid, "t2")
        await emit(.done, "t2")
        await settle()
        await nearEnd()
        analyzed = await mixer.analyzed.sorted()
        saved = await analyses.saved.sorted()
        XCTAssertEqual(analyzed, ["t1", "t2", "t3"])
        XCTAssertEqual(saved, ["t1", "t2", "t3"])
    }

    func testMixingFromTheStartOfTheTransitionToItsEndOrCancel() async {
        await start()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        // scheduled but not started: no rainbow
        var mixing = await state().mixing
        XCTAssertFalse(mixing)
        await emit(.start, "t2")
        mixing = await state().mixing
        XCTAssertTrue(mixing)
        await emit(.mid, "t2")
        mixing = await state().mixing
        XCTAssertTrue(mixing)
        await emit(.done, "t2")
        mixing = await state().mixing
        XCTAssertFalse(mixing)

        // begun and then cancelled (next): the rainbow goes
        await settle()
        await nearEnd()
        pend = await pending()
        XCTAssertEqual(pend?.nextId, "t3")
        await emit(.start, "t3")
        mixing = await state().mixing
        XCTAssertTrue(mixing)
        await player.next()
        mixing = await state().mixing
        XCTAssertFalse(mixing)
    }

    func testCachedAnalysisNoComputationTheTrackStartsAtItsGain() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let analyzed = await mixer.analyzed
        XCTAssertEqual(analyzed, [])
        let gain = pow(10, 6.0 / 20)
        let first = await mixer.plays.first
        XCTAssertEqual(first?.gain ?? 0, gain, accuracy: 1e-9)
        let plan = await lastPlan()?.plan
        XCTAssertEqual(plan?.outGain ?? 0, gain, accuracy: 1e-9)
        XCTAssertEqual(plan?.inGain ?? 0, gain, accuracy: 1e-9)
    }

    func testOffGain1AndNoTransitionOutsideAnAlbum() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let first = await mixer.plays.first, calls = await mixer.calls, analyzed = await mixer.analyzed
        XCTAssertEqual(first?.gain, 1)
        XCTAssertFalse(calls.contains("scheduleTransition"))
        XCTAssertEqual(analyzed, [])
    }

    func testPlaysClosedAtTheStartOfTheTransitionNotSkip() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        let startedAt = clock.ms
        await nearEnd(190)

        clock.ms += 190_000
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        await settle()
        var closed = await plays.plays
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed.first?.trackId, "t1")
        XCTAssertEqual(closed.first?.startedAt, startedAt)
        XCTAssertEqual(closed.first?.listenedSec, 194)
        XCTAssertEqual(closed.first?.counted, true)
        XCTAssertEqual(closed.first?.skipped, false)
        // the outgoing track still plays: the queue has not moved yet
        var cur = await current()
        XCTAssertEqual(cur, "t1")
        var started = await plays.started.map(\.trackId)
        XCTAssertEqual(started, ["t1"])

        clock.ms += 3_000
        await mixer.set(pos: 2)
        await emit(.mid, "t2")
        await settle()
        cur = await current()
        let st = await state()
        XCTAssertEqual(cur, "t2")
        XCTAssertEqual(st.status, .playing)
        started = await plays.started.map(\.trackId)
        XCTAssertEqual(started, ["t1", "t2"])
        let t2Start = await plays.started.last?.startedAt
        XCTAssertEqual(t2Start, clock.ms)

        await emit(.done, "t2")
        await settle()
        // no other play closed, no play call: the new track came in with the transition
        closed = await plays.plays
        XCTAssertEqual(closed.count, 1)
        let playIds = await mixer.plays.map(\.id)
        XCTAssertEqual(playIds, ["t1"])

        // the new track ends by itself: full play, the queue moves once
        await mixer.set(pos: 200)
        await player.trackEnded("t2")
        await settle()
        closed = await plays.plays
        XCTAssertEqual(closed.map(\.trackId), ["t1", "t2"])
        cur = await current()
        XCTAssertEqual(cur, "t3")
    }

    func testDonePreloadsTheTrackAfterAndPreparesTheNextTransition() async {
        await analyzedSetUp()
        // short track: at the end of the transition the one after is already in the preload window
        await player.play([track("t1"), track("t2", 20), track("t3")], startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        await mixer.set(pos: 1)
        await emit(.mid, "t2")
        // between mid and done no third track in memory
        await player.tick()
        await settle()
        var loaded = await mixer.loaded
        XCTAssertFalse(loaded.contains("t3"))

        await emit(.done, "t2")
        await settle()
        loaded = await mixer.loaded
        XCTAssertTrue(loaded.contains("t3"))
        XCTAssertFalse(loaded.contains("t1"))
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t3")
    }

    func testNextDuringTheTransitionNoSoundLeft() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        await player.next()
        await settle()
        // the transition is cancelled and the new track starts at once from the start
        let calls = await mixer.calls
        let cancelAt = calls.lastIndex(of: "cancelTransition") ?? -1
        XCTAssertGreaterThan(cancelAt, -1)
        XCTAssertLessThan(cancelAt, calls.lastIndex(of: "play") ?? -1)
        let pend = await pending(), sounding = await mixer.sounding, last = await mixer.plays.last
        XCTAssertNil(pend)
        XCTAssertEqual(sounding, "t2")
        XCTAssertEqual(last?.id, "t2")
        let cur = await current()
        XCTAssertEqual(cur, "t2")
        // t1 closed at the start of the transition (not skip), once
        let closed = await plays.plays
        XCTAssertEqual(closed.map(\.trackId), ["t1"])
        XCTAssertEqual(closed.map(\.skipped), [false])
    }

    func testNextAfterMidSkipsTheIncomingTrackOnce() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        await mixer.set(pos: 1)
        await emit(.mid, "t2")
        await player.next()   // the engine closes the transition with `done`
        await settle()
        let cur = await current(), sounding = await mixer.sounding, pend = await pending()
        XCTAssertEqual(cur, "t3")
        XCTAssertEqual(sounding, "t3")
        XCTAssertNil(pend)
        let closed = await plays.plays.map(\.trackId), started = await plays.started.map(\.trackId)
        XCTAssertEqual(closed, ["t1", "t2"])
        XCTAssertEqual(started, ["t1", "t2", "t3"])
    }

    func testBackAndChoosingATrackCancelTheTransitionBeforeItStarts() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 1, context: Self.ctx)
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t3")
        var cancels = await mixer.cancels
        await mixer.set(pos: 1)
        await player.previous()
        await settle()
        var now = await mixer.cancels
        XCTAssertGreaterThan(now, cancels)
        let cur = await current()
        XCTAssertEqual(cur, "t1")

        await nearEnd()
        pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        cancels = await mixer.cancels
        await player.play(tracks("t3"), startAt: 0, context: Self.ctx)
        await settle()
        now = await mixer.cancels
        XCTAssertGreaterThan(now, cancels)
        pend = await pending()
        XCTAssertNil(pend)
        let sounding = await mixer.sounding
        XCTAssertEqual(sounding, "t3")
    }

    func testSettingChangedPlanRedone() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let scheduled = await mixer.transitions.count

        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 3))
        await settle()
        var count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled + 1)
        guard case let .crossfade(p)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertEqual(p.durationSec, 3)
        XCTAssertEqual(p.outStartSec, 197)
        XCTAssertEqual(p.inOffsetSec, 0)
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")

        // Off: no transition and no leveling
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 3))
        await settle()
        count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled + 1)
        pend = await pending()
        XCTAssertNil(pend)
        var gain = await mixer.trackGains.last
        XCTAssertEqual(gain, 1)

        // AutoMix again: the track's gain and the plan come back
        await player.setPlaybackSettings(PlaybackSettings(transition: .automix, fadeSec: 3))
        await settle()
        gain = await mixer.trackGains.last
        XCTAssertEqual(gain ?? 0, pow(10, 6.0 / 20), accuracy: 1e-9)
        pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
    }

    /// The events come through a queue: those of a transition replaced by a new plan toward the same track (its id is
    /// stale) must not move the new one.
    func testEventsOfAReplacedTransitionAreDropped() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let oldId = await mixer.transitionIds.last
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 3))
        await settle()
        let newId = await mixer.transitionIds.last
        XCTAssertNotNil(oldId)
        XCTAssertNotEqual(oldId, newId)
        for type: TransitionEvent.Kind in [.start, .mid, .done] {
            await player.transitionEvent(TransitionEvent(type, nextId: "t2", transitionId: oldId))
        }
        await settle()
        var cur = await current()
        var st = await state()
        XCTAssertEqual(cur, "t1")
        XCTAssertFalse(st.mixing)
        // the new transition's own events still work
        for type: TransitionEvent.Kind in [.start, .mid] {
            await player.transitionEvent(TransitionEvent(type, nextId: "t2", transitionId: newId))
        }
        await settle()
        cur = await current()
        st = await state()
        XCTAssertEqual(cur, "t2")
        XCTAssertTrue(st.mixing)
    }

    func testNextChangedPlanRedoneOrCancelled() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        // the new next is not loaded: no transition (it will start normally)
        await player.playNext([track("t9")])
        await settle()
        pend = await pending()
        XCTAssertNil(pend)
        await player.removeUpcoming(0)
        await settle()
        pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
    }

    func testRepeatOneNoPlan() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        await player.cycleRepeat()   // all
        await player.cycleRepeat()   // one
        await settle()
        let repeatMode = await state().queue.repeatMode
        XCTAssertEqual(repeatMode, .one)
        pend = await pending()
        XCTAssertNil(pend)
        let scheduled = await mixer.transitions.count
        await player.tick()
        await settle()
        let count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled)
        await player.trackEnded("t1")
        await settle()
        let playIds = await mixer.plays.map(\.id)
        XCTAssertEqual(playIds, ["t1", "t1"])
    }

    func testRepeatAllTransitionFromTheLastToTheFirstEvenInAnAlbum() async {
        await start(cached: ["t1": analysis(), "t2": analysis()])
        await player.play([track("t1", album: "a1"), track("t2", album: "a1")], startAt: 1, context: Self.albumCtx)
        await player.cycleRepeat()
        await nearEnd()
        let last = await lastPlan()
        XCTAssertEqual(last?.nextId, "t1")
        guard case .crossfade? = last?.plan else { return XCTFail("crossfade expected") }
    }

    func testAlbumInOrderGaplessScheduled() async {
        await start(cached: ["t1": analysis(loudness: -20, peak: 0.3), "t2": analysis(loudness: -8, peak: 0.9),
                             "t3": analysis(loudness: -14, peak: 0.4)])
        await player.play(["t1", "t2", "t3"].map { track($0, album: "a1") }, startAt: 0, context: Self.albumCtx)
        await nearEnd()
        // the run's first gain for all, never beyond the track's peak
        let runGain = pow(10, 6.0 / 20)
        let firstPlay = await mixer.plays.first
        XCTAssertEqual(firstPlay?.gain ?? 0, runGain, accuracy: 1e-9)
        let first = await lastPlan()
        XCTAssertEqual(first?.nextId, "t2")
        guard case let .gapless(g1)? = first?.plan else { return XCTFail("gapless expected") }
        XCTAssertEqual(g1.outGain, runGain, accuracy: 1e-9)
        XCTAssertEqual(g1.inGain, 1 / 0.9, accuracy: 1e-9)

        await emit(.start, "t2")
        await emit(.mid, "t2")
        await emit(.done, "t2")
        await settle()
        await nearEnd()
        let second = await lastPlan()
        XCTAssertEqual(second?.nextId, "t3")
        guard case let .gapless(g2)? = second?.plan else { return XCTFail("gapless expected") }
        XCTAssertEqual(g2.outGain, 1 / 0.9, accuracy: 1e-9)
        XCTAssertEqual(g2.inGain, runGain, accuracy: 1e-9)

        // with Off too the album stays gapless (without leveling)
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        let off = await lastPlan()?.plan
        XCTAssertEqual(off, .gapless(GaplessPlan(outGain: 1, inGain: 1)))
    }

    func testAlbumInOrderAfterADroppedTransitionTheNewTrackKeepsTheRunGain() async {
        await start(cached: ["t1": analysis(loudness: -20, peak: 0.3), "t2": analysis(loudness: -14, peak: 0.3)])
        await player.play(["t1", "t2"].map { track($0, album: "a1") }, startAt: 0, context: Self.albumCtx)
        await nearEnd()
        await mixer.dropTransition()
        await player.trackEnded("t1")
        await settle()
        let ids = await mixer.plays.map(\.id), second = await mixer.plays.last
        XCTAssertEqual(ids, ["t1", "t2"])
        XCTAssertEqual(second?.gain ?? 0, pow(10, 6.0 / 20), accuracy: 1e-9)
    }

    func testAlbumInOrderATrackWithoutAnalysisDoesNotGoBeyond1() async {
        // the run starts quiet (+6 dB); t2 is not analysed yet: unknown peak, no amplification
        await start(cached: ["t1": analysis(loudness: -20, peak: 0.3)])
        await player.play(["t1", "t2", "t3"].map { track($0, album: "a1") }, startAt: 0, context: Self.albumCtx)
        await settle()
        let first = await mixer.plays.first
        XCTAssertEqual(first?.gain ?? 0, pow(10, 6.0 / 20), accuracy: 1e-9)
        await player.next()
        await settle()
        let ids = await mixer.plays.map(\.id), second = await mixer.plays.last
        XCTAssertEqual(ids, ["t1", "t2"])
        XCTAssertEqual(second?.gain, 1)
    }

    func testNextBackChooseDuringACrossfadeTheTrackLeftDoesNotComeBackUp() async {
        await analyzedSetUp()
        func cancelOf(_ action: () async -> Void) async -> Bool? {
            let before = await mixer.cancelOptions.count
            await action()
            let options = await mixer.cancelOptions
            XCTAssertGreaterThan(options.count, before)
            return options.count > before ? options[before] : nil
        }
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        var restore = await cancelOf { await player.next() }
        XCTAssertEqual(restore, false)
        await settle()
        var cur = await current()
        XCTAssertEqual(cur, "t2")

        // back to another track (after mid): play follows here too
        await nearEnd()
        await emit(.start, "t3")
        await mixer.set(pos: 1)
        await emit(.mid, "t3")
        restore = await cancelOf { await player.previous() }
        XCTAssertEqual(restore, false)
        await settle()
        cur = await current()
        XCTAssertEqual(cur, "t2")

        // choosing a track
        await nearEnd()
        await emit(.start, "t3")
        restore = await cancelOf { await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx) }
        XCTAssertEqual(restore, false)
        await settle()

        // seek: the track stays and goes back to its gain
        await nearEnd()
        await emit(.start, "t2")
        restore = await cancelOf { await player.seek(to: 10) }
        XCTAssertEqual(restore, true)
    }

    func testEndedWithATransitionBelievedScheduledNormalAdvanceOnce() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        await mixer.dropTransition()   // the engine drops it by itself, without events
        await mixer.set(pos: 200)
        await player.trackEnded("t1")
        await settle()
        var cur = await current()
        XCTAssertEqual(cur, "t2")
        let ids = await mixer.plays.map(\.id)
        XCTAssertEqual(ids, ["t1", "t2"])
        var closed = await plays.plays.map(\.trackId)
        XCTAssertEqual(closed, ["t1"])
        let st = await state()
        XCTAssertEqual(st.status, .playing)
        // a late event of the dropped transition does not advance again
        await emit(.start, "t2")
        await emit(.mid, "t2")
        await settle()
        cur = await current()
        XCTAssertEqual(cur, "t2")
        closed = await plays.plays.map(\.trackId)
        XCTAssertEqual(closed, ["t1"])
        let started = await plays.started.map(\.trackId)
        XCTAssertEqual(started, ["t1", "t2"])
    }

    func testEndedAfterTheStartOfADroppedTransitionNoDoublePlay() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        await mixer.dropTransition()
        await mixer.set(pos: 200)
        await player.trackEnded("t1")
        await settle()
        let cur = await current(), ids = await mixer.plays.map(\.id), closed = await plays.plays.map(\.trackId)
        XCTAssertEqual(cur, "t2")
        XCTAssertEqual(ids, ["t1", "t2"])
        XCTAssertEqual(closed, ["t1"])
    }

    func testDoneInsideSeekNoDoubleSession() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        await mixer.set(pos: 1)
        await emit(.mid, "t2")
        await player.seek(to: 30)
        await settle()
        let pend = await pending(), seeks = await mixer.seeks, cur = await current()
        XCTAssertNil(pend)
        XCTAssertEqual(seeks, [30])
        XCTAssertEqual(cur, "t2")
        let pos = await mixer.pos
        XCTAssertEqual(pos, 30)
        let closed = await plays.plays.map(\.trackId), started = await plays.started.map(\.trackId)
        XCTAssertEqual(closed, ["t1"])
        XCTAssertEqual(started, ["t1", "t2"])
        let ids = await mixer.plays.map(\.id)
        XCTAssertEqual(ids, ["t1"])
    }

    func testSeekBeforeMidTheOutgoingTrackStaysThePlanIsRedone() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        let scheduled = await mixer.transitions.count
        await player.seek(to: 100)
        await settle()
        let cur = await current(), count = await mixer.transitions.count, pend = await pending()
        XCTAssertEqual(cur, "t1")
        XCTAssertEqual(count, scheduled + 1)
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        // t1 goes on: a new session after the one closed at the start of the transition
        let closed = await plays.plays.map(\.trackId), started = await plays.started.map(\.trackId)
        XCTAssertEqual(closed, ["t1"])
        XCTAssertEqual(started, ["t1", "t1"])
    }

    func testDoneInsidePauseBothStoppedQueueAdvancedOnce() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(completeOnPause: true)
        await mixer.set(pos: 196)
        await player.togglePlayPause()
        await settle()
        let st = await state(), sounding = await mixer.sounding
        XCTAssertEqual(st.status, .paused)
        XCTAssertEqual(st.queue.current?.id, "t2")
        XCTAssertNil(sounding)
        let closed = await plays.plays
        XCTAssertEqual(closed.map(\.trackId), ["t1"])
        XCTAssertEqual(closed.map(\.skipped), [false])
        let started = await plays.started.map(\.trackId)
        XCTAssertEqual(started, ["t1", "t2"])

        await player.togglePlayPause()
        let calls = await mixer.calls, sounding2 = await mixer.sounding, ids = await mixer.plays.map(\.id)
        XCTAssertEqual(calls.last, "resume")
        XCTAssertEqual(sounding2, "t2")
        XCTAssertEqual(ids, ["t1"])
    }

    func testPauseDuringATransitionThePlanStaysResumeWithoutANewPlay() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        let cancels = await mixer.cancels
        await player.togglePlayPause()
        await player.togglePlayPause()
        await settle()
        let now = await mixer.cancels, pend = await pending(), ids = await mixer.plays.map(\.id)
        XCTAssertEqual(now, cancels)
        XCTAssertEqual(pend?.nextId, "t2")
        XCTAssertEqual(ids, ["t1"])
        await emit(.mid, "t2")
        await settle()
        let cur = await current()
        XCTAssertEqual(cur, "t2")
    }

    func testQueueChangedWithTheTransitionBegunAtMidTheQueueWins() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        await player.removeUpcoming(0)   // t2 out: the next is t3
        await settle()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")   // a transition begun is not touched
        await emit(.mid, "t2")
        await settle()
        let cur = await current(), sounding = await mixer.sounding
        pend = await pending()
        XCTAssertEqual(cur, "t3")
        XCTAssertEqual(sounding, "t3")
        XCTAssertNil(pend)
    }

    func testWithoutAutoMixDepsNoTransitionAndNoGain() async {
        await start(automix: false)
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let calls = await mixer.calls, first = await mixer.plays
        XCTAssertFalse(calls.contains("scheduleTransition"))
        XCTAssertEqual(first, [.init(id: "t1", gain: nil)])
    }

    func testNewPlanAlreadyLateTheScheduledOneStays() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd(190)
        guard case let .crossfade(kept)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertEqual(kept.outStartSec, 199)
        let scheduled = await mixer.transitions.count
        // Crossfade of 12 s: it would start at 188, already past → the scheduled plan stays
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 12))
        await settle()
        var count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled)
        let pend = await pending()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        // Crossfade of 6 s: it starts at 194, in time → it replaces
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 6))
        await settle()
        count = await mixer.transitions.count
        XCTAssertEqual(count, scheduled + 1)
        guard case let .crossfade(p)? = await lastPlan()?.plan else { return XCTFail("crossfade expected") }
        XCTAssertEqual(p.outStartSec, 194)
        XCTAssertEqual(p.durationSec, 6)
    }

    func testNewPlanRefusedByTheEngineThePreviousIsScheduledAgain() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd(150)
        let before = await lastPlan()
        await mixer.set(scheduleFailures: 1)
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 3))
        await settle()
        let pend = await pending(), last = await lastPlan()
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        XCTAssertEqual(last?.nextId, before?.nextId)
        XCTAssertEqual(last?.plan, before?.plan)
    }

    func testWithLevelingOnCrossfadeTheNextIsPreloaded60sBeforeTheEnd() async {
        await analyzedSetUp()
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 6))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd(135)   // 65 s to the end
        var loaded = await mixer.loaded
        XCTAssertFalse(loaded.contains("t2"))
        await nearEnd(145)   // 55 s to the end
        loaded = await mixer.loaded
        XCTAssertTrue(loaded.contains("t2"))
        let pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")

        // Off: the 30 s threshold
        await start(settings: PlaybackSettings(transition: .off, fadeSec: 6))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd(145)
        loaded = await mixer.loaded
        XCTAssertFalse(loaded.contains("t2"))
        await nearEnd(171)
        loaded = await mixer.loaded
        XCTAssertTrue(loaded.contains("t2"))
    }

    func testTheCurrentTrackIsAnalysedRightAfterTheStart() async {
        await start()
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await settle()
        let analyzed = await mixer.analyzed, saved = await analyses.saved, loaded = await mixer.loaded
        XCTAssertEqual(analyzed, ["t1"])
        XCTAssertEqual(saved, ["t1"])
        XCTAssertFalse(loaded.contains("t2"))
    }

    func testOffOutsideAnAlbumTheAnalysisCacheIsNotRead() async {
        await start(settings: PlaybackSettings(transition: .off, fadeSec: 6))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        let reads = await analyses.reads, analyzed = await mixer.analyzed
        XCTAssertEqual(reads, [])
        XCTAssertEqual(analyzed, [])
    }

    func testUpcomingTransitionPreparingThenCrossfadeAlbumGaplessOffAndFadeNone() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await settle()
        var u = await state().upcomingTransition
        XCTAssertEqual(u, .preparing)   // next not loaded yet
        await nearEnd()
        u = await state().upcomingTransition
        XCTAssertEqual(u, .crossfade)
        // Crossfade and Off: no row
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 6))
        await settle()
        u = await state().upcomingTransition
        XCTAssertNil(u)
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        u = await state().upcomingTransition
        XCTAssertNil(u)
        // album in order with AutoMix: gapless
        await start(cached: ["t1": analysis(), "t2": analysis()])
        await player.play(["t1", "t2"].map { track($0, album: "a1") }, startAt: 0, context: Self.albumCtx)
        await nearEnd()
        u = await state().upcomingTransition
        XCTAssertEqual(u, .gapless)
    }

    // MARK: errors, settings during a transition, dropAutoplay, back after mid

    func testAnErrorInTheAnalysisQueueDoesNotBlockIt() async {
        await start()
        await mixer.set(failing: ["t1"])
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await settle()
        XCTAssertEqual(errors.count, 1)
        await mixer.set(failing: [])
        await nearEnd(150)
        let analyzed = await mixer.analyzed, pend = await pending()
        XCTAssertTrue(analyzed.contains("t2"))
        XCTAssertEqual(pend?.nextId, "t2")
    }

    func testSettingChangedDuringTheTransitionPlanIntactGainAfterDone() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        let cancels = await mixer.cancels, scheduled = await mixer.transitions.count, gains = await mixer.trackGains.count

        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        var c = await mixer.cancels, t = await mixer.transitions.count, g = await mixer.trackGains.count
        XCTAssertEqual(c, cancels)
        XCTAssertEqual(t, scheduled)
        XCTAssertEqual(g, gains)

        await emit(.mid, "t2")
        await player.setPlaybackSettings(PlaybackSettings(transition: .fade, fadeSec: 6))
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        c = await mixer.cancels
        g = await mixer.trackGains.count
        XCTAssertEqual(c, cancels)
        XCTAssertEqual(g, gains)

        // with the transition over the incoming track goes to gain 1 (Off)
        await emit(.done, "t2")
        await settle()
        let last = await mixer.trackGains.last, cur = await current()
        XCTAssertEqual(last, 1)
        XCTAssertEqual(cur, "t2")
    }

    func testSeekBetweenStartAndMidAfterASettingChangeGainUpdatedNoPlan() async {
        await analyzedSetUp(analysis(loudness: -20, peak: 0.3))
        await player.play(tracks("t1", "t2"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await mixer.set(pos: 194)
        await emit(.start, "t2")
        await player.setPlaybackSettings(PlaybackSettings(transition: .off, fadeSec: 6))
        await settle()
        let gains = await mixer.trackGains.count
        await player.seek(to: 50)
        await settle()
        let cur = await current(), g = await mixer.trackGains, pend = await pending()
        XCTAssertEqual(cur, "t1")
        XCTAssertEqual(g.count, gains + 1)
        XCTAssertEqual(g.last, 1)
        XCTAssertNil(pend)   // Off and no album: no transition
    }

    func testDropAutoplayDuringATransitionTheTrackDroppedDoesNotEnterOneEndPlayReopened() async {
        await start(cached: ["t1": analysis(), "t2": analysis()], extender: true)
        await player.play(tracks("t1"), startAt: 0, context: Self.ctx)
        await ext.answer(0, .success(QueueExtension(tracks: [track("t2")], autoplay: true)))
        await player.waitForExtension(1)
        let original = await state().queue.original.map(\.id)
        XCTAssertEqual(original, ["t1", "t2"])
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        await mixer.set(pos: 194)
        await emit(.start, "t2")

        await player.dropAutoplay()
        await settle()
        // the incoming track is freed: the engine cancels the transition, t1 goes on
        let releases = await mixer.releases, cur = await current()
        pend = await pending()
        XCTAssertTrue(releases.contains("t2"))
        XCTAssertNil(pend)
        XCTAssertEqual(cur, "t1")
        // the controller does not stay `started`: t1's play reopened (closed at `start`)
        var started = await plays.started.map(\.trackId), closed = await plays.plays.map(\.trackId)
        XCTAssertEqual(started, ["t1", "t1"])
        XCTAssertEqual(closed, ["t1"])

        await mixer.set(pos: 200)
        await player.trackEnded("t1")
        await settle()
        let ids = await mixer.plays.map(\.id)
        XCTAssertEqual(ids, ["t1"])
        // the part before the start of the transition and the one after: t1 twice (see reopenSession)
        closed = await plays.plays.map(\.trackId)
        started = await plays.started.map(\.trackId)
        XCTAssertEqual(closed, ["t1", "t1"])
    }

    func testDropAutoplayDuringATransitionThePreloadOfTheNewNextIsNotStuck() async {
        await start(cached: ["t1": analysis(), "t2": analysis(), "t3": analysis()], extender: true)
        await player.play(tracks("t1"), startAt: 0, context: Self.ctx)
        await ext.answer(0, .success(QueueExtension(tracks: [track("t2")], autoplay: true)))
        await player.waitForExtension(1)
        await nearEnd()
        var pend = await pending()
        XCTAssertEqual(pend?.nextId, "t2")
        await mixer.set(pos: 194)
        await emit(.start, "t2")

        await player.dropAutoplay()
        await player.addToQueue([track("t3")])
        await player.tick()
        await settle()
        // t3 is the new next: it loads and its transition is scheduled
        let loaded = await mixer.isLoaded("t3")
        pend = await pending()
        XCTAssertTrue(loaded)
        XCTAssertEqual(pend, .init(nextId: "t3", phase: .pending))
    }

    func testBackAfterMidBackToTheTrackLeftWithANewPlay() async {
        await analyzedSetUp()
        await player.play(tracks("t1", "t2", "t3"), startAt: 0, context: Self.ctx)
        await nearEnd()
        await emit(.start, "t2")
        await mixer.set(pos: 1)
        await emit(.mid, "t2")

        await player.previous()   // the engine closes the transition with `done`, then back from t2 (1 s) to t1
        await settle()

        // t2 is the next again (still loaded): a new plan, not begun
        let pend = await pending(), cur = await current(), sounding = await mixer.sounding
        XCTAssertEqual(pend, .init(nextId: "t2", phase: .pending))
        XCTAssertEqual(cur, "t1")
        XCTAssertEqual(sounding, "t1")
        let ids = await mixer.plays.map(\.id)
        XCTAssertEqual(ids, ["t1", "t1"])
        let closed = await plays.plays.map(\.trackId), started = await plays.started.map(\.trackId)
        XCTAssertEqual(closed, ["t1", "t2"])
        XCTAssertEqual(started, ["t1", "t2", "t1"])
    }
}

/// Errors reported by the analysis queue (SF FakeAutomix.errors).
final class ErrorLog: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [Error] = []
    func add(_ e: Error) { lock.withLock { errors.append(e) } }
    var count: Int { lock.withLock { errors.count } }
}
