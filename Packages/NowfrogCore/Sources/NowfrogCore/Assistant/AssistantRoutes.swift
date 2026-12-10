import Foundation

/// Which sections Siri, Shortcuts and Spotlight may see, and the item link a global-search hit opens.
public enum AssistantRoutes {
    /// Never the Diary (Journal, ExploreIT, SmileAI); never Finance (its search rows carry amounts).
    public static func exposes(_ section: AppSection) -> Bool {
        TodayPrivacy.isAllowed(section) && section != .finance
    }

    /// The section of a search id ("<section>:<native id>"), nil when it is not exposed.
    public static func section(searchID: String) -> AppSection? {
        guard let colon = searchID.firstIndex(of: ":"), let section = AppSection(rawValue: String(searchID[..<colon])),
              exposes(section) else { return nil }
        return section
    }

    /// The item a search id points at; nil for hits that only open their section (feeds, wardrobe) or are not exposed.
    public static func route(searchID: String) -> ItemRoute? {
        guard let section = section(searchID: searchID), let colon = searchID.firstIndex(of: ":") else { return nil }
        let rest = String(searchID[searchID.index(after: colon)...])
        guard !rest.isEmpty else { return nil }
        switch section {
        case .tvShows:
            let parts = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "show" || parts[0] == "ep", !parts[1].isEmpty else { return nil }
            return .tvShow(parts[1])
        case .rss:
            return rest.hasPrefix("feed:") ? nil : .rssArticle(rest)
        case .movies:
            return Int(rest).map { .movie($0, list: nil) }
        case .shop:
            return Int(rest).map(ItemRoute.shopItem)
        case .books, .games, .social, .saved:
            return ItemRoute(section: section, id: rest)
        case .voiceMemos, .counters, .reminders, .subscriptions, .calendar:
            return UUID(uuidString: rest).map { ItemRoute(section: section, id: $0.uuidString) }
        case .presence:
            return PresencePlatform(rawValue: rest).map { .presence($0.rawValue) }
        default:
            return nil
        }
    }
}
