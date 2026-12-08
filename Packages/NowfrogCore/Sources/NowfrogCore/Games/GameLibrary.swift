import Foundation

/// The collection's sort menu (`app.js` SORTS), with the web's default directions.
public enum GameSort: String, CaseIterable, Codable, Sendable {
    case recent, title, platform, year, rating, completed

    public var label: String {
        switch self {
        case .recent: return "Recently added"
        case .title: return "Title"
        case .platform: return "Platform"
        case .year: return "Release year"
        case .rating: return "Rating"
        case .completed: return "Completion date"
        }
    }

    /// True when the first (default) direction is descending.
    public var descendingByDefault: Bool {
        switch self {
        case .recent, .year, .rating, .completed: return true
        case .title, .platform: return false
        }
    }

    /// Labels of the two directions, default first.
    public var directions: (String, String) {
        switch self {
        case .recent, .year, .completed: return ("Newest", "Oldest")
        case .title, .platform: return ("A→Z", "Z→A")
        case .rating: return ("Highest", "Lowest")
        }
    }

    var hasSections: Bool { self == .platform || self == .year || self == .rating }
}

public struct GameQueryOptions: Equatable, Codable, Sendable {
    public var search: String
    /// nil = all statuses.
    public var filter: GameStatus?
    public var sort: GameSort
    public var reverse: Bool

    public init(search: String = "", filter: GameStatus? = nil, sort: GameSort = .recent, reverse: Bool = false) {
        self.search = search
        self.filter = filter
        self.sort = sort
        self.reverse = reverse
    }
}

public struct GameSection: Equatable, Sendable, Identifiable {
    /// nil when the sort has no sections.
    public let header: String?
    /// For rating sections, the rating the header stands for (0 = unrated).
    public let rating: Double?
    public var games: [GameRecord]

    public var id: String { header ?? "all" }
}

public struct GameCounts: Equatable, Sendable {
    public var total = 0
    public var playing = 0
    public var completed = 0
    public var backlog = 0

    public init(total: Int = 0, playing: Int = 0, completed: Int = 0, backlog: Int = 0) {
        self.total = total
        self.playing = playing
        self.completed = completed
        self.backlog = backlog
    }
}

public struct TagSummary: Equatable, Sendable, Identifiable {
    public let tag: GameTag
    public let games: [GameRecord]
    public var id: String { tag.id }
}

/// The collection page's logic (`app.js` getVisibleGames, getFilteredGames, sortValue, getSectionKey).
public enum GameQuery {
    /// The platform list of the web form, in its order.
    public static let webPlatforms = ["PC", "iOS", "3DS", "DS", "Wii", "Switch", "PS1", "PS2", "PS3", "PS4", "PS5", "PSP",
                                      "NES", "SNES", "N64", "GameCube", "GBA", "Xbox 360", "Xbox One", "Xbox Series X|S",
                                      "atari2600", "Android"]

    /// A game is shown unless it is hidden or carries a hidden tag (matched by label).
    public static func visible(_ games: [GameRecord], tags: [GameTag]) -> [GameRecord] {
        let hiddenLabels = Set(tags.filter(\.hidden).map(\.label))
        return games.filter { g in !g.hidden && !g.tags.contains(where: hiddenLabels.contains) }
    }

    public static func counts(_ games: [GameRecord], tags: [GameTag]) -> GameCounts {
        var c = GameCounts()
        for g in visible(games, tags: tags) {
            c.total += 1
            switch g.status {
            case .playing: c.playing += 1
            case .completed: c.completed += 1
            case .backlog: c.backlog += 1
            }
        }
        return c
    }

    static func fold(_ s: String) -> String { SearchIndex.fold(s) }

    public static func matches(_ g: GameRecord, query: String) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return true }
        let hay = fold([g.title, g.platform, g.developer, g.genres.joined(separator: " ")].joined(separator: " "))
        return hay.contains(q)
    }

    enum SortValue {
        case number(Double)
        case text(String)
    }

    static func value(_ g: GameRecord, _ sort: GameSort) -> SortValue? {
        switch sort {
        case .title: return g.title.isEmpty ? nil : .text(fold(g.title))
        case .platform: return g.platform.isEmpty ? nil : .text(fold(g.platform))
        case .year: return g.releaseYear == 0 ? nil : .number(Double(g.releaseYear))
        case .rating: return g.rating == 0 ? nil : .number(g.rating)
        case .completed: return g.completedDate.isEmpty ? nil : .text(g.completedDate)
        case .recent:
            guard let a = g.added, a != 0 else { return nil }
            return .number(Double(a))
        }
    }

    static func compare(_ a: SortValue, _ b: SortValue) -> Int {
        switch (a, b) {
        case (.number(let x), .number(let y)): return x < y ? -1 : (x > y ? 1 : 0)
        case (.text(let x), .text(let y)): return x < y ? -1 : (x > y ? 1 : 0)
        case (.number, .text): return -1
        case (.text, .number): return 1
        }
    }

    public static func sorted(_ games: [GameRecord], sort: GameSort, reverse: Bool) -> [GameRecord] {
        let desc = sort.descendingByDefault != reverse
        let keyed = games.enumerated().map { (offset: $0.offset, game: $0.element, value: value($0.element, sort)) }
        let ordered = keyed.sorted { l, r in
            switch (l.value, r.value) {
            // No value (no date, no rating, unknown year) stays at the bottom in both directions.
            case (nil, nil): return l.offset < r.offset
            case (nil, _): return false
            case (_, nil): return true
            case (let a?, let b?):
                let c = compare(a, b)
                if c != 0 { return desc ? c > 0 : c < 0 }
                return l.offset < r.offset
            }
        }
        return ordered.map(\.game)
    }

    static func header(_ g: GameRecord, _ sort: GameSort) -> (String, Double?)? {
        switch sort {
        case .platform: return (g.platform.isEmpty ? "Unknown" : g.platform, nil)
        case .year: return (g.releaseYear == 0 ? "Unknown" : String(g.releaseYear), nil)
        case .rating: return (GameFormat.ratingText(g.rating), g.rating)
        default: return nil
        }
    }

    public static func run(_ games: [GameRecord], tags: [GameTag], options: GameQueryOptions) -> [GameSection] {
        var list = visible(games, tags: tags)
        if let f = options.filter { list = list.filter { $0.status == f } }
        if !options.search.trimmingCharacters(in: .whitespaces).isEmpty {
            list = list.filter { matches($0, query: options.search) }
        }
        // Ties keep a stable, readable order: by title.
        list = sorted(sorted(list, sort: .title, reverse: false), sort: options.sort, reverse: options.reverse)
        guard options.sort.hasSections else { return list.isEmpty ? [] : [GameSection(header: nil, rating: nil, games: list)] }
        var sections: [GameSection] = []
        for g in list {
            guard let (title, rating) = header(g, options.sort) else { continue }
            if sections.last?.header == title { sections[sections.count - 1].games.append(g) } else {
                sections.append(GameSection(header: title, rating: rating, games: [g]))
            }
        }
        return sections
    }

    /// Settings › Rate Unrated: completed visible games without a rating.
    public static func rateQueue(_ games: [GameRecord], tags: [GameTag]) -> [GameRecord] {
        sorted(visible(games, tags: tags).filter { $0.status == .completed && $0.rating == 0 }, sort: .title, reverse: false)
    }

    /// When everything is rated: revise the existing ratings, highest first.
    public static func reviseQueue(_ games: [GameRecord], tags: [GameTag]) -> [GameRecord] {
        sorted(visible(games, tags: tags).filter { $0.status == .completed && $0.rating > 0 }, sort: .rating, reverse: false)
    }

    /// The web's platform list, then every other value found in the data (platforms are free text).
    public static func platformChoices(_ games: [GameRecord]) -> [String] {
        var out = webPlatforms
        var seen = Set(out)
        let extra = Set(games.map(\.platform).filter { !$0.isEmpty && !seen.contains($0) }).sorted { fold($0) < fold($1) }
        for p in extra where seen.insert(p).inserted { out.append(p) }
        return out
    }

    /// The Lists page: every visible tag with its visible games (newest first).
    public static func tagSummaries(_ games: [GameRecord], tags: [GameTag]) -> [TagSummary] {
        let shown = sorted(visible(games, tags: tags), sort: .recent, reverse: false)
        return tags.filter { !$0.hidden }
            .sorted { fold($0.label) < fold($1.label) }
            .map { tag in TagSummary(tag: tag, games: shown.filter { $0.tags.contains(tag.label) }) }
    }

    /// The web asks before adding a second game with the same title (any platform).
    public static func duplicate(of title: String, in games: [GameRecord], excluding id: String? = nil) -> GameRecord? {
        let t = title.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return nil }
        return games.first { $0.id != id && $0.title.lowercased() == t }
    }
}

public enum GameFormat {
    /// "8", "7.5", or "Unrated" for 0.
    public static func ratingText(_ r: Double) -> String {
        if r <= 0 { return "Unrated" }
        if r.rounded() == r { return String(Int(r)) }
        return String(format: "%.1f", r)
    }

    /// Local `YYYY-MM-DD` (the web's `sv-SE` date): a game finished at half past midnight belongs to today.
    public static func day(_ date: Date, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    public static func parseDay(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// Settings › Export CSV, column for column like the web (`app.js` exportCSV).
public enum GameCSV {
    public static let header = ["Title", "Platform", "Status", "Rating", "Year", "Developer", "Publisher", "Genres", "Format", "Tags",
                                "HLTB Story", "HLTB Sides", "HLTB 100%", "Added", "Notes"]

    public static func make(_ games: [GameRecord]) -> String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func num(_ v: Int?) -> String { (v ?? 0) == 0 ? "" : String(v!) }
        let rows = games.map { g -> String in
            let rating = g.rating == 0 ? "" : GameFormat.ratingText(g.rating)
            let cells = [g.title, g.platform, g.raw["status"].flatMap { if case .string(let s) = $0 { return s } else { return nil } } ?? "",
                         rating, num(g.releaseYear), g.developer, g.publisher, g.genres.joined(separator: "; "), g.format,
                         g.tags.joined(separator: "; "), num(g.playtime?.story), num(g.playtime?.storySides),
                         num(g.playtime?.completionist), g.addedDate, g.notes]
            return cells.map(cell).joined(separator: ",")
        }
        return "\u{FEFF}" + ([header.joined(separator: ",")] + rows).joined(separator: "\n")
    }
}

/// The games' rows in the global search.
public enum GameSearch {
    public static func itemId(_ gameId: String) -> String { "games:\(gameId)" }

    public static func gameId(fromItemId id: String) -> String? {
        id.hasPrefix("games:") ? String(id.dropFirst(6)) : nil
    }

    public static func items(_ games: [GameRecord], tags: [GameTag]) -> [SearchItem] {
        GameQuery.visible(games, tags: tags).map { g in
            let subtitle = [g.platform, g.releaseYear == 0 ? "" : String(g.releaseYear), g.status.label]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let body = [g.developer, g.publisher, g.genres.joined(separator: " "), g.tags.joined(separator: " "), g.notes]
                .filter { !$0.isEmpty }.joined(separator: " ")
            let added = g.added.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil }
            return SearchItem(id: itemId(g.id), section: .games, title: g.title, subtitle: subtitle, body: body, date: added)
        }
    }
}

public enum GameCoverSource: Equatable, Sendable {
    /// IGDB's CDN, no authentication.
    case remote(URL)
    /// Our copy in R2 (`covers/<name>`).
    case asset(String)
}

public enum GameCover {
    /// In the web's order: IGDB first (fast, no auth), then our own copy; empty = title placeholder.
    public static func sources(_ g: GameRecord) -> [GameCoverSource] {
        var out: [GameCoverSource] = []
        if !g.coverUrl.isEmpty, let u = URL(string: g.coverUrl), u.scheme?.hasPrefix("http") == true { out.append(.remote(u)) }
        if !g.cover.isEmpty { out.append(.asset(g.cover)) }
        return out
    }

    /// IGDB cover in another size (`t_cover_small`, `t_cover_big`, `t_720p`…).
    public static func igdb(_ imageId: String, size: String = "t_cover_big") -> String {
        "https://images.igdb.com/igdb/image/upload/\(size)/\(imageId).jpg"
    }
}
