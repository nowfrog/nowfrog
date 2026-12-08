import AVFoundation
import NowfrogCore
import os

/// Audio output (port of `SF/src/platform/audioEngine.ts`): AVAudioEngine with two decks, each
/// player → EQ (SF's per-voice lowshelf / high-pass / low-pass, idle until AutoMix DJ uses them) → mixer (the deck
/// volume, SF's per-voice gain) → main mixer. A track is a file on disk: the downloaded file, or the stream downloaded
/// whole in 4 MiB Range blocks into a temporary file.
///
/// Everything is timed on the host clock in seconds (SF's AudioContext clock): a deck starts with
/// `play(at:)` START_LEAD_SEC ahead, so "position τ is heard at startedAt + (τ − startOffset)" holds and both decks of
/// a transition are placed sample-accurately. Deck volumes follow `ParamAutomation` timelines (the same curves SF gives
/// Web Audio), written to the mixers by a 5 ms timer off the main thread; the timer also reports the transition's
/// clock phases, which the engine turns into `start`, `mid`, `done` in order.
///
/// Transitions: crossfade (equal-power curves) and gapless (the next deck starts at the end of the current buffer).
/// DJ plans are refused (false): the controller falls back to the clean crossfade.
@MainActor
final class AudioEngine: MixingOutput {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "audio")
    /// Same 20-minute cap as Spotifrog's memory budget for a single track (m4a 128 kbps ≈ 1 MB/min).
    static let maxBytes = 60 * 1024 * 1024
    /// SF GAIN_RAMP_SEC: steady gain changes.
    static let gainRampSec = 0.05
    /// SF FADE_OUT_SEC: a sounding deck that must go is faded, never cut.
    static let fadeOutSec = 0.03

    /// The current track ended by itself (not stopped, not taken over by a transition).
    var onEnded: (@MainActor (_ trackId: String) -> Void)?
    var onTransition: (@MainActor (TransitionEvent) -> Void)?
    var onInterrupted: (@MainActor () -> Void)?
    var onResumeAllowed: (@MainActor () -> Void)?
    var onRouteLost: (@MainActor () -> Void)?
    /// A downloaded track's file on disk (offline playback); nil = stream it.
    var localFile: (@MainActor (_ trackId: String) -> URL?)?
    /// The downloaded file could not be opened: the downloader re-queues it (SF markMissing).
    var onLocalFileUnreadable: (@MainActor (_ trackId: String) -> Void)?

    private let engine = AVAudioEngine()
    private let decks: [Deck]
    /// Deck of the current track (the one `position` refers to until `mid`).
    private var current: Deck
    private var transition: Transition?
    private let stream: @Sendable (String) async throws -> StreamInfo
    private let invalidate: @Sendable (String) async -> Void
    private let session: URLSession
    /// Bumped by every load: an older load stops at its next step and never takes a deck (latest tap wins).
    private var loadToken = 0
    /// Bumped by every preload or load.
    private var preloadToken = 0
    private var observers: [NSObjectProtocol] = []
    private var sessionActive = false
    /// Spectrum of the final mix for Cover Pulse and Sound Waves (SF AnalyserNode).
    private let spectrum = SpectrumTap()
    /// Volume timelines and the transition clock watch, read by the timer thread.
    private let ticker = GainTicker()

    init(stream: @escaping @Sendable (String) async throws -> StreamInfo,
         invalidate: @escaping @Sendable (String) async -> Void,
         session: URLSession = .shared) {
        self.stream = stream
        self.invalidate = invalidate
        self.session = session
        decks = [Deck(), Deck()]
        current = decks[0]
        for d in decks {
            engine.attach(d.player)
            engine.attach(d.eq)
            engine.attach(d.mixer)
            engine.connect(d.player, to: d.eq, format: nil)
            engine.connect(d.eq, to: d.mixer, format: nil)
            engine.connect(d.mixer, to: engine.mainMixerNode, format: nil)
            ticker.register(d.id, mixer: d.mixer)
        }
        ticker.onPhase = { [weak self] in self?.pollTransition() }
        observe()
    }

    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    private var spare: Deck { decks[0] === current ? decks[1] : decks[0] }

    private func deck(holding id: String) -> Deck? { decks.first { $0.trackId == id && $0.file != nil } }

    // MARK: loading

    func load(_ track: Track) async throws {
        loadToken += 1
        preloadToken += 1
        let token = loadToken
        dropTransition()
        if let d = deck(holding: track.id) {
            // preloaded (or still the current one): promoted, no download
            if d !== current {
                halt(current)
                current = d
            }
            halt(d)
            d.offset = 0
            setGain(d, d.gain, rampSec: 0)
            try prepareOutput()
            return
        }
        halt(current)
        let fetched = try await fetch(track) { [weak self] in token == self?.loadToken }
        guard token == loadToken else { fetched.discard(); throw CancellationError() }
        halt(current)
        // an empty deck takes it, so the track just left stays loaded (going back is instant); else the current one
        let target = spare.file == nil ? spare : current
        if target !== current { current = target }
        target.take(fetched, id: track.id)
        setGain(target, 1, rampSec: 0)
        try prepareOutput()
    }

    func preload(_ track: Track) async throws {
        if deck(holding: track.id) != nil { return }
        preloadToken += 1
        let token = preloadToken
        let fetched = try await fetch(track) { [weak self] in token == self?.preloadToken }
        guard token == preloadToken else { fetched.discard(); throw CancellationError() }
        let target = spare
        // never the deck of a transition in progress (the controller preloads the third track after `done`)
        guard transition == nil || transition?.next !== target else { fetched.discard(); throw CancellationError() }
        halt(target)
        target.take(fetched, id: track.id)
    }

    func isLoaded(_ trackId: String) async -> Bool { deck(holding: trackId) != nil }

    func durationOf(_ trackId: String) async -> Double? { deck(holding: trackId)?.duration }

    func release(_ trackId: String) async {
        guard let d = deck(holding: trackId) else { return }
        if let tr = transition, tr.phase == .mid, current === d, tr.nextId != trackId {
            return   // the outgoing track after `mid` finishes its fade: its deck keeps the file until `done`
        } else if let tr = transition, tr.nextId == trackId, tr.phase != .mid, current !== d {
            abortTransition(tr)   // the incoming track is not the displayed one yet: it never plays
        } else if current === d || displayDeck === d {
            stopAll()
        }
        if !d.playing { d.clear() }
    }

    /// File of `track`: the download on disk, else the stream into a temporary file. `isNeeded` false = superseded.
    private func fetch(_ track: Track, isNeeded: @escaping @MainActor () -> Bool) async throws -> Fetched {
        // a downloaded track plays from disk before any network
        if let local = localFile?(track.id) {
            // only a file that cannot be opened is "missing" (re-downloaded); a session or engine failure is a normal
            // play error and must never cost the user the download (e.g. airplane mode during a call)
            if let f = try? AVAudioFile(forReading: local) { return Fetched(file: f, url: local, owned: false) }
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
        do {
            return Fetched(file: try AVAudioFile(forReading: tmp), url: tmp, owned: true)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    private func prepareOutput() throws {
        try activateSession()
        if !engine.isRunning { try engine.start() }
    }

    // MARK: transport

    /// Starts (or resumes) the current track where it stands, and arms the pending transition.
    func play() async {
        guard current.file != nil, !current.playing else { return }
        do {
            try prepareOutput()
            startDeck(current, at: Self.now() + AutoMixSchedule.startLeadSec)
        } catch {
            Self.log.error("play failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let tr = transition else { return }
        if !arm(tr) {
            // the music must not stop: no transition; after `mid` the current track for the controller is the new one
            if tr.phase == .mid { finishWithIncoming(tr) } else { abortTransition(tr) }
        }
    }

    func pause() async { pauseDecks() }

    func stop() async {
        loadToken += 1
        preloadToken += 1
        stopAll()
    }

    func seek(to seconds: Double) async {
        guard seconds.isFinite else { return }
        // a seek cancels the transition: the track of `position` stays
        cancelKeepingDisplayed(restoreGain: true)
        let d = current
        guard d.file != nil else { return }
        let target = min(max(0, seconds), max(0, d.duration - 0.05))
        if d.playing {
            halt(d)
            d.offset = target
            startDeck(d, at: Self.now() + AutoMixSchedule.startLeadSec)
        } else {
            d.offset = target
        }
    }

    var position: Double { displayDeck.position(at: Self.now()) }

    var duration: Double { displayDeck.duration }

    func setTrackGain(_ gain: Double) async {
        guard gain.isFinite, gain >= 0 else { return }
        current.gain = gain
        // during a transition the plan's ramps rule; the value holds if it is cancelled
        if transition?.times != nil { return }
        setGain(current, gain, rampSec: Self.gainRampSec)
    }

    // MARK: transitions

    func scheduleTransition(nextId: String, plan: TransitionPlan) async -> Bool {
        if let existing = transition {
            // a transition already begun (on the clock or with its event) is never replaced
            let begun = existing.phase != .pending || (existing.times.map { Self.now() >= $0.startAt } ?? false)
            if begun { return false }
            abortTransition(existing)
        }
        let cur = current
        guard cur.file != nil, let next = deck(holding: nextId), next !== cur else { return false }
        // the position a late plan can start from includes the new source's start lead
        let pos = cur.position(at: Self.now()) + (cur.playing ? AutoMixSchedule.startLeadSec : 0)
        guard let span = AutoMixSchedule.normalizeTransition(plan, pos, cur.duration, next.duration) else { return false }
        cur.gain = span.outGain
        halt(next)
        next.gain = span.inGain
        next.offset = span.inOffsetSec
        let tr = Transition(nextId: nextId, next: next, span: span)
        transition = tr
        // paused, or waiting for the start: armed by play()
        if cur.playing && !arm(tr) {
            if transition === tr { abortTransition(tr) }
            return false
        }
        return transition === tr
    }

    func cancelTransition(restoreGain: Bool) async { cancelKeepingDisplayed(restoreGain: restoreGain) }

    /// SF armTransition (crossfade and gapless): places the new deck and the curves on the clock from the current
    /// deck's anchor. False if the transition could not be armed (then nothing of it sounds).
    private func arm(_ tr: Transition) -> Bool {
        let cur = current
        guard cur.playing, cur.file != nil else { return false }
        disarm(tr)
        let span = tr.span
        let anchor = SourceAnchor(ctxTime: cur.startedAt, offsetSec: cur.startOffset)
        if span.kind != .gapless && anchor.offsetSec >= span.outStartSec + span.durationSec {
            // the source restarts already past the end of the transition: none (after `mid` the new track stays)
            if tr.phase == .mid { finishWithIncoming(tr) } else { dropTransition() }
            return true
        }
        let next = tr.next
        next.gain = span.inGain
        let times = AutoMixSchedule.transitionTimes(span, anchor)
        tr.times = times
        next.offset = times.inOffsetSec
        startDeck(next, at: times.inStartAt)
        switch span.kind {
        case .crossfade:
            let outCurve = AutoMixSchedule.equalPowerCurve(.out, span.outGain, from: times.rampFrom)
            let inCurve = AutoMixSchedule.equalPowerCurve(.in, span.inGain, from: times.rampFrom)
            applyCurve(next, inCurve, from: times.inStartAt, to: times.doneAt, rampIn: false)
            applyCurve(cur, outCurve, from: times.inStartAt, to: times.doneAt, rampIn: true)
        case .gapless:
            setGain(cur, span.outGain, rampSec: Self.gainRampSec)
        }
        ticker.watch(startAt: times.startAt, midAt: times.midAt, doneAt: times.doneAt, reached: tr.phase.order)
        return true
    }

    private func disarm(_ tr: Transition) { ticker.unwatch() }

    /// Emits the events due up to `target`, in order; a listener may close or replace the transition meanwhile.
    private func advance(_ tr: Transition, to target: TransitionPhaseReached) {
        var reached = tr.phase.order
        while reached < target.order {
            guard transition === tr else { return }
            reached += 1
            let p = TransitionPhaseReached(order: reached)
            tr.phase = p
            onTransition?(TransitionEvent(p == .start ? .start : .mid, nextId: tr.nextId))
        }
    }

    /// The clock reached a phase boundary (timer) or a deck ended: emits what is due.
    private func pollTransition() {
        guard let tr = transition, let times = tr.times else { return }
        switch AutoMixSchedule.phaseAt(times, Self.now()) {
        case .done: completeTransition(tr)
        case .mid: advance(tr, to: .mid)
        case .start: advance(tr, to: .start)
        case .pending: break
        }
    }

    /// SF completeTransition: closes the transition with the new track (events still missing, old deck freed, the new
    /// deck current). Before the planned end (seek, cancel after `mid`) the ramps stop and the gain goes to its steady
    /// value, or stays where it is with `restoreGain` false (play or stop follow at once).
    private func completeTransition(_ tr: Transition, restoreGain: Bool = true) {
        guard transition === tr else { return }
        advance(tr, to: .mid)
        guard transition === tr else { return }
        let early = tr.times.map { Self.now() < $0.doneAt } ?? false
        disarm(tr)
        transition = nil
        let out = current
        if early { fadeOut(out) } else { halt(out) }
        let next = tr.next
        current = next
        if early && next.playing {
            if restoreGain { setGain(next, next.gain, rampSec: Self.gainRampSec) } else { holdGain(next) }
        }
        onTransition?(TransitionEvent(.done, nextId: tr.nextId))
        guard current === next else { return }
        if tr.nextEnded, let id = next.trackId { onEnded?(id) }
    }

    /// SF abortTransition: keeps the current track; the new deck stops (before its start it never sounds) and the
    /// gain goes back to steady (a short ramp if the transition had begun). No event.
    private func abortTransition(_ tr: Transition, restoreGain: Bool = true) {
        guard transition === tr else { return }
        let times = tr.times
        disarm(tr)
        transition = nil
        fadeOut(tr.next)
        let cur = current
        guard let times, cur.playing else { return }
        let started = Self.now() >= times.startAt
        if restoreGain { setGain(cur, cur.gain, rampSec: started ? Self.gainRampSec : 0) } else { holdGain(cur) }
    }

    /// SF dropTransition: removes the transition without touching the current track (play or stop follow).
    private func dropTransition() {
        guard let tr = transition else { return }
        disarm(tr)
        transition = nil
        fadeOut(tr.next)
    }

    /// SF finishWithIncoming: after `mid` the controller already moved to the new track, so a transition that cannot go
    /// on is closed with it anyway (started now if it is not playing; as ended if it cannot start).
    private func finishWithIncoming(_ tr: Transition) {
        guard transition === tr else { return }
        let next = tr.next
        if next.playing {
            setGain(next, next.gain, rampSec: Self.gainRampSec)
        } else if !tr.nextEnded {
            if next.file != nil {
                setGain(next, next.gain, rampSec: 0)
                startDeck(next, at: Self.now() + AutoMixSchedule.startLeadSec)
            } else {
                tr.nextEnded = true
            }
        }
        completeTransition(tr)
    }

    /// Cancel keeping the track of `position`: before `mid` the outgoing one, after it the incoming one.
    private func cancelKeepingDisplayed(restoreGain: Bool) {
        guard let tr = transition else { return }
        if tr.phase == .mid { completeTransition(tr, restoreGain: restoreGain) } else { abortTransition(tr, restoreGain: restoreGain) }
    }

    /// The track `position` refers to: the incoming one from `mid` on.
    private var displayDeck: Deck { transition.flatMap { $0.phase == .mid ? $0.next : nil } ?? current }

    // MARK: decks

    private func startDeck(_ d: Deck, at when: Double) {
        guard let f = d.file else { return }
        d.scheduleToken += 1
        let token = d.scheduleToken
        d.player.stop()
        let rate = f.processingFormat.sampleRate
        let offset = min(max(0, d.offset), d.duration)
        let frame = AVAudioFramePosition(offset * rate)
        let count = AVAudioFrameCount(max(0, f.length - frame))
        d.startOffset = offset
        d.startedAt = when
        d.playing = true
        // SF startVoice: the source starts at the deck's steady gain (curves applied afterwards replace it)
        setGain(d, d.gain, rampSec: 0)
        if count > 0 {
            Self.scheduleSegment(d.player, f, from: frame, count: count) { [weak self, weak d] in
                Task { @MainActor in
                    guard let self, let d, token == d.scheduleToken else { return }
                    self.sourceEnded(d)
                }
            }
        }
        d.player.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: when)))
        if count == 0 { Task { @MainActor [weak self, weak d] in if let self, let d, token == d.scheduleToken { self.sourceEnded(d) } } }
    }

    /// Stops a deck at once, keeping its position as the offset to restart from (SF haltVoice).
    private func halt(_ d: Deck) {
        if d.playing { d.offset = d.position(at: Self.now()) }
        d.playing = false
        d.scheduleToken += 1
        d.player.stop()
    }

    /// Stops a sounding deck with a FADE_OUT_SEC ramp (a deck not started yet stops at once, never sounding).
    private func fadeOut(_ d: Deck) {
        let now = Self.now()
        guard d.playing, now >= d.startedAt else {
            halt(d)
            return
        }
        d.offset = d.position(at: now)
        d.playing = false
        d.scheduleToken += 1
        let token = d.scheduleToken
        setGain(d, 0, rampSec: Self.fadeOutSec)
        Task { @MainActor [weak d] in
            try? await Task.sleep(for: .milliseconds(Int(Self.fadeOutSec * 1000) + 10))
            guard let d, token == d.scheduleToken else { return }
            d.player.stop()
        }
    }

    private func stopAll() {
        dropTransition()
        for d in decks { halt(d) }
    }

    /// Pause: both decks of a transition stop and are re-armed by play() (SF pause).
    private func pauseDecks() {
        if let tr = transition, let times = tr.times, Self.now() >= times.doneAt { completeTransition(tr) }
        halt(current)
        if let tr = transition {
            halt(tr.next)
            disarm(tr)
        }
    }

    /// SF handleSourceEnded for crossfade and gapless.
    private func sourceEnded(_ d: Deck) {
        if let tr = transition {
            if d === current && tr.times != nil {
                // end of the outgoing source (gapless, or the buffer before the planned end): `done`
                completeTransition(tr)
                return
            }
            if d === tr.next {
                // the incoming track is already over (very short track): closed with the transition
                d.playing = false
                d.offset = d.duration
                tr.nextEnded = true
                return
            }
            if d === current && tr.phase == .mid {
                d.playing = false
                d.offset = d.duration
                finishWithIncoming(tr)
                return
            }
            if d === current { dropTransition() }
        }
        guard d === current, let id = d.trackId else { return }
        d.playing = false
        d.offset = d.duration
        onEnded?(id)
    }

    // MARK: gains

    /// SF setParam on a deck volume: from the current value to `value` in `rampSec` (at once if 0).
    private func setGain(_ d: Deck, _ value: Double, rampSec: Double) {
        ticker.update(d.id) { $0.rampFromCurrent(to: value, now: Self.now(), rampSec: rampSec) }
    }

    /// The deck volume stays where it is (ramps cancelled).
    private func holdGain(_ d: Deck) { setGain(d, ticker.value(d.id, at: Self.now()), rampSec: 0) }

    /// SF applyCurve: the curve from `from` to `to`; before `from` it is curve[0]. With `rampIn` (a deck already
    /// sounding) it gets there from the current value in GAIN_RAMP_SEC (at most until `from`), with no step.
    private func applyCurve(_ d: Deck, _ curve: [Float], from: Double, to: Double, rampIn: Bool) {
        let now = Self.now()
        ticker.update(d.id) { p in
            let start = p.value(at: now)
            p.cancel(from: -Double.infinity)
            let rampEnd = min(now + Self.gainRampSec, from)
            if rampIn && rampEnd > now {
                p.set(start, at: now)
                p.linearRamp(to: Double(curve[0]), at: rampEnd)
            } else {
                p.set(Double(curve[0]), at: now)
            }
            if !(rampIn && rampEnd >= from) { p.set(Double(curve[0]), at: from) }
            p.curve(curve, from: from, to: to)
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

    // MARK: analysis (SF analyzeTrack)

    /// AutoMix analysis of a loaded track: its file is read again in blocks off the main thread (a second reader, the
    /// playing one is not disturbed). nil if the track is not loaded or is freed before its file can be opened.
    func analyzeTrack(_ trackId: String) async throws -> TrackAnalysis? {
        guard let url = deck(holding: trackId)?.url else { return nil }
        do {
            return try await Self.analyzeFile(url)
        } catch {
            if deck(holding: trackId) == nil { return nil }   // freed meanwhile (its temporary file is gone)
            throw error
        }
    }

    private nonisolated static func analyzeFile(_ url: URL) async throws -> TrackAnalysis {
        try await Task.detached(priority: .utility) {
            let f = try AVAudioFile(forReading: url)
            let format = f.processingFormat
            let analyzer = try AutoMixAnalysis.createAnalyzer(sampleRate: format.sampleRate,
                                                             durationSec: Double(f.length) / format.sampleRate)
            let block: AVAudioFrameCount = 16_384
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { throw CancellationError() }
            while f.framePosition < f.length {
                try Task.checkCancellation()
                try f.read(into: buffer, frameCount: block)
                let n = Int(buffer.frameLength)
                guard n > 0, let channels = buffer.floatChannelData else { break }
                let left = UnsafeBufferPointer(start: channels[0], count: n)
                let right = format.channelCount > 1 ? UnsafeBufferPointer(start: channels[1], count: n) : nil
                try analyzer.push(left, right)
            }
            return try analyzer.finish()
        }.value
    }

    // MARK: spectrum (SF setAnalysisEnabled / readSpectrum)

    /// Turns the spectrum reading on or off; off (at start), nothing taps the mix.
    func setAnalysisEnabled(_ on: Bool) { spectrum.setEnabled(on, node: engine.mainMixerNode) }

    /// The 128 bins of the mix heard now; false (bins untouched) if the analysis is off or nothing sounds.
    func readSpectrum(_ out: inout [UInt8]) -> Bool {
        guard engine.isRunning, decks.contains(where: \.playing) else { return false }
        return spectrum.read(&out)
    }

    // MARK: session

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
                    // the position freezes where the system stopped us; play() re-arms the transition
                    self.pauseDecks()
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
                // the engine stopped itself (new output route): the decks stop where they were and start again, with
                // the transition re-armed from there (as a pause and a resume)
                let wasPlaying = self.current.playing
                self.pauseDecks()
                if !self.engine.isRunning { try? self.engine.start() }
                if wasPlaying { Task { await self.play() } }
            }
        })
    }
}

/// One deck: player → EQ → mixer, with the track loaded in it and its place on the clock.
@MainActor
private final class Deck {
    let id = UUID()
    let player = AVAudioPlayerNode()
    /// SF per-voice filters: lowshelf 180 Hz, high-pass, low-pass; bypassed at rest.
    let eq: AVAudioUnitEQ
    /// The deck volume (SF per-voice gain).
    let mixer = AVAudioMixerNode()
    private(set) var trackId: String?
    private(set) var file: AVAudioFile?
    private(set) var url: URL?
    private var owned = false
    /// Steady gain (the one the deck goes back to when a transition is cancelled).
    var gain = 1.0
    /// Position to start from when not playing.
    var offset = 0.0
    /// Started on the clock (possibly in the future) and not stopped.
    var playing = false
    /// Host time (s) at which `startOffset` is heard.
    var startedAt = 0.0
    var startOffset = 0.0
    /// Bumped by every start and stop: a completion from an older schedule is ignored.
    var scheduleToken = 0

    init() {
        eq = AVAudioUnitEQ(numberOfBands: 3)
        let shelf = eq.bands[0]
        shelf.filterType = .lowShelf
        shelf.frequency = 180
        shelf.gain = 0
        eq.bands[1].filterType = .highPass
        eq.bands[2].filterType = .lowPass
        for b in eq.bands { b.bypass = true }
    }

    var duration: Double {
        guard let f = file else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// SF voicePosition: before the scheduled start, the start point.
    func position(at now: Double) -> Double {
        guard playing else { return offset }
        if now <= startedAt { return startOffset }
        return min(max(0, startOffset + (now - startedAt)), duration)
    }

    func take(_ f: Fetched, id: String) {
        clear()
        file = f.file
        url = f.url
        owned = f.owned
        trackId = id
        offset = 0
        gain = 1
    }

    /// Forgets the track; a temporary file of the stream is deleted (a downloaded file never).
    func clear() {
        if let url, owned { try? FileManager.default.removeItem(at: url) }
        file = nil
        url = nil
        owned = false
        trackId = nil
        offset = 0
    }
}

/// A loaded file waiting for a deck.
private struct Fetched {
    let file: AVAudioFile
    let url: URL
    let owned: Bool
    func discard() { if owned { try? FileManager.default.removeItem(at: url) } }
}

/// SF Transition (crossfade and gapless).
@MainActor
private final class Transition {
    let nextId: String
    let next: Deck
    let span: TransitionSpan
    var phase = TransitionPhaseReached.pending
    var times: TransitionTimes?
    /// The incoming track ended before `done` (very short track).
    var nextEnded = false
    init(nextId: String, next: Deck, span: TransitionSpan) { self.nextId = nextId; self.next = next; self.span = span }
}

/// The phase a transition has reached, by events emitted.
private enum TransitionPhaseReached: Int {
    case pending = 0, start, mid
    var order: Int { rawValue }
    init(order: Int) { self = TransitionPhaseReached(rawValue: min(2, max(0, order))) ?? .pending }
}

/// Deck volume timelines and the transition's clock phases, read every 5 ms by a timer off the main thread: each
/// mixer gets its timeline's value at the current host time; crossing a phase boundary calls `onPhase` on the main actor.
/// The timer runs only while something changes (a ramp not over, a transition armed).
private final class GainTicker: @unchecked Sendable {
    private struct Entry {
        let mixer: AVAudioMixerNode
        var automation = ParamAutomation(1)
        /// End of the timeline's last event: after it the value no longer changes.
        var busyUntil = -Double.infinity
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private var phases: (startAt: Double, midAt: Double, doneAt: Double, reached: Int)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.nowfrog.app.gains", qos: .userInteractive)
    @MainActor var onPhase: (@MainActor () -> Void)?

    func register(_ id: UUID, mixer: AVAudioMixerNode) {
        lock.lock()
        entries[id] = Entry(mixer: mixer)
        lock.unlock()
    }

    func value(_ id: UUID, at t: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.automation.value(at: t) ?? 1
    }

    /// Changes a timeline; the mixer gets the new value at once (no wait for the next tick).
    func update(_ id: UUID, _ change: (inout ParamAutomation) -> Void) {
        let now = AudioEngineClock.now()
        lock.lock()
        guard var e = entries[id] else { lock.unlock(); return }
        change(&e.automation)
        e.busyUntil = e.automation.endTime
        entries[id] = e
        let v = Float(max(0, e.automation.value(at: now)))
        let mixer = e.mixer
        lock.unlock()
        mixer.outputVolume = v
        start()
    }

    func watch(startAt: Double, midAt: Double, doneAt: Double, reached: Int) {
        lock.lock()
        phases = (startAt, midAt, doneAt, reached)
        lock.unlock()
        start()
    }

    func unwatch() {
        lock.lock()
        phases = nil
        lock.unlock()
    }

    private func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        t.setEventHandler(handler: Self.tickHandler(self))
        timer = t
        t.resume()
    }

    /// The handler runs on the timer queue: formed outside the main actor (Swift 6 executor check).
    private nonisolated static func tickHandler(_ ticker: GainTicker) -> @Sendable () -> Void {
        { [weak ticker] in ticker?.tick() }
    }

    private nonisolated func tick() {
        let now = AudioEngineClock.now()
        var writes: [(AVAudioMixerNode, Float)] = []
        var phaseCrossed = false
        lock.lock()
        var busy = false
        // a timeline is written until a tick after its last event (its final value lands), then left alone
        for e in entries.values where now <= e.busyUntil + 0.02 {
            writes.append((e.mixer, Float(max(0, e.automation.value(at: now)))))
            busy = true
        }
        if let p = phases {
            busy = true
            let phase = now >= p.doneAt ? 3 : now >= p.midAt ? 2 : now >= p.startAt ? 1 : 0
            if phase > p.reached {
                phases?.reached = phase
                phaseCrossed = true
            }
        }
        if !busy {
            timer?.cancel()
            timer = nil
        }
        lock.unlock()
        for (m, v) in writes { m.outputVolume = v }
        if phaseCrossed { Self.notifyPhase(self) }
    }

    private nonisolated static func notifyPhase(_ ticker: GainTicker) {
        Task { @MainActor [weak ticker] in ticker?.onPhase?() }
    }
}

/// Host clock in seconds, from any thread.
private enum AudioEngineClock {
    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

/// Carries the downloaded bytes out of the @Sendable retry closure (written once, read after it returns).
private final class DataBox: @unchecked Sendable { var data = Data() }
