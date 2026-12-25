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
        return .init(track: track, isPlaying: music.state.status == .playing || music.state.status == .loading)
    }

    /// What the "Now playing" widget depends on, as one value to compare.
    static func musicKey(_ env: AppEnvironment) -> String {
        guard let p = nowPlaying(env) else { return env.music == nil ? "off" : "idle" }
        return p.track.id + (p.isPlaying ? "|>" : "||")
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
            cinemas: env.movies.cinemaFilms)
        return WidgetSidecarBuilder.build(input, calendar: cal)
    }
}
