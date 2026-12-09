import Foundation

// The render side of the mixer: what the audio thread reads (an immutable snapshot of the graph, published by
// MixGraph.commit) and the state it keeps between blocks (DSP objects created with the nodes on the main thread and
// touched afterwards only by the render thread).

/// What the render thread reports to the main thread.
public enum MixRenderEvent: Equatable, Sendable {
    /// A source stopped (its stop time or the end of its buffer): Web Audio `ended`.
    case ended(sourceId: Int)
    /// The clock passed a marker.
    case marker(id: Int)
}

/// Render state of a source.
final class SourceDSP: @unchecked Sendable {
    var started = false
    var finished = false
    /// Read position (frames, fractional); with the stretch the speed integral α.
    var pos = 0.0
    // WSOLA (stretched source)
    var hop = 0
    var tolerance = 0
    var window: [Float] = []
    var phase = 0
    var segPrev = 0
    var segCur = 0
    /// The source's signal of the current chunk (the echo send taps it).
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>

    init(stretch: Bool, sampleRate: Double) {
        left = .allocate(capacity: MixRenderer.chunk)
        right = .allocate(capacity: MixRenderer.chunk)
        left.initialize(repeating: 0, count: MixRenderer.chunk)
        right.initialize(repeating: 0, count: MixRenderer.chunk)
        if stretch {
            hop = MixWsola.hop(sampleRate)
            tolerance = MixWsola.tolerance(sampleRate)
            window = MixWsola.window(hop: hop)
        }
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }
}

/// Render state of a filter chain (gain → lowshelf → high-pass → low-pass, or bus gain → high-pass).
final class StripDSP: @unchecked Sendable {
    var bass = MixBiquadState(), hp = MixBiquadState(), lp = MixBiquadState()
    var bassC = MixBiquad(), hpC = MixBiquad(), lpC = MixBiquad()
    var bassAt = 0.0, hpAt = 0.0, lpAt = -1.0
    var ready = false
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>

    init() {
        left = .allocate(capacity: MixRenderer.chunk)
        right = .allocate(capacity: MixRenderer.chunk)
        left.initialize(repeating: 0, count: MixRenderer.chunk)
        right.initialize(repeating: 0, count: MixRenderer.chunk)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }
}

/// Render state of an echo: its high-pass and the delay line (with the feedback inside).
final class EchoDSP: @unchecked Sendable {
    var hp = MixBiquadState()
    let size: Int
    let lineL: UnsafeMutablePointer<Float>
    let lineR: UnsafeMutablePointer<Float>
    var write = 0

    init(maxDelayFrames: Int) {
        size = max(2, maxDelayFrames + 1)
        lineL = .allocate(capacity: size)
        lineR = .allocate(capacity: size)
        lineL.initialize(repeating: 0, count: size)
        lineR.initialize(repeating: 0, count: size)
    }

    deinit {
        lineL.deallocate()
        lineR.deallocate()
    }
}

/// Render state of a marker.
final class MarkerDSP: @unchecked Sendable { var fired = false }

struct SourceSnap {
    let id: Int
    let dsp: SourceDSP
    let buffer: MixBuffer
    let startAt: Double
    /// Start position and end limit (frames).
    let offsetFrames: Double
    let endFrame: Double
    let stopAt: Double
    let rate: ParamAutomation
    let stretch: Bool
}

struct SideSnap {
    let source: SourceSnap
    let dsp: StripDSP
    let gain: ParamAutomation
    let bassDb: ParamAutomation
    let hpHz: ParamAutomation
    let lpHz: ParamAutomation
    let sweepQ: Double
}

struct EchoSnap {
    let dsp: EchoDSP
    let sourceId: Int?
    let send: ParamAutomation
    let ret: ParamAutomation
    let hp: MixBiquad
    let delayFrames: Int
    let feedback: Float
}

struct ShotSnap {
    let source: SourceSnap
    let envelope: ParamAutomation
}

struct BusSnap {
    let dsp: StripDSP
    let shots: [ShotSnap]
    let gain: ParamAutomation
    let hpHz: ParamAutomation
    let q: Double
}

struct MixSnapshot {
    var sides: [SideSnap] = []
    var echoes: [EchoSnap] = []
    var buses: [BusSnap] = []
    var markers: [(id: Int, at: Double, dsp: MarkerDSP)] = []
}

/// The audio-thread mixer (SF's AudioContext render): it renders the latest published snapshot into stereo float
/// buffers, sample-accurately on its own clock (frames rendered / sample rate, SF `currentTime`), and queues the
/// `ended` and marker events for the main thread. `onEvents` is called from the render thread after a block that
/// queued events.
public final class MixRenderer: @unchecked Sendable {
    /// Frames processed at a time (the scratch buffers' size).
    static let chunk = 512
    /// Parameters are evaluated every this many frames, linearly in between (gains) or held (filter frequencies).
    static let paramStep = 32

    public let sampleRate: Double
    private let lock = NSLock()
    private var frames: Int64 = 0
    private var snapshot = MixSnapshot()
    private var events: [(at: Double, event: MixRenderEvent)] = []
    /// Called on the render thread when a block queued events (the App posts to the main thread from it).
    public var onEvents: (@Sendable () -> Void)?

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        events.reserveCapacity(64)
    }

    /// Clock (s): the start of the next block to render (a block being rendered already counts).
    public var currentTime: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(frames) / sampleRate
    }

    func publish(_ s: MixSnapshot) {
        lock.lock()
        snapshot = s
        lock.unlock()
    }

    /// The queued events in clock order (in the order they were queued at equal times).
    public func takeEvents() -> [MixRenderEvent] {
        lock.lock()
        let e = events
        events.removeAll(keepingCapacity: true)
        lock.unlock()
        return e.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element.event)
    }

    private func post(_ e: MixRenderEvent, at: Double) {
        lock.lock()
        events.append((at, e))
        lock.unlock()
    }

    /// Renders `count` frames into `left` and `right` (overwritten).
    public func render(_ count: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        lock.lock()
        let start = frames
        frames += Int64(count)
        let snap = snapshot
        lock.unlock()
        left.initialize(repeating: 0, count: count)
        right.initialize(repeating: 0, count: count)
        var posted = false
        var done = 0
        while done < count {
            let n = min(Self.chunk, count - done)
            let t0 = Double(start + Int64(done)) / sampleRate
            if renderChunk(snap, t0: t0, n: n, outL: left + done, outR: right + done) { posted = true }
            done += n
        }
        if posted { onEvents?() }
    }

    /// Convenience for tests: renders `count` frames and returns them.
    public func render(_ count: Int) -> (left: [Float], right: [Float]) {
        var l = [Float](repeating: 0, count: count)
        var r = [Float](repeating: 0, count: count)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                if count > 0 { render(count, left: lp.baseAddress!, right: rp.baseAddress!) }
            }
        }
        return (l, r)
    }

    private func renderChunk(_ s: MixSnapshot, t0: Double, n: Int, outL: UnsafeMutablePointer<Float>,
                             outR: UnsafeMutablePointer<Float>) -> Bool {
        var posted = false
        let tEnd = t0 + Double(n) / sampleRate
        for side in s.sides {
            if renderSource(side.source, t0: t0, n: n) { posted = true }
            processSide(side, t0: t0, n: n, outL: outL, outR: outR)
        }
        for echo in s.echoes {
            let src = echo.sourceId.flatMap { id in s.sides.first { $0.source.id == id }?.source.dsp }
            processEcho(echo, input: src, t0: t0, n: n, outL: outL, outR: outR)
        }
        for bus in s.buses {
            if processBus(bus, t0: t0, n: n, outL: outL, outR: outR) { posted = true }
        }
        for m in s.markers where m.at < tEnd && !m.dsp.fired {
            m.dsp.fired = true
            post(.marker(id: m.id), at: m.at)
            posted = true
        }
        return posted
    }

    // MARK: sources

    /// Renders a source's signal for the chunk into its scratch; true if it ended in it (event queued).
    private func renderSource(_ s: SourceSnap, t0: Double, n: Int) -> Bool {
        let d = s.dsp
        let l = d.left, r = d.right
        l.initialize(repeating: 0, count: n)
        r.initialize(repeating: 0, count: n)
        if d.finished { return false }
        let dt = 1 / sampleRate
        let b = s.buffer
        var i = 0
        while i < n {
            let t = t0 + Double(i) * dt
            if t < s.startAt {
                i += 1
                continue
            }
            if t >= s.stopAt { return finish(s, t) }
            if !d.started { begin(s, at: t) }
            // speed over the next parameter step (linear in between)
            let m = min(Self.paramStep, n - i)
            let ra = s.rate.value(at: t)
            let rb = s.rate.value(at: t + Double(m) * dt)
            let step = (rb - ra) / Double(m)
            for k in 0..<m {
                let tk = t + Double(k) * dt
                if tk >= s.stopAt { return finish(s, tk) }
                let rate = ra + step * Double(k)
                if s.stretch {
                    stretchFrame(s, d, b, rate, l + i + k, r + i + k)
                } else {
                    if d.pos >= s.endFrame || d.pos < 0 { return finish(s, tk) }
                    l[i + k] = b.sample(at: d.pos, 0)
                    r[i + k] = b.sample(at: d.pos, 1)
                }
                d.pos += rate
            }
            if s.stretch && d.pos >= Double(b.frames) { return finish(s, t + Double(m) * dt) }
            i += m
        }
        return false
    }

    /// First frame of a source: its position at `t`, catching up if the start time was already past (a block late).
    private func begin(_ s: SourceSnap, at t: Double) {
        let d = s.dsp
        d.started = true
        let late = max(0, t - s.startAt) * sampleRate
        d.pos = s.offsetFrames + late * s.rate.value(at: s.startAt)
        let constantOne = s.rate.endTime == -.infinity && s.rate.defaultValue == 1
        if constantOne && !s.stretch { d.pos = d.pos.rounded() }
        if s.stretch {
            d.phase = 0
            d.segCur = Int(d.pos.rounded())
            d.segPrev = d.segCur - d.hop
        }
    }

    /// One output frame of a stretched source (WSOLA, see MixWsola); `d.pos` is α at this frame.
    @inline(__always)
    private func stretchFrame(_ s: SourceSnap, _ d: SourceDSP, _ b: MixBuffer, _ rate: Double,
                              _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        let h = d.hop
        if d.phase == h {
            d.phase = 0
            d.segPrev = d.segCur
            let ideal = Int((d.pos + rate * Double(h) - Double(h)).rounded())
            d.segCur = MixWsola.bestStart(b, natural: d.segPrev + h, ideal: ideal, hop: h, tolerance: d.tolerance)
        }
        let j = d.phase
        let wOut = d.window[j + h], wIn = d.window[j]
        let a = d.segPrev + h + j, c = d.segCur + j
        l.pointee = wOut * b.sample(a, 0) + wIn * b.sample(c, 0)
        r.pointee = wOut * b.sample(a, 1) + wIn * b.sample(c, 1)
        d.phase += 1
    }

    private func finish(_ s: SourceSnap, _ at: Double) -> Bool {
        s.dsp.finished = true
        post(.ended(sourceId: s.id), at: at)
        return true
    }

    // MARK: chains

    private func processSide(_ side: SideSnap, t0: Double, n: Int, outL: UnsafeMutablePointer<Float>,
                             outR: UnsafeMutablePointer<Float>) {
        let src = side.source.dsp
        guard src.started else { return }
        let d = side.dsp
        let dt = 1 / sampleRate
        var i = 0
        while i < n {
            let m = min(Self.paramStep, n - i)
            let t = t0 + Double(i) * dt
            let ga = side.gain.value(at: t)
            let gb = side.gain.value(at: t + Double(m) * dt)
            updateFilters(d, bassDb: side.bassDb.value(at: t), hpHz: side.hpHz.value(at: t), lpHz: side.lpHz.value(at: t),
                          q: side.sweepQ)
            let bassOn = !d.bassC.isIdentity, hpOn = !d.hpC.isIdentity, lpOn = !d.lpC.isIdentity
            for k in 0..<m {
                let g = Float(ga + (gb - ga) * Double(k) / Double(m))
                var xl = src.left[i + k] * g
                var xr = src.right[i + k] * g
                if bassOn { xl = d.bass.process(d.bassC, xl, 0); xr = d.bass.process(d.bassC, xr, 1) }
                if hpOn { xl = d.hp.process(d.hpC, xl, 0); xr = d.hp.process(d.hpC, xr, 1) }
                if lpOn { xl = d.lp.process(d.lpC, xl, 0); xr = d.lp.process(d.lpC, xr, 1) }
                outL[i + k] += xl
                outR[i + k] += xr
            }
            i += m
        }
    }

    private func updateFilters(_ d: StripDSP, bassDb: Double, hpHz: Double, lpHz: Double, q: Double) {
        if !d.ready || bassDb != d.bassAt {
            d.bassAt = bassDb
            d.bassC = MixBiquad(.lowshelf, frequency: AutoMixDjSchedule.bassShelfHz, q: 0, gainDb: bassDb, sampleRate: sampleRate)
        }
        if !d.ready || hpHz != d.hpAt {
            d.hpAt = hpHz
            d.hpC = MixBiquad(.highpass, frequency: hpHz, q: q, gainDb: 0, sampleRate: sampleRate)
        }
        if !d.ready || lpHz != d.lpAt {
            d.lpAt = lpHz
            d.lpC = MixBiquad(.lowpass, frequency: lpHz, q: q, gainDb: 0, sampleRate: sampleRate)
        }
        d.ready = true
    }

    private func processEcho(_ e: EchoSnap, input: SourceDSP?, t0: Double, n: Int, outL: UnsafeMutablePointer<Float>,
                             outR: UnsafeMutablePointer<Float>) {
        let d = e.dsp
        let dt = 1 / sampleRate
        let delay = min(max(1, e.delayFrames), d.size - 1)
        var i = 0
        while i < n {
            let m = min(Self.paramStep, n - i)
            let t = t0 + Double(i) * dt
            let sa = e.send.value(at: t), sb = e.send.value(at: t + Double(m) * dt)
            let ra = e.ret.value(at: t), rb = e.ret.value(at: t + Double(m) * dt)
            for k in 0..<m {
                let f = Double(k) / Double(m)
                let send = Float(sa + (sb - sa) * f)
                let ret = Float(ra + (rb - ra) * f)
                var xl: Float = 0, xr: Float = 0
                if let input, input.started {
                    xl = input.left[i + k] * send
                    xr = input.right[i + k] * send
                }
                xl = d.hp.process(e.hp, xl, 0)
                xr = d.hp.process(e.hp, xr, 1)
                var readAt = d.write - delay
                if readAt < 0 { readAt += d.size }
                let yl = d.lineL[readAt], yr = d.lineR[readAt]
                d.lineL[d.write] = xl + e.feedback * yl
                d.lineR[d.write] = xr + e.feedback * yr
                d.write += 1
                if d.write == d.size { d.write = 0 }
                outL[i + k] += ret * yl
                outR[i + k] += ret * yr
            }
            i += m
        }
    }

    /// Trick bus: each shot with its envelope, summed, then the bus gain and its high-pass. True if a shot ended.
    private func processBus(_ bus: BusSnap, t0: Double, n: Int, outL: UnsafeMutablePointer<Float>,
                            outR: UnsafeMutablePointer<Float>) -> Bool {
        var ended = false
        let d = bus.dsp
        let bl = d.left, br = d.right
        bl.initialize(repeating: 0, count: n)
        br.initialize(repeating: 0, count: n)
        let dt = 1 / sampleRate
        for shot in bus.shots {
            if renderSource(shot.source, t0: t0, n: n) { ended = true }
            guard shot.source.dsp.started else { continue }
            var i = 0
            while i < n {
                let m = min(Self.paramStep, n - i)
                let t = t0 + Double(i) * dt
                let ea = shot.envelope.value(at: t), eb = shot.envelope.value(at: t + Double(m) * dt)
                for k in 0..<m {
                    let g = Float(ea + (eb - ea) * Double(k) / Double(m))
                    bl[i + k] += shot.source.dsp.left[i + k] * g
                    br[i + k] += shot.source.dsp.right[i + k] * g
                }
                i += m
            }
        }
        var i = 0
        while i < n {
            let m = min(Self.paramStep, n - i)
            let t = t0 + Double(i) * dt
            let ga = bus.gain.value(at: t), gb = bus.gain.value(at: t + Double(m) * dt)
            let hz = bus.hpHz.value(at: t)
            if !d.ready || hz != d.hpAt {
                d.hpAt = hz
                d.hpC = MixBiquad(.highpass, frequency: hz, q: bus.q, gainDb: 0, sampleRate: sampleRate)
                d.ready = true
            }
            let hpOn = !d.hpC.isIdentity
            for k in 0..<m {
                let g = Float(ga + (gb - ga) * Double(k) / Double(m))
                var xl = bl[i + k] * g, xr = br[i + k] * g
                if hpOn { xl = d.hp.process(d.hpC, xl, 0); xr = d.hp.process(d.hpC, xr, 1) }
                outL[i + k] += xl
                outR[i + k] += xr
            }
            i += m
        }
        return ended
    }
}
