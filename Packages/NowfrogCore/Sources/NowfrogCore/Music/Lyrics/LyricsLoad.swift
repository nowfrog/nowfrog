import Foundation

/// Result for the lyrics view: `error` = nothing cached and no network ("Lyrics not available offline").
public enum LyricsLoad: Equatable, Sendable {
    case ready(Lyrics)
    case error
}

/// What loading lyrics needs: cache (library), LRCLIB and clock.
public struct LyricsLoadDeps: Sendable {
    public var cached: @Sendable (String) async throws -> CachedLyrics?
    /// Throws on no network, timeout or repeated 429/503: nothing is saved then.
    public var fetch: @Sendable (Track, Double) async throws -> Lyrics
    public var save: @Sendable (String, Lyrics) async throws -> Void
    public var now: @Sendable () -> Int64
    public init(cached: @escaping @Sendable (String) async throws -> CachedLyrics?, fetch: @escaping @Sendable (Track, Double) async throws -> Lyrics,
                save: @escaping @Sendable (String, Lyrics) async throws -> Void, now: @escaping @Sendable () -> Int64) {
        self.cached = cached; self.fetch = fetch; self.save = save; self.now = now
    }
}

/// Loading lyrics (SF `core/lyrics/load.ts`).
public enum LyricsLoader {
    /// Duration sent to LRCLIB: the track's if known, else the player's, else 0 (LRCLIB searches without it).
    public static func durationSec(track: Double, player: Double) -> Double {
        if track > 0 { return track }
        if player.isFinite, player > 0 { return player }
        return 0
    }

    /// Cache first, then network. A valid cache (also "instrumental" or a recent "not found") is used without
    /// requests; with no cache or a "not found" at least 7 days old the lyrics are fetched and saved. If the network
    /// fails the old "not found" stays, if any; otherwise `error`. An unreadable cache counts as absent; a failed save
    /// does not change what is shown.
    public static func load(_ deps: LyricsLoadDeps, _ track: Track, durationSec: Double) async -> LyricsLoad {
        let cached = try? await deps.cached(track.id)
        if let cached, !LyricsMatch.shouldRefetch(cached, now: deps.now()) { return .ready(cached.lyrics) }
        let fresh: Lyrics
        do { fresh = try await deps.fetch(track, durationSec) } catch { return cached.map { .ready($0.lyrics) } ?? .error }
        try? await deps.save(track.id, fresh)
        return .ready(fresh)
    }
}
