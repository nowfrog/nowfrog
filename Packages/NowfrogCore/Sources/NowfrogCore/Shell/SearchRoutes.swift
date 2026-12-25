import Foundation

/// How a section shows one of its items.
public enum ItemPresentation: Sendable, Hashable {
    /// Pushed on the current stack (a film, a show, a game…).
    case push
    /// The section's own sheet (a book, a reminder, an event…).
    case sheet
    /// Full screen (SmileAI's viewer).
    case fullScreen
}

/// Every kind of item the global search index holds. Each has one search-id format (written by its section's
/// indexer) and opens its own item; the Journal has none, it is never indexed.
public enum SearchHitKind: String, CaseIterable, Sendable, Hashable {
    case book, movie, tvShow, tvEpisode, game, shopItem
    case wardrobeItem, wardrobeLook
    case explorePhoto, exploreTag, smileMedia
    case socialPost, presencePlatform, rssArticle, rssFeed
    case reminder, event, financeAccount, financeHolding, financeTransaction, subscription, voiceMemo, counter, note
    case saved

    public var section: AppSection {
        switch self {
        case .book: return .books
        case .movie: return .movies
        case .tvShow, .tvEpisode: return .tvShows
        case .game: return .games
        case .shopItem: return .shop
        case .wardrobeItem, .wardrobeLook: return .wardrobe
        case .explorePhoto, .exploreTag: return .exploreit
        case .smileMedia: return .smileai
        case .socialPost: return .social
        case .presencePlatform: return .presence
        case .rssArticle, .rssFeed: return .rss
        case .reminder: return .reminders
        case .event: return .calendar
        case .financeAccount, .financeHolding, .financeTransaction: return .finance
        case .subscription: return .subscriptions
        case .voiceMemo: return .voiceMemos
        case .counter: return .counters
        case .note: return .notes
        case .saved: return .saved
        }
    }

    /// What the section itself does when the item is tapped in its own lists.
    public var presentation: ItemPresentation {
        switch self {
        case .book, .reminder, .subscription, .event, .financeHolding, .financeTransaction: return .sheet
        case .smileMedia: return .fullScreen
        default: return .push
        }
    }
}

/// The item a global-search hit opens. Search ids are "<section>:<native id>", with a kind prefix where a section
/// indexes more than one kind ("tvShows:ep:<show>:<s-e>", "rss:feed:<id>", "wardrobe:look:<uuid>", "finance:txn:<uuid>").
public enum SearchRoutes {
    public static func kind(searchID: String) -> SearchHitKind? { route(searchID: searchID)?.kind }

    /// nil for the Journal (never indexed, never opened from a link), for sections with no items and for malformed ids.
    public static func route(searchID: String) -> ItemRoute? {
        guard let colon = searchID.firstIndex(of: ":"),
              let section = AppSection(rawValue: String(searchID[..<colon])) else { return nil }
        let rest = String(searchID[searchID.index(after: colon)...])
        guard !rest.isEmpty else { return nil }
        switch section {
        case .books: return .book(rest)
        case .movies: return Int(rest).map { .movie($0, list: nil) }
        case .tvShows: return tvShow(rest)
        case .games: return .game(rest)
        case .shop: return Int(rest).map(ItemRoute.shopItem)
        case .wardrobe:
            guard let p = prefixed(rest), let uuid = UUID(uuidString: p.id) else { return nil }
            switch p.kind {
            case "item": return .wardrobeItem(uuid)
            case "look": return .wardrobeLook(uuid)
            default: return nil
            }
        case .exploreit:
            if rest.hasPrefix("tag:") {
                let name = String(rest.dropFirst("tag:".count))
                return name.isEmpty ? nil : .exploreTag(name)
            }
            return .explorePhoto(rest)
        case .smileai: return .smileMedia(rest)
        case .social: return .socialPost(rest)
        case .presence: return PresencePlatform(rawValue: rest).map { .presence($0.rawValue) }
        case .rss:
            if rest.hasPrefix("feed:") {
                let id = String(rest.dropFirst("feed:".count))
                return id.isEmpty ? nil : .rssFeed(id)
            }
            return .rssArticle(rest)
        case .reminders: return UUID(uuidString: rest).map(ItemRoute.reminder)
        case .calendar: return UUID(uuidString: rest).map { ItemRoute.event($0) }
        case .finance:
            guard let p = prefixed(rest), let uuid = UUID(uuidString: p.id) else { return nil }
            switch p.kind {
            case "account": return .financeAccount(uuid)
            case "holding": return .financeHolding(uuid)
            case "txn": return .financeTransaction(uuid)
            default: return nil
            }
        case .subscriptions: return UUID(uuidString: rest).map(ItemRoute.subscription)
        case .voiceMemos: return UUID(uuidString: rest).map(ItemRoute.voiceMemo)
        case .counters: return UUID(uuidString: rest).map(ItemRoute.counter)
        case .notes: return UUID(uuidString: rest).map(ItemRoute.note)
        case .saved: return .saved(rest)
        case .journal, .music, .photos, .atlas, .inventory: return nil
        }
    }

    /// "show:<key>" or "ep:<key>:<season>-<number>".
    private static func tvShow(_ rest: String) -> ItemRoute? {
        let parts = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "show": return .tvShow(parts[1])
        case "ep":
            guard parts.count == 3 else { return nil }
            // An episode key it cannot read still opens the show.
            return EpisodeKey(parts[2]).map { ItemRoute.tvEpisode(show: parts[1], episode: $0.key) } ?? .tvShow(parts[1])
        default: return nil
        }
    }

    /// "<kind>:<id>".
    private static func prefixed(_ rest: String) -> (kind: String, id: String)? {
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        return (String(rest[..<colon]), String(rest[rest.index(after: colon)...]))
    }
}
