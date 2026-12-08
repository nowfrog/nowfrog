import Foundation

/// A person in a film's credits (director or actor), as NowMovies stores them.
public struct MoviePerson: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    /// The role, for actors; empty for directors.
    public var character: String
    public var profilePath: String?

    public init(id: Int, name: String, character: String = "", profilePath: String? = nil) {
        self.id = id
        self.name = name
        self.character = character
        self.profilePath = profilePath
    }
}

/// One film in one NowMovies list: the TMDB snapshot taken when it was added, plus Andrea's own fields
/// (rating, the date it went into the list, screenshots).
public struct Movie: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// TMDB id.
    public var id: Int
    /// `original_title`: the web app always shows it.
    public var title: String
    /// TMDB `title` (localized), shown as a subtitle when different.
    public var localizedTitle: String?
    /// `YYYY-MM-DD`
    public var releaseDate: String?
    public var runtime: Int?
    public var overview: String
    public var tagline: String?
    public var posterPath: String?
    public var backdropPath: String?
    public var imdbId: String?
    public var genres: [String]
    public var originCountry: [String]
    /// `belongs_to_collection.name`
    public var collection: String?
    public var directors: [MoviePerson]
    public var cast: [MoviePerson]
    /// `your-rating` as stored (free text on the server; see `MovieRating`).
    public var rating: String?
    /// `added_date` (`YYYY-MM-DD`): when it went into this list; in a "seen" list, the day it was watched.
    public var addedDate: String?
    /// Paths relative to the app folder: `screenshots/<id>/<file>`.
    public var screenshots: [String]

    public init(id: Int, title: String, localizedTitle: String? = nil, releaseDate: String? = nil, runtime: Int? = nil,
                overview: String = "", tagline: String? = nil, posterPath: String? = nil, backdropPath: String? = nil,
                imdbId: String? = nil, genres: [String] = [], originCountry: [String] = [], collection: String? = nil,
                directors: [MoviePerson] = [], cast: [MoviePerson] = [], rating: String? = nil, addedDate: String? = nil,
                screenshots: [String] = []) {
        self.id = id
        self.title = title
        self.localizedTitle = localizedTitle
        self.releaseDate = releaseDate
        self.runtime = runtime
        self.overview = overview
        self.tagline = tagline
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.imdbId = imdbId
        self.genres = genres
        self.originCountry = originCountry
        self.collection = collection
        self.directors = directors
        self.cast = cast
        self.rating = rating
        self.addedDate = addedDate
        self.screenshots = screenshots
    }

    /// The release year, or nil when the date is missing.
    public var year: String? {
        guard let d = releaseDate, d.count >= 4 else { return nil }
        let y = String(d.prefix(4))
        return Int(y) == nil ? nil : y
    }

    public var ratingValue: Double? { MovieRating.value(rating) }

    /// `1999 · 136 min. · Lana Wachowski, Lilly Wachowski` (the card's meta line).
    public var metaLine: String {
        var parts: [String] = []
        if let year { parts.append(year) }
        if let runtime, runtime > 0 { parts.append("\(runtime) min.") }
        if !directors.isEmpty { parts.append(directors.map(\.name).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// The film's TMDB data with this list's own fields kept (used when a film is copied into another list).
    public func withListFields(rating: String?, addedDate: String?, screenshots: [String]) -> Movie {
        var m = self
        m.rating = rating
        m.addedDate = addedDate
        m.screenshots = screenshots
        return m
    }
}

/// A list descriptor from `liste/manifest.json`.
public struct MovieList: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case favourites, watchlist, watched, collection
    }

    public var slug: String
    /// Optional display name (the old server dropped it; the patched one keeps it).
    public var name: String?
    public var description: String
    /// `#rrggbb`
    public var color: String
    public var isProtected: Bool

    public static let defaultColor = "#8e8e93"
    /// The colours a new list can take (the web app's palette).
    public static let palette = ["#007aff", "#34c759", "#ff3b30", "#ff9500", "#af52de", "#5ac8fa",
                                 "#ffcc00", "#30d158", "#ff6482", "#5856d6", "#00c7be", "#ff2d55"]

    public init(slug: String, name: String? = nil, description: String = "", color: String = MovieList.defaultColor,
                isProtected: Bool = false) {
        self.slug = slug
        self.name = name
        self.description = description
        self.color = color
        self.isProtected = isProtected
    }

    public var id: String { slug }

    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return Self.humanize(slug)
    }

    public var kind: Kind {
        if slug == "favourites" { return .favourites }
        if slug == "watchlist" { return .watchlist }
        if slug.hasPrefix("seen_") { return .watched }
        return .collection
    }

    /// Favourites and the watchlist can never be deleted (the server refuses too).
    public var canDelete: Bool { !isProtected && kind != .favourites && kind != .watchlist }

    /// `seen_in_2024` → `Seen In 2024` (the web app's `humanizeSlug`).
    public static func humanize(_ slug: String) -> String {
        let spaced = slug.map { $0 == "_" || $0 == "-" ? " " : $0 }
        var out = ""
        var atWordStart = true
        for ch in spaced {
            let isWord = ch.isLetter || ch.isNumber || ch == "_"
            out.append(atWordStart && isWord ? Character(ch.uppercased()) : ch)
            atWordStart = !isWord
        }
        return out
    }

    /// The server's rule for a new list: lower case, spaces → `_`, only `[a-z0-9_]`.
    public static func slug(fromName name: String) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastWasSpace = false
        for ch in lower {
            if ch.isWhitespace {
                if !lastWasSpace { out.append("_") }
                lastWasSpace = true
                continue
            }
            lastWasSpace = false
            if ch.isASCII, ch.isLetter || ch.isNumber || ch == "_" { out.append(ch) }
        }
        return out
    }
}

/// `your-rating` is free text on the server ("7", "7.5", "5,5", "7/10", "-", ""): read it like the web app,
/// write it normalised.
public enum MovieRating {
    public enum Tone: Sendable, Equatable {
        case high, medium, low, none
    }

    /// The numeric value on the 0–10 scale, or nil when unrated. Like `parseFloat` on the leading number.
    public static func value(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty, s != "-" else { return nil }
        var prefix = ""
        var seenDot = false
        for ch in s {
            if ch.isASCII && ch.isNumber {
                prefix.append(ch)
            } else if ch == "." && !seenDot {
                seenDot = true
                prefix.append(ch)
            } else {
                break
            }
        }
        guard let v = Double(prefix), v.isFinite else { return nil }
        return min(max(v, 0), 10)
    }

    /// "7", "7.5": one decimal at most.
    public static func text(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(format: "%.1f", rounded)
    }

    /// What the app sends: normalised text, or nil for "not rated".
    public static func normalized(_ raw: String?) -> String? {
        value(raw).map(text)
    }

    /// Green ≥ 7, yellow ≥ 5, red below, grey "?" when unrated.
    public static func tone(_ value: Double?) -> Tone {
        guard let value else { return .none }
        if value >= 7 { return .high }
        if value >= 5 { return .medium }
        return .low
    }
}

/// TMDB image CDN, IMDb and NowMovies' own screenshot URLs.
public enum MovieImages {
    public enum Size: String, Sendable {
        case w92, w185, w200, w342, w500, w780, w1280, original
    }

    public static func poster(_ path: String?, size: Size) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size.rawValue)\(path.hasPrefix("/") ? path : "/" + path)")
    }

    public static func imdb(_ id: String?) -> URL? {
        guard let id, !id.isEmpty else { return nil }
        return URL(string: "https://www.imdb.com/title/\(id)")
    }

    /// The full-size screenshot: `<base>/screenshots/<id>/<file>`.
    public static func screenshot(_ path: String, base: URL) -> URL? {
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        return URL(string: s + PathEncoding.encodeSegments(path))
    }

    /// A small JPEG made by the bridge (`admin/api.php?action=thumb`); it redirects to the original without GD.
    public static func thumbnail(_ path: String, width: Int, base: URL) -> URL? {
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        guard var c = URLComponents(string: s + "admin/api.php") else { return nil }
        c.queryItems = [URLQueryItem(name: "action", value: "thumb"), URLQueryItem(name: "path", value: path),
                        URLQueryItem(name: "w", value: String(width))]
        return c.url
    }
}

/// The ten orders of the web app's sort menu.
public enum MovieSort: String, CaseIterable, Codable, Sendable {
    case titleAscending, titleDescending
    case ratingDescending, ratingAscending
    case runtimeDescending, runtimeAscending
    case yearDescending, yearAscending
    case addedDescending, addedAscending

    public var label: String {
        switch self {
        case .titleAscending: return "Title (A-Z)"
        case .titleDescending: return "Title (Z-A)"
        case .ratingDescending: return "Rating (High > Low)"
        case .ratingAscending: return "Rating (Low > High)"
        case .runtimeDescending: return "Runtime (Long > Short)"
        case .runtimeAscending: return "Runtime (Short > Long)"
        case .yearDescending: return "Year (New > Old)"
        case .yearAscending: return "Year (Old > New)"
        case .addedDescending: return "Added (Recent > Old)"
        case .addedAscending: return "Added (Old > Recent)"
        }
    }

    /// "Added" when the list has dates (the web default), otherwise rating (bug 13: "Added" gave a random order).
    public static func defaultSort(for movies: [Movie]) -> MovieSort {
        if movies.isEmpty || movies.contains(where: { $0.addedDate != nil }) { return .addedDescending }
        return .ratingDescending
    }

    public func sorted(_ movies: [Movie]) -> [Movie] {
        movies.sorted(by: areInIncreasingOrder)
    }

    private static func titleOrder(_ a: Movie, _ b: Movie) -> Bool {
        let r = a.title.localizedCaseInsensitiveCompare(b.title)
        if r != .orderedSame { return r == .orderedAscending }
        return a.id < b.id
    }

    /// Missing values always go last, whatever the direction; ties fall back to the title.
    private static func compare<T: Comparable>(_ x: T?, _ y: T?, ascending: Bool, _ a: Movie, _ b: Movie) -> Bool {
        switch (x, y) {
        case let (x?, y?):
            if x != y { return ascending ? x < y : x > y }
            return titleOrder(a, b)
        case (nil, nil): return titleOrder(a, b)
        case (nil, _): return false
        case (_, nil): return true
        }
    }

    public func areInIncreasingOrder(_ a: Movie, _ b: Movie) -> Bool {
        switch self {
        case .titleAscending: return Self.titleOrder(a, b)
        case .titleDescending: return Self.titleOrder(b, a)
        case .ratingDescending: return Self.compare(a.ratingValue, b.ratingValue, ascending: false, a, b)
        case .ratingAscending: return Self.compare(a.ratingValue, b.ratingValue, ascending: true, a, b)
        case .runtimeDescending: return Self.compare(a.runtime, b.runtime, ascending: false, a, b)
        case .runtimeAscending: return Self.compare(a.runtime, b.runtime, ascending: true, a, b)
        case .yearDescending: return Self.compare(a.releaseDate.flatMap { $0.isEmpty ? nil : $0 }, b.releaseDate.flatMap { $0.isEmpty ? nil : $0 }, ascending: false, a, b)
        case .yearAscending: return Self.compare(a.releaseDate.flatMap { $0.isEmpty ? nil : $0 }, b.releaseDate.flatMap { $0.isEmpty ? nil : $0 }, ascending: true, a, b)
        case .addedDescending: return Self.compare(a.addedDate, b.addedDate, ascending: false, a, b)
        case .addedAscending: return Self.compare(a.addedDate, b.addedDate, ascending: true, a, b)
        }
    }
}

/// The list search: title, overview, release year, directors, cast (case- and accent-insensitive).
public enum MovieFilter {
    public static func matches(_ movie: Movie, query: String) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return true }
        if fold(movie.title).contains(q) { return true }
        if let t = movie.localizedTitle, fold(t).contains(q) { return true }
        if fold(movie.overview).contains(q) { return true }
        if let y = movie.year, y.contains(q) { return true }
        if movie.directors.contains(where: { fold($0.name).contains(q) }) { return true }
        if movie.cast.contains(where: { fold($0.name).contains(q) }) { return true }
        return false
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// What was typed in "Add a movie": an IMDb link or id, a TMDB link or `tmdb:<id>`, or words to search.
public enum MovieInput: Equatable, Sendable {
    case imdb(String)
    case tmdb(Int)
    case text(String)

    public static func parse(_ raw: String) -> MovieInput {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("tmdb:"), let id = Int(s.dropFirst(5)) { return .tmdb(id) }
        if let range = s.range(of: #"tt\d+"#, options: .regularExpression) { return .imdb(String(s[range])) }
        if let range = s.range(of: #"themoviedb\.org/movie/\d+"#, options: .regularExpression) {
            let digits = s[range].split(separator: "/").last.map(String.init) ?? ""
            if let id = Int(digits) { return .tmdb(id) }
        }
        return .text(s)
    }
}
