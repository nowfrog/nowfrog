import Foundation

/// A card of the Today feed. There is deliberately no Journal, ExploreIT or SmileAI card (Diary privacy, design §5).
public enum TodayCard: String, CaseIterable, Codable, Sendable, Identifiable {
    /// nowfrog Wrapped, in December: shown at the top of Today while it is out.
    case wrapped
    case lifeClock, calendar, reminders, tvShows, music, books, games, counters, subscriptions
    case social, rss, presence, shop, movies, activity
    /// The last voice memo.
    case voiceMemos
    /// Pinned and recently edited notes (a locked note shows only "Locked note").
    case notes
    /// Hours spent this week on TV, movies, games, books, videos and RSS against the usual (opens the Life Clock).
    case timeSpent

    public var id: String { rawValue }

    /// The section the card opens; nil for the Life Clock, Time Spent and the activity summary.
    public var section: AppSection? {
        switch self {
        case .lifeClock, .activity, .timeSpent: return nil
        case .calendar: return .calendar
        case .reminders: return .reminders
        case .tvShows: return .tvShows
        case .music: return .music
        case .books: return .books
        case .games: return .games
        case .counters: return .counters
        case .subscriptions: return .subscriptions
        case .social: return .social
        case .rss: return .rss
        case .presence: return .presence
        case .shop: return .shop
        case .movies: return .movies
        case .voiceMemos: return .voiceMemos
        case .notes: return .notes
        case .wrapped: return nil
        }
    }

    public var title: String {
        switch self {
        case .wrapped: return "Wrapped"
        case .lifeClock: return "Life Clock"
        case .calendar: return "Calendar"
        case .reminders: return "Reminders"
        case .tvShows: return "TV Shows"
        case .music: return "Music"
        case .books: return "Books"
        case .games: return "Games"
        case .counters: return "Counters"
        case .subscriptions: return "Renewals"
        case .social: return "Social Queue"
        case .rss: return "RSS"
        case .presence: return "Presence"
        case .shop: return "Shop"
        case .movies: return "Movies"
        case .activity: return "Activity"
        case .voiceMemos: return "Voice Memos"
        case .notes: return "Notes"
        case .timeSpent: return "Time Spent"
        }
    }

    /// What matters most today first: the day's plan, then what you are in the middle of, then the rest.
    public static let defaultOrder: [TodayCard] = [
        .lifeClock, .calendar, .reminders, .tvShows, .music, .books, .games, .timeSpent, .counters, .subscriptions, .voiceMemos, .notes,
        .social, .rss, .presence, .shop, .movies, .activity, .wrapped,
    ]
}

/// Sections whose content never reaches Today (the Diary: shown only behind Face ID).
public enum TodayPrivacy {
    public static let excluded: Set<AppSection> = [.journal, .exploreit, .smileai, .photos, .atlas]

    public static func isAllowed(_ section: AppSection) -> Bool { !excluded.contains(section) }
}

/// The owner's arrangement of Today: card order and the cards switched off. Always complete: every card appears
/// exactly once in `order` (cards a newer version adds slot in after the card that precedes them by default).
public struct TodayPreferences: Equatable, Sendable {
    public private(set) var order: [TodayCard]
    public private(set) var hidden: Set<TodayCard>

    public init(order: [TodayCard] = TodayCard.defaultOrder, hidden: Set<TodayCard> = []) {
        self.order = Self.normalize(order)
        self.hidden = hidden
    }

    /// The cards to show, in order: not switched off and with something to show (`available`).
    public func visible(available: Set<TodayCard>) -> [TodayCard] {
        order.filter { !hidden.contains($0) && available.contains($0) }
    }

    public func isHidden(_ card: TodayCard) -> Bool { hidden.contains(card) }

    public mutating func setHidden(_ card: TodayCard, _ on: Bool) {
        if on { hidden.insert(card) } else { hidden.remove(card) }
    }

    /// `List.onMove` semantics.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.filter { $0 >= 0 && $0 < order.count }.map { order[$0] }
        guard !moving.isEmpty else { return }
        let target = min(max(0, destination), order.count)
        let before = source.filter { $0 < target }.count
        var rest = order
        for i in source.sorted(by: >) where i >= 0 && i < rest.count { rest.remove(at: i) }
        rest.insert(contentsOf: moving, at: target - before)
        order = rest
    }

    static func normalize(_ list: [TodayCard]) -> [TodayCard] {
        var seen = Set<TodayCard>()
        var out = list.filter { seen.insert($0).inserted }
        let defaults = TodayCard.defaultOrder
        for (i, card) in defaults.enumerated() where !seen.contains(card) {
            // After the nearest card that precedes it in the default order (already placed), else first.
            let anchor = defaults[..<i].reversed().first { out.contains($0) }
            let at = anchor.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            out.insert(card, at: at)
            seen.insert(card)
        }
        return out
    }
}

extension TodayPreferences: Codable {
    private enum CodingKeys: String, CodingKey { case version, order, hidden }

    /// Tolerant: unknown ids (a card this version does not know, or anything else) are dropped; missing keys = defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let order = ((try? c.decodeIfPresent([String].self, forKey: .order)) ?? nil)?.compactMap(TodayCard.init(rawValue:))
        let hidden = ((try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? nil)?.compactMap(TodayCard.init(rawValue:))
        self.init(order: order ?? TodayCard.defaultOrder, hidden: Set(hidden ?? []))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(order.map(\.rawValue), forKey: .order)
        try c.encode(TodayCard.allCases.filter { hidden.contains($0) }.map(\.rawValue), forKey: .hidden)
    }
}

/// Reads and writes `Documents/Profile/today.json` (in Files and in the off-phone backup, next to preferences.json).
public struct TodayPreferencesStore: Sendable {
    public static let fileName = "today"
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName + ".json"

    private let store: JSONFileStore

    public init(folders: LocalFolders) {
        store = JSONFileStore(directory: folders.url(.profile))
    }

    public var fileURL: URL { store.fileURL(Self.fileName) }

    /// Defaults when there is no file yet.
    public func load() throws -> TodayPreferences {
        try store.read(TodayPreferences.self, name: Self.fileName) ?? TodayPreferences()
    }

    public func save(_ preferences: TodayPreferences) throws {
        try store.write(preferences, name: Self.fileName)
    }
}

/// The services whose Today card cannot show anything until the owner logs in: one compact "Connect" row lists them.
public enum TodayConnect {
    /// The services Today reads, in the order the row names them.
    public static let services: [ServiceID] = [.tvfrog, .bookfrog, .halffrog, .nowmovies, .frogshop, .bufferbuddy, .nowfrog]

    public static func card(for service: ServiceID) -> TodayCard? {
        switch service {
        case .tvfrog: return .tvShows
        case .bookfrog: return .books
        case .halffrog: return .games
        case .nowmovies: return .movies
        case .frogshop: return .shop
        case .bufferbuddy: return .social
        case .nowfrog: return .presence
        case .exploreit, .smileai: return nil
        }
    }

    /// Logged out (explicitly false) and with nothing cached on the phone for its card.
    public static func missing(loggedIn: [ServiceID: Bool], withData: Set<TodayCard>) -> [ServiceID] {
        services.filter { s in
            guard loggedIn[s] == false, let card = card(for: s) else { return false }
            return !withData.contains(card)
        }
    }
}
