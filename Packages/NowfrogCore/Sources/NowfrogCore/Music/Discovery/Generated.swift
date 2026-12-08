import Foundation

/// Content of a generated playlist, without the fields added when saving.
public struct GeneratedContent: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var tracks: [Track]
    public init(title: String, subtitle: String, tracks: [Track]) { self.title = title; self.subtitle = subtitle; self.tracks = tracks }
}

/// Dependencies of the generations (Weekly Discoveries, Daily Mixes).
public struct GenerationDeps: Sendable {
    public var source: any DiscoverySource
    public var library: any DiscoveryLibrary
    public var random: DiscoveryRandom
    /// Wall clock in milliseconds.
    public var now: @Sendable () -> Int64
    /// Texts of the generation ("Mix N").
    public var translator: SFTranslator
    /// When it fires, the gathering stops starting requests and uses the candidates already arrived.
    public var deadline: DiscoveryDeadline?
    public init(source: any DiscoverySource, library: any DiscoveryLibrary, random: @escaping DiscoveryRandom,
                now: @escaping @Sendable () -> Int64, translator: SFTranslator, deadline: DiscoveryDeadline? = nil) {
        self.source = source; self.library = library; self.random = random; self.now = now
        self.translator = translator; self.deadline = deadline
    }
}

/// SF generated.ts: settleWithin, fillDurations and the saved generated playlists.
public enum Generated {
    /// Maximum time of a generation (Weekly, the Daily Mixes, New Releases): beyond it, it counts as failed.
    public static let generationTimeoutMs: Double = 60_000
    /// The gathering closes this much earlier, so the candidates already arrived are used.
    public static let gatherMarginMs: Double = 10_000
    /// YouTube requests running at most during a generation.
    public static let maxBuildRequests = 3
    /// Maximum time for the chosen tracks' durations: it fits in the margin between the end of the gathering and the
    /// generation's limit, so durations never make a generation fail.
    public static let durationsTimeoutMs: Double = 8_000
    /// Tracks per durations request: when time runs out, the groups already arrived stay.
    static let durationsChunk = 10
    /// Durations asked at most per generation (getBasicInfo requests: a burst risks being blocked by YouTube). The
    /// other tracks stay at 0 (unknown duration).
    public static let maxDurationLookups = 30
    /// After a failed generation (error or timeout) it is not retried before this time (in-process memory).
    public static let retryAfterFailureMs: Int64 = 30 * 60 * 1000

    /// Tracks with their missing durations filled: only ids at 0, the first `maxDurationLookups` in the given order,
    /// in groups, within `timeoutMs`. A group that fails or is late stops the search; unanswered tracks stay at 0.
    /// Never throws.
    @DiscoveryActor
    public static func fillDurations(_ source: any TrackDurationSource, _ tracks: [Track], timeoutMs: Double = durationsTimeoutMs) async -> [Track] {
        var seen = Set<String>()
        let ids = Array(tracks.filter { $0.durationSec <= 0 }.map(\.id).filter { seen.insert($0).inserted }.prefix(maxDurationLookups))
        if ids.isEmpty { return tracks }
        var durations: [String: Int] = [:]
        let clock = DiscoveryTime.clock
        let end = clock.now() + timeoutMs
        var i = 0
        while i < ids.count {
            let left = end - clock.now()
            if left <= 0 { break }
            let chunk = Array(ids[i..<min(i + durationsChunk, ids.count)])
            let race = Future<[String: Int]?>()
            let timer = clock.schedule(after: left) { race.resolve(nil) }
            // Arrived after the limit: the answer (or error) is ignored.
            Task { @DiscoveryActor in
                do { race.resolve(try await source.getTrackDurations(chunk)) } catch { race.resolve(nil) }
            }
            let got = await race.value()
            timer.cancel()
            guard let got else { break }
            for (id, d) in got where d > 0 { durations[id] = d }
            i += durationsChunk
        }
        if durations.isEmpty { return tracks }
        return tracks.map { t in
            let d = t.durationSec > 0 ? 0 : (durations[t.id] ?? 0)
            var out = t
            if d > 0 { out.durationSec = d }
            return out
        }
    }

    /// Runs `work` within `ms`, otherwise throws `DiscoveryError.timeout`. The deadline fires `marginMs` before the
    /// limit (default 10 s; or when `work` ends or fails): the build closes its gathering and stops starting
    /// requests. The only time limit of the discovery: generations (60 s) and radio stations (20 s, margin 2 s).
    @DiscoveryActor
    public static func settleWithin<T: Sendable>(_ ms: Double, marginMs: Double = gatherMarginMs,
                                                 _ work: @escaping @DiscoveryActor @Sendable (DiscoveryDeadline) async throws -> T) async throws -> T {
        let deadline = DiscoveryDeadline()
        let clock = DiscoveryTime.clock
        let gatherTimer = clock.schedule(after: max(0, ms - marginMs)) { deadline.fire() }
        let outcome = Future<Result<T, Error>>()
        let guardTimer = clock.schedule(after: ms) { outcome.resolve(.failure(DiscoveryError.timeout)) }
        defer {
            gatherTimer.cancel()
            guardTimer.cancel()
            deadline.fire()
        }
        Task { @DiscoveryActor in
            do { outcome.resolve(.success(try await work(deadline))) } catch { outcome.resolve(.failure(error)) }
        }
        return try await outcome.value().get()
    }

    // MARK: saved generated playlists

    /// Builds running and last failures, per library object (SF WeakMaps).
    @DiscoveryActor
    final class Registry {
        final class Running: Sendable {
            let token = DiscoveryToken()
            let single: Task<GeneratedPlaylist?, Error>?
            let set: Task<[GeneratedPlaylist], Error>?
            init(single: Task<GeneratedPlaylist?, Error>? = nil, set: Task<[GeneratedPlaylist], Error>? = nil) {
                self.single = single; self.set = set
            }
        }
        var singles: [String: Running] = [:]
        var sets: [String: Running] = [:]
        /// Last failure by key (playlist id or `<prefix>:*` of a set).
        var failedAt: [String: Int64] = [:]

        private struct Slot { weak var owner: AnyObject?; let registry: Registry }
        private static var byLibrary: [ObjectIdentifier: Slot] = [:]

        /// Registry of `lib`; a dead library's slot (whose address may be reused) is replaced.
        static func of(_ lib: AnyObject) -> Registry {
            let key = ObjectIdentifier(lib)
            if let slot = byLibrary[key], slot.owner === lib { return slot.registry }
            byLibrary = byLibrary.filter { $0.value.owner != nil }
            let r = Registry()
            byLibrary[key] = Slot(owner: lib, registry: r)
            return r
        }

        func failedRecently(_ key: String, _ at: Int64) -> Bool {
            guard let last = failedAt[key] else { return false }
            return at - last < Generated.retryAfterFailureMs
        }

        func noteOutcome(_ key: String, failed: Bool, _ at: Int64) {
            failedAt[key] = failed ? at : nil
        }
    }

    public typealias Build = @DiscoveryActor @Sendable (DiscoveryDeadline) async throws -> GeneratedContent?
    public typealias BuildSet = @DiscoveryActor @Sendable (DiscoveryDeadline) async throws -> [GeneratedContent]

    /// Generated playlist `id` for period `periodKey`: the saved one if it has the same key, otherwise it is built and
    /// saved. If the build fails, times out, gives nil or no tracks, the previous one stays (even of another period),
    /// or nil if there is none. One build running per id; after a failure none for `retryAfterFailureMs`.
    @DiscoveryActor
    public static func ensureGenerated(_ lib: any GeneratedStore, id: String, periodKey: String,
                                       now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                                       timeoutMs: Double = generationTimeoutMs, _ build: @escaping Build) async throws -> GeneratedPlaylist? {
        let registry = Registry.of(lib)
        if let running = registry.singles[id]?.single { return try await running.value }
        let holder = Slots<Registry.Running>(1)
        let task = Task { @DiscoveryActor () throws -> GeneratedPlaylist? in
            defer { if let mine = holder.compact.first, registry.singles[id] === mine { registry.singles[id] = nil } }
            let saved = try await lib.generatedPlaylist(id)
            if saved?.periodKey == periodKey || registry.failedRecently(id, now()) { return saved }
            let content: GeneratedContent?
            do {
                content = try await settleWithin(timeoutMs, build)
            } catch {
                registry.noteOutcome(id, failed: true, now())
                return saved
            }
            registry.noteOutcome(id, failed: false, now())
            guard let content, !content.tracks.isEmpty else { return saved }
            let p = GeneratedPlaylist(id: id, title: content.title, subtitle: content.subtitle, periodKey: periodKey,
                                      tracks: content.tracks, generatedAt: now())
            try await lib.saveGeneratedPlaylist(p)
            return p
        }
        let running = Registry.Running(single: task)
        holder.set(0, running)
        registry.singles[id] = running
        return try await task.value
    }

    /// Saved playlists `<prefix>:1`, `<prefix>:2`… while they exist and have the first one's key. Read only: the
    /// Home also uses it to show the saved Mixes at once (storedDiscovery).
    public static func readSet(_ lib: any GeneratedStore, prefix: String, max: Int) async throws -> [GeneratedPlaylist] {
        var out: [GeneratedPlaylist] = []
        var n = 1
        while n <= max {
            guard let p = try await lib.generatedPlaylist("\(prefix):\(n)") else { break }
            if let first = out.first, p.periodKey != first.periodKey { break }
            out.append(p)
            n += 1
        }
        return out
    }

    /// Set of playlists generated together (Daily Mixes), saved as `<prefix>:1…<prefix>:max` with the same key. Same
    /// key → the saved ones; otherwise the set is built: playlists without tracks are skipped (the others move up),
    /// those beyond the new number are deleted. Failure, timeout or no tracks → the previous set stays. `<prefix>:1`
    /// is saved last: until it has the new key, the set counts as to be redone. After a failure no build for
    /// `retryAfterFailureMs`.
    @DiscoveryActor
    public static func ensureGeneratedSet(_ lib: any GeneratedStore, prefix: String, max: Int, periodKey: String,
                                          now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                                          timeoutMs: Double = generationTimeoutMs, _ build: @escaping BuildSet) async throws -> [GeneratedPlaylist] {
        let registry = Registry.of(lib)
        if let running = registry.sets[prefix]?.set { return try await running.value }
        let holder = Slots<Registry.Running>(1)
        let task = Task { @DiscoveryActor () throws -> [GeneratedPlaylist] in
            defer { if let mine = holder.compact.first, registry.sets[prefix] === mine { registry.sets[prefix] = nil } }
            let saved = try await readSet(lib, prefix: prefix, max: max)
            let failureKey = "\(prefix):*"
            if (saved.first?.periodKey == periodKey) || registry.failedRecently(failureKey, now()) { return saved }
            let contents: [GeneratedContent]
            do {
                contents = try await settleWithin(timeoutMs, build)
            } catch {
                registry.noteOutcome(failureKey, failed: true, now())
                return saved
            }
            registry.noteOutcome(failureKey, failed: false, now())
            let generatedAt = now()
            let fresh = contents.filter { !$0.tracks.isEmpty }.prefix(Swift.max(0, max)).enumerated().map { i, c in
                GeneratedPlaylist(id: "\(prefix):\(i + 1)", title: c.title, subtitle: c.subtitle, periodKey: periodKey,
                                  tracks: c.tracks, generatedAt: generatedAt)
            }
            if fresh.isEmpty { return saved }
            var n = fresh.count + 1
            while n <= max {
                try await lib.deleteGeneratedPlaylist("\(prefix):\(n)")
                n += 1
            }
            for p in fresh.reversed() { try await lib.saveGeneratedPlaylist(p) }
            return fresh
        }
        let running = Registry.Running(set: task)
        holder.set(0, running)
        registry.sets[prefix] = running
        return try await task.value
    }
}
