import Foundation

/// nowfrog Wrapped: one year of the owner's life in the app, Spotify-Wrapped style, painted in a theme that changes every
/// year. `WrappedYear` holds only the year's numbers (computed by `WrappedBuilder` from what the sections store); the
/// theme (`WrappedTheme`) turns them into lines and paintings; `WrappedSnapshot` freezes both in Documents/Wrapped.
///
/// Never read: the Diary (Journal, ExploreIT, SmileAI), Finance; the Shop's money (sold items are counted only); locked
/// notes' content (notes are counted from the activity log). Photos only from the phone's own index, for "Your year in
/// pictures" (numbers, local ids of a mosaic, the names given to faces; never image data) and only when that page is on.
/// Nothing leaves the phone.
public struct WrappedYear: Equatable, Sendable {
    /// Reading speed of the books' time estimate (the same as the Life Clock's Time Spent).
    public static let bookMinutesPerPage = 1.5

    public var year: Int
    public var tv: TV?
    public var movies: Movies?
    public var music: Music?
    public var books: Books?
    public var games: Games?
    /// Minutes per month (January first) of TV, movies, games and music: the busiest month.
    public var months: [Double] = Array(repeating: 0, count: 12)
    public var life: Life?
    public var words: Words?
    public var world: World?
    /// "Your year in pictures" (nil when the page is off or the year has no photos).
    public var photos: Photos?
    /// The top titles of TV, Movies, Music, Books and Games (best first within each kind), for their covers: ids and
    /// titles only, the app finds the images in the caches it already keeps.
    public var covers: [WrappedCover] = []

    public init(year: Int) {
        self.year = year
    }

    public struct TV: Codable, Equatable, Sendable {
        public var episodes: Int
        public var minutes: Double
        public var shows: Int
        /// The show with the most episodes watched (count: episodes).
        public var top: WrappedRanked?

        public init(episodes: Int, minutes: Double, shows: Int, top: WrappedRanked?) {
            self.episodes = episodes; self.minutes = minutes; self.shows = shows; self.top = top
        }
    }

    public struct Movies: Codable, Equatable, Sendable {
        /// Watches (a film seen twice counts twice).
        public var films: Int
        public var minutes: Double
        public var topDirector: WrappedRanked?
        public var topGenre: WrappedRanked?
        /// The best-rated film of the year, if any was rated.
        public var favourite: String?

        public init(films: Int, minutes: Double, topDirector: WrappedRanked?, topGenre: WrappedRanked?, favourite: String?) {
            self.films = films; self.minutes = minutes; self.topDirector = topDirector; self.topGenre = topGenre
            self.favourite = favourite
        }
    }

    public struct Music: Codable, Equatable, Sendable {
        public var minutes: Double
        /// Counted plays.
        public var plays: Int
        /// Distinct tracks and artists with a counted play.
        public var tracks: Int
        public var artists: Int
        /// By counted plays (count: plays, detail: the artist).
        public var topTrack: WrappedRanked?
        /// By minutes (count: counted plays).
        public var topArtist: WrappedRanked?
        /// The year's most played tracks: the stories' background music.
        public var soundtrack: [WrappedTrack]

        public init(minutes: Double, plays: Int, tracks: Int, artists: Int, topTrack: WrappedRanked?, topArtist: WrappedRanked?,
                    soundtrack: [WrappedTrack]) {
            self.minutes = minutes; self.plays = plays; self.tracks = tracks; self.artists = artists
            self.topTrack = topTrack; self.topArtist = topArtist; self.soundtrack = soundtrack
        }
    }

    public struct Books: Codable, Equatable, Sendable {
        public var finished: Int
        public var pages: Int
        /// count: pages.
        public var longest: WrappedRanked?
        /// The author of the most finished books, from two on (count: books).
        public var topAuthor: WrappedRanked?

        public init(finished: Int, pages: Int, longest: WrappedRanked?, topAuthor: WrappedRanked?) {
            self.finished = finished; self.pages = pages; self.longest = longest; self.topAuthor = topAuthor
        }

        /// An estimate from the pages.
        public var minutes: Double { Double(pages) * WrappedYear.bookMinutesPerPage }
    }

    public struct Games: Codable, Equatable, Sendable {
        public var minutes: Double
        public var sessions: Int
        public var games: Int
        /// By minutes (count: sessions).
        public var top: WrappedRanked?

        public init(minutes: Double, sessions: Int, games: Int, top: WrappedRanked?) {
            self.minutes = minutes; self.sessions = sessions; self.games = games; self.top = top
        }
    }

    public struct Life: Codable, Equatable, Sendable {
        public var remindersCompleted: Int
        /// Counter taps, net of the undos.
        public var counted: Int
        public var countersUsed: Int
        public var topCounter: WrappedRanked?
        /// Presence headline numbers, first to last reading of the year, biggest gain first.
        public var presence: [WrappedGrowth]

        public init(remindersCompleted: Int, counted: Int, countersUsed: Int, topCounter: WrappedRanked?, presence: [WrappedGrowth]) {
            self.remindersCompleted = remindersCompleted; self.counted = counted; self.countersUsed = countersUsed
            self.topCounter = topCounter; self.presence = presence
        }

        /// The biggest gain, if anything grew.
        public var bestGrowth: WrappedGrowth? { presence.first { $0.gained > 0 } }
    }

    public struct Words: Codable, Equatable, Sendable {
        public var notes: Int
        public var voiceMemos: Int
        public var voiceMinutes: Double
        public var articlesRead: Int

        public init(notes: Int, voiceMemos: Int, voiceMinutes: Double, articlesRead: Int) {
            self.notes = notes; self.voiceMemos = voiceMemos; self.voiceMinutes = voiceMinutes; self.articlesRead = articlesRead
        }
    }

    public struct World: Codable, Equatable, Sendable {
        public var postsPublished: Int
        /// Count only: never the money.
        public var itemsSold: Int

        public init(postsPublished: Int, itemsSold: Int) {
            self.postsPublished = postsPublished; self.itemsSold = itemsSold
        }
    }

    /// The year's photos and videos as the phone's photo index has them (taken in the year, not imported).
    public struct Photos: Codable, Equatable, Sendable {
        public var photos: Int
        public var videos: Int
        public var videoMinutes: Double
        /// 1 = January; with the items taken that month.
        public var busiestMonth: Int?
        public var busiestMonthCount: Int
        /// "yyyy-MM-dd" (local) of the day with the most items, and how many.
        public var busiestDay: String?
        public var busiestDayCount: Int
        /// Distinct places (cities, else rounded coordinates) with photos.
        public var places: Int
        /// The most photographed people, by the names given to faces (count: photos). Shown in the app only.
        public var people: [WrappedRanked]
        /// Local photo ids (the phone's index), one per month at most, January first: the mosaic. Skipped when gone.
        public var mosaic: [String]

        public init(photos: Int, videos: Int, videoMinutes: Double, busiestMonth: Int?, busiestMonthCount: Int,
                    busiestDay: String?, busiestDayCount: Int, places: Int, people: [WrappedRanked], mosaic: [String]) {
            self.photos = photos; self.videos = videos; self.videoMinutes = videoMinutes
            self.busiestMonth = busiestMonth; self.busiestMonthCount = busiestMonthCount
            self.busiestDay = busiestDay; self.busiestDayCount = busiestDayCount
            self.places = places; self.people = people; self.mosaic = mosaic
        }

        /// Photos and videos.
        public var items: Int { photos + videos }
    }

    // MARK: Derived

    /// TV, movies, games and books (estimated): the "stories" total. Music plays beside, so it is apart.
    public var storyMinutes: Double {
        (tv?.minutes ?? 0) + (movies?.minutes ?? 0) + (games?.minutes ?? 0) + (books?.minutes ?? 0)
    }

    /// The month with the most minutes; nil without any.
    public var busiestMonth: WrappedMonth? {
        guard let i = months.indices.max(by: { months[$0] < months[$1] }), months[i] > 0 else { return nil }
        return WrappedMonth(month: i + 1, minutes: months[i])
    }

    /// Months with any minutes.
    public var activeMonths: Int { months.filter { $0 > 0 }.count }

    /// The covers a page shows (best first); none on pages without titles.
    public func covers(for page: WrappedPage) -> [WrappedCover] {
        guard let kind = WrappedCover.Kind(page: page) else { return [] }
        return covers.filter { $0.kind == kind }
    }

    /// The share card's row: the top title of each section first, then the seconds, `WrappedCover.shareCount` at most.
    public var shareCovers: [WrappedCover] {
        var out: [WrappedCover] = []
        var rank = 0
        while out.count < WrappedCover.shareCount {
            let round = WrappedCover.Kind.allCases.compactMap { kind -> WrappedCover? in
                let list = covers.filter { $0.kind == kind }
                return rank < list.count ? list[rank] : nil
            }
            if round.isEmpty { break }
            out += round
            rank += 1
        }
        return Array(out.prefix(WrappedCover.shareCount))
    }
}

/// A top title whose cover the stories show: the section's own id and the title (never the image).
public struct WrappedCover: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case show, movie, album, book, game

        init?(page: WrappedPage) {
            switch page {
            case .tv: self = .show
            case .movies: self = .movie
            case .music: self = .album
            case .books: self = .book
            case .games: self = .game
            default: return nil
            }
        }
    }

    public static let shareCount = 5

    public var kind: Kind
    /// The TV document's show key, the TMDB movie id, the album id (a single without one: "track:<id>"), the book id,
    /// the game id.
    public var id: String
    public var title: String
    /// The album's artist, the book's author.
    public var detail: String?

    public init(kind: Kind, id: String, title: String, detail: String? = nil) {
        self.kind = kind; self.id = id; self.title = title; self.detail = detail
    }
}

extension WrappedYear: Codable {
    private enum CodingKeys: String, CodingKey { case year, tv, movies, music, books, games, months, life, words, world, photos, covers }

    /// Tolerant: a part that cannot be read is left out, so a snapshot written by another version still opens.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = try c.decode(Int.self, forKey: .year)
        tv = try? c.decodeIfPresent(TV.self, forKey: .tv)
        movies = try? c.decodeIfPresent(Movies.self, forKey: .movies)
        music = try? c.decodeIfPresent(Music.self, forKey: .music)
        books = try? c.decodeIfPresent(Books.self, forKey: .books)
        games = try? c.decodeIfPresent(Games.self, forKey: .games)
        let m = ((try? c.decodeIfPresent([Double].self, forKey: .months)) ?? nil) ?? []
        months = (0..<12).map { $0 < m.count ? m[$0] : 0 }
        life = try? c.decodeIfPresent(Life.self, forKey: .life)
        words = try? c.decodeIfPresent(Words.self, forKey: .words)
        world = try? c.decodeIfPresent(World.self, forKey: .world)
        photos = try? c.decodeIfPresent(Photos.self, forKey: .photos)
        covers = ((try? c.decodeIfPresent(LossyArray<WrappedCover>.self, forKey: .covers)) ?? nil)?.elements ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(year, forKey: .year)
        try c.encodeIfPresent(tv, forKey: .tv)
        try c.encodeIfPresent(movies, forKey: .movies)
        try c.encodeIfPresent(music, forKey: .music)
        try c.encodeIfPresent(books, forKey: .books)
        try c.encodeIfPresent(games, forKey: .games)
        try c.encode(months, forKey: .months)
        try c.encodeIfPresent(life, forKey: .life)
        try c.encodeIfPresent(words, forKey: .words)
        try c.encodeIfPresent(world, forKey: .world)
        try c.encodeIfPresent(photos, forKey: .photos)
        if !covers.isEmpty { try c.encode(covers, forKey: .covers) }
    }
}

/// The first of a ranking: a show, director, track, artist, book, game or counter.
public struct WrappedRanked: Codable, Equatable, Sendable {
    public var name: String
    /// A second line (the artist of a track).
    public var detail: String?
    public var count: Int
    public var minutes: Double

    public init(name: String, detail: String? = nil, count: Int, minutes: Double = 0) {
        self.name = name; self.detail = detail; self.count = count; self.minutes = minutes
    }

    private enum CodingKeys: String, CodingKey { case name, detail, count, minutes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        minutes = (try? c.decodeIfPresent(Double.self, forKey: .minutes)) ?? 0
    }
}

/// A track of the year's soundtrack, enough to play it again (Spotifrog `Track` fields).
public struct WrappedTrack: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var durationSec: Int
    public var artworkUrl: String?
    public var albumId: String?
    public var artistId: String?

    public init(id: String, title: String, artists: [String], album: String? = nil, durationSec: Int, artworkUrl: String? = nil,
                albumId: String? = nil, artistId: String? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.album = album; self.durationSec = durationSec
        self.artworkUrl = artworkUrl; self.albumId = albumId; self.artistId = artistId
    }

    public init(_ t: Track) {
        self.init(id: t.id, title: t.title, artists: t.artists, album: t.album, durationSec: t.durationSec,
                  artworkUrl: t.artworkUrl, albumId: t.albumId, artistId: t.artistId)
    }

    public var track: Track {
        Track(id: id, title: title, artists: artists, album: album, durationSec: durationSec, artworkUrl: artworkUrl,
              albumId: albumId, artistId: artistId)
    }
}

/// A Presence headline number at the first and the last reading of the year.
public struct WrappedGrowth: Codable, Equatable, Sendable {
    /// "Instagram".
    public var platform: String
    /// "Followers".
    public var metric: String
    public var from: Double
    public var to: Double

    public init(platform: String, metric: String, from: Double, to: Double) {
        self.platform = platform; self.metric = metric; self.from = from; self.to = to
    }

    public var gained: Double { to - from }
}

public struct WrappedMonth: Equatable, Sendable {
    /// 1 = January.
    public var month: Int
    public var minutes: Double

    public init(month: Int, minutes: Double) {
        self.month = month; self.minutes = minutes
    }
}

// MARK: Pages

/// The stories, in order. A page without data is skipped; the opening and the closing frame the rest.
public enum WrappedPage: String, Codable, CaseIterable, Sendable, Identifiable {
    case opening, tv, movies, music, books, games, busiestMonth, lifeAdmin, words, world, photos, closing

    public var id: String { rawValue }

    /// Short name (VoiceOver, the archive).
    public var title: String {
        switch self {
        case .opening: return "Opening"
        case .tv: return "TV Shows"
        case .movies: return "Movies"
        case .music: return "Music"
        case .books: return "Books"
        case .games: return "Games"
        case .busiestMonth: return "Busiest month"
        case .lifeAdmin: return "Life"
        case .words: return "Words"
        case .world: return "Out in the world"
        case .photos: return "Your year in pictures"
        case .closing: return "Your year"
        }
    }
}

public enum WrappedPages {
    /// The pages with something to show; none for a year without data.
    public static func pages(for y: WrappedYear) -> [WrappedPage] {
        let content = WrappedPage.allCases.filter { page in
            switch page {
            case .opening, .closing: return false
            case .tv: return (y.tv?.episodes ?? 0) > 0
            case .movies: return (y.movies?.films ?? 0) > 0
            case .music: return (y.music?.minutes ?? 0) >= 1
            case .books: return (y.books?.finished ?? 0) > 0
            case .games: return (y.games?.minutes ?? 0) > 0
            // one month alone says nothing about the year
            case .busiestMonth: return y.busiestMonth != nil && y.activeMonths >= 2
            case .lifeAdmin:
                guard let l = y.life else { return false }
                return l.remindersCompleted > 0 || l.counted > 0 || l.bestGrowth != nil
            case .words:
                guard let w = y.words else { return false }
                return w.notes + w.voiceMemos + w.articlesRead > 0
            case .world:
                guard let w = y.world else { return false }
                return w.postsPublished + w.itemsSold > 0
            case .photos: return (y.photos?.items ?? 0) > 0
            }
        }
        return content.isEmpty ? [] : [.opening] + content + [.closing]
    }

    /// Each page's line in `theme`, keyed by the page's raw value (as the snapshot stores them).
    public static func lines(for y: WrappedYear, theme: any WrappedTheme) -> [String: WrappedLine] {
        var out: [String: WrappedLine] = [:]
        for page in pages(for: y) { out[page.rawValue] = theme.line(for: page, in: y) }
        return out
    }
}

// MARK: Summary card

/// The shareable card at the end: a few headline numbers and names (no counters, notes or sales).
public enum WrappedSummary {
    public struct Row: Equatable, Sendable, Identifiable {
        public let label: String
        public let value: String
        public var id: String { label }

        public init(label: String, value: String) {
            self.label = label; self.value = value
        }
    }

    public static let maxRows = 6

    public static func rows(_ y: WrappedYear) -> [Row] {
        var rows: [Row] = []
        let stories = y.storyMinutes
        if stories >= 60 { rows.append(Row(label: "Hours of stories", value: WrappedFormat.number(Int((stories / 60).rounded())))) }
        if let m = y.music, m.minutes >= 60 { rows.append(Row(label: "Hours of music", value: WrappedFormat.number(Int((m.minutes / 60).rounded())))) }
        if let s = y.tv?.top { rows.append(Row(label: "Top show", value: s.name)) }
        if let t = y.music?.topTrack { rows.append(Row(label: "Top song", value: t.name)) }
        if let b = y.books, b.finished > 0 { rows.append(Row(label: "Books", value: WrappedFormat.number(b.finished))) }
        if let g = y.games?.top { rows.append(Row(label: "Top game", value: g.name)) }
        if let m = y.movies, m.films > 0 { rows.append(Row(label: "Films", value: WrappedFormat.number(m.films))) }
        // the numbers only: never a photo or a name
        if let p = y.photos, p.photos > 0 { rows.append(Row(label: "Photos", value: WrappedFormat.number(p.photos))) }
        if rows.count > maxRows {
            // the films go first when there is no room, then the photos: the rest is more personal
            rows.removeAll { $0.label == "Films" }
            if rows.count > maxRows { rows.removeAll { $0.label == "Photos" } }
        }
        return Array(rows.prefix(maxRows))
    }
}

// MARK: Formatting

/// English numbers and durations for the lines (always "1,234": the interface is in English).
public enum WrappedFormat {
    public static func number(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }

    public static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(number(n)) \(n == 1 ? one : (many ?? one + "s"))"
    }

    /// "45 minutes" under an hour, else whole hours.
    public static func duration(_ minutes: Double) -> String {
        if minutes < 59.5 { return plural(max(0, Int(minutes.rounded())), "minute") }
        return plural(Int((minutes / 60).rounded()), "hour")
    }

    public static func hours(_ minutes: Double) -> Int { Int((minutes / 60).rounded()) }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]

    public static func month(_ m: Int) -> String { (1...12).contains(m) ? monthNames[m - 1] : "" }

    /// "Instagram followers" style metric, lower-cased after the platform.
    static func metric(_ g: WrappedGrowth) -> String { "\(g.platform) \(g.metric.lowercased())" }
}
