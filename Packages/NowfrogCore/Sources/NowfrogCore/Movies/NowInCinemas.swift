import Foundation

/// A film showing in Italian cinemas, from TMDB `movie/now_playing?region=IT` through the NowMovies bridge
/// (`tmdb_now_playing`).
public struct CinemaFilm: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    /// `original_title`, like the lists (`Movie.title`).
    public var title: String
    /// TMDB `title` in English, when different.
    public var localizedTitle: String?
    /// The release day TMDB gives for the region, `YYYY-MM-DD`.
    public var releaseDate: String?
    public var posterPath: String?
    public var backdropPath: String?
    public var overview: String
    public var genres: [String]
    /// TMDB's `now_playing` has no runtime: it comes from the library record when the film is in a list.
    public var runtime: Int?
    public var popularity: Double?

    public init(id: Int, title: String, localizedTitle: String? = nil, releaseDate: String? = nil, posterPath: String? = nil,
                backdropPath: String? = nil, overview: String = "", genres: [String] = [], runtime: Int? = nil,
                popularity: Double? = nil) {
        self.id = id
        self.title = title
        self.localizedTitle = localizedTitle
        self.releaseDate = releaseDate
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.overview = overview
        self.genres = genres
        self.runtime = runtime
        self.popularity = popularity
    }

    /// What the lists get when it is added from here (the bridge fetches the full TMDB record itself).
    public var placeholder: Movie {
        Movie(id: id, title: title, localizedTitle: localizedTitle, releaseDate: releaseDate, runtime: runtime,
              overview: overview, posterPath: posterPath, backdropPath: backdropPath, genres: genres)
    }
}

/// One download of the list, as cached on the phone.
public struct CinemaListing: Codable, Equatable, Sendable {
    public var region: String
    public var fetchedAt: Date
    /// TMDB's own window (`dates.minimum`), `YYYY-MM-DD`.
    public var minimumDate: String?
    public var films: [CinemaFilm]

    public init(region: String = NowInCinemas.region, fetchedAt: Date, minimumDate: String? = nil, films: [CinemaFilm]) {
        self.region = region
        self.fetchedAt = fetchedAt
        self.minimumDate = minimumDate
        self.films = films
    }
}

/// What a film in the shelf already is for Andrea.
public enum CinemaBadge: String, Equatable, Sendable {
    case watchlist, watched

    public var label: String {
        switch self {
        case .watchlist: return "Watchlist"
        case .watched: return "Watched"
        }
    }
}

/// The "Now in Cinemas" rules: which films count, when to download again, the shelf badges.
public enum NowInCinemas {
    public static let region = "IT"
    /// The app's titles are TMDB's English ones (the lists are fetched without a language).
    public static let language = "en-US"
    public static let pages = 3
    /// Films out in the last six weeks (or since TMDB's own window starts, when that is earlier).
    public static let windowDays = 42
    /// Downloaded again at most every 12 hours.
    public static let refreshInterval: TimeInterval = 12 * 3600
    public static let cacheFileName = "now-in-cinemas-IT.json"

    public static func needsRefresh(_ listing: CinemaListing?, now: Date) -> Bool {
        guard let listing else { return true }
        let age = now.timeIntervalSince(listing.fetchedAt)
        return age >= refreshInterval || age < 0
    }

    /// Films out today or before, back to six weeks ago (or TMDB's `dates.minimum`, if earlier). A film without a
    /// date stays (TMDB lists it as playing); one still to come out does not. TMDB's order (popularity) is kept,
    /// duplicates dropped.
    public static func filter(_ films: [CinemaFilm], minimumDate: String?, now: Date, calendar: Calendar) -> [CinemaFilm] {
        let today = calendar.startOfDay(for: now)
        var from = calendar.date(byAdding: .day, value: -windowDays, to: today) ?? today
        if let m = minimumDate.flatMap({ TVDates.startOfDay(String($0.prefix(10)), calendar) }), m < from { from = m }
        var seen = Set<Int>()
        return films.filter { f in
            guard seen.insert(f.id).inserted else { return false }
            guard let day = releaseDay(f, calendar: calendar) else { return true }
            return day >= from && day <= today
        }
    }

    public static func releaseDay(_ f: CinemaFilm, calendar: Calendar) -> Date? {
        guard let s = f.releaseDate, !s.isEmpty else { return nil }
        return TVDates.startOfDay(String(s.prefix(10)), calendar)
    }

    /// Watched wins over the watchlist (a film in both was seen and kept to watch again).
    public static func badge(_ id: Int, catalog: MovieCatalog) -> CinemaBadge? {
        let lists = catalog.lists(containing: id)
        if lists.contains(where: { catalog.list($0)?.kind == .watched }) { return .watched }
        if let w = catalog.watchlist, lists.contains(w.slug) { return .watchlist }
        return nil
    }

    /// The film with what the library knows about it (runtime, genres) filled in.
    public static func enriched(_ f: CinemaFilm, catalog: MovieCatalog) -> CinemaFilm {
        guard let m = catalog.record(f.id) else { return f }
        var out = f
        if out.runtime == nil, let r = m.runtime, r > 0 { out.runtime = r }
        if out.genres.isEmpty { out.genres = m.genres }
        return out
    }

    /// "Out Dec 12 · 126 min. · Drama, Comedy": the parts that are known.
    public static func meta(_ f: CinemaFilm) -> String {
        var parts: [String] = []
        if let d = f.releaseDate, !d.isEmpty { parts.append("Out " + shortDay(d)) }
        if let r = f.runtime, r > 0 { parts.append("\(r) min.") }
        if !f.genres.isEmpty { parts.append(f.genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// `2026-12-12` → "Dec 12" (English, like `MovieDates.display`).
    public static func shortDay(_ ymd: String) -> String {
        let parts = ymd.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return ymd }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[parts[1] - 1]) \(parts[2])"
    }
}

/// The listing in the app's Caches folder (it can be downloaded again at any time).
public struct CinemaCache: Sendable {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent(NowInCinemas.cacheFileName)
    }

    public func load() -> CinemaListing? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(CinemaListing.self, from: data)
    }

    public func save(_ listing: CinemaListing) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(listing).write(to: url, options: .atomic)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension NowMoviesAPI {
    /// TMDB's films now playing in the region (`tmdb_now_playing`, login needed), filtered by `NowInCinemas.filter`.
    public func nowPlaying(region: String = NowInCinemas.region, language: String = NowInCinemas.language,
                           pages: Int = NowInCinemas.pages, now: Date, calendar: Calendar) async throws -> CinemaListing {
        let obj = try await call("tmdb_now_playing", ["region": region, "language": language, "pages": pages])
        return Self.cinemaListing(obj, region: region, now: now, calendar: calendar)
    }

    static func cinemaListing(_ obj: [String: Any], region: String, now: Date, calendar: Calendar) -> CinemaListing {
        let results = obj["results"] as? [[String: Any]] ?? []
        let films: [CinemaFilm] = results.compactMap { r in
            guard let id = NowMoviesFormat.int(r["id"]) else { return nil }
            func text(_ key: String) -> String? { NowMoviesFormat.string(r[key]).flatMap { $0.isEmpty ? nil : $0 } }
            let localized = text("title")
            let original = text("original_title") ?? localized ?? "Untitled"
            let genres = (r["genres"] as? [Any])?.compactMap(NowMoviesFormat.string).filter { !$0.isEmpty } ?? []
            let popularity = (r["popularity"] as? NSNumber)?.doubleValue
            return CinemaFilm(id: id, title: original, localizedTitle: localized == original ? nil : localized,
                              releaseDate: text("release_date"), posterPath: text("poster_path"),
                              backdropPath: text("backdrop_path"), overview: NowMoviesFormat.string(r["overview"]) ?? "",
                              genres: genres, popularity: popularity)
        }
        let minimum = ((obj["dates"] as? [String: Any])?["minimum"]).flatMap(NowMoviesFormat.string)
        return CinemaListing(region: region, fetchedAt: now, minimumDate: minimum,
                             films: NowInCinemas.filter(films, minimumDate: minimum, now: now, calendar: calendar))
    }
}
