import Foundation

/// What the Wrapped reads, as the sections already hold it. Everything optional: a section never opened is simply
/// absent from the year.
public struct WrappedSources: Sendable {
    public var tv = TVDocument()
    /// Every entry of every "seen" list (`MovieCatalog.watchEvents()`).
    public var movieEvents: [Movie] = []
    public var books: [Book] = []
    /// The activity logs of `WrappedSources.activityFolders` (games sessions, reminders, counters, notes, voice memos,
    /// RSS, Social, Shop). Anything from another section is ignored.
    public var activity: [ActivityEvent] = []
    /// The Spotifrog plays (`MusicLibrary.wrappedPlays`).
    public var plays: [WrappedPlay] = []
    public var presence: [PresenceSnapshot] = []

    public init() {}

    /// The folders whose `activity.jsonl` the Wrapped reads. Never the Diary, Photos or Finance.
    public static let activityFolders: [UserFolder] = [.games, .reminders, .counters, .notes, .voiceMemos, .rss, .social, .shop]

    static let activitySections: Set<AppSection> = [.games, .reminders, .counters, .notes, .voiceMemos, .rss, .social, .shop]
}

/// One `plays` row of the Spotifrog library with its track.
public struct WrappedPlay: Equatable, Sendable {
    public var startedAtMs: Int64
    public var seconds: Double
    /// A counted play (heard long enough); skips add minutes only.
    public var counted: Bool
    public var track: WrappedTrack

    public init(startedAtMs: Int64, seconds: Double, counted: Bool, track: WrappedTrack) {
        self.startedAtMs = startedAtMs; self.seconds = seconds; self.counted = counted; self.track = track
    }

    var date: Date { Date(timeIntervalSince1970: Double(startedAtMs) / 1000) }
}

extension MusicLibrary {
    /// The finished plays started in [from, to) (ms), oldest first, with their tracks (for the Wrapped).
    public func wrappedPlays(from: Int64, to: Int64) async throws -> [WrappedPlay] {
        try await db.query("""
            SELECT p.started_at AS started_at, p.listened_sec AS listened_sec, p.counted AS counted,
                   t.id, t.title, t.artists_json, t.artist_id, t.album, t.album_id, t.duration_sec, t.artwork_url
            FROM plays p JOIN tracks t ON t.id = p.track_id
            WHERE p.started_at >= ? AND p.started_at < ? AND p.listened_sec > 0
            ORDER BY p.started_at, p.id
            """, [.int(from), .int(to)])
            .map { row in
                WrappedPlay(startedAtMs: row["started_at"]?.int ?? 0, seconds: row["listened_sec"]?.double ?? 0,
                            counted: (row["counted"]?.int ?? 0) != 0, track: WrappedTrack(MusicLibrary.rowToTrack(row)))
            }
    }
}

/// Works out a `WrappedYear` from the sources. Pure; days and months in `calendar`.
public enum WrappedBuilder {
    /// Tracks kept as the stories' background music.
    public static let soundtrackSize = 12

    public static func build(year: Int, sources s: WrappedSources, calendar: Calendar) -> WrappedYear {
        var y = WrappedYear(year: year)
        let inYear: (Date) -> Bool = { calendar.component(.year, from: $0) == year }
        let month: (Date) -> Int = { calendar.component(.month, from: $0) - 1 }
        var months = Array(repeating: 0.0, count: 12)

        y.tv = tv(s.tv, inYear: inYear, month: month, months: &months)
        y.movies = movies(s.movieEvents, calendar: calendar, inYear: inYear, month: month, months: &months)
        y.music = music(s.plays, inYear: inYear, month: month, months: &months)
        y.books = books(s.books, inYear: inYear)

        let events = s.activity.filter { WrappedSources.activitySections.contains($0.section) && inYear($0.at) }
        y.games = games(events, month: month, months: &months)
        y.life = life(events, presence: s.presence, year: year)
        y.words = words(events)
        y.world = world(events)
        y.months = months
        return y
    }

    /// The years with anything dated in the sources, oldest first (the archive builds each to see if it has pages).
    public static func candidateYears(_ s: WrappedSources, calendar: Calendar) -> [Int] {
        var years = Set<Int>()
        let add: (Date) -> Void = { years.insert(calendar.component(.year, from: $0)) }
        for marks in s.tv.watched.values { for m in marks.values { if let d = m.date { add(d) } } }
        for m in s.movieEvents { if let d = movieDay(m, calendar) { add(d) } }
        for b in s.books where b.status == .read { if let d = b.finishedAt { add(d) } }
        for e in s.activity where WrappedSources.activitySections.contains(e.section) { add(e.at) }
        for p in s.plays { add(p.date) }
        return years.sorted()
    }

    // MARK: Sections

    static func tv(_ doc: TVDocument, inYear: (Date) -> Bool, month: (Date) -> Int, months: inout [Double]) -> WrappedYear.TV? {
        var perShow: [String: (name: String, episodes: Int, minutes: Double)] = [:]
        for (key, marks) in doc.watched {
            guard let show = doc.shows[key] else { continue }
            let runtime = Double(show.runtimeMinutes ?? TVStats.defaultRuntime)
            for mark in marks.values {
                guard let at = mark.date, inYear(at) else { continue }
                perShow[key, default: (show.name, 0, 0)].episodes += 1
                perShow[key, default: (show.name, 0, 0)].minutes += runtime
                months[month(at)] += runtime
            }
        }
        guard !perShow.isEmpty else { return nil }
        let top = perShow.values.sorted { ($0.episodes, $0.minutes, $1.name) > ($1.episodes, $1.minutes, $0.name) }.first
        return WrappedYear.TV(episodes: perShow.values.reduce(0) { $0 + $1.episodes },
                              minutes: perShow.values.reduce(0) { $0 + $1.minutes },
                              shows: perShow.count,
                              top: top.map { WrappedRanked(name: $0.name, count: $0.episodes, minutes: $0.minutes) })
    }

    static func movieDay(_ m: Movie, _ calendar: Calendar) -> Date? {
        m.addedDate.flatMap { TVDates.startOfDay(String($0.prefix(10)), calendar) }
    }

    static func movies(_ events: [Movie], calendar: Calendar, inYear: (Date) -> Bool, month: (Date) -> Int,
                       months: inout [Double]) -> WrappedYear.Movies? {
        let watched = events.compactMap { m -> (Movie, Date)? in
            guard let d = movieDay(m, calendar), inYear(d) else { return nil }
            return (m, d)
        }
        guard !watched.isEmpty else { return nil }
        var minutes = 0.0
        var directors = Tally()
        var genres = Tally()
        var best: (title: String, rating: Double)?
        for (m, d) in watched {
            let runtime = Double(max(0, m.runtime ?? 0))
            minutes += runtime
            months[month(d)] += runtime
            for p in m.directors where !p.name.isEmpty { directors.add(p.name, minutes: runtime) }
            for g in m.genres where !g.isEmpty { genres.add(g, minutes: runtime) }
            if let r = m.ratingValue, r > (best?.rating ?? -1) { best = (m.title, r) }
        }
        return WrappedYear.Movies(films: watched.count, minutes: minutes, topDirector: directors.top(minCount: 2),
                                  topGenre: genres.top(minCount: 1), favourite: best?.title)
    }

    static func music(_ plays: [WrappedPlay], inYear: (Date) -> Bool, month: (Date) -> Int, months: inout [Double]) -> WrappedYear.Music? {
        var seconds = 0.0
        var counted = 0
        var tracks: [String: (track: WrappedTrack, plays: Int, seconds: Double, first: Int)] = [:]
        var artists: [String: (name: String, plays: Int, seconds: Double)] = [:]
        for (i, p) in plays.enumerated() where p.seconds > 0 {
            let d = p.date
            guard inYear(d) else { continue }
            seconds += p.seconds
            months[month(d)] += p.seconds / 60
            var t = tracks[p.track.id] ?? (p.track, 0, 0, i)
            t.seconds += p.seconds
            if p.counted { t.plays += 1; counted += 1 }
            tracks[p.track.id] = t
            let name = p.track.artists.first?.trimmingCharacters(in: .whitespaces) ?? ""
            let key = name.lowercased()
            if !key.isEmpty {
                var a = artists[key] ?? (name, 0, 0)
                a.seconds += p.seconds
                if p.counted { a.plays += 1 }
                artists[key] = a
            }
        }
        guard seconds > 0 else { return nil }
        let ranked = tracks.values.filter { $0.plays > 0 }
            .sorted { ($0.plays, $0.seconds, -$0.first) > ($1.plays, $1.seconds, -$1.first) }
        let topArtist = artists.values.filter { $0.plays > 0 }
            .sorted { ($0.seconds, $0.plays, $1.name) > ($1.seconds, $1.plays, $0.name) }.first
        return WrappedYear.Music(
            minutes: seconds / 60, plays: counted, tracks: ranked.count,
            artists: artists.values.filter { $0.plays > 0 }.count,
            topTrack: ranked.first.map { WrappedRanked(name: $0.track.title, detail: $0.track.artists.first, count: $0.plays,
                                                       minutes: $0.seconds / 60) },
            topArtist: topArtist.map { WrappedRanked(name: $0.name, count: $0.plays, minutes: $0.seconds / 60) },
            soundtrack: ranked.prefix(soundtrackSize).map(\.track))
    }

    static func books(_ books: [Book], inYear: (Date) -> Bool) -> WrappedYear.Books? {
        let done = books.filter { b in b.status == .read && b.finishedAt.map(inYear) == true }
        guard !done.isEmpty else { return nil }
        var authors = Tally()
        for b in done { for a in b.authors where !a.isEmpty { authors.add(a, minutes: 0) } }
        let longest = done.filter { $0.pageCount > 0 }.sorted { ($0.pageCount, $1.title) > ($1.pageCount, $0.title) }.first
        return WrappedYear.Books(finished: done.count, pages: done.reduce(0) { $0 + max(0, $1.pageCount) },
                                 longest: longest.map { WrappedRanked(name: $0.title, count: $0.pageCount) },
                                 topAuthor: authors.top(minCount: 2).map { WrappedRanked(name: $0.name, count: $0.count) })
    }

    /// Every logged session (as the Play Time screen counts them: imported sessions carry their real day).
    static func games(_ events: [ActivityEvent], month: (Date) -> Int, months: inout [Double]) -> WrappedYear.Games? {
        var perGame: [String: (title: String, minutes: Double, sessions: Int)] = [:]
        var sessions = 0
        for e in events where e.section == .games && e.kind == .played {
            let m = Double(GameStats.minutes(e))
            sessions += 1
            months[month(e.at)] += m
            var g = perGame[e.itemId] ?? (e.title, 0, 0)
            g.minutes += m
            g.sessions += 1
            perGame[e.itemId] = g
        }
        guard sessions > 0 else { return nil }
        let top = perGame.values.sorted { ($0.minutes, $0.sessions, $1.title) > ($1.minutes, $1.sessions, $0.title) }.first
        return WrappedYear.Games(minutes: perGame.values.reduce(0) { $0 + $1.minutes }, sessions: sessions, games: perGame.count,
                                 top: top.map { WrappedRanked(name: $0.title, count: $0.sessions, minutes: $0.minutes) })
    }

    static func life(_ events: [ActivityEvent], presence: [PresenceSnapshot], year: Int) -> WrappedYear.Life? {
        let actions = ActivityCounting.countable(events)
        let reminders = actions.filter { $0.section == .reminders && $0.kind == .completed }.count
        var counters: [String: (name: String, total: Int)] = [:]
        for e in actions where e.section == .counters && e.kind == .counted {
            let v = Int(NSDecimalNumber(decimal: e.value ?? 1).doubleValue.rounded())
            var c = counters[e.itemId] ?? (e.title, 0)
            c.total += v
            c.name = e.title
            counters[e.itemId] = c
        }
        let used = counters.values.filter { $0.total > 0 }
        let top = used.sorted { ($0.total, $1.name) > ($1.total, $0.name) }.first
        let growth = presenceGrowth(presence, year: year)
        let counted = used.reduce(0) { $0 + $1.total }
        guard reminders > 0 || counted > 0 || !growth.isEmpty else { return nil }
        return WrappedYear.Life(remindersCompleted: reminders, counted: counted, countersUsed: used.count,
                                topCounter: top.map { WrappedRanked(name: $0.name, count: $0.total) }, presence: growth)
    }

    /// Per platform, its headline number at the first and at the last good reading of the year; biggest gain first.
    static func presenceGrowth(_ snapshots: [PresenceSnapshot], year: Int) -> [WrappedGrowth] {
        let prefix = String(format: "%04d-", year)
        let sorted = snapshots.filter { $0.date.hasPrefix(prefix) }.sorted { $0.date < $1.date }
        var first: [PresencePlatform: (key: String, label: String, value: Double)] = [:]
        var last: [PresencePlatform: Double] = [:]
        for s in sorted {
            for r in s.readings where r.status == .ok {
                if let f = first[r.platform] {
                    if let v = r.metrics[f.key] { last[r.platform] = v }
                } else if let h = r.headline {
                    first[r.platform] = (h.metric.key, h.metric.label, h.value)
                    last[r.platform] = h.value
                }
            }
        }
        return PresencePlatform.allCases.compactMap { p -> WrappedGrowth? in
            guard let f = first[p], let l = last[p] else { return nil }
            return WrappedGrowth(platform: p.name, metric: f.label, from: f.value, to: l)
        }
        .filter { $0.gained != 0 }
        .sorted { $0.gained > $1.gained }
    }

    static func words(_ events: [ActivityEvent]) -> WrappedYear.Words? {
        let actions = ActivityCounting.countable(events)
        let notes = actions.filter { $0.section == .notes && $0.kind == .created }.count
        let memos = actions.filter { $0.section == .voiceMemos && $0.kind == .recorded }
        let minutes = memos.reduce(0.0) { $0 + NSDecimalNumber(decimal: $1.value ?? 0).doubleValue }
        let read = Set(actions.filter { $0.section == .rss && $0.kind == .read }.map(\.itemId)).count
        guard notes + memos.count + read > 0 else { return nil }
        return WrappedYear.Words(notes: notes, voiceMemos: memos.count, voiceMinutes: minutes, articlesRead: read)
    }

    /// Posts and sales come from what the servers report (with their real dates, often marked as a sync): counted once
    /// each, whatever their origin.
    static func world(_ events: [ActivityEvent]) -> WrappedYear.World? {
        let posts = Set(events.filter { $0.section == .social && $0.kind == .published }.map(\.itemId)).count
        let sold = Set(events.filter { $0.section == .shop && $0.kind == .sold }.map(\.itemId)).count
        guard posts + sold > 0 else { return nil }
        return WrappedYear.World(postsPublished: posts, itemsSold: sold)
    }
}

/// Counts and minutes per name, first seen kept as the display name.
struct Tally {
    private var items: [String: (name: String, count: Int, minutes: Double, first: Int)] = [:]
    private var next = 0

    mutating func add(_ name: String, minutes: Double) {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        var item = items[key] ?? (name.trimmingCharacters(in: .whitespaces), 0, 0, next)
        if items[key] == nil { next += 1 }
        item.count += 1
        item.minutes += minutes
        items[key] = item
    }

    func top(minCount: Int) -> WrappedRanked? {
        items.values.filter { $0.count >= minCount }
            .sorted { ($0.count, $0.minutes, -$0.first) > ($1.count, $1.minutes, -$1.first) }
            .first.map { WrappedRanked(name: $0.name, count: $0.count, minutes: $0.minutes) }
    }
}
