import Foundation

/// A label and how many films have it (genre, decade, country, year, rating bucket).
public struct MovieTally: Equatable, Sendable, Identifiable {
    public var name: String
    public var count: Int
    public var id: String { name }

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public struct PersonTally: Equatable, Sendable, Identifiable {
    public var person: MoviePerson
    public var count: Int
    public var id: String { person.name }
}

/// What `stats.html` computes for a list (`analyze()`).
public struct MovieStatsSummary: Equatable, Sendable {
    public var count: Int
    public var ratings: [Double]
    public var average: Double
    public var totalMinutes: Int
    public var genres: [MovieTally]
    public var decades: [MovieTally]
    public var countries: [MovieTally]
    public var ratingBuckets: [MovieTally]
    public var topRated: [Movie]
    public var lowestRated: [Movie]
    public var longest: Movie?
    public var shortest: Movie?
    public var topDecade: MovieTally?
    public var perfectTens: [Movie]
    public var topDirectors: [PersonTally]
    public var topActors: [PersonTally]
    public var withScreenshots: Int
    public var screenshotCount: Int

    /// One decimal, like `toFixed(1)`.
    public var averageText: String { String(format: "%.1f", average) }
}

/// The "All Watched" page: every `seen_*` list together.
public struct WatchedSummary: Equatable, Sendable {
    public var perYear: [MovieTally]
    public var perMonth: [MovieTally]
    /// Running total per month.
    public var cumulative: [MovieTally]
    public var bestYear: MovieTally?
    public var recent: [Movie]
    public var facts: [String]
}

/// The Stats page (`stats.html`): numbers, charts and its playful copy. Facts use `**bold**` (Markdown).
public enum MovieStats {
    // MARK: Analysis

    public static func analyze(_ movies: [Movie]) -> MovieStatsSummary {
        let rated = movies.compactMap { m in m.ratingValue.map { (m, $0) } }
        let ratings = rated.map(\.1)
        let average = ratings.isEmpty ? 0 : ratings.reduce(0, +) / Double(ratings.count)
        let totalMinutes = movies.reduce(0) { $0 + ($1.runtime ?? 0) }

        let genres = tally(movies.flatMap(\.genres))
        let decades = tally(movies.compactMap { m in m.year.flatMap(Int.init).map { "\($0 / 10 * 10)s" } })
            .sorted { $0.name < $1.name }
        let countries = tally(movies.flatMap(\.originCountry))
        let buckets = tally(ratings.map { String(Int($0.rounded(.down))) })
            .sorted { (Int($0.name) ?? 0) < (Int($1.name) ?? 0) }

        let byRatingDesc = rated.enumerated().sorted { x, y in
            x.element.1 != y.element.1 ? x.element.1 > y.element.1 : x.offset < y.offset
        }.map(\.element.0)
        let lowest = rated.filter { $0.1 < 5 }.enumerated().sorted { x, y in
            x.element.1 != y.element.1 ? x.element.1 < y.element.1 : x.offset < y.offset
        }.map(\.element.0)

        let timed = movies.filter { ($0.runtime ?? 0) > 0 }
        let longest = timed.enumerated().max { x, y in
            (x.element.runtime!, y.offset) < (y.element.runtime!, x.offset)
        }?.element
        let shortest = timed.filter { $0.runtime! > 30 }.enumerated().min { x, y in
            (x.element.runtime!, x.offset) < (y.element.runtime!, y.offset)
        }?.element

        var topDecade: MovieTally?
        for d in decades where d.count > (topDecade?.count ?? 0) { topDecade = d }

        let withShots = movies.filter { !$0.screenshots.isEmpty }
        return MovieStatsSummary(
            count: movies.count, ratings: ratings, average: average, totalMinutes: totalMinutes,
            genres: genres, decades: decades, countries: countries, ratingBuckets: buckets,
            topRated: Array(byRatingDesc.prefix(12)), lowestRated: Array(lowest.prefix(6)),
            longest: longest, shortest: shortest, topDecade: topDecade,
            perfectTens: rated.filter { $0.1 == 10 }.map(\.0),
            topDirectors: people(movies.map(\.directors)), topActors: people(movies.map(\.cast)),
            withScreenshots: withShots.count, screenshotCount: withShots.reduce(0) { $0 + $1.screenshots.count })
    }

    /// Counts, highest first; ties keep the order of first appearance (like the web page).
    static func tally(_ names: [String]) -> [MovieTally] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for n in names {
            if counts[n] == nil { order.append(n) }
            counts[n, default: 0] += 1
        }
        return order.enumerated()
            .sorted { x, y in
                let a = counts[x.element]!, b = counts[y.element]!
                return a != b ? a > b : x.offset < y.offset
            }
            .map { MovieTally(name: $0.element, count: counts[$0.element]!) }
    }

    static func people(_ groups: [[MoviePerson]]) -> [PersonTally] {
        var first: [String: MoviePerson] = [:]
        var names: [String] = []
        for group in groups {
            for p in group {
                if first[p.name] == nil { first[p.name] = p }
                names.append(p.name)
            }
        }
        return tally(names).prefix(12).map { PersonTally(person: first[$0.name]!, count: $0.count) }
    }

    // MARK: Copy

    static func isWatched(_ slug: String) -> Bool { slug.hasPrefix("seen_") }
    static func isThematic(_ slug: String) -> Bool { !isWatched(slug) && slug != "favourites" && slug != "watchlist" }

    public static func heroLabel(slug: String) -> String {
        if slug == "favourites" { return "all-time favourites" }
        if slug == "watchlist" { return "on the watchlist" }
        if isWatched(slug) { return "movies watched" }
        return "in this collection"
    }

    public static func heroText(slug: String, summary s: MovieStatsSummary) -> String {
        let n = s.count
        let days = String(format: "%.0f", Double(s.totalMinutes) / 60 / 24)
        switch slug {
        case "favourites": return "\(n) masterpieces. The films that defined your taste."
        case "watchlist": return "\(n) films waiting. So many worlds to explore."
        case "special_agent_dinozzos_watchlist": return "\(n) classic films curated by the one and only. DiNozzo would be proud, probie."
        case "cronenberg": return "\(n) entries into the body horror universe. Long live the new flesh."
        case "italian": return "\(n) gems from the homeland. La dolce vita del cinema."
        case "calcio": return "The beautiful game, captured in \(n) films."
        default:
            if isWatched(slug) { return "\(n) movies watched. That's \(days) days of pure cinema." }
            return "A curated collection of \(n) films."
        }
    }

    public static func facts(slug: String, summary d: MovieStatsSummary) -> [String] {
        var f: [String] = []
        let thematic = isThematic(slug)
        if slug == "watchlist" {
            if let dir = d.topDirectors.first {
                f.append("Most anticipated director: **\(dir.person.name)** with \(dir.count) films queued.")
            }
            if let act = d.topActors.first { f.append("**\(act.person.name)** shows up in \(act.count) films on your radar.") }
            if let l = d.longest, let rt = l.runtime {
                f.append("Longest upcoming sit: **\(l.title)** (\(rt) min). Get the popcorn ready.")
            }
            if let dec = d.topDecade { f.append("Most represented decade: the **\(dec.name)** with \(dec.count) films.") }
            f.append("**\(d.totalMinutes / 60) hours** of cinema ahead of you. No rush.")
            if let g = d.genres.first { f.append("You're craving **\(g.name)** — \(g.count) films of that genre waiting.") }
            return f
        }
        let tens = d.perfectTens.count
        if tens > 0 {
            let tail = slug == "favourites" ? "Only the best for your favourites." : tens >= 5 ? "You know greatness." : "Rare but unforgettable."
            f.append("**\(tens)** perfect 10\(tens > 1 ? "s" : ""). \(tail)")
        }
        if let dir = d.topDirectors.first {
            f.append("\(thematic ? "Most featured" : "Most watched") director: **\(dir.person.name)** with \(dir.count) films.\(slug == "cronenberg" ? " Obviously." : "")")
        }
        if let act = d.topActors.first {
            f.append(thematic ? "**\(act.person.name)** appears in \(act.count) films in this collection."
                              : "**\(act.person.name)** — \(act.count) appearances.")
        }
        if let l = d.longest, let rt = l.runtime {
            f.append("Longest entry: **\(l.title)** (\(rt) min).\(rt > 180 ? " A true marathon." : "")")
        }
        if let dec = d.topDecade {
            f.append("\(thematic ? "Most represented decade" : "Your sweet spot"): the **\(dec.name)** with \(dec.count) films.")
        }
        let avg = Double(d.averageText) ?? 0
        if avg >= 8 {
            f.append("Average **\(d.averageText)** — \(thematic ? "a high-quality selection." : "only the finest.")")
        } else if avg >= 6 {
            f.append("Average **\(d.averageText)** — \(thematic ? "a diverse collection." : "balanced, you enjoy the good and the weird.")")
        } else {
            f.append("Average **\(d.averageText)** — fearless.")
        }
        if slug == "special_agent_dinozzos_watchlist" { f.append("*\"You know, I saw this movie once...\"* — Anthony DiNozzo") }
        if d.withScreenshots > 0 {
            f.append("**\(d.withScreenshots)** movies with screenshots — \(d.screenshotCount) images captured.")
        }
        return f
    }

    public static func directorsTitle(slug: String) -> String {
        if slug == "cronenberg" { return "The Maestro" }
        if slug == "watchlist" { return "Directors to Discover" }
        return isThematic(slug) ? "Featured Directors" : "Most Watched Directors"
    }

    public static func actorsTitle(slug: String) -> String {
        if slug == "special_agent_dinozzos_watchlist" { return "DiNozzo's Favourite Actors" }
        if slug == "watchlist" { return "Actors Ahead" }
        return isThematic(slug) ? "Featured Actors" : "Most Watched Actors"
    }

    public static func topTitle(slug: String) -> String {
        if slug == "favourites" { return "The Masterpieces" }
        if slug == "watchlist" { return "Coming Soon" }
        return "Top Rated"
    }

    /// "Lowest Rated" shows with at least two films under 5, never on the favourites.
    public static func showsLowest(slug: String, summary: MovieStatsSummary) -> Bool {
        summary.lowestRated.count >= 2 && slug != "favourites"
    }

    public struct RuntimeUnit: Equatable, Sendable {
        public var value: String
        public var label: String
    }

    /// The runtime card's four faces ("tap to switch").
    public static func runtimeUnits(totalMinutes m: Int) -> [RuntimeUnit] {
        let minutes = Double(m)
        return [
            RuntimeUnit(value: "\(grouped(m / 60))h", label: "hours"),
            RuntimeUnit(value: String(format: "%.1f days", minutes / 60 / 24), label: "days"),
            RuntimeUnit(value: String(format: "%.1f months", minutes / 60 / 24 / 30), label: "months"),
            RuntimeUnit(value: String(format: "%.2f years", minutes / 60 / 24 / 365), label: "years"),
        ]
    }

    /// 1080 → "1,080".
    public static func grouped(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + out
    }

    // MARK: All Watched

    /// `unique`: each film once (totals); `events`: every entry of every seen list (timeline).
    public static func watched(unique: [Movie], events: [Movie]) -> WatchedSummary {
        let dated = events.compactMap { m in m.addedDate.map { (m, $0) } }
        let perYear = tally(dated.map { String($0.1.prefix(4)) }).sorted { $0.name < $1.name }
        let perMonth = tally(dated.map { String($0.1.prefix(7)) }).sorted { $0.name < $1.name }
        var running = 0
        let cumulative = perMonth.map { t -> MovieTally in
            running += t.count
            return MovieTally(name: t.name, count: running)
        }
        var best: MovieTally?
        for y in perYear where y.count > (best?.count ?? 0) { best = y }

        var seen = Set<Int>()
        var recent: [Movie] = []
        for (m, date) in dated.sorted(by: { $0.1 > $1.1 }) where seen.insert(m.id).inserted {
            var copy = m
            copy.addedDate = date
            recent.append(copy)
            if recent.count == 12 { break }
        }

        let d = analyze(unique)
        let minutes = Double(d.totalMinutes)
        var f: [String] = []
        if let best { f.append("Your most active year: **\(best.name)** with **\(best.count)** movies.") }
        f.append("**\(String(format: "%.1f", minutes / 60 / 24)) days** of runtime. That's **\(String(format: "%.1f", minutes / 60 / 24 / 30)) months** of pure cinema.")
        if !d.perfectTens.isEmpty {
            f.append("**\(d.perfectTens.count)** perfect 10s. \(d.perfectTens.count >= 10 ? "You have an extraordinary eye for greatness." : "Each one etched in memory.")")
        }
        if let dir = d.topDirectors.first {
            f.append("**\(dir.person.name)** directed \(dir.count) of your watched films. Your go-to auteur.")
        }
        if let act = d.topActors.first {
            f.append("**\(act.person.name)** appeared in \(act.count) movies. Basically a constant in your life.")
        }
        if d.screenshotCount > 0 {
            f.append("You captured **\(d.screenshotCount)** screenshots across **\(d.withScreenshots)** films. Those moments mattered.")
        }
        return WatchedSummary(perYear: perYear, perMonth: perMonth, cumulative: cumulative, bestYear: best,
                              recent: recent, facts: f)
    }

    /// The fixed colours of "Movies Per Year".
    public static func yearColor(_ year: String) -> String {
        switch year {
        case "2024": return "#5ac8fa"
        case "2025": return "#007aff"
        case "2026": return "#ff6482"
        default: return "#8e8e93"
        }
    }

    /// The chart palette of `stats.html`.
    public static let palette = ["#007aff", "#34c759", "#ff3b30", "#ff9500", "#af52de", "#5ac8fa",
                                 "#ffcc00", "#ff6482", "#30d158", "#5856d6", "#00c7be", "#ff2d55"]
}
