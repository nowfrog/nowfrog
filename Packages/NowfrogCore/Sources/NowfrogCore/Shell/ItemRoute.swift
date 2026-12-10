import Foundation

/// A link to one item inside a section (this film, this reminder, this article): what Today's rows open, and what a
/// reminder link, a search result or a widget can carry. Text form:
/// `nowfrog://open/<section>/<id>[?ctx=<context>]`, id and context percent-encoded (an RSS id is often a URL).
public struct ItemRoute: Hashable, Sendable, Codable {
    public let section: AppSection
    /// The item's id inside its section, as the section's own detail screen takes it.
    public let id: String
    /// What the detail needs to open in the right place: a film's list, an event occurrence's start (epoch seconds).
    public let context: String?

    public static let scheme = "nowfrog"
    public static let host = "open"
    private static var prefix: String { "\(scheme)://\(host)/" }

    public init(section: AppSection, id: String, context: String? = nil) {
        self.section = section
        self.id = id
        self.context = (context?.isEmpty ?? true) ? nil : context
    }

    // MARK: Typed constructors

    public static func movie(_ id: Int, list: String?) -> ItemRoute { ItemRoute(section: .movies, id: String(id), context: list) }
    public static func tvShow(_ key: String) -> ItemRoute { ItemRoute(section: .tvShows, id: key) }
    public static func book(_ id: String) -> ItemRoute { ItemRoute(section: .books, id: id) }
    public static func game(_ id: String) -> ItemRoute { ItemRoute(section: .games, id: id) }
    public static func shopItem(_ id: Int) -> ItemRoute { ItemRoute(section: .shop, id: String(id)) }
    public static func socialPost(_ ref: String) -> ItemRoute { ItemRoute(section: .social, id: ref) }
    public static func presence(_ platform: String) -> ItemRoute { ItemRoute(section: .presence, id: platform) }
    public static func rssArticle(_ id: String) -> ItemRoute { ItemRoute(section: .rss, id: id) }
    public static func reminder(_ id: UUID) -> ItemRoute { ItemRoute(section: .reminders, id: id.uuidString) }
    public static func subscription(_ id: UUID) -> ItemRoute { ItemRoute(section: .subscriptions, id: id.uuidString) }
    public static func counter(_ id: UUID) -> ItemRoute { ItemRoute(section: .counters, id: id.uuidString) }
    public static func voiceMemo(_ id: UUID) -> ItemRoute { ItemRoute(section: .voiceMemos, id: id.uuidString) }
    public static func saved(_ id: String) -> ItemRoute { ItemRoute(section: .saved, id: id) }

    /// One occurrence of a calendar event: the series id and the occurrence's start.
    public static func event(_ id: UUID, start: Date) -> ItemRoute {
        ItemRoute(section: .calendar, id: id.uuidString, context: String(Int64(start.timeIntervalSince1970.rounded())))
    }

    // MARK: Typed accessors

    public var intID: Int? { Int(id) }
    public var uuid: UUID? { UUID(uuidString: id) }
    public var contextDate: Date? { context.flatMap(Int64.init).map { Date(timeIntervalSince1970: TimeInterval($0)) } }

    /// What its section shows as a sheet (a reminder or subscription editor, a book, an event) opens as a sheet here too.
    public var opensAsSheet: Bool { Self.sheetSections.contains(section) }
    private static let sheetSections: Set<AppSection> = [.reminders, .subscriptions, .books, .calendar]

    /// Diary items: never linked from Today; anything that opens one goes through the Diary lock.
    public var isPrivate: Bool { TodayPrivacy.excluded.contains(section) }

    // MARK: Text form

    public var string: String {
        var s = Self.prefix + section.rawValue + "/" + Self.encode(id)
        if let context { s += "?ctx=" + Self.encode(context) }
        return s
    }

    public var url: URL { URL(string: string)! }

    public init?(url: URL) {
        self.init(string: url.absoluteString)
    }

    /// Parsed by hand rather than through `URL`'s components, which decode `%2F` inside a path segment.
    public init?(string: String) {
        guard string.hasPrefix(Self.prefix) else { return nil }
        let rest = string.dropFirst(Self.prefix.count)
        let pathPart: Substring
        let queryPart: Substring?
        if let q = rest.firstIndex(of: "?") {
            pathPart = rest[..<q]
            queryPart = rest[rest.index(after: q)...]
        } else {
            pathPart = rest
            queryPart = nil
        }
        let parts = pathPart.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let section = AppSection(rawValue: String(parts[0])),
              let id = String(parts[1]).removingPercentEncoding, !id.isEmpty else { return nil }
        var context: String?
        for pair in queryPart?.split(separator: "&") ?? [] {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2, kv[0] == "ctx" { context = String(kv[1]).removingPercentEncoding }
        }
        self.init(section: section, id: id, context: context)
    }

    /// A search result's id, "<section>:<native id>".
    public init?(searchID: String) {
        guard let colon = searchID.firstIndex(of: ":"),
              let section = AppSection(rawValue: String(searchID[..<colon])) else { return nil }
        let id = String(searchID[searchID.index(after: colon)...])
        guard !id.isEmpty else { return nil }
        self.init(section: section, id: id)
    }

    private static let unreserved: CharacterSet = {
        var s = CharacterSet()
        s.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s
    }()

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }
}
