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

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let stream: @Sendable (String) async throws -> StreamInfo
    private let session: URLSession
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var seekFrame: AVAudioFramePosition = 0
    /// Bumped on every schedule/stop: a completion from an older schedule is ignored.
    private var scheduleToken = 0
    private var observers: [NSObjectProtocol] = []
    private var sessionActive = false

    init(stream: @escaping @Sendable (String) async throws -> StreamInfo, session: URLSession = .shared) {
        self.stream = stream
        self.session = session
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        observe()
    }

    // MARK: AudioOutput

    func load(_ track: Track) async throws {
        stopNode()
        let info = try await stream(track.id)
        guard let url = URL(string: info.url) else { throw RangeDownloadError.status(0) }
        let session = self.session
        let data = try await RangeDownloader.download(knownLength: nil, maxBytes: Self.maxBytes) { start, end in
            var r = URLRequest(url: url, timeoutInterval: 30)
            r.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            let (body, resp) = try await session.data(for: r)
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status != 200 && status != 206 { throw RangeDownloadError.status(status) }
            return RangeChunk(status: status, body: body, contentRange: http?.value(forHTTPHeaderField: "Content-Range"))
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("now-\(UUID().uuidString).m4a")
        try data.write(to: tmp)
        let f = try AVAudioFile(forReading: tmp)
        if let old = fileURL { try? FileManager.default.removeItem(at: old) }
        file = f
        fileURL = tmp
        seekFrame = 0
        try activateSession()
        if !engine.isRunning { try engine.start() }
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

    func pause() async { node.pause() }

    func stop() async {
        stopNode()
        if let old = fileURL { try? FileManager.default.removeItem(at: old) }
        file = nil
        fileURL = nil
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
        let rate = f.processingFormat.sampleRate
        guard let nodeTime = node.lastRenderTime, let t = node.playerTime(forNodeTime: nodeTime) else {
            return Double(seekFrame) / rate
        }
        return min(durationOf(f), Double(seekFrame + t.sampleTime) / rate)
    }

    var duration: Double { file.map(durationOf) ?? 0 }

    // MARK: internals

    private func durationOf(_ f: AVAudioFile) -> Double { Double(f.length) / f.processingFormat.sampleRate }

    private func stopNode() {
        scheduleToken += 1
        node.stop()
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let f = file else { return }
        scheduleToken += 1
        let token = scheduleToken
        seekFrame = frame
        let count = AVAudioFrameCount(max(0, f.length - frame))
        guard count > 0 else { return }
        node.scheduleSegment(f, startingFrame: frame, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.scheduleToken else { return }
                self.onEnded?()
            }
        }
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
                // the engine stopped itself (new output route): restart it, keep the node's state
                if !self.engine.isRunning { try? self.engine.start() }
            }
        })
    }
}
