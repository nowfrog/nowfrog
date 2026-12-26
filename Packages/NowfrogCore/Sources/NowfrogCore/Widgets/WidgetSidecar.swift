import Foundation

// The new widgets' second file next to Today's snapshot: `Widgets/sidecar.json` in the App Group. The app writes it
// with the snapshot (`WidgetPublisher`); the widget extension only reads it. It carries what the snapshot does not:
// the life weeks (never the birth date itself), today's time spent with the daily limit, the reminders done today,
// the next releases, what is playing, the backlog, the Presence history and the books on the shelf.
//
// Privacy (the snapshot's rules): no Diary (Journal, ExploreIT, SmileAI), no Photos, no Finance, no money at all.
// None of those has a field here, and `WidgetSidecarPrivacy` drops anything whose link is not an allowed section,
// on writing and again on reading.

public struct WidgetSidecar: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let fileName = "sidecar.json"

    public var version: Int
    public var generatedAt: Date
    public var life: WidgetLife?
    public var timeSpent: WidgetTimeSpent?
    /// Reminders completed on the day of `generatedAt`.
    public var remindersDone: Int
    /// The next episodes and films coming out (soonest first, at most four).
    public var releases: [WidgetRelease]
    public var nowPlaying: WidgetNowPlaying?
    /// Games not started and films on the watchlist, alternating (the wheel's candidates).
    public var backlog: [WidgetItem]
    public var ticker: [WidgetTickerRow]
    /// Books being read, with progress.
    public var shelf: [WidgetItem]
    /// Films now in Italian cinemas (`WidgetCinemas`), for the "Coming out" poster.
    public var cinemas: WidgetCinemas
    /// The music widgets' playlists, recents, mixes and listening stats (`WidgetMusicShelf`).
    public var musicShelf: WidgetMusicShelf?
    /// The track played last, kept when the player is empty (the app restarted): Now Playing shows it and its
    /// button resumes it. Absent in files written before it existed.
    public var lastPlayed: WidgetLastPlayed?

    public init(version: Int = WidgetSidecar.currentVersion, generatedAt: Date, life: WidgetLife? = nil,
                timeSpent: WidgetTimeSpent? = nil, remindersDone: Int = 0, releases: [WidgetRelease] = [],
                nowPlaying: WidgetNowPlaying? = nil, backlog: [WidgetItem] = [], ticker: [WidgetTickerRow] = [],
                shelf: [WidgetItem] = [], cinemas: WidgetCinemas = WidgetCinemas(), musicShelf: WidgetMusicShelf? = nil,
                lastPlayed: WidgetLastPlayed? = nil) {
        self.musicShelf = musicShelf
        self.lastPlayed = lastPlayed
        self.version = version
        self.generatedAt = generatedAt
        self.life = life
        self.timeSpent = timeSpent
        self.remindersDone = remindersDone
        self.releases = releases
        self.nowPlaying = nowPlaying
        self.backlog = backlog
        self.ticker = ticker
        self.shelf = shelf
        self.cinemas = cinemas
    }

    /// Reminders done on the day of `date` as far as the file knows (0 once that day is over).
    public func remindersDone(at date: Date, calendar: Calendar) -> Int {
        calendar.isDate(date, inSameDayAs: generatedAt) ? remindersDone : 0
    }

    public var imageNames: Set<String> {
        var out = Set<String>()
        for i in backlog + shelf {
            if let n = i.image { out.insert(n) }
            if let n = i.backdrop { out.insert(n) }
        }
        for r in releases + cinemas.films {
            if let n = r.image { out.insert(n) }
            if let n = r.backdrop { out.insert(n) }
        }
        if let n = nowPlaying?.image { out.insert(n) }
        if let n = lastPlayed?.image { out.insert(n) }
        if let m = musicShelf { out.formUnion(m.imageNames) }
        return out
    }

    private enum CodingKeys: String, CodingKey {
        case version, generatedAt, life, timeSpent, remindersDone, releases, nowPlaying, backlog, ticker, shelf, cinemas, musicShelf
        case lastPlayed
    }

    /// Tolerant of fields later versions add: a missing one reads as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        life = try c.decodeIfPresent(WidgetLife.self, forKey: .life)
        timeSpent = try c.decodeIfPresent(WidgetTimeSpent.self, forKey: .timeSpent)
        remindersDone = try c.decodeIfPresent(Int.self, forKey: .remindersDone) ?? 0
        releases = try c.decodeIfPresent([WidgetRelease].self, forKey: .releases) ?? []
        nowPlaying = try c.decodeIfPresent(WidgetNowPlaying.self, forKey: .nowPlaying)
        backlog = try c.decodeIfPresent([WidgetItem].self, forKey: .backlog) ?? []
        ticker = try c.decodeIfPresent([WidgetTickerRow].self, forKey: .ticker) ?? []
        shelf = try c.decodeIfPresent([WidgetItem].self, forKey: .shelf) ?? []
        cinemas = try c.decodeIfPresent(WidgetCinemas.self, forKey: .cinemas) ?? WidgetCinemas()
        musicShelf = try? c.decodeIfPresent(WidgetMusicShelf.self, forKey: .musicShelf)
        lastPlayed = try? c.decodeIfPresent(WidgetLastPlayed.self, forKey: .lastPlayed)
    }

    public func encoded() throws -> Data { try WidgetSnapshot.encoder().encode(self) }

    /// Nil for a newer format or a damaged file (the widgets then show their empty state).
    public static func decode(_ data: Data) -> WidgetSidecar? {
        guard let s = try? WidgetSnapshot.decoder().decode(WidgetSidecar.self, from: data), s.version <= currentVersion else {
            return nil
        }
        return WidgetSidecarPrivacy.sanitized(s)
    }
}

/// Where the life weeks stand: enough for the widget to move on by itself, without the birth date.
public struct WidgetLife: Codable, Equatable, Sendable {
    /// The week being lived (the birth week is 0) when the file was written.
    public var weekIndex: Int
    /// When that week started.
    public var weekStart: Date
    public var totalWeeks: Int
    public var expectedEnd: Date
    /// Seconds from the start of life to `expectedEnd`.
    public var span: Double

    public init(weekIndex: Int, weekStart: Date, totalWeeks: Int, expectedEnd: Date, span: Double) {
        self.weekIndex = weekIndex
        self.weekStart = weekStart
        self.totalWeeks = totalWeeks
        self.expectedEnd = expectedEnd
        self.span = span
    }

    public static func make(_ clock: LifeClock, now: Date) -> WidgetLife {
        let index = clock.currentWeekIndex(at: now)
        return WidgetLife(weekIndex: index, weekStart: clock.birth.addingTimeInterval(Double(index) * LifeClock.secondsPerWeek),
                          totalWeeks: clock.expectedTotalWeeks, expectedEnd: clock.expectedEnd,
                          span: clock.expectedYears * LifeClock.secondsPerYear)
    }

    /// The week being lived at `date` (never before the file's own week).
    public func weekIndex(at date: Date) -> Int {
        let passed = Int((date.timeIntervalSince(weekStart) / LifeClock.secondsPerWeek).rounded(.down))
        return weekIndex + max(0, passed)
    }

    public func fraction(at date: Date) -> Double {
        guard span > 0 else { return 1 }
        return min(1, max(0, 1 - expectedEnd.timeIntervalSince(date) / span))
    }

    /// 0…1 of the calendar year gone at `date`.
    public static func yearFraction(_ date: Date, calendar: Calendar) -> Double {
        guard let year = calendar.dateInterval(of: .year, for: date), year.duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(year.start) / year.duration))
    }
}

/// Today's time spent as the Life Clock counts it, and the daily total limit when it is on.
public struct WidgetTimeSpent: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Hashable, Sendable {
        /// `TimeSpentCategory` raw value.
        public var category: String
        public var title: String
        public var minutes: Double

        public init(category: String, title: String, minutes: Double) {
            self.category = category
            self.title = title
            self.minutes = minutes
        }
    }

    /// The start of the day the numbers are for.
    public var day: Date
    /// Dedicated minutes (music is not counted).
    public var minutes: Double
    public var tvMinutes: Double
    public var limitMinutes: Int?
    /// The busiest categories today, at most three.
    public var top: [Row]

    public init(day: Date, minutes: Double, tvMinutes: Double, limitMinutes: Int?, top: [Row]) {
        self.day = day
        self.minutes = minutes
        self.tvMinutes = tvMinutes
        self.limitMinutes = limitMinutes
        self.top = top
    }

    /// The minutes for the day of `date`: 0 on a later day, until the app writes again.
    public func minutes(at date: Date, calendar: Calendar) -> Double {
        calendar.isDate(date, inSameDayAs: day) ? minutes : 0
    }

    public func tvMinutes(at date: Date, calendar: Calendar) -> Double {
        calendar.isDate(date, inSameDayAs: day) ? tvMinutes : 0
    }
}

/// An episode or a film coming out: the Poster widget's countdown.
public struct WidgetRelease: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    /// `.episode` or `.movie`.
    public var kind: WidgetItem.Kind
    public var title: String
    /// "S02E04 · Name" for an episode, the release year for a film.
    public var subtitle: String
    public var date: Date
    /// False for a day-only date (a film's release day, an episode without an air time).
    public var hasTime: Bool
    public var image: String?
    public var backdrop: String?
    public var link: String

    public init(id: String, kind: WidgetItem.Kind, title: String, subtitle: String, date: Date, hasTime: Bool,
                image: String? = nil, backdrop: String? = nil, link: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.date = date
        self.hasTime = hasTime
        self.image = image
        self.backdrop = backdrop
        self.link = link
    }
}

/// The track in the player: title, artist, artwork and whether it is playing.
public struct WidgetNowPlaying: Codable, Equatable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var image: String?
    public var isPlaying: Bool
    public var link: String
    /// The track's length in seconds (nil when unknown).
    public var duration: Double?
    /// Seconds played when the file was written.
    public var elapsed: Double?
    /// While playing: when the track would have started had it played straight through (whole seconds), so the
    /// widget's progress runs by itself (`ProgressView(timerInterval:)`).
    public var startedAt: Date?
    public var shuffle: Bool?

    public init(title: String, artist: String, image: String? = nil, isPlaying: Bool, link: String,
                duration: Double? = nil, elapsed: Double? = nil, startedAt: Date? = nil, shuffle: Bool? = nil) {
        self.title = title
        self.artist = artist
        self.image = image
        self.isPlaying = isPlaying
        self.link = link
        self.duration = duration
        self.elapsed = elapsed
        self.startedAt = startedAt
        self.shuffle = shuffle
    }

    /// The span the progress runs over while playing; nil when paused or the length is unknown.
    public var playingInterval: ClosedRange<Date>? {
        guard isPlaying, let s = startedAt, let d = duration, d > 0 else { return nil }
        return s...s.addingTimeInterval(d)
    }
}

/// The track played last: what Now Playing shows when the player is empty, and what its button resumes (through
/// the app's audio playback intent, from `source` when the widgets may start it).
public struct WidgetLastPlayed: Codable, Equatable, Hashable, Sendable {
    public var trackId: String
    public var title: String
    public var artist: String
    public var image: String?
    /// The source it played from (`WidgetMusicSource` token), only one a widget may start without opening the app;
    /// nil: the button starts Liked Songs (at this track when it is liked).
    public var source: String?
    /// Seconds played when it stopped.
    public var position: Double
    public var duration: Double?
    public var playedAt: Date
    public var link: String

    public init(trackId: String, title: String, artist: String, image: String? = nil, source: String? = nil,
                position: Double = 0, duration: Double? = nil, playedAt: Date, link: String = WidgetSnapshotBuilder.musicLink) {
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.image = image
        self.source = source
        self.position = position
        self.duration = duration
        self.playedAt = playedAt
        self.link = link
    }

    /// A source the button may start: a token that parses, plays without opening nowfrog (not an album) and that
    /// the shelf allows (`WidgetMusicShelf.allowsAutoplay`; without a shelf only Liked Songs).
    public static func playableSource(_ token: String?, shelf: WidgetMusicShelf?) -> WidgetMusicSource? {
        guard let token, let s = WidgetMusicSource(token: token), s.playsWithoutOpening, s != .lastPlaylist else { return nil }
        if let shelf { return shelf.allowsAutoplay(s) ? s : nil }
        return s == .liked ? s : nil
    }
}

// MARK: - Privacy

public enum WidgetSidecarPrivacy {
    public static func sanitized(_ s: WidgetSidecar) -> WidgetSidecar {
        var out = s
        out.backlog = s.backlog.filter {
            ($0.kind == .game && allowed($0.link, .games)) || ($0.kind == .movie && allowed($0.link, .movies))
        }
        out.shelf = s.shelf.filter { $0.kind == .book && allowed($0.link, .books) }
        out.releases = s.releases.filter {
            ($0.kind == .episode && allowed($0.link, .tvShows)) || ($0.kind == .movie && allowed($0.link, .movies))
        }
        out.cinemas.films = s.cinemas.films.filter { $0.kind == .movie && allowed($0.link, .movies) }
        let shown = Set(out.cinemas.films.map(\.id))
        out.cinemas.watchlisted = s.cinemas.watchlisted.filter { shown.contains($0) }
        out.ticker = s.ticker.filter { allowed($0.link, .presence) }
        out.nowPlaying = s.nowPlaying.flatMap { allowed($0.link, .music) ? $0 : nil }
        out.musicShelf = s.musicShelf.map { WidgetMusicShelf.sanitized($0) { allowed($0, .music) } }
        out.lastPlayed = s.lastPlayed.flatMap { lp in
            guard allowed(lp.link, .music) else { return nil }
            var clean = lp
            clean.source = WidgetLastPlayed.playableSource(lp.source, shelf: out.musicShelf)?.token
            clean.position = max(0, lp.position)
            return clean
        }
        out.remindersDone = max(0, s.remindersDone)
        return out
    }

    private static func allowed(_ link: String, _ section: AppSection) -> Bool {
        guard WidgetPrivacy.isAllowed(link: link), let parsed = OpenLink(string: link) else { return false }
        switch parsed {
        case .item(let route): return route.section == section
        case .section(let s): return s == section
        }
    }
}

extension WidgetImages {
    /// Files in the folder that neither widget file uses.
    public static func stale(existing: [String], keep: Set<String>) -> [String] {
        existing.filter { $0.hasSuffix(".jpg") && !keep.contains($0) }
    }
}

// MARK: - Builder

/// Builds the sidecar from what the sections hold in memory. Pure.
public enum WidgetSidecarBuilder {
    public struct Input: Sendable {
        public struct NowPlaying: Sendable {
            public var track: Track
            public var isPlaying: Bool
            /// Seconds played and the track's length (0 = unknown), and the queue's shuffle.
            public var position: Double
            public var duration: Double
            public var shuffle: Bool

            public init(track: Track, isPlaying: Bool, position: Double = 0, duration: Double = 0, shuffle: Bool = false) {
                self.track = track
                self.isPlaying = isPlaying
                self.position = position
                self.duration = duration
                self.shuffle = shuffle
            }
        }

        public var now: Date
        public var life: LifeClock?
        public var timeSpent: TimeSpentLedger?
        public var limits: TimeLimits
        public var reminders: [Reminder]
        /// The TV schedule's upcoming episodes (`TVSchedule.UpcomingItem`).
        public var upcoming: [TVSchedule.UpcomingItem]
        /// Every film on the watchlist, in its order.
        public var watchlist: [Movie]
        public var watchlistSlug: String?
        public var games: [GameRecord]
        public var nowPlaying: NowPlaying?
        public var presence: [PresenceSnapshot]
        /// Books being read (`TodayBooks.reading`).
        public var books: [Book]
        /// Films now in Italian cinemas (`NowInCinemas`, cached by Movies).
        public var cinemas: [CinemaFilm]
        /// The music widgets' shelf as the app built it (`WidgetMusicShelfBuilder`), covers still as URLs.
        public var musicShelf: WidgetMusicShelf?
        /// The track played last as the app remembers it (the player's, else the library's history).
        public var lastPlayed: LastPlayed?

        /// What the app remembers of the last track (kept in its own state folder between launches).
        public struct LastPlayed: Codable, Equatable, Sendable {
            public var track: Track
            /// The `WidgetMusicSource` token of the context it played from (nil: search, radio…).
            public var source: String?
            public var position: Double
            public var at: Date

            public init(track: Track, source: String?, position: Double, at: Date) {
                self.track = track
                self.source = source
                self.position = position
                self.at = at
            }

            /// The token of a player context (`PlayContext`), nil for one a widget cannot start.
            public static func source(type: String, id: String?) -> String? {
                WidgetMusicShelfBuilder.ContextPlay(type: type, id: id, last: 0, plays: 0).token
            }
        }

        public init(now: Date, life: LifeClock? = nil, timeSpent: TimeSpentLedger? = nil, limits: TimeLimits = TimeLimits(),
                    reminders: [Reminder] = [], upcoming: [TVSchedule.UpcomingItem] = [], watchlist: [Movie] = [],
                    watchlistSlug: String? = nil, games: [GameRecord] = [], nowPlaying: NowPlaying? = nil,
                    presence: [PresenceSnapshot] = [], books: [Book] = [], cinemas: [CinemaFilm] = [],
                    musicShelf: WidgetMusicShelf? = nil, lastPlayed: LastPlayed? = nil) {
            self.now = now
            self.musicShelf = musicShelf
            self.lastPlayed = lastPlayed
            self.life = life
            self.timeSpent = timeSpent
            self.limits = limits
            self.reminders = reminders
            self.upcoming = upcoming
            self.watchlist = watchlist
            self.watchlistSlug = watchlistSlug
            self.games = games
            self.nowPlaying = nowPlaying
            self.presence = presence
            self.books = books
            self.cinemas = cinemas
        }
    }

    public static let maxReleases = 4
    public static let maxBacklogEach = 12
    public static let maxShelf = 8
    public static let tickerPoints = 14

    public static func build(_ input: Input, calendar: Calendar) -> (sidecar: WidgetSidecar, images: [WidgetImageJob]) {
        let now = input.now
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        var jobs: [WidgetImageJob] = []
        func image(_ kind: WidgetItem.Kind, _ id: String, _ source: WidgetImageSource?, backdrop: Bool = false) -> String? {
            guard let source else { return nil }
            let name = WidgetImages.name(kind: kind, id: id, source: "\(source)", backdrop: backdrop)
            jobs.append(WidgetImageJob(name: name, source: source, backdrop: backdrop))
            return name
        }
        func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }

        let life = input.life.map { WidgetLife.make($0, now: now) }

        var spent: WidgetTimeSpent?
        if let ledger = input.timeSpent {
            let minutes = ledger.minutes(.all, from: today, to: tomorrow)
            let tv = ledger.minutes(.category(.tv), from: today, to: tomorrow)
            let top = TimeSpentCategory.dedicated
                .map { WidgetTimeSpent.Row(category: $0.rawValue, title: $0.title, minutes: ledger.minutes(.category($0), from: today, to: tomorrow)) }
                .filter { $0.minutes > 0 }
                .sorted { $0.minutes > $1.minutes }
                .prefix(3)
            let limit = input.limits.limit(.total, .day)
            spent = WidgetTimeSpent(day: today, minutes: minutes, tvMinutes: tv,
                                    limitMinutes: limit.isOn && limit.minutes > 0 ? limit.minutes : nil, top: Array(top))
        }

        let done = input.reminders.filter { r in r.completedAt.map { $0 >= today && $0 < tomorrow } ?? false }.count

        // Releases: episodes still to air, and films whose release day is today or later.
        var releases: [WidgetRelease] = []
        for u in input.upcoming where u.date > now {
            let e = u.episode
            let poster = u.show.image?.best.map(WidgetImageSource.url)
            let wide = nonEmpty(e.image).map(WidgetImageSource.url) ?? u.show.image?.large.map(WidgetImageSource.url)
            releases.append(WidgetRelease(id: u.show.id.key + "|" + e.key.key, kind: .episode, title: u.show.name,
                                          subtitle: e.name.isEmpty ? e.key.code : e.key.code + " · " + e.name,
                                          date: u.date, hasTime: e.airstamp != nil,
                                          image: image(.episode, u.show.id.key, poster),
                                          backdrop: image(.episode, u.show.id.key + "|" + e.key.key, wide, backdrop: true),
                                          link: ItemRoute.tvShow(u.show.id.key).string))
        }
        func releaseDay(_ m: Movie) -> Date? {
            guard let s = nonEmpty(m.releaseDate) else { return nil }
            return TVDates.startOfDay(String(s.prefix(10)), calendar)
        }
        for m in input.watchlist {
            guard let day = releaseDay(m), day >= today else { continue }
            releases.append(WidgetRelease(id: String(m.id), kind: .movie, title: m.title,
                                          subtitle: String(m.releaseDate?.prefix(4) ?? ""), date: day, hasTime: false,
                                          image: image(.movie, String(m.id), nonEmpty(m.posterPath).map(WidgetImageSource.moviePoster)),
                                          backdrop: image(.movie, String(m.id), nonEmpty(m.backdropPath).map(WidgetImageSource.movieBackdrop),
                                                          backdrop: true),
                                          link: ItemRoute.movie(m.id, list: input.watchlistSlug).string))
        }
        releases = Array(releases.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset
        }.map(\.element).prefix(maxReleases))

        let cinemas = WidgetComingOut.make(input.cinemas, watchlist: input.watchlist, watchlistSlug: input.watchlistSlug,
                                           today: today, calendar: calendar) { id, source, backdrop in
            image(.movie, id, source, backdrop: backdrop)
        }

        var nowPlaying: WidgetNowPlaying?
        if let p = input.nowPlaying {
            let t = p.track
            nowPlaying = WidgetNowPlaying(title: t.title, artist: t.artists.joined(separator: ", "),
                                          image: image(.track, t.id, nonEmpty(t.artworkUrl).map(WidgetImageSource.url)),
                                          isPlaying: p.isPlaying, link: WidgetSnapshotBuilder.musicLink,
                                          duration: p.duration > 0 ? p.duration : (t.durationSec > 0 ? Double(t.durationSec) : nil),
                                          elapsed: p.isPlaying ? nil : max(0, p.position),
                                          startedAt: p.isPlaying ? Date(timeIntervalSince1970: (now.timeIntervalSince1970 - max(0, p.position)).rounded()) : nil,
                                          shuffle: p.shuffle)
        }
        let musicShelf = input.musicShelf?.forWidget { id, source in image(.playlist, id, source) }
        let lastPlayed = input.lastPlayed.map { lp in
            let t = lp.track
            return WidgetLastPlayed(trackId: t.id, title: t.title, artist: t.artists.joined(separator: ", "),
                                    image: image(.track, t.id, nonEmpty(t.artworkUrl).map(WidgetImageSource.url)),
                                    source: lp.source, position: max(0, lp.position),
                                    duration: t.durationSec > 0 ? Double(t.durationSec) : nil, playedAt: lp.at)
        }

        // Backlog: games not started and films already out, alternating.
        let games = input.games.filter { $0.status == .backlog }.prefix(maxBacklogEach).map { g in
            let sources = GameCover.sources(g)
            return WidgetItem(id: g.id, kind: .game, title: g.title, subtitle: g.platform,
                              image: image(.game, g.id + "|" + "\(sources)", sources.isEmpty ? nil : WidgetImageSource.game(id: g.id)),
                              link: ItemRoute.game(g.id).string)
        }
        let films = input.watchlist.filter { m in releaseDay(m).map { $0 <= today } ?? true }.prefix(maxBacklogEach).map { m in
            WidgetItem(id: String(m.id), kind: .movie, title: m.title, subtitle: m.year ?? "",
                       image: image(.movie, String(m.id), nonEmpty(m.posterPath).map(WidgetImageSource.moviePoster)),
                       link: ItemRoute.movie(m.id, list: input.watchlistSlug).string)
        }
        let backlog = BacklogWheel.candidates(games: Array(games), movies: Array(films), limit: maxBacklogEach * 2)

        let shelf = input.books.prefix(maxShelf).map { b in
            let hasCover = !b.cover.isEmpty || !b.coverUrl.isEmpty
            return WidgetItem(id: b.id, kind: .book, title: b.title, subtitle: b.firstAuthor,
                              progress: b.progress.map { min(1, max(0, $0)) },
                              image: image(.book, b.id + "|" + b.cover + "|" + b.coverUrl, hasCover ? WidgetImageSource.book(id: b.id) : nil),
                              link: ItemRoute.book(b.id).string)
        }

        let sidecar = WidgetSidecar(generatedAt: now, life: life, timeSpent: spent, remindersDone: done, releases: releases,
                                    nowPlaying: nowPlaying, backlog: backlog,
                                    ticker: PresenceTicker.rows(input.presence, maxPoints: tickerPoints), shelf: Array(shelf),
                                    cinemas: cinemas, musicShelf: musicShelf, lastPlayed: lastPlayed)
        let clean = WidgetSidecarPrivacy.sanitized(sidecar)
        let used = clean.imageNames
        var seen = Set<String>()
        return (clean, jobs.filter { used.contains($0.name) && seen.insert($0.name).inserted })
    }
}

// MARK: - Counter taps

/// A +1 tapped on a counter in a widget, waiting for the app to add it through the CounterStore.
public struct WidgetCounterTap: Codable, Equatable, Sendable {
    public var counter: UUID
    public var delta: Int
    public var at: Date

    public init(counter: UUID, delta: Int, at: Date) {
        self.counter = counter
        self.delta = delta
        self.at = at
    }
}

/// Counters live in the app's own Documents, so a widget never writes them: like the reminder check-offs
/// (`WidgetCompletionQueue`), each tap is one small file in the App Group (`Widgets/CounterTaps/`) that the app adds
/// with `CounterStore.add(_:to:at:)` (at the time of the tap) as soon as it runs. The widget shows the queued taps
/// on top of the snapshot's count meanwhile.
public struct WidgetCounterTapQueue: Sendable {
    public static let folder = "CounterTaps"
    public static let darwinNotification = "com.nowfrog.app.widget.counter"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    public func enqueue(_ counter: UUID, delta: Int = 1, at: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ms = Int64((at.timeIntervalSince1970 * 1000).rounded())
        let url = directory.appendingPathComponent("\(ms)-\(UUID().uuidString).json")
        let tap = WidgetCounterTap(counter: counter, delta: delta, at: at)
        try WidgetSnapshot.encoder().encode(tap).write(to: url, options: WidgetFileProtection.data)
        return url
    }

    /// Oldest first; unreadable files are skipped.
    public func pending() -> [(url: URL, tap: WidgetCounterTap)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = WidgetSnapshot.decoder()
        return names.filter { $0.hasSuffix(".json") }.sorted().compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let t = try? decoder.decode(WidgetCounterTap.self, from: data) else {
                return nil
            }
            return (url, t)
        }
    }

    /// The queued taps of the day of `date`, added up per counter.
    public func pendingDeltas(on date: Date, calendar: Calendar) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for p in pending() where calendar.isDate(p.tap.at, inSameDayAs: date) {
            out[p.tap.counter, default: 0] += p.tap.delta
        }
        return out
    }

    public func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    public func removeUnreadable() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = WidgetSnapshot.decoder()
        for name in names where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            if (try? Data(contentsOf: url)).flatMap({ try? decoder.decode(WidgetCounterTap.self, from: $0) }) == nil {
                remove(url)
            }
        }
    }
}
