import Foundation

// The music widgets' data (Quick Play, Playlists, Jump back in, Your Mixes, Listening stats and the controls): the
// sidecar's `musicShelf`, written by the app from Spotifrog's library (`WidgetMusicShelfSource` in the app), read by
// the widget extension. Covers go through the widgets' image pipeline (`WidgetImageJob`): the widgets never fetch.
//
// What a widget plays is a source token (`WidgetMusicSource`): the play buttons hand it to the app's audio playback
// intent; the album tiles to an App Intent that opens the app (an album's tracks need a YouTube page first). A
// `nowfrog://open/music/<token>` link only navigates to that page: a web page or another app can open it, so it never
// plays. Autoplay is limited to what is on the shelf (`WidgetMusicShelf.allowsAutoplay`).

// MARK: - Sources

/// What a music widget starts, as the token its button or link carries.
public enum WidgetMusicSource: Equatable, Hashable, Sendable {
    /// Liked Songs, shuffled.
    case liked
    /// A playlist of the library (its row id).
    case playlist(Int64)
    /// An album (YouTube Music browse id).
    case album(String)
    /// A generated playlist: the Weekly Discoveries (`weekly`) or a Daily Mix (`daily:1`…).
    case mix(String)
    /// The playlist played last, resolved by the app when tapped.
    case lastPlaylist

    public init?(token: String) {
        switch token {
        case "liked": self = .liked
        case "last-playlist": self = .lastPlaylist
        default:
            guard let colon = token.firstIndex(of: ":") else { return nil }
            let kind = token[..<colon], rest = String(token[token.index(after: colon)...])
            guard !rest.isEmpty else { return nil }
            switch kind {
            case "playlist":
                guard let id = Int64(rest), id > 0, String(id) == rest else { return nil }
                self = .playlist(id)
            case "album":
                guard Self.isBrowseID(rest) else { return nil }
                self = .album(rest)
            case "mix":
                guard Self.isMixID(rest) else { return nil }
                self = .mix(rest)
            default: return nil
            }
        }
    }

    /// A YouTube Music browse id: letters, digits, `_` and `-`, at most 64.
    static func isBrowseID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }

    /// A generated playlist id: `weekly`, `daily:1`… (lower-case letters, digits and `:`, at most 32).
    static func isMixID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 32 && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == ":" }
    }

    /// The Music page it is (what a `nowfrog://open/music/<token>` link opens: navigation only, it never plays).
    public var route: MusicRoute? {
        switch self {
        case .liked: return .liked
        case .playlist(let id): return .playlist(id: id)
        case .album(let id): return .album(id: id, seed: nil)
        case .mix(let id): return .mix(id: id)
        case .lastPlaylist: return nil
        }
    }

    public var token: String {
        switch self {
        case .liked: return "liked"
        case .lastPlaylist: return "last-playlist"
        case .playlist(let id): return "playlist:\(id)"
        case .album(let id): return "album:\(id)"
        case .mix(let id): return "mix:\(id)"
        }
    }

    /// The tracks are on the phone (liked, playlists, the saved mixes): the app's audio playback intent starts them
    /// without opening nowfrog. An album needs its YouTube page first, so its tile opens the app (an App Intent, not
    /// a link) and plays there.
    public var playsWithoutOpening: Bool {
        if case .album = self { return false }
        return true
    }

    /// Liked Songs start shuffled; the rest from the top.
    public var shuffles: Bool { self == .liked }

    /// `nowfrog://open/music/<token>`: opens this source's page in Music (navigation only, never playback).
    public var link: String { ItemRoute(section: .music, id: token).string }

    public static let weekly = WidgetMusicSource.mix(Weekly.id)
}

// MARK: - Shelf

/// A playlist, an album, a mix or Liked Songs, as a widget shows it.
public struct WidgetMusicCollection: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case liked, playlist, album, mix
    }

    /// The source token (`WidgetMusicSource.token`).
    public var id: String
    public var kind: Kind
    public var title: String
    /// "24 songs", the album's artist, a mix's artists.
    public var subtitle: String
    /// The cover's file in the App Group (sidecar only).
    public var image: String?
    /// Where the cover comes from (an https URL), app side only: never written into the sidecar.
    public var artwork: String?
    /// Plays started from it in the last year.
    public var plays: Int
    public var lastPlayed: Date?
    public var link: String

    public init(id: String, kind: Kind, title: String, subtitle: String, image: String? = nil, artwork: String? = nil,
                plays: Int = 0, lastPlayed: Date? = nil, link: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.image = image
        self.artwork = artwork
        self.plays = plays
        self.lastPlayed = lastPlayed
        self.link = link
    }

    public var source: WidgetMusicSource? { WidgetMusicSource(token: id) }
}

/// Minutes listened today and this week (Monday on) and the week's top artist, as Spotifrog's stats count them.
public struct WidgetMusicStats: Codable, Equatable, Sendable {
    /// The start of the day `todayMinutes` is for.
    public var day: Date
    /// The Monday `weekMinutes` starts on.
    public var weekStart: Date
    public var todayMinutes: Double
    public var weekMinutes: Double
    public var topArtist: String?

    public init(day: Date, weekStart: Date, todayMinutes: Double, weekMinutes: Double, topArtist: String?) {
        self.day = day
        self.weekStart = weekStart
        self.todayMinutes = todayMinutes
        self.weekMinutes = weekMinutes
        self.topArtist = topArtist
    }

    /// 0 on a later day, until the app writes again.
    public func today(at date: Date, calendar: Calendar) -> Double {
        calendar.isDate(date, inSameDayAs: day) ? todayMinutes : 0
    }

    /// 0 once a new week has started.
    public func week(at date: Date, calendar: Calendar) -> Double {
        Self.weekStart(date, calendar: calendar) == weekStart ? weekMinutes : 0
    }

    public func topArtist(at date: Date, calendar: Calendar) -> String? {
        Self.weekStart(date, calendar: calendar) == weekStart ? topArtist : nil
    }

    /// Midnight starting the Monday of `date`'s week (Spotifrog's weeks start on Monday wherever the phone is).
    public static func weekStart(_ date: Date, calendar: Calendar) -> Date {
        var cal = calendar
        cal.firstWeekday = 2
        cal.minimumDaysInFirstWeek = 4
        return cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
    }
}

/// Everything the music widgets show besides what is playing.
public struct WidgetMusicShelf: Codable, Equatable, Sendable {
    public var liked: WidgetMusicCollection?
    /// The library's playlists, recently changed first (as Library lists them).
    public var playlists: [WidgetMusicCollection]
    /// Playlists, albums, mixes and Liked Songs played lately, newest first.
    public var recents: [WidgetMusicCollection]
    /// The Weekly Discoveries first, then the Daily Mixes.
    public var mixes: [WidgetMusicCollection]
    public var stats: WidgetMusicStats?

    public init(liked: WidgetMusicCollection? = nil, playlists: [WidgetMusicCollection] = [],
                recents: [WidgetMusicCollection] = [], mixes: [WidgetMusicCollection] = [], stats: WidgetMusicStats? = nil) {
        self.liked = liked
        self.playlists = playlists
        self.recents = recents
        self.mixes = mixes
        self.stats = stats
    }

    var all: [WidgetMusicCollection] { [liked].compactMap { $0 } + playlists + recents + mixes }

    public var imageNames: Set<String> { Set(all.compactMap(\.image)) }

    private enum CodingKeys: String, CodingKey { case liked, playlists, recents, mixes, stats }

    /// Tolerant of fields later versions add: a missing one reads as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        liked = try c.decodeIfPresent(WidgetMusicCollection.self, forKey: .liked)
        playlists = try c.decodeIfPresent([WidgetMusicCollection].self, forKey: .playlists) ?? []
        recents = try c.decodeIfPresent([WidgetMusicCollection].self, forKey: .recents) ?? []
        mixes = try c.decodeIfPresent([WidgetMusicCollection].self, forKey: .mixes) ?? []
        stats = try c.decodeIfPresent(WidgetMusicStats.self, forKey: .stats)
    }

    /// Each collection's artwork turned into an App Group picture (`image` gives its file name and queues the job),
    /// the source URLs left out: what goes into the sidecar.
    public func forWidget(_ image: (_ id: String, _ source: WidgetImageSource?) -> String?) -> WidgetMusicShelf {
        func map(_ c: WidgetMusicCollection) -> WidgetMusicCollection {
            var out = c
            out.image = image(c.id, c.artwork.flatMap { $0.isEmpty ? nil : WidgetImageSource.url($0) })
            out.artwork = nil
            return out
        }
        return WidgetMusicShelf(liked: liked.map(map), playlists: playlists.map(map), recents: recents.map(map),
                                mixes: mixes.map(map), stats: stats)
    }

    /// Whether a widget's tap may start `source`: Liked Songs and "the last playlist" always; a playlist or a mix
    /// only if it is on the shelf (the library's, the mixes or the recents); an album only if it was played lately.
    /// The app then loads it from the library, which checks it still exists.
    public func allowsAutoplay(_ source: WidgetMusicSource) -> Bool {
        switch source {
        case .liked, .lastPlaylist: return true
        case .playlist: return (playlists + recents).contains { $0.id == source.token }
        case .mix: return (mixes + recents).contains { $0.id == source.token }
        case .album: return recents.contains { $0.id == source.token }
        }
    }

    /// Only collections that open Music and whose token is one a widget can play.
    public static func sanitized(_ s: WidgetMusicShelf, allowed: (String) -> Bool) -> WidgetMusicShelf {
        func ok(_ c: WidgetMusicCollection) -> Bool { allowed(c.link) && c.source != nil }
        var out = s
        out.liked = s.liked.flatMap { ok($0) ? $0 : nil }
        out.playlists = s.playlists.filter(ok)
        out.recents = s.recents.filter(ok)
        out.mixes = s.mixes.filter(ok)
        return out
    }
}

// MARK: - Builder

/// Builds the shelf from what the library returned. Pure.
public enum WidgetMusicShelfBuilder {
    /// Plays started from one context (a playlist, an album…): the latest start and how many.
    public struct ContextPlay: Equatable, Sendable {
        /// `ContextType` raw value.
        public var type: String
        public var id: String?
        /// Milliseconds since 1970.
        public var last: Int64
        public var plays: Int

        public init(type: String, id: String?, last: Int64, plays: Int) {
            self.type = type
            self.id = id
            self.last = last
            self.plays = plays
        }

        /// The token of the source it played from; nil for contexts a widget cannot start (search, radio, …).
        public var token: String? {
            switch type {
            case ContextType.liked.rawValue: return WidgetMusicSource.liked.token
            case ContextType.playlist.rawValue: return id.flatMap(Int64.init).map { WidgetMusicSource.playlist($0).token }
            case ContextType.album.rawValue: return id.flatMap { $0.isEmpty ? nil : WidgetMusicSource.album($0).token }
            case ContextType.mix.rawValue: return id.flatMap { $0.isEmpty ? nil : WidgetMusicSource.mix($0).token }
            default: return nil
            }
        }
    }

    public struct AlbumInfo: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var artwork: String?

        public init(title: String, artist: String, artwork: String?) {
            self.title = title
            self.artist = artist
            self.artwork = artwork
        }
    }

    public struct Input: Sendable {
        public var now: Date
        public var likedTitle: String
        public var likedCount: Int
        public var likedArtwork: String?
        public var playlists: [PlaylistSummary]
        /// The saved Weekly Discoveries and Daily Mixes (no generation here).
        public var mixes: [GeneratedPlaylist]
        public var contextPlays: [ContextPlay]
        /// Album id → its name, artist and cover, for the albums among `contextPlays`.
        public var albums: [String: AlbumInfo]
        public var todayMinutes: Double
        public var weekMinutes: Double
        public var topArtist: String?

        public init(now: Date, likedTitle: String = "Liked Songs", likedCount: Int = 0, likedArtwork: String? = nil,
                    playlists: [PlaylistSummary] = [], mixes: [GeneratedPlaylist] = [], contextPlays: [ContextPlay] = [],
                    albums: [String: AlbumInfo] = [:], todayMinutes: Double = 0, weekMinutes: Double = 0,
                    topArtist: String? = nil) {
            self.now = now
            self.likedTitle = likedTitle
            self.likedCount = likedCount
            self.likedArtwork = likedArtwork
            self.playlists = playlists
            self.mixes = mixes
            self.contextPlays = contextPlays
            self.albums = albums
            self.todayMinutes = todayMinutes
            self.weekMinutes = weekMinutes
            self.topArtist = topArtist
        }
    }

    public static let maxPlaylists = 24
    public static let maxRecents = 8
    public static let maxMixes = 5

    public static func songs(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }

    /// The contexts a widget can start, newest first, each once (the latest of its plays wins), at most `limit`.
    public static func recents(_ plays: [ContextPlay], limit: Int = maxRecents) -> [ContextPlay] {
        var seen = Set<String>()
        var out: [ContextPlay] = []
        let sorted = plays.enumerated().sorted { a, b in
            a.element.last != b.element.last ? a.element.last > b.element.last : a.offset < b.offset
        }.map(\.element)
        for p in sorted {
            guard let token = p.token, seen.insert(token).inserted else { continue }
            out.append(p)
            if out.count == limit { break }
        }
        return out
    }

    public static func build(_ input: Input, calendar: Calendar, translator: SFTranslator) -> WidgetMusicShelf {
        // plays per token (the same token can come from several rows: summed, latest kept)
        var plays: [String: (n: Int, last: Int64)] = [:]
        for p in input.contextPlays {
            guard let t = p.token else { continue }
            let old = plays[t] ?? (0, 0)
            plays[t] = (old.n + p.plays, max(old.last, p.last))
        }
        func date(_ ms: Int64?) -> Date? { ms.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil } }
        func collection(_ source: WidgetMusicSource, _ kind: WidgetMusicCollection.Kind, title: String, subtitle: String,
                        artwork: String?) -> WidgetMusicCollection {
            let p = plays[source.token]
            return WidgetMusicCollection(id: source.token, kind: kind, title: title, subtitle: subtitle,
                                         artwork: artwork.flatMap { $0.isEmpty ? nil : $0 }, plays: p?.n ?? 0,
                                         lastPlayed: date(p?.last), link: source.link)
        }

        let liked = input.likedCount > 0
            ? collection(.liked, .liked, title: input.likedTitle, subtitle: songs(input.likedCount), artwork: input.likedArtwork)
            : nil
        let playlists = input.playlists.prefix(maxPlaylists).map { p in
            collection(.playlist(p.id), .playlist, title: p.name, subtitle: songs(p.trackCount), artwork: p.artworkUrls.first)
        }
        let mixes = input.mixes.filter { !$0.tracks.isEmpty }
            .sorted { a, b in (a.id == Weekly.id ? 0 : 1, a.id) < (b.id == Weekly.id ? 0 : 1, b.id) }
            .prefix(maxMixes)
            .map { m in
                collection(.mix(m.id), .mix, title: Home.generatedTitle(m, translator), subtitle: Home.generatedSubtitle(m, translator),
                           artwork: m.tracks.lazy.compactMap(\.artworkUrl).first { !$0.isEmpty })
            }

        // Jump back in: what the plays point at, if it is still there
        let byToken = Dictionary(([liked].compactMap { $0 } + playlists + mixes).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var jump: [WidgetMusicCollection] = []
        for p in recents(input.contextPlays, limit: input.contextPlays.count) {
            guard let token = p.token, let source = WidgetMusicSource(token: token) else { continue }
            if case .album(let id) = source {
                guard let a = input.albums[id] else { continue }
                jump.append(collection(source, .album, title: a.title, subtitle: a.artist, artwork: a.artwork))
            } else if let known = byToken[token] {
                jump.append(known)
            }
            if jump.count == maxRecents { break }
        }

        let day = calendar.startOfDay(for: input.now)
        let stats = WidgetMusicStats(day: day, weekStart: WidgetMusicStats.weekStart(input.now, calendar: calendar),
                                     todayMinutes: max(0, input.todayMinutes), weekMinutes: max(0, input.weekMinutes),
                                     topArtist: input.topArtist.flatMap { $0.isEmpty ? nil : $0 })
        return WidgetMusicShelf(liked: liked, playlists: Array(playlists), recents: jump, mixes: Array(mixes), stats: stats)
    }
}

// MARK: - Picks

/// What each music widget shows out of the shelf. Pure, used by the widget extension.
public enum WidgetMusicPicks {
    public enum Order: String, Sendable, CaseIterable {
        case mostPlayed, recent
    }

    /// Quick Play's configurable source.
    public enum QuickSource: String, Sendable, CaseIterable {
        case liked, lastPlaylist, weekly
    }

    /// The Playlists widget: the chosen ones first (in the order picked, those still in the library), then the rest
    /// of Liked Songs and the playlists by `order` until `limit`. Most played: by plays, then the latest play, then
    /// the library's order. Recent: by the latest play (never played last), then the library's order.
    public static func playlists(_ shelf: WidgetMusicShelf, chosen: [String] = [], order: Order,
                                 limit: Int) -> [WidgetMusicCollection] {
        let candidates = [shelf.liked].compactMap { $0 } + shelf.playlists
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [WidgetMusicCollection] = []
        var seen = Set<String>()
        for id in chosen {
            guard let c = byID[id], seen.insert(id).inserted else { continue }
            out.append(c)
        }
        let ranked = candidates.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            let lx = x.lastPlayed ?? .distantPast, ly = y.lastPlayed ?? .distantPast
            switch order {
            case .mostPlayed:
                if x.plays != y.plays { return x.plays > y.plays }
                if lx != ly { return lx > ly }
            case .recent:
                if lx != ly { return lx > ly }
            }
            return a.offset < b.offset
        }.map(\.element)
        for c in ranked where out.count < limit && seen.insert(c.id).inserted {
            out.append(c)
        }
        return Array(out.prefix(limit))
    }

    /// What Quick Play starts: Liked Songs; the playlist played last (else the first playlist); the Weekly
    /// Discoveries (else the first mix). Falls back to Liked Songs, which the app can always shuffle.
    public static func quickPlay(_ source: QuickSource, shelf: WidgetMusicShelf?, likedTitle: String = "Liked Songs") -> WidgetMusicCollection {
        let liked = shelf?.liked ?? WidgetMusicCollection(id: WidgetMusicSource.liked.token, kind: .liked, title: likedTitle,
                                                          subtitle: "Shuffle", link: WidgetMusicSource.liked.link)
        guard let shelf else { return liked }
        switch source {
        case .liked:
            return liked
        case .lastPlaylist:
            return shelf.recents.first { $0.kind == .playlist } ?? shelf.playlists.first ?? liked
        case .weekly:
            return shelf.mixes.first { $0.id == WidgetMusicSource.weekly.token } ?? shelf.mixes.first ?? liked
        }
    }

    /// Jump back in: the recents, Liked Songs left out when there is enough else to show.
    public static func jumpBackIn(_ shelf: WidgetMusicShelf, limit: Int) -> [WidgetMusicCollection] {
        let others = shelf.recents.filter { $0.kind != .liked }
        let list = others.count >= limit ? others : shelf.recents
        return Array(list.prefix(limit))
    }
}

// MARK: - Wording

public enum WidgetMusicText {
    /// "0 min", "42 min", "1 h 5 min", "12 h" (whole minutes, rounded down).
    public static func minutes(_ m: Double) -> String {
        let total = max(0, Int(m.isFinite ? m.rounded(.down) : 0))
        let h = total / 60, min = total % 60
        if h == 0 { return "\(min) min" }
        return min == 0 ? "\(h) h" : "\(h) h \(min) min"
    }

    /// "42m", "1h 5m", "12h": where space is short.
    public static func compactMinutes(_ m: Double) -> String {
        let total = max(0, Int(m.isFinite ? m.rounded(.down) : 0))
        let h = total / 60, min = total % 60
        if h == 0 { return "\(min)m" }
        return min == 0 ? "\(h)h" : "\(h)h \(min)m"
    }

    /// "3:07", "1:02:03".
    public static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// 0…1 of the track played; 0 without a known length.
    public static func fraction(elapsed: Double?, duration: Double?) -> Double {
        guard let e = elapsed, let d = duration, d > 0, e.isFinite else { return 0 }
        return min(1, max(0, e / d))
    }

    /// "♪ Title — Artist" for the Lock Screen's one line, then shorter ones (the first that fits is drawn).
    public static func inline(title: String, artist: String) -> [String] {
        let a = artist.trimmingCharacters(in: .whitespaces)
        var out: [String] = []
        if !a.isEmpty {
            out.append("♪ \(title) — \(a)")
            if let first = a.components(separatedBy: ", ").first, first != a { out.append("♪ \(title) — \(first)") }
        }
        out.append("♪ \(title)")
        return out
    }
}
