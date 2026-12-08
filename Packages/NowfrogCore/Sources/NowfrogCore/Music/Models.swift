import Foundation

/// A song (YouTube videoId). Mirrors `SF/src/core/music/types.ts`.
public struct Track: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    /// 0 = unknown.
    public var durationSec: Int
    public var artworkUrl: String?
    public var albumId: String?
    public var artistId: String?

    public init(id: String, title: String, artists: [String], album: String? = nil, durationSec: Int,
                artworkUrl: String? = nil, albumId: String? = nil, artistId: String? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.album = album
        self.durationSec = durationSec; self.artworkUrl = artworkUrl; self.albumId = albumId; self.artistId = artistId
    }
}

/// A track as stored, with its last update time (ms).
public struct StoredTrack: Equatable, Sendable {
    public var track: Track
    public var updatedAt: Int64
    public init(track: Track, updatedAt: Int64) { self.track = track; self.updatedAt = updatedAt }
}

/// One listening session (`plays` row).
public struct Play: Equatable, Sendable {
    public var trackId: String
    public var startedAt: Int64
    public var listenedSec: Double
    public var counted: Bool
    public var skipped: Bool
    public var contextType: String?
    public var contextId: String?

    public init(trackId: String, startedAt: Int64, listenedSec: Double, counted: Bool, skipped: Bool,
                contextType: String? = nil, contextId: String? = nil) {
        self.trackId = trackId; self.startedAt = startedAt; self.listenedSec = listenedSec
        self.counted = counted; self.skipped = skipped; self.contextType = contextType; self.contextId = contextId
    }
}

public struct LikedEntry: Equatable, Sendable {
    public var trackId: String
    public var likedAt: Int64
    public init(trackId: String, likedAt: Int64) { self.trackId = trackId; self.likedAt = likedAt }
}

public struct PlaylistEntry: Equatable, Sendable {
    public var trackId: String
    public var addedAt: Int64
    public init(trackId: String, addedAt: Int64) { self.trackId = trackId; self.addedAt = addedAt }
}

public struct PlaylistSnapshot: Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var tracks: [PlaylistEntry]
    public var coverPath: String?
    public init(id: Int64, name: String, createdAt: Int64, updatedAt: Int64, tracks: [PlaylistEntry], coverPath: String? = nil) {
        self.id = id; self.name = name; self.createdAt = createdAt; self.updatedAt = updatedAt; self.tracks = tracks; self.coverPath = coverPath
    }
}

public struct ArtistEntry: Equatable, Sendable {
    public var id: String
    public var name: String
    public var followedAt: Int64
    public var artworkUrl: String?
    public init(id: String, name: String, followedAt: Int64, artworkUrl: String? = nil) {
        self.id = id; self.name = name; self.followedAt = followedAt; self.artworkUrl = artworkUrl
    }
}

public struct AlbumEntry: Equatable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var savedAt: Int64
    public var artistId: String?
    public var year: String?
    public var artworkUrl: String?
    public init(id: String, title: String, artists: [String], savedAt: Int64, artistId: String? = nil, year: String? = nil, artworkUrl: String? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.savedAt = savedAt
        self.artistId = artistId; self.year = year; self.artworkUrl = artworkUrl
    }
}

public struct DislikeEntry: Equatable, Sendable {
    public var trackId: String
    public var artistKey: String
    public var createdAt: Int64
    public init(trackId: String, artistKey: String, createdAt: Int64) { self.trackId = trackId; self.artistKey = artistKey; self.createdAt = createdAt }
}

/// Everything the user owns, in insertion order (rowid). Mirrors `LibrarySnapshot` in `SF/src/core/library/library.ts`.
public struct LibrarySnapshot: Equatable, Sendable {
    public var tracks: [StoredTrack] = []
    public var liked: [LikedEntry] = []
    public var playlists: [PlaylistSnapshot] = []
    public var followedArtists: [ArtistEntry] = []
    public var savedAlbums: [AlbumEntry] = []
    public var plays: [Play] = []
    public var dislikes: [DislikeEntry] = []
    public var settings: [String: String] = [:]
    public init() {}
}
