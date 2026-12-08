import Foundation

// Types of `SF/src/core/music/types.ts` and `SF/src/core/library/library.ts` used by the discovery.

/// SF `ArtistOptions`: `topTrackDurations` false skips the extra request for the top tracks' durations.
public struct ArtistOptions: Equatable, Hashable, Sendable {
    public var topTrackDurations: Bool?
    public init(topTrackDurations: Bool? = nil) { self.topTrackDurations = topTrackDurations }
}

/// SF `getCharts` country: Italy or worldwide.
public enum ChartCountry: String, Sendable, Hashable, CaseIterable { case IT, ZZ }

public struct Charts: Equatable, Sendable, Decodable {
    public var playlists: [RemotePlaylistSummary]
    public var topArtists: [ArtistSummary]
    public init(playlists: [RemotePlaylistSummary] = [], topArtists: [ArtistSummary] = []) {
        self.playlists = playlists; self.topArtists = topArtists
    }
    private enum K: String, CodingKey { case playlists, topArtists }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        playlists = try c.decodeIfPresent([RemotePlaylistSummary].self, forKey: .playlists) ?? []
        topArtists = try c.decodeIfPresent([ArtistSummary].self, forKey: .topArtists) ?? []
    }
}

public enum MoodGroup: String, Codable, Sendable, Hashable { case mood, genre }

/// A mood or genre of "Moods & genres"; `params` opens its page (getMoodPlaylists). English title.
public struct MoodCategory: Equatable, Sendable, Hashable, Decodable {
    public var title: String
    public var params: String
    public var group: MoodGroup
    public init(title: String, params: String, group: MoodGroup) { self.title = title; self.params = params; self.group = group }
}

public struct MoodShelf: Equatable, Sendable, Decodable {
    public var title: String
    public var playlists: [RemotePlaylistSummary]
    public init(title: String, playlists: [RemotePlaylistSummary]) { self.title = title; self.playlists = playlists }
}

extension ArtistDetail {
    public init(id: String, name: String, artworkUrl: String? = nil, topTracks: [Track] = [], albums: [AlbumSummary] = [],
                singles: [AlbumSummary] = [], similar: [ArtistSummary] = [], albumsMore: String? = nil, singlesMore: String? = nil) {
        self.id = id; self.name = name; self.artworkUrl = artworkUrl; self.topTracks = topTracks; self.albums = albums
        self.singles = singles; self.similar = similar; self.albumsMore = albumsMore; self.singlesMore = singlesMore
    }
}

extension RemotePlaylistDetail {
    public init(summary: RemotePlaylistSummary, tracks: [Track]) { self.summary = summary; self.tracks = tracks }
}

/// SF `ArtistPlays`: an artist with its counted plays in a period; `artistId` missing when the tracks have none.
public struct ArtistPlays: Equatable, Sendable, Hashable {
    public var artistId: String?
    public var name: String
    public var plays: Int
    public init(artistId: String? = nil, name: String, plays: Int) { self.artistId = artistId; self.name = name; self.plays = plays }
}

/// SF `Dislike` ("Suggest less"): `artistKey` = artist_id or the first artist lowercased; `artistName` = the saved
/// track's first artist lowercased (absent without artists).
public struct Dislike: Equatable, Sendable, Hashable {
    public var trackId: String
    public var artistKey: String
    public var artistName: String?
    public init(trackId: String, artistKey: String, artistName: String? = nil) {
        self.trackId = trackId; self.artistKey = artistKey; self.artistName = artistName
    }
}

/// SF `GeneratedPlaylist` (Weekly Discoveries, Daily Mixes).
public struct GeneratedPlaylist: Equatable, Sendable, Codable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var periodKey: String
    public var tracks: [Track]
    public var generatedAt: Int64
    public init(id: String, title: String, subtitle: String, periodKey: String, tracks: [Track], generatedAt: Int64) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.periodKey = periodKey; self.tracks = tracks
        self.generatedAt = generatedAt
    }
}

/// SF `RemoteImageKind`: artist photo (key: id) or mood/genre cover (key: params).
public enum RemoteImageKind: String, Sendable, Hashable { case artist, mood }

/// SF `CachedRemoteImage`: `url` nil = YouTube has none.
public struct CachedRemoteImage: Equatable, Sendable {
    public var url: String?
    public var fetchedAt: Int64
    public init(url: String? = nil, fetchedAt: Int64) { self.url = url; self.fetchedAt = fetchedAt }
}

/// Setting keys of `library.ts` read by the discovery.
public enum DiscoverySettings {
    public static let familiarity = "discovery.familiarity"
    public static let autoplay = "discovery.autoplay"
    public static let onboardingDone = "onboarding.done"
}

// MARK: - sources

/// SF `Pick<MusicSource, 'getTrackDurations'>`.
@DiscoveryActor
public protocol TrackDurationSource: Sendable {
    /// SF `getTrackDurations`: seconds by id; ids unknown or at 0 are missing.
    func getTrackDurations(_ ids: [String]) async throws -> [String: Int]
}

/// SF `DiscoverySource` (pools.ts): the part of `MusicSource` the discovery uses. Isolated to DiscoveryActor so calls
/// reach the implementation in the order they were made; an implementation over the JS bundle just awaits the bridge.
@DiscoveryActor
public protocol DiscoverySource: TrackDurationSource {
    /// SF `getRadio(seedTrackId, limit?)`.
    func getRadio(_ seedTrackId: String, limit: Int?) async throws -> [Track]
    /// SF `getArtist(artistId, opts?)`.
    func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail
    /// SF `getCharts(country)`.
    func getCharts(_ country: ChartCountry) async throws -> Charts
    /// SF `getPlaylist(id, limit?)`.
    func getPlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail
    /// SF `getMoodPlaylists(params)`.
    func getMoodPlaylists(_ params: String) async throws -> [MoodShelf]
}

/// SF `Pick<MusicSource, 'getNewReleases' | 'getArtist'>` (newReleases.ts).
@DiscoveryActor
public protocol NewReleasesSource: Sendable {
    /// SF `getNewReleases()`.
    func getNewReleases() async throws -> [AlbumSummary]
    func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail
}

/// SF `DiscoverySource & Pick<MusicSource, 'getNewReleases'>`: what `createDiscovery` needs.
@DiscoveryActor
public protocol DiscoveryFeed: DiscoverySource, NewReleasesSource {}

// MARK: - library

/// SF `DiscoveryLibrary` (stations.ts) and `GenerationDeps.library`: library reads of the discovery.
public protocol DiscoveryLibrary: Sendable {
    func dislikes() async throws -> [Dislike]
    func heardTrackIds() async throws -> Set<String>
    func topArtists(since: Int64, limit: Int) async throws -> [ArtistPlays]
    func topTracks(since: Int64, limit: Int) async throws -> [Track]
    func followedArtists() async throws -> [ArtistSummary]
    /// SF `getSetting`.
    func setting(_ key: String) async throws -> String?
    func saveMoodTitle(_ params: String, _ title: String) async throws
}

/// SF `GeneratedStore` / `GeneratedSetStore`. A class: running builds and failures are remembered per library object.
public protocol GeneratedStore: AnyObject, Sendable {
    /// SF `getGeneratedPlaylist`.
    func generatedPlaylist(_ id: String) async throws -> GeneratedPlaylist?
    func saveGeneratedPlaylist(_ p: GeneratedPlaylist) async throws
    func deleteGeneratedPlaylist(_ id: String) async throws
}

/// The library `createDiscovery` needs (SF `Library`).
public protocol DiscoveryStore: DiscoveryLibrary, GeneratedStore {
    func setSetting(_ key: String, _ value: String) async throws
}

/// SF `Pick<Library, 'remoteImages' | 'saveRemoteImage'>`.
public protocol RemoteImageStore: Sendable {
    func remoteImages(_ kind: RemoteImageKind, _ keys: [String]) async throws -> [String: CachedRemoteImage]
    func saveRemoteImage(_ kind: RemoteImageKind, _ key: String, _ url: String?) async throws
}

extension MusicLibrary: DiscoveryStore, RemoteImageStore {}

// MARK: - player

/// SF `QueueExtender` (player/controller.ts): the next batch of a radio or of autoplay. Throws when there is no
/// answer (network missing or too slow): the player retries.
public protocol QueueExtender: Sendable {
    func extend(_ q: PlayQueue) async throws -> QueueExtension
}

public struct QueueExtension: Equatable, Sendable {
    public var tracks: [Track]
    /// The tracks are marked as autoplay.
    public var autoplay: Bool
    public init(tracks: [Track], autoplay: Bool) { self.tracks = tracks; self.autoplay = autoplay }
}

// MARK: - text and i18n helpers (SF text.ts, music/moods.ts)

/// SF `joinParts`: the non-blank parts (trimmed) joined with `sep`, never a leading, trailing or doubled separator.
public func joinParts(_ parts: [String?], _ sep: String = " · ") -> String {
    parts.map { ($0 ?? "").jsTrimmed() }.filter { !$0.isEmpty }.joined(separator: sep)
}

extension SFTranslator {
    /// Language of this translator, from its locale (SF `getLanguage()`).
    public var language: SFLanguage { SFLanguage.resolve([locale]).language }
}

/// Italian names of YouTube Music's moods and genres (SF music/moods.ts).
private let moodTitles: [String: String] = [
    // Moods & moments
    "chill": "Relax",
    "christmas": "Natale",
    "commute": "In viaggio",
    "energize": "Energia",
    "feel good": "Buonumore",
    "focus": "Concentrazione",
    "party": "Festa",
    "romance": "Romantica",
    "sad": "Malinconia",
    "sleep": "Sonno",
    "workout": "Allenamento",
    // Genres
    "african": "Africana",
    "arabic": "Araba",
    "autumn": "Autunno",
    "bollywood & indian": "Bollywood e indiana",
    "christian & gospel": "Cristiana e gospel",
    "classical": "Classica",
    "country & americana": "Country e americana",
    "dance & electronic": "Dance ed elettronica",
    "decades": "Decenni",
    "family": "Per famiglie",
    "folk & acoustic": "Folk e acustica",
    "indie & alternative": "Indie e alternative",
    "latin": "Latina",
    "r&b & soul": "R&B e soul",
    "reggae & caribbean": "Reggae e caraibica",
    "soundtracks & musicals": "Colonne sonore e musical",
]

/// SF `moodTitle`: in Italian from the table (a title not in it stays), in English YouTube's title as it is.
public func moodTitle(_ title: String, _ language: SFLanguage) -> String {
    if language != .it { return title }
    return moodTitles[title.jsTrimmed().lowercased()] ?? title
}

// MARK: - JavaScript string helpers

extension Unicode.Scalar {
    /// JavaScript `\s` (WhiteSpace and LineTerminator).
    var isJSWhitespace: Bool {
        switch value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// JavaScript line terminators (what `.` does not match).
    var isJSLineTerminator: Bool { value == 0x0A || value == 0x0D || value == 0x2028 || value == 0x2029 }
}

extension String {
    /// JavaScript `String.prototype.trim()`.
    func jsTrimmed() -> String {
        let scalars = Array(unicodeScalars)
        var start = 0, end = scalars.count
        while start < end && scalars[start].isJSWhitespace { start += 1 }
        while end > start && scalars[end - 1].isJSWhitespace { end -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[start..<end])
        return String(out)
    }
}
