import Foundation
import NowfrogCore
import Observation
import os
import UIKit

/// The Music world's engine room: library (SQLite in the app's private state folder), YouTube in JavaScriptCore,
/// stream cache, audio engine, player controller and Now Playing. Created lazily the first time Music opens.
@MainActor
@Observable
final class MusicService {
    nonisolated private static let log = Logger(subsystem: "com.nowfrog.app", category: "music")

    let library: MusicLibrary
    let youtube: YouTubeClient
    let player: PlayerController
    /// Radio stations (the player's queue extender) and generated playlists (SF `createDiscovery`).
    let discovery: Discovery
    /// LRCLIB, one request at a time for the whole app (lyrics view and offline extras).
    let lrclib = LrclibClient()
    /// Offline downloads (SF downloader): queue, Range parts, reconcile with the folder.
    let downloader: Downloader
    let tracksFolder: DownloadFolder
    let artworkFolder: DownloadFolder
    @ObservationIgnored private var collectionSync: Coalesced?
    @ObservationIgnored private var extrasSync: Coalesced?
    @ObservationIgnored private var foreground: NSObjectProtocol?
    @ObservationIgnored private var background: NSObjectProtocol?
    @ObservationIgnored private var downloadsStarted: Task<Void, Never>?
    /// Search state lives here so it survives the tab bar being rebuilt when the mini player appears.
    let searchModel = SearchModel()
    /// Navigation, sheets, toasts and hearts of the Spotifrog world (kept while nowfrog runs, like SF's tab stacks).
    @ObservationIgnored private(set) lazy var ui = MusicUI(music: self)
    private let engine: AudioEngine
    /// The single spectrum loop of Cover Pulse and Sound Waves (SF state/spectrum.ts).
    @ObservationIgnored private(set) var spectrum: SpectrumHub!
    private var nowPlaying: NowPlaying?
    private(set) var state = PlayerState()
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private var resumeAfterInterruption = false
    /// Engine events and Playback settings, in order, to the player.
    @ObservationIgnored private var engineEvents: AsyncStream<EngineEvent>.Continuation?

    /// `backupDirectory` is `Documents/Music`: the library is kept there as a Spotifrog backup (in the R2 backup) and,
    /// after a restore onto a new phone, imported from there into the still-empty library.
    static func open(stateDirectory: URL, backupDirectory: URL) async throws -> MusicService {
        let dir = stateDirectory.appendingPathComponent("music", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let library = try await MusicLibrary.open(path: dir.appendingPathComponent("library.sqlite").path)
        let backupFile = backupDirectory.appendingPathComponent(LibraryAutoBackup.fileName)
        let empty = SpotifrogBackup.isEmpty(try await library.snapshot())
        if let restored = LibraryAutoBackup.restoreCandidate(libraryIsEmpty: empty, file: try? Data(contentsOf: backupFile)) {
            _ = try await library.replace(with: restored, coverExists: { _ in false })
        }
        let youtube = try YouTubeClient()
        let discovery = await YouTubeDiscoveryFeed.makeDiscovery(youtube: youtube, library: library)
        let extender = await discovery.stations.extender
        return try MusicService(library: library, youtube: youtube, discovery: discovery, extender: extender, directory: dir,
                                backupFile: backupFile)
    }

    private init(library: MusicLibrary, youtube: YouTubeClient, discovery: Discovery, extender: any QueueExtender, directory: URL,
                 backupFile: URL) throws {
        self.library = library
        self.youtube = youtube
        self.discovery = discovery
        let cache = StreamCache(source: { id in try await youtube.stream(for: id) })
        let engine = AudioEngine(stream: { id in try await cache.get(id) }, invalidate: { id in await cache.invalidate(id) })
        self.engine = engine
        // radio and autoplay extend the queue with the stations (SF services: createPlayerController({ extender }));
        // transitions and leveling with the analysis cache and the style memory (SF services: automix)
        let log = Self.log
        let automix = PlayerAutomix(
            getAnalysis: { id in try await library.analysis(id) },
            saveAnalysis: { id, a in try await library.saveAnalysis(id, a) },
            analyze: { [weak engine] id in try await engine?.analyzeTrack(id) },
            loadMixMemory: { try await library.setting(AutoMixVariety.settingMixMemory) },
            saveMixMemory: { raw in try await library.setSetting(AutoMixVariety.settingMixMemory, raw) },
            onError: { e in log.error("automix analysis: \(e.localizedDescription, privacy: .public)") })
        player = PlayerController(library: library, output: engine, extender: extender, automix: automix)
        let tracks = try DownloadFolder(directory.appendingPathComponent("downloads", isDirectory: true))
        let artwork = try DownloadFolder(directory.appendingPathComponent("artwork", isDirectory: true))
        tracksFolder = tracks
        artworkFolder = artwork
        downloader = Downloader(Self.downloaderDeps(library: library, youtube: youtube, folder: tracks))
        wire(cache: cache)
        spectrum = SpectrumHub(engine: engine) { [weak self] in self?.state.status == .playing }
        wireDownloads()
        wireLibraryBackup(file: backupFile)
    }

    /// Documents/Music/library.json follows the library: 5 s after the last change, and when the app goes to the
    /// background (with a little background time so the write finishes).
    private func wireLibraryBackup(file: URL) {
        let library = self.library
        let log = Self.log
        let backup = LibraryAutoBackup(snapshot: { try await library.snapshot() },
                                       write: { data in
                                           try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                                                   withIntermediateDirectories: true)
                                           try data.write(to: file, options: .atomic)
                                       })
        let save = Coalesced(delayMs: 5000, onError: { e in log.error("library backup: \(e.localizedDescription, privacy: .public)") }) {
            _ = try await backup.save()
        }
        Task { for await _ in await library.changes() { await save.request() } }
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                            queue: .main) { _ in
            MainActor.assumeIsolated {
                // a box: the expiry handler and the task end the same background task (Swift 6: no captured var)
                let box = BackgroundTaskBox()
                box.id = UIApplication.shared.beginBackgroundTask(withName: "library backup") { box.end() }
                Task {
                    do { _ = try await backup.save() } catch { log.error("library backup: \(error.localizedDescription, privacy: .public)") }
                    await MainActor.run { box.end() }
                }
            }
        }
    }

    private nonisolated static func downloaderDeps(library: MusicLibrary, youtube: YouTubeClient, folder: DownloadFolder) -> DownloaderDeps {
        let log = Self.log
        return DownloaderDeps(
            library: library,
            fs: DownloadFs(list: { try folder.list() }, size: { folder.size($0) }, remove: { try folder.remove($0) },
                           append: { try folder.append($0, $1) }, write: { try folder.write($0, $1) },
                           rename: { try folder.rename($0, $1) }),
            downloadPart: { req in
                guard let url = URL(string: req.url) else { throw DownloadError(kind: .error, message: "Bad stream URL") }
                try await RangePartFetcher.download(url: url, start: req.start, end: req.end, to: folder.file(req.fileName),
                                                    onProgress: req.onProgress)
            },
            // a fresh URL for every download (not the player's cache: a queued download may start hours later)
            getStream: { id in
                let s = try await youtube.stream(for: id)
                if let n = s.contentLength, n > 0 { return (s.url, n) }
                return (s.url, try await RangePartFetcher.probeLength(s.url))
            },
            availableBytes: { folder.availableBytes() },
            excludeFromBackup: { try folder.excludeFromBackup($0) },
            onError: { e in log.error("download: \(e.localizedDescription, privacy: .public)") })
    }

    private func wireDownloads() {
        let library = self.library, downloader = self.downloader, tracks = tracksFolder, artwork = artworkFolder
        let lrclib = self.lrclib, log = Self.log
        OfflineArtwork.shared.attach(artwork)
        // a downloaded track plays from its file (the final name exists only once every part is joined)
        engine.localFile = { id in
            let name = DownloadFiles.fileName(for: id)
            return tracks.exists(name) ? tracks.file(name) : nil
        }
        engine.onLocalFileUnreadable = { id in Task { try? await downloader.markMissing(id) } }
        // collections follow the library (tracks added download by themselves, removed ones are deleted), 600 ms after
        // each change (SF COLLECTION_SYNC_DELAY_MS)
        let collectionSync = Coalesced(delayMs: 600, onError: { e in log.error("collection sync: \(e.localizedDescription, privacy: .public)") }) {
            await syncDownloadedCollections(library, downloader) { e in log.error("collection sync: \(e.localizedDescription, privacy: .public)") }
        }
        self.collectionSync = collectionSync
        // artwork and lyrics of downloaded tracks for offline listening, 3 s after a download ends or is removed
        let extras = OfflineExtras(deps: OfflineExtrasDeps(
            doneTracks: { try await library.downloads(status: .done).map(\.track) },
            // every name: planArtwork also removes leftover .tmp files of an interrupted download
            listArtwork: { (try? artwork.list()) ?? [] },
            downloadArtwork: { url, name in
                try await OfflineArtwork.download(url, to: name, in: artwork)
                await MainActor.run { OfflineArtwork.shared.added(name) }
            },
            removeArtwork: { name in
                try artwork.remove(name)
                Task { @MainActor in OfflineArtwork.shared.removed(name) }
            },
            cacheLyrics: { track in
                let deps = LyricsLoadDeps(
                    cached: { try await library.cachedLyrics($0) },
                    fetch: { t, d in try await lrclib.fetchLyrics(t, durationSec: d) },
                    save: { try await library.saveLyrics($0, $1) },
                    now: { Int64(Date().timeIntervalSince1970 * 1000) })
                let r = await LyricsLoader.load(deps, track, durationSec: LyricsLoader.durationSec(track: Double(track.durationSec), player: 0))
                if case .ready = r { return .ready }
                return .error
            },
            onError: { e in log.error("offline extras: \(e.localizedDescription, privacy: .public)") }))
        let extrasSync = Coalesced(delayMs: 3000, onError: { e in log.error("offline extras: \(e.localizedDescription, privacy: .public)") }) {
            await extras.sync()
            await MainActor.run { OfflineArtwork.shared.refresh() }
        }
        self.extrasSync = extrasSync
        downloader.subscribe { e in
            if case let .status(_, status) = e, status == .done || status == nil { Task { await extrasSync.request() } }
        }
        // restore (downloading → queued), reconcile and start the queue without blocking the app; then collections
        // follow every library change (the stream yields once at once: changes made while the queue was not ready)
        downloadsStarted = Task {
            do { try await downloader.start() } catch { log.error("downloads start: \(error.localizedDescription, privacy: .public)") }
            await extrasSync.request()
        }
        Task { [downloadsStarted] in
            await downloadsStarted?.value
            for await _ in await library.changes() { await collectionSync.request() }
        }
        // back in the foreground: a paused queue retries now, the extras catch up (SF onForeground)
        foreground = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                                            queue: .main) { _ in
            Task {
                await downloader.wake()
                await extrasSync.request()
            }
        }
    }

    private func wire(cache: StreamCache) {
        let player = self.player
        // ended and transition events reach the player in the order the engine emitted them (one consumer)
        let (events, sink) = AsyncStream<EngineEvent>.makeStream()
        engine.onEnded = { id in sink.yield(.ended(id)) }
        engine.onTransition = { e in sink.yield(.transition(e)) }
        Task {
            for await e in events {
                switch e {
                case let .ended(id): await player.trackEnded(id)
                case let .transition(t): await player.transitionEvent(t)
                case let .settings(s): await player.setPlaybackSettings(s)
                }
            }
        }
        engineEvents = sink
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
                self.spectrum?.playerChanged()
                await self.refreshClock()
            }
        }
        Task { [weak self] in
            // position for the UI and the lock screen, twice a second
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if self.state.status == .playing {
                    await self.refreshClock()
                    // SF tick: the next track is preloaded near the end (then the transition is planned)
                    await self.player.tick()
                    // SF player.subscribe fires every second while playing: a stopped spectrum loop restarts
                    self.spectrum?.playerChanged()
                }
            }
        }
    }

    /// Resolves once the downloader has loaded its state (the download indicators read it then).
    func whenDownloadsReady() async { await downloadsStarted?.value }

    private func refreshClock() async {
        position = await engine.position
        duration = await engine.duration
        nowPlaying?.update(track: state.queue.current, playing: state.status == .playing, position: position, duration: duration)
    }

    // MARK: actions used by the UI

    /// Settings › Playback changed (or read at start): the player re-plans the next transition (SF handleSettings).
    func setPlaybackSettings(_ s: PlaybackSettings) { engineEvents?.yield(.settings(s)) }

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
        let removed = try await library.replace(with: snapshot, coverExists: { _ in false })
        // downloads follow the restored library (SF afterRestore), then the indicators reread everything
        let log = Self.log
        await afterMusicRestore(removedDownloads: removed, downloader: downloader) { e in
            log.error("after restore: \(e.localizedDescription, privacy: .public)")
        }
        await ui.downloads.loadSnapshot()
        // the slider and the Home follow the restored library (SF refreshDiscoveryAfterRestore)
        await ui.discovery.afterRestore()
        // Transitions and the crossfade length come from the backup too (SF reloads the settings after a restore)
        await ui.playback.reload()
    }
}

/// One background task, ended once.
@MainActor
private final class BackgroundTaskBox {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// What reaches the player from the engine and the settings, through one ordered stream.
private enum EngineEvent: Sendable {
    case ended(String)
    case transition(TransitionEvent)
    case settings(PlaybackSettings)
}
