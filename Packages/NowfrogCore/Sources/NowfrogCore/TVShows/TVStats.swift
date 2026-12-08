import Foundation

/// Everything the web app's stats page shows (stats.html), plus what real watch dates make possible.
/// Episode figures count every show with watched episodes (the web counted only shows in Seen, so a show moved out
/// of Seen lost its history); the "Seen list" charts stay about the Seen list.
public struct TVStats: Equatable, Sendable {
    public struct Count: Equatable, Sendable, Identifiable {
        public let label: String
        public let count: Int
        public var id: String { label }
    }

    public struct ShowCount: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let count: Int
        public var id: String { show.id.key }
    }

    public struct Completion: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let watched: Int
        public let total: Int
        public var id: String { show.id.key }
        public var fraction: Double { total == 0 ? 0 : min(1, Double(watched) / Double(total)) }
    }

    public struct Person: Equatable, Sendable, Identifiable {
        public let name: String
        public let image: String?
        public let count: Int
        public var id: String { name }
    }

    public struct DayCount: Equatable, Sendable, Identifiable {
        public let day: Date
        public let count: Int
        public var id: Date { day }
    }

    public struct Recent: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let episode: EpisodeKey
        public let at: Date
        public var id: String { "\(show.id.key):\(episode.key)" }
    }

    /// Minutes per episode when the show does not say (stats.html used 40).
    public static let defaultRuntime = 40

    // Episodes (every show)
    public var episodesWatched = 0
    public var showsWatched = 0
    public var minutesWatched = 0
    public var mostWatched: [ShowCount] = []
    public var completion: [Completion] = []
    public var episodesByGenre: [Count] = []
    public var episodesByNetwork: [Count] = []

    // Seen list
    public var seenCount = 0
    public var averageRating: Double?
    public var totalSeasons = 0
    public var totalSeenEpisodes = 0
    public var averageEpisodes = 0
    public var genres: [Count] = []
    public var networks: [Count] = []
    public var decades: [Count] = []
    public var countries: [Count] = []
    public var statuses: [Count] = []
    public var addedPerYear: [Count] = []
    public var topActors: [Person] = []
    public var topRated: [ShowSnapshot] = []
    public var longest: [ShowSnapshot] = []
    public var recentlyAdded: [ShowSnapshot] = []
    public var funFacts: [String] = []

    // Real watch dates (recorded from the day nowfrog went live)
    public var datedEpisodes = 0
    public var firstDated: Date?
    /// Days with at least one episode, oldest first.
    public var perDay: [DayCount] = []
    /// The last 12 months, oldest first, labelled `YYYY-MM`.
    public var perMonth: [Count] = []
    public var thisWeek = 0
    public var thisMonth = 0
    public var thisYear = 0
    public var currentStreak = 0
    public var bestStreak = 0
    /// Episodes per hour of the day (0–23, local time).
    public var byHour: [Int] = Array(repeating: 0, count: 24)
    public var lastWatched: [Recent] = []

    public var hoursWatched: Int { minutesWatched / 60 }
    public var daysWatched: Double { Double(minutesWatched) / 60 / 24 }

    public static func compute(_ doc: TVDocument, now: Date, calendar: Calendar) -> TVStats {
        var s = TVStats()
        s.computeEpisodes(doc)
        s.computeSeen(doc)
        s.computeDated(doc, now: now, calendar: calendar)
        s.funFacts = s.makeFunFacts()
        return s
    }

    static func ranked(_ counts: [String: Int], limit: Int? = nil) -> [Count] {
        let sorted = counts.map { Count(label: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    private mutating func computeEpisodes(_ doc: TVDocument) {
        var watchedShows: [ShowCount] = []
        for (key, marks) in doc.watched where !marks.isEmpty {
            episodesWatched += marks.count
            guard let show = doc.shows[key] else { continue }
            watchedShows.append(ShowCount(show: show, count: marks.count))
        }
        showsWatched = watchedShows.count
        minutesWatched = watchedShows.reduce(0) { $0 + ($1.show.runtimeMinutes ?? Self.defaultRuntime) * $1.count }
        let byCount = watchedShows.sorted { $0.count != $1.count ? $0.count > $1.count : $0.show.name < $1.show.name }
        mostWatched = Array(byCount.prefix(6))
        completion = Array(byCount.filter { ($0.show.episodeCount ?? 0) > 0 }.prefix(12)
            .map { Completion(show: $0.show, watched: $0.count, total: $0.show.episodeCount ?? 0) })
        var genre: [String: Int] = [:]
        var network: [String: Int] = [:]
        for w in watchedShows {
            for g in w.show.genres { genre[g, default: 0] += w.count }
            if let n = w.show.network, !n.isEmpty { network[n, default: 0] += w.count }
        }
        episodesByGenre = Self.ranked(genre, limit: 10)
        episodesByNetwork = Self.ranked(network, limit: 10)
    }

    private mutating func computeSeen(_ doc: TVDocument) {
        let shows = (doc.lists["Seen"] ?? []).compactMap { doc.show($0) }
        seenCount = shows.count
        totalSeenEpisodes = shows.reduce(0) { $0 + ($1.episodeCount ?? 0) }
        totalSeasons = shows.reduce(0) { $0 + ($1.seasonCount ?? 0) }
        averageEpisodes = shows.isEmpty ? 0 : Int((Double(totalSeenEpisodes) / Double(shows.count)).rounded())
        let ratings = shows.compactMap(\.rating).filter { $0 > 0 }
        averageRating = ratings.isEmpty ? nil : ratings.reduce(0, +) / Double(ratings.count)

        var g: [String: Int] = [:], n: [String: Int] = [:], c: [String: Int] = [:], d: [String: Int] = [:]
        var st: [String: Int] = [:], added: [String: Int] = [:]
        var actors: [String: Int] = [:], actorImage: [String: String] = [:]
        for show in shows {
            for genre in show.genres { g[genre, default: 0] += 1 }
            if let net = show.network, !net.isEmpty { n[net, default: 0] += 1 }
            if let country = show.country, !country.isEmpty { c[country, default: 0] += 1 }
            if let year = show.year.flatMap(Int.init) { d["\(year / 10 * 10)s", default: 0] += 1 }
            st[(show.status?.isEmpty == false ? show.status : nil) ?? "Unknown", default: 0] += 1
            if let a = show.addedDate, a.count >= 4 { added[String(a.prefix(4)), default: 0] += 1 }
            for person in show.cast where !person.name.isEmpty {
                actors[person.name, default: 0] += 1
                if actorImage[person.name] == nil, let img = person.image { actorImage[person.name] = img }
            }
        }
        genres = Self.ranked(g, limit: 10)
        networks = Self.ranked(n, limit: 10)
        countries = Self.ranked(c, limit: 8)
        decades = d.map { Count(label: $0.key, count: $0.value) }.sorted { $0.label < $1.label }
        statuses = Self.ranked(st)
        addedPerYear = added.map { Count(label: $0.key, count: $0.value) }.sorted { $0.label < $1.label }
        topActors = Self.ranked(actors, limit: 15).map { Person(name: $0.label, image: actorImage[$0.label], count: $0.count) }
        topRated = Array(shows.filter { ($0.rating ?? 0) > 0 }.sorted { ($0.rating ?? 0, $1.name) > ($1.rating ?? 0, $0.name) }.prefix(12))
        longest = Array(shows.sorted { ($0.episodeCount ?? 0) > ($1.episodeCount ?? 0) }.prefix(6))
        recentlyAdded = Array(shows.filter { $0.addedDate != nil }.sorted { ($0.addedDate ?? "") > ($1.addedDate ?? "") }.prefix(8))
    }

    private mutating func computeDated(_ doc: TVDocument, now: Date, calendar: Calendar) {
        var recents: [Recent] = []
        for (key, marks) in doc.watched {
            for (epKey, mark) in marks {
                guard let at = mark.date, let ep = EpisodeKey(epKey) else { continue }
                let show = doc.shows[key] ?? ShowSnapshot(id: ShowID(key: key), name: key)
                recents.append(Recent(show: show, episode: ep, at: at))
            }
        }
        datedEpisodes = recents.count
        guard !recents.isEmpty else { return }
        recents.sort { $0.at > $1.at }
        lastWatched = Array(recents.prefix(10))
        firstDated = recents.last?.at

        var days: [Date: Int] = [:]
        var months: [String: Int] = [:]
        let weekStart = CalendarDays.startOfWeek(now, calendar)
        let nowParts = calendar.dateComponents([.year, .month], from: now)
        for r in recents {
            days[calendar.startOfDay(for: r.at), default: 0] += 1
            let p = calendar.dateComponents([.year, .month, .hour], from: r.at)
            months[String(format: "%04d-%02d", p.year ?? 0, p.month ?? 0), default: 0] += 1
            byHour[max(0, min(23, p.hour ?? 0))] += 1
            if r.at >= weekStart && r.at <= now { thisWeek += 1 }
            if p.year == nowParts.year {
                thisYear += 1
                if p.month == nowParts.month { thisMonth += 1 }
            }
        }
        perDay = days.map { DayCount(day: $0.key, count: $0.value) }.sorted { $0.day < $1.day }

        var month = calendar.date(from: DateComponents(year: nowParts.year, month: nowParts.month, day: 1)) ?? now
        var labels: [String] = []
        for _ in 0..<12 {
            let p = calendar.dateComponents([.year, .month], from: month)
            labels.insert(String(format: "%04d-%02d", p.year ?? 0, p.month ?? 0), at: 0)
            month = calendar.date(byAdding: .month, value: -1, to: month) ?? month
        }
        perMonth = labels.map { Count(label: $0, count: months[$0] ?? 0) }

        // Streaks of consecutive days; today not being over yet does not break the current one.
        let daySet = Set(days.keys)
        let sortedDays = days.keys.sorted()
        var best = 0, run = 0
        var previous: Date?
        for d in sortedDays {
            run = (previous.map { CalendarDays.next($0, calendar) == d } ?? false) ? run + 1 : 1
            best = max(best, run)
            previous = d
        }
        bestStreak = best
        var cursor = calendar.startOfDay(for: now)
        if !daySet.contains(cursor) { cursor = CalendarDays.previous(cursor, calendar) }
        var current = 0
        while daySet.contains(cursor) {
            current += 1
            cursor = CalendarDays.previous(cursor, calendar)
        }
        currentStreak = current
    }

    private func makeFunFacts() -> [String] {
        var f: [String] = []
        f.append("\(episodesWatched) episodes watched across \(showsWatched) shows.")
        f.append("\(hoursWatched) hours of television. That's \(String(format: "%.1f", daysWatched)) days or \(String(format: "%.1f", daysWatched / 30)) months.")
        if seenCount > 0 { f.append("\(seenCount) shows completed in Seen. \(totalSeasons) seasons, \(totalSeenEpisodes) episodes total.") }
        if let a = topActors.first { f.append("\(a.name) shows up in \(a.count) of your Seen shows.") }
        if let n = networks.first { f.append("Your go-to network: \(n.label) with \(n.count) shows.") }
        if let l = longest.first { f.append("Longest binge: \(l.name) with \(l.episodeCount ?? 0) episodes.") }
        if let best = addedPerYear.max(by: { $0.count < $1.count }) { f.append("Most active year: \(best.label) with \(best.count) shows added.") }
        return f
    }
}

/// What the TV Shows section puts in the global search: every show in the file and every named episode cached.
public enum TVSearchItems {
    public static func items(_ doc: TVDocument, episodes: [String: [Episode]]) -> [SearchItem] {
        var out: [SearchItem] = []
        for (key, show) in doc.shows {
            let subtitle = [show.year ?? "", show.network ?? "", doc.lists(containing: show.id).joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let body = (show.genres + show.cast.map(\.name)).joined(separator: " ")
            out.append(SearchItem(id: "tvShows:show:\(key)", section: .tvShows, title: show.name, subtitle: subtitle, body: body,
                                  date: show.addedDate.flatMap { TVDates.parseTimestamp($0 + "T00:00:00Z") }))
            for e in episodes[key] ?? [] where !e.name.isEmpty {
                out.append(SearchItem(id: "tvShows:ep:\(key):\(e.key.key)", section: .tvShows, title: e.name,
                                      subtitle: "\(show.name) · \(e.key.code)", body: e.summary ?? "",
                                      date: e.airdate.flatMap { TVDates.parseTimestamp($0 + "T00:00:00Z") }))
            }
        }
        return out
    }

    /// The show a search result belongs to.
    public static func showKey(fromItemID id: String) -> String? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "tvShows" else { return nil }
        return String(parts[2])
    }
}
