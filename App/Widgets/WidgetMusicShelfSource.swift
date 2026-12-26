import Foundation
import NowfrogCore
import Observation

/// The music widgets' shelf (`WidgetMusicShelf`: playlists, recents, mixes, listening stats), read from Spotifrog's
/// library when Music is open (never opening it by itself: Today doesn't either) and kept in
/// `Library/Application Support/nowfrog/widget-music.json`, so a launch that never opens Music still writes it into
/// the sidecar. `WidgetSidecarSource` reads `shelf` inside the publisher's observation: a new shelf publishes again.
/// Refreshed when the library changes (likes, playlists), after a track change (a new play) and on return to the
/// foreground. Only reads; the mixes are the saved ones (no generation, no network).
@MainActor
@Observable
final class WidgetMusicShelfSource {
    static let shared = WidgetMusicShelfSource()
    static let cacheName = "widget-music"

    private(set) var shelf: WidgetMusicShelf?
    /// The track played last, where it stopped and the source it played from: Now Playing shows it when the player is
    /// empty and `ResumeLastPlayedIntent` resumes it. Kept in `widget-last-played.json` between launches; set from the
    /// player whenever the widgets' files are written (a pause, a track change, going to the background), else from
    /// the library's history. Not observed: the publisher reads it as it writes.
    @ObservationIgnored private(set) var lastPlayed: WidgetSidecarBuilder.Input.LastPlayed?
    static let lastPlayedName = "widget-last-played"

    @ObservationIgnored private var cache: JSONFileStore?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private weak var watched: MusicService?
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    private init() {}

    func start(_ env: AppEnvironment) {
        guard cache == nil else { return }
        let store = JSONFileStore(directory: env.folders.stateDirectory)
        cache = store
        shelf = (try? store.read(WidgetMusicShelf.self, name: Self.cacheName)) ?? nil
        lastPlayed = (try? store.read(WidgetSidecarBuilder.Input.LastPlayed.self, name: Self.lastPlayedName)) ?? nil
        refreshSoon(env, delay: .seconds(4))
    }

    /// The player's track as it is now: kept (and saved) when it is another track, another source or moved on.
    func remember(_ live: WidgetSidecarBuilder.Input.LastPlayed) {
        if let old = lastPlayed, old.track.id == live.track.id, old.source == live.source,
           abs(old.position - live.position) < 1 { return }
        lastPlayed = live
        save(live)
    }

    private func save(_ value: WidgetSidecarBuilder.Input.LastPlayed) {
        guard let cache else { return }
        let name = Self.lastPlayedName
        Task.detached(priority: .utility) { try? cache.write(value, name: name) }
    }

    /// Debounced: a burst of changes (a playlist import) reads the library once.
    func refreshSoon(_ env: AppEnvironment, delay: Duration = .seconds(2)) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh(env)
        }
    }

    func refresh(_ env: AppEnvironment) async {
        guard let music = env.music else { return }
        watch(music, env)
        // nothing remembered yet (the first run after the update): the library's history has the last track
        if lastPlayed == nil, let track = try? await music.library.recentTracks(limit: 1).first {
            let seed = WidgetSidecarBuilder.Input.LastPlayed(track: track, source: shelf?.recents.first?.id, position: 0,
                                                             at: Date())
            if lastPlayed == nil {
                lastPlayed = seed
                save(seed)
            }
        }
        guard let built = try? await Self.build(music.library), built != shelf else { return }
        shelf = built
        if let cache {
            let name = Self.cacheName
            Task.detached(priority: .utility) { try? cache.write(built, name: name) }
        }
    }

    /// The library's own change stream (likes, playlists, restores).
    private func watch(_ music: MusicService, _ env: AppEnvironment) {
        guard watched !== music else { return }
        watched = music
        watchTask?.cancel()
        let library = music.library
        watchTask = Task { [weak self] in
            var first = true
            for await _ in await library.changes() {
                // the stream starts with the current version: that one is the refresh already under way
                if first { first = false; continue }
                guard let self else { return }
                self.refreshSoon(env)
            }
        }
    }

    nonisolated static func build(_ library: MusicLibrary, now: Date = Date()) async throws -> WidgetMusicShelf {
        let cal = Calendar.autoupdatingCurrent
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let counts = try await library.collectionCounts()
        let likedArt = try await library.widgetLikedArtwork()
        let playlists = try await library.listPlaylists()
        let stored = try await Discovery.stored(library)
        let mixes = [stored.weekly].compactMap { $0 } + stored.mixes
        let plays = try await library.widgetContextPlays(sinceMs: nowMs - 365 * 86_400_000)
        let albumIds = WidgetMusicShelfBuilder.recents(plays, limit: 40).compactMap { p -> String? in
            guard case .album(let id)? = p.token.flatMap(WidgetMusicSource.init(token:)) else { return nil }
            return id
        }
        let albums = try await library.widgetAlbums(albumIds)
        // Spotifrog's own stats: today and this week (Monday on), and the week's top artist
        let stats = library.stats
        let dayStart = Int64(cal.startOfDay(for: now).timeIntervalSince1970 * 1000)
        let weekStart = Int64(WidgetMusicStats.weekStart(now, calendar: cal).timeIntervalSince1970 * 1000)
        let end = nowMs + 1
        let today = try await stats.totals(StatsTimeRange(start: dayStart, end: end)).minutes
        let week = try await stats.totals(StatsTimeRange(start: weekStart, end: end)).minutes
        let top = try await stats.topArtists(StatsTimeRange(start: weekStart, end: end), limit: 1).first?.name
        let input = WidgetMusicShelfBuilder.Input(
            now: now, likedTitle: SFText.t("tabs.liked"), likedCount: counts.likes, likedArtwork: likedArt,
            playlists: playlists, mixes: mixes, contextPlays: plays, albums: albums,
            todayMinutes: today, weekMinutes: week, topArtist: top)
        return WidgetMusicShelfBuilder.build(input, calendar: cal, translator: SFText.translator)
    }
}
