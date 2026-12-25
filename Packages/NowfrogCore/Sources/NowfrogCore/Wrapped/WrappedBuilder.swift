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
    /// The photo index the phone already holds (`PhotosModel`), the owner's library (favourites, deletions, the names
    /// given to faces) and the PC's near-duplicate groups: "Your year in pictures". Read only when `photosPage` is on.
    public var photos: [PhotoEntry] = []
    public var photoLibrary = PhotoLibraryState()
    public var photoSimilar: [[String]] = []
    /// The page's switch in the Wrapped settings.
    public var photosPage = true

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
    /// Covers kept per section (the page shows them, the share card takes the top ones).
    public static let coversPerSection = 5
    /// People listed on "Your year in pictures".
    public static let photoPeople = 5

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
        if s.photosPage { y.photos = photos(s.photos, library: s.photoLibrary, similar: s.photoSimilar, year: year) }
        y.covers = covers(year: year, sources: s, events: events, inYear: inYear, calendar: calendar)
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
        if s.photosPage {
            for e in s.photos where countsAsTaken(e, s.photoLibrary) { if let y = e.year { years.insert(y) } }
        }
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

// MARK: Covers

extension WrappedBuilder {
    /// The top titles of each section, best first, `coversPerSection` each.
    static func covers(year: Int, sources s: WrappedSources, events: [ActivityEvent], inYear: (Date) -> Bool,
                       calendar: Calendar) -> [WrappedCover] {
        let n = coversPerSection
        var out: [WrappedCover] = []
        // TV: episodes, then minutes
        var shows: [String: (name: String, episodes: Int, minutes: Double)] = [:]
        for (key, marks) in s.tv.watched {
            guard let show = s.tv.shows[key] else { continue }
            let runtime = Double(show.runtimeMinutes ?? TVStats.defaultRuntime)
            for mark in marks.values {
                guard let at = mark.date, inYear(at) else { continue }
                shows[key, default: (show.name, 0, 0)].episodes += 1
                shows[key, default: (show.name, 0, 0)].minutes += runtime
            }
        }
        out += shows.sorted { ($0.value.episodes, $0.value.minutes, $1.value.name) > ($1.value.episodes, $1.value.minutes, $0.value.name) }
            .prefix(n).map { WrappedCover(kind: .show, id: $0.key, title: $0.value.name) }
        // Movies: rating, then times seen, then the latest
        var films: [Int: (title: String, rating: Double, seen: Int, last: Date)] = [:]
        for m in s.movieEvents {
            guard let d = movieDay(m, calendar), inYear(d) else { continue }
            var f = films[m.id] ?? (m.title, -1, 0, d)
            f.seen += 1
            f.rating = max(f.rating, m.ratingValue ?? -1)
            f.last = max(f.last, d)
            films[m.id] = f
        }
        out += films.sorted { ($0.value.rating, $0.value.seen, $0.value.last) > ($1.value.rating, $1.value.seen, $1.value.last) }
            .prefix(n).map { WrappedCover(kind: .movie, id: String($0.key), title: $0.value.title) }
        // Music: albums by counted plays, then seconds (a single without an album stands as its track)
        var albums: [String: (title: String, artist: String?, plays: Int, seconds: Double, first: Int)] = [:]
        for (i, p) in s.plays.enumerated() where p.seconds > 0 && inYear(p.date) {
            let key = p.track.albumId.flatMap { $0.isEmpty ? nil : $0 } ?? "track:\(p.track.id)"
            let title = p.track.album.flatMap { $0.isEmpty ? nil : $0 } ?? p.track.title
            var a = albums[key] ?? (title, p.track.artists.first, 0, 0, i)
            a.seconds += p.seconds
            if p.counted { a.plays += 1 }
            albums[key] = a
        }
        out += albums.filter { $0.value.plays > 0 }
            .sorted { ($0.value.plays, $0.value.seconds, -$0.value.first) > ($1.value.plays, $1.value.seconds, -$1.value.first) }
            .prefix(n).map { WrappedCover(kind: .album, id: $0.key, title: $0.value.title, detail: $0.value.artist) }
        // Books: the year's finished ones, rated first, then the longest
        out += s.books.filter { $0.status == .read && $0.finishedAt.map(inYear) == true && !$0.id.isEmpty }
            .sorted { ($0.rating, $0.pageCount, $1.title) > ($1.rating, $1.pageCount, $0.title) }
            .prefix(n).map { WrappedCover(kind: .book, id: $0.id, title: $0.title, detail: $0.authors.first) }
        // Games: minutes played
        var games: [String: (title: String, minutes: Double, sessions: Int)] = [:]
        for e in events where e.section == .games && e.kind == .played {
            var g = games[e.itemId] ?? (e.title, 0, 0)
            g.minutes += Double(GameStats.minutes(e))
            g.sessions += 1
            g.title = e.title.isEmpty ? g.title : e.title
            games[e.itemId] = g
        }
        out += games.sorted { ($0.value.minutes, $0.value.sessions, $1.value.title) > ($1.value.minutes, $1.value.sessions, $0.value.title) }
            .prefix(n).map { WrappedCover(kind: .game, id: $0.key, title: $0.value.title) }
        return out
    }
}

// MARK: Photos

extension WrappedBuilder {
    /// Shot by the owner: dated, not a screenshot, not deleted.
    static func countsAsTaken(_ e: PhotoEntry, _ library: PhotoLibraryState) -> Bool {
        e.taken != nil && !e.flags.contains("screenshot") && !library.isDeleted(e.id)
    }

    /// The year's photos and videos from the phone's photo index: counts, the busiest month and day, the places, the
    /// people by the names given to faces, and one photo per month for the mosaic (favourites first, then named people,
    /// then the PC's best of a burst, then the largest). Nil without any.
    public static func photos(_ entries: [PhotoEntry], library: PhotoLibraryState, similar: [[String]], year: Int) -> WrappedYear.Photos? {
        let items = entries.filter { $0.year == year && countsAsTaken($0, library) }
        guard !items.isEmpty else { return nil }
        let photos = items.filter { !$0.isVideo }
        let videos = items.filter(\.isVideo)
        var perMonth = [Int](repeating: 0, count: 13)
        var perDay: [String: Int] = [:]
        var places = Set<String>()
        for e in items {
            if let m = e.month, (1...12).contains(m) { perMonth[m] += 1 }
            if let t = e.taken, t.count >= 10 { perDay[String(t.prefix(10)), default: 0] += 1 }
            if let p = e.place?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
                places.insert("place:" + p.lowercased())
            } else if let g = e.gps, g.count >= 2 {
                // about 10 km: the same town
                places.insert(String(format: "gps:%.1f,%.1f", g[0], g[1]))
            }
        }
        let month = (1...12).max { (perMonth[$0], -$0) < (perMonth[$1], -$1) }.flatMap { perMonth[$0] > 0 ? $0 : nil }
        let day = perDay.max { ($0.value, $1.key) < ($1.value, $0.key) }
        // people: photos per name (a person named on two clusters counts once per photo)
        var people: [String: Int] = [:]
        for e in items {
            let names = Set(e.faces.compactMap { library.personName($0.c) }.filter { !$0.isEmpty })
            for n in names { people[n, default: 0] += 1 }
        }
        let topPeople = people.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(photoPeople)
            .map { WrappedRanked(name: $0.key, count: $0.value) }
        // mosaic
        var best = Set<String>(), notBest = Set<String>()
        for g in similar where g.count > 1 {
            best.insert(g[0])
            for id in g.dropFirst() { notBest.insert(id) }
        }
        let favourites = Set(library.favorites)
        func score(_ e: PhotoEntry) -> Int {
            var s = 0
            if favourites.contains(e.id) { s += 1000 }
            s += 10 * Set(e.faces.compactMap { library.personName($0.c) }).count
            if best.contains(e.id) { s += 5 }
            if notBest.contains(e.id) { s -= 5 }
            if !e.faces.isEmpty { s += 1 }
            if e.flags.contains("document") || e.flags.contains("receipt") || e.flags.contains("text") { s -= 50 }
            return s
        }
        var mosaic: [String] = []
        for m in 1...12 {
            let candidates = photos.filter { $0.month == m && $0.hasThumbnail }
            let pick = candidates.max { a, b in
                (score(a), (a.w ?? 0) * (a.h ?? 0), b.taken ?? "") < (score(b), (b.w ?? 0) * (b.h ?? 0), a.taken ?? "")
            }
            if let pick { mosaic.append(pick.id) }
        }
        return WrappedYear.Photos(photos: photos.count, videos: videos.count,
                                  videoMinutes: videos.reduce(0) { $0 + max(0, $1.dur ?? 0) } / 60,
                                  busiestMonth: month, busiestMonthCount: month.map { perMonth[$0] } ?? 0,
                                  busiestDay: day?.key, busiestDayCount: day?.value ?? 0, places: places.count,
                                  people: Array(topPeople), mosaic: mosaic)
    }
}

/// The mosaic as it can be shown now.
public enum WrappedPhotoMosaic {
    /// The saved ids still on the phone, in order (a photo deleted since is skipped).
    public static func visible(_ ids: [String], exists: (String) -> Bool) -> [String] { ids.filter(exists) }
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
