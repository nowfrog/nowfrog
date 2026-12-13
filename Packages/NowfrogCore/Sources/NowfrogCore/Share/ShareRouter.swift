import Foundation

/// Where "Send to nowfrog" can put a shared item. The Journal is never one of them (it is a private diary:
/// nothing arrives there from outside).
public enum ShareDestination: String, CaseIterable, Codable, Sendable {
    case smileAI = "smileai"
    case exploreIT = "exploreit"
    case voiceMemos
    case books
    case rss
    case movies
    case tvShows
    case socialQueue = "social"
    case shop
    case finance
    case reminders
    /// Library › Saved: the page, video or post kept on the phone.
    case saved
    /// HalfFrog: a file becomes a game's save, a photo a screenshot or the cover (the game is picked in the sheet).
    case games
    /// A note's attachment (a new note, or one picked in the sheet; locked notes are never offered).
    case notes
    /// A photo becomes a new Wardrobe item (or the new photo of one picked in the sheet).
    case wardrobe

    public var title: String {
        switch self {
        case .smileAI: return "SmileAI"
        case .exploreIT: return "ExploreIT"
        case .voiceMemos: return "Voice Memos"
        case .books: return "Books"
        case .rss: return "RSS"
        case .movies: return "Movies"
        case .tvShows: return "TV Shows"
        case .socialQueue: return "Social Queue"
        case .shop: return "Shop"
        case .finance: return "Finance"
        case .reminders: return "Reminders"
        case .saved: return "Saved"
        case .games: return "Games"
        case .notes: return "Notes"
        case .wardrobe: return "Wardrobe"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .smileAI: return "sparkles"
        case .exploreIT: return "photo.stack"
        case .voiceMemos: return "waveform"
        case .books: return "books.vertical"
        case .rss: return "dot.radiowaves.up.forward"
        case .movies: return "film"
        case .tvShows: return "tv"
        case .socialQueue: return "text.bubble"
        case .shop: return "bag"
        case .finance: return "eurosign.circle"
        case .reminders: return "checklist"
        case .saved: return "bookmark"
        case .games: return "gamecontroller"
        case .notes: return "note.text"
        case .wardrobe: return "tshirt"
        }
    }

    public var section: AppSection {
        switch self {
        case .smileAI: return .smileai
        case .exploreIT: return .exploreit
        case .voiceMemos: return .voiceMemos
        case .books: return .books
        case .rss: return .rss
        case .movies: return .movies
        case .tvShows: return .tvShows
        case .socialQueue: return .social
        case .shop: return .shop
        case .finance: return .finance
        case .reminders: return .reminders
        case .saved: return .saved
        case .games: return .games
        case .notes: return .notes
        case .wardrobe: return .wardrobe
        }
    }
}

/// What a shared thing is, decided from its file name first (exact), then from its type identifiers.
public enum ShareItemKind: String, Codable, Sendable, CaseIterable {
    case image, video, audio, pdf, epub, csv, ofx, url, text, other
    /// An emulator or console save (`.sav`, `.srm`, `.state`…): HalfFrog's save file.
    case gameSave
    /// An OPML list of feeds (RSS import).
    case opml

    /// Save-file extensions of the common emulators (RetroArch, Delta, mGBA, Dolphin, PCSX2, DeSmuME…).
    static let gameSaveExtensions: [String] = {
        var out = ["sav", "srm", "state", "dsv", "sps", "mcr", "mcd", "mc2", "gci", "eep", "sra", "fla", "mpk",
                   "duc", "psv", "vmp", "ps2", "sl2"]
        for n in 0...9 { out.append("st\(n)"); out.append("ss\(n)") }
        return out
    }()

    private static let byExtension: [String: ShareItemKind] = {
        var m: [String: ShareItemKind] = [:]
        for e in ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "dng", "avif"] { m[e] = .image }
        for e in ["mov", "mp4", "m4v", "3gp", "avi", "mkv", "webm"] { m[e] = .video }
        for e in ["m4a", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac", "ogg", "opus", "amr"] { m[e] = .audio }
        m["pdf"] = .pdf
        m["epub"] = .epub
        for e in ["csv", "tsv"] { m[e] = .csv }
        m["opml"] = .opml
        for e in gameSaveExtensions { m[e] = .gameSave }
        for e in ["ofx", "qfx"] { m[e] = .ofx }
        for e in ["txt", "text", "md"] { m[e] = .text }
        for e in ["webloc", "url"] { m[e] = .url }
        return m
    }()

    /// The most specific identifiers first; anything conforming to `public.image` etc. should be passed along too.
    private static let byType: [(String, ShareItemKind)] = [
        ("com.adobe.pdf", .pdf),
        ("org.idpf.epub-container", .epub),
        ("org.idpf.epub-folder", .epub),
        ("public.comma-separated-values-text", .csv),
        ("public.csv", .csv),
        ("public.tab-separated-values-text", .csv),
        ("org.opml.opml", .opml),
        ("public.opml", .opml),
        ("com.intuit.ofx", .ofx),
        ("com.intuit.qfx", .ofx),
        ("public.ofx", .ofx),
        ("public.movie", .video),
        ("public.video", .video),
        ("com.apple.quicktime-movie", .video),
        ("public.mpeg-4", .video),
        ("public.audio", .audio),
        ("public.mp3", .audio),
        ("com.apple.m4a-audio", .audio),
        ("public.mpeg-4-audio", .audio),
        ("com.microsoft.waveform-audio", .audio),
        ("public.aiff-audio", .audio),
        ("public.image", .image),
        ("public.jpeg", .image),
        ("public.png", .image),
        ("public.heic", .image),
        ("public.heif", .image),
        ("com.compuserve.gif", .image),
        ("public.url", .url),
        ("public.plain-text", .text),
        ("public.utf8-plain-text", .text),
        ("public.text", .text),
    ]

    public static func classify(typeIdentifiers: [String], filename: String?) -> ShareItemKind {
        if let name = filename {
            let ext = (name as NSString).pathExtension.lowercased()
            if let k = byExtension[ext] { return k }
        }
        let ids = Set(typeIdentifiers.map { $0.lowercased() })
        let isFileURL = ids.contains("public.file-url")
        for (id, kind) in byType where ids.contains(id) {
            // a file URL also says public.url: its file type decides
            if kind == .url && isFileURL { continue }
            return kind
        }
        return .other
    }
}

/// A web link as nowfrog's sections understand it.
public enum ShareLink: Equatable, Sendable {
    case tmdbMovie(Int)
    /// `query` is the title from the address (`1399-game-of-thrones` → "game of thrones"), to find the show on TVMaze.
    case tmdbTV(id: Int, query: String)
    case imdb(String)
    /// The film's TMDB id is in the page (or behind a boxd.it short link).
    case letterboxd
    case tvmaze(Int)
    case feed
    /// A Vinted, Wallapop or eBay listing (what FrogShop recognises).
    case shopListing
    case web

    public static func classify(_ url: URL) -> ShareLink {
        let host = (url.host ?? "").lowercased()
        let path = url.path
        let parts = path.split(separator: "/").map(String.init)
        func number(after key: String) -> (Int, String)? {
            guard let i = parts.firstIndex(of: key), i + 1 < parts.count else { return nil }
            let seg = parts[i + 1]
            let digits = seg.prefix { $0.isASCII && $0.isNumber }
            guard let n = Int(digits) else { return nil }
            let rest = seg.dropFirst(digits.count).drop { $0 == "-" }
            return (n, rest.replacingOccurrences(of: "-", with: " "))
        }
        if host.hasSuffix("themoviedb.org") {
            if let (id, _) = number(after: "movie") { return .tmdbMovie(id) }
            if let (id, slug) = number(after: "tv") { return .tmdbTV(id: id, query: slug) }
        }
        if host.hasSuffix("imdb.com"), let r = path.range(of: #"tt\d+"#, options: .regularExpression) {
            return .imdb(String(path[r]))
        }
        if host.hasSuffix("letterboxd.com"), parts.contains("film") { return .letterboxd }
        if host == "boxd.it" { return .letterboxd }
        if host.hasSuffix("tvmaze.com"), let (id, _) = number(after: "shows") { return .tvmaze(id) }
        if isFeed(url, host: host, parts: parts) { return .feed }
        if (try? ShopLinkParser.parse(url.absoluteString)) != nil { return .shopListing }
        return .web
    }

    private static func isFeed(_ url: URL, host: String, parts: [String]) -> Bool {
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "feed" || scheme == "feeds" { return true }
        if host.hasPrefix("feeds.") || host.hasPrefix("feed.") { return true }
        if let last = parts.last?.lowercased() {
            if ["feed", "feeds", "rss", "atom", "rss2"].contains(last) { return true }
            for ext in [".rss", ".xml", ".atom", ".rdf"] where last.hasSuffix(ext) { return true }
        }
        let query = (url.query ?? "").lowercased()
        if query.contains("feed=rss") || query.contains("feed=atom") || query.contains("format=rss") { return true }
        return false
    }
}

/// One shared thing, as the router sees it.
public enum ShareItem: Equatable, Sendable {
    case file(kind: ShareItemKind, filename: String)
    case link(URL, title: String?)
    case text(String)

    /// Text that is nothing but a web address is a link.
    public var normalized: ShareItem {
        guard case .text(let raw) = self else { return self }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: { $0.isWhitespace }), let url = URL(string: t),
              let scheme = url.scheme?.lowercased(), ["http", "https", "feed"].contains(scheme), url.host != nil else { return self }
        return .link(url, title: nil)
    }
}

public struct ShareRoute: Equatable, Sendable {
    /// Preselected; nil when nowfrog takes nothing of this kind.
    public var guess: ShareDestination?
    /// Every destination that accepts the item, the guess first.
    public var options: [ShareDestination]
    /// The guess is a coin toss: the share sheet points the owner at the chips.
    public var needsChoice: Bool

    public init(guess: ShareDestination?, options: [ShareDestination], needsChoice: Bool) {
        self.guess = guess
        self.options = options
        self.needsChoice = needsChoice
    }

    static func only(_ d: ShareDestination, _ more: [ShareDestination] = [], choose: Bool = false) -> ShareRoute {
        ShareRoute(guess: d, options: [d] + more, needsChoice: choose)
    }

    static let none = ShareRoute(guess: nil, options: [], needsChoice: false)
}

/// Decides where each shared item goes. Used by the share extension (to preselect a chip), by the Shortcuts
/// action and by the app when it picks the items up.
public enum ShareRouter {
    public static func route(_ raw: ShareItem) -> ShareRoute {
        switch raw.normalized {
        case .file(let kind, _):
            switch kind {
            // Every file can be kept in Saved, attached to a note or be a game's save (emulator saves have any extension).
            case .image:
                return .only(.smileAI, [.exploreIT, .saved, .socialQueue, .games, .notes, .wardrobe, .shop, .books, .movies, .tvShows])
            case .video: return .only(.smileAI, [.saved, .socialQueue, .notes, .games])
            case .audio: return .only(.voiceMemos, [.saved, .notes, .games])
            case .pdf: return .only(.books, [.saved, .notes, .games])
            case .epub: return .only(.books, [.saved, .notes, .games])
            case .csv, .ofx: return .only(.finance, [.saved, .notes, .games])
            case .opml: return .only(.rss, [.saved, .notes, .games])
            case .gameSave: return .only(.games, [.saved, .notes])
            case .other: return .only(.saved, [.games, .notes])
            case .url, .text: return .none
            }
        case .link(let url, _):
            switch ShareLink.classify(url) {
            // A link nowfrog has a section for keeps it; anything else is kept in Saved (Pocket-like).
            case .feed: return .only(.rss, [.saved, .socialQueue, .reminders])
            case .tmdbMovie, .letterboxd: return .only(.movies, [.saved, .socialQueue, .reminders])
            case .tmdbTV, .tvmaze: return .only(.tvShows, [.saved, .socialQueue, .reminders])
            case .imdb: return .only(.movies, [.tvShows, .saved, .socialQueue, .reminders], choose: true)
            case .shopListing: return .only(.shop, [.saved, .socialQueue, .reminders])
            case .web: return .only(.saved, [.socialQueue, .rss, .reminders])
            }
        case .text(let text):
            return ShareText.looksLikeReminder(text)
                ? .only(.reminders, [.socialQueue], choose: true)
                : .only(.socialQueue, [.reminders], choose: true)
        }
    }

    /// The forced destination when the item accepts it, otherwise the one remembered for its kind (see `ShareMemory`),
    /// otherwise the guess.
    public static func destination(for item: ShareItem, forced: ShareDestination?,
                                   remembered: [ShareItemKind: ShareDestination] = [:]) -> ShareDestination? {
        let r = route(item)
        if let forced, r.options.contains(forced) { return forced }
        guard case .file(let kind, _) = item.normalized else { return r.guess }
        return ShareMemory.preferred(r, kind: kind, remembered: remembered)
    }
}

public enum ShareText {
    /// A short single line without hashtags reads like a to-do; anything longer like a post.
    public static func looksLikeReminder(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 80, !t.contains("\n"), !t.contains("#") else { return false }
        return !t.contains("http://") && !t.contains("https://")
    }

    /// The first line (at most 200 characters) is the title, the rest the notes.
    public static func reminder(_ raw: String) -> (title: String, notes: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = t.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let first = lines.first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let rest = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (String(first.prefix(200)), rest)
    }
}
