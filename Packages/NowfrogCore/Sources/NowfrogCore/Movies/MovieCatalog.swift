import Foundation

/// A film found by the search across every list, with the lists that hold it.
public struct MovieHit: Equatable, Sendable, Identifiable {
    public var movie: Movie
    public var lists: [String]
    public var id: Int { movie.id }
}

/// Every NowMovies list and its films, as the server has them (or as they will be once queued changes land).
public struct MovieCatalog: Codable, Equatable, Sendable {
    /// Manifest order.
    public var lists: [MovieList]
    /// Films per list slug.
    public var movies: [String: [Movie]]

    public init(lists: [MovieList] = [], movies: [String: [Movie]] = [:]) {
        self.lists = lists
        self.movies = movies
    }

    public var isEmpty: Bool { lists.isEmpty }

    public func list(_ slug: String) -> MovieList? { lists.first { $0.slug == slug } }

    public func movies(in slug: String) -> [Movie] { movies[slug] ?? [] }

    public func count(in slug: String) -> Int { movies[slug]?.count ?? 0 }

    public func movie(_ id: Int, in slug: String) -> Movie? { movies[slug]?.first { $0.id == id } }

    // MARK: Navigation groups (the web app's two rows)

    public var favourites: MovieList? { lists.first { $0.kind == .favourites } }
    public var watchlist: MovieList? { lists.first { $0.kind == .watchlist } }
    /// The "Watched" menu: every `seen_*` list, sorted by slug.
    public var watchedLists: [MovieList] { lists.filter { $0.kind == .watched }.sorted { $0.slug < $1.slug } }
    /// The "Collections" menu: everything else, manifest order.
    public var collections: [MovieList] { lists.filter { $0.kind == .collection } }

    // MARK: Across lists

    /// Slugs of the lists holding the film, manifest order (the web app's cross-list map).
    public func lists(containing id: Int) -> [String] {
        lists.compactMap { l in movies[l.slug]?.contains { $0.id == id } == true ? l.slug : nil }
    }

    public func otherLists(containing id: Int, excluding slug: String) -> [MovieList] {
        lists.filter { $0.slug != slug && movies[$0.slug]?.contains { $0.id == id } == true }
    }

    /// Union of the film's screenshots in every list.
    public func screenshots(for id: Int) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for l in lists {
            for path in movie(id, in: l.slug)?.screenshots ?? [] where seen.insert(path).inserted { out.append(path) }
        }
        return out
    }

    /// The film's first rating found (they are kept equal across lists).
    public func rating(for id: Int) -> String? {
        for l in lists {
            if let r = movie(id, in: l.slug)?.rating, MovieRating.value(r) != nil { return r }
        }
        return nil
    }

    /// The fullest copy of the film (older lists may lack cast), with the merged rating and screenshots.
    public func record(_ id: Int) -> Movie? {
        var best: Movie?
        var bestScore = -1
        for l in lists {
            guard let m = movie(id, in: l.slug) else { continue }
            let score = Self.richness(m)
            if score > bestScore {
                best = m
                bestScore = score
            }
        }
        guard var out = best else { return nil }
        out.rating = rating(for: id) ?? out.rating
        out.screenshots = screenshots(for: id)
        return out
    }

    /// The global search overlay: at least 2 characters, one hit per film, tagged with its lists.
    public func search(_ query: String) -> [MovieHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        var hits: [Int: MovieHit] = [:]
        var order: [Int] = []
        for l in lists {
            for m in movies(in: l.slug) where MovieFilter.matches(m, query: q) {
                if hits[m.id] == nil {
                    hits[m.id] = MovieHit(movie: m, lists: [])
                    order.append(m.id)
                }
                hits[m.id]?.lists.append(l.slug)
            }
        }
        return order.compactMap { hits[$0] }.sorted { MovieSort.titleAscending.areInIncreasingOrder($0.movie, $1.movie) }
    }

    /// Every film in a "seen" list, once (its first copy in slug order).
    public func allWatched() -> [Movie] {
        var seen = Set<Int>()
        var out: [Movie] = []
        for l in watchedLists {
            for m in movies(in: l.slug) where seen.insert(m.id).inserted { out.append(m) }
        }
        return out
    }

    /// Every entry of every "seen" list: a film watched in two years appears twice (one per watch).
    public func watchEvents() -> [Movie] {
        watchedLists.flatMap { movies(in: $0.slug) }
    }

    /// One item per film for the global search.
    public func searchItems() -> [SearchItem] {
        // One pass over every list, so a big catalog (1,000+ films) indexes quickly.
        var copies: [Int: [(list: MovieList, movie: Movie)]] = [:]
        var order: [Int] = []
        for l in lists {
            for m in movies(in: l.slug) {
                if copies[m.id] == nil { order.append(m.id) }
                copies[m.id, default: []].append((l, m))
            }
        }
        return order.map { id -> SearchItem in
            let all = copies[id]!
            let m = all.max { a, b in Self.richness(a.movie) < Self.richness(b.movie) }!.movie
            var sub: [String] = []
            if let y = m.year { sub.append(y) }
            if !m.directors.isEmpty { sub.append(m.directors.map(\.name).joined(separator: ", ")) }
            if let r = all.lazy.compactMap({ MovieRating.value($0.movie.rating) }).first { sub.append("★ \(MovieRating.text(r))") }
            sub.append(all.map(\.list.displayName).joined(separator: ", "))
            var body = [m.localizedTitle ?? "", m.overview, m.genres.joined(separator: " ")]
            body.append(m.cast.map(\.name).joined(separator: " "))
            let date = all.compactMap(\.movie.addedDate).max()
            return SearchItem(id: "movies:\(id)", section: .movies, title: m.title, subtitle: sub.joined(separator: " · "),
                              body: body.filter { !$0.isEmpty }.joined(separator: "\n"),
                              date: date.flatMap(MovieDates.date))
        }
    }

    static func richness(_ m: Movie) -> Int {
        m.cast.count + m.directors.count + m.genres.count + (m.overview.isEmpty ? 0 : 1) + (m.originCountry.isEmpty ? 0 : 1)
    }
}

/// `YYYY-MM-DD` dates as the server writes them (the server's day, no time zone).
public enum MovieDates {
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Noon UTC of that day, so it reads as the same day in any time zone near Europe.
    public static func date(_ ymd: String) -> Date? {
        let parts = ymd.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// The day as seen in `calendar` (the phone's time zone), `YYYY-MM-DD`.
    public static func string(_ date: Date, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    /// "Feb 1, 2025" like the web app.
    public static func display(_ ymd: String) -> String {
        let parts = ymd.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return ymd }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[parts[1] - 1]) \(parts[2]), \(parts[0])"
    }
}
