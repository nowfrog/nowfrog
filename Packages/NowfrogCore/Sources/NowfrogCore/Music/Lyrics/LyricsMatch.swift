import Foundation

/// One LRCLIB result (`/api/get` or an element of `/api/search`).
public struct LrclibRecord: Decodable, Equatable, Sendable {
    public var id: Int
    public var trackName: String
    public var artistName: String
    public var albumName: String?
    public var duration: Double
    public var instrumental: Bool
    public var syncedLyrics: String?
    public var plainLyrics: String?
    public init(id: Int, trackName: String, artistName: String, albumName: String? = nil, duration: Double, instrumental: Bool,
                syncedLyrics: String?, plainLyrics: String?) {
        self.id = id; self.trackName = trackName; self.artistName = artistName; self.albumName = albumName
        self.duration = duration; self.instrumental = instrumental; self.syncedLyrics = syncedLyrics; self.plainLyrics = plainLyrics
    }
}

/// Choosing lyrics (SF `core/lyrics/match.ts`).
public enum LyricsMatch {
    public static let durationToleranceSec = 2.0
    /// "Not found" is retried after this time.
    public static let noneRetryMs: Int64 = 7 * 24 * 3600 * 1000

    /// Only results within ±2 s of the duration (if known, > 0); synced first, then plain, then instrumental; on a
    /// tie the closest duration wins. No candidate → none.
    public static func pick(_ results: [LrclibRecord], durationSec: Double) -> Lyrics {
        let known = durationSec > 0
        let gap = { (r: LrclibRecord) in known ? abs(r.duration - durationSec) : 0 }
        let candidates = results.filter { !known || gap($0) <= durationToleranceSec }
            .enumerated().sorted { gap($0.element) != gap($1.element) ? gap($0.element) < gap($1.element) : $0.offset < $1.offset }
            .map(\.element)
        for r in candidates {
            if let s = r.syncedLyrics, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lines = Lrc.parse(s)
                if !lines.isEmpty { return .synced(lines) }
            }
        }
        for r in candidates {
            if let p = r.plainLyrics, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .plain(p) }
        }
        if candidates.contains(where: \.instrumental) { return .instrumental }
        return .none
    }

    /// True if the lyrics must be fetched: nothing cached, or "none" saved at least 7 days ago.
    public static func shouldRefetch(_ cached: CachedLyrics?, now: Int64) -> Bool {
        guard let cached else { return true }
        return cached.lyrics == .none && now - cached.fetchedAt >= noneRetryMs
    }
}
