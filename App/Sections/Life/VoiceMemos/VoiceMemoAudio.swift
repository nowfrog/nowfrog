import AVFoundation
import NowfrogCore

// MARK: Recorder

/// Records one memo (AAC 64 kbps mono .m4a) into `Voice Memos/.recording/`, with pause and resume. Keeps going in
/// the background and with the phone locked (audio background mode, active record session). A call or Siri pauses
/// it, as Apple's app does; the user resumes.
@MainActor @Observable
final class VoiceMemoRecorder {
    enum Phase: Equatable { case idle, recording, paused }

    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    /// Meter readings, 0…1, ten per second of recorded audio: the live waveform and the memo's stored one.
    private(set) var levels: [Float] = []
    private(set) var startedAt: Date?
    var message: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastSample: TimeInterval = 0

    static let samplesPerSecond = 10.0

    var isActive: Bool { phase != .idle }

    /// Starts recording into `target` (a fresh scratch file). False with `message` set if it could not.
    func start(into target: URL) async -> Bool {
        guard phase == .idle else { return false }
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Allow the microphone for nowfrog in Settings › Privacy › Microphone to record."
            return false
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ]
            let r = try AVAudioRecorder(url: target, settings: settings)
            r.isMeteringEnabled = true
            url = target
            guard r.record() else {
                message = "Could not start recording."
                discardFile()
                return false
            }
            recorder = r
            phase = .recording
            elapsed = 0
            levels = []
            lastSample = 0
            startedAt = Date()
            message = nil
            observe()
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            return true
        } catch {
            message = error.localizedDescription
            discardFile()
            return false
        }
    }

    func pause() {
        guard phase == .recording, let recorder else { return }
        recorder.pause()
        elapsed = recorder.currentTime
        phase = .paused
    }

    func resume() {
        guard phase == .paused, let recorder else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if recorder.record() {
            phase = .recording
        } else {
            message = "Could not resume recording."
        }
    }

    /// Stops and hands back the file (the caller moves it into place), its length and waveform.
    func finish() -> (url: URL, duration: TimeInterval, levels: [Float], startedAt: Date)? {
        guard phase != .idle else { return nil }
        let duration = recorder?.currentTime ?? elapsed
        teardown()
        guard let url else { return nil }
        self.url = nil
        let result = (url, max(duration, elapsed), levels, startedAt ?? Date())
        return result
    }

    /// Stops and deletes the file.
    func cancel() {
        guard phase != .idle else { return }
        teardown()
        discardFile()
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        phase = .idle
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
    }

    private func discardFile() {
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }

    private func tick() {
        guard let recorder, phase == .recording else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        let level = VoiceMemoWaveform.level(decibels: recorder.averagePower(forChannel: 0))
        // One point per tenth of a second of audio, whatever the timer's pace (it can lag in the background).
        while lastSample + 1 / Self.samplesPerSecond <= elapsed {
            levels.append(level)
            lastSample += 1 / Self.samplesPerSecond
        }
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let began = raw.flatMap(AVAudioSession.InterruptionType.init) == .began
            MainActor.assumeIsolated {
                guard let self, began, self.phase == .recording else { return }
                // the system has stopped the input: show it paused, the user resumes
                self.pause()
                self.message = "Paused by an interruption."
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase != .idle else { return }
                self.pause()
                self.message = "Audio restarted: the recording so far is kept."
            }
        })
    }
}

// MARK: Player

/// Plays one memo with scrubbing, ±15 s and speed (0.5×–2×, pitch kept).
@MainActor @Observable
final class VoiceMemoPlayer {
    private(set) var loadedID: UUID?
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var speed: Float = 1
    /// Played to the end (the music may resume).
    @ObservationIgnored var onFinish: (@MainActor () -> Void)?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var interruption: NSObjectProtocol?

    /// Loads (without playing) the memo's audio.
    func load(_ url: URL, id: UUID) {
        guard loadedID != id || player == nil else { return }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.enableRate = true
            p.rate = speed
            p.prepareToPlay()
            player = p
            loadedID = id
            duration = p.duration
            currentTime = 0
        } catch {
            player = nil
            loadedID = nil
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        player?.rate = s
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard let player else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {}
        if currentTime >= duration - 0.05 { player.currentTime = 0 }
        player.rate = speed
        guard player.play() else { return }
        isPlaying = true
        startTimer()
        if interruption == nil {
            interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                                                  queue: .main) { [weak self] n in
                let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let began = raw.flatMap(AVAudioSession.InterruptionType.init) == .began
                MainActor.assumeIsolated {
                    if began { self?.pause() }
                }
            }
        }
    }

    func pause() {
        player?.pause()
        if let player { currentTime = player.currentTime }
        stopTimer()
        isPlaying = false
    }

    func seek(to t: TimeInterval) {
        let target = min(max(0, t), duration)
        player?.currentTime = target
        currentTime = target
    }

    func skip(_ delta: TimeInterval) {
        seek(to: VoiceMemoPlayback.seek(from: currentTime, by: delta, duration: duration))
    }

    func stop() {
        pause()
        player?.stop()
        player = nil
        loadedID = nil
        currentTime = 0
        duration = 0
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if isPlaying && !player.isPlaying {
            // reached the end
            currentTime = duration
            stopTimer()
            isPlaying = false
            onFinish?()
        }
    }
}

// MARK: Files

enum VoiceMemoFiles {
    /// Length and waveform of an audio file, read off the main thread. nil if it cannot be decoded.
    nonisolated static func analyze(_ url: URL, points: Int = VoiceMemoWaveform.maxStoredPoints) async -> (duration: TimeInterval, levels: [Float])? {
        await Task.detached(priority: .utility) { () -> (duration: TimeInterval, levels: [Float])? in
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let format = file.processingFormat
            let frames = file.length
            guard frames > 0, format.sampleRate > 0 else { return (0, []) }
            let duration = Double(frames) / format.sampleRate
            let buckets = max(1, min(points, Int(frames)))
            var peaks = [Float](repeating: 0, count: buckets)
            let chunk: AVAudioFrameCount = 32_768
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return (duration, []) }
            var position: Int64 = 0
            while position < frames {
                do { try file.read(into: buffer, frameCount: chunk) } catch { break }
                let n = Int(buffer.frameLength)
                if n == 0 { break }
                if let data = buffer.floatChannelData?[0] {
                    for i in 0..<n {
                        let b = Int((position + Int64(i)) * Int64(buckets) / frames)
                        let v = abs(data[i])
                        if b < buckets, v > peaks[b] { peaks[b] = v }
                    }
                }
                position += Int64(n)
            }
            return (duration, peaks.map { min(1, $0) })
        }.value
    }

    /// Writes the kept parts of `source` to `destination` (.m4a), in order.
    nonisolated static func export(_ source: URL, segments: [ClosedRange<TimeInterval>], to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let out = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VoiceMemoError.unreadable
        }
        var cursor = CMTime.zero
        for seg in segments {
            let start = CMTime(seconds: seg.lowerBound, preferredTimescale: 44_100)
            let end = CMTime(seconds: seg.upperBound, preferredTimescale: 44_100)
            let range = CMTimeRange(start: start, end: end)
            try out.insertTimeRange(range, of: track, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw VoiceMemoError.exportFailed
        }
        try? FileManager.default.removeItem(at: destination)
        try await session.export(to: destination, as: .m4a)
    }
}

enum VoiceMemoError: LocalizedError {
    case unreadable
    case exportFailed
    case transcriptionUnavailable(String)
    case speechNotAllowed

    var errorDescription: String? {
        switch self {
        case .unreadable: return "This recording can't be read."
        case .exportFailed: return "The edited recording couldn't be saved."
        case .transcriptionUnavailable(let lang): return "On-device transcription isn't available for \(lang) on this iPhone."
        case .speechNotAllowed: return "Allow Speech Recognition for nowfrog in Settings to transcribe."
        }
    }
}
