import Foundation

/// The films now in Italian cinemas, for the "Coming out" poster: the ones on the watchlist first, at most
/// `maxFilms`. Images are the sidecar's (downloaded by the app); the widget never goes online.
public struct WidgetCinemas: Codable, Equatable, Sendable {
    public static let maxFilms = 10

    /// `.movie` releases dated on their Italian release day, watchlist ones first.
    public var films: [WidgetRelease]
    /// Ids (`WidgetRelease.id`) of the films that are on the watchlist.
    public var watchlisted: [String]

    public init(films: [WidgetRelease] = [], watchlisted: [String] = []) {
        self.films = films
        self.watchlisted = watchlisted
    }

    public var isEmpty: Bool { films.isEmpty }
}

/// What the "Coming out" poster shows, and the kicker above its title.
public enum WidgetComingOut {
    public struct Pick: Equatable, Sendable {
        public var release: WidgetRelease
        public var label: String
        /// A film now in cinemas (no countdown: it is already out).
        public var inCinemas: Bool
    }

    public static let inCinemasLabel = "In cinemas"
    public static let newEpisodeLabel = "New episode"
    public static let outTodayLabel = "Out today"
    public static let watchlistPickLabel = "Watchlist pick"

    /// A film now in cinemas when there is one (on the watchlist first, else the day's film from the whole list);
    /// otherwise the next release still ahead, as before. Nil when there is neither.
    public static func pick(releases: [WidgetRelease], cinemas: WidgetCinemas?, at date: Date, calendar: Calendar) -> Pick? {
        if let cinemas, let film = cinemaPick(cinemas, at: date, calendar: calendar) {
            return Pick(release: film, label: inCinemasLabel, inCinemas: true)
        }
        guard let next = releases.first else { return nil }
        return Pick(release: next, label: label(next, now: date, calendar: calendar), inCinemas: false)
    }

    /// One of the watchlisted films now in cinemas, else one of all of them; the same one all day, the next one
    /// from midnight (ordered by id, so TMDB reordering its list does not change the day's film).
    public static func cinemaPick(_ cinemas: WidgetCinemas, at date: Date, calendar: Calendar) -> WidgetRelease? {
        let watch = Set(cinemas.watchlisted)
        let mine = cinemas.films.filter { watch.contains($0.id) }
        let pool = (mine.isEmpty ? cinemas.films : mine).sorted { stableKey($0.id) < stableKey($1.id) }
        guard !pool.isEmpty else { return nil }
        return pool[dayNumber(date, calendar: calendar) % pool.count]
    }

    /// "New episode" for an episode; "Out today" or "Out Jan 9" for a film still to come out.
    public static func label(_ r: WidgetRelease, now: Date, calendar: Calendar) -> String {
        guard r.kind == .movie else { return newEpisodeLabel }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: r.date)).day ?? 0
        if days <= 0 { return outTodayLabel }
        let p = calendar.dateComponents([.month, .day], from: r.date)
        return "Out " + NowInCinemas.shortDay(String(format: "2000-%02d-%02d", p.month ?? 0, p.day ?? 0))
    }

    /// The kicker for the fallback (Today's next episode or the watchlist's film of the day).
    public static func momentLabel(_ kind: WidgetItem.Kind) -> String {
        kind == .movie ? watchlistPickLabel : newEpisodeLabel
    }

    /// Days since 1 January 2000 in `calendar`: one step each local midnight (counted between local starts of day,
    /// so a time zone or daylight saving change never skips or repeats a film).
    static func dayNumber(_ date: Date, calendar: Calendar) -> Int {
        guard let origin = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1)) else { return 0 }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: origin), to: calendar.startOfDay(for: date)).day ?? 0
        return max(0, days)
    }

    private static func stableKey(_ id: String) -> (Int, String) { (Int(id) ?? Int.max, id) }

    /// The cinema films as sidecar releases, watchlist ones first, at most `WidgetCinemas.maxFilms`. `image` queues
    /// the picture like the sidecar's other images.
    public static func make(_ films: [CinemaFilm], watchlist: [Movie], watchlistSlug: String?, today: Date, calendar: Calendar,
                            image: (_ id: String, _ source: WidgetImageSource?, _ backdrop: Bool) -> String?) -> WidgetCinemas {
        let onList = Set(watchlist.map(\.id))
        let ordered = films.filter { onList.contains($0.id) } + films.filter { !onList.contains($0.id) }
        var releases: [WidgetRelease] = []
        for f in ordered.prefix(WidgetCinemas.maxFilms) {
            let id = String(f.id)
            let poster = f.posterPath.flatMap { $0.isEmpty ? nil : WidgetImageSource.moviePoster($0) }
            let wide = f.backdropPath.flatMap { $0.isEmpty ? nil : WidgetImageSource.movieBackdrop($0) }
            var sub: [String] = []
            if let d = f.releaseDate, !d.isEmpty { sub.append("Out " + NowInCinemas.shortDay(d)) }
            if !f.genres.isEmpty { sub.append(f.genres.prefix(2).joined(separator: ", ")) }
            releases.append(WidgetRelease(id: id, kind: .movie, title: f.title, subtitle: sub.joined(separator: " · "),
                                          date: NowInCinemas.releaseDay(f, calendar: calendar) ?? today, hasTime: false,
                                          image: image(id, poster, false), backdrop: image(id, wide, true),
                                          link: ItemRoute.movie(f.id, list: onList.contains(f.id) ? watchlistSlug : nil).string))
        }
        return WidgetCinemas(films: releases, watchlisted: releases.map(\.id).filter { onList.contains(Int($0) ?? -1) })
    }
}
