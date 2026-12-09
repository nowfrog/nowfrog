import Foundation

/// One episode as the metadata sources describe it (never stored in the TVfrog file; cached on the phone).
public struct Episode: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var season: Int
    public var number: Int
    public var name: String
    /// `YYYY-MM-DD` (the source's local air day), if known.
    public var airdate: String?
    /// ISO-8601 air time with offset, if known.
    public var airstamp: String?
    public var runtime: Int?
    /// Plain text.
    public var summary: String?
    public var image: String?

    public init(season: Int, number: Int, name: String = "", airdate: String? = nil, airstamp: String? = nil,
                runtime: Int? = nil, summary: String? = nil, image: String? = nil) {
        self.season = season
        self.number = number
        self.name = name
        self.airdate = airdate
        self.airstamp = airstamp
        self.runtime = runtime
        self.summary = summary
        self.image = image
    }

    public var key: EpisodeKey { EpisodeKey(season: season, number: number) }
    public var id: String { key.key }
    /// `E05: Title` as in the web app's season list.
    public var rowTitle: String { String(format: "E%02d", number) + (name.isEmpty ? "" : ": \(name)") }
}

/// Watching logic: what to watch next, what airs next, progress. Ported from the web app (`app.js`
/// getNextForWatchlist, calcNextEp, showCalendar) with two fixes: "aired" uses the exact air time when known and
/// the phone's local day otherwise (the web used the UTC date), and the countdown counts calendar days, so "Today"
/// can appear (the web's ceil() never produced 0).
public enum TVSchedule {
    public enum Countdown: Equatable, Sendable {
        case today
        case tomorrow
        case days(Int)

        public var label: String {
            switch self {
            case .today: return "today"
            case .tomorrow: return "tomorrow"
            case .days(let n): return "in \(n) days"
            }
        }

        /// The calendar card's big label.
        public var short: String {
            switch self {
            case .today: return "TODAY"
            case .tomorrow: return "TMR"
            case .days(let n): return "\(n)"
            }
        }
    }

    public struct SeasonGroup: Equatable, Sendable, Identifiable {
        public let season: Int
        public let episodes: [Episode]
        public var id: Int { season }
        public var title: String { season == 0 ? "Specials" : "Season \(season)" }
    }

    public struct Progress: Equatable, Sendable {
        public var watched: Int
        public var aired: Int
        public var total: Int
        public var fraction: Double { total == 0 ? 0 : Double(watched) / Double(total) }
    }

    public struct NextUpItem: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let episode: Episode
        /// Aired and unwatched besides `episode` ("+N left").
        public let left: Int
        public var id: String { show.id.key }
    }

    public struct UpcomingItem: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let episode: Episode
        public let date: Date
        public let countdown: Countdown
        public var id: String { show.id.key }
    }

    /// When the episode airs: the exact time if known, else the start of its air day on this phone.
    public static func airDate(_ e: Episode, calendar: Calendar) -> Date? {
        if let s = e.airstamp, let d = TVDates.parseTimestamp(s) { return d }
        if let day = e.airdate { return TVDates.startOfDay(String(day.prefix(10)), calendar) }
        return nil
    }

    public static func isAired(_ e: Episode, source: ShowSource, now: Date, calendar: Calendar) -> Bool {
        guard let d = airDate(e, calendar: calendar) else { return source.isAnime }
        return d <= now
    }

    static func sorted(_ episodes: [Episode]) -> [Episode] { episodes.sorted { $0.key < $1.key } }

    public static func aired(_ episodes: [Episode], source: ShowSource, now: Date, calendar: Calendar) -> [Episode] {
        sorted(episodes).filter { isAired($0, source: source, now: now, calendar: calendar) }
    }

    /// The first unwatched aired episode after the last watched one; failing that the first unwatched aired one.
    public static func nextToWatch(_ episodes: [Episode], watched: Set<EpisodeKey>, source: ShowSource, now: Date,
                                   calendar: Calendar) -> Episode? {
        let list = aired(episodes, source: source, now: now, calendar: calendar)
        guard !list.isEmpty else { return nil }
        let lastWatched = list.lastIndex { watched.contains($0.key) } ?? -1
        if let e = list[(lastWatched + 1)...].first(where: { !watched.contains($0.key) }) { return e }
        return list.first { !watched.contains($0.key) }
    }

    public static func leftAfterNext(_ episodes: [Episode], watched: Set<EpisodeKey>, source: ShowSource, now: Date,
                                     calendar: Calendar) -> Int {
        let list = aired(episodes, source: source, now: now, calendar: calendar)
        return max(0, list.filter { !watched.contains($0.key) }.count - 1)
    }

    /// `nextToWatch` and `leftAfterNext` from one pass over the aired episodes (Next Up runs it for every followed show).
    static func nextAndLeft(_ episodes: [Episode], watched: Set<EpisodeKey>, source: ShowSource, now: Date,
                            calendar: Calendar) -> (next: Episode, left: Int)? {
        let list = aired(episodes, source: source, now: now, calendar: calendar)
        guard !list.isEmpty else { return nil }
        let lastWatched = list.lastIndex { watched.contains($0.key) } ?? -1
        guard let next = list[(lastWatched + 1)...].first(where: { !watched.contains($0.key) })
                ?? list.first(where: { !watched.contains($0.key) }) else { return nil }
        let unwatched = list.reduce(0) { $0 + (watched.contains($1.key) ? 0 : 1) }
        return (next, max(0, unwatched - 1))
    }

    /// The nearest episode that has not aired yet and has a date.
    public static func nextAiring(_ episodes: [Episode], source: ShowSource, now: Date, calendar: Calendar) -> Episode? {
        episodes
            .compactMap { e -> (Episode, Date)? in
                guard let d = airDate(e, calendar: calendar), d > now else { return nil }
                return (e, d)
            }
            .min { $0.1 < $1.1 || ($0.1 == $1.1 && $0.0.key < $1.0.key) }?.0
    }

    public static func countdown(to date: Date, now: Date, calendar: Calendar) -> Countdown {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case ...0: return .today
        case 1: return .tomorrow
        default: return .days(days)
        }
    }

    /// "Next: S02E01: Title in 3 days" for the show detail, or nil.
    public static func nextLine(_ episodes: [Episode], source: ShowSource, now: Date, calendar: Calendar) -> String? {
        guard let e = nextAiring(episodes, source: source, now: now, calendar: calendar),
              let d = airDate(e, calendar: calendar) else { return nil }
        let name = e.name.isEmpty ? "" : ": \(e.name)"
        return "Next: \(e.key.code)\(name) \(countdown(to: d, now: now, calendar: calendar).label)"
    }

    public static func seasons(_ episodes: [Episode]) -> [SeasonGroup] {
        Dictionary(grouping: sorted(episodes), by: \.season)
            .map { SeasonGroup(season: $0.key, episodes: $0.value) }
            .sorted { $0.season < $1.season }
    }

    public static func progress(_ episodes: [Episode], watched: Set<EpisodeKey>, source: ShowSource, now: Date,
                                calendar: Calendar) -> Progress {
        Progress(watched: episodes.filter { watched.contains($0.key) }.count,
                 aired: aired(episodes, source: source, now: now, calendar: calendar).count,
                 total: episodes.count)
    }

    /// Unwatched episodes listed before `key` ("Mark all previous episodes as watched too?").
    public static func unwatchedBefore(_ key: EpisodeKey, in episodes: [Episode], watched: Set<EpisodeKey>) -> [EpisodeKey] {
        sorted(episodes).map(\.key).filter { $0 < key && !watched.contains($0) }
    }

    /// Followed shows with something aired left to watch, by name.
    public static func nextUp(_ doc: TVDocument, episodes: [String: [Episode]], now: Date, calendar: Calendar) -> [NextUpItem] {
        doc.followed.compactMap { id -> NextUpItem? in
            guard let show = doc.show(id), let eps = episodes[id.key] else { return nil }
            let watched = doc.watchedSet(id)
            guard let found = nextAndLeft(eps, watched: watched, source: id.source, now: now, calendar: calendar) else { return nil }
            return NextUpItem(show: show, episode: found.next, left: found.left)
        }
        .sorted { $0.show.name.localizedCaseInsensitiveCompare($1.show.name) == .orderedAscending }
    }

    /// Each followed show's next episode to air, soonest first.
    public static func upcoming(_ doc: TVDocument, episodes: [String: [Episode]], now: Date, calendar: Calendar) -> [UpcomingItem] {
        doc.followed.compactMap { id -> UpcomingItem? in
            guard let show = doc.show(id), let eps = episodes[id.key],
                  let next = nextAiring(eps, source: id.source, now: now, calendar: calendar),
                  let date = airDate(next, calendar: calendar) else { return nil }
            return UpcomingItem(show: show, episode: next, date: date, countdown: countdown(to: date, now: now, calendar: calendar))
        }
        .sorted { ($0.date, $0.show.name) < ($1.date, $1.show.name) }
    }
}

/// What the TV Shows screens and the Today card show from the whole library: worked out once per change, off the main
/// thread, and kept (the screens used to recompute Next Up and the Calendar from every cached episode on every redraw).
public struct TVDerived: Equatable, Sendable {
    public var nextUp: [TVSchedule.NextUpItem] = []
    public var upcoming: [TVSchedule.UpcomingItem] = []

    public init() {}

    public static func compute(_ doc: TVDocument, episodes: [String: [Episode]], now: Date, calendar: Calendar) -> TVDerived {
        var d = TVDerived()
        d.nextUp = TVSchedule.nextUp(doc, episodes: episodes, now: now, calendar: calendar)
        d.upcoming = TVSchedule.upcoming(doc, episodes: episodes, now: now, calendar: calendar)
        return d
    }
}
