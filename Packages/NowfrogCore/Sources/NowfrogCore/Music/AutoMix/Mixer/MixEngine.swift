import Foundation

/// The playback engine's logic (port of `SF/src/platform/audioEngine.ts` buildAudioEngine, minus download, decoding
/// and the lock screen): voices, transitions (gapless, crossfade, echo, DJ tricks, beat-matched DJ with stretch,
/// return to speed 1 and handoff), events. Everything is scheduled ahead on the mixer clock (MixGraph), exactly as SF
/// schedules it on Web Audio; the renderer plays it sample-accurately. Main thread only.
///
/// Differences from SF, by construction: no AudioContext suspend (the App keeps its engine running), no 16-slot native
/// marker queue (markers are placed at once, no horizon), no JS fallback timers (markers run on the same clock as the
/// audio), and the stretcher has no lag (it reads the decoded track at random: STRETCH_LAG_SEC is 0 for djTimes).
///
/// Shape of the API (the App's MixingOutput): `load` makes a track current, stopped at 0; `play` starts or resumes it
/// and arms the pending transition; `stop` halts everything but keeps the current track (as the App engine did).
public final class MixEngine {
    /// SF GAIN_RAMP_SEC, FADE_OUT_SEC, FADE_OUT_CLEANUP_MS, TRANSITION_DONE_SLACK_MS.
    public static let gainRampSec = 0.05
    public static let fadeOutSec = 0.03
    public static let fadeOutCleanupSec = 1.0
    public static let transitionDoneSlackSec = 0.25

    public let graph: MixGraph
    /// The current track ended by itself (not stopped, not taken over by a transition).
    public var onEnded: ((String) -> Void)?
    public var onTransition: ((TransitionEvent) -> Void)?
    /// The lock screen should be refreshed now (SF updateNowPlaying at `mid`, `done`, end of a handoff).
    public var onNowPlaying: (() -> Void)?

    private var tracks: [String: MixBuffer] = [:]
    private var trackOrder: [String] = []
    private(set) var current: Voice?
    private var transition: Transition?
    /// Echo tail of a closed transition, still sounding over the incoming track.
    private var echoTail: EchoChain?

    public init(graph: MixGraph) { self.graph = graph }

    private var now: Double { graph.now }

    // MARK: tracks

    /// Keeps a decoded track (replacing one with the same id). At most `maxTracks` stay: the oldest one not in use
    /// goes (the App engine had two decks).
    public func addTrack(_ id: String, _ buffer: MixBuffer, maxTracks: Int = 3) {
        tracks[id] = buffer
        trackOrder.removeAll { $0 == id }
        trackOrder.append(id)
        while trackOrder.count > maxTracks {
            let inUse = Set([id, current?.id, transition?.nextId, displayVoice?.id].compactMap { $0 })
            guard let victim = trackOrder.first(where: { !inUse.contains($0) }) else { break }
            tracks[victim] = nil
            trackOrder.removeAll { $0 == victim }
        }
    }

    public func hasTrack(_ id: String) -> Bool { tracks[id] != nil }
    public func buffer(_ id: String) -> MixBuffer? { tracks[id] }
    public func durationOf(_ id: String) -> Double? { tracks[id]?.duration }
    public var loadedTrackIds: [String] { trackOrder }

    // MARK: voices

    final class Voice {
        let id: String
        let buffer: MixBuffer
        /// Source + gain + bass filter + sweep filters; nil when not playing.
        var side: MixSide?
        /// Stretched source: the heard position follows this model.
        var stretch: StretchModel?
        /// Handoff scheduled while the voice's source is the stretched one (incoming track, until `done`).
        var handoff: (side: MixSide, at: Double, offsetSec: Double)?
        /// After `done` (handoff promoted): the stretched source fading out.
        var retiring: (side: MixSide, model: StretchModel)?
        /// Markers of the handoff (lock screen speed, fallback cleanup).
        var markers: [Int] = []
        var offset: Double
        var startedAtCtx = 0.0
        var startOffset = 0.0
        var gain: Double

        init(id: String, buffer: MixBuffer, offset: Double, gain: Double) {
            self.id = id; self.buffer = buffer; self.offset = offset; self.gain = gain
        }

        var source: MixSource? { side?.source }
    }

    enum ArmedSpan {
        case plain(TransitionSpan)
        case dj(DjSpan)

        var isDj: Bool { if case .dj = self { true } else { false } }
        var outStartSec: Double {
            switch self { case let .plain(s): s.outStartSec; case let .dj(s): s.outStartSec }
        }
        var durationSec: Double {
            switch self { case let .plain(s): s.durationSec; case let .dj(s): s.durationSec }
        }
        var isGapless: Bool { if case let .plain(s) = self { s.kind == .gapless } else { false } }
    }

    final class EchoChain {
        let echo: MixEcho
        var markers: [Int] = []
        init(_ e: MixEcho) { echo = e }
    }

    final class TrickChain {
        var bus: MixShotBus?
        let movesRate: Bool
        let movesSweep: Bool
        var markers: [Int] = []
        init(movesRate: Bool, movesSweep: Bool) { self.movesRate = movesRate; self.movesSweep = movesSweep }
    }

    enum Phase: Int { case pending = 0, start, mid }

    final class Transition {
        let tid: Int?
        let nextId: String
        let next: Voice
        let span: ArmedSpan
        var phase = Phase.pending
        var times: TransitionTimes?
        var markers: [Int] = []
        var nextEnded = false
        var echo: EchoChain?
        var trick: TrickChain?
        init(tid: Int?, nextId: String, next: Voice, span: ArmedSpan) {
            self.tid = tid; self.nextId = nextId; self.next = next; self.span = span
        }
    }

    private func heardModel(_ v: Voice, _ now: Double) -> StretchModel? {
        if let s = v.stretch { return s }
        if let r = v.retiring, now < v.startedAtCtx { return r.model }
        return nil
    }

    /// SF voicePosition.
    private func voicePosition(_ v: Voice) -> Double {
        guard v.side != nil else { return v.offset }
        let now = self.now
        let model = heardModel(v, now)
        if model == nil && now <= v.startedAtCtx { return v.startOffset }
        let pos = model.map { AutoMixTempo.heardPositionAt($0, now) } ?? v.startOffset + (now - v.startedAtCtx)
        return min(max(0, pos), v.buffer.duration)
    }

    /// SF voiceRate.
    private func voiceRate(_ v: Voice) -> Double {
        guard v.side != nil else { return 1 }
        let now = self.now
        return heardModel(v, now).map { AutoMixTempo.rateAt($0.points, now) } ?? 1
    }

    private var displayVoice: Voice? { transition?.phase == .mid ? transition?.next : current }

    // MARK: public state

    /// Position (s) of the displayed track (the incoming one from `mid`).
    public var position: Double { displayVoice.map(voicePosition) ?? 0 }
    public var duration: Double { displayVoice?.buffer.duration ?? 0 }
    /// Speed of the displayed track for the lock screen (DJ stretch, then 1).
    public var rate: Double { displayVoice.map(voiceRate) ?? 1 }
    public var displayedTrackId: String? { displayVoice?.id }
    public var currentTrackId: String? { current?.id }
    /// Something sounds or is about to (SF readSpectrum's check).
    public var isPlaying: Bool { current?.side != nil || transition?.next.side != nil }
    public var isCurrentPlaying: Bool { current?.side != nil }
    public var hasTransition: Bool { transition != nil }
    /// The scheduled transition has clock times (armed).
    public var transitionArmed: Bool { transition?.times != nil }

    // MARK: sides

    private func disposeSide(_ side: MixSide) {
        side.source.onEnded = nil
        graph.disconnect(side)
    }

    private func fadeSide(_ side: MixSide) {
        var cleaned = false
        let cleanup: () -> Void = { [weak self] in
            if cleaned { return }
            cleaned = true
            self?.disposeSide(side)
        }
        setParam(side.gain, 0, Self.fadeOutSec)
        side.source.onEnded = cleanup
        side.source.stop(now + Self.fadeOutSec)
        graph.addMarker(at: now + Self.fadeOutCleanupSec, cleanup)
    }

    private func removeMarkers(_ ids: [Int]) { for id in ids { graph.removeMarker(id) } }

    private func disposeHandoff(_ v: Voice) {
        let h = v.handoff, r = v.retiring
        v.handoff = nil
        v.retiring = nil
        removeMarkers(v.markers)
        v.markers = []
        if let h { disposeSide(h.side) }
        if let r { disposeSide(r.side) }
    }

    /// SF haltVoice.
    private func haltVoice(_ v: Voice) {
        if let side = v.side {
            v.offset = voicePosition(v)
            v.side = nil
            disposeSide(side)
        }
        v.stretch = nil
        disposeHandoff(v)
    }

    /// SF fadeOutVoice.
    private func fadeOutVoice(_ v: Voice) {
        let side = v.side, h = v.handoff, r = v.retiring
        if side != nil { v.offset = voicePosition(v) }
        let startedAt = v.startedAtCtx
        v.side = nil
        v.stretch = nil
        v.handoff = nil
        v.retiring = nil
        removeMarkers(v.markers)
        v.markers = []
        let now = self.now
        if let side {
            if now >= startedAt { fadeSide(side) } else { disposeSide(side) }
        }
        if let h {
            if now >= h.at { fadeSide(h.side) } else { disposeSide(h.side) }
        }
        if let r { fadeSide(r.side) }
    }

    private func handoffSides(_ v: Voice) -> (stretched: MixSide, normal: MixSide, at: Double)? {
        guard let main = v.side else { return nil }
        if let h = v.handoff { return (main, h.side, h.at) }
        if let r = v.retiring { return (r.side, main, v.startedAtCtx) }
        return nil
    }

    private func handoffFadeIn(_ p: MixParam, _ value: Double, _ at: Double) {
        p.cancelScheduledValues(0)
        p.setValueAtTime(0, now)
        p.setValueAtTime(0, max(0, at))
        p.linearRampToValueAtTime(value, max(0, at + AutoMixDjSchedule.handoffSec))
    }

    private func handoffFadeOut(_ p: MixParam, _ value: Double, _ at: Double) {
        p.setValueAtTime(value, max(0, at))
        p.linearRampToValueAtTime(0, max(0, at + AutoMixDjSchedule.handoffSec))
    }

    /// SF setVoiceGain.
    private func setVoiceGain(_ v: Voice, _ value: Double, _ rampSec: Double) {
        let now = self.now
        if let sides = handoffSides(v), now < sides.at + AutoMixDjSchedule.handoffSec {
            let p = sides.stretched.gain
            if now < sides.at {
                setParam(p, value, min(rampSec, sides.at - now))
                handoffFadeOut(p, value, sides.at)
                handoffFadeIn(sides.normal.gain, value, sides.at)
            } else {
                let left = sides.at + AutoMixDjSchedule.handoffSec - now
                setParam(p, 0, left)
                setParam(sides.normal.gain, value, left)
            }
            return
        }
        if let g = handoffSides(v)?.normal.gain ?? v.side?.gain { setParam(g, value, rampSec) }
    }

    private func startHandoff(_ v: Voice, _ at: Double, _ offsetSec: Double) {
        let side = startSide(v.buffer, max(0, at), min(max(0, offsetSec), v.buffer.duration), 0, nil)
        let src = side.source
        src.onEnded = { [weak self, weak v] in if let self, let v { self.handleSourceEnded(v, src) } }
        v.handoff = (side, at, offsetSec)
    }

    /// SF promoteHandoff.
    private func promoteHandoff(_ v: Voice) {
        guard let h = v.handoff, let main = v.side, let model = v.stretch else { return }
        let retiring = (side: main, model: model)
        v.handoff = nil
        v.retiring = retiring
        main.source.onEnded = { [weak self, weak v] in if let self, let v { self.dropRetiring(v, main) } }
        v.side = h.side
        v.stretch = nil
        v.startedAtCtx = h.at
        v.startOffset = h.offsetSec
        let settledAt = h.at + AutoMixDjSchedule.handoffSec
        v.markers.append(graph.addMarker(at: settledAt) { [weak self, weak v] in
            guard let self, let v, self.displayVoice === v, v.side != nil else { return }
            self.onNowPlaying?()
        })
        v.markers.append(graph.addMarker(at: settledAt + Self.fadeOutCleanupSec) { [weak self, weak v] in
            if let self, let v { self.dropRetiring(v, main) }
        })
    }

    private func dropRetiring(_ v: Voice, _ side: MixSide) {
        guard let r = v.retiring, r.side === side else { return }
        v.retiring = nil
        disposeSide(side)
    }

    /// SF startVoice.
    private func startVoice(_ v: Voice, _ when: Double, stretch: (model: StretchModel, sourceOffset: Double)? = nil) {
        if let old = v.side {
            v.side = nil
            disposeSide(old)
        }
        let offset = min(max(0, stretch?.sourceOffset ?? v.offset), v.buffer.duration)
        let startedAt = max(0, when)
        let rate = stretch.map { AutoMixTempo.rateAt($0.model.points, $0.model.startAt) }
        let side = startSide(v.buffer, startedAt, offset, v.gain, rate)
        let src = side.source
        src.onEnded = { [weak self, weak v] in if let self, let v { self.handleSourceEnded(v, src) } }
        v.side = side
        v.stretch = stretch?.model
        v.startOffset = stretch?.model.offsetSec ?? offset
        v.startedAtCtx = startedAt
    }

    /// SF startSide: source → gain → filters at rest → output; with `rate` a stretched source already at that speed.
    private func startSide(_ buffer: MixBuffer, _ when: Double, _ offset: Double, _ gain: Double, _ rate: Double?) -> MixSide {
        let src = graph.makeSource(buffer, pitchCorrection: rate != nil)
        if let rate { src.playbackRate.automation = ParamAutomation(rate) }
        let side = graph.makeSide(src, gain: gain)
        graph.connect(side)
        src.start(when, offset: offset)
        return side
    }

    private func startPlayback(_ cur: Voice) {
        startVoice(cur, now + AutoMixSchedule.startLeadSec)
        guard let tr = transition else { return }
        if !armTransition(tr) {
            if tr.phase == .mid { finishWithIncoming(tr) } else { abortTransition(tr) }
        }
    }

    // MARK: parameters

    /// SF setParam.
    private func setParam(_ p: MixParam, _ value: Double, _ rampSec: Double) {
        p.automation.rampFromCurrent(to: value, now: now, rampSec: rampSec)
    }

    /// SF applyCurve.
    private func applyCurve(_ p: MixParam, _ curve: [Float], _ startAt: Double, _ endAt: Double, rampIn: Bool = false) {
        let from = p.value(at: now)
        let now = self.now
        p.cancelScheduledValues(0)
        let rampEnd = min(now + Self.gainRampSec, startAt)
        if rampIn && rampEnd > now {
            p.setValueAtTime(from, now)
            p.linearRampToValueAtTime(Double(curve[0]), rampEnd)
        } else {
            p.setValueAtTime(Double(curve[0]), now)
        }
        if !(rampIn && rampEnd >= startAt) { p.setValueAtTime(Double(curve[0]), max(0, startAt)) }
        appendCurveRamps(p, curve, startAt, endAt)
    }

    private func appendCurveRamps(_ p: MixParam, _ curve: [Float], _ startAt: Double, _ endAt: Double) {
        let step = (endAt - startAt) / Double(curve.count - 1)
        for i in 1..<curve.count { p.linearRampToValueAtTime(Double(curve[i]), max(0, startAt + Double(i) * step)) }
    }

    /// SF applyOutCurve.
    private func applyOutCurve(_ cur: Voice, _ p: MixParam, _ curve: [Float], _ startAt: Double, _ endAt: Double) {
        if cur.retiring != nil && now < cur.startedAtCtx + AutoMixDjSchedule.handoffSec {
            setVoiceGain(cur, Double(curve[0]), Self.gainRampSec)
            p.setValueAtTime(Double(curve[0]), max(0, startAt))
            appendCurveRamps(p, curve, startAt, endAt)
            return
        }
        applyCurve(p, curve, startAt, endAt, rampIn: true)
    }

    /// SF applyCurveFadeIn.
    private func applyCurveFadeIn(_ p: MixParam, _ curve: [Float], _ startAt: Double, _ endAt: Double, _ fadeSec: Double) {
        let n = curve.count
        let step = (endAt - startAt) / Double(n - 1)
        let fadeEnd = min(startAt + fadeSec, endAt)
        let k = step > 0 ? (fadeEnd - startAt) / step : Double(n - 1)
        let i0 = min(n - 1, Int(k.rounded(.down)))
        let target = i0 >= n - 1 ? Double(curve[n - 1]) : Double(curve[i0]) + Double(curve[i0 + 1] - curve[i0]) * (k - Double(i0))
        p.cancelScheduledValues(0)
        p.setValueAtTime(0, now)
        p.setValueAtTime(0, max(0, startAt))
        p.linearRampToValueAtTime(target, max(0, fadeEnd))
        for i in 1..<n {
            let at = startAt + Double(i) * step
            if at > fadeEnd { p.linearRampToValueAtTime(Double(curve[i]), max(0, at)) }
        }
    }

    /// SF applyPoints.
    private func applyPoints(_ p: MixParam, _ points: [(at: Double, value: Double)], rampIn: Bool) {
        guard let first = points.first else { return }
        let from = p.value(at: now)
        let now = self.now
        p.cancelScheduledValues(0)
        let firstAt = max(0, first.at)
        let rampEnd = min(now + Self.gainRampSec, firstAt)
        if rampIn && rampEnd > now && from != first.value {
            p.setValueAtTime(from, now)
            p.linearRampToValueAtTime(first.value, rampEnd)
        } else {
            p.setValueAtTime(first.value, now)
        }
        if firstAt > rampEnd { p.setValueAtTime(first.value, firstAt) }
        for pt in points.dropFirst() { p.linearRampToValueAtTime(pt.value, max(0, pt.at)) }
    }

    /// SF idleSweep.
    private func idleSweep(_ side: MixSide, _ rampSec: Double, hold: Bool = false) {
        if hold {
            setParam(side.hp, side.hp.value(at: now), 0)
            setParam(side.lp, side.lp.value(at: now), 0)
            return
        }
        setParam(side.hp, AutoMixDjSchedule.sweepHpIdleHz, rampSec)
        setParam(side.lp, graph.nyquist, rampSec)
    }

    // MARK: source ended

    /// SF handleSourceEnded.
    private func handleSourceEnded(_ v: Voice, _ src: MixSource) {
        guard v.source === src else { return }
        if let tr = transition {
            if v === current && tr.times != nil {
                completeTransition(tr)
                return
            }
            if v === tr.next && v.handoff != nil {
                completeTransition(tr)
                if let r = v.retiring, r.side.source === src { dropRetiring(v, r.side) }
                return
            }
            if v === tr.next {
                if let side = v.side { disposeSide(side) }
                v.side = nil
                v.offset = v.buffer.duration
                disposeHandoff(v)
                tr.nextEnded = true
                return
            }
            if v === current && tr.phase == .mid {
                if let side = v.side { disposeSide(side) }
                v.side = nil
                v.offset = v.buffer.duration
                finishWithIncoming(tr)
                return
            }
            if v === current { dropTransition() }
        }
        guard current === v else { return }
        if let side = v.side { disposeSide(side) }
        v.side = nil
        v.offset = v.buffer.duration
        disposeHandoff(v)
        onEnded?(v.id)
    }

    // MARK: transitions

    private func disarm(_ tr: Transition) {
        removeMarkers(tr.markers)
        tr.markers = []
        tr.times = nil
    }

    private func addMarker(_ tr: Transition, _ at: Double) {
        tr.markers.append(graph.addMarker(at: max(0, at)) { [weak self] in self?.pollTransition() })
    }

    private func disposeEcho(_ e: EchoChain) {
        removeMarkers(e.markers)
        e.markers = []
        e.echo.sourceId = nil
        graph.disconnect(e.echo)
    }

    /// SF killEcho.
    private func killEcho(_ e: EchoChain?, fade: Bool) {
        guard let e else { return }
        if echoTail === e { echoTail = nil }
        removeMarkers(e.markers)
        e.markers = []
        if !fade {
            disposeEcho(e)
            return
        }
        setParam(e.echo.send, 0, Self.fadeOutSec)
        setParam(e.echo.ret, 0, Self.fadeOutSec)
        graph.addMarker(at: now + Self.fadeOutCleanupSec) { [weak self] in self?.disposeEcho(e) }
    }

    private func dropEcho(_ tr: Transition, fade: Bool) {
        let e = tr.echo
        tr.echo = nil
        killEcho(e, fade: fade)
        dropTrickShots(tr, fade: fade)
    }

    private func disposeTrickBus(_ bus: MixShotBus?, _ markers: [Int]) {
        removeMarkers(markers)
        guard let bus else { return }
        for s in bus.shots { s.source.onEnded = nil }
        graph.disconnect(bus)
    }

    /// SF dropTrickShots.
    private func dropTrickShots(_ tr: Transition, fade: Bool) {
        guard let t = tr.trick, t.bus != nil || !t.markers.isEmpty else { return }
        let bus = t.bus, markers = t.markers
        t.bus = nil
        t.markers = []
        guard fade, let bus else {
            disposeTrickBus(bus, markers)
            return
        }
        removeMarkers(markers)
        setParam(bus.gain, 0, Self.fadeOutSec)
        graph.addMarker(at: now + Self.fadeOutCleanupSec) { [weak self] in self?.disposeTrickBus(bus, []) }
    }

    /// SF armShots.
    private func armShots(_ chain: TrickChain, _ buffer: MixBuffer, _ shots: [TrickShot], _ shotHp: [TimedHz]?,
                          _ outGain: Double, _ startAt: Double) {
        guard !shots.isEmpty else { return }
        let bus = graph.makeShotBus(gain: outGain, hpHz: shotHp?.first?.hz ?? AutoMixDjSchedule.sweepHpIdleHz)
        graph.connect(bus)
        chain.bus = bus
        if let shotHp { applyPoints(bus.hp, shotHp.map { (startAt + $0.atSec, $0.hz) }, rampIn: false) }
        var endAt = startAt
        for shot in shots {
            let at = startAt + shot.atSec
            let src = graph.makeSource(shot.reverse ? buffer.reversedSegment(fromSec: shot.fromSec, lenSec: shot.lenSec) : buffer)
            let env = MixParam(0)
            if shot.rate.count > 1 { applyPoints(src.playbackRate, shot.rate.map { (at + $0.atSec, $0.value) }, rampIn: false) }
            applyPoints(env, shot.envelope.map { (at + $0.atSec, $0.value) }, rampIn: false)
            src.start(max(0, at), offset: shot.reverse ? 0 : max(0, shot.fromSec), duration: shot.lenSec)
            src.stop(max(0, at + shot.durationSec + 0.01))
            bus.add(src, envelope: env)
            endAt = max(endAt, at + shot.durationSec)
        }
        chain.markers.append(graph.addMarker(at: endAt + 0.1) { [weak self, weak chain] in
            guard let self, let chain else { return }
            let b = chain.bus
            chain.bus = nil
            let m = chain.markers
            chain.markers = []
            self.disposeTrickBus(b, m)
        })
    }

    /// SF armTrick.
    private func armTrick(_ tr: Transition, _ cur: Voice, _ next: Voice, _ span: TransitionSpan, _ trick: DjTrick,
                          _ times: TransitionTimes) -> Bool {
        guard let side = cur.side else { return false }
        let score = AutoMixTricks.trickScore(trick, outStartSec: span.outStartSec, durationSec: span.durationSec,
                                             outGain: span.outGain, inGain: span.inGain, openHz: graph.nyquist,
                                             points: AutoMixSchedule.curvePoints)
        let chain = TrickChain(movesRate: score.outRate != nil, movesSweep: score.outHp != nil || score.outLp != nil)
        armShots(chain, cur.buffer, score.shots, score.shotHp, span.outGain, times.startAt)
        tr.trick = chain
        let startAt = times.startAt, doneAt = times.doneAt
        applyOutCurve(cur, side.gain, score.outGain, startAt, doneAt)
        if let g = next.side?.gain { applyCurve(g, score.inGain, startAt, doneAt) }
        if let outRate = score.outRate {
            applyPoints(side.source.playbackRate, outRate.map { (startAt + $0.atSec, $0.value) }, rampIn: false)
        }
        if let hp = score.outHp { applyPoints(side.hp, hp.map { (startAt + $0.atSec, $0.hz) }, rampIn: true) }
        if let lp = score.outLp { applyPoints(side.lp, lp.map { (startAt + $0.atSec, $0.hz) }, rampIn: true) }
        return true
    }

    /// SF restoreTrickSource.
    private func restoreTrickSource(_ tr: Transition, _ cur: Voice, started: Bool, hold: Bool) {
        guard let t = tr.trick else { return }
        tr.trick = nil
        if t.movesRate, let src = cur.source {
            let r = src.playbackRate
            setParam(r, hold ? r.value(at: now) : 1, 0)
        }
        if t.movesSweep, let side = cur.side { idleSweep(side, started ? Self.gainRampSec : 0, hold: hold) }
    }

    /// SF armEcho.
    private func armEcho(_ tr: Transition, _ src: MixSource, _ spec: EchoOut, _ outGain: Double, _ times: TransitionTimes) {
        dropEcho(tr, fade: false)
        let echo = graph.makeEcho(source: src, delaySec: spec.delaySec, feedback: spec.feedback,
                                  highpassHz: AutoMixEcho.highpassHz, maxDelaySec: AutoMixEcho.maxDelayNodeSec)
        applyCurve(echo.send, AutoMixEcho.echoSendCurve(spec, outGain: outGain, from: times.rampFrom, points: AutoMixSchedule.curvePoints),
                   times.inStartAt, times.doneAt)
        graph.connect(echo)
        let chain = EchoChain(echo)
        tr.echo = chain
        let endAt = times.doneAt + AutoMixEcho.echoTailSec(spec)
        chain.markers.append(graph.addMarker(at: endAt) { [weak self, weak tr] in
            guard let self else { return }
            self.killEcho(chain, fade: false)
            if let tr, tr.echo === chain { tr.echo = nil }
        })
    }

    /// SF armTransition; false = it could not be armed (SF: a native error).
    @discardableResult
    private func armTransition(_ tr: Transition) -> Bool {
        guard let cur = current, let curSide = cur.side else { return true }
        disarm(tr)
        let anchor: SourceAnchor
        if case let .dj(span) = tr.span {
            anchor = djAnchor(cur, span, now)
        } else {
            anchor = SourceAnchor(ctxTime: cur.startedAtCtx, offsetSec: cur.startOffset)
        }
        if !tr.span.isGapless && anchor.offsetSec >= tr.span.outStartSec + tr.span.durationSec {
            if tr.phase == .mid { finishWithIncoming(tr) } else { dropTransition() }
            return true
        }
        let next = tr.next
        let times: TransitionTimes
        switch tr.span {
        case let .dj(span):
            next.gain = span.inGain
            guard let t = armDj(tr, cur, curSide, span, anchor) else { return false }
            times = t
        case let .plain(span):
            next.gain = span.inGain
            times = AutoMixSchedule.transitionTimes(span, anchor)
            tr.times = times
            next.offset = times.inOffsetSec
            startVoice(next, times.inStartAt)
            if span.kind == .crossfade {
                dropTrickShots(tr, fade: false)
                tr.trick = nil
                var tricked = false
                if let trick = span.trick, times.rampFrom == 0 { tricked = armTrick(tr, cur, next, span, trick, times) }
                if !tricked {
                    applyOutCurve(cur, curSide.gain, AutoMixSchedule.equalPowerCurve(.out, span.outGain, from: times.rampFrom),
                                  times.inStartAt, times.doneAt)
                    if let g = next.side?.gain {
                        applyCurve(g, AutoMixSchedule.equalPowerCurve(.in, span.inGain, from: times.rampFrom), times.inStartAt, times.doneAt)
                    }
                }
                if let echo = span.echo { armEcho(tr, curSide.source, echo, span.outGain, times) }
                curSide.source.stop(max(0, times.doneAt))
            } else {
                setVoiceGain(cur, span.outGain, Self.gainRampSec)
            }
        }
        if tr.phase == .pending { addMarker(tr, times.startAt) }
        if tr.phase != .mid { addMarker(tr, times.midAt) }
        addMarker(tr, times.doneAt + Self.transitionDoneSlackSec)
        return true
    }

    /// SF djAnchor.
    private func djAnchor(_ cur: Voice, _ span: DjSpan, _ now: Double) -> SourceAnchor {
        let earliest = max(cur.startedAtCtx, now + AutoMixSchedule.startLeadSec)
        if cur.startedAtCtx + (span.outStartSec - cur.startOffset) >= earliest {
            return SourceAnchor(ctxTime: cur.startedAtCtx, offsetSec: cur.startOffset)
        }
        return SourceAnchor(ctxTime: earliest, offsetSec: cur.startOffset + (earliest - cur.startedAtCtx))
    }

    /// SF armDj (stretch without lag: see the type's doc).
    private func armDj(_ tr: Transition, _ cur: Voice, _ curSide: MixSide, _ span: DjSpan, _ anchor: SourceAnchor) -> TransitionTimes? {
        guard let times = try? AutoMixDjSchedule.djTimes(span, anchor, lagSec: 0) else { return nil }
        tr.times = times.transitionTimes
        let next = tr.next
        next.offset = times.inOffsetSec
        let inStartAt = times.inStartAt, doneAt = times.doneAt, rampFrom = times.rampFrom
        if times.stretched, let handoffAt = times.handoffAt {
            startHandoff(next, handoffAt, times.handoffOffsetSec)
            startVoice(next, inStartAt, stretch: (times.inModel, times.inSourceOffsetSec))
            if let rate = next.source?.playbackRate {
                rate.setValueAtTime(span.rate, max(0, doneAt))
                rate.linearRampToValueAtTime(1, max(0, doneAt + span.returnSec))
            }
            next.source?.stop(max(0, handoffAt + AutoMixDjSchedule.handoffSec))
        } else {
            startVoice(next, inStartAt)
        }
        let curves = AutoMixDjSchedule.djGainCurves(span, rampFrom)
        applyOutCurve(cur, curSide.gain, curves.out, inStartAt, doneAt)
        if let nextSide = next.side {
            if times.stretched && rampFrom > 0 {
                applyCurveFadeIn(nextSide.gain, curves.in, inStartAt, doneAt, 2 * AutoMixTempo.stretchLagSec)
            } else {
                applyCurve(nextSide.gain, curves.in, inStartAt, doneAt)
            }
            if let h = next.handoff {
                handoffFadeOut(nextSide.gain, next.gain, h.at)
                handoffFadeIn(h.side.gain, next.gain, h.at)
            }
        }
        applyPoints(curSide.bass, AutoMixDjSchedule.djBassPoints(times, .out).map { ($0.at, $0.db) }, rampIn: true)
        if let s = next.side { applyPoints(s.bass, AutoMixDjSchedule.djBassPoints(times, .in).map { ($0.at, $0.db) }, rampIn: false) }
        let open = graph.nyquist
        applyPoints(curSide.hp, AutoMixDjSchedule.djSweepPoints(times, .out, open).map { ($0.at, $0.hz) }, rampIn: true)
        if let s = next.side { applyPoints(s.lp, AutoMixDjSchedule.djSweepPoints(times, .in, open).map { ($0.at, $0.hz) }, rampIn: false) }
        curSide.source.stop(max(0, doneAt))
        return times.transitionTimes
    }

    private func emit(_ type: TransitionEvent.Kind, _ tr: Transition) {
        onTransition?(TransitionEvent(type, nextId: tr.nextId, transitionId: tr.tid))
    }

    /// SF advanceTransition.
    private func advanceTransition(_ tr: Transition, to target: Phase) {
        var reached = tr.phase.rawValue
        while reached < target.rawValue {
            guard transition === tr else { return }
            reached += 1
            let p = Phase(rawValue: reached)!
            tr.phase = p
            if p == .mid { onNowPlaying?() }
            emit(p == .start ? .start : .mid, tr)
        }
    }

    /// SF pollTransition.
    public func pollTransition() {
        guard let tr = transition, let times = tr.times else { return }
        switch AutoMixSchedule.phaseAt(times, now) {
        case .done: completeTransition(tr)
        case .mid: advanceTransition(tr, to: .mid)
        case .start: advanceTransition(tr, to: .start)
        case .pending: break
        }
    }

    /// SF completeTransition.
    private func completeTransition(_ tr: Transition, restoreGain: Bool = true) {
        guard transition === tr else { return }
        advanceTransition(tr, to: .mid)
        guard transition === tr else { return }
        let early = tr.times.map { now < $0.doneAt } ?? false
        disarm(tr)
        transition = nil
        if early {
            dropEcho(tr, fade: true)
        } else if let e = tr.echo {
            killEcho(echoTail, fade: true)
            echoTail = e
            tr.echo = nil
        }
        if !early { dropTrickShots(tr, fade: false) }
        tr.trick = nil
        let out = current
        let next = tr.next
        if let out {
            if early { fadeOutVoice(out) } else { haltVoice(out) }
        }
        current = next
        if early, let side = next.side {
            if restoreGain { setVoiceGain(next, next.gain, Self.gainRampSec) } else { setVoiceGain(next, side.gain.value(at: now), 0) }
        }
        if early, tr.span.isDj, let side = next.side {
            if restoreGain { setParam(side.bass, 0, Self.gainRampSec) } else { setParam(side.bass, side.bass.value(at: now), 0) }
            idleSweep(side, Self.gainRampSec, hold: !restoreGain)
        }
        promoteHandoff(next)
        emit(.done, tr)
        guard current === next else { return }
        if tr.nextEnded {
            onEnded?(next.id)
        } else {
            onNowPlaying?()
        }
    }

    /// SF abortTransition.
    private func abortTransition(_ tr: Transition, restoreGain: Bool = true) {
        guard transition === tr else { return }
        let times = tr.times
        disarm(tr)
        transition = nil
        fadeOutVoice(tr.next)
        dropEcho(tr, fade: true)
        guard let times, let cur = current, let side = cur.side else { return }
        let now = self.now
        let started = now >= times.startAt
        let handoffPending = cur.retiring != nil && now < cur.startedAtCtx + AutoMixDjSchedule.handoffSec
        if restoreGain || handoffPending {
            setVoiceGain(cur, cur.gain, started || handoffPending ? Self.gainRampSec : 0)
        } else {
            setParam(side.gain, side.gain.value(at: now), 0)
        }
        if tr.span.isDj {
            if restoreGain { setParam(side.bass, 0, started ? Self.gainRampSec : 0) } else { setParam(side.bass, side.bass.value(at: now), 0) }
            idleSweep(side, started ? Self.gainRampSec : 0, hold: !restoreGain)
        }
        restoreTrickSource(tr, cur, started: started, hold: !restoreGain)
        if !tr.span.isGapless {
            let naturalEnd = cur.startedAtCtx + (cur.buffer.duration - cur.startOffset)
            side.source.stop(max(0, naturalEnd + 1))
        }
    }

    /// SF dropTransition.
    private func dropTransition() {
        guard let tr = transition else { return }
        disarm(tr)
        transition = nil
        fadeOutVoice(tr.next)
        dropEcho(tr, fade: true)
    }

    /// SF finishWithIncoming.
    private func finishWithIncoming(_ tr: Transition) {
        guard transition === tr else { return }
        let next = tr.next
        if next.side != nil {
            setVoiceGain(next, next.gain, Self.gainRampSec)
        } else if !tr.nextEnded {
            startVoice(next, now + AutoMixSchedule.startLeadSec)
        }
        completeTransition(tr)
    }

    private func cancelKeepingDisplayed(restoreGain: Bool = true) {
        guard let tr = transition else { return }
        if tr.phase == .mid { completeTransition(tr, restoreGain: restoreGain) } else { abortTransition(tr, restoreGain: restoreGain) }
    }

    // MARK: API

    /// Makes a loaded track the current one, stopped at 0 (whatever sounded stops). False if it is not loaded.
    @discardableResult
    public func load(_ trackId: String) -> Bool {
        defer { graph.commit() }
        guard let buffer = tracks[trackId] else { return false }
        dropTransition()
        killEcho(echoTail, fade: true)
        if let cur = current { haltVoice(cur) }
        current = Voice(id: trackId, buffer: buffer, offset: 0, gain: 1)
        return true
    }

    /// Starts (or resumes) the current track where it stands, and arms the pending transition (SF resume).
    public func play() {
        defer { graph.commit() }
        guard let cur = current, cur.side == nil else { return }
        startPlayback(cur)
    }

    /// SF pause.
    public func pause() {
        defer { graph.commit() }
        if let tr = transition, let times = tr.times, now >= times.doneAt { completeTransition(tr) }
        guard let cur = current else { return }
        haltVoice(cur)
        if let tr = transition {
            haltVoice(tr.next)
            dropEcho(tr, fade: false)
            disarm(tr)
        }
        killEcho(echoTail, fade: false)
    }

    /// SF stop, keeping the current track (halted where it was).
    public func stop() {
        defer { graph.commit() }
        dropTransition()
        killEcho(echoTail, fade: true)
        if let cur = current { haltVoice(cur) }
    }

    /// SF seek (the target stays 50 ms before the end, so a seek to the end does not end the track at once).
    public func seek(_ sec: Double) {
        defer { graph.commit() }
        guard sec.isFinite else { return }
        cancelKeepingDisplayed()
        killEcho(echoTail, fade: true)
        guard let cur = current else { return }
        let target = min(max(0, sec), max(0, cur.buffer.duration - 0.05))
        if cur.side != nil {
            haltVoice(cur)
            cur.offset = target
            startPlayback(cur)
        } else {
            cur.offset = target
        }
    }

    /// SF release.
    public func release(_ trackId: String) {
        defer { graph.commit() }
        let tr = transition
        if let tr, tr.phase == .mid, current?.id == trackId, tr.nextId != trackId {
            // the outgoing track after `mid` finishes its fade: its voice keeps the buffer until `done`
        } else if let tr, tr.nextId == trackId, tr.phase != .mid, current?.id != trackId {
            abortTransition(tr)
        } else if current?.id == trackId || displayVoice?.id == trackId {
            dropTransition()
            killEcho(echoTail, fade: true)
            if let cur = current { haltVoice(cur) }
            current = nil
        }
        tracks[trackId] = nil
        trackOrder.removeAll { $0 == trackId }
    }

    /// SF setTrackGain.
    public func setTrackGain(_ gain: Double) {
        defer { graph.commit() }
        guard let cur = current, gain.isFinite, gain >= 0 else { return }
        cur.gain = gain
        if transition?.times != nil { return }
        setVoiceGain(cur, gain, Self.gainRampSec)
    }

    /// SF scheduleTransition; `id` is stamped on the events (the controller drops stale ones).
    public func scheduleTransition(id: Int? = nil, nextId: String, plan: TransitionPlan) -> Bool {
        defer { graph.commit() }
        if let existing = transition {
            let begun = existing.phase != .pending || (existing.times.map { now >= $0.startAt } ?? false)
            if begun { return false }
            abortTransition(existing)
        }
        guard let cur = current, let loaded = tracks[nextId] else { return false }
        if cur.stretch != nil { return false }
        let position = voicePosition(cur) + (cur.side != nil ? AutoMixSchedule.startLeadSec : 0)
        let span: ArmedSpan
        if case let .dj(p) = plan {
            guard let dj = AutoMixDjSchedule.normalizeDj(p, position, cur.buffer.duration, loaded.duration) else { return false }
            span = .dj(dj)
        } else {
            guard let s = AutoMixSchedule.normalizeTransition(plan, position, cur.buffer.duration, loaded.duration) else { return false }
            span = .plain(s)
        }
        if cur.retiring != nil && now < cur.startedAtCtx + AutoMixDjSchedule.handoffSec && !span.isGapless
            && span.outStartSec < cur.startOffset + AutoMixDjSchedule.handoffSec {
            return false
        }
        let (outGain, inGain, inOffset): (Double, Double, Double) = switch span {
        case let .plain(s): (s.outGain, s.inGain, s.inOffsetSec)
        case let .dj(s): (s.outGain, s.inGain, s.inOffsetSec)
        }
        cur.gain = outGain
        let tr = Transition(tid: id, nextId: nextId, next: Voice(id: nextId, buffer: loaded, offset: inOffset, gain: inGain), span: span)
        transition = tr
        if cur.side != nil && !armTransition(tr) {
            if transition === tr { abortTransition(tr) }
            return false
        }
        return transition === tr
    }

    /// SF cancelTransition.
    public func cancelTransition(restoreGain: Bool = true) {
        defer { graph.commit() }
        cancelKeepingDisplayed(restoreGain: restoreGain)
    }

    /// Delivers the renderer's events (main thread).
    public func drain() { graph.drain() }

    // MARK: test hooks

    var currentVoice: Voice? { current }
    var transitionNext: Voice? { transition?.next }
    var transitionEcho: MixEcho? { transition?.echo?.echo }
    var tailEcho: MixEcho? { echoTail?.echo }
    var transitionTrickBus: MixShotBus? { transition?.trick?.bus }
}
