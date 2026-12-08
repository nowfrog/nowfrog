import Foundation

/// Seed of a radio station (SF `RadioSeed`).
public enum RadioSeed: Equatable, Sendable {
    case track(Track)
    case artist(id: String, name: String)
    /// A playlist or an album.
    case tracks(id: String, title: String, tracks: [Track])
    /// "Your Radio".
    case mine
    case mood(params: String, title: String)
}

/// Tracks and context of a station that starts playing.
public struct StationStart: Equatable, Sendable {
    public var tracks: [Track]
    public var context: PlayContext
    public init(tracks: [Track], context: PlayContext) { self.tracks = tracks; self.context = context }
}

/// SF stations.ts: radio stations and the queue extender (radio and autoplay).
@DiscoveryActor
public final class Stations: QueueExtender {
    /// Maximum time of start() and extend(): the player waits for the extension on the last track and the audio engine
    /// suspends after 60 s of inactivity. When it expires they throw: a missed answer is not an empty answer and the
    /// player retries (at the next track, at the end of the queue, with Play).
    public static let extendTimeoutMs: Double = 20_000
    /// The pools' gathering closes this much before the limit, so the pools already ready are used.
    static let gatherMarginMs: Double = 2_000
    /// Time of each candidate group (radio, similar, far).
    static let groupTimeoutMs: Double = 6_000
    static let firstBatch = 25
    static let nextBatch = 20
    /// From here (towards Unknown) the heard tracks are excluded; the far pool enters when its weight is > 0.
    static let excludeHeardFrom = 0.5
    /// Queued tracks that count for the same-artist run limit.
    static let runHistory = 2
    static let mineWindowMs: Int64 = 30 * DiscoveryPeriods.dayMs
    static let mineTopTracks = 5
    static let mineTopArtists = 3
    static let chartArtists = 5
    /// Without seed tracks: top tracks of up to 3 seed artists.
    static let artistSeedTracks = 3
    static let recentPlayed = 3
    static let autoplaySeeds = 5
    /// Original seeds remembered for the started stations (by context id).
    static let maxRemembered = 20

    private struct Plan {
        var context: PlayContext
        var seeds: PoolSeeds
        /// Seed track to put first (radio from a track).
        var first: Track?
        /// Radio pool already ready (mood: its playlists' tracks).
        var radioPool: [Track]?
    }

    private let source: any DiscoverySource
    private let library: any DiscoveryLibrary
    private let random: DiscoveryRandom
    private let now: @Sendable () -> Int64
    private let translator: @Sendable () -> SFTranslator
    private var rememberedOrder: [String] = []
    private var remembered: [String: PoolSeeds] = [:]

    /// - Parameter sourceIsCached: the source already caches the artist pages (ArtistCachedSource, shared by the
    ///   caller): it is not wrapped.
    public init(source: any DiscoverySource, library: any DiscoveryLibrary, translator: @escaping @Sendable () -> SFTranslator,
                random: @escaping DiscoveryRandom = systemDiscoveryRandom,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                sourceIsCached: Bool = false) {
        self.library = library
        self.random = random
        self.now = now
        self.translator = translator
        self.source = sourceIsCached ? source : ArtistCachedSource(source, now: { Double(now()) })
    }

    /// SF `extender`: this object extends the queue.
    public var extender: any QueueExtender { self }

    private func remember(_ id: String, _ seeds: PoolSeeds) {
        rememberedOrder.removeAll { $0 == id }
        rememberedOrder.append(id)
        remembered[id] = seeds
        while remembered.count > Self.maxRemembered, let oldest = rememberedOrder.first {
            rememberedOrder.removeFirst()
            remembered[oldest] = nil
        }
    }

    private static func artistIdsOf(_ tracks: [Track]) -> [String] { DiscoveryPools.uniqueIds(tracks.map(\.artistId)) }

    /// Title of a station in the active language: "Radio · Calcutta", "Calcutta Radio".
    private func stationTitle(_ name: String) -> String { translator().t("radio.stationTitle", ["name": .string(name)]) }

    private func trackContext(_ track: Track) -> PlayContext {
        PlayContext(type: .radio, id: "track:\(track.id)", title: stationTitle(track.title))
    }

    /// Up to `n` context tracks going backwards in play order from position `from` (included): the most recent first.
    private static func backwardsFrom(_ q: PlayQueue, _ from: Int, _ n: Int) -> [Track] {
        var out: [Track] = []
        var pos = min(from, q.order.count - 1)
        while pos >= 0 && out.count < n {
            let k = q.order[pos]
            if k >= 0 && k < q.original.count { out.append(q.original[k]) }
            pos -= 1
        }
        return out
    }

    private func readFamiliarity() async throws -> Double {
        Familiarity.parse(try await library.setting(DiscoverySettings.familiarity))
    }

    private struct Exclusions { var exclude: Set<String>; var excludeKeys: Set<String>; var excludeArtists: Set<String> }

    /// Excluded: "Suggest less", artists with 2 "Suggest less", queued tracks; towards Unknown the heard ones.
    private func exclusions(_ familiarity: Double, _ inQueue: [Track]) async throws -> Exclusions {
        let dislikes = try await library.dislikes()
        var exclude = Set(dislikes.map(\.trackId))
        let excludeArtists = Blend.dislikedArtistKeys(dislikes)
        if familiarity >= Self.excludeHeardFrom { exclude.formUnion(try await library.heardTrackIds()) }
        for t in inQueue { exclude.insert(t.id) }
        return Exclusions(exclude: exclude, excludeKeys: Set(inQueue.map(Blend.trackKey)), excludeArtists: excludeArtists)
    }

    /// "Your Radio": most played tracks and artists of the last 30 days and followed artists; without them, the charts.
    private func mineSeeds() async throws -> PoolSeeds {
        let since = now() - Self.mineWindowMs
        let tracks = try await library.topTracks(since: since, limit: Self.mineTopTracks)
        let artists = try await library.topArtists(since: since, limit: Self.mineTopArtists)
        let followed = try await library.followedArtists()
        let artistIds = DiscoveryPools.uniqueIds(artists.map(\.artistId) + shuffled(followed, random).map(\.id))
        if !tracks.isEmpty || !artistIds.isEmpty { return PoolSeeds(tracks: tracks, artistIds: artistIds) }
        let charts = try await source.getCharts(.IT)
        return PoolSeeds(tracks: [], artistIds: DiscoveryPools.uniqueIds(charts.topArtists.prefix(Self.chartArtists).map(\.id)))
    }

    /// Without seed tracks: the top tracks of the first seed artists (in turn), for YouTube Music's radio.
    private func withSeedTracks(_ seeds: PoolSeeds) async -> PoolSeeds {
        if !seeds.tracks.isEmpty || seeds.artistIds.isEmpty { return seeds }
        let ids = Array(seeds.artistIds.prefix(Self.artistSeedTracks))
        let details = Slots<ArtistDetail>(ids.count)
        let source = self.source
        await runEach(ids) { i, id in
            if let d = try? await source.getArtist(id, options: DiscoveryPools.discoveryArtist) { details.set(i, d) }
        }
        let lists = details.items.map { d in Array((d?.topTracks ?? []).prefix(Self.artistSeedTracks)) }
        var tracks: [Track] = []
        for i in 0..<Self.artistSeedTracks { for l in lists where i < l.count { tracks.append(l[i]) } }
        var out = seeds
        out.tracks = Array(tracks.prefix(Self.artistSeedTracks))
        return out
    }

    private func moodPlan(params: String, title: String) async throws -> Plan {
        let shelves = try await source.getMoodPlaylists(params)
        let playlists = Array((shelves.first?.playlists ?? []).prefix(2))
        let results = Slots<Result<RemotePlaylistDetail, Error>>(playlists.count)
        let source = self.source
        await runEach(playlists) { i, p in
            do { results.set(i, .success(try await source.getPlaylist(p.id))) } catch { results.set(i, .failure(error)) }
        }
        let ok = results.items.compactMap { r -> [Track]? in if case .success(let d)? = r { return d.tracks }; return nil }
        if ok.isEmpty { for case .failure(let e)? in results.items { throw e } }
        // YouTube's original title for the stats (never blank): fire and forget, an error does not stop the radio.
        if !title.jsTrimmed().isEmpty {
            let library = self.library
            Task { @DiscoveryActor in try? await library.saveMoodTitle(params, title) }
        }
        let tracks = shuffled(ok.flatMap { $0 }, random)
        let tr = translator()
        return Plan(context: PlayContext(type: .radio, id: "mood:\(params)", title: stationTitle(moodTitle(title, tr.language))),
                    seeds: PoolSeeds(tracks: tracks, artistIds: Self.artistIdsOf(tracks)), radioPool: tracks)
    }

    private func planFor(_ seed: RadioSeed) async throws -> Plan {
        switch seed {
        case .track(let track):
            return Plan(context: trackContext(track), seeds: PoolSeeds(tracks: [track], artistIds: Self.artistIdsOf([track])), first: track)
        case .artist(let id, let name):
            return Plan(context: PlayContext(type: .radio, id: "artist:\(id)", title: stationTitle(name)),
                        seeds: PoolSeeds(tracks: [], artistIds: [id]))
        case .tracks(let id, let title, let tracks):
            let mixed = shuffled(tracks, random)
            return Plan(context: PlayContext(type: .radio, id: "tracks:\(id)", title: stationTitle(title)),
                        seeds: PoolSeeds(tracks: mixed, artistIds: Self.artistIdsOf(mixed)))
        case .mine:
            return Plan(context: PlayContext(type: .radio, id: "mine", title: translator().t("radio.mine")), seeds: try await mineSeeds())
        case .mood(let params, let title):
            return try await moodPlan(params: params, title: title)
        }
    }

    /// A batch: pools from the seeds, blended by the slider, without the excluded or queued tracks. No track from
    /// incomplete pools (expired groups) throws: the missing candidates could give new tracks, it is retried.
    private func batch(_ seeds: PoolSeeds, count: Int, inQueue: [Track], history: [Track], radioPool: [Track]? = nil,
                       deadline: DiscoveryDeadline) async throws -> [Track] {
        let familiarity = try await readFamiliarity()
        let ex = try await exclusions(familiarity, inQueue)
        let gatherOpts = GatherOptions(far: Familiarity.poolWeights(familiarity).far > 0, timeoutMs: Self.groupTimeoutMs, deadline: deadline)
        var pools: GatheredPools
        if let radioPool {
            // The radio is ready: only similar and far are gathered; if they fail the radio stays.
            do {
                pools = try await gatherPools(source, seeds: PoolSeeds(tracks: [], artistIds: seeds.artistIds), options: gatherOpts)
            } catch {
                if radioPool.isEmpty { throw error }
                pools = GatheredPools(complete: false)
            }
            pools.radio = radioPool
        } else {
            pools = try await gatherPools(source, seeds: await withSeedTracks(seeds), options: gatherOpts)
        }
        let tracks = Blend.blendCandidates(pools.pools, Blend.Options(
            count: count, familiarity: familiarity, exclude: ex.exclude, excludeKeys: ex.excludeKeys,
            excludeArtists: ex.excludeArtists, random: random, history: history))
        if tracks.isEmpty && !pools.complete { throw GatherTimeoutError() }
        return tracks
    }

    /// Runs `work` with the gathering's deadline; when extendTimeoutMs expires it throws.
    private func bounded<T: Sendable>(_ work: @escaping @DiscoveryActor @Sendable (DiscoveryDeadline) async throws -> T) async throws -> T {
        try await Generated.settleWithin(Self.extendTimeoutMs, marginMs: Self.gatherMarginMs, work)
    }

    /// Original seed of a running radio: the remembered one, otherwise derived from the context id.
    private func originalSeeds(_ context: PlayContext, _ q: PlayQueue) async throws -> PoolSeeds {
        let id = context.id ?? ""
        if let known = remembered[id] { return known }
        if id.hasPrefix("track:") {
            let trackId = String(id.dropFirst("track:".count))
            if let t = q.original.first(where: { $0.id == trackId }) { return PoolSeeds(tracks: [t], artistIds: Self.artistIdsOf([t])) }
            return PoolSeeds(tracks: [], artistIds: [])
        }
        if id.hasPrefix("artist:") { return PoolSeeds(tracks: [], artistIds: [String(id.dropFirst("artist:".count))]) }
        if id == "mine" { return try await mineSeeds() }
        return PoolSeeds(tracks: [], artistIds: [])
    }

    /// Last context tracks, in play order: the new batch goes at the end, after them.
    private static func queueTail(_ q: PlayQueue) -> [Track] { backwardsFrom(q, q.order.count - 1, runHistory).reversed() }

    private func extendRadio(_ q: PlayQueue, _ context: PlayContext, _ inQueue: [Track], _ deadline: DiscoveryDeadline) async throws -> [Track] {
        let original = try await originalSeeds(context, q)
        let played = Self.backwardsFrom(q, q.index, Self.recentPlayed)
        var pick: [Track] = []
        if !original.tracks.isEmpty {
            let n = original.tracks.count
            let x = (random() * Double(n)).rounded(.down)
            let i = x.isFinite ? ((Int(max(0, min(x, 1e15))) % n) + n) % n : 0
            pick = [original.tracks[i]]
        }
        // First the artists just heard (the radio follows what is playing), then the original seed's.
        let seeds = PoolSeeds(tracks: pick + played, artistIds: DiscoveryPools.uniqueIds(Self.artistIdsOf(played) + original.artistIds))
        return try await batch(seeds, count: Self.nextBatch, inQueue: inQueue, history: Self.queueTail(q), deadline: deadline)
    }

    /// The next batch of a radio (context `radio`) or of autoplay (any other context).
    public func extend(_ q: PlayQueue) async throws -> QueueExtension {
        let context = q.context
        let autoplay = context?.type != .radio
        let inQueue = q.original + q.upNext + (q.current.map { [$0] } ?? [])
        return try await bounded { [self] deadline in
            if autoplay, try await library.setting(DiscoverySettings.autoplay) == "0" { return QueueExtension(tracks: [], autoplay: autoplay) }
            let tracks: [Track]
            if let context, context.type == .radio {
                tracks = try await extendRadio(q, context, inQueue, deadline)
            } else {
                let last = Self.backwardsFrom(q, q.order.count - 1, Self.autoplaySeeds)
                tracks = try await batch(PoolSeeds(tracks: last, artistIds: Self.artistIdsOf(last)), count: Self.nextBatch,
                                         inQueue: inQueue, history: Self.queueTail(q), deadline: deadline)
            }
            return QueueExtension(tracks: tracks, autoplay: autoplay)
        }
    }

    /// Starts a station. A radio from a track always starts: without network or when the limit expires only the seed
    /// stays. Throws when nothing was found.
    public func start(_ seed: RadioSeed) async throws -> StationStart {
        var fallback: StationStart?
        if case .track(let t) = seed { fallback = StationStart(tracks: [t], context: trackContext(t)) }
        let result: StationStart
        do {
            result = try await bounded { [self] deadline in
                let plan = try await planFor(seed)
                if let id = plan.context.id { remember(id, plan.seeds) }
                let first = plan.first.map { [$0] } ?? []
                let count = Self.firstBatch - first.count
                let tracks = try await batch(plan.seeds, count: count, inQueue: first, history: first, radioPool: plan.radioPool, deadline: deadline)
                return StationStart(tracks: first + tracks, context: plan.context)
            }
        } catch {
            if let fallback { return fallback }
            throw error
        }
        if !result.tracks.isEmpty { return result }
        if let fallback { return fallback }
        throw DiscoveryError.noTracks
    }
}
