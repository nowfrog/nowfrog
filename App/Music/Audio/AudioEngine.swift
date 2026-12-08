import AVFoundation
import NowfrogCore
import os

/// Audio output v1 (port of the core of `SF/src/platform/audioEngine.ts`): AVAudioEngine with one player node.
/// A track is downloaded whole in 4 MiB Range blocks into a temporary file, then played from disk.
/// Reports the natural end, interruptions (calls, Siri) and the headphones being unplugged.
@MainActor
final class AudioEngine: AudioOutput {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "audio")
    /// Same 20-minute cap as Spotifrog's memory budget for a single track (m4a 128 kbps ≈ 1 MB/min).
    static let maxBytes = 60 * 1024 * 1024

    var onEnded: (@MainActor () -> Void)?
    var onInterrupted: (@MainActor () -> Void)?
    var onResumeAllowed: (@MainActor () -> Void)?
    var onRouteLost: (@MainActor () -> Void)?
    var onProgress: (@MainActor (_ position: Double, _ duration: Double) -> Void)?
    /// A downloaded track's file on disk (offline playback); nil = stream it.
    var localFile: (@MainActor (_ trackId: String) -> URL?)?
    /// The downloaded file could not be opened: the downloader re-queues it (SF markMissing).
    var onLocalFileUnreadable: (@MainActor (_ trackId: String) -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let stream: @Sendable (String) async throws -> StreamInfo
    private let invalidate: @Sendable (String) async -> Void
    private let session: URLSession
    private var file: AVAudioFile?
    private var fileURL: URL?
    /// `fileURL` is a temporary copy this engine owns (deleted when replaced); a downloaded file is never deleted.
    private var ownsFile = false
    private var seekFrame: AVAudioFramePosition = 0
    /// Bumped on every schedule/stop: a completion from an older schedule is ignored.
    private var scheduleToken = 0
    /// Bumped by every load: an older load stops at its next step and never schedules audio (latest tap wins).
    private var loadToken = 0
    /// Last position read from a running engine; used while the engine is stopped (interruption, route change).
    private var lastGoodFrame: AVAudioFramePosition = 0
    private var observers: [NSObjectProtocol] = []
    private var sessionActive = false
    /// Spectrum of the final mix for Cover Pulse and Sound Waves (SF AnalyserNode).
    private let spectrum = SpectrumTap()

    init(stream: @escaping @Sendable (String) async throws -> StreamInfo,
         invalidate: @escaping @Sendable (String) async -> Void,
         session: URLSession = .shared) {
        self.stream = stream
        self.invalidate = invalidate
        self.session = session
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        observe()
    }

    // MARK: AudioOutput

    func load(_ track: Track) async throws {
        loadToken += 1
        let token = loadToken
        stopNode()
        // a downloaded track plays from disk before any network
        if let local = localFile?(track.id) {
            // only a file that cannot be opened is "missing" (re-downloaded); a session or engine failure is a normal
            // play error and must never cost the user the download (e.g. airplane mode during a call)
            if let f = try? AVAudioFile(forReading: local) {
                replaceFile(f, url: local, owned: false)
                try activateSession()
                if !engine.isRunning { try engine.start() }
                stopNode()
                schedule(from: 0)
                return
            }
            Self.log.error("downloaded file unreadable: \(local.lastPathComponent, privacy: .public)")
            onLocalFileUnreadable?(track.id)
        }
        let session = self.session
        let maxBytes = Self.maxBytes
        let box = DataBox()
        try await StreamRetry.load(track.id, resolve: stream, invalidate: invalidate,
                                   sleep: { try? await Task.sleep(for: .seconds($0)) },
                                   isNeeded: { await MainActor.run { token == self.loadToken } }) { info in
            guard let url = URL(string: info.url) else { throw RangeDownloadError.status(0) }
            box.data = try await RangeDownloader.download(knownLength: nil, maxBytes: maxBytes) { start, end in
                var r = URLRequest(url: url, timeoutInterval: 30)
                r.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                let (body, resp) = try await session.data(for: r)
                let http = resp as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status != 200 && status != 206 { throw RangeDownloadError.status(status) }
                return RangeChunk(status: status, body: body, contentRange: http?.value(forHTTPHeaderField: "Content-Range"))
            }
        }
        guard token == loadToken else { throw CancellationError() }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("now-\(UUID().uuidString).m4a")
        try box.data.write(to: tmp)
        let f: AVAudioFile
        do { f = try AVAudioFile(forReading: tmp) } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        guard token == loadToken else { try? FileManager.default.removeItem(at: tmp); throw CancellationError() }
        replaceFile(f, url: tmp, owned: true)
        try activateSession()
        if !engine.isRunning { try engine.start() }
        stopNode()
        schedule(from: 0)
    }

    func play() async {
        guard file != nil else { return }
        do {
            try activateSession()
            if !engine.isRunning { try engine.start() }
            node.play()
        } catch {
            Self.log.error("play failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func pause() async {
        guard file != nil else { return }
        let frame = currentFrame()
        stopNode()
        schedule(from: frame)
    }

    func stop() async {
        loadToken += 1
        stopNode()
        if let old = fileURL, ownsFile { try? FileManager.default.removeItem(at: old) }
        file = nil
        fileURL = nil
        ownsFile = false
    }

    private func replaceFile(_ f: AVAudioFile, url: URL, owned: Bool) {
        if let old = fileURL, ownsFile, old != url { try? FileManager.default.removeItem(at: old) }
        file = f
        fileURL = url
        ownsFile = owned
    }

    func seek(to seconds: Double) async {
        guard let f = file else { return }
        let wasPlaying = node.isPlaying
        let frame = AVAudioFramePosition(max(0, min(seconds, durationOf(f) - 0.05)) * f.processingFormat.sampleRate)
        stopNode()
        schedule(from: frame)
        if wasPlaying { node.play() }
    }

    var position: Double {
        guard let f = file else { return 0 }
        return Double(currentFrame()) / f.processingFormat.sampleRate
    }

    var duration: Double { file.map(durationOf) ?? 0 }

    // MARK: spectrum (SF setAnalysisEnabled / readSpectrum)

    /// Turns the spectrum reading on or off; off (at start), nothing taps the mix.
    func setAnalysisEnabled(_ on: Bool) { spectrum.setEnabled(on, node: engine.mainMixerNode) }

    /// The 128 bins of the mix heard now; false (bins untouched) if the analysis is off or nothing sounds.
    func readSpectrum(_ out: inout [UInt8]) -> Bool {
        guard engine.isRunning, node.isPlaying else { return false }
        return spectrum.read(&out)
    }

    // MARK: internals

    private func durationOf(_ f: AVAudioFile) -> Double { Double(f.length) / f.processingFormat.sampleRate }

    /// Frame in the file being heard: seek point + frames played (converted from the node's rate), or the last good
    /// reading when the engine is not rendering.
    private func currentFrame() -> AVAudioFramePosition {
        guard let f = file else { return 0 }
        guard engine.isRunning, node.isPlaying, let nodeTime = node.lastRenderTime, nodeTime.isSampleTimeValid,
              let t = node.playerTime(forNodeTime: nodeTime), t.isSampleTimeValid, t.sampleRate > 0 else {
            return lastGoodFrame
        }
        let played = AVAudioFramePosition(Double(t.sampleTime) * f.processingFormat.sampleRate / t.sampleRate)
        let frame = min(f.length, seekFrame + max(0, played))
        lastGoodFrame = frame
        return frame
    }

    private func stopNode() {
        scheduleToken += 1
        node.stop()
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let f = file else { return }
        scheduleToken += 1
        let token = scheduleToken
        seekFrame = frame
        lastGoodFrame = frame
        let count = AVAudioFrameCount(max(0, f.length - frame))
        guard count > 0 else { return }
        Self.scheduleSegment(node, f, from: frame, count: count) { [weak self] in
            Task { @MainActor in
                guard let self, token == self.scheduleToken else { return }
                self.onEnded?()
            }
        }
    }

    /// AVAudioPlayerNode calls the completion on its own render thread: the closure must not be main-actor isolated
    /// (Swift 6 checks the executor at the closure's entry and stops the app), so it is formed outside the actor.
    private nonisolated static func scheduleSegment(_ node: AVAudioPlayerNode, _ file: AVAudioFile, from frame: AVAudioFramePosition,
                                                    count: AVAudioFrameCount, onDone: @escaping @Sendable () -> Void) {
        node.scheduleSegment(file, startingFrame: frame, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { _ in
            onDone()
        }
    }

    /// Turns the current position into the seek point (keeps it right after the engine is stopped by the system).
    private func freeze() {
        guard file != nil else { return }
        let frame = currentFrame()
        stopNode()
        schedule(from: frame)
    }

    private func activateSession() throws {
        guard !sessionActive else { return }
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try s.setActive(true)
        sessionActive = true
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began {
                    self.sessionActive = false
                    self.freeze()
                    self.onInterrupted?()
                } else if type == .ended && opts.contains(.shouldResume) {
                    self.onResumeAllowed?()
                }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                if reason == .oldDeviceUnavailable { self?.onRouteLost?() }
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // the engine stopped itself (new output route): ignore the flushed segment's completion, schedule
                // again from where we were and keep playing if we were
                let wasPlaying = self.node.isPlaying
                let frame = self.lastGoodFrame
                self.stopNode()
                self.schedule(from: frame)
                if !self.engine.isRunning { try? self.engine.start() }
                if wasPlaying { self.node.play() }
            }
        })
    }
}

/// Carries the downloaded bytes out of the @Sendable retry closure (written once, read after it returns).
private final class DataBox: @unchecked Sendable { var data = Data() }
