import Foundation

/// Catalog search results (SF `SearchResults`, types.ts): first page of each category.
public struct SearchResults: Decodable, Hashable, Sendable {
    public var songs: [Track]
    public var albums: [AlbumSummary]
    public var artists: [ArtistSummary]
    public var playlists: [RemotePlaylistSummary]

    public init(songs: [Track], albums: [AlbumSummary], artists: [ArtistSummary], playlists: [RemotePlaylistSummary]) {
        self.songs = songs; self.albums = albums; self.artists = artists; self.playlists = playlists
    }

    public static let empty = SearchResults(songs: [], albums: [], artists: [], playlists: [])

    /// Category of a filtered search (SF `SearchKind`).
    public enum Kind: String, CaseIterable, Sendable { case songs, albums, artists, playlists }

    public func count(_ kind: Kind) -> Int {
        switch kind {
        case .songs: songs.count
        case .albums: albums.count
        case .artists: artists.count
        case .playlists: playlists.count
        }
    }

    /// Items of one category, typed.
    public enum Items: Equatable, Sendable {
        case songs([Track]), albums([AlbumSummary]), artists([ArtistSummary]), playlists([RemotePlaylistSummary])
    }

    /// Next page of a category (SF `SearchPage`): new items (may repeat ids) and whether there are more.
    public struct Page: Decodable, Sendable {
        public var items: Items
        public var hasMore: Bool
        private enum K: String, CodingKey { case items, hasMore }
        public init(items: Items, hasMore: Bool) { self.items = items; self.hasMore = hasMore }

        /// Decodes `{items, hasMore}` for a known category.
        public static func decode(_ data: Data, kind: Kind) throws -> Page {
            let d = JSONDecoder()
            switch kind {
            case .songs: let p = try d.decode(Raw<Track>.self, from: data); return Page(items: .songs(p.items), hasMore: p.hasMore)
            case .albums: let p = try d.decode(Raw<AlbumSummary>.self, from: data); return Page(items: .albums(p.items), hasMore: p.hasMore)
            case .artists: let p = try d.decode(Raw<ArtistSummary>.self, from: data); return Page(items: .artists(p.items), hasMore: p.hasMore)
            case .playlists: let p = try d.decode(Raw<RemotePlaylistSummary>.self, from: data); return Page(items: .playlists(p.items), hasMore: p.hasMore)
            }
        }

        /// Without a known category the items are guessed from their shape (name → artist, year/artists → album…).
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            hasMore = try c.decode(Bool.self, forKey: .hasMore)
            if let v = try? c.decode([Track].self, forKey: .items), v.allSatisfy({ !$0.artists.isEmpty || $0.durationSec > 0 }), !v.isEmpty {
                items = .songs(v)
            } else if let v = try? c.decode([ArtistSummary].self, forKey: .items) {
                items = .artists(v)
            } else if let v = try? c.decode([AlbumSummary].self, forKey: .items) {
                items = .albums(v)
            } else {
                items = .playlists(try c.decode([RemotePlaylistSummary].self, forKey: .items))
            }
        }

        private struct Raw<T: Decodable>: Decodable { let items: [T]; let hasMore: Bool }
    }

    /// The results with a page appended to its category, without repeated ids.
    public func adding(_ items: Items) -> SearchResults {
        var r = self
        switch items {
        case .songs(let v): r.songs = SearchMerge.appendUnique(songs, v, id: \.id)
        case .albums(let v): r.albums = SearchMerge.appendUnique(albums, v, id: \.id)
        case .artists(let v): r.artists = SearchMerge.appendUnique(artists, v, id: \.id)
        case .playlists(let v): r.playlists = SearchMerge.appendUnique(playlists, v, id: \.id)
        }
        return r
    }
}

/// SF `core/search/normalize.ts`.
public enum SearchQuery {
    /// Query ready for the network: edges trimmed, inner whitespace (tabs, newlines too) reduced to one space. Accents
    /// and case kept. nil when nothing is left: no request to make.
    public static func normalize(_ raw: String) -> String? {
        let q = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return q.isEmpty ? nil : q
    }
}

/// SF `core/search/recent.ts`.
public enum RecentSearches {
    public static let max = 10

    /// The list after a new search: most recent first, no duplicates (case-insensitive: the form just typed stays), at
    /// most `max`. Empty queries are ignored.
    public static func add(_ list: [String], _ raw: String) -> [String] {
        guard let q = SearchQuery.normalize(raw) else { return list }
        let key = q.lowercased()
        return Array(([q] + list.filter { $0.lowercased() != key }).prefix(max))
    }
}

/// SF `core/search/merge.ts`.
public enum SearchMerge {
    /// Appends `more` to `list`, skipping ids already there (later pages can repeat some).
    public static func appendUnique<T>(_ list: [T], _ more: [T], id: KeyPath<T, String>) -> [T] {
        var seen = Set(list.map { $0[keyPath: id] })
        var out = list
        for x in more where seen.insert(x[keyPath: id]).inserted { out.append(x) }
        return out
    }
}

/// Recent results in memory (SF `state/search.ts` cache): query → results with the pages loaded so far, the last 30.
/// Going back by deleting letters or repeating a recent search makes no request; pages stay aligned with where the
/// source got to (searchMore continues from there).
public struct SearchCache: Sendable {
    public static let size = 30
    private struct Entry: Sendable {
        var results: SearchResults
        /// Whether the source may have more pages per category (only known by asking).
        var hasMore: Set<SearchResults.Kind>
    }
    private var entries: [(query: String, entry: Entry)] = []

    public init() {}

    /// The cached results of `query`, moving it to the newest place.
    public mutating func results(_ query: String) -> SearchResults? {
        guard let i = entries.firstIndex(where: { $0.query == query }) else { return nil }
        let e = entries.remove(at: i)
        entries.append(e)
        return e.entry.results
    }

    /// A first page just arrived: every category may have more.
    public mutating func remember(_ query: String, _ results: SearchResults) {
        put(query, Entry(results: results, hasMore: Set(SearchResults.Kind.allCases)))
    }

    /// Whether another page of `kind` can be asked for `query` (cached, more expected, not empty).
    public func canLoadMore(_ query: String, _ kind: SearchResults.Kind) -> Bool {
        guard let e = entries.first(where: { $0.query == query })?.entry else { return false }
        return e.hasMore.contains(kind) && e.results.count(kind) > 0
    }

    /// Adds a page of `kind`; returns the updated results (nil if the query is no longer cached).
    @discardableResult
    public mutating func addPage(_ query: String, _ kind: SearchResults.Kind, _ page: SearchResults.Items, hasMore: Bool) -> SearchResults? {
        guard var e = entries.first(where: { $0.query == query })?.entry else { return nil }
        e.results = e.results.adding(page)
        if hasMore { e.hasMore.insert(kind) } else { e.hasMore.remove(kind) }
        put(query, e)
        return e.results
    }

    /// Same as `addPage` with a page shaped like the first results (tests, and pages already split by category).
    @discardableResult
    public mutating func addPage(_ query: String, _ kind: SearchResults.Kind, _ page: SearchResults, hasMore: Bool) -> SearchResults? {
        let items: SearchResults.Items = switch kind {
        case .songs: .songs(page.songs)
        case .albums: .albums(page.albums)
        case .artists: .artists(page.artists)
        case .playlists: .playlists(page.playlists)
        }
        return addPage(query, kind, items, hasMore: hasMore)
    }

    private mutating func put(_ query: String, _ entry: Entry) {
        entries.removeAll { $0.query == query }
        entries.append((query, entry))
        if entries.count > Self.size { entries.removeFirst() }
    }
}

/// What the Library search looks in (SF `LibraryIndex`): read once from the Library.
public struct LibraryIndex: Sendable {
    public var songs: [Track]
    public var albums: [AlbumSummary]
    public var artists: [ArtistSummary]
    public var playlists: [PlaylistSummary]
    public init(songs: [Track], albums: [AlbumSummary], artists: [ArtistSummary], playlists: [PlaylistSummary]) {
        self.songs = songs; self.albums = albums; self.artists = artists; self.playlists = playlists
    }
}

/// SF `core/search/librarySearch.ts`: Search › Library, offline, among the user's songs (liked, in playlists,
/// downloaded), saved albums, followed artists and playlists. Every word must appear (any order, any field); first the
/// items whose title starts with the query, then those with a word starting with the first word, then the rest; ties
/// keep the Library order.
public enum LibrarySearch {
    public struct Results: Sendable {
        public var songs: [Track]
        public var albums: [AlbumSummary]
        public var artists: [ArtistSummary]
        public var playlists: [PlaylistSummary]
        public var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
    }

    /// Comparison text: lowercase, no accents, punctuation as space, single spaces.
    public static func fold(_ s: String) -> String {
        let plain = s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }
        let lower = String(String.UnicodeScalarView(plain)).lowercased()
        var out = "", gap = false
        for ch in lower {
            if ch.isLetter || ch.isNumber {
                if gap && !out.isEmpty { out.append(" ") }
                gap = false
                out.append(ch)
            } else {
                gap = true
            }
        }
        return out
    }

    public static func search(_ index: LibraryIndex, _ query: String) -> Results {
        let f = fold(query)
        let words = f.isEmpty ? [] : f.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Results(songs: [], albums: [], artists: [], playlists: []) }
        return Results(
            songs: pick(index.songs, words) { ($0.title, $0.artists + [$0.album]) },
            albums: pick(index.albums, words) { ($0.title, $0.artists) },
            artists: pick(index.artists, words) { ($0.name, []) },
            playlists: pick(index.playlists, words) { ($0.name, []) })
    }

    /// Rank (0 best) or -1 when it does not match.
    private static func rank(_ words: [String], _ name: String, _ other: [String?]) -> Int {
        let n = fold(name)
        let all = ([n] + other.map { $0.map(fold) ?? "" }).joined(separator: " ")
        for w in words where !all.contains(w) { return -1 }
        if n.hasPrefix(words.joined(separator: " ")) { return 0 }
        if " \(n)".contains(" \(words[0])") { return 1 }
        return 2
    }

    private static func pick<T>(_ items: [T], _ words: [String], _ fields: (T) -> (String, [String?])) -> [T] {
        var ranked: [(item: T, r: Int, i: Int)] = []
        for (i, item) in items.enumerated() {
            let (name, other) = fields(item)
            let r = rank(words, name, other)
            if r >= 0 { ranked.append((item, r, i)) }
        }
        ranked.sort { $0.r != $1.r ? $0.r < $1.r : $0.i < $1.i }
        return ranked.map(\.item)
    }
}
