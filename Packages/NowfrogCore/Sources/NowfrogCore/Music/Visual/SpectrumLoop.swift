import Foundation

/// Bar levels written to a consumer. `id` changes only when the values change (SF compares the arrays by reference).
public struct SpectrumBars: Equatable, Sendable {
    public let id: Int
    public let values: [Double]
    public init(id: Int, values: [Double]) { self.id = id; self.values = values }
}

/// A consumer of the spectrum loop (SF `SpectrumSink`): receives the beat and `bars` smoothed levels 0...1, only in
/// frames where something changes. With `bars` = 0 beats only: one write per beat, with empty bars.
@MainActor
public protocol SpectrumSink: AnyObject {
    var bars: Int { get }
    func write(beat: Bool, bars: SpectrumBars)
}

/// What the loop needs from the app (SF `SpectrumLoopDeps`): the engine's spectrum, the player and app state, the
/// display link and the clock.
public struct SpectrumLoopDeps {
    /// Fills the 128 bins; false (bins untouched) if the analysis is off or nothing sounds.
    public var readSpectrum: (inout [UInt8]) throws -> Bool
    public var setAnalysisEnabled: (Bool) -> Void
    public var isPlaying: () -> Bool
    /// Subscribes to playing changes; returns the unsubscribe function.
    public var onPlayingChange: (@escaping () -> Void) -> () -> Void
    public var isAppActive: () -> Bool
    public var onAppActiveChange: (@escaping () -> Void) -> () -> Void
    public var requestFrame: (@escaping () -> Void) -> Int
    public var cancelFrame: (Int) -> Void
    /// Clock in ms.
    public var now: () -> Double
    public var onError: (Error) -> Void

    public init(readSpectrum: @escaping (inout [UInt8]) throws -> Bool, setAnalysisEnabled: @escaping (Bool) -> Void,
                isPlaying: @escaping () -> Bool, onPlayingChange: @escaping (@escaping () -> Void) -> () -> Void,
                isAppActive: @escaping () -> Bool, onAppActiveChange: @escaping (@escaping () -> Void) -> () -> Void,
                requestFrame: @escaping (@escaping () -> Void) -> Int, cancelFrame: @escaping (Int) -> Void,
                now: @escaping () -> Double, onError: @escaping (Error) -> Void = { _ in }) {
        self.readSpectrum = readSpectrum; self.setAnalysisEnabled = setAnalysisEnabled; self.isPlaying = isPlaying
        self.onPlayingChange = onPlayingChange; self.isAppActive = isAppActive; self.onAppActiveChange = onAppActiveChange
        self.requestFrame = requestFrame; self.cancelFrame = cancelFrame; self.now = now; self.onError = onError
    }
}

/// The spectrum read loop, one for the whole app (SF `src/state/spectrumLoop.ts`): consumers share one read per
/// frame. It runs only with at least one consumer, the app active and music playing (Spectrum.shouldRun); otherwise no
/// frames, the engine's analysis off and the consumers at zero. A failed frame stops the loop; the next player or app
/// change restarts it.
@MainActor
public final class SpectrumLoop {
    /// Bands used for the beats (the same for every consumer).
    static let beatBands = 16
    /// Time assumed for the first frame after a start (ms).
    static let firstFrameMs = 1000.0 / 60

    private final class SinkState {
        var bars: SpectrumBars
        var target: [Double] = []
        var norm = BarNormalizer()
        init(_ bars: SpectrumBars) { self.bars = bars }
    }

    private let deps: SpectrumLoopDeps
    private var buffer = [UInt8](repeating: 0, count: SpectrumAnalyser.bins)
    private var beatLevels: [Double] = []
    private var sinks: [(sink: SpectrumSink, state: SinkState)] = []
    private var unlisten: (() -> Void)?
    private var running = false
    private var frameId: Int?
    private var lastT: Double?
    private var tracker = BeatTracker()
    private var nextBarsId = 1

    public init(_ deps: SpectrumLoopDeps) { self.deps = deps }

    private func newBars(_ values: [Double]) -> SpectrumBars {
        defer { nextBarsId += 1 }
        return SpectrumBars(id: nextBarsId, values: values)
    }

    /// Adds a consumer; the returned function removes it (and brings it back to zero).
    public func add(_ sink: SpectrumSink) -> () -> Void {
        let st = SinkState(newBars([Double](repeating: 0, count: sink.bars)))
        sinks.append((sink, st))
        if unlisten == nil {
            let offPlaying = deps.onPlayingChange { [weak self] in self?.update() }
            let offApp = deps.onAppActiveChange { [weak self] in self?.update() }
            unlisten = {
                offPlaying()
                offApp()
            }
        }
        update()
        var removed = false
        return { [weak self, weak sink] in
            guard let self, !removed else { return }
            removed = true
            self.sinks.removeAll { $0.state === st }
            if let sink { self.reset(sink, st) }
            if self.sinks.isEmpty, let off = self.unlisten {
                off()
                self.unlisten = nil
            }
            self.update()
        }
    }

    private func step() throws {
        let t = deps.now()
        let dt = lastT.map { t - $0 } ?? Self.firstFrameMs
        lastT = t
        let ok = try deps.readSpectrum(&buffer)
        // without a reading (seek, track change) no beat and the bars fall slowly to zero
        var beat = false
        if ok {
            Spectrum.bandLevels(buffer, Self.beatBands, into: &beatLevels)
            beat = tracker.push(beatLevels, t)
        }
        for (sink, st) in sinks {
            if sink.bars == 0 {
                if beat { sink.write(beat: true, bars: st.bars) }
                continue
            }
            if ok {
                Spectrum.bandLevels(buffer, sink.bars, into: &st.target)
                var normalized = st.target
                st.norm.apply(st.target, dt, into: &normalized)
                st.target = normalized
            } else {
                st.target = [Double](repeating: 0, count: sink.bars)
            }
            let next = Spectrum.smoothBars(st.bars.values, st.target, dt)
            let changed = next != st.bars.values
            if !changed && !beat { continue }
            if changed { st.bars = newBars(next) }
            sink.write(beat: beat, bars: st.bars)
        }
    }

    private func frame() {
        frameId = nil
        guard running else { return }
        do {
            try step()
        } catch {
            // a failed frame stops the loop; update() restarts it at the next player or app change
            deps.onError(error)
            halt()
            return
        }
        frameId = deps.requestFrame { [weak self] in self?.frame() }
    }

    /// Brings a consumer back to zero (if it is not; with 0 bars there is nothing to bring back).
    private func reset(_ sink: SpectrumSink, _ st: SinkState) {
        if st.bars.values.allSatisfy({ $0 == 0 }) { return }
        st.bars = newBars([Double](repeating: 0, count: sink.bars))
        sink.write(beat: false, bars: st.bars)
    }

    private func halt() {
        running = false
        if let id = frameId { deps.cancelFrame(id) }
        frameId = nil
        deps.setAnalysisEnabled(false)
        for (sink, st) in sinks { reset(sink, st) }
    }

    /// Starts or stops the loop following the current state (also called by the app at every player tick).
    public func update() {
        let should = Spectrum.shouldRun(consumers: sinks.count, appActive: deps.isAppActive(), playing: deps.isPlaying())
        if should == running { return }
        if !should {
            halt()
            return
        }
        running = true
        lastT = nil
        tracker = BeatTracker()   // the bass average restarts from the music of now
        for (_, st) in sinks { st.norm = BarNormalizer() }
        deps.setAnalysisEnabled(true)
        frameId = deps.requestFrame { [weak self] in self?.frame() }
    }
}
