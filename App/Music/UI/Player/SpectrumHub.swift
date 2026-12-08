import NowfrogCore
import QuartzCore
import SwiftUI
import UIKit

/// The app's single spectrum loop (SF `src/state/spectrum.ts`): core SpectrumLoop driven by a 60 Hz display link,
/// reading the audio engine, running only with a consumer, the app active and music playing. Consumers are
/// `SpectrumConsumer`s attached by the views (Waves, PulsingCover).
@MainActor
final class SpectrumHub {
    private var loop: SpectrumLoop!
    private let frames = DisplayLinkFrames()
    private var playingListeners: [UUID: () -> Void] = [:]
    private var appListeners: [UUID: () -> Void] = [:]
    private var observers: [NSObjectProtocol] = []
    private let isPlaying: @MainActor () -> Bool

    init(engine: AudioEngine, isPlaying: @escaping @MainActor () -> Bool) {
        self.isPlaying = isPlaying
        let frames = self.frames
        loop = SpectrumLoop(SpectrumLoopDeps(
            readSpectrum: { [weak engine] out in engine?.readSpectrum(&out) ?? false },
            setAnalysisEnabled: { [weak engine] on in engine?.setAnalysisEnabled(on) },
            isPlaying: { [weak self] in self?.isPlaying() ?? false },
            onPlayingChange: { [weak self] l in self?.listen(app: false, l) ?? {} },
            isAppActive: { UIApplication.shared.applicationState == .active },
            onAppActiveChange: { [weak self] l in self?.listen(app: true, l) ?? {} },
            requestFrame: { frames.request($0) },
            cancelFrame: { frames.cancel($0) },
            now: { CACurrentMediaTime() * 1000 }))
        let nc = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                     UIApplication.didEnterBackgroundNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.notify(self?.appListeners) }
            })
        }
    }

    private func listen(app: Bool, _ l: @escaping () -> Void) -> () -> Void {
        let id = UUID()
        if app { appListeners[id] = l } else { playingListeners[id] = l }
        return { [weak self] in
            if app { self?.appListeners[id] = nil } else { self?.playingListeners[id] = nil }
        }
    }

    private func notify(_ listeners: [UUID: () -> Void]?) {
        for l in Array((listeners ?? [:]).values) { l() }
    }

    /// The player changed (status, or the periodic clock tick while playing): SF's player.subscribe.
    func playerChanged() { notify(playingListeners) }

    func add(_ sink: SpectrumSink) -> () -> Void { loop.add(sink) }
}

/// requestAnimationFrame on a CADisplayLink held at 60 Hz (the analyser's per-read smoothing assumes 60 reads a
/// second, dossier §8.5); the link pauses when nothing is pending.
@MainActor
private final class DisplayLinkFrames: NSObject {
    private var pending: [Int: () -> Void] = [:]
    private var next = 1
    private var link: CADisplayLink?

    func request(_ cb: @escaping () -> Void) -> Int {
        let id = next
        next += 1
        pending[id] = cb
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        }
        link?.isPaused = false
        return id
    }

    func cancel(_ id: Int) {
        pending[id] = nil
        if pending.isEmpty { link?.isPaused = true }
    }

    @objc private func tick() {
        let due = pending.sorted { $0.key < $1.key }.map(\.value)
        pending.removeAll()
        for cb in due { cb() }
        if pending.isEmpty { link?.isPaused = true }
    }
}

/// One view's use of the spectrum (SF `useSpectrum`): `levels` (smoothed bars, low to high) and `beat` (a counter
/// that grows by one at every beat and never goes back).
@MainActor
@Observable
final class SpectrumConsumer: SpectrumSink {
    let bars: Int
    private(set) var levels: [Double]
    private(set) var beat = 0
    @ObservationIgnored private var lastId = 0
    @ObservationIgnored private var remove: (() -> Void)?

    init(bars: Int) {
        self.bars = max(0, bars)
        levels = [Double](repeating: 0, count: max(0, bars))
    }

    func write(beat isBeat: Bool, bars next: SpectrumBars) {
        // with 0 bars the vector stays empty: no write
        if bars > 0 && next.id != lastId {
            lastId = next.id
            levels = next.values
        }
        if isBeat { beat += 1 }
    }

    /// `enabled` must already include the effect switch and the screen being in front; the loop checks app and player.
    func setEnabled(_ enabled: Bool, hub: SpectrumHub?) {
        remove?()
        remove = nil
        levels = [Double](repeating: 0, count: bars)
        if enabled, let hub { remove = hub.add(self) }
    }
}
