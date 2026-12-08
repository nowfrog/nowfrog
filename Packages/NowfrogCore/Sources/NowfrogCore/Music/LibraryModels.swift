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
