import Foundation
import NowfrogCore

/// What the newer widget kinds need besides Today's snapshot, read from the sections' models (memory only, no
/// disk, no network) and turned into the sidecar by NowfrogCore's `WidgetSidecarBuilder`. Called by
/// `WidgetPublisher` inside its observation, so a change to any of these writes the sidecar again (the player is
/// read outside it and passed in: see `WidgetPublisher.watchMusic`).
/// Never reads the Diary, Photos or Finance.
@MainActor
enum WidgetSidecarSource {
    /// The player's track and whether it plays (loading counts as playing: the next track is on its way).
    static func nowPlaying(_ env: AppEnvironment) -> WidgetSidecarBuilder.Input.NowPlaying? {
        guard let music = env.music, let track = music.state.queue.current else { return nil }
        return .init(track: track, isPlaying: music.state.status == .playing || music.state.status == .loading,
                     position: music.position, duration: music.duration, shuffle: music.state.queue.shuffle)
    }

    /// The player's track for "Last played": where it is and the source it plays from (nil: one a widget can't start).
    static func lastPlayed(_ env: AppEnvironment, now: Date = Date()) -> WidgetSidecarBuilder.Input.LastPlayed? {
        guard let music = env.music, let track = music.state.queue.current else { return nil }
        let source = music.state.queue.context.flatMap {
            WidgetSidecarBuilder.Input.LastPlayed.source(type: $0.type.rawValue, id: $0.id)
        }
        return .init(track: track, source: source, position: max(0, music.position), at: now)
    }

    /// What the "Now playing" widget depends on, as one value to compare.
    static func musicKey(_ env: AppEnvironment) -> String {
        // the state only (not the position, which changes all the time)
        guard let music = env.music else { return "off" }
        guard let track = music.state.queue.current else { return "idle" }
        let playing = music.state.status == .playing || music.state.status == .loading
        return track.id + (playing ? "|>" : "||") + (music.state.queue.shuffle ? "~" : "")
    }

    static func build(_ env: AppEnvironment, nowPlaying playing: WidgetSidecarBuilder.Input.NowPlaying?,
                      now: Date = Date()) -> (sidecar: WidgetSidecar, images: [WidgetImageJob]) {
        let cal = Calendar.autoupdatingCurrent
        let catalog = env.movies.catalog
        let watchlist = catalog.watchlist.map { catalog.movies(in: $0.slug) } ?? []
        let input = WidgetSidecarBuilder.Input(
            now: now,
            life: env.profile.profile?.lifeClock(now: now),
            timeSpent: env.timeSpent.ledger,
            limits: TimeLimits(),
            reminders: env.reminders.reminders,
            upcoming: env.tvShows.upcoming,
            watchlist: watchlist,
            watchlistSlug: catalog.watchlist?.slug,
            games: env.games.games,
            nowPlaying: playing,
            presence: env.presence.snapshots,
            books: TodayBooks.reading(env.books.library.books),
            cinemas: env.movies.cinemaFilms,
            musicShelf: WidgetMusicShelfSource.shared.shelf,
            lastPlayed: WidgetMusicShelfSource.shared.lastPlayed)
        return WidgetSidecarBuilder.build(input, calendar: cal)
    }
}
