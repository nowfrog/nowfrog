import Foundation

/// What a saved item is. Decided from the address when it is saved, corrected by what the server answers.
public enum SavedKind: String, Codable, CaseIterable, Sendable {
    case article, youtube, instagram, tiktok, x, reddit, pdf, file, image, video

    /// The type filter of the list.
    public var group: SavedGroup {
        switch self {
        case .article: return .articles
        case .youtube, .video: return .videos
        case .instagram, .tiktok, .x, .reddit: return .social
        case .pdf, .file, .image: return .files
        }
    }

    public var title: String {
        switch self {
        case .article: return "Article"
        case .youtube: return "YouTube"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .x: return "X"
        case .reddit: return "Reddit"
        case .pdf: return "PDF"
        case .file: return "File"
        case .image: return "Image"
        case .video: return "Video"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .article: return "doc.richtext"
        case .youtube: return "play.rectangle"
        case .instagram: return "camera"
        case .tiktok: return "music.note"
        case .x: return "bubble.left"
        case .reddit: return "bubble.left.and.bubble.right"
        case .pdf: return "doc.text"
        case .file: return "doc"
        case .image: return "photo"
        case .video: return "film"
        }
    }
}

public enum SavedGroup: String, CaseIterable, Sendable {
    case articles, videos, social, files

    public var title: String {
        switch self {
        case .articles: return "Articles"
        case .videos: return "Videos"
        case .social: return "Social"
        case .files: return "Files"
        }
    }
}

/// Where the archiving of an item stands.
public enum SavedState: String, Codable, Sendable {
    /// Sent by Claude (the connector): nothing is fetched until Andrea taps Save.
    case awaitingApproval
    /// Saved, the download has not run yet (or waits for a connection).
    case queued
    case downloading
    /// Everything that could be kept is on the phone.
    case ready
    /// The page or post is kept, its media is not ("Media couldn't be downloaded", Retry).
    case partial
    /// Nothing could be kept (the page is gone, the address is wrong).
    case failed

    /// Retry makes sense.
    public var canRetry: Bool { self == .partial || self == .failed || self == .queued }
}

public enum SavedOrigin: String, Codable, Sendable {
    case shareSheet, shortcuts, claude, app
}

public enum SavedFileRole: String, Codable, Sendable {
    /// The clean reader page (`reader.html`).
    case reader
    /// The whole page in one self-contained file (`snapshot.html`).
    case snapshot
    /// Plain text for search (`text.txt`).
    case text
    case image, video, audio
    case thumbnail
    /// WebVTT subtitles.
    case caption
    /// A kept file: PDF, document, anything shared.
    case document
}

/// One file of an item, inside its folder.
public struct SavedFile: Codable, Equatable, Hashable, Sendable {
    /// Relative to the item's folder (`images/1.jpg`).
    public var path: String
    public var role: SavedFileRole
    public var mime: String?
    public var bytes: Int
    /// Subtitles' language.
    public var lang: String?

    public init(path: String, role: SavedFileRole, mime: String?, bytes: Int, lang: String? = nil) {
        self.path = path
        self.role = role
        self.mime = mime
        self.bytes = bytes
        self.lang = lang
    }
}

/// A saved link, page, video, post or file. Stored as `Documents/Saved/<id>/item.json` next to its files.
public struct SavedItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// The original address (nil for a shared file).
    public var url: String?
    public var kind: SavedKind
    public var title: String
    public var author: String?
    /// The site or platform ("Example News", "YouTube", "Reddit").
    public var site: String?
    public var publishedAt: Date?
    public var savedAt: Date
    /// The page's description or the post's caption.
    public var excerpt: String?
    public var tags: [String]
    public var isRead: Bool
    public var isFavorite: Bool
    public var state: SavedState
    /// Why the item is not complete, in a line (shown with Retry): "Instagram: the reel's video needs a login".
    public var problem: String?
    /// What the last download tried, step by step, with why each step failed (the item's info sheet, "Copy
    /// Diagnostics"). No cookies, tokens or signed addresses.
    public var diagnostics: [String]
    public var attempts: Int
    public var files: [SavedFile]
    public var durationSeconds: Double?
    public var origin: SavedOrigin?

    public init(id: String, url: String?, kind: SavedKind, title: String, savedAt: Date) {
        self.id = id
        self.url = url
        self.kind = kind
        self.title = title
        self.savedAt = savedAt
        tags = []
        isRead = false
        isFavorite = false
        state = .queued
        attempts = 0
        files = []
        diagnostics = []
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        kind = (try? c.decode(SavedKind.self, forKey: .kind)) ?? .file
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author)
        site = try c.decodeIfPresent(String.self, forKey: .site)
        publishedAt = try c.decodeIfPresent(Date.self, forKey: .publishedAt)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        state = (try? c.decode(SavedState.self, forKey: .state)) ?? .queued
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        diagnostics = (try? c.decodeIfPresent([String].self, forKey: .diagnostics)) ?? []
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        files = try c.decodeIfPresent([SavedFile].self, forKey: .files) ?? []
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        origin = try? c.decodeIfPresent(SavedOrigin.self, forKey: .origin)
    }

    // MARK: Files

    public var bytes: Int { files.reduce(0) { $0 + $1.bytes } }
    public func file(_ role: SavedFileRole) -> SavedFile? { files.first { $0.role == role } }
    public func files(_ role: SavedFileRole) -> [SavedFile] { files.filter { $0.role == role } }
    /// Photos or videos that can go to Photos, ExploreIT or SmileAI.
    public var hasMedia: Bool { files.contains { $0.role == .image || $0.role == .video } }
    public var link: URL? { url.flatMap(URL.init(string:)) }

    // MARK: Ids

    /// `yyyyMMdd-HHmmss-xxxx`: sorts by date, reads well in the Files app.
    public static func makeID(at date: Date, calendar: Calendar = .autoupdatingCurrent,
                              random: String = String(UUID().uuidString.lowercased().prefix(4))) -> String {
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d-%02d%02d%02d-", p.year ?? 0, p.month ?? 0, p.day ?? 0,
                      p.hour ?? 0, p.minute ?? 0, p.second ?? 0) + random
    }

    /// Only letters, digits and dashes: an id is a folder name.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    // MARK: Addresses

    private static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "igsh", "igshid", "si", "mc_cid", "mc_eid", "ref_src", "ref_url", "share_id", "_hsenc", "_hsmi",
    ]

    /// The address without tracking parameters, fragment, `www.`-case or trailing slash: the same page saved twice
    /// is found again.
    public static func canonicalURL(_ raw: String) -> String {
        guard var c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return raw }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        c.fragment = nil
        let kept = (c.queryItems ?? []).filter {
            let n = $0.name.lowercased()
            return !n.hasPrefix("utm_") && !trackingParameters.contains(n)
        }
        c.queryItems = kept.isEmpty ? nil : kept
        if c.path.count > 1 && c.path.hasSuffix("/") { c.path.removeLast() }
        return c.string ?? raw
    }
}
