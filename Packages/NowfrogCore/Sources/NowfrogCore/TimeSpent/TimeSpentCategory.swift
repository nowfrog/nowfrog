import Foundation

/// What the time went on. Music is measured but kept out of the "dedicated" total: it plays while doing other things.
/// The Diary (Journal, ExploreIT, SmileAI), Photos and Finance are never measured.
public enum TimeSpentCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case tv, movies, games, books
    /// YouTube & Shorts: estimated from the Google Takeout watch history (the Worker's daily totals,
    /// `YouTubeDaily`), plus the Saved player's non-YouTube videos (reels, TikToks) measured in the app.
    case videos
    /// The RSS reader, measured from the day it shipped.
    case rss
    case music

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tv: return "TV Shows"
        case .movies: return "Movies"
        case .games: return "Games"
        case .books: return "Books"
        case .videos: return "YouTube & Shorts"
        case .rss: return "RSS"
        case .music: return "Music"
        }
    }

    /// Counted in the headline total.
    public var isDedicated: Bool { self != .music }

    /// Books (worked out from pages) and YouTube (full duration per view, capped): never measured.
    public var isEstimate: Bool { self == .books || self == .videos }

    /// The categories of the headline total, in display order.
    public static let dedicated: [TimeSpentCategory] = allCases.filter(\.isDedicated)
}

/// Every dedicated category together, or one category.
public enum TimeSpentFilter: Hashable, Sendable {
    case all
    case category(TimeSpentCategory)

    public func contains(_ c: TimeSpentCategory) -> Bool {
        switch self {
        case .all: return c.isDedicated
        case .category(let only): return only == c
        }
    }
}

/// Minutes spent on a day (its start in the ledger's calendar), or with no known day.
public struct TimeSpentEntry: Equatable, Sendable {
    public var category: TimeSpentCategory
    public var day: Date?
    public var minutes: Double

    public init(category: TimeSpentCategory, day: Date?, minutes: Double) {
        self.category = category
        self.day = day
        self.minutes = minutes
    }
}
