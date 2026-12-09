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
    /// Kind of the next transition for the Queue (SF `upcomingTransition`), only with AutoMix Safe or Full; nil = none
    /// or not known.
    public var upcomingTransition: UpcomingTransition?
    /// Why of the next transition for the Queue (SF `upcomingReason`).
    public var upcomingReason: TransitionReason?
    public init() {}
}

/// AutoMix dependencies (SF `PlayerAutomix`): the analysis cache, the analysis of a loaded track and the saved style
/// memory. Without them the player goes from one track to the next as before: no transition, no volume leveling.
/// The Playback settings arrive with `PlayerController.setPlaybackSettings`.
public struct PlayerAutomix: Sendable {
    /// Cached analysis (MusicLibrary.analysis); nil if missing.
    public var getAnalysis: @Sendable (_ trackId: String) async throws -> TrackAnalysis?
    /// Saves an analysis just computed.
    public var saveAnalysis: @Sendable (_ trackId: String, _ a: TrackAnalysis) async throws -> Void
    /// Computes the analysis of a track loaded in the output; nil if it is no longer loaded.
    public var analyze: @Sendable (_ trackId: String) async throws -> TrackAnalysis?
    /// Saved style memory (AutoMixVariety.serializeMixMemory); nil if none. Read once at creation.
    public var loadMixMemory: (@Sendable () async throws -> String?)?
    /// Saves the style memory (at the start of every transition with a style); errors are ignored.
    public var saveMixMemory: (@Sendable (String) async throws -> Void)?
    /// Unexpected error in the analysis queue (the queue goes on).
    public var onError: (@Sendable (Error) -> Void)?

    public init(getAnalysis: @escaping @Sendable (String) async throws -> TrackAnalysis?,
                saveAnalysis: @escaping @Sendable (String, TrackAnalysis) async throws -> Void,
                analyze: @escaping @Sendable (String) async throws -> TrackAnalysis?,
                loadMixMemory: (@Sendable () async throws -> String?)? = nil,
                saveMixMemory: (@Sendable (String) async throws -> Void)? = nil,
                onError: (@Sendable (Error) -> Void)? = nil) {
        self.getAnalysis = getAnalysis; self.saveAnalysis = saveAnalysis; self.analyze = analyze
        self.loadMixMemory = loadMixMemory; self.saveMixMemory = saveMixMemory; self.onError = onError
    }
}

/// Core of Spotifrog's player (`SF/src/core/player/controller.ts`): queue, play/pause/next/previous, repeat and
/// shuffle, play recording (provisional row at start, final values at close), interruptions, the queue extension
/// of radio and autoplay (SF "allungamento della coda") and the transitions between tracks (AutoMix).
///
/// Extension: when at most `refillWhenRemaining` context tracks are left (no Repeat) the extender is asked for the next
/// batch, one request at a time. An empty answer is not asked again for the same queue; a refused one is retried at the
/// next track start, at the end of the queue and with Play. At the end of the queue with a request in flight the player
/// waits on the last track in `loading`. Requests carry `extendToken`: play, refreshGenerated and a dropAutoplay
/// followed by requestExtension supersede them, and a late answer is discarded.
///
/// Transitions (with a MixingOutput and the AutoMix dependencies), only when a track ends by itself. State machine of
/// `planned` (SF):
/// - none → `scheduled`: the next track is preloaded and the planner gives a plan (gapless in an album in order, even
///   with Off); planned at once with the analyses there are, and again when they arrive, when the queue, the next
///   track, Repeat/Shuffle or the settings change and after a seek. A new plan cancels the old one first.
/// - `scheduled` → `started` (event `start`): the outgoing play is closed with the seconds so far, never a skip.
/// - `started` → `mid` (event `mid`): the queue moves to the new track, which becomes `activeId` with the plan's gain;
///   its play opens. If the queue changed meanwhile and its next is no longer that track, the queue wins: its track
///   starts at once, without transition.
/// - `mid` → none (event `done`): the outgoing track is freed, the one after is preloaded and the next transition is
///   prepared.
/// - Next, previous, choosing a track, seek, play/stop: cancelTransition before the usual behaviour (after `mid` the
///   engine closes it on the new track); when play or stop follow at once, without restoring the gain.
/// Volume leveling (Crossfade, AutoMix, Full AutoMix): every track starts with gainFor of its analysis (1 if missing);
/// in an album in order every track uses the gain of the run's first track (`albumRun`).
///
/// Engine events reach `transitionEvent` and `trackEnded` in the order the engine emitted them (the app feeds them
/// through one stream). Actor calls can interleave where SF was synchronous: planning runs one at a time, and every
/// step after an await checks that nothing superseded it.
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

    /// Transition scheduled in the engine, as the controller sees it (SF `PlannedTransition`).
    private struct Planned {
        enum Phase { case scheduled, started, mid }
        let id: Int
        let fromId: String
        let nextId: String
        let plan: TransitionPlan
        var phase: Phase
    }

    private let library: PlayStore
    private let output: AudioOutput
    /// The output as a two-track mixer; nil = one track at a time (no preload, no transition).
    private let mixer: MixingOutput?
    private let automix: PlayerAutomix?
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
    /// SF PRELOAD_BEFORE_END_SEC / _LEVELING_SEC / _DJ_SEC: the next track is preloaded this long before the end
    /// (Off, Crossfade, AutoMix Safe and Full): the analysis of the next track must arrive before the transition.
    static let preloadBeforeEndSec = 30.0
    static let preloadBeforeEndLevelingSec = 60.0
    static let preloadBeforeEndDjSec = 120.0
    /// SF MAX_ANALYSES_IN_MEMORY.
    static let maxAnalysesInMemory = 300
    /// SF REPLAN_MIN_LEAD_SEC: a scheduled transition starting within this is not replaced by a different plan.
    static let replanMinLeadSec = 1.0
    /// SF DJ_RETRY_MARGIN_SEC.
    static let djRetryMarginSec = 0.25
    /// SF ANALYSIS_LOOKUP_TIMEOUT_MS: longest wait for the cached analysis before a track starts.
    static let analysisLookupTimeoutMs = 500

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

    // MARK: transitions state (SF controller)

    private var settings = PlaybackSettings.defaults
    /// Track handed to the output with play (playing or paused); nil when the output is stopped.
    private var activeId: String?
    /// Tracks loaded in the output by this controller.
    private var loadedIds: Set<String> = []
    /// Preloads in flight, by id (shared by the start and the preload).
    private var loading: [String: Task<Void, Error>] = [:]
    /// Last track a preload was tried for (once per track).
    private var preloadedFor: String?
    private var planned: Planned?
    private var plannedSeq = 0
    /// Incoming track of a transition cancelled after `mid`: the engine's `done` for it is already handled here and
    /// arrives after the call that cancelled it (the events come through a queue; in SF it is synchronous). Dropped
    /// once; any `start` clears it (a new transition's events begin with `start`).
    private var staleDone: (nextId: String, id: Int)?
    /// Gain applied to the current track in the output (always 1 with Off).
    private var appliedGain = 1.0
    /// Leveling on at the last check (the gain changes only when it is switched on or off).
    private var levelingOn = false
    /// Album in order: gain of the run's first track, per album context.
    private var albumRun: (key: String, gain: Double)?
    /// Known analyses (in-memory cache; `analysisOrder` from the least recent).
    private var analyses: [String: TrackAnalysis] = [:]
    private var analysisOrder: [String] = []
    /// Analyses queued or running: never twice the same track.
    private var analyzing: Set<String> = []
    /// Analyses failed with an error: not retried.
    private var analysisFailed: Set<String> = []
    /// Analyses one at a time.
    private var analysisChain: Task<Void, Never>?
    /// Position of the current track where the speed is back to 1 after its DJ entry (SF settledSec).
    private var settledSec: Double?
    /// Retry of the transition after the DJ handoff.
    private var djRetry: Task<Void, Never>?
    /// Wait of the retry after a DJ handoff, in seconds (tests drive it by hand, as SF's fake timers).
    private var sleeper: @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
    func setSleeper(_ f: @escaping @Sendable (Double) async -> Void) { sleeper = f }
    /// A retry after the handoff is armed (SF tests: vi.getTimerCount()).
    var retryArmed: Bool { djRetry != nil }
    /// Recent styles and transition counter (AutoMixVariety).
    private var mixMemory = MixMemory.empty
    private var mixMemoryLoaded = false
    /// Planning runs one at a time; a request meanwhile runs it once more after.
    private var preparing = false
    private var prepareAgain = false

    /// - Parameter extender: extends the queue (radio and autoplay); without, the queue ends where it ends.
    /// - Parameter automix: transitions and volume leveling (needs an output that is a MixingOutput).
    public init(library: PlayStore, output: AudioOutput, extender: (any QueueExtender)? = nil, automix: PlayerAutomix? = nil,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.library = library; self.output = output; self.extender = extender; self.now = now
        mixer = output as? MixingOutput
        self.automix = mixer == nil ? nil : automix
        levelingOn = self.automix == nil ? false : PlaybackSettings.defaults.transition != .off
        if let load = self.automix?.loadMixMemory {
            Task { [weak self] in
                let raw = try? await load()
                await self?.applyLoadedMixMemory(raw ?? nil)
            }
        }
    }

    /// Saved style memory, read once: if a transition already updated it (slow read) the one in memory wins.
    private func applyLoadedMixMemory(_ raw: String?) {
        if mixMemory == .empty && !mixMemoryLoaded { mixMemory = AutoMixVariety.parseMixMemory(raw) }
        mixMemoryLoaded = true
    }

    /// Extension requests made so far.
    var extensionRequests: Int { extendSeq }

    /// Waits until request `seq` (1-based) has been answered and applied.
    func waitForExtension(_ seq: Int) async {
        if let task = extensionTasks[seq] { await task.value }
    }

    /// Waits for the analyses queued so far (tests).
    func waitForAnalyses() async {
        while let chain = analysisChain {
            await chain.value
            if analysisChain == nil || analyzing.isEmpty { break }
        }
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
        let before = state
        change(&state)
        // from the scheduled transition: true from `start` to its end or cancellation
        state.mixing = isMixing
        // the next transition depends on queue and status: recomputed only when they change
        if state.queue != before.queue || state.status != before.status {
            state.upcomingTransition = upcomingTransition()
            state.upcomingReason = upcomingReason(state.upcomingTransition)
        }
        for c in observers.values { c.yield(state) }
    }

    // MARK: actions

    public func play(_ tracks: [Track], startAt: Int, context: PlayContext, shuffle: Bool = false) async {
        await cancelPlanned(restoreGain: false)
        await closeSession(.skip)
        var q = PlayQueue.start(tracks, at: startAt, context: context, shuffle: shuffle)
        q.repeatMode = state.queue.repeatMode   // SF playTracks keeps Repeat
        resetExtension()
        set { $0.queue = q }
        await startCurrent()
    }

    public func next() async {
        // the new track starts at once: no transition (after `mid` the current track is already the incoming one);
        // play or stop follow, so the track left does not come back up
        await cancelPlanned(restoreGain: false)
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

    /// The current track ended by itself. `trackId` (from the engine) must be the active one; nil = the current one.
    public func trackEnded(_ trackId: String? = nil) async {
        if let trackId, trackId != activeId || state.status != .playing { return }
        // a transition believed scheduled fell in the engine (no events): normal end
        planned = nil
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
        // after `mid` queue and position are already the incoming track's
        let r = state.queue.goBack(positionSec: await currentPosition())
        // to another track play follows (the track left does not come back up); to the start of the same one it stays
        let abortedStart = await cancelPlanned(restoreGain: r.restart)
        if !r.restart {
            await closeSession(.skip)
            set { $0.queue = r.queue }
            await startCurrent()
            return
        }
        if state.status == .loading {
            await startCurrent()
            return
        }
        if abortedStart { reopenSession() }
        forgetDjEntry()
        await output.seek(to: 0)
        if session?.pausedAt != nil { session?.pausedAt = 0 }
        await prepareTransition()
    }

    /// Pause; while loading it cancels the start (Spotifrog's pauseInternal), and play loads again.
    public func pause() async {
        switch state.status {
        case .playing:
            generation += 1
            clearDjRetry()   // re-planned from play
            let pos = await output.position
            session?.pausedAt = pos
            set { $0.status = .paused }
            await output.pause()
        case .loading:
            generation += 1
            waitingAtEnd = false
            await stopEngine()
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
        guard state.status == .paused, let current = state.queue.current else { return }
        guard activeId == current.id else {
            await startCurrent()   // the start was cancelled while loading
            return
        }
        generation += 1
        let gen = generation
        session?.pausedAt = nil
        set { $0.status = .playing }
        // without a transition already begun the engine restarts on a plain source: no handoff to wait for
        if planned == nil || planned?.phase == .scheduled { forgetDjEntry() }
        await output.play()
        // a transition refused before the pause has no timer any more: re-planned at resume
        if gen == generation && planned == nil { await prepareTransition() }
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
        guard seconds.isFinite else { return }
        // the seek cancels the transition: after `mid` the incoming track stays (already current), before it the outgoing
        let abortedStart = await cancelPlanned(restoreGain: true)
        let s = max(0, seconds)
        await output.seek(to: s)
        if session?.pausedAt != nil { session?.pausedAt = s }
        if abortedStart { reopenSession() }
        forgetDjEntry()   // the seek restarts on a plain source, at speed 1
        // the engine also cancels a transition not started yet: re-planned from the new position
        await prepareTransition()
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

    /// Called about every second while playing (SF tick): the next track is preloaded near the end.
    public func tick() async {
        guard state.status == .playing, activeId != nil else { return }
        await maybePreload(await output.position)
    }

    /// Playback settings changed (SF handleSettings): gain of the current track and plan redone.
    public func setPlaybackSettings(_ s: PlaybackSettings) async {
        settings = s
        await prepareTransition()
    }

    public func cycleRepeat() async { await updateQueue(state.queue.cycleRepeat()) }
    public func setShuffle(_ on: Bool) async { await updateQueue(state.queue.setShuffle(on)) }
    public func playNext(_ tracks: [Track]) async { await updateQueue(state.queue.playNext(tracks)) }
    public func addToQueue(_ tracks: [Track]) async { await updateQueue(state.queue.addToQueue(tracks)) }
    public func removeUpcoming(_ i: Int) async { await updateQueue(state.queue.removeUpcoming(i)) }
    public func moveUpcoming(from: Int, to: Int) async { await updateQueue(state.queue.moveUpcoming(from: from, to: to)) }

    /// The user changed the queue: fewer tracks may be left (or Repeat is off), the extension is checked; the next
    /// track, Repeat or Shuffle may have changed, the plan is redone or cancelled.
    private func updateQueue(_ q: PlayQueue) async {
        if q == state.queue { return }
        set { $0.queue = q }
        maybeExtend()
        await prepareTransition()
    }

    /// The generated tracks (radio, autoplay) after the next one are no longer valid (the Familiar ↔ Unknown slider
    /// moved): they are cut and a new batch is asked. Waiting at the end without a new request, the wait ends.
    public func refreshGenerated() async {
        resetExtension()
        await updateQueue(state.queue.trimGenerated())
        if !maybeExtend() && waitingAtEnd { await finishWaitAtEnd() }
    }

    /// Autoplay off: every autoplay track still to play leaves the queue and the autoplay batches already asked are
    /// discarded. The current track ends, then the queue stops; a radio does not change.
    public func dropAutoplay() async {
        autoplayDroppedUpTo = extendSeq
        let dropped = state.queue.dropAutoplay()
        if dropped == state.queue { return }
        await updateQueue(dropped)
        await releaseUnneeded()
        // the incoming track, removed between `start` and `mid`: the engine cancelled the transition without events and
        // the outgoing track stays, with its play already closed (reopened) and the preload free
        if let p = planned, p.phase == .started, !loadedIds.contains(p.nextId) {
            planned = nil
            syncMixing()
            reopenSession()
            await prepareTransition()
        }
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
        await stopEngine(force: true)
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
        await stopEngine(force: true)
    }

    /// SF stopEngine: the transition goes too (no events); `force` stops the output even with nothing active.
    private func stopEngine(force: Bool = true) async {
        planned = nil
        forgetDjEntry()
        if activeId != nil || force { await output.stop() }
        activeId = nil
        syncMixing()
    }

    // MARK: sessions

    private func currentPosition() async -> Double {
        if let p = session?.pausedAt { return p }
        return await output.position
    }

    private func startCurrent() async {
        await cancelPlanned(restoreGain: false)   // play or stop always follow
        forgetDjEntry()                           // the engine restarts on a plain source
        guard let track = state.queue.current else {
            await goIdle()
            return
        }
        generation += 1
        let gen = generation
        waitingAtEnd = false
        if let s = session, s.track.id != track.id { await closeSession(.skip) }
        set { $0.status = .loading; $0.errorMessage = nil }
        // the cached analysis (for the gain) is read while the track loads; with Off it matters only in an album
        let lookup: Task<Void, Never>? = automix != nil && (leveling || albumKey(state.queue) != nil)
            ? Task { _ = await self.cachedAnalysis(track.id) } : nil
        do {
            // a preload of this track in flight: its result is used (a failed one is retried by load)
            if let pending = loading[track.id] { _ = try? await pending.value }
            guard gen == generation else { return }
            try await output.load(track)
            if let lookup { await Self.settle(lookup, withinMs: Self.analysisLookupTimeoutMs) }
            guard gen == generation else { return }
            loadedIds.insert(track.id)
            if let mixer, automix != nil {
                let gain = startGain(track, state.queue)
                levelingOn = leveling
                appliedGain = gain
                await mixer.setTrackGain(gain)
            }
            activeId = track.id
            await output.play()
            guard gen == generation else { return }
        } catch {
            guard gen == generation else { return }
            set { $0.status = .error; $0.errorMessage = error.localizedDescription }
            return
        }
        let start: Task<Int64?, Never>
        if let s = session, s.track.id == track.id {
            start = s.start
        } else {
            start = beginSession(track)
        }
        set { $0.status = .playing }
        // the current track is analysed at once (queued): at the preload of the next only that one is missing
        if leveling { requestAnalysis(track.id) }
        await releaseUnneeded()
        // at every start a refused extension is retried; an empty answer for the same queue is not
        forgetFailedExtension()
        maybeExtend()
        // the next track may be loaded already (e.g. back: the track left is now the next one)
        await prepareTransition()
        // the row is visible in Recent when play returns; a Next meanwhile waits for the same write (one row)
        _ = await start.value
    }

    /// Opens the play of `track` (provisional row written in the background).
    private func beginSession(_ track: Track) -> Task<Int64?, Never> {
        let context = state.queue.playContext
        let startedAt = now()
        let library = self.library
        let start = Task<Int64?, Never> { try? await library.startPlay(track, startedAt: startedAt, context: context) }
        session = Session(track: track, startedAt: startedAt, context: context, start: start, pausedAt: nil)
        return start
    }

    /// The current track plays without an open play (transition cancelled after `start` and before `mid`, by a seek or
    /// by "back" to the start): a new one opens. Wanted: in history the track appears twice (the part up to the start
    /// of the transition, already recorded, and the part heard after), rather than losing the rest of the listening.
    private func reopenSession() {
        guard session == nil, let current = state.queue.current, activeId == current.id else { return }
        _ = beginSession(current)
    }

    /// `reason == nil`: interim save (interruption, start of a transition) — never a skip.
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

    /// Start of a transition: the seconds heard so far, never a skip.
    private func closeSessionForTransition() async {
        guard let s = session else { return }
        session = nil
        let (track, p) = await record(for: s, reason: nil)
        let id = await s.start.value
        try? await library.finishPlay(id, track, p)
    }

    /// Resolves when `task` ends or after `ms`, whichever comes first (SF settleWithin).
    private static func settle(_ task: Task<Void, Never>, withinMs ms: Int) async {
        let once = ResumeOnce()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            once.set(c)
            Task { await task.value; once.resume() }
            Task { try? await Task.sleep(for: .milliseconds(ms)); once.resume() }
        }
    }

    // MARK: loading and preload

    /// Still needed: the current track or the next one.
    private func isNeeded(_ id: String) -> Bool {
        state.queue.current?.id == id || state.queue.peekNext?.id == id
    }

    /// Frees whatever is not the current or the next track.
    private func releaseUnneeded() async {
        guard let mixer else { return }
        for id in loadedIds where !isNeeded(id) {
            loadedIds.remove(id)
            await mixer.release(id)
        }
    }

    private func durationOf(_ t: Track) async -> Double {
        if t.durationSec > 0 { return Double(t.durationSec) }
        return await mixer?.durationOf(t.id) ?? 0
    }

    /// SF maybePreload: near the end of the current track the next one is loaded (once per track), then the transition
    /// is prepared.
    private func maybePreload(_ positionSec: Double) async {
        guard let mixer, let current = state.queue.current else { return }
        // during a transition the two tracks in memory are the outgoing and the incoming ones: the third after `done`
        if let p = planned, p.phase != .scheduled { return }
        let duration = await durationOf(current)
        let lead = smartMode ? Self.preloadBeforeEndDjSec : leveling ? Self.preloadBeforeEndLevelingSec : Self.preloadBeforeEndSec
        guard duration > 0, duration - positionSec <= lead else { return }
        guard let next = state.queue.peekNext, next.id != current.id else { return }
        if preloadedFor == next.id { return }
        if await mixer.isLoaded(next.id) { loadedIds.insert(next.id); return }
        preloadedFor = next.id
        let task = Task { try await mixer.preload(next) }
        loading[next.id] = task
        // an error here shows again (and is handled) when the track has to start
        let ok = (try? await task.value) != nil
        if loading[next.id] == task { loading[next.id] = nil }
        guard ok else { return }
        loadedIds.insert(next.id)
        if !isNeeded(next.id) {
            loadedIds.remove(next.id)
            await mixer.release(next.id)
            return
        }
        await prepareTransition()
    }

    // MARK: transitions (AutoMix)

    private var leveling: Bool { automix != nil && settings.transition != .off }
    /// AutoMix Safe or Full: candidate plan with the v3 analyses.
    private var smartMode: Bool { automix != nil && AutoMixSettings.transitionLevel(settings.transition) != nil }
    /// A transition is sounding: begun in the engine and not finished or cancelled.
    private var isMixing: Bool { planned.map { $0.phase != .scheduled } ?? false }

    /// Publishes at once the start or the end of a transition (rainbow waves), only if it changes.
    private func syncMixing() {
        if isMixing != state.mixing { set { _ in } }
    }

    /// SF upcomingTransition: from the plan scheduled from the current track to the next; `preparing` while the next is
    /// not loaded, an analysis of the two is running with the plan not started, or there is no plan yet.
    private func upcomingTransition() -> UpcomingTransition? {
        guard automix != nil else { return nil }
        guard settings.transition == .automix || settings.transition == .dj else { return nil }
        let q = state.queue
        guard let current = q.current, activeId == current.id, state.status == .playing || state.status == .paused else { return nil }
        // no next, or Repeat One (the next is the same track): no transition
        guard let next = q.peekNext, next.id != current.id else { return nil }
        let pending = analyzing.contains(current.id) || analyzing.contains(next.id)
        if let p = planned, p.fromId == current.id, p.nextId == next.id {
            return p.phase == .scheduled && pending ? .preparing : UpcomingTransition.of(p.plan)
        }
        return !loadedIds.contains(next.id) || pending ? .preparing : nil
    }

    /// SF upcomingReason: from the scheduled plan (v3 mix.reason, else the provisional DJ plan's djReason).
    private func upcomingReason(_ u: UpcomingTransition?) -> TransitionReason? {
        guard let u, u != .preparing, let plan = planned?.plan else { return nil }
        switch plan {
        case let .crossfade(p): return p.mix?.reason.map(TransitionReason.mix) ?? p.djReason.map(TransitionReason.dj)
        case let .dj(p): return p.mix?.reason.map(TransitionReason.mix)
        default: return nil
        }
    }

    /// Updates the next transition in the state if it changed (after a plan redone or an analysis finished).
    private func publishUpcoming() {
        let u = upcomingTransition()
        let r = upcomingReason(u)
        if u != state.upcomingTransition || r != state.upcomingReason {
            set { $0.upcomingTransition = u; $0.upcomingReason = r }
        }
    }

    private func clearDjRetry() {
        djRetry?.cancel()
        djRetry = nil
    }

    /// The current track restarts (start, seek, stop): no handoff to wait for any more.
    private func forgetDjEntry() {
        settledSec = nil
        clearDjRetry()
    }

    private func rememberAnalysis(_ id: String, _ a: TrackAnalysis) {
        analyses[id] = a
        analysisOrder.removeAll { $0 == id }
        analysisOrder.append(id)
        if analysisOrder.count > Self.maxAnalysesInMemory {
            analyses[analysisOrder.removeFirst()] = nil
        }
    }

    /// Analysis from memory or the library; nil if missing or the read fails.
    private func cachedAnalysis(_ id: String) async -> TrackAnalysis? {
        if let known = analyses[id] { return known }
        guard let automix else { return nil }
        guard let a = try? await automix.getAnalysis(id) else { return nil }
        rememberAnalysis(id, a)
        return a
    }

    /// Analysis of a loaded track: from the cache or computed from its file (and saved). With AutoMix Safe or Full a
    /// v1/v2 (no structure) is redone and the v3 replaces it. nil if no longer loaded.
    private func computeAnalysis(_ id: String, needStructure: Bool) async throws -> TrackAnalysis? {
        if let cached = await cachedAnalysis(id), hasStructure(cached) || !needStructure { return cached }
        guard let automix, loadedIds.contains(id) else { return nil }
        guard let a = try await automix.analyze(id) else { return nil }
        rememberAnalysis(id, a)
        let save = automix.saveAnalysis
        Task { try? await save(id, a) }
        return a
    }

    /// SF requestAnalysis: queued (one at a time) and never twice together; when it arrives the plan is redone.
    private func requestAnalysis(_ id: String) {
        guard let automix, !analyzing.contains(id), !analysisFailed.contains(id) else { return }
        // with AutoMix Safe or Full the v3 analyses are needed (rhythm and structure); with Crossfade any version
        let needStructure = smartMode
        if let known = analyses[id], hasStructure(known) || !needStructure { return }
        analyzing.insert(id)
        let previous = analysisChain
        let onError = automix.onError
        analysisChain = Task {
            await previous?.value
            await self.runAnalysis(id, needStructure: needStructure, onError: onError)
        }
    }

    private func runAnalysis(_ id: String, needStructure: Bool, onError: (@Sendable (Error) -> Void)?) async {
        var found: TrackAnalysis?
        do {
            found = try await computeAnalysis(id, needStructure: needStructure)
        } catch {
            analysisFailed.insert(id)
            onError?(error)
        }
        analyzing.remove(id)
        if found != nil { await prepareTransition() } else { publishUpcoming() }
    }

    /// Album in order: id of the album context if the current track belongs to it (shuffle off, not from Up Next).
    private func albumKey(_ q: PlayQueue) -> String? {
        guard let ctx = q.context, ctx.type == .album, !q.shuffle, !q.inUpNext, q.index >= 0, q.index < q.order.count else { return nil }
        let pos = q.order[q.index]
        if pos < q.autoplay.count && q.autoplay[pos] { return nil }
        return ctx.id ?? ""
    }

    /// Leveling gain of the current track `t`: gainFor of its analysis (1 if missing); in an album in order the gain
    /// of the run's first track, within the track's peak (without analysis at most 1). Updates the run.
    private func levelGain(_ t: Track, _ q: PlayQueue) -> Double {
        let a = analyses[t.id]
        guard let key = albumKey(q) else {
            albumRun = nil
            return AutoMixPlan.gainFor(a)
        }
        if albumRun?.key != key { albumRun = (key, AutoMixPlan.gainFor(a)) }
        return AutoMixPlan.capToPeak(albumRun?.gain ?? 1, a)
    }

    /// Gain `t` starts with (current in `q`): always 1 with Off.
    private func startGain(_ t: Track, _ q: PlayQueue) -> Double {
        let gain = levelGain(t, q)
        return leveling ? gain : 1
    }

    /// The current and the next track are two consecutive context tracks (no Up Next, no autoplay).
    private func contextPair(_ q: PlayQueue) -> Bool {
        if q.inUpNext || !q.upNext.isEmpty || q.index < 0 || q.order.isEmpty { return false }
        let nextPos = q.index + 1 < q.order.count ? q.index + 1 : 0
        let auto: (Int) -> Bool = { i in
            let o = q.order[i]
            return o < q.autoplay.count && q.autoplay[o]
        }
        return !auto(q.index) && !auto(nextPos)
    }

    private func planContext(_ q: PlayQueue) -> PlanContext {
        // a track from Up Next or from autoplay is not part of the album in order
        let type: String
        if let ctx = q.context {
            type = ctx.type == .album && !contextPair(q) ? "queue" : ctx.type.rawValue
        } else {
            type = "none"
        }
        let albumId = q.context?.type == .album ? q.context?.id : nil
        return PlanContext(type: type, albumId: albumId, shuffle: q.shuffle, repeatMode: q.repeatMode)
    }

    private func planTrack(_ t: Track) async -> PlanTrack {
        let decoded = await mixer?.durationOf(t.id)
        return PlanTrack(durationSec: decoded ?? Double(t.durationSec), analysis: analyses[t.id], albumId: t.albumId)
    }

    /// The plan from `fromId` starts within REPLAN_MIN_LEAD_SEC or is already past its start.
    private func startsSoon(_ plan: TransitionPlan, _ fromId: String) async -> Bool {
        guard state.status == .playing else { return false }
        let startSec: Double
        switch plan {
        case let .crossfade(p): startSec = p.outStartSec
        case let .dj(p): startSec = p.outStartSec
        default: startSec = await mixer?.durationOf(fromId) ?? .infinity
        }
        return await output.position >= startSec - Self.replanMinLeadSec
    }

    /// Schedules a plan in the engine and remembers it; false if the engine schedules nothing.
    private func schedule(_ fromId: String, _ nextId: String, _ plan: TransitionPlan) async -> Bool {
        guard let mixer else { return false }
        plannedSeq += 1
        let entry = Planned(id: plannedSeq, fromId: fromId, nextId: nextId, plan: plan, phase: .scheduled)
        planned = entry
        if await mixer.scheduleTransition(id: entry.id, nextId: nextId, plan: plan) { return true }
        if planned?.id == entry.id { planned = nil }
        return false
    }

    /// SF cancelPlanned: cancels the scheduled transition. After `mid` the engine closes it on the new track (already
    /// current in the queue): handled here as its `done`. True if it had begun but not reached `mid`: the outgoing
    /// track goes on, but its play was already closed (see reopenSession).
    @discardableResult
    private func cancelPlanned(restoreGain: Bool) async -> Bool {
        guard let p = planned, let mixer else { return false }
        await mixer.cancelTransition(restoreGain: restoreGain)
        if planned?.id == p.id { planned = nil }
        syncMixing()
        if p.phase == .mid {
            // the engine's `done` arrives later: what it would do is done here, and it is dropped
            staleDone = (p.nextId, p.id)
            publishUpcoming()
            let next = p.nextId
            Task { await self.afterTransition(next) }
        }
        return p.phase == .started
    }

    /// SF prepareTransition: computes the plan from the current track to the next (if loaded) and schedules it, or
    /// cancels the scheduled one if no longer wanted. A transition already begun is not touched.
    private func prepareTransition() async {
        if preparing {
            prepareAgain = true
            return
        }
        preparing = true
        repeat {
            prepareAgain = false
            await planTransitionNow()
        } while prepareAgain
        preparing = false
        // the plan (or its absence) is decided: the Queue shows the next transition
        publishUpcoming()
    }

    private func planTransitionNow() async {
        clearDjRetry()   // re-evaluated here: re-armed below if needed
        guard let mixer, automix != nil else { return }
        if let p = planned, p.phase != .scheduled { return }
        // gain of the current track (Off ↔ leveling) left behind, e.g. after a transition cancelled by a seek
        await syncLeveling()
        let gen = generation
        let q = state.queue
        guard let current = q.current, activeId == current.id, state.status == .playing || state.status == .paused else {
            await cancelPlanned(restoreGain: true)
            return
        }
        let upcoming = q.peekNext
        guard let next = upcoming, next.id != current.id, await mixer.isLoaded(next.id) else {
            await cancelPlanned(restoreGain: true)
            return
        }
        loadedIds.insert(next.id)
        if settings.transition != .off {
            requestAnalysis(next.id)
            requestAnalysis(current.id)
        }
        // DJ and v3 plans: the exit not before now (with the replan margin) nor before the end of the DJ entry's handoff
        let position = await output.position
        let notBefore = max(position + Self.replanMinLeadSec, settledSec.map { $0 + AutoMixDjSchedule.handoffSec } ?? -.infinity)
        let currentPlan = await planTrack(current)
        let nextPlan = await planTrack(next)
        guard gen == generation, state.queue == q else {
            prepareAgain = true   // superseded meanwhile: planned again with the new state
            return
        }
        let input = PlanInput(
            mode: settings.transition, fadeSec: Double(settings.fadeSec), current: currentPlan, next: nextPlan,
            context: planContext(q),
            albumRunGain: albumRun.flatMap { $0.key == albumKey(q) ? $0.gain : nil },
            currentGain: appliedGain,
            wrapsAround: q.repeatMode == .all && q.upNext.isEmpty && q.index + 1 >= q.order.count,
            notBeforeSec: notBefore,
            // the next track comes from Up Next / Play Next iff upNext is not empty (peekNext)
            nextFromUpNext: !q.upNext.isEmpty,
            mixMemory: mixMemory,
            // same seed while the counter does not change: a plan redone before the start stays the same
            seed: AutoMixVariety.transitionSeed(current.id, next.id, mixMemory.count))
        let plan = AutoMixPlan.planTransition(input)
        if case .none = plan {
            await cancelPlanned(restoreGain: true)
            return
        }
        let previous = planned.flatMap { $0.nextId == next.id && $0.fromId == current.id ? $0 : nil }
        if let previous {
            if previous.plan == plan { return }
            // the scheduled one is about to start, or the new one would already be late: the scheduled one stays
            if await startsSoon(previous.plan, previous.fromId) { return }
            if await startsSoon(plan, current.id) { return }
        }
        await cancelPlanned(restoreGain: true)
        if await schedule(current.id, next.id, plan) { return }
        // refused by the engine: the clean crossfade
        if let fallback = Self.fallbackPlan(plan, input), fallback != .none, await schedule(current.id, next.id, fallback) { return }
        // safety net: the engine refuses the new plan, the previous one is scheduled again (better than none)
        if let previous, await schedule(previous.fromId, previous.nextId, previous.plan) { return }
        await retryAfterHandoff()
    }

    /// SF fallbackPlan: a v3 plan (with `mix`) or the provisional dj one become today's AutoMix crossfade, with the
    /// echo of the outgoing track with Full AutoMix; other plans have no fallback.
    private static func fallbackPlan(_ plan: TransitionPlan, _ input: PlanInput) -> TransitionPlan? {
        var isDj = false
        if case .dj = plan { isDj = true }
        guard plan.mix != nil || isDj else { return nil }
        let clean = AutoMixPlan.planCleanCrossfade(input)
        return input.mode == .dj ? AutoMixPlan.withEchoOut(clean, input.current) : clean
    }

    /// SF retryAfterHandoff: the engine refused the transition out of a track entered in DJ before its handoff ended:
    /// retried with a timer at handoff end (estimated from the position, speed up to DJ_MAX_RATE_DELTA below 1).
    private func retryAfterHandoff() async {
        guard let settled = settledSec, state.status == .playing else { return }
        let left = settled + AutoMixDjSchedule.handoffSec - (await output.position)
        guard left > 0 else { return }
        let delay = (left / (1 - AutoMixDjPlan.djMaxRateDelta) + Self.djRetryMarginSec)
        let sleep = sleeper
        djRetry = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            await self.retryFired()
        }
    }

    private func retryFired() async {
        djRetry = nil
        await prepareTransition()
    }

    /// `mid`: the new track becomes the current one (queue, play, gain). False if the queue won.
    private func enterNext(_ p: Planned) async -> Bool {
        let advanced = state.queue.advance(.ended)
        guard let incoming = advanced.current, incoming.id == p.nextId, state.queue.current?.id == p.fromId else {
            // the queue changed with the transition begun: the queue wins, its track starts at once without transition
            planned = nil
            syncMixing()
            await closeSession(.skip)
            if advanced.current == nil {
                await reachEnd(advanced)
            } else if state.status == .paused {
                await stopEngine()
                set { $0.queue = advanced }
            } else {
                set { $0.queue = advanced }
                Task { await self.startCurrent() }
            }
            return false
        }
        activeId = incoming.id
        appliedGain = p.plan.inGain
        switch p.plan {
        case .crossfade, .dj:
            // outside an album in order (or Repeat All starting over): a new run starts here
            albumRun = albumKey(advanced).map { ($0, p.plan.inGain) }
        default:
            break
        }
        // entered in DJ: the next transition leaves only with the speed back to 1 (engine handoff)
        clearDjRetry()
        if case let .dj(dj) = p.plan { settledSec = AutoMixDjPlan.djSettlePositionSec(dj) } else { settledSec = nil }
        preloadedFor = nil
        set { $0.queue = advanced; $0.errorMessage = nil }
        _ = beginSession(incoming)
        forgetFailedExtension()
        maybeExtend()
        return true
    }

    /// SF syncLeveling: leveling switched on or off (Off ↔ Crossfade/AutoMix): the current track goes to the right gain
    /// (1 with Off). During a transition begun the plan's ramps rule: retried after `done`.
    private func syncLeveling() async {
        let on = leveling
        if on == levelingOn { return }
        guard let current = state.queue.current, activeId == current.id else {
            levelingOn = on   // the next start already uses the new setting
            return
        }
        if let p = planned, p.phase != .scheduled { return }
        levelingOn = on
        let gain = on ? levelGain(current, state.queue) : 1
        if gain == appliedGain { return }
        await cancelPlanned(restoreGain: true)   // the scheduled plan has the old gain as outGain: redone
        appliedGain = gain
        await mixer?.setTrackGain(gain)
    }

    /// After `done`: frees the outgoing track, preloads the one after and prepares the next transition.
    private func afterTransition(_ nextId: String) async {
        guard planned == nil, activeId == nextId, state.queue.current?.id == nextId else { return }
        await releaseUnneeded()
        await maybePreload(await currentPosition())
        await prepareTransition()
    }

    /// A transition with a v3 plan began: its style enters the memory (counter + 1), saved without waiting.
    private func rememberMix(_ plan: TransitionPlan) {
        guard let mix = plan.mix else { return }
        mixMemory = AutoMixVariety.rememberStyle(mixMemory, mix.style)
        mixMemoryLoaded = true
        guard let save = automix?.saveMixMemory else { return }
        let raw = AutoMixVariety.serializeMixMemory(mixMemory)
        Task { try? await save(raw) }
    }

    /// Transition events from the engine (SF handleTransition).
    public func transitionEvent(_ e: TransitionEvent) async {
        if e.type == .start {
            staleDone = nil
        } else if e.type == .done, let stale = staleDone, stale.nextId == e.nextId,
                  e.transitionId == nil || e.transitionId == stale.id {
            staleDone = nil
            return
        }
        // a transition no longer ours (cancelled, dropped, replaced): its id is not the planned one's
        guard let p = planned, e.nextId == p.nextId, e.transitionId == nil || e.transitionId == p.id else { return }
        if p.phase == .scheduled {
            planned?.phase = .started
            rememberMix(p.plan)
            syncMixing()
            await closeSessionForTransition()
        }
        if e.type == .start { return }
        guard var cur = planned, cur.id == p.id else { return }
        if cur.phase == .started {
            cur.phase = .mid
            planned = cur
            if !(await enterNext(cur)) { return }
        }
        if e.type == .mid { return }
        if planned?.id == p.id { planned = nil }
        publishUpcoming()
        syncMixing()
        let next = p.nextId
        Task { await self.afterTransition(next) }
    }
}

/// Resumes a continuation once, from whichever task gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    func set(_ c: CheckedContinuation<Void, Never>) {
        lock.lock()
        if done {
            lock.unlock()
            c.resume()
            return
        }
        continuation = c
        lock.unlock()
    }

    func resume() {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }
}
