import Foundation

/// Radio candidates, from the closest to the farthest from the user's taste (SF pools.ts).
public struct Pools: Equatable, Sendable {
    public var radio: [Track]
    public var similar: [Track]
    public var far: [Track]
    public init(radio: [Track] = [], similar: [Track] = [], far: [Track] = []) { self.radio = radio; self.similar = similar; self.far = far }
}

/// Pools gathered by gatherPools: `complete` false when a group closed with requests skipped or still running.
public struct GatheredPools: Equatable, Sendable {
    public var radio: [Track]
    public var similar: [Track]
    public var far: [Track]
    public var complete: Bool
    public init(radio: [Track] = [], similar: [Track] = [], far: [Track] = [], complete: Bool) {
        self.radio = radio; self.similar = similar; self.far = far; self.complete = complete
    }
    public var pools: Pools { Pools(radio: radio, similar: similar, far: far) }
}

/// No answer in time: every pool empty with requests skipped or still running when its group closed. Not an empty
/// answer (the network is slow): the caller retries later.
public struct GatherTimeoutError: Error, Equatable, Sendable {
    public init() {}
}

/// Seeds of a gathering.
public struct PoolSeeds: Equatable, Sendable {
    public var tracks: [Track]
    public var artistIds: [String]
    public init(tracks: [Track], artistIds: [String]) { self.tracks = tracks; self.artistIds = artistIds }
}

public struct GatherOptions: Sendable {
    public var far: Bool
    public var timeoutMs: Double
    public var deadline: DiscoveryDeadline?
    public init(far: Bool, timeoutMs: Double, deadline: DiscoveryDeadline? = nil) { self.far = far; self.timeoutMs = timeoutMs; self.deadline = deadline }
}

public enum DiscoveryPools {
    /// Artist pages of the discovery: without the top tracks' durations (one request more per page). The generated
    /// playlists then fill only the durations of the chosen tracks (fillDurations).
    public static let discoveryArtist = ArtistOptions(topTrackDurations: false)

    public static let defaultArtistTtlMs: Double = 6 * 60 * 60 * 1000
    public static let defaultArtistMax = 200

    /// Seed tracks for YouTube Music's radio.
    static let maxRadioSeeds = 3
    /// Seed artists whose similar artists are looked at.
    static let maxSeedArtists = 3
    /// Similar (and far) artists whose top tracks are taken.
    static let maxSimilar = 6
    static let maxFar = 6
    /// Requests to the source in parallel during a gathering.
    static let maxParallel = 3

    /// Distinct non-empty ids, in order of first appearance.
    public static func uniqueIds(_ ids: [String?]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for case let id? in ids where !id.isEmpty && seen.insert(id).inserted { out.append(id) }
        return out
    }

    /// Alternates the lists' items (the first of each, then the second…).
    public static func interleave<T>(_ lists: [[T]]) -> [T] {
        var out: [T] = []
        let longest = lists.map(\.count).max() ?? 0
        for i in 0..<max(0, longest) { for l in lists where i < l.count { out.append(l[i]) } }
        return out
    }

    /// Up to `max` distinct artists, in turn from the lists, skipping the excluded.
    static func pickArtists(_ lists: [[ArtistSummary]], _ exclude: Set<String>, _ max: Int) -> [ArtistSummary] {
        var seen = exclude
        var out: [ArtistSummary] = []
        for a in interleave(lists) {
            if out.count >= max { break }
            if a.id.isEmpty || seen.contains(a.id) { continue }
            seen.insert(a.id)
            out.append(a)
        }
        return out
    }
}

/// Runs at most `max` functions at a time (SF `limiter`); once closed, the waiting ones never start (they throw).
@DiscoveryActor
public final class Limiter {
    private let max: Int
    private var active = 0
    private var closed = false
    private var waiting: [CheckedContinuation<Void, Error>] = []

    public init(max: Int) { self.max = max }

    public func run<T: Sendable>(_ fn: @DiscoveryActor () async throws -> T) async throws -> T {
        if active < max {
            if closed { throw DiscoveryError.gatherClosed }
            active += 1
        } else {
            // Resumed by `next` with the slot already counted, or with an error once closed.
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in waiting.append(c) }
        }
        defer { next() }
        return try await fn()
    }

    private func next() {
        active -= 1
        guard !waiting.isEmpty else { return }
        let c = waiting.removeFirst()
        if closed {
            c.resume(throwing: DiscoveryError.gatherClosed)
        } else {
            active += 1
            c.resume()
        }
    }

    /// The waiting functions are rejected without starting.
    public func close() {
        closed = true
        let w = waiting
        waiting = []
        for c in w { c.resume(throwing: DiscoveryError.gatherClosed) }
    }
}

/// SF `throttled`: a source that makes at most `max` requests at a time; `close()` rejects the waiting ones without
/// starting them (end of a generation).
@DiscoveryActor
public final class ThrottledSource: DiscoverySource {
    private let base: any DiscoverySource
    private let lim: Limiter

    public init(_ base: any DiscoverySource, max: Int) { self.base = base; lim = Limiter(max: max) }

    public func close() { lim.close() }

    public func getRadio(_ seedTrackId: String, limit: Int?) async throws -> [Track] {
        try await lim.run { try await self.base.getRadio(seedTrackId, limit: limit) }
    }
    public func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail {
        try await lim.run { try await self.base.getArtist(artistId, options: options) }
    }
    public func getCharts(_ country: ChartCountry) async throws -> Charts {
        try await lim.run { try await self.base.getCharts(country) }
    }
    public func getPlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail {
        try await lim.run { try await self.base.getPlaylist(id, limit: limit) }
    }
    public func getMoodPlaylists(_ params: String) async throws -> [MoodShelf] {
        try await lim.run { try await self.base.getMoodPlaylists(params) }
    }
    public func getTrackDurations(_ ids: [String]) async throws -> [String: Int] {
        try await lim.run { try await self.base.getTrackDurations(ids) }
    }
}

/// SF `withArtistCache`: artist details in memory (TTL and a maximum number of entries, the least recently used goes
/// out). Running requests are shared too; an error does not stay cached. Other calls pass through. Only for the
/// discovery: pages are always asked with `discoveryArtist` (no durations) and the key is just the id.
@DiscoveryActor
public final class ArtistCachedSource: DiscoverySource {
    private final class Entry: Sendable {
        let at: Double
        let task: Task<ArtistDetail, Error>
        init(at: Double, task: Task<ArtistDetail, Error>) { self.at = at; self.task = task }
    }

    private let base: any DiscoverySource
    private let ttlMs: Double
    private let max: Int
    private let now: @Sendable () -> Double
    /// Least recently used first.
    private var order: [String] = []
    private var cache: [String: Entry] = [:]

    public init(_ base: any DiscoverySource, ttlMs: Double = DiscoveryPools.defaultArtistTtlMs, max: Int = DiscoveryPools.defaultArtistMax,
                now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.base = base; self.ttlMs = ttlMs; self.max = max; self.now = now
    }

    private func remove(_ id: String) {
        cache[id] = nil
        order.removeAll { $0 == id }
    }

    public func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail {
        let id = artistId
        let hit = cache[id]
        remove(id)
        if let hit, now() - hit.at < ttlMs {
            cache[id] = hit
            order.append(id) // at the end: recently used
            return try await hit.task.value
        }
        let base = self.base
        let entryBox = Slots<Entry>(1)
        let task = Task { @DiscoveryActor [weak self] in
            do {
                return try await base.getArtist(id, options: DiscoveryPools.discoveryArtist)
            } catch {
                if let self, let mine = entryBox.compact.first, self.cache[id] === mine { self.remove(id) }
                throw error
            }
        }
        let entry = Entry(at: now(), task: task)
        entryBox.set(0, entry)
        cache[id] = entry
        order.append(id)
        while cache.count > max, let oldest = order.first { remove(oldest) }
        return try await task.value
    }

    public func getRadio(_ seedTrackId: String, limit: Int?) async throws -> [Track] { try await base.getRadio(seedTrackId, limit: limit) }
    public func getCharts(_ country: ChartCountry) async throws -> Charts { try await base.getCharts(country) }
    public func getPlaylist(_ id: String, limit: Int?) async throws -> RemotePlaylistDetail { try await base.getPlaylist(id, limit: limit) }
    public func getMoodPlaylists(_ params: String) async throws -> [MoodShelf] { try await base.getMoodPlaylists(params) }
    public func getTrackDurations(_ ids: [String]) async throws -> [String: Int] { try await base.getTrackDurations(ids) }
}

extension DiscoverySource {
    public func getRadio(_ seedTrackId: String) async throws -> [Track] { try await getRadio(seedTrackId, limit: nil) }
    public func getPlaylist(_ id: String) async throws -> RemotePlaylistDetail { try await getPlaylist(id, limit: nil) }
    public func getArtist(_ artistId: String) async throws -> ArtistDetail { try await getArtist(artistId, options: nil) }
}

/// Group of requests: once closed it no longer waits and starts no new requests.
@DiscoveryActor
final class GatherGroup {
    var closed = false
}

@DiscoveryActor
private final class GatherState {
    var succeeded = 0
    /// A group closed (time or deadline) with requests skipped or running.
    var incomplete = false
    var errors: [Error] = []
}

private struct SimilarResult: Sendable {
    var tracks: [Track]
    var details: [ArtistDetail]
    var near: Set<String>
}

/// SF `gatherPools`: gathers the candidate pools:
/// - radio: YouTube Music's radio of up to 3 seed tracks;
/// - similar: up to 3 seed artists → up to 6 of their similar artists → their top tracks;
/// - far (only with `far`): the similar artists' similar artists, not seeds or similar → 6 artists → top tracks.
/// Every group has `timeoutMs` (the far group from when the similar group closed); when it expires, or when the
/// deadline fires, the group stops waiting and starting requests and keeps what arrived. At most 3 requests in
/// parallel. A failed request counts as empty; if all fail (no network) it throws the first error. A group closed
/// before its requests finished makes the pools incomplete (`complete: false`); if moreover all pools are empty it
/// throws GatherTimeoutError (slow network: not an empty answer).
@DiscoveryActor
public func gatherPools(_ source: any DiscoverySource, seeds: PoolSeeds, options opts: GatherOptions) async throws -> GatheredPools {
    let limit = Limiter(max: DiscoveryPools.maxParallel)
    let state = GatherState()
    let clock = DiscoveryTime.clock

    /// A request of a group; nil if it fails or if the group was already closed when its turn came.
    @DiscoveryActor @Sendable func call<T: Sendable>(_ g: GatherGroup, _ fn: @escaping @DiscoveryActor @Sendable () async throws -> T) async -> T? {
        do {
            let v: T? = try await limit.run { () async throws -> T? in
                if g.closed { return nil }
                return try await fn()
            }
            guard let v else { return nil }
            state.succeeded += 1
            return v
        } catch {
            state.errors.append(error)
            return nil
        }
    }

    /// Runs `work` until it finishes, timeoutMs expires or the deadline fires; then `collect()` gives the pool.
    @DiscoveryActor func runGroup<R: Sendable>(_ work: @escaping @DiscoveryActor @Sendable (GatherGroup) async -> Void,
                               _ collect: @escaping @DiscoveryActor @Sendable () -> R) -> Future<R> {
        let g = GatherGroup()
        let result = Future<R>()
        let timerBox = Slots<DiscoveryTimer>(1)
        let finish: @DiscoveryActor @Sendable (Bool) -> Void = { done in
            if g.closed { return }
            g.closed = true
            if !done { state.incomplete = true }
            timerBox.compact.first?.cancel()
            result.resolve(collect())
        }
        timerBox.set(0, clock.schedule(after: opts.timeoutMs) { finish(false) })
        opts.deadline?.onFire { finish(false) }
        Task { @DiscoveryActor in
            await work(g)
            finish(true)
        }
        return result
    }

    var radioSeeds: [Track] = []
    for t in seeds.tracks {
        if radioSeeds.count >= DiscoveryPools.maxRadioSeeds { break }
        if !t.id.isEmpty && !radioSeeds.contains(where: { $0.id == t.id }) { radioSeeds.append(t) }
    }
    let seedArtistIds = Array(DiscoveryPools.uniqueIds(seeds.artistIds).prefix(DiscoveryPools.maxSeedArtists))

    let radioLists = Slots<[Track]>(radioSeeds.count)
    let radio = runGroup({ g in
        await runEach(radioSeeds) { i, t in
            if let r = await call(g, { try await source.getRadio(t.id) }) { radioLists.set(i, r) }
        }
    }, { DiscoveryPools.interleave(radioLists.compact) })

    let seedSimilar = Slots<[ArtistSummary]>(seedArtistIds.count)
    let similarDetails = Slots<ArtistDetail>(0)
    let similar = runGroup({ g in
        await runEach(seedArtistIds) { i, id in
            if let d = await call(g, { try await source.getArtist(id, options: DiscoveryPools.discoveryArtist) }) { seedSimilar.set(i, d.similar) }
        }
        if g.closed { return }
        let chosen = DiscoveryPools.pickArtists(seedSimilar.compact, Set(seedArtistIds), DiscoveryPools.maxSimilar)
        similarDetails.resize(chosen.count)
        await runEach(chosen) { i, a in
            if let d = await call(g, { try await source.getArtist(a.id, options: DiscoveryPools.discoveryArtist) }) { similarDetails.set(i, d) }
        }
    }, { () -> SimilarResult in
        let details = similarDetails.compact
        // For the far pool: seeds and all the seeds' similar artists are already "near".
        let near = Set(seedArtistIds + seedSimilar.compact.flatMap { $0.map(\.id) })
        return SimilarResult(tracks: DiscoveryPools.interleave(details.map(\.topTracks)), details: details, near: near)
    })

    let far: Task<[Track], Never>? = opts.far ? Task { @DiscoveryActor in
        let s = await similar.value()
        let chosen = DiscoveryPools.pickArtists(s.details.map(\.similar), s.near, DiscoveryPools.maxFar)
        let farDetails = Slots<ArtistDetail>(chosen.count)
        return await runGroup({ g in
            await runEach(chosen) { i, a in
                if let d = await call(g, { try await source.getArtist(a.id, options: DiscoveryPools.discoveryArtist) }) { farDetails.set(i, d) }
            }
        }, { DiscoveryPools.interleave(farDetails.compact.map(\.topTracks)) }).value()
    } : nil

    let radioPool = await radio.value()
    let similarPool = await similar.value().tracks
    let farPool = await far?.value ?? []
    limit.close()
    let empty = radioPool.isEmpty && similarPool.isEmpty && farPool.isEmpty
    if empty && state.incomplete { throw GatherTimeoutError() }
    if state.succeeded == 0, let first = state.errors.first { throw first }
    return GatheredPools(radio: radioPool, similar: similarPool, far: farPool, complete: !state.incomplete)
}
