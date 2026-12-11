import Foundation

/// Where a saved address points, which decides how it is downloaded.
public enum SavedSource: Equatable, Sendable {
    case youtube(videoId: String)
    case instagram(shortcode: String?)
    case tiktok
    case x(statusId: String?)
    case reddit
    case pdf
    case image
    case video
    /// Any other file (by its extension).
    case file
    case web

    public var kind: SavedKind {
        switch self {
        case .youtube: return .youtube
        case .instagram: return .instagram
        case .tiktok: return .tiktok
        case .x: return .x
        case .reddit: return .reddit
        case .pdf: return .pdf
        case .image: return .image
        case .video: return .video
        case .file: return .file
        case .web: return .article
        }
    }

    private static let imageExt: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff"]
    private static let videoExt: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv"]
    private static let fileExt: Set<String> = [
        "zip", "rar", "7z", "gz", "tar", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "epub",
        "mp3", "m4a", "wav", "flac", "csv", "txt", "json", "dmg", "ipa", "apk", "srt", "vtt",
    ]

    public static func classify(_ url: URL) -> SavedSource {
        let host = (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        let parts = url.path.split(separator: "/").map(String.init)
        if let id = youtubeID(url, host: host, parts: parts) { return .youtube(videoId: id) }
        if host == "instagram.com" || host.hasSuffix(".instagram.com") || host == "instagr.am" {
            // `/share/reel/<token>` (the app's share links): the token is not the post's code, the redirect has it
            if parts.first == "share" { return .instagram(shortcode: nil) }
            if let i = parts.firstIndex(where: { ["p", "reel", "reels", "tv"].contains($0) }), i + 1 < parts.count {
                return .instagram(shortcode: parts[i + 1])
            }
            return .instagram(shortcode: nil)
        }
        if host == "tiktok.com" || host.hasSuffix(".tiktok.com") { return .tiktok }
        if ["x.com", "twitter.com", "mobile.twitter.com", "mobile.x.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com"].contains(host) {
            if let i = parts.firstIndex(where: { $0 == "status" || $0 == "statuses" }), i + 1 < parts.count,
               !parts[i + 1].isEmpty, parts[i + 1].allSatisfy({ $0.isASCII && $0.isNumber }) {
                return .x(statusId: parts[i + 1])
            }
            return .x(statusId: nil)
        }
        if host == "reddit.com" || host.hasSuffix(".reddit.com") || host == "redd.it" { return .reddit }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if imageExt.contains(ext) { return .image }
        if videoExt.contains(ext) { return .video }
        if fileExt.contains(ext) { return .file }
        return .web
    }

    private static func youtubeID(_ url: URL, host: String, parts: [String]) -> String? {
        func valid(_ s: String?) -> String? {
            guard let s, s.count == 11, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
            return s
        }
        if host == "youtu.be" { return valid(parts.first) }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtube-nocookie.com" else { return nil }
        if parts.first == "watch" {
            return valid(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value)
        }
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) { return valid(parts[1]) }
        return nil
    }
}

/// "Add to Watchlist" for a saved film link or a trailer.
public enum SavedTrailer {
    public struct Film: Equatable, Sendable {
        public var title: String
        public var year: Int?
        public init(title: String, year: Int?) {
            self.title = title
            self.year = year
        }
    }

    public enum Target: Equatable, Sendable {
        /// A TMDB, IMDb or Letterboxd page: Movies takes the link.
        case link(URL)
        /// A trailer: search Movies for the film.
        case search(Film)
    }

    public static func watchlistTarget(_ item: SavedItem) -> Target? {
        if let url = item.link {
            switch ShareLink.classify(url) {
            case .tmdbMovie, .imdb, .letterboxd: return .link(url)
            default: break
            }
        }
        guard item.kind == .youtube || item.kind == .video || item.kind == .article else { return nil }
        return film(fromTitle: item.title).map(Target.search)
    }

    private static let marker = #"(?i)\b(official\s+)?(main\s+|final\s+|teaser\s+|international\s+|new\s+)?(trailer|teaser)(\s+ufficiale)?(\s*#?\d+)?\b"#

    /// The film a trailer's title names: "Oppenheimer (2023) - Official Trailer - Universal Pictures" → Oppenheimer, 2023.
    public static func film(fromTitle raw: String) -> Film? {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.range(of: marker, options: .regularExpression) != nil else { return nil }
        // the pieces between separators; the film is the first piece that is not the trailer label
        let separators = CharacterSet(charactersIn: "|–—")
        var pieces = title.components(separatedBy: separators).flatMap { $0.components(separatedBy: " - ") }
        pieces = pieces.flatMap { $0.components(separatedBy: ": ").count > 1 && $0.range(of: marker, options: .regularExpression) != nil
            ? $0.components(separatedBy: ": ") : [$0] }
        var year: Int?
        for piece in pieces {
            var p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.isEmpty { continue }
            if let r = p.range(of: #"\((19|20)\d{2}\)"#, options: .regularExpression) {
                year = Int(p[r].dropFirst().dropLast())
                p.removeSubrange(r)
            }
            let withoutLabel = p.replacingOccurrences(of: marker, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\b(hd|4k|uhd)\b"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-,")))
            if !withoutLabel.isEmpty { return Film(title: withoutLabel, year: year) }
        }
        return nil
    }
}
