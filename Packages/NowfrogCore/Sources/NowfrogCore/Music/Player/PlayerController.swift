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

public enum PlayerStatus: String, Sendable { case idle, loading, playing, paused, error }

public struct PlayerState: Equatable, Sendable {
    public var queue = PlayQueue.empty
    public var status: PlayerStatus = .idle
    public var errorMessage: String?
    public init() {}
}

/// Core of Spotifrog's player (`SF/src/core/player/controller.ts`), v1: queue, play/pause/next/previous, repeat and
/// shuffle, play recording (provisional row at start, final values at close), interruptions. AutoMix, radio refill,
/// snapshots and downloads come in later phases.
public actor PlayerController {
    private struct Session { let track: Track; let startedAt: Int64; let context: PlayContext?; var playId: Int64? }

    private let library: MusicLibrary
    private let output: AudioOutput
    private let now: @Sendable () -> Int64
    private var session: Session?
    /// Bumped by every user action: a load that finishes after a newer action is discarded.
    private var generation = 0
    public private(set) var state = PlayerState()
    private var observers: [UUID: AsyncStream<PlayerState>.Continuation] = [:]

    public init(library: MusicLibrary, output: AudioOutput, now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.library = library; self.output = output; self.now = now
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
        let q = PlayQueue.start(tracks, at: startAt, context: context, shuffle: shuffle)
        set { $0.queue = q }
        await startCurrent()
    }

    public func next() async {
        await closeSession(.skip)
        set { $0.queue = $0.queue.advance(.skip) }
        await startCurrent()
    }

    public func trackEnded() async {
        await closeSession(.ended)
        set { $0.queue = $0.queue.advance(.ended) }
        await startCurrent()
    }

    public func previous() async {
        let r = state.queue.goBack(positionSec: await output.position)
        if r.restart {
            await output.seek(to: 0)
            return
        }
        await closeSession(.skip)
        set { $0.queue = r.queue }
        await startCurrent()
    }

    public func pause() async {
        guard state.status == .playing else { return }
        await output.pause()
        set { $0.status = .paused }
    }

    public func resume() async {
        guard state.status == .paused, state.queue.current != nil else { return }
        await output.play()
        set { $0.status = .playing }
    }

    public func togglePlayPause() async { state.status == .playing ? await pause() : await resume() }

    public func seek(to seconds: Double) async { await output.seek(to: max(0, seconds)) }

    /// Phone call, Siri, another app: pause and save the listening so far (the row is updated again at the real close).
    public func interrupted() async {
        guard state.status == .playing else { return }
        await output.pause()
        set { $0.status = .paused }
        if let s = session {
            let (track, record) = await record(for: s, reason: nil)
            try? await library.finishPlay(s.playId, track, record)
        }
    }

    public func cycleRepeat() { set { $0.queue = $0.queue.cycleRepeat() } }
    public func setShuffle(_ on: Bool) { set { $0.queue = $0.queue.setShuffle(on) } }
    public func playNext(_ tracks: [Track]) { set { $0.queue = $0.queue.playNext(tracks) } }
    public func addToQueue(_ tracks: [Track]) { set { $0.queue = $0.queue.addToQueue(tracks) } }
    public func removeUpcoming(_ i: Int) { set { $0.queue = $0.queue.removeUpcoming(i) } }
    public func moveUpcoming(from: Int, to: Int) { set { $0.queue = $0.queue.moveUpcoming(from: from, to: to) } }

    // MARK: sessions

    private func startCurrent() async {
        generation += 1
        let gen = generation
        guard let track = state.queue.current else {
            await output.stop()
            set { $0.status = .idle }
            return
        }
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
        var s = Session(track: track, startedAt: now(), context: context, playId: nil)
        session = s
        set { $0.status = .playing }
        s.playId = try? await library.startPlay(track, startedAt: s.startedAt, context: context)
        if session?.startedAt == s.startedAt && session?.track.id == track.id { session?.playId = s.playId }
    }

    /// `reason == nil`: interim save (interruption) — never a skip.
    private func record(for s: Session, reason: AdvanceReason?) async -> (Track, Play) {
        let engineDuration = await output.duration
        let duration = s.track.durationSec > 0 ? Double(s.track.durationSec) : engineDuration
        let listened = reason == .ended && duration > 0 ? duration : await output.position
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
        try? await library.finishPlay(s.playId, track, p)
    }
}
