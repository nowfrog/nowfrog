import Foundation

/// Mirrors `SF/src/core/music/types.ts` and the summaries of `SF/src/core/library/library.ts`.
public enum ReleaseKind: String, Codable, Hashable, Sendable { case album, single, ep }

public struct AlbumSummary: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var artistId: String?
    public var year: String?
    public var artworkUrl: String?
    public var kind: ReleaseKind?
    public init(id: String, title: String, artists: [String], artistId: String? = nil, year: String? = nil,
                artworkUrl: String? = nil, kind: ReleaseKind? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.artistId = artistId
        self.year = year; self.artworkUrl = artworkUrl; self.kind = kind
    }
}

public struct ArtistSummary: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var artworkUrl: String?
    public init(id: String, name: String, artworkUrl: String? = nil) { self.id = id; self.name = name; self.artworkUrl = artworkUrl }
}

public struct PlaylistSummary: Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var trackCount: Int
    /// Up to 4 distinct covers, in playlist order.
    public var artworkUrls: [String]
    /// User photo relative to Documents (`covers/playlist-<id>-<ms>.<ext>`), replacing the mosaic.
    public var coverPath: String?
    public init(id: Int64, name: String, trackCount: Int, artworkUrls: [String], coverPath: String? = nil) {
        self.id = id; self.name = name; self.trackCount = trackCount; self.artworkUrls = artworkUrls; self.coverPath = coverPath
    }
}

public struct CollectionCounts: Equatable, Sendable {
    public var likes: Int
    public var playlists: Int
    public init(likes: Int, playlists: Int) { self.likes = likes; self.playlists = playlists }
}

public enum LibraryError: Error, Equatable, Sendable {
    /// SF: "Il nome della playlist non può essere vuoto" (shown through i18n).
    case emptyName
}

public struct RemotePlaylistSummary: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    /// Owner ("YouTube Music", "YouTube Charts", a channel).
    public var subtitle: String?
    public var artworkUrl: String?
    public init(id: String, title: String, subtitle: String? = nil, artworkUrl: String? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.artworkUrl = artworkUrl
    }
}

/// `AlbumDetail extends AlbumSummary` (SF types.ts): the summary fields flat, plus the tracks.
public struct AlbumDetail: Decodable, Hashable, Sendable {
    public var summary: AlbumSummary
    public var tracks: [Track]
    private enum K: String, CodingKey { case tracks }
    public init(summary: AlbumSummary, tracks: [Track]) { self.summary = summary; self.tracks = tracks }
    public init(from decoder: Decoder) throws {
        summary = try AlbumSummary(from: decoder)
        tracks = try decoder.container(keyedBy: K.self).decode([Track].self, forKey: .tracks)
    }
}

public struct ArtistDetail: Decodable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var artworkUrl: String?
    public var topTracks: [Track]
    public var albums: [AlbumSummary]
    public var singles: [AlbumSummary]
    /// "Fans might also like"; absent → empty.
    public var similar: [ArtistSummary]
    /// Opaque references for getDiscography, present only when YouTube offers "More".
    public var albumsMore: String?
    public var singlesMore: String?

    public var summary: ArtistSummary { ArtistSummary(id: id, name: name, artworkUrl: artworkUrl) }

    private enum K: String, CodingKey { case id, name, artworkUrl, topTracks, albums, singles, similar, albumsMore, singlesMore }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        artworkUrl = try c.decodeIfPresent(String.self, forKey: .artworkUrl)
        topTracks = try c.decodeIfPresent([Track].self, forKey: .topTracks) ?? []
        albums = try c.decodeIfPresent([AlbumSummary].self, forKey: .albums) ?? []
        singles = try c.decodeIfPresent([AlbumSummary].self, forKey: .singles) ?? []
        similar = try c.decodeIfPresent([ArtistSummary].self, forKey: .similar) ?? []
        albumsMore = try c.decodeIfPresent(String.self, forKey: .albumsMore)
        singlesMore = try c.decodeIfPresent(String.self, forKey: .singlesMore)
    }
}

public struct RemotePlaylistDetail: Decodable, Hashable, Sendable {
    public var summary: RemotePlaylistSummary
    public var tracks: [Track]
    private enum K: String, CodingKey { case tracks }
    public init(from decoder: Decoder) throws {
        summary = try RemotePlaylistSummary(from: decoder)
        tracks = try decoder.container(keyedBy: K.self).decodeIfPresent([Track].self, forKey: .tracks) ?? []
    }
}
