import Foundation

/// What the controller needs from the audio engine (App/Music/Audio/AudioEngine.swift implements it).
public protocol AudioOutput: Sendable {
    func load(_ track: Track) async throws
    func play() async
    func pause() async
    func stop() async
    func seek(to seconds: Double) async
    var position: Double { get async }
    /// Decoded duration (0 = unknown yet).
    var duration: Double { get async }
}

/// Where plays are written (MusicLibrary in the app).
public protocol PlayStore: Sendable {
    func startPlay(_ t: Track, startedAt: Int64, context: PlayContext?) async throws -> Int64
    func finishPlay(_ playId: Int64?, _ t: Track, _ p: Play) async throws
}

extension MusicLibrary: PlayStore {}

public enum PlayerStatus: String, Sendable { case idle, loading, playing, paused, error }

public struct PlayerState: Equatable, Sendable {
    public var queue = PlayQueue.empty
    public var status: PlayerStatus = .idle
    public var errorMessage: String?
    /// A transition has started in the engine and has not ended or been cancelled (SF `mixing`: rainbow waves).
    public var mixing = false
    /// Kind of the next transition for the Queue (SF `upcomingTransition`); nil = none or not known.
    public var upcomingTransition: UpcomingTransition?
    /// Why of the next transition for the Queue (SF `upcomingReason`).
    public var upcomingReason: TransitionReason?
    public init() {}
}

/// Core of Spotifrog's player (`SF/src/core/player/controller.ts`): queue, play/pause/next/previous, repeat and
/// shuffle, play recording (provisional row at start, final values at close), interruptions, and the queue extension
/// of radio and autoplay (SF "allungamento della coda"). AutoMix and snapshots come in later phases.
///
/// Extension: when at most `refillWhenRemaining` context tracks are left (no Repeat) the extender is asked for the next
/// batch, one request at a time. An empty answer is not asked again for the same queue; a refused one is retried at the
/// next track start, at the end of the queue and with Play. At the end of the queue with a request in flight the player
/// waits on the last track in `loading`. Requests carry `extendToken`: play, refreshGenerated and a dropAutoplay
/// followed by requestExtension supersede them, and a late answer is discarded.
public actor PlayerController {
    private struct Session {
        let track: Track
        let startedAt: Int64
        let context: PlayContext?
        /// Writes the provisional row; closing waits for it (Spotifrog's ordered write queue).
        let start: Task<Int64?, Never>
        /// Position frozen at pause/interruption: a stopped engine cannot be asked any more.
        var pausedAt: Double?
    }

    private let library: PlayStore
    private let output: AudioOutput
    private let now: @Sendable () -> Int64
    private var session: Session?
    /// Bumped by every action that supersedes a load: a load that finishes after it is discarded.
    private var generation = 0
    public private(set) var state = PlayerState()
    private var observers: [UUID: AsyncStream<PlayerState>.Continuation] = [:]

    /// SF `REFILL_WHEN_REMAINING`: an extension is asked when at most this many context tracks are left.
    public static let refillWhenRemaining = 3
    /// SF `MAX_PLAYED_IN_RADIO`: a radio can last hours, only the last played tracks are kept.
    static let maxPlayedInRadio = 200

    /// Empty (or refused) answer of the extender for a queue: same context length and context.
    private struct EmptyExtension { let length: Int; let context: PlayContext?; let failed: Bool }

    private let extender: (any QueueExtender)?
    /// Token of the extensions: an answer with a superseded token is discarded.
    private var extendToken = 0
    /// An extension is in flight (at most one at a time).
    private var extending = false
    /// Progressive number of the extension requests.
    private var extendSeq = 0
    /// Autoplay batches of the requests up to this number are discarded (asked before dropAutoplay).
    private var autoplayDroppedUpTo = 0
    /// Last empty answer: not asked again for the same queue.
    private var emptyFor: EmptyExtension?
    /// The queue ended with an extension in flight: `current` stays the last track, status `loading`.
    private var waitingAtEnd = false
    /// Extension requests by number, until applied (tests wait on them).
    private var extensionTasks: [Int: Task<Void, Never>] = [:]

    /// - Parameter extender: extends the queue (radio and autoplay); without, the queue ends where it ends.
    public init(library: PlayStore, output: AudioOutput, extender: (any QueueExtender)? = nil,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.library = library; self.output = output; self.extender = extender; self.now = now
    }

    /// Extension requests made so far.
    var extensionRequests: Int { extendSeq }

    /// Waits until request `seq` (1-based) has been answered and applied.
    func waitForExtension(_ seq: Int) async {
        if let task = extensionTasks[seq] { await task.value }
    }

    public func updates() -> AsyncStream<PlayerState> {
        let (stream, cont) = AsyncStream<PlayerState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observers[id] = cont
        cont.yield(state)
        cont.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func set(_ change: (inout PlayerState) -> Void) {
        change(&state)
        for c in observers.values { c.yield(state) }
    }

    // MARK: actions

    public func play(_ tracks: [Track], startAt: Int, context: PlayContext, shuffle: Bool = false) async {
        await closeSession(.skip)
        var q = PlayQueue.start(tracks, at: startAt, context: context, shuffle: shuffle)
        q.repeatMode = state.queue.repeatMode   // SF playTracks keeps Repeat
        resetExtension()
        set { $0.queue = q }
        await startCurrent()
    }

    public func next() async {
        if state.queue.current == nil && state.queue.advance(.skip).current == nil {
            await resumeEndedQueue()
            return
        }
        await closeSession(.skip)
        let advanced = state.queue.advance(.skip)
        if advanced.current == nil {
            await reachEnd(advanced)
            return
        }
        set { $0.queue = advanced }
        await startCurrent()
    }

    public func trackEnded() async {
        await closeSession(.ended)
        let advanced = state.queue.advance(.ended)
        if advanced.current == nil {
            await reachEnd(advanced)
            return
        }
        set { $0.queue = advanced }
        await startCurrent()
    }

    public func previous() async {
        let r = state.queue.goBack(positionSec: await currentPosition())
        if r.restart {
            await seek(to: 0)
            return
        }
        await closeSession(.skip)
        set { $0.queue = r.queue }
        await startCurrent()
    }

    /// Pause; while loading it cancels the start (Spotifrog's pauseInternal), and play loads again.
    public func pause() async {
        switch state.status {
        case .playing:
            let pos = await output.position
            session?.pausedAt = pos
            await output.pause()
            set { $0.status = .paused }
        case .loading:
            generation += 1
            await output.stop()
            set { $0.status = .paused }
        default:
            break
        }
    }

    public func resume() async {
        if state.status == .idle {
            await resumeEndedQueue()   // Play on an ended queue asks the extension again
            return
        }
        guard state.status == .paused, state.queue.current != nil else { return }
        guard session != nil else {
            await startCurrent()   // the start was cancelled while loading
            return
        }
        session?.pausedAt = nil
        await output.play()
        set { $0.status = .playing }
    }

    /// Play again after a failed load.
    public func retry() async {
        guard state.status == .error, state.queue.current != nil else { return }
        await startCurrent()
    }

    public func togglePlayPause() async {
        switch state.status {
        case .playing, .loading: await pause()
        case .paused: await resume()
        case .error: await retry()
        case .idle: await resumeEndedQueue()
        }
    }

    public func seek(to seconds: Double) async {
        let s = max(0, seconds)
        await output.seek(to: s)
        if session?.pausedAt != nil { session?.pausedAt = s }
    }

    /// Phone call, Siri, another app: pause and save the listening so far (the row is updated again at the real close).
    public func interrupted() async {
        guard state.status == .playing else {
            if state.status == .loading { await pause() }
            return
        }
        await pause()
        if let s = session {
            let (track, record) = await record(for: s, reason: nil)
            let id = await s.start.value
            try? await library.finishPlay(id, track, record)
        }
    }

    public func cycleRepeat() { updateQueue(state.queue.cycleRepeat()) }
    public func setShuffle(_ on: Bool) { updateQueue(state.queue.setShuffle(on)) }
    public func playNext(_ tracks: [Track]) { updateQueue(state.queue.playNext(tracks)) }
    public func addToQueue(_ tracks: [Track]) { updateQueue(state.queue.addToQueue(tracks)) }
    public func removeUpcoming(_ i: Int) { updateQueue(state.queue.removeUpcoming(i)) }
    public func moveUpcoming(from: Int, to: Int) { updateQueue(state.queue.moveUpcoming(from: from, to: to)) }

    /// The user changed the queue: fewer tracks may be left (or Repeat is off), the extension is checked.
    private func updateQueue(_ q: PlayQueue) {
        if q == state.queue { return }
        set { $0.queue = q }
        maybeExtend()
    }

    /// The generated tracks (radio, autoplay) after the next one are no longer valid (the Familiar ↔ Unknown slider
    /// moved): they are cut and a new batch is asked. Waiting at the end without a new request, the wait ends.
    public func refreshGenerated() async {
        resetExtension()
        updateQueue(state.queue.trimGenerated())
        if !maybeExtend() && waitingAtEnd { await finishWaitAtEnd() }
    }

    /// Autoplay off: every autoplay track still to play leaves the queue and the autoplay batches already asked are
    /// discarded. The current track ends, then the queue stops; a radio does not change.
    public func dropAutoplay() {
        autoplayDroppedUpTo = extendSeq
        updateQueue(state.queue.dropAutoplay())
    }

    /// Autoplay on: forgets the empty answers and asks an extension if needed, without cutting anything.
    public func requestExtension() {
        // the request in flight, if asked before dropAutoplay, would bring a batch to discard: a new one is made
        if extending && extendSeq <= autoplayDroppedUpTo { resetExtension() } else { emptyFor = nil }
        maybeExtend()
    }

    // MARK: queue extension

    /// New queue or generated tracks to redo: the answers on their way no longer count, nor the empty answers.
    private func resetExtension() {
        extendToken += 1
        extending = false
        emptyFor = nil
    }

    /// After a refused extension it is retried (network back?); an empty answer stays valid for the same queue.
    private func forgetFailedExtension() {
        if emptyFor?.failed == true { emptyFor = nil }
    }

    /// Asks an extension for `q` if, with a started track and without Repeat, at most `refillWhenRemaining` context
    /// tracks are left, none is in flight and this queue had no empty answer. True if an extension is now in flight.
    @discardableResult
    private func maybeExtend(_ queue: PlayQueue? = nil) -> Bool {
        let q = queue ?? state.queue
        guard let extender, q.repeatMode == .off else { return false }
        if extending { return true }
        guard q.current != nil, q.remainingInContext <= Self.refillWhenRemaining else { return false }
        if let e = emptyFor, e.length == q.original.count, e.context == q.context { return false }
        let token = extendToken
        extendSeq += 1
        let seq = extendSeq
        extending = true
        extensionTasks[seq] = Task {
            let result: QueueExtension?
            do { result = try await extender.extend(q) } catch { result = nil }
            await self.settleExtension(token: token, seq: seq, requested: q, result: result)
        }
        return true
    }

    private func settleExtension(token: Int, seq: Int, requested: PlayQueue, result: QueueExtension?) async {
        defer { extensionTasks[seq] = nil }
        guard token == extendToken else { return }   // superseded by play, refreshGenerated or requestExtension
        extending = false
        var result = result
        // asked before dropAutoplay: an autoplay batch counts as an empty answer
        if let r = result, r.autoplay, seq <= autoplayDroppedUpTo { result = QueueExtension(tracks: [], autoplay: true) }
        await applyExtension(requested, result)
    }

    /// Outcome of an extension asked for `requested`; nil = the extender refused. With Repeat turned on meanwhile the
    /// batch is discarded. No maybeExtend here: the next track started asks if needed (no chain).
    private func applyExtension(_ requested: PlayQueue, _ result: QueueExtension?) async {
        if let result, !result.tracks.isEmpty {
            if state.queue.repeatMode == .off {
                var next = state.queue.appendToContext(result.tracks, autoplay: result.autoplay)
                if next.context?.type == .radio { next = next.trimPlayed(keep: Self.maxPlayedInRadio) }
                set { $0.queue = next }
            }
        } else {
            emptyFor = EmptyExtension(length: requested.original.count, context: requested.context, failed: result == nil)
        }
        if waitingAtEnd { await finishWaitAtEnd() }
    }

    /// The queue ended (no next track; `current` is still the last one). With an extension in flight or one that can be
    /// asked (a refused one is retried) the player waits on the last track in `loading`; otherwise idle.
    private func reachEnd(_ ended: PlayQueue) async {
        forgetFailedExtension()
        if maybeExtend() {
            await waitAtEnd()
            return
        }
        set { $0.queue = ended }
        await goIdle()
    }

    /// Waits for the extension on the last track: engine stopped.
    private func waitAtEnd() async {
        generation += 1
        waitingAtEnd = true
        set { $0.status = .loading; $0.errorMessage = nil }
        await output.stop()
    }

    /// End of the wait: on to the added tracks, if any, otherwise idle.
    private func finishWaitAtEnd() async {
        waitingAtEnd = false
        let advanced = state.queue.advance(.ended)
        set { $0.queue = advanced }
        if advanced.current != nil { await startCurrent() } else { await goIdle() }
    }

    /// Play or Next on an ended queue (idle, no track): back on the last track and the extension is asked again (a
    /// refused one is retried); if it cannot be, everything stays as it is.
    private func resumeEndedQueue() async {
        let q = state.queue
        guard extender != nil, state.status == .idle, q.current == nil, !q.order.isEmpty else { return }
        let back = q.goBack(positionSec: 0).queue
        guard back.current != nil else { return }
        forgetFailedExtension()
        guard maybeExtend(back) else { return }
        set { $0.queue = back }
        await waitAtEnd()
    }

    private func goIdle() async {
        generation += 1
        waitingAtEnd = false
        set { $0.status = .idle; $0.errorMessage = nil }
        await output.stop()
    }

    // MARK: sessions

    private func currentPosition() async -> Double {
        if let p = session?.pausedAt { return p }
        return await output.position
    }

    private func startCurrent() async {
        guard let track = state.queue.current else {
            await goIdle()
            return
        }
        generation += 1
        let gen = generation
        waitingAtEnd = false
        set { $0.status = .loading; $0.errorMessage = nil }
        do {
            try await output.load(track)
            guard gen == generation else { return }
            await output.play()
            guard gen == generation else { return }
        } catch {
            guard gen == generation else { return }
            set { $0.status = .error; $0.errorMessage = error.localizedDescription }
            return
        }
        let context = state.queue.playContext
        let startedAt = now()
        let library = self.library
        let start = Task<Int64?, Never> { try? await library.startPlay(track, startedAt: startedAt, context: context) }
        session = Session(track: track, startedAt: startedAt, context: context, start: start, pausedAt: nil)
        set { $0.status = .playing }
        // at every start a refused extension is retried; an empty answer for the same queue is not
        forgetFailedExtension()
        maybeExtend()
        // the row is visible in Recent when play returns; a Next meanwhile waits for the same write (one row)
        _ = await start.value
    }

    /// `reason == nil`: interim save (interruption) — never a skip.
    private func record(for s: Session, reason: AdvanceReason?) async -> (Track, Play) {
        let engineDuration = await output.duration
        let duration = s.track.durationSec > 0 ? Double(s.track.durationSec) : engineDuration
        let position: Double
        if let p = s.pausedAt { position = p } else { position = await output.position }
        let listened = reason == .ended && duration > 0 ? duration : position
        let durInt = Int(duration.rounded())
        let p = Play(trackId: s.track.id, startedAt: s.startedAt, listenedSec: listened,
                     counted: Listen.isCounted(listenedSec: listened, durationSec: durInt),
                     skipped: reason.map { Listen.isSkip(listenedSec: listened, durationSec: durInt, reason: $0) } ?? false,
                     contextType: s.context?.type.rawValue, contextId: s.context?.id)
        var saved = s.track
        if saved.durationSec <= 0 && duration > 0 { saved.durationSec = durInt }
        return (saved, p)
    }

    private func closeSession(_ reason: AdvanceReason) async {
        guard let s = session else { return }
        session = nil
        let (track, p) = await record(for: s, reason: reason)
        let id = await s.start.value
        try? await library.finishPlay(id, track, p)
    }
}
