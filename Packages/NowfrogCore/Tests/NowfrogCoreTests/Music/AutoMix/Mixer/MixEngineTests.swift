import XCTest
@testable import NowfrogCore

/// The engine's transitions on the real mixer graph (port of the DJ-execution blocks of SF `audioEngine.test.ts`:
/// "passaggi programmati", "passaggio DJ", "ritorno a velocita 1 e consegna", "uscita con l'eco", "trucchi da DJ").
/// SF's fake AudioContext recorded the automation events; here the graph's parameters are sampled on the clock, and
/// the clock moves by rendering.
final class MixEngineTests: XCTestCase {
    final class Harness {
        let sr: Double
        let graph: MixGraph
        let engine: MixEngine
        var events: [TransitionEvent] = []
        var ended: [String] = []
        var nowPlaying = 0

        init(sr: Double = 2000) {
            self.sr = sr
            graph = MixGraph(renderer: MixRenderer(sampleRate: sr))
            engine = MixEngine(graph: graph)
            engine.onTransition = { [unowned self] in self.events.append($0) }
            engine.onEnded = { [unowned self] in self.ended.append($0) }
            engine.onNowPlaying = { [unowned self] in self.nowPlaying += 1 }
        }

        var now: Double { graph.now }

        func track(_ id: String, _ sec: Double, _ fill: ((Int) -> (Float, Float))? = nil) {
            let n = Int(sec * sr)
            var l = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n)
            if let fill { for i in 0..<n { (l[i], r[i]) = fill(i) } }
            engine.addTrack(id, MixBuffer(left: l, right: r, sampleRate: sr))
        }

        /// Renders until the clock reaches `t`, draining the events after each small block.
        @discardableResult
        func advance(to t: Double, block: Int = 16) -> (left: [Float], right: [Float]) {
            var l: [Float] = [], r: [Float] = []
            while graph.now < t - 1e-9 {
                let n = max(1, min(block, Int(((t - graph.now) * sr).rounded(.up))))
                let out = graph.renderer.render(n)
                l += out.left
                r += out.right
                engine.drain()
            }
            return (l, r)
        }

        func advance(by d: Double) { advance(to: now + d) }

        /// Current track `id` playing from `at` (s).
        func playing(_ id: String, at: Double = 0) {
            XCTAssertTrue(engine.load(id))
            engine.seek(at)
            engine.play()
            advance(by: 0.1)
        }

        var types: [TransitionEvent.Kind] { events.map(\.type) }
    }

    private func djPlan(outStart: Double = 20, duration: Double = 16, inOffset: Double = 10, rate: Double = 1.04,
                        returnSec: Double = 16, swapAt: Double = 8, swap: Double = 0.5) -> DjTransitionPlan {
        DjTransitionPlan(outStartSec: outStart, durationSec: duration, inOffsetSec: inOffset, rate: rate, beatRatio: 1,
                         bars: 8, returnSec: returnSec, bassSwapAtSec: swapAt, bassSwapSec: swap, outGain: 1, inGain: 0.8,
                         outPeak: 0.5, inPeak: 0.5)
    }

    // MARK: crossfade and gapless

    func testCrossfadeEventsInOrderWithTheirIdAndEqualPowerGains() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        let plan = TransitionPlan.crossfade(CrossfadePlan(outStartSec: 22, durationSec: 4, inOffsetSec: 1, outGain: 1, inGain: 0.5))
        XCTAssertTrue(h.engine.scheduleTransition(id: 7, nextId: "b", plan: plan))
        let startAt = h.engine.currentVoice!.startedAtCtx + (22 - h.engine.currentVoice!.startOffset)
        let out = h.engine.currentVoice!.side!
        let inSide = h.engine.transitionNext!.side!
        XCTAssertEqual(inSide.source.startAt!, startAt, accuracy: 1e-9)
        XCTAssertEqual(inSide.source.offsetSec, 1, accuracy: 1e-9)
        XCTAssertEqual(out.gain.value(at: startAt + 2), cos(Double.pi / 4), accuracy: 1e-3)
        XCTAssertEqual(inSide.gain.value(at: startAt + 2), 0.5 * sin(Double.pi / 4), accuracy: 1e-3)
        h.advance(to: startAt + 1)
        XCTAssertEqual(h.types, [.start])
        XCTAssertEqual(h.engine.displayedTrackId, "a")
        h.advance(to: startAt + 2.1)
        XCTAssertEqual(h.types, [.start, .mid])
        XCTAssertEqual(h.engine.displayedTrackId, "b")
        XCTAssertEqual(h.engine.position, 1 + 2.1, accuracy: 0.02)
        h.advance(to: startAt + 4.1)
        XCTAssertEqual(h.types, [.start, .mid, .done])
        XCTAssertEqual(h.events.map(\.transitionId), [7, 7, 7])
        XCTAssertEqual(h.engine.currentTrackId, "b")
        XCTAssertFalse(h.graph.isConnected(out), "the outgoing source is gone")
        XCTAssertTrue(h.ended.isEmpty)
    }

    func testGaplessTheNextStartsAtTheEndOfTheBuffer() {
        let h = Harness()
        h.track("a", 30)
        h.track("b", 30)
        h.playing("a", at: 25)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .gapless(GaplessPlan(outGain: 1, inGain: 1))))
        let cur = h.engine.currentVoice!
        let end = cur.startedAtCtx + (30 - cur.startOffset)
        XCTAssertEqual(h.engine.transitionNext!.side!.source.startAt!, end, accuracy: 1e-9)
        h.advance(to: end + 0.3)
        XCTAssertEqual(h.types, [.start, .mid, .done])
        XCTAssertEqual(h.engine.currentTrackId, "b")
    }

    func testCancelBeforeTheStartTheNewSourceNeverSounds() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 10)
        let plan = TransitionPlan.crossfade(CrossfadePlan(outStartSec: 30, durationSec: 4, inOffsetSec: 0, outGain: 1, inGain: 1))
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: plan))
        let inSide = h.engine.transitionNext!.side!
        h.engine.cancelTransition()
        XCTAssertFalse(h.graph.isConnected(inSide))
        XCTAssertNil(h.engine.currentVoice?.side?.source.stopAt.flatMap { $0 < 50 ? $0 : nil }, "the stop at the end of the transition is moved past the buffer")
        h.advance(by: 1)
        XCTAssertTrue(h.events.isEmpty)
    }

    // MARK: DJ

    func testDjStretchedEntryRateReturnAndHandoff() throws {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        let plan = djPlan()
        XCTAssertTrue(h.engine.scheduleTransition(id: 3, nextId: "b", plan: .dj(plan)))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + (20 - cur.startOffset)
        let doneAt = startAt + 16
        let next = h.engine.transitionNext!
        let stretched = next.side!
        XCTAssertTrue(stretched.source.pitchCorrection)
        XCTAssertEqual(stretched.source.startAt!, startAt, accuracy: 1e-9)
        XCTAssertEqual(stretched.source.offsetSec, 10, accuracy: 1e-9, "no stretcher lag: the offset is the heard one")
        let rate = stretched.source.playbackRate
        XCTAssertEqual(rate.value(at: startAt), 1.04, accuracy: 1e-9)
        XCTAssertEqual(rate.value(at: doneAt), 1.04, accuracy: 1e-9)
        XCTAssertEqual(rate.value(at: doneAt + 8), 1.02, accuracy: 1e-9)
        let handoffAt = doneAt + 16 - AutoMixDjSchedule.handoffSec - AutoMixDjSchedule.handoffMarginSec
        XCTAssertEqual(stretched.source.stopAt!, handoffAt + AutoMixDjSchedule.handoffSec, accuracy: 1e-9)
        let handoff = try XCTUnwrap(next.handoff)
        XCTAssertFalse(handoff.side.source.pitchCorrection)
        XCTAssertEqual(handoff.side.source.startAt!, handoffAt, accuracy: 1e-9)
        let model = StretchModel(startAt: startAt, offsetSec: 10, points: [
            RatePoint(at: startAt, rate: 1.04), RatePoint(at: doneAt, rate: 1.04), RatePoint(at: doneAt + 16, rate: 1)])
        XCTAssertEqual(handoff.side.source.offsetSec, AutoMixTempo.heardPositionAt(model, handoffAt), accuracy: 1e-9)
        // gains: the stretched one fades out over the handoff, the plain one in
        XCTAssertEqual(stretched.gain.value(at: handoffAt), 0.8, accuracy: 1e-6)
        XCTAssertEqual(stretched.gain.value(at: handoffAt + 0.02), 0, accuracy: 1e-6)
        XCTAssertEqual(handoff.side.gain.value(at: handoffAt), 0, accuracy: 1e-6)
        XCTAssertEqual(handoff.side.gain.value(at: handoffAt + 0.02), 0.8, accuracy: 1e-6)
        // bass swap and sweeps
        XCTAssertEqual(stretched.bass.value(at: startAt + 1), -30, accuracy: 1e-9)
        XCTAssertEqual(stretched.bass.value(at: startAt + 8.5), 0, accuracy: 1e-9)
        XCTAssertEqual(cur.side!.bass.value(at: startAt + 1), 0, accuracy: 1e-9)
        XCTAssertEqual(cur.side!.bass.value(at: startAt + 8.5), -30, accuracy: 1e-9)
        XCTAssertEqual(cur.side!.hp.value(at: startAt + 4), 0, accuracy: 1e-9)
        XCTAssertEqual(cur.side!.hp.value(at: doneAt), 2200, accuracy: 1e-6)
        XCTAssertEqual(stretched.lp.value(at: startAt), 200, accuracy: 1e-9)
        XCTAssertEqual(stretched.lp.value(at: startAt + 8), h.graph.nyquist, accuracy: 1e-6)
        XCTAssertEqual(cur.side!.source.stopAt!, doneAt, accuracy: 1e-9)

        // position and speed follow the model
        h.advance(to: startAt + 10)
        XCTAssertEqual(h.types, [.start, .mid])
        XCTAssertEqual(h.engine.position, AutoMixTempo.heardPositionAt(model, h.now), accuracy: 1e-9)
        XCTAssertEqual(h.engine.rate, 1.04, accuracy: 1e-9)
        h.advance(to: doneAt + 0.5)
        XCTAssertEqual(h.types, [.start, .mid, .done])
        XCTAssertEqual(h.events.map(\.transitionId), [3, 3, 3])
        XCTAssertEqual(h.engine.position, AutoMixTempo.heardPositionAt(model, h.now), accuracy: 1e-9, "the retiring model until the handoff")
        XCTAssertLessThan(h.engine.rate, 1.04)
        XCTAssertGreaterThan(h.engine.rate, 1)
        let promoted = h.engine.currentVoice!
        XCTAssertTrue(promoted.side === handoff.side, "at `done` the handoff becomes the voice's source")
        h.advance(to: handoffAt + 0.5)
        XCTAssertEqual(h.engine.rate, 1)
        XCTAssertEqual(h.engine.position, handoff.offsetSec + (h.now - handoffAt), accuracy: 1e-9)
        XCTAssertFalse(h.graph.isConnected(stretched), "the stretched source retired")
        XCTAssertGreaterThan(h.nowPlaying, 0)
    }

    func testDjAtSpeedOneIsAPlainSourceWithoutHandoff() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan(rate: 1, returnSec: 0))))
        let next = h.engine.transitionNext!
        XCTAssertFalse(next.side!.source.pitchCorrection)
        XCTAssertNil(next.handoff)
    }

    func testPauseInTheOverlapBeatsAlignedOnResume() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + (20 - cur.startOffset)
        h.advance(to: startAt + 4)
        h.engine.pause()
        let outPos = cur.offset
        XCTAssertEqual(outPos, 24, accuracy: 0.01)
        h.advance(by: 3)   // paused: nothing moves
        h.engine.play()
        let next = h.engine.transitionNext!
        let elapsed = cur.startOffset - 20
        XCTAssertEqual(next.side!.source.startAt!, cur.startedAtCtx, accuracy: 1e-9, "both restart together")
        XCTAssertEqual(next.startOffset, 10 + 1.04 * elapsed, accuracy: 1e-9)
        // the stretched source enters with the short fade (2 · STRETCH_LAG_SEC)
        XCTAssertEqual(next.side!.gain.value(at: cur.startedAtCtx), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(next.side!.gain.value(at: cur.startedAtCtx + 0.2), 0.1)
        XCTAssertEqual(cur.side!.bass.value(at: cur.startedAtCtx + 4.6), -30, accuracy: 1e-9, "the swap resumes on time")
    }

    func testSeekBeforeMidKeepsTheOutgoingTrackWithItsFiltersAtRest() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + (20 - cur.startOffset)
        h.advance(to: startAt + 3)
        h.engine.cancelTransition()
        XCTAssertEqual(h.engine.currentTrackId, "a")
        let side = cur.side!
        XCTAssertEqual(side.bass.value(at: h.now + 0.1), 0, accuracy: 1e-9)
        XCTAssertEqual(side.hp.value(at: h.now + 0.1), 0, accuracy: 1e-9)
        XCTAssertEqual(side.gain.value(at: h.now + 0.1), 1, accuracy: 1e-9)
        h.advance(by: 20)
        XCTAssertEqual(h.types, [.start])
        h.engine.seek(5)
        XCTAssertEqual(h.engine.position, 5, accuracy: 1e-9)
    }

    func testCancelAfterMidTheIncomingStaysOpenAndTheHandoffStaysScheduled() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + (20 - cur.startOffset)
        h.advance(to: startAt + 9)
        h.engine.cancelTransition()
        XCTAssertEqual(h.types, [.start, .mid, .done])
        XCTAssertEqual(h.engine.currentTrackId, "b")
        let v = h.engine.currentVoice!
        XCTAssertNil(v.stretch, "the voice is not left stretched")
        XCTAssertNotNil(v.retiring)
        XCTAssertEqual(v.retiring!.side.lp.value(at: h.now + 0.1), h.graph.nyquist, accuracy: 1e-6)
        XCTAssertEqual(v.retiring!.side.bass.value(at: h.now + 0.1), 0, accuracy: 1e-9)
    }

    func testLateDjPlanAlignsLikeAResumeWithTheFadeIn() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 22)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let next = h.engine.transitionNext!
        let inStart = next.side!.source.startAt!
        let outPosAtStart = h.engine.currentVoice!.startOffset + (inStart - h.engine.currentVoice!.startedAtCtx)
        XCTAssertEqual(next.startOffset, 10 + 1.04 * (outPosAtStart - 20), accuracy: 1e-6)
        XCTAssertEqual(next.side!.gain.value(at: inStart), 0, accuracy: 1e-9)
    }

    func testStopDuringTheReturnNothingLeftAndTheHandoffNeverStarts() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let doneAt = cur.startedAtCtx + (20 - cur.startOffset) + 16
        h.advance(to: doneAt + 2)
        h.engine.stop()
        h.advance(by: 0.1)
        XCTAssertTrue(h.graph.sides.allSatisfy { $0.gain.value(at: h.now) == 0 } || h.graph.sides.isEmpty)
        h.advance(by: 2)
        XCTAssertTrue(h.graph.sides.isEmpty)
    }

    func testTransitionAfterADjEntryIsTimedFromTheHandoffAnchor() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.track("c", 60)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let doneAt = cur.startedAtCtx + (20 - cur.startOffset) + 16
        h.advance(to: doneAt + 0.2)
        let v = h.engine.currentVoice!
        XCTAssertEqual(v.id, "b")
        let handoffAt = v.startedAtCtx
        XCTAssertGreaterThan(handoffAt, h.now, "the anchor is the handoff's, before it starts")
        // a transition starting before the handoff is over is refused
        let early = TransitionPlan.crossfade(CrossfadePlan(outStartSec: v.startOffset, durationSec: 4, inOffsetSec: 0,
                                                          outGain: 1, inGain: 1))
        XCTAssertFalse(h.engine.scheduleTransition(nextId: "c", plan: early))
        let later = TransitionPlan.crossfade(CrossfadePlan(outStartSec: v.startOffset + 30, durationSec: 4, inOffsetSec: 0,
                                                          outGain: 1, inGain: 1))
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "c", plan: later))
        XCTAssertEqual(h.engine.transitionNext!.side!.source.startAt!, handoffAt + 30, accuracy: 1e-9)
    }

    func testSetTrackGainInsideTheHandoffFadeBothRampsEndTogether() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 120)
        h.playing("a", at: 18)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan())))
        let cur = h.engine.currentVoice!
        let doneAt = cur.startedAtCtx + (20 - cur.startOffset) + 16
        h.advance(to: doneAt + 0.2)
        let v = h.engine.currentVoice!
        let handoffAt = v.startedAtCtx
        h.advance(to: handoffAt + 0.01)
        h.engine.setTrackGain(0.5)
        let end = handoffAt + AutoMixDjSchedule.handoffSec
        XCTAssertEqual(v.side!.gain.value(at: end), 0.5, accuracy: 1e-9)
        XCTAssertEqual(v.retiring!.side.gain.value(at: end), 0, accuracy: 1e-9)
    }

    // MARK: echo

    func testEchoSendRisesTheTailOutlivesDoneThenGoes() throws {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        let echo = EchoOut(delaySec: 0.5, feedback: 0.55, send: 0.75)
        let plan = TransitionPlan.crossfade(CrossfadePlan(outStartSec: 22, durationSec: 4, inOffsetSec: 0, outGain: 1,
                                                         inGain: 1, echo: echo))
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: plan))
        let e = try XCTUnwrap(h.engine.transitionEcho)
        XCTAssertTrue(h.graph.isConnected(e))
        XCTAssertEqual(e.sourceId, h.engine.currentVoice!.side!.source.id)
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + 2
        XCTAssertEqual(e.send.value(at: startAt), 0, accuracy: 1e-9)
        XCTAssertEqual(e.send.value(at: startAt + 4), 0.75, accuracy: 1e-6)
        h.advance(to: startAt + 4.5)
        XCTAssertEqual(h.types.last, .done)
        XCTAssertTrue(h.engine.tailEcho === e, "the tail sounds over the incoming track")
        XCTAssertTrue(h.graph.isConnected(e))
        h.advance(to: startAt + 4 + AutoMixEcho.echoTailSec(echo) + 0.1)
        XCTAssertFalse(h.graph.isConnected(e))
        XCTAssertNil(h.engine.tailEcho)
    }

    func testCancelBeforeMidTheEchoFadesAndGoes() throws {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        let plan = TransitionPlan.crossfade(CrossfadePlan(outStartSec: 22, durationSec: 4, inOffsetSec: 0, outGain: 1,
                                                         inGain: 1, echo: EchoOut(delaySec: 0.5, feedback: 0.55, send: 0.75)))
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: plan))
        let e = try XCTUnwrap(h.engine.transitionEcho)
        h.advance(by: 2.5)
        h.engine.cancelTransition()
        XCTAssertEqual(e.ret.value(at: h.now + 0.03), 0, accuracy: 1e-9)
        h.advance(by: 1.1)
        XCTAssertFalse(h.graph.isConnected(e))
        XCTAssertEqual(h.engine.currentTrackId, "a")
    }

    // MARK: tricks

    private func trickPlan(_ trick: DjTrick, outStart: Double = 22, duration: Double = 4) -> TransitionPlan {
        .crossfade(CrossfadePlan(outStartSec: outStart, durationSec: duration, inOffsetSec: 0, outGain: 1, inGain: 1, trick: trick))
    }

    func testBrakeSlowsTheOutgoingSourceAndTheNewOneWaitsForTheAttack() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: trickPlan(.cut(kind: .brake, inAtSec: 1.6, beatSec: 0))))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + 2
        let rate = cur.side!.source.playbackRate
        XCTAssertEqual(rate.value(at: startAt), 1, accuracy: 1e-9)
        XCTAssertEqual(rate.value(at: startAt + 1.6), AutoMixTricks.brakeEndRate, accuracy: 1e-9)
        let inGain = h.engine.transitionNext!.side!.gain
        XCTAssertEqual(inGain.value(at: startAt + 1.4), 0, accuracy: 1e-9)
        XCTAssertEqual(inGain.value(at: startAt + 2), 1, accuracy: 1e-9)
        // cancelled halfway: the speed is back to 1 at once
        h.advance(to: startAt + 0.8)
        h.engine.cancelTransition()
        XCTAssertEqual(rate.value(at: h.now), 1, accuracy: 1e-9)
    }

    func testBeatRollSixteenRepeatsFromTheSamePointThenTheBusGoes() throws {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        let beat = 0.5
        let inAt = AutoMixTricks.trickLengthSec(.roll, beat)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: trickPlan(.cut(kind: .roll, inAtSec: inAt, beatSec: beat),
                                                                               duration: inAt + 1)))
        let bus = try XCTUnwrap(h.engine.transitionTrickBus)
        XCTAssertEqual(bus.shots.count, 16)
        XCTAssertTrue(bus.shots.allSatisfy { abs($0.source.offsetSec - 22) < 1e-9 })
        let startAt = h.engine.currentVoice!.startedAtCtx + 2
        XCTAssertEqual(bus.hp.value(at: startAt + inAt), AutoMixTricks.rollHpToHz, accuracy: 1e-6)
        h.advance(to: startAt + inAt + 0.3)
        XCTAssertFalse(h.graph.isConnected(bus))
    }

    func testBackspinPlaysAReversedCopyFasterAndFaster() throws {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: trickPlan(.cut(kind: .backspin, inAtSec: 1, beatSec: 0))))
        let bus = try XCTUnwrap(h.engine.transitionTrickBus)
        XCTAssertEqual(bus.shots.count, 1)
        let shot = bus.shots[0].source
        XCTAssertEqual(shot.buffer.duration, AutoMixTricks.backspinAudioSec, accuracy: 1e-3)
        let startAt = h.engine.currentVoice!.startedAtCtx + 2
        XCTAssertEqual(shot.playbackRate.value(at: startAt + 1), AutoMixTricks.backspinTopRate, accuracy: 1e-9)
    }

    func testRiserMovesTheOutgoingHighPassAndRestsItOnCancel() {
        let h = Harness()
        h.track("a", 60)
        h.track("b", 60)
        h.playing("a", at: 20)
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: trickPlan(.fade(kind: .riser), duration: 6)))
        let side = h.engine.currentVoice!.side!
        let startAt = h.engine.currentVoice!.startedAtCtx + 2
        XCTAssertEqual(side.hp.value(at: startAt + 6), AutoMixTricks.riserHpToHz, accuracy: 1e-6)
        h.advance(to: startAt + 2)
        XCTAssertGreaterThan(side.hp.value(at: h.now), 50)
        h.engine.cancelTransition()
        XCTAssertEqual(side.hp.value(at: h.now + 0.06), 0, accuracy: 1e-9)
    }

    // MARK: audible beat matching

    /// Outgoing clicks at 120 BPM on the left, incoming ones at ~115.4 BPM on the right: with the stretch the incoming
    /// clicks fall on the outgoing beats during the overlap.
    func testDjOverlapPutsTheIncomingBeatsOnTheOutgoingOnes() {
        let sr = 8000.0
        let h = Harness(sr: sr)
        let outBeat = 0.5, inBeat = 0.52
        func burst(_ i: Int, _ period: Double) -> Float {
            let t = Double(i) / sr
            let ph = t - (t / period).rounded(.down) * period
            return ph < 0.004 ? Float(sin(2 * Double.pi * 1000 * t)) * 0.8 : 0
        }
        h.track("a", 60) { i in (burst(i, outBeat), 0) }
        h.track("b", 90) { i in (0, burst(i, inBeat)) }
        h.playing("a", at: 17)
        let rate = inBeat / outBeat   // incoming beats per outgoing beat time
        XCTAssertTrue(h.engine.scheduleTransition(nextId: "b", plan: .dj(djPlan(outStart: 20, duration: 16,
                                                                                    inOffset: 10 * inBeat, rate: rate,
                                                                                    returnSec: 16))))
        let cur = h.engine.currentVoice!
        let startAt = cur.startedAtCtx + (20 - cur.startOffset)
        h.advance(to: startAt + 9)
        // after the low-pass has opened: incoming bursts every 0.5 s on the outgoing grid
        let from = h.now
        let out = h.advance(to: startAt + 15)
        var onsets: [Double] = []
        var last = -1.0
        for (i, v) in out.right.enumerated() where abs(v) > 0.05 {
            let t = from + Double(i) / sr
            if t - last > 0.2 { onsets.append(t) }
            last = t
        }
        XCTAssertGreaterThan(onsets.count, 8)
        for t in onsets {
            let phase = (t - startAt).truncatingRemainder(dividingBy: outBeat)
            let offGrid = min(phase, outBeat - phase)
            XCTAssertLessThan(offGrid, 0.012, "burst at \(t - startAt) s into the overlap")
        }
    }
}
