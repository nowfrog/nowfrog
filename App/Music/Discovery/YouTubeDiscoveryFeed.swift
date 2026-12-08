import Foundation
import NowfrogCore

/// The bundle calls the discovery and its screens use (SF `MusicSource`). Optional arguments are left out of the
/// argument list when absent: JavaScript defaults apply only to `undefined`, never to `null`.
extension YouTubeClient {
    func radio(_ seedTrackId: String, limit: Int?) async throws -> [Track] {
        var args: [JSONValue] = [.string(seedTrackId)]
        if let limit { args.append(.int(Int64(limit))) }
        return try await call("getRadio", args)
    }

    func artist(_ id: String, options: ArtistOptions?) async throws -> ArtistDetail {
        var args: [JSONValue] = [.string(id)]
        if let flag = options?.topTrackDurations { args.append(.object(["topTrackDurations": .bool(flag)])) }
        return try await call("getArtist", args)
    }

    func remotePlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail {
        var args: [JSONValue] = [.string(id)]
        if let limit { args.append(.int(Int64(limit))) }
        return try await call("getPlaylist", args)
    }

    func charts(_ country: ChartCountry) async throws -> Charts { try await call("getCharts", [.string(country.rawValue)]) }

    func moodCategories() async throws -> [MoodCategory] { try await call("getMoodCategories", []) }

    func moodPlaylists(_ params: String) async throws -> [MoodShelf] { try await call("getMoodPlaylists", [.string(params)]) }

    func newReleases() async throws -> [AlbumSummary] { try await call("getNewReleases", []) }

    func searchArtists(_ query: String) async throws -> [ArtistSummary] { try await call("searchArtists", [.string(query)]) }

    /// Seconds by id (the bundle's Map arrives as an object); ids unknown or at 0 are left out.
    func trackDurations(_ ids: [String]) async throws -> [String: Int] {
        let raw: [String: Double] = try await call("getTrackDurations", [.array(ids.map { .string($0) })])
        return raw.compactMapValues { $0.isFinite && $0 > 0 ? Int($0.rounded()) : nil }
    }
}

/// SF `DiscoverySource & Pick<MusicSource, 'getNewReleases'>` over the JavaScriptCore bundle.
struct YouTubeDiscoveryFeed: DiscoveryFeed {
    let youtube: YouTubeClient

    func getTrackDurations(_ ids: [String]) async throws -> [String: Int] { try await youtube.trackDurations(ids) }
    func getRadio(_ seedTrackId: String, limit: Int?) async throws -> [Track] { try await youtube.radio(seedTrackId, limit: limit) }
    func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail { try await youtube.artist(artistId, options: options) }
    func getCharts(_ country: ChartCountry) async throws -> Charts { try await youtube.charts(country) }
    func getPlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail { try await youtube.remotePlaylist(id, limit: limit) }
    func getMoodPlaylists(_ params: String) async throws -> [MoodShelf] { try await youtube.moodPlaylists(params) }
    func getNewReleases() async throws -> [AlbumSummary] { try await youtube.newReleases() }

    /// The discovery of the app: stations (the player's queue extender) and generated playlists.
    @DiscoveryActor
    static func makeDiscovery(youtube: YouTubeClient, library: MusicLibrary) -> Discovery {
        createDiscovery(source: YouTubeDiscoveryFeed(youtube: youtube), library: library, translator: { SFText.translator })
    }
}
