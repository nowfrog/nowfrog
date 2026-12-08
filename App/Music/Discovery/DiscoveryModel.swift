import Foundation
import NowfrogCore
import Observation

/// The discovery seen by the Spotifrog world's screens (SF `state/discovery.ts`, `state/remoteImages.ts`,
/// `state/sourceQuery.ts`, `state/onboarding.ts`): Home feed, Familiar ↔ Unknown slider, startRadio, photos of
/// artists and covers of moods, YouTube pages kept in memory, the first-launch gate.
@MainActor
@Observable
final class DiscoveryModel {
    /// Mixes, Weekly and New Releases of the Home (saved first, regenerated a few seconds later).
    private(set) var home = HomeFeed.State()
    /// 0 = Familiar, 1 = Unknown.
    private(set) var familiarity = Familiarity.defaultValue
    /// Autoplay at the end of the queue (the queue's ∞ button; on by default).
    private(set) var autoplay = true
    /// Pages of YouTube Music already loaded this session (moods, charts, mood pages).
    let cache = SourceCache()
    @ObservationIgnored let feed: HomeFeed
    @ObservationIgnored private let slider: FamiliaritySetting
    @ObservationIgnored private let autoplaySetting: AutoplaySetting
    @ObservationIgnored private let radio: RadioStarter
    @ObservationIgnored private let music: MusicService
    @ObservationIgnored private var onboardingChecked = false

    init(music: MusicService, toast: ToastCenter) {
        self.music = music
        let library = music.library, discovery = music.discovery, player = music.player
        feed = HomeFeed(deps: HomeFeed.Deps(
            stored: { try await storedDiscovery(library) },
            weekly: { try await discovery.weekly() },
            dailyMixes: { try await discovery.dailyMixes() },
            newReleases: { try await discovery.newReleases() },
            invalidateNewReleases: { try await discovery.invalidateNewReleases() }))
        slider = FamiliaritySetting(deps: FamiliaritySetting.Deps(
            read: { try await library.setting(DiscoverySettings.familiarity) },
            save: { value in try await library.setSetting(DiscoverySettings.familiarity, value) },
            onSaved: { Task { await player.refreshGenerated() } },
            onSaveFailed: { toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle") }))
        autoplaySetting = AutoplaySetting(deps: AutoplaySetting.Deps(
            read: { try await library.setting(DiscoverySettings.autoplay) },
            save: { value in try await library.setSetting(DiscoverySettings.autoplay, value) },
            applied: { on in if on { await player.requestExtension() } else { await player.dropAutoplay() } },
            onSaveFailed: { toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle") }))
        radio = RadioStarter(
            start: { seed in try await discovery.stations.start(seed) },
            play: { station in await player.play(station.tracks, startAt: 0, context: station.context) },
            notify: { event in
                switch event {
                case .preparing: toast.show(SFText.t("toast.radio.preparing"), symbol: "dot.radiowaves.left.and.right")
                case .failed: toast.show(SFText.t("toast.radio.failed"), symbol: "exclamationmark.triangle")
                }
            })
        feed.onChange = { [weak self] state in self?.home = state }
        slider.onChange = { [weak self] in self?.familiarity = self?.slider.value ?? Familiarity.defaultValue }
        autoplaySetting.onChange = { [weak self] in self?.autoplay = self?.autoplaySetting.on ?? true }
        Task { await slider.load() }
        Task { await autoplaySetting.load() }
        prefetchRadio(youtube: music.youtube)
    }

    /// Radio pages (moods, Italy and world charts) loaded in the background shortly after Music starts, so the Radio
    /// tab opens with its content already there. The YouTube engine runs JavaScript without a JIT on iOS, so these
    /// pages take a few seconds each; SF hid that by loading earlier. Waits 2 s so it does not compete with the Home.
    private func prefetchRadio(youtube: YouTubeClient) {
        let cache = cache
        Task(priority: .utility) { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            async let moods: [MoodCategory]? = try? await cache.fetch("moods") { try await youtube.moodCategories() }
            async let italy: Charts? = try? await cache.fetch("charts:IT") { try await youtube.charts(.IT) }
            async let world: Charts? = try? await cache.fetch("charts:ZZ") { try await youtube.charts(.ZZ) }
            _ = await (moods, italy, world)
        }
    }

    // MARK: Home

    /// Home opened or app back in the foreground: saved content now, regenerations after a few seconds.
    func refreshHome() { feed.request() }

    /// The generated playlist `id` for the mix page: nil while the saved ones are read (`home.loaded` false) or if it
    /// does not exist (a Mix that no longer exists today).
    func playlist(_ id: String) -> GeneratedPlaylist? {
        home.weekly?.id == id ? home.weekly : home.mixes.first { $0.id == id }
    }

    /// Mix page opened without the Home: reads what is saved.
    func loadStoredIfNeeded() async {
        if !home.loaded { await feed.loadStored() }
    }

    /// After a restore: slider reread and Home regenerated (followed artists changed).
    func afterRestore() async {
        await slider.load()
        await autoplaySetting.reload()
        feed.refreshAfterOnboarding()
    }

    // MARK: radio and slider

    /// Starts a station ("Preparing the radio…", the last request wins).
    func startRadio(_ seed: RadioSeed) {
        let radio = self.radio
        Task { await radio.start(seed) }
    }

    func setFamiliarity(_ value: Double) { slider.set(value) }

    func setAutoplay(_ on: Bool) {
        let setting = autoplaySetting
        Task { await setting.set(on) }
    }

    // MARK: remote images

    /// Photos of artists (key: id) or covers of moods (key: params): the saved ones at once, then the missing or
    /// expired ones asked to YouTube one by one (SF `useRemoteImages`). Ending the iteration stops the requests.
    func images(_ kind: RemoteImageKind, _ keys: [String]) -> AsyncStream<[String: String?]> {
        let youtube = music.youtube, library = music.library
        return AsyncStream { continuation in
            guard !keys.isEmpty else {
                continuation.finish()
                return
            }
            let fetch: @Sendable (String) async throws -> String? = { key in
                switch kind {
                // the artist page without the top tracks' durations: the photo is enough
                case .artist: return try await youtube.artist(key, options: ArtistOptions(topTrackDurations: false)).artworkUrl
                // the cover of the first playlist of the mood or genre that has one
                case .mood:
                    for shelf in try await youtube.moodPlaylists(key) {
                        if let url = shelf.playlists.first(where: { $0.artworkUrl != nil })?.artworkUrl { return url }
                    }
                    return nil
                }
            }
            let deps = RemoteImages.Deps(library: library, fetch: fetch, now: { Int64(Date().timeIntervalSince1970 * 1000) })
            let task = Task {
                try? await RemoteImages.load(kind, keys: keys, deps: deps, onChange: { continuation.yield($0) },
                                             isCancelled: { Task.isCancelled })
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: first launch

    /// The artist selection opens once per session if it was never completed or skipped and fewer than 5 artists are
    /// followed (SF `useOnboardingGate`); read errors: it does not open.
    func shouldShowOnboarding() async -> Bool {
        if onboardingChecked { return false }
        onboardingChecked = true
        do {
            let done = try await music.library.setting(DiscoverySettings.onboardingDone)
            let followed = try await music.library.followedArtists()
            return Onboarding.shouldShow(done: done, followedCount: followed.count)
        } catch {
            return false
        }
    }

    /// "Continue" or "Skip": never shown again; the Home regenerates with the chosen artists.
    func finishOnboarding() {
        let library = music.library
        Task { try? await library.setSetting(DiscoverySettings.onboardingDone, "1") }
        feed.refreshAfterOnboarding()
    }
}

/// Pages of YouTube Music loaded this session, in memory only (SF `sourceCache.ts`): after 30 minutes a page is stale,
/// shown at once and reloaded.
@MainActor
final class SourceCache {
    static let ttl: TimeInterval = 30 * 60
    private var entries: [String: (value: any Sendable, at: Date)] = [:]

    func get<T>(_ key: String) -> (value: T, stale: Bool)? {
        guard let e = entries[key], let v = e.value as? T else { return nil }
        return (v, Date().timeIntervalSince(e.at) >= Self.ttl)
    }

    func remember(_ key: String, _ value: some Sendable) { entries[key] = (value, Date()) }

    private var inFlight: [String: Task<any Sendable, Error>] = [:]

    /// Fetches `key` once even when several callers ask at the same time (the launch prefetch and the Radio screen
    /// opening while it is still running share one request instead of doing it twice).
    func fetch<T: Sendable>(_ key: String, _ load: @escaping @Sendable () async throws -> T) async throws -> T {
        let task: Task<any Sendable, Error>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task { try await load() }
            inFlight[key] = task
        }
        do {
            let value = try await task.value
            inFlight[key] = nil
            guard let typed = value as? T else { throw CancellationError() }
            remember(key, typed)
            return typed
        } catch {
            inFlight[key] = nil
            throw error
        }
    }
}

/// A page of YouTube Music for a screen section (SF `useSourceQuery`): cached data at once, otherwise loading, then
/// data or an error with Retry. A stale page that fails to reload keeps its old data.
@MainActor
@Observable
final class SourceQuery<T: Sendable> {
    private(set) var data: T?
    private(set) var failed = false
    @ObservationIgnored let key: String
    @ObservationIgnored private let cache: SourceCache
    @ObservationIgnored private let fetch: @Sendable () async throws -> T

    init(_ key: String, cache: SourceCache, fetch: @escaping @Sendable () async throws -> T) {
        self.key = key
        self.cache = cache
        self.fetch = fetch
        data = cache.get(key)?.value
    }

    func load() async {
        let hit: (value: T, stale: Bool)? = cache.get(key)
        if let hit {
            data = hit.value
            if !hit.stale { return }
        }
        do {
            let value = try await cache.fetch(key, fetch)
            data = value
            failed = false
        } catch {
            if data == nil { failed = true }
        }
    }

    func retry() {
        failed = false
        Task { await load() }
    }
}
