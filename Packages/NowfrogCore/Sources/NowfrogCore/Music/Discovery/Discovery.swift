import Foundation

/// Generated playlists and New Releases already saved (SF `StoredDiscovery`).
public struct StoredDiscovery: Equatable, Sendable {
    public var weekly: GeneratedPlaylist?
    public var mixes: [GeneratedPlaylist]
    public var releases: [NewRelease]
    public init(weekly: GeneratedPlaylist?, mixes: [GeneratedPlaylist], releases: [NewRelease]) {
        self.weekly = weekly; self.mixes = mixes; self.releases = releases
    }
}

/// Facade of the discovery (SF index.ts `createDiscovery`): radio stations and generated playlists. Generations run in
/// the background (callers need not wait for them to show the UI): each one ends within 60 s and makes at most 3
/// YouTube requests at a time; if it fails the previous result stays and it is not retried for 30 minutes.
@DiscoveryActor
public final class Discovery {
    /// Key in app_state of the day's New Releases: JSON `{ periodKey, releases }`.
    public static let newReleasesCacheKey = "cache.newReleases"

    public let stations: Stations
    private let feed: any DiscoveryFeed
    private let source: ArtistCachedSource
    private let library: any DiscoveryStore
    private let random: DiscoveryRandom
    private let now: @Sendable () -> Int64
    private let calendar: Calendar
    private let translator: @Sendable () -> SFTranslator

    private var pendingReleases: Task<[NewRelease], Error>?
    private var pendingToken: DiscoveryToken?
    /// Last failed or partial (no grid) attempt: for retryAfterFailureMs it is not retried.
    private var releasesFailedAt: Int64?
    /// Last partial result, shown during the pause after the failure.
    private var partialReleases: ReleasesCache?
    /// Changes at every invalidateNewReleases: a computation started before writes no cache and no pause.
    private var releasesEpoch = 0

    struct ReleasesCache: Codable, Equatable, Sendable {
        var periodKey: String
        var releases: [NewRelease]
    }

    /// - Parameters:
    ///   - translator: the active language's translator, read at every generation and station start.
    ///   - calendar: local calendar (time zone) of the period keys and of the release year.
    public init(source: any DiscoveryFeed, library: any DiscoveryStore, translator: @escaping @Sendable () -> SFTranslator,
                random: @escaping DiscoveryRandom = systemDiscoveryRandom,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                calendar: Calendar = .current) {
        feed = source
        self.library = library
        self.random = random
        self.now = now
        self.calendar = calendar
        self.translator = translator
        // Artist pages shared by stations and generations (the Mixes and the Weekly often open the same ones).
        let cached = ArtistCachedSource(source, now: { Double(now()) })
        self.source = cached
        stations = Stations(source: cached, library: library, translator: translator, random: random, now: now, sourceIsCached: true)
    }

    private func generationDeps(_ deadline: DiscoveryDeadline) -> GenerationDeps {
        GenerationDeps(source: source, library: library, random: random, now: now, translator: translator(), deadline: deadline)
    }

    nonisolated static func parseReleasesCache(_ raw: String?) -> ReleasesCache? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ReleasesCache.self, from: data)
    }

    /// Weekly Discoveries (stable Monday to Sunday, local time); nil if there never were any.
    public func weekly() async throws -> GeneratedPlaylist? {
        let periodKey = DiscoveryPeriods.weekly(DiscoveryPeriods.date(now()), calendar: calendar)
        return try await Generated.ensureGenerated(library, id: Weekly.id, periodKey: periodKey, now: now) { [self] deadline in
            let tr = translator()
            let tracks = try await Weekly.build(generationDeps(deadline))
            return GeneratedContent(title: tr.t("home.weekly.title"), subtitle: Weekly.subtitle(tracks.count, tr), tracks: tracks)
        }
    }

    /// Daily Mixes `daily:1…daily:4` of the day (regenerated together when the day changes); [] if none.
    public func dailyMixes() async throws -> [GeneratedPlaylist] {
        let periodKey = DiscoveryPeriods.daily(DiscoveryPeriods.date(now()), calendar: calendar)
        return try await Generated.ensureGeneratedSet(library, prefix: DailyMixes.prefix, max: DailyMixes.maxMixes, periodKey: periodKey,
                                                      now: now) { [self] deadline in
            try await DailyMixes.build(generationDeps(deadline)).map(\.content)
        }
    }

    /// The day's New Releases (cached in app_state).
    public func newReleases() async throws -> [NewRelease] {
        if let pending = pendingReleases { return try await pending.value }
        let token = DiscoveryToken()
        let task = Task { @DiscoveryActor [self] () throws -> [NewRelease] in
            defer { if pendingToken === token { pendingReleases = nil; pendingToken = nil } }
            return try await loadNewReleases()
        }
        pendingReleases = task
        pendingToken = token
        return try await task.value
    }

    /// The followed artists changed (first launch): the day's New Releases cache no longer holds (nor the pause after a
    /// failure); the next newReleases() recomputes them.
    public func invalidateNewReleases() async throws {
        releasesEpoch += 1
        releasesFailedAt = nil
        partialReleases = nil
        pendingReleases = nil
        pendingToken = nil
        // An unreadable value = no cache (parseReleasesCache), also for storedDiscovery.
        try await library.setSetting(Self.newReleasesCacheKey, "")
    }

    private struct NewReleasesAdapter: NewReleasesSource {
        let feed: any DiscoveryFeed
        let cached: ArtistCachedSource
        func getNewReleases() async throws -> [AlbumSummary] { try await feed.getNewReleases() }
        func getArtist(_ artistId: String, options: ArtistOptions?) async throws -> ArtistDetail {
            try await cached.getArtist(artistId, options: options)
        }
    }

    private func loadNewReleases() async throws -> [NewRelease] {
        let epoch = releasesEpoch
        let today = DiscoveryPeriods.date(now())
        let periodKey = DiscoveryPeriods.daily(today, calendar: calendar)
        let cached = Self.parseReleasesCache(try await library.setting(Self.newReleasesCacheKey))
        if let cached, cached.periodKey == periodKey { return cached.releases }
        let fallback = partialReleases?.periodKey == periodKey ? partialReleases?.releases ?? [] : cached?.releases ?? []
        if let failed = releasesFailedAt, now() - failed < Generated.retryAfterFailureMs { return fallback }
        let result: NewReleases.Collected
        do {
            let adapter = NewReleasesAdapter(feed: feed, cached: source)
            let library = self.library, calendar = self.calendar
            result = try await Generated.settleWithin(Generated.generationTimeoutMs) { deadline in
                try await NewReleases.collect(source: adapter, library: library, deadline: deadline, now: today, calendar: calendar)
            }
        } catch {
            if epoch == releasesEpoch { releasesFailedAt = now() }
            return fallback
        }
        // Without artists there is nothing to remember: as soon as the user picks them it is recomputed.
        if result.noArtists || epoch != releasesEpoch { return result.releases }
        // Without the grid the result is partial: shown, but retried (after the pause).
        if !result.complete {
            releasesFailedAt = now()
            partialReleases = ReleasesCache(periodKey: periodKey, releases: result.releases)
            return result.releases
        }
        releasesFailedAt = nil
        partialReleases = nil
        let json = String(data: try JSONEncoder().encode(ReleasesCache(periodKey: periodKey, releases: result.releases)), encoding: .utf8) ?? ""
        try await library.setSetting(Self.newReleasesCacheKey, json)
        return result.releases
    }

    /// What is already saved, read at once without generating anything (even of a past period): the Home shows it
    /// while weekly(), dailyMixes() and newReleases() possibly regenerate in the background.
    public nonisolated static func stored(_ library: any DiscoveryStore) async throws -> StoredDiscovery {
        let weekly = try await library.generatedPlaylist(Weekly.id)
        let mixes = try await Generated.readSet(library, prefix: DailyMixes.prefix, max: DailyMixes.maxMixes)
        let raw = try await library.setting(newReleasesCacheKey)
        return StoredDiscovery(weekly: weekly, mixes: mixes, releases: parseReleasesCache(raw)?.releases ?? [])
    }
}

/// SF `createDiscovery`.
@DiscoveryActor
public func createDiscovery(source: any DiscoveryFeed, library: any DiscoveryStore, translator: @escaping @Sendable () -> SFTranslator,
                            random: @escaping DiscoveryRandom = systemDiscoveryRandom,
                            now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                            calendar: Calendar = .current) -> Discovery {
    Discovery(source: source, library: library, translator: translator, random: random, now: now, calendar: calendar)
}

/// SF `storedDiscovery`.
public func storedDiscovery(_ library: any DiscoveryStore) async throws -> StoredDiscovery {
    try await Discovery.stored(library)
}
