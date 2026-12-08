import Foundation

/// An automatable parameter (SF's Web Audio `AudioParam`): its timeline is a ParamAutomation on the mixer clock.
public final class MixParam {
    public var automation: ParamAutomation

    public init(_ value: Double) { automation = ParamAutomation(value) }

    /// Value at clock time `t` (Web Audio `value` read at currentTime).
    public func value(at t: Double) -> Double { automation.value(at: t) }

    public func setValueAtTime(_ v: Double, _ t: Double) { automation.set(v, at: t) }
    public func linearRampToValueAtTime(_ v: Double, _ t: Double) { automation.linearRamp(to: v, at: t) }
    /// Removes the events at `t` or later (SF always passes 0: everything).
    public func cancelScheduledValues(_ t: Double) { automation.cancel(from: t) }
}

/// A buffer source (SF `AudioBufferSourceNode`): plays `buffer` from `start(when, offset, duration)` until `stop` or
/// the end, at `playbackRate` (linear interpolation, the pitch follows) or, with `pitchCorrection`, stretched with the
/// pitch kept (WSOLA). `onEnded` runs on the main thread at most once (MixGraph.drain).
public final class MixSource {
    public let id: Int
    public let buffer: MixBuffer
    public let pitchCorrection: Bool
    public let playbackRate = MixParam(1)
    public private(set) var startAt: Double?
    public private(set) var offsetSec = 0.0
    public private(set) var durationSec: Double?
    public private(set) var stopAt: Double?
    public var onEnded: (() -> Void)?
    let dsp: SourceDSP

    init(id: Int, buffer: MixBuffer, pitchCorrection: Bool, sampleRate: Double) {
        self.id = id
        self.buffer = buffer
        self.pitchCorrection = pitchCorrection
        dsp = SourceDSP(stretch: pitchCorrection, sampleRate: sampleRate)
    }

    /// Starts at clock time `when` from `offset` (s of the buffer), for `duration` s of the buffer if given.
    public func start(_ when: Double, offset: Double = 0, duration: Double? = nil) {
        startAt = max(0, when)
        offsetSec = max(0, offset)
        durationSec = duration
    }

    /// Stops at clock time `when`; a later call replaces the earlier one (Web Audio).
    public func stop(_ when: Double) { stopAt = max(0, when) }

    func snap(_ sampleRate: Double) -> SourceSnap {
        let sr = buffer.sampleRate > 0 ? buffer.sampleRate : sampleRate
        let offsetFrames = offsetSec * sr
        let endFrame = durationSec.map { min(Double(buffer.frames), offsetFrames + max(0, $0) * sr) } ?? Double(buffer.frames)
        return SourceSnap(id: id, dsp: dsp, buffer: buffer, startAt: startAt ?? .infinity, offsetFrames: offsetFrames,
                          endFrame: endFrame, stopAt: stopAt ?? .infinity, rate: playbackRate.automation,
                          stretch: pitchCorrection)
    }
}

/// A source with its gain, bass filter and sweep filters (SF `Side`: source → gain → lowshelf → high-pass → low-pass →
/// output). At rest: lowshelf 0 dB, high-pass at SWEEP_HP_IDLE_HZ, low-pass at Nyquist (exact identity).
public final class MixSide {
    public let source: MixSource
    public let gain: MixParam
    /// Lowshelf gain (dB) at BASS_SHELF_HZ.
    public let bass = MixParam(0)
    /// Sweep high-pass and low-pass frequencies (Hz), Q = SWEEP_Q_DB.
    public let hp = MixParam(AutoMixDjSchedule.sweepHpIdleHz)
    public let lp: MixParam
    let dsp = StripDSP()

    init(source: MixSource, gain: Double, nyquist: Double) {
        self.source = source
        self.gain = MixParam(gain)
        lp = MixParam(nyquist)
    }
}

/// Echo of an outgoing source (SF `EchoChain`): source → send → high-pass → delay with feedback → return → output.
public final class MixEcho {
    /// Source tapped by the send (before its gain); nil once disconnected.
    public var sourceId: Int?
    public let send = MixParam(0)
    public let ret = MixParam(1)
    public let delaySec: Double
    public let feedback: Double
    public let highpassHz: Double
    let dsp: EchoDSP

    init(sourceId: Int, delaySec: Double, feedback: Double, highpassHz: Double, maxDelaySec: Double, sampleRate: Double) {
        self.sourceId = sourceId
        self.delaySec = delaySec
        self.feedback = feedback
        self.highpassHz = highpassHz
        dsp = EchoDSP(maxDelayFrames: Int((maxDelaySec * sampleRate).rounded(.up)))
    }
}

/// Bus of a trick's shots (SF TrickChain: shot sources with their envelopes → bus gain → high-pass → output).
public final class MixShotBus {
    public private(set) var shots: [(source: MixSource, envelope: MixParam)] = []
    public let gain: MixParam
    public let hp: MixParam
    /// Web Audio's default Q.
    public static let q = 1.0
    let dsp = StripDSP()

    init(gain: Double, hpHz: Double) {
        self.gain = MixParam(gain)
        hp = MixParam(hpHz)
    }

    public func add(_ source: MixSource, envelope: MixParam) { shots.append((source, envelope)) }
}

/// The mixer graph on the main thread (SF's AudioContext and its nodes, reduced to the shapes SF's engine builds):
/// sides, echoes, trick buses and clock markers. Changes are made on the nodes and published to the renderer with
/// `commit()`; `drain()` delivers the render thread's events (sources ended, markers passed).
public final class MixGraph {
    public let renderer: MixRenderer
    public let sampleRate: Double
    private var nextId = 0
    public private(set) var sides: [MixSide] = []
    public private(set) var echoes: [MixEcho] = []
    public private(set) var buses: [MixShotBus] = []
    private var markers: [Int: (at: Double, dsp: MarkerDSP, action: () -> Void)] = [:]

    public init(renderer: MixRenderer) {
        self.renderer = renderer
        sampleRate = renderer.sampleRate
    }

    /// Clock (s), SF `currentTime`.
    public var now: Double { renderer.currentTime }
    /// Nyquist (Hz): the low-pass fully open.
    public var nyquist: Double { sampleRate / 2 }

    private func newId() -> Int {
        nextId += 1
        return nextId
    }

    public func makeSource(_ buffer: MixBuffer, pitchCorrection: Bool = false) -> MixSource {
        MixSource(id: newId(), buffer: buffer, pitchCorrection: pitchCorrection, sampleRate: sampleRate)
    }

    public func makeSide(_ source: MixSource, gain: Double) -> MixSide {
        MixSide(source: source, gain: gain, nyquist: nyquist)
    }

    public func makeEcho(source: MixSource, delaySec: Double, feedback: Double, highpassHz: Double, maxDelaySec: Double) -> MixEcho {
        MixEcho(sourceId: source.id, delaySec: delaySec, feedback: feedback, highpassHz: highpassHz,
                maxDelaySec: maxDelaySec, sampleRate: sampleRate)
    }

    public func makeShotBus(gain: Double, hpHz: Double) -> MixShotBus { MixShotBus(gain: gain, hpHz: hpHz) }

    public func connect(_ side: MixSide) { if !sides.contains(where: { $0 === side }) { sides.append(side) } }
    public func disconnect(_ side: MixSide) { sides.removeAll { $0 === side } }
    public func isConnected(_ side: MixSide) -> Bool { sides.contains { $0 === side } }
    public func connect(_ echo: MixEcho) { if !echoes.contains(where: { $0 === echo }) { echoes.append(echo) } }
    public func disconnect(_ echo: MixEcho) { echoes.removeAll { $0 === echo } }
    public func isConnected(_ echo: MixEcho) -> Bool { echoes.contains { $0 === echo } }
    public func connect(_ bus: MixShotBus) { if !buses.contains(where: { $0 === bus }) { buses.append(bus) } }
    public func disconnect(_ bus: MixShotBus) { buses.removeAll { $0 === bus } }
    public func isConnected(_ bus: MixShotBus) -> Bool { buses.contains { $0 === bus } }

    /// Runs `action` on the main thread (drain) once the clock passes `at` (at once if it already has).
    @discardableResult
    public func addMarker(at: Double, _ action: @escaping () -> Void) -> Int {
        let id = newId()
        markers[id] = (at, MarkerDSP(), action)
        return id
    }

    public func removeMarker(_ id: Int) { markers[id] = nil }

    public var markerTimes: [Double] { markers.values.map(\.at).sorted() }

    /// Publishes the graph to the renderer.
    public func commit() {
        var s = MixSnapshot()
        s.sides = sides.map {
            SideSnap(source: $0.source.snap(sampleRate), dsp: $0.dsp, gain: $0.gain.automation, bassDb: $0.bass.automation,
                     hpHz: $0.hp.automation, lpHz: $0.lp.automation, sweepQ: AutoMixDjSchedule.sweepQDb)
        }
        s.echoes = echoes.map {
            EchoSnap(dsp: $0.dsp, sourceId: $0.sourceId, send: $0.send.automation, ret: $0.ret.automation,
                     hp: MixBiquad(.highpass, frequency: $0.highpassHz, q: 1, gainDb: 0, sampleRate: sampleRate),
                     delayFrames: Int(($0.delaySec * sampleRate).rounded()), feedback: Float($0.feedback))
        }
        s.buses = buses.map { bus in
            BusSnap(dsp: bus.dsp, shots: bus.shots.map { ShotSnap(source: $0.source.snap(sampleRate), envelope: $0.envelope.automation) },
                    gain: bus.gain.automation, hpHz: bus.hp.automation, q: MixShotBus.q)
        }
        s.markers = markers.map { (id: $0.key, at: $0.value.at, dsp: $0.value.dsp) }
        renderer.publish(s)
    }

    /// Delivers the render thread's events (main thread): `onEnded` of the connected sources, marker actions. Then
    /// commits whatever the handlers changed.
    public func drain() {
        let events = renderer.takeEvents()
        guard !events.isEmpty else { return }
        for e in events {
            switch e {
            case let .ended(id):
                guard let src = connectedSource(id), let handler = src.onEnded else { continue }
                src.onEnded = nil
                handler()
            case let .marker(id):
                guard let m = markers.removeValue(forKey: id) else { continue }
                m.action()
            }
        }
        commit()
    }

    private func connectedSource(_ id: Int) -> MixSource? {
        if let s = sides.first(where: { $0.source.id == id }) { return s.source }
        for bus in buses { if let s = bus.shots.first(where: { $0.source.id == id }) { return s.source } }
        return nil
    }
}
