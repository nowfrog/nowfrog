import Foundation

public enum NewReleaseReason: String, Codable, Sendable, Hashable { case followed, listened }

/// A release shown in "New Releases": by a followed artist or one of the most played (SF `NewRelease`).
public struct NewRelease: Codable, Equatable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var artistId: String?
    public var year: String?
    public var artworkUrl: String?
    public var kind: ReleaseKind?
    public var reason: NewReleaseReason

    public init(_ a: AlbumSummary, reason: NewReleaseReason) {
        id = a.id; title = a.title; artists = a.artists; artistId = a.artistId; year = a.year; artworkUrl = a.artworkUrl
        kind = a.kind; self.reason = reason
    }

    public var album: AlbumSummary {
        AlbumSummary(id: id, title: title, artists: artists, artistId: artistId, year: year, artworkUrl: artworkUrl, kind: kind)
    }
}

/// SF newReleases.ts.
public enum NewReleases {
    static let listenedWindowMs: Int64 = 90 * DiscoveryPeriods.dayMs
    static let listenedArtists = 20
    /// Followed artists whose page is opened for this year's releases.
    static let maxFollowedPages = 15
    static let maxReleases = 20

    /// Ids and lowercase names of a set of artists.
    private struct Matcher {
        var ids = Set<String>()
        var names = Set<String>()
        init(_ artists: [(id: String?, name: String)]) {
            for a in artists {
                if let id = a.id, !id.isEmpty { ids.insert(id) }
                if !a.name.isEmpty { names.insert(a.name.lowercased()) }
            }
        }
        func matches(_ r: AlbumSummary) -> Bool {
            (r.artistId.map { ids.contains($0) } ?? false) || r.artists.contains { names.contains($0.lowercased()) }
        }
    }

    /// A release of the artist page: without artists or id (the page's carousels) it takes the artist's.
    private static func fromArtistPage(_ r: AlbumSummary, _ artist: ArtistSummary, _ detail: ArtistDetail) -> NewRelease {
        var out = NewRelease(r, reason: .followed)
        let named = r.artists.filter { !$0.isEmpty }
        out.artists = named.isEmpty ? [detail.name.isEmpty ? artist.name : detail.name] : named
        out.artistId = r.artistId ?? artist.id
        return out
    }

    public struct Collected: Equatable, Sendable {
        public var releases: [NewRelease]
        /// False when YouTube Music's grid did not arrive: shown but not cached for the day.
        public var complete: Bool
        /// No followed or listened artist: no request and nothing to cache.
        public var noArtists: Bool
    }

    /// New Releases: from YouTube Music's grid (getNewReleases) those by followed artists (`followed`) or among the 20
    /// most played of the last 90 days (`listened`); plus, for every followed artist (at most 15), the first album and
    /// the first single of the current year. No duplicates, `followed` first, at most 20. A failing page is skipped; if
    /// every request fails it throws. `deadline`: requests not yet started never start.
    @DiscoveryActor
    public static func collect(source: any NewReleasesSource, library: any DiscoveryLibrary, deadline: DiscoveryDeadline? = nil,
                               now: Date, calendar: Calendar) async throws -> Collected {
        let followed = try await library.followedArtists()
        let listened = try await library.topArtists(since: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)) - listenedWindowMs,
                                                    limit: listenedArtists)
        if followed.isEmpty && listened.isEmpty { return Collected(releases: [], complete: true, noArtists: true) }
        let isFollowed = Matcher(followed.map { (id: Optional($0.id), name: $0.name) })
        let isListened = Matcher(listened.map { (id: $0.artistId, name: $0.name) })
        let year = String(calendar.component(.year, from: now))

        let limit = Limiter(max: Generated.maxBuildRequests)
        deadline?.onFire { limit.close() }
        let pages = Array(followed.prefix(maxFollowedPages))
        let grid = Future<Result<[AlbumSummary], Error>>()
        Task { @DiscoveryActor in
            do { grid.resolve(.success(try await limit.run { try await source.getNewReleases() })) } catch { grid.resolve(.failure(error)) }
        }
        let details = Slots<Result<ArtistDetail, Error>>(pages.count)
        await runEach(pages) { i, a in
            do { details.set(i, .success(try await limit.run { try await source.getArtist(a.id, options: DiscoveryPools.discoveryArtist) })) }
            catch { details.set(i, .failure(error)) }
        }
        let gridResult = await grid.value()
        limit.close()
        let allPagesFailed = details.items.allSatisfy { if case .success? = $0 { return false }; return true }
        if case .failure(let e) = gridResult, allPagesFailed { throw e }

        let releases = (try? gridResult.get()) ?? []
        func fromGrid(_ m: Matcher, _ reason: NewReleaseReason) -> [NewRelease] {
            releases.filter(m.matches).map { NewRelease($0, reason: reason) }
        }
        var fromPages: [NewRelease] = []
        for (i, r) in details.items.enumerated() {
            guard case .success(let d)? = r else { continue }
            for list in [d.albums, d.singles] {
                if let first = list.first(where: { $0.year == year }) { fromPages.append(fromArtistPage(first, pages[i], d)) }
            }
        }

        var out: [NewRelease] = []
        var seen = Set<String>()
        for r in fromGrid(isFollowed, .followed) + fromPages + fromGrid(isListened, .listened) {
            if out.count >= maxReleases { break }
            if !seen.insert(r.id).inserted { continue }
            out.append(r)
        }
        if case .success = gridResult { return Collected(releases: out, complete: true, noArtists: false) }
        return Collected(releases: out, complete: false, noArtists: false)
    }
}
