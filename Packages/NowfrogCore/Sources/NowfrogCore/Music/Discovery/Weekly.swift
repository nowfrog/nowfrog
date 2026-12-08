import Foundation

/// SF weekly.ts: Weekly Discoveries.
public enum Weekly {
    // The title is home.weekly.title, computed at call time (Home.generatedTitle for the one shown).
    public static let id = "weekly"
    public static let size = 30

    /// "30 brani mai ascoltati · nuova ogni lunedì" (with the real number of tracks), in the active language.
    public static func subtitle(_ count: Int, _ tr: SFTranslator) -> String {
        tr.t("home.weekly.subtitle", ["count": .number(Double(count))])
    }

    static let seedWindowMs: Int64 = 90 * DiscoveryPeriods.dayMs
    static let seedArtists = 8
    /// Most played tracks used as radio seeds.
    static let radioSeeds = 9
    /// gatherPools looks at 3 seed artists (and 3 tracks) at most: the seeds are split in groups of 3.
    static let seedsPerGather = 3
    /// Artists among the 50 most played of the last year are already known: their tracks are not discoveries.
    static let knownWindowMs: Int64 = 365 * DiscoveryPeriods.dayMs
    static let knownArtists = 50
    static let maxPerArtist = 2
    /// Blend towards Unknown: radio ~32%, similar ~38%, far ~30%.
    static let familiarity = 0.8
    /// Time of each candidate group (radio, similar, far).
    static let groupTimeoutMs: Double = 20_000

    /// Artist key for the per-artist limit: the first artist cleaned (the same track can come with and without
    /// artistId); without artists, the artistId.
    private static func artistOf(_ t: Track) -> String {
        let a = Blend.firstArtist(t)
        return a.isEmpty ? (t.artistId ?? "") : a
    }

    /// Weekly Discoveries: up to 30 never heard tracks. Seeds: the 8 artists most played in the last 90 days
    /// (completed with the followed artists) and their most played tracks for the radio. Candidates from radio,
    /// similar and far; excluded the heard tracks, "Suggest less" and the artists among the 50 most played of the last
    /// year; at most 2 tracks per artist; missing durations filled. Without seeds → []; if every request fails it
    /// throws.
    @DiscoveryActor
    public static func build(_ deps: GenerationDeps) async throws -> [Track] {
        let library = deps.library, random = deps.random
        let now = deps.now()
        let topArtists = try await library.topArtists(since: now - seedWindowMs, limit: seedArtists)
        let topTracks = try await library.topTracks(since: now - seedWindowMs, limit: radioSeeds)
        let followed = try await library.followedArtists()
        let heard = try await library.heardTrackIds()
        let dislikes = try await library.dislikes()
        let known = try await library.topArtists(since: now - knownWindowMs, limit: knownArtists)
        let artistIds = Array(DiscoveryPools.uniqueIds(topArtists.map(\.artistId) + followed.map(\.id)).prefix(seedArtists))
        if artistIds.isEmpty && topTracks.isEmpty { return [] }

        var groups: [PoolSeeds] = []
        var i = 0
        while i < max(artistIds.count, topTracks.count) {
            groups.append(PoolSeeds(tracks: Array(topTracks.dropFirst(i).prefix(seedsPerGather)),
                                    artistIds: Array(artistIds.dropFirst(i).prefix(seedsPerGather))))
            i += seedsPerGather
        }
        let limited = ThrottledSource(deps.source, max: Generated.maxBuildRequests)
        deps.deadline?.onFire { limited.close() }
        let results = Slots<Result<GatheredPools, Error>>(groups.count)
        let deadline = deps.deadline
        await runEach(groups) { i, g in
            do {
                results.set(i, .success(try await gatherPools(limited, seeds: g,
                                                               options: GatherOptions(far: true, timeoutMs: groupTimeoutMs, deadline: deadline))))
            } catch {
                results.set(i, .failure(error))
            }
        }
        limited.close()
        let pools = results.items.compactMap { r -> GatheredPools? in if case .success(let p)? = r { return p }; return nil }
        if pools.isEmpty {
            for case .failure(let e)? in results.items { throw e }
        }

        var excludeArtists = Blend.dislikedArtistKeys(dislikes)
        for a in known {
            if let id = a.artistId, !id.isEmpty { excludeArtists.insert(id) }
            if !a.name.isEmpty { excludeArtists.insert(a.name.lowercased()) }
        }
        let merged = Pools(radio: DiscoveryPools.interleave(pools.map(\.radio)),
                           similar: DiscoveryPools.interleave(pools.map(\.similar)),
                           far: DiscoveryPools.interleave(pools.map(\.far)))
        // All candidates in mixed order (dedup, excluded, never 3 in a row by the same artist), then the artist limit.
        let blended = Blend.blendCandidates(merged, Blend.Options(
            count: merged.radio.count + merged.similar.count + merged.far.count, familiarity: familiarity,
            exclude: heard.union(dislikes.map(\.trackId)), excludeKeys: [], excludeArtists: excludeArtists, random: random))
        var perArtist: [String: Int] = [:]
        var out: [Track] = []
        for t in blended {
            if out.count >= size { break }
            let artist = artistOf(t)
            let n = perArtist[artist] ?? 0
            if !artist.isEmpty && n >= maxPerArtist { continue }
            perArtist[artist] = n + 1
            out.append(t)
        }
        // The artist pages' top tracks come without duration: only the chosen tracks' is filled.
        return await Generated.fillDurations(deps.source, out)
    }
}
