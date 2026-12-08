import Foundation

/// SF dailyMix.ts: Daily Mixes, one per "soul" of the user's artists.
public enum DailyMixes {
    /// Artist for the clustering: plays and ids of its similar artists (artist page).
    public struct ArtistNode: Equatable, Sendable {
        public var id: String
        public var name: String
        public var plays: Int
        public var similarIds: [String]
        public init(id: String, name: String, plays: Int, similarIds: [String] = []) {
            self.id = id; self.name = name; self.plays = plays; self.similarIds = similarIds
        }
    }

    public struct DailyMix: Equatable, Sendable {
        public var id: String
        public var title: String
        public var subtitle: String
        public var tracks: [Track]
        public var content: GeneratedContent { GeneratedContent(title: title, subtitle: subtitle, tracks: tracks) }
    }

    public static let prefix = "daily"
    public static let maxMixes = 4
    static let mixSize = 40
    /// With this familiarity the quotas are 60% radio (the group's own tracks) and 40% similar.
    static let ownShareFamiliarity = 0.4
    static let windowMs: Int64 = 60 * DiscoveryPeriods.dayMs
    static let maxArtists = 30
    /// With fewer listened artists, the followed ones complete them (the seeds until the history is enough).
    static let minArtists = 8
    /// Most played tracks read to find those of each group's artists.
    static let myTracks = 200
    static let radioSeeds = 3
    /// gatherPools looks at 3 seed artists at most.
    static let seedArtists = 3
    static let groupTimeoutMs: Double = 20_000
    static let subtitleNames = 3
    static let minSharedSimilar = 2

    /// `b` joins `leader`'s group if one is among the other's similar artists or they share at least 2 similar.
    private static func related(_ leader: ArtistNode, _ b: ArtistNode) -> Bool {
        if leader.similarIds.contains(b.id) || b.similarIds.contains(leader.id) { return true }
        let theirs = Set(leader.similarIds)
        var shared = 0
        for id in Set(b.similarIds) where theirs.contains(id) {
            shared += 1
            if shared >= minSharedSimilar { return true }
        }
        return false
    }

    /// Groups the artists in "souls". By plays (on a tie the given order stays), every artist not yet grouped opens a
    /// group and pulls in the artists related to it, until there are `maxClusters` groups. The leftover artists go to
    /// the group they share most links with (similar in common or direct), otherwise they are dropped.
    public static func clusterArtists(_ artists: [ArtistNode], maxClusters: Int = maxMixes) -> [[ArtistNode]] {
        let sorted = artists.enumerated().sorted { $0.element.plays != $1.element.plays ? $0.element.plays > $1.element.plays : $0.offset < $1.offset }
        var groups: [[Int]] = [] // offsets into `sorted`
        var assigned = Set<Int>()
        for (li, leader) in sorted.enumerated() {
            if groups.count >= maxClusters { break }
            if assigned.contains(li) { continue }
            var group = [li]
            assigned.insert(li)
            for (bi, b) in sorted.enumerated() {
                if assigned.contains(bi) || !related(leader.element, b.element) { continue }
                group.append(bi)
                assigned.insert(bi)
            }
            groups.append(group)
        }
        for (ai, a) in sorted.enumerated() where !assigned.contains(ai) {
            let mine = Set([a.element.id] + a.element.similarIds)
            var best: Int?
            var bestScore = 0
            for (gi, g) in groups.enumerated() {
                let theirs = Set(g.flatMap { [sorted[$0].element.id] + sorted[$0].element.similarIds })
                let score = mine.filter { theirs.contains($0) }.count
                if score > bestScore { best = gi; bestScore = score }
            }
            if let best {
                groups[best].append(ai)
                assigned.insert(ai)
            }
        }
        return groups.map { $0.map { sorted[$0].element } }
    }

    /// Mark of the other artists in the saved subtitle: the text in the active language ("e altri", "and more") is
    /// added by Home.dailyMixSubtitle when shown.
    public static let moreSuffix = ", …"

    /// Saved subtitle, in neutral form: "Calcutta, Coez, Gazzelle, …" (first 3 names, moreSuffix if there are more).
    static func mixSubtitle(_ group: [ArtistNode]) -> String {
        let names = group.prefix(subtitleNames).map(\.name).joined(separator: ", ")
        return group.count > subtitleNames ? "\(names)\(moreSuffix)" : names
    }

    private struct Plan: Sendable {
        var group: [ArtistNode]
        var own: [Track]
        var keys: Set<String>
        var pools: Task<GatheredPools, Never>
        func isOwn(_ t: Track) -> Bool { Blend.artistKeysOf(t).contains { keys.contains($0) } }
    }

    /// Daily Mixes: up to 30 artists most played in the last 60 days, completed with the followed artists if fewer
    /// than 8 (without plays or follows, no mix), grouped by their pages' similar artists (clusterArtists). Per group
    /// 40 tracks: ~60% by the group's artists (the user's most played, in order, and their top tracks), ~40% similar
    /// (radio of the group's tracks and top tracks of similar artists). "Suggest less" excluded; no track in two
    /// mixes. If all artist pages fail it throws.
    @DiscoveryActor
    public static func build(_ deps: GenerationDeps) async throws -> [DailyMix] {
        let library = deps.library, random = deps.random
        let since = deps.now() - windowMs
        let top = try await library.topArtists(since: since, limit: maxArtists)
        let followed = try await library.followedArtists()
        let myTracks = try await library.topTracks(since: since, limit: Self.myTracks)
        let dislikes = try await library.dislikes()

        var candidates: [ArtistNode] = []
        var known = Set<String>()
        for a in top {
            if let id = a.artistId, !id.isEmpty, known.insert(id).inserted { candidates.append(ArtistNode(id: id, name: a.name, plays: a.plays)) }
        }
        // Few plays: the followed artists (0 plays, so after the played ones) are added up to 8.
        for a in followed {
            if candidates.count >= min(minArtists, maxArtists) { break }
            if known.insert(a.id).inserted { candidates.append(ArtistNode(id: a.id, name: a.name, plays: 0)) }
        }
        if candidates.isEmpty { return [] }

        let limited = ThrottledSource(deps.source, max: Generated.maxBuildRequests)
        deps.deadline?.onFire { limited.close() }
        defer { limited.close() }

        let pages = Slots<Result<ArtistDetail, Error>>(candidates.count)
        await runEach(candidates) { i, a in
            do { pages.set(i, .success(try await limited.getArtist(a.id, options: DiscoveryPools.discoveryArtist))) }
            catch { pages.set(i, .failure(error)) }
        }
        var details: [String: ArtistDetail] = [:]
        var nodes: [ArtistNode] = []
        for (i, r) in pages.items.enumerated() {
            guard case .success(let d)? = r else { continue }
            details[candidates[i].id] = d
            var n = candidates[i]
            n.similarIds = d.similar.map(\.id)
            nodes.append(n)
        }
        if nodes.isEmpty {
            for case .failure(let e)? in pages.items { throw e }
        }

        let groups = clusterArtists(nodes, maxClusters: maxMixes)
        let plans = groups.map { group -> Plan in
            let keys = Set(group.flatMap { [$0.id, $0.name.lowercased()] })
            let isOwn = { (t: Track) in Blend.artistKeysOf(t).contains { keys.contains($0) } }
            let mine = myTracks.filter(isOwn)
            let own = DiscoveryPools.interleave(group.map { a -> [Track] in
                let k = Set([a.id, a.name.lowercased()])
                let played = mine.filter { Blend.artistKeysOf($0).contains { k.contains($0) } }
                // Played tracks stay in chart order (most played first); the top tracks are shuffled.
                return played + shuffled(details[a.id]?.topTracks ?? [], random)
            })
            // Radio seeds: the group's most played tracks, otherwise each artist's first top track.
            let radioSeeds: [Track] = mine.isEmpty ? group.compactMap { details[$0.id]?.topTracks.first } : mine
            let seeds = PoolSeeds(tracks: Array(radioSeeds.prefix(Self.radioSeeds)), artistIds: group.prefix(seedArtists).map(\.id))
            let deadline = deps.deadline
            let pools = Task { @DiscoveryActor () -> GatheredPools in
                // Without similar artists the group's tracks stay.
                (try? await gatherPools(limited, seeds: seeds, options: GatherOptions(far: false, timeoutMs: groupTimeoutMs, deadline: deadline)))
                    ?? GatheredPools(complete: true)
            }
            return Plan(group: group, own: own, keys: keys, pools: pools)
        }

        var exclude = Set(dislikes.map(\.trackId))
        let excludeArtists = Blend.dislikedArtistKeys(dislikes)
        var used = Set<String>()
        var mixes: [DailyMix] = []
        for plan in plans {
            let pools = await plan.pools.value
            let similar = shuffled(DiscoveryPools.interleave([pools.radio, pools.similar]).filter { !plan.isOwn($0) }, random)
            let tracks = Blend.blendCandidates(Pools(radio: plan.own, similar: similar, far: []),
                                               Blend.Options(count: mixSize, familiarity: ownShareFamiliarity, exclude: exclude,
                                                             excludeKeys: used, excludeArtists: excludeArtists, random: random))
            if tracks.isEmpty { continue }
            for t in tracks {
                used.insert(Blend.trackKey(t))
                exclude.insert(t.id)
            }
            let n = mixes.count + 1
            mixes.append(DailyMix(id: "\(prefix):\(n)", title: deps.translator.t("home.mix.title", ["n": .number(Double(n))]),
                                  subtitle: mixSubtitle(plan.group), tracks: tracks))
        }
        // Missing durations (top tracks of the artist pages) of all mixes together, within the generation's time: in
        // turn from the mixes, so within the request limit the first tracks of each (shown first) get one.
        let withDurations = await Generated.fillDurations(deps.source, DiscoveryPools.interleave(mixes.map(\.tracks)))
        var filled: [String: Track] = [:]
        for t in withDurations { filled[t.id] = t }
        return mixes.map { m in
            var out = m
            out.tracks = m.tracks.map { filled[$0.id] ?? $0 }
            return out
        }
    }
}
