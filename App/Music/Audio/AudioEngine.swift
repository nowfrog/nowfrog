import AVFoundation
import NowfrogCore
import os

/// Audio output (port of `SF/src/platform/audioEngine.ts`). SF played on Web Audio; here the same graph runs in
/// NowfrogCore's mixer (MixGraph / MixRenderer: sources with sample-accurate starts and stops, AudioParam-style ramps,
/// lowshelf / high-pass / low-pass biquads, an echo delay with feedback, varispeed for the tricks and a WSOLA stretch
/// for the DJ entry), rendered by one AVAudioSourceNode into the main mixer. The engine logic (voices, transitions,
/// DJ handoff, echo, tricks, events) is NowfrogCore's MixEngine, a line-by-line port of SF's.
///
/// A track is decoded whole, as SF does, to 16-bit PCM at the mixer rate in a temporary file that is memory-mapped and
/// unlinked at once (the pages are clean and file-backed: they do not weigh on the app's memory the way SF's float
/// buffers did). The source is the downloaded file, or the stream downloaded whole in 4 MiB Range blocks.
///
/// Everything is timed on the mixer clock (frames rendered), SF's AudioContext `currentTime`: it stops with the
/// engine (interruption) and goes on from there.
@MainActor
final class AudioEngine: MixingOutput {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "audio")
    /// Same 20-minute cap as Spotifrog's memory budget for a single track (m4a 128 kbps ≈ 1 MB/min).
    static let maxBytes = 60 * 1024 * 1024
    /// Mixer rate: YouTube's AAC is 44.1 kHz, so most tracks need no resampling (the main mixer converts to the
    /// hardware rate, as it did for the file players).
    static let sampleRate = 44_100.0

    /// The current track ended by itself (not stopped, not taken over by a transition).
    var onEnded: (@MainActor (_ trackId: String) -> Void)?
    var onTransition: (@MainActor (TransitionEvent) -> Void)?
    var onInterrupted: (@MainActor () -> Void)?
    var onResumeAllowed: (@MainActor () -> Void)?
    var onRouteLost: (@MainActor () -> Void)?
    /// The lock screen should be refreshed now (transition `mid` / `done`, speed back to 1 after a DJ entry).
    var onNowPlaying: (@MainActor () -> Void)?
    /// A downloaded track's file on disk (offline playback); nil = stream it.
    var localFile: (@MainActor (_ trackId: String) -> URL?)?
    /// The downloaded file could not be opened: the downloader re-queues it (SF markMissing).
    var onLocalFileUnreadable: (@MainActor (_ trackId: String) -> Void)?

    private let engine = AVAudioEngine()
    private let renderer: MixRenderer
    private let core: MixEngine
    private let sourceNode: AVAudioSourceNode
    private let stream: @Sendable (String) async throws -> StreamInfo
    private let invalidate: @Sendable (String) async -> Void
    private let session: URLSession
    /// Bumped by every load: an older load stops at its next step and never becomes current (latest tap wins).
    private var loadToken = 0
    /// Bumped by every preload or load.
    private var preloadToken = 0
    private var observers: [NSObjectProtocol] = []
    private var sessionActive = false
    private var pauseToken = 0
    /// Spectrum of the final mix for Cover Pulse and Sound Waves (SF AnalyserNode).
    private let spectrum = SpectrumTap()

    init(stream: @escaping @Sendable (String) async throws -> StreamInfo,
         invalidate: @escaping @Sendable (String) async -> Void,
         session: URLSession = .shared) {
        self.stream = stream
        self.invalidate = invalidate
        self.session = session
        renderer = MixRenderer(sampleRate: Self.sampleRate)
        core = MixEngine(graph: MixGraph(renderer: renderer))
        sourceNode = Self.makeSourceNode(renderer)
        engine.attach(sourceNode)
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)
        renderer.onEvents = Self.eventsHandler(self)
        core.onEnded = { [weak self] id in self?.onEnded?(id) }
        core.onTransition = { [weak self] e in self?.onTransition?(e) }
        core.onNowPlaying = { [weak self] in self?.onNowPlaying?() }
        observe()
    }

    /// The render block runs on the audio thread: formed outside the main actor (Swift 6 executor check).
    private nonisolated static func makeSourceNode(_ renderer: MixRenderer) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2, let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            renderer.render(Int(frameCount), left: l, right: r)
            return noErr
        }
    }

    /// Called on the render thread after a block with events: they are delivered on the main thread.
    private nonisolated static func eventsHandler(_ engine: AudioEngine) -> @Sendable () -> Void {
        let ref = WeakEngine(engine)
        return {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.engine?.core.drain() }
            }
        }
    }

    // MARK: loading

    func load(_ track: Track) async throws {
        loadToken += 1
        preloadToken += 1
        let token = loadToken
        if core.hasTrack(track.id) {
            // preloaded (or still the current one): promoted, no download
            core.load(track.id)
            try prepareOutput()
            return
        }
        core.stop()
        let buffer = try await fetch(track) { [weak self] in token == self?.loadToken }
        guard token == loadToken else { throw CancellationError() }
        core.addTrack(track.id, buffer)
        core.load(track.id)
        try prepareOutput()
    }

    func preload(_ track: Track) async throws {
        if core.hasTrack(track.id) { return }
        preloadToken += 1
        let token = preloadToken
        let buffer = try await fetch(track) { [weak self] in token == self?.preloadToken }
        guard token == preloadToken else { throw CancellationError() }
        core.addTrack(track.id, buffer)
    }

    func isLoaded(_ trackId: String) async -> Bool { core.hasTrack(trackId) }

    func durationOf(_ trackId: String) async -> Double? { core.durationOf(trackId) }

    func release(_ trackId: String) async { core.release(trackId) }

    /// Decoded track: the download on disk, else the stream; `isNeeded` false = superseded.
    private func fetch(_ track: Track, isNeeded: @escaping @MainActor () -> Bool) async throws -> MixBuffer {
        // a downloaded track plays from disk before any network
        if let local = localFile?(track.id) {
            // only a file that cannot be opened is "missing" (re-downloaded); a session or engine failure is a normal
            // play error and must never cost the user the download (e.g. airplane mode during a call)
            if (try? AVAudioFile(forReading: local)) != nil {
                return try await PCMDecoder.decode(local, sampleRate: Self.sampleRate)
            }
            Self.log.error("downloaded file unreadable: \(local.lastPathComponent, privacy: .public)")
            onLocalFileUnreadable?(track.id)
        }
        let session = self.session
        let maxBytes = Self.maxBytes
        let box = DataBox()
        try await StreamRetry.load(track.id, resolve: stream, invalidate: invalidate,
                                   sleep: { try? await Task.sleep(for: .seconds($0)) },
                                   isNeeded: { await MainActor.run { isNeeded() } }) { info in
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
        guard isNeeded() else { throw CancellationError() }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("now-\(UUID().uuidString).m4a")
        try box.data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try await PCMDecoder.decode(tmp, sampleRate: Self.sampleRate)
    }

    private func prepareOutput() throws {
        try activateSession()
        if !engine.isRunning { try engine.start() }
    }

    // MARK: transport

    /// Starts (or resumes) the current track where it stands, and arms the pending transition.
    func play() async {
        do {
            try prepareOutput()
        } catch {
            Self.log.error("play failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        pauseToken += 1
        core.play()
    }

    /// Pauses the voices, then the output itself: iOS decides what the Lock Screen and Control Center show (pause or
    /// play button) from whether the app is actually rendering audio, so an engine left running on silence kept
    /// showing "pause" after a pause. `play()` starts it again (`prepareOutput`).
    func pause() async {
        core.pause()
        pauseToken += 1
        let token = pauseToken
        // after the pause ramp, without holding up the caller; a play() in between cancels it
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, token == self.pauseToken, !self.core.isPlaying, self.engine.isRunning else { return }
            self.engine.pause()
        }
    }

    func stop() async {
        loadToken += 1
        preloadToken += 1
        core.stop()
    }

    func seek(to seconds: Double) async { core.seek(seconds) }

    var position: Double { core.position }

    var duration: Double { core.duration }

    /// Speed of the displayed track (a DJ entry plays stretched until the handoff), for the lock screen.
    var rate: Double { core.rate }

    func setTrackGain(_ gain: Double) async { core.setTrackGain(gain) }

    // MARK: transitions

    func scheduleTransition(id: Int, nextId: String, plan: TransitionPlan) async -> Bool {
        core.scheduleTransition(id: id, nextId: nextId, plan: plan)
    }

    func cancelTransition(restoreGain: Bool) async { core.cancelTransition(restoreGain: restoreGain) }

    // MARK: analysis (SF analyzeTrack)

    /// AutoMix analysis of a loaded track, from its decoded PCM (as SF: at the mixer rate) off the main thread. nil if
    /// the track is not loaded.
    func analyzeTrack(_ trackId: String) async throws -> TrackAnalysis? {
        guard let buffer = core.buffer(trackId) else { return nil }
        return try await Self.analyze(buffer)
    }

    private nonisolated static func analyze(_ buffer: MixBuffer) async throws -> TrackAnalysis {
        try await Task.detached(priority: .utility) {
            let analyzer = try AutoMixAnalysis.createAnalyzer(sampleRate: buffer.sampleRate, durationSec: buffer.duration)
            let block = 16_384
            var left = [Float](repeating: 0, count: block)
            var right = [Float](repeating: 0, count: block)
            var start = 0
            while start < buffer.frames {
                try Task.checkCancellation()
                let n = min(block, buffer.frames - start)
                buffer.copy(from: start, count: n, left: &left, right: &right)
                try left.withUnsafeBufferPointer { l in
                    try right.withUnsafeBufferPointer { r in
                        try analyzer.push(UnsafeBufferPointer(rebasing: l[0..<n]),
                                          buffer.channels > 1 ? UnsafeBufferPointer(rebasing: r[0..<n]) : nil)
                    }
                }
                start += n
            }
            return try analyzer.finish()
        }.value
    }

    // MARK: spectrum (SF setAnalysisEnabled / readSpectrum)

    /// Turns the spectrum reading on or off; off (at start), nothing taps the mix.
    func setAnalysisEnabled(_ on: Bool) { spectrum.setEnabled(on, node: engine.mainMixerNode) }

    /// The 128 bins of the mix heard now; false (bins untouched) if the analysis is off or nothing sounds.
    func readSpectrum(_ out: inout [UInt8]) -> Bool {
        guard engine.isRunning, core.isPlaying else { return false }
        return spectrum.read(&out)
    }

    // MARK: session

    private func activateSession() throws {
        let s = AVAudioSession.sharedInstance()
        // A recorder in the app (Journal, Voice Memos) shares this session and may have left it in playAndRecord, or
        // released it: the music sets it back to playback instead of trusting the flag.
        if sessionActive && s.category == .playback && s.routeSharingPolicy == .longFormAudio { return }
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
                    // the position freezes where the system stopped us; play() re-arms the transition
                    self.core.pause()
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
                // the engine stopped itself (new output route): the voices stop where they were and start again, with
                // the transition re-armed from there (as a pause and a resume)
                let wasPlaying = self.core.isCurrentPlaying
                self.core.pause()
                if !self.engine.isRunning { try? self.engine.start() }
                if wasPlaying { self.core.play() }
            }
        })
    }
}

/// The engine, weakly, for the render thread's event callback.
private final class WeakEngine: @unchecked Sendable {
    weak var engine: AudioEngine?
    init(_ e: AudioEngine) { engine = e }
}

/// Carries the downloaded bytes out of the @Sendable retry closure (written once, read after it returns).
private final class DataBox: @unchecked Sendable { var data = Data() }
