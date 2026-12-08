import Foundation

/// A subscription. Its `id` is derived from the feed URL, so it is the same on every install.
public struct RSSFeed: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var url: String
    public var title: String
    public var homeURL: String?
    /// Top-level folder name; nil = not in a folder.
    public var folder: String?

    public init(url: String, title: String, homeURL: String?, folder: String?) {
        self.id = Self.makeID(url)
        self.url = url
        self.title = title
        self.homeURL = homeURL
        self.folder = folder
    }

    public static func makeID(_ url: String) -> String {
        String(SHA256.hex(Data(url.utf8)).prefix(16))
    }
}

/// Feeds and folders, as kept in `Documents/RSS/feeds.opml` (one folder level, like NetNewsWire).
public struct RSSSubscriptions: Equatable, Sendable {
    public var feeds: [RSSFeed]
    /// Every folder, in order, including empty ones.
    public var folders: [String]

    public init(feeds: [RSSFeed] = [], folders: [String] = []) {
        self.feeds = feeds
        self.folders = folders
    }

    public func feed(_ id: String) -> RSSFeed? { feeds.first { $0.id == id } }
    public func feeds(in folder: String?) -> [RSSFeed] { feeds.filter { $0.folder == folder } }
}

public struct RSSArticle: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// `<feedID>-<16 hex of the item's id>`: stable across refreshes and installs.
    public var id: String
    public var feedID: String
    public var externalID: String
    public var title: String
    public var link: String?
    public var author: String?
    public var summaryHTML: String?
    public var contentHTML: String?
    public var imageURL: String?
    public var published: Date?
    public var updated: Date?
    /// When this install first saw it.
    public var firstSeen: Date
    public var read: Bool
    public var starred: Bool

    public static func makeID(feedID: String, externalID: String) -> String {
        "\(feedID)-\(SHA256.hex(Data(externalID.utf8)).prefix(16))"
    }

    /// The date lists sort and group by.
    public var date: Date { published ?? updated ?? firstSeen }
    /// The richest body the feed gave.
    public var bodyHTML: String { contentHTML ?? summaryHTML ?? "" }
    /// Only http(s): anything else a feed sends (javascript:, data:, file:, app schemes) is never opened.
    public var linkURL: URL? { link.flatMap { HTMLText.resolve($0, base: nil) } }
    public var imageLink: URL? { imageURL.flatMap { HTMLText.resolve($0, base: nil) } }
}

/// Which articles a list shows.
public enum RSSScope: Hashable, Sendable {
    case all
    /// Published (or first seen, without a date) in the last 24 hours.
    case today
    case starred
    case feed(String)
    case folder(String)
}

/// `Documents/RSS/settings.json`.
public struct RSSSettings: Codable, Equatable, Sendable {
    /// Articles scrolled past the top of a list are marked read.
    public var markReadOnScroll = false
    public var hideReadArticles = false
    public var newestFirst = true
    /// Read articles no longer in their feed are forgotten after this many days (unread ones after three times as
    /// many); starred ones are kept for ever.
    public var keepDays = 60
    public var refreshOnOpen = true

    public init() {}

    private enum K: String, CodingKey { case markReadOnScroll, hideReadArticles, newestFirst, keepDays, refreshOnOpen }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        markReadOnScroll = (try? c.decode(Bool.self, forKey: .markReadOnScroll)) ?? false
        hideReadArticles = (try? c.decode(Bool.self, forKey: .hideReadArticles)) ?? false
        newestFirst = (try? c.decode(Bool.self, forKey: .newestFirst)) ?? true
        keepDays = (try? c.decode(Int.self, forKey: .keepDays)) ?? 60
        refreshOnOpen = (try? c.decode(Bool.self, forKey: .refreshOnOpen)) ?? true
    }

    func clamped() -> RSSSettings {
        var s = self
        s.keepDays = min(max(keepDays, 7), 3650)
        return s
    }
}

/// How a feed's last refresh went.
public struct RSSFeedState: Codable, Equatable, Sendable {
    public var lastFetched: Date?
    public var lastError: String?
    public var etag: String?
    public var lastModified: String?

    public init(lastFetched: Date? = nil, lastError: String? = nil, etag: String? = nil, lastModified: String? = nil) {
        self.lastFetched = lastFetched
        self.lastError = lastError
        self.etag = etag
        self.lastModified = lastModified
    }
}

public struct RSSRefreshFailure: Equatable, Sendable {
    public let feedID: String
    public let title: String
    public let message: String
}

public struct RSSRefreshReport: Equatable, Sendable {
    public var newArticles: Int
    public var failures: [RSSRefreshFailure]
}

public struct RSSWorkerReport: Equatable, Sendable {
    public var newArticles: Int
    public var pushedFeeds: Bool
}
