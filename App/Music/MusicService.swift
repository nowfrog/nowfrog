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
    /// `Documents/Music` (in the nowfrog R2 backup): library.json and the Spotifrog profile photo (`covers/profile-…`).
    let filesDirectory: URL
    let artworkFolder: DownloadFolder
    /// Library backup (SF backupService): `Documents/Music/library.json` with Spotifrog's timing, the optional folder
    /// copy, manual backup, export and restore.
    let backup: MusicBackupService
    /// Bumped when the backup status changes (Settings rereads it).
    private(set) var backupVersion = 0
    @ObservationIgnored private var collectionSync: Coalesced?
    @ObservationIgnored private var extrasSync: Coalesced?
    @ObservationIgnored private var foreground: NSObjectProtocol?
    @ObservationIgnored private var background: NSObjectProtocol?
    @ObservationIgnored private var downloadsStarted: Task<Void, Never>?
    /// Search state lives here so it survives the tab bar being rebuilt when the mini player appears.
    let searchModel: SearchModel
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
    /// Stream URLs of the player, also used by the Wrapped previews.
    let streamCache: StreamCache
    /// Wrapped previews holding the queue (SF PreviewHold): while set, interruptions never resume the queue and user
    /// commands close the previews first.
    @ObservationIgnored private weak var previews: WrappedPreviews?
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
            _ = try await library.replace(with: restored, coverExists: profilePhotoExists(in: backupDirectory))
        }
        let youtube = try YouTubeClient()
        let discovery = await YouTubeDiscoveryFeed.makeDiscovery(youtube: youtube, library: library)
        let extender = await discovery.stations.extender
        let hook = MusicBackupHook()
        let backup = await MusicBackupService.create(backupDeps(library: library, file: backupFile, hook: hook))
        let service = try MusicService(library: library, youtube: youtube, discovery: discovery, extender: extender, directory: dir,
                                       backupFile: backupFile, backup: backup)
        hook.music = service
        return service
    }

    private nonisolated static func backupDeps(library: MusicLibrary, file: URL, hook: MusicBackupHook) -> MusicBackupDeps {
        let log = Self.log
        return MusicBackupDeps(
            setting: { try await library.setting($0) },
            // device keys (folder, last backup) are not library changes: they must not start another backup
            setSetting: { try await library.setSetting($0, $1, notify: false) },
            snapshot: { try await library.snapshot() },
            restore: { snapshot in try await hook.restore(snapshot) },
            writeLocalCopy: { data in
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            },
            writeFolderFile: { bookmark, name, data in try BackupFolder.write(bookmark: bookmark, fileName: name, data: data) },
            translator: SFText.translator,
            onError: { e in log.error("library backup: \(e.localizedDescription, privacy: .public)") },
            onChange: { Task { await hook.changed() } })
    }

    /// Covers kept by a restore: only the profile photo, whose file travels in `Documents/Music` with the R2 backup
    /// (playlist photos live outside it and are dropped, as before).
    nonisolated static func profilePhotoExists(in directory: URL) -> @Sendable (String) -> Bool {
        let base = directory.path
        return { path in
            SpotifrogBackup.isProfilePhotoPath(path) && FileManager.default.fileExists(atPath: base + "/" + path)
        }
    }

    private init(library: MusicLibrary, youtube: YouTubeClient, discovery: Discovery, extender: any QueueExtender, directory: URL,
                 backupFile: URL, backup: MusicBackupService) throws {
        self.library = library
        self.backup = backup
        self.youtube = youtube
        searchModel = SearchModel(youtube: youtube)
        self.discovery = discovery
        filesDirectory = backupFile.deletingLastPathComponent()
        let cache = StreamCache(source: { id in try await youtube.stream(for: id) })
        streamCache = cache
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
        player = PlayerController(library: TimeSpentPlayStore(base: library), output: engine, extender: extender, automix: automix)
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

    /// Documents/Music/library.json follows the library with Spotifrog's timing (SF `core/backup/auto.ts`): 30 s after
    /// the last change, at most 5 min after the first, at most once an hour; when the app goes to the background a
    /// pending change is written at once (within the hour), with a little background time so the write finishes.
    private func wireLibraryBackup(file: URL) {
        let library = self.library, backup = self.backup
        Task {
            var first = true
            for await _ in await library.changes() {
                // the first value is the current version, not a change: only a missing file needs writing now
                if first {
                    first = false
                    if FileManager.default.fileExists(atPath: file.path) { continue }
                }
                await backup.libraryChanged()
            }
        }
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                            queue: .main) { _ in
            MainActor.assumeIsolated {
                // a box: the expiry handler and the task end the same background task (Swift 6: no captured var)
                let box = BackgroundTaskBox()
                box.id = UIApplication.shared.beginBackgroundTask(withName: "library backup") { box.end() }
                Task {
                    await backup.appBackground()
                    await MainActor.run { box.end() }
                }
            }
        }
    }

    fileprivate func backupStatusChanged() { backupVersion += 1 }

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
        // SF updateNowPlaying at `mid`, `done` and when a DJ entry is back at speed 1
        engine.onNowPlaying = { [weak self] in Task { await self?.refreshClock() } }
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
            // during Wrapped the queue is already paused and nothing restarts by itself (WrappedPreviews stops the preview)
            if self?.previews != nil {
                self?.resumeAfterInterruption = false
                return
            }
            // loading counts as "was playing" (Spotifrog's handleInterruption)
            self?.resumeAfterInterruption = self?.state.status == .playing || self?.state.status == .loading
            Task { await player.interrupted() }
        }
        engine.onResumeAllowed = { [weak self] in
            guard let self, self.resumeAfterInterruption else { return }
            self.resumeAfterInterruption = false
            // held by Wrapped (e.g. a call that began before it opened): the queue stays paused
            guard self.previews == nil else { return }
            Task { await player.resume() }
        }
        engine.onRouteLost = { [weak self] in
            // headphones gone: never restart from the speaker after a call (Spotifrog clears the flag too)
            self?.resumeAfterInterruption = false
            Task { await player.pause() }
        }
        nowPlaying = NowPlaying(.init(
            play: { [weak self] in self?.remote(.play) },
            pause: { [weak self] in self?.remote(.pause) },
            toggle: { [weak self] in self?.remote(.toggle) },
            next: { [weak self] in self?.remote(.next) },
            previous: { [weak self] in self?.remote(.previous) },
            seek: { [weak self] s in self?.remote(.seek(s)) }))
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
        nowPlaying?.update(track: state.queue.current, playing: state.status == .playing, position: position, duration: duration,
                           rate: engine.rate)
    }

    // MARK: actions used by the UI

    /// Settings › Playback changed (or read at start): the player re-plans the next transition (SF handleSettings).
    func setPlaybackSettings(_ s: PlaybackSettings) { engineEvents?.yield(.settings(s)) }

    // a command on the queue first closes Wrapped's previews, without their automatic resume (SF afterPreview)
    func play(_ tracks: [Track], at index: Int, context: PlayContext) {
        Task { await leavePreviews(); await player.play(tracks, startAt: index, context: context) }
    }
    func togglePlayPause() { Task { await leavePreviews(); await player.togglePlayPause() } }
    func next() { Task { await leavePreviews(); await player.next() } }
    func previous() { Task { await leavePreviews(); await player.previous() } }
    func seek(to s: Double) { Task { await leavePreviews(); await player.seek(to: s); await refreshClock() } }
    /// Seek and wait until the engine reports the new position (the scrubber holds its value until then).
    func seekNow(to s: Double) async { await leavePreviews(); await player.seek(to: s); await refreshClock() }
    func retry() { Task { await leavePreviews(); await player.retry() } }

    /// Another part of nowfrog (a Journal or Voice Memos recording) takes the shared audio session: the queue pauses
    /// as for an interruption, but nothing resumes it by itself (a pending "resume after the call" is dropped).
    /// Returns the track that was playing (or loading), nil if the queue was not playing.
    func yieldAudio() async -> String? {
        resumeAfterInterruption = false
        let s = await player.state
        guard s.status == .playing || s.status == .loading else { return nil }
        await player.pause()
        return s.queue.current?.id
    }

    // MARK: Wrapped previews (WrappedPreviews)

    /// Holds the queue for Wrapped: pauses it where it is (no play recorded) and reports whether it was playing (or
    /// loading) and on which track. Another instance still holding it (a quick reopen) is closed first.
    func holdQueue(for p: WrappedPreviews) async -> (wasPlaying: Bool, trackId: String?) {
        if let old = previews, old !== p { await old.end() }
        previews = p
        resumeAfterInterruption = false
        let s = await player.state
        let wasPlaying = s.status == .playing || s.status == .loading
        await player.pause()
        return (wasPlaying, s.queue.current?.id)
    }

    /// Ends the hold; with `resume` the queue plays again from where it was paused, if its track is still current.
    func releaseQueue(for p: WrappedPreviews, resume: Bool, trackId: String?) async {
        guard previews === p else { return }
        previews = nil
        guard resume else { return }
        let s = await player.state
        guard s.status == .paused, let id = trackId, s.queue.current?.id == id else { return }
        await player.resume()
    }

    private func leavePreviews() async {
        guard let p = previews else { return }
        await p.close(resume: false, fadeOutMs: WrappedPreviews.commandFadeMs)
    }

    private enum Remote { case play, pause, toggle, next, previous, seek(Double) }

    /// Lock screen and headphones. During Wrapped (SF handleRemote with a preview): Play/Pause stop only the preview
    /// (the queue resumes when Wrapped closes); Play with no preview closes the hold and plays the queue; Next,
    /// Previous and seek close the hold first and act on the queue.
    private func remote(_ cmd: Remote) {
        let player = self.player
        if let p = previews {
            switch cmd {
            case .play, .toggle:
                if p.isActive {
                    Task { await p.stop(fadeOutMs: WrappedPreviews.commandFadeMs) }
                } else {
                    Task { await p.close(resume: false, fadeOutMs: 0); await player.resume() }
                }
            case .pause:
                Task { await p.stop(fadeOutMs: WrappedPreviews.commandFadeMs) }
            case .next, .previous, .seek:
                Task { await p.close(resume: false, fadeOutMs: WrappedPreviews.commandFadeMs); await self.runRemote(cmd) }
            }
            return
        }
        Task { await self.runRemote(cmd) }
    }

    private func runRemote(_ cmd: Remote) async {
        switch cmd {
        case .play: await player.resume()
        case .pause: await player.pause()
        case .toggle: await player.togglePlayPause()
        case .next: await player.next()
        case .previous: await player.previous()
        case let .seek(s): await player.seek(to: s)
        }
    }

    func search(_ query: String) async throws -> [Track] { try await youtube.searchSongs(query) }

    /// Reads and validates a Spotifrog backup off the main thread (a big history takes seconds).
    nonisolated static func parseBackup(_ data: Data) async -> Result<LibrarySnapshot, BackupError> {
        await Task.detached(priority: .userInitiated) { SpotifrogBackup.parse(data) }.value
    }

    /// Replaces the library with an already validated backup, in one transaction.
    func importBackup(_ snapshot: LibrarySnapshot) async throws {
        let removed = try await library.replace(with: snapshot, coverExists: Self.profilePhotoExists(in: filesDirectory))
        // a restored history: the Stats memo starts again (SF afterRestore → statsLoader.invalidate)
        StatsLoaders.shared(for: library).invalidate()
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

/// Lets the backup service reach the Music service created after it: restore through `importBackup`, status changes.
@MainActor
final class MusicBackupHook {
    weak var music: MusicService?

    func restore(_ snapshot: LibrarySnapshot) async throws {
        guard let music else { throw CancellationError() }
        try await music.importBackup(snapshot)
    }

    func changed() { music?.backupStatusChanged() }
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
