import Foundation

/// Movies › Settings › "Open On": the list the section shows when it opens. Stored as a string with the section's
/// other preferences: "" = the last list viewed (the behaviour before the setting), "@newestWatched" = the most recent
/// Watched year, anything else a list slug (slugs never start with "@").
public enum MovieStartList: Equatable, Hashable, Sendable, RawRepresentable {
    case lastOpened
    case newestWatched
    case list(String)

    /// UserDefaults key.
    public static let storageKey = "movies.startList"
    private static let newestWatchedRaw = "@newestWatched"

    public init?(rawValue: String) {
        switch rawValue {
        case "": self = .lastOpened
        case Self.newestWatchedRaw: self = .newestWatched
        default: self = .list(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .lastOpened: return ""
        case .newestWatched: return Self.newestWatchedRaw
        case .list(let slug): return slug
        }
    }
}

extension MovieCatalog {
    /// The list shown on opening: the chosen one; if it no longer exists, the last list viewed; then the default of a
    /// first open (the newest diary, else Favourites, else the first list). nil only with no lists at all.
    public func startList(_ choice: MovieStartList, lastOpened: String) -> MovieList? {
        switch choice {
        case .lastOpened: break
        case .newestWatched: if let l = watchedLists.last { return l }
        case .list(let slug): if let l = list(slug) { return l }
        }
        return list(lastOpened) ?? watchedLists.last ?? favourites ?? lists.first
    }

    /// False when the chosen list was deleted (Settings shows it as removed).
    public func isAvailable(_ choice: MovieStartList) -> Bool {
        if case .list(let slug) = choice { return list(slug) != nil }
        return true
    }
}
