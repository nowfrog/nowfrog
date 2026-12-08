import Foundation
import NowfrogCore
import Observation
import os

/// The Music world's engine room: library (SQLite in the app's private state folder), YouTube in JavaScriptCore,
/// stream cache, audio engine, player controller and Now Playing. Created lazily the first time Music opens.
@MainActor
@Observable
final class MusicService {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "music")

    let library: MusicLibrary
    let youtube: YouTubeClient
    let player: PlayerController
    /// Search state lives here so it survives the tab bar being rebuilt when the mini player appears.
    let searchModel = SearchModel()
    /// Navigation, sheets, toasts and hearts of the Spotifrog world (kept while nowfrog runs, like SF's tab stacks).
    @ObservationIgnored private(set) lazy var ui = MusicUI(music: self)
    private let engine: AudioEngine
    private var nowPlaying: NowPlaying?
    private(set) var state = PlayerState()
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private var resumeAfterInterruption = false

    static func open(stateDirectory: URL) async throws -> MusicService {
        let dir = stateDirectory.appendingPathComponent("music", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let library = try await MusicLibrary.open(path: dir.appendingPathComponent("library.sqlite").path)
        return try MusicService(library: library, youtube: YouTubeClient())
    }

    private init(library: MusicLibrary, youtube: YouTubeClient) throws {
        self.library = library
        self.youtube = youtube
        let cache = StreamCache(source: { id in try await youtube.stream(for: id) })
        let engine = AudioEngine(stream: { id in try await cache.get(id) }, invalidate: { id in await cache.invalidate(id) })
        self.engine = engine
        player = PlayerController(library: library, output: engine)
        wire(cache: cache)
    }

    private func wire(cache: StreamCache) {
        let player = self.player
        engine.onEnded = { Task { await player.trackEnded() } }
        engine.onInterrupted = { [weak self] in
            // loading counts as "was playing" (Spotifrog's handleInterruption)
            self?.resumeAfterInterruption = self?.state.status == .playing || self?.state.status == .loading
            Task { await player.interrupted() }
        }
        engine.onResumeAllowed = { [weak self] in
            guard let self, self.resumeAfterInterruption else { return }
            self.resumeAfterInterruption = false
            Task { await player.resume() }
        }
        engine.onRouteLost = { [weak self] in
            // headphones gone: never restart from the speaker after a call (Spotifrog clears the flag too)
            self?.resumeAfterInterruption = false
            Task { await player.pause() }
        }
        nowPlaying = NowPlaying(.init(
            play: { Task { await player.resume() } },
            pause: { Task { await player.pause() } },
            toggle: { Task { await player.togglePlayPause() } },
            next: { Task { await player.next() } },
            previous: { Task { await player.previous() } },
            seek: { s in Task { await player.seek(to: s) } }))
        Task { [weak self] in
            for await s in await player.updates() {
                guard let self else { return }
                self.state = s
                await self.refreshClock()
            }
        }
        Task { [weak self] in
            // position for the UI and the lock screen, twice a second
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if self.state.status == .playing { await self.refreshClock() }
            }
        }
    }

    private func refreshClock() async {
        position = await engine.position
        duration = await engine.duration
        nowPlaying?.update(track: state.queue.current, playing: state.status == .playing, position: position, duration: duration)
    }

    // MARK: actions used by the UI

    func play(_ tracks: [Track], at index: Int, context: PlayContext) { Task { await player.play(tracks, startAt: index, context: context) } }
    func togglePlayPause() { Task { await player.togglePlayPause() } }
    func next() { Task { await player.next() } }
    func previous() { Task { await player.previous() } }
    func seek(to s: Double) { Task { await player.seek(to: s); await refreshClock() } }
    /// Seek and wait until the engine reports the new position (the scrubber holds its value until then).
    func seekNow(to s: Double) async { await player.seek(to: s); await refreshClock() }
    func retry() { Task { await player.retry() } }

    func search(_ query: String) async throws -> [Track] { try await youtube.searchSongs(query) }

    /// Reads and validates a Spotifrog backup off the main thread (a big history takes seconds).
    nonisolated static func parseBackup(_ data: Data) async -> Result<LibrarySnapshot, BackupError> {
        await Task.detached(priority: .userInitiated) { SpotifrogBackup.parse(data) }.value
    }

    /// Replaces the library with an already validated backup, in one transaction.
    func importBackup(_ snapshot: LibrarySnapshot) async throws {
        _ = try await library.replace(with: snapshot, coverExists: { _ in false })
    }
}
