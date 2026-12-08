import Foundation

/// One synced line (SF `lyrics/lrc.ts` LyricLine).
public struct LyricLine: Codable, Equatable, Hashable, Sendable {
    public var timeMs: Int
    public var text: String
    public init(timeMs: Int, text: String) { self.timeMs = timeMs; self.text = text }

    private enum K: String, CodingKey { case timeMs, text }
    /// Like SF `isLyricLine`: any finite number is a time, the text must be a string.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let t = try c.decode(Double.self, forKey: .timeMs)
        // finite and in range (a corrupt cache row must not trap in Int(_:)); out of range = corrupt row
        guard t.isFinite, abs(t) < 1e12 else { throw DecodingError.dataCorruptedError(forKey: .timeMs, in: c, debugDescription: "out of range") }
        timeMs = Int((t + 0.5).rounded(.down))
        text = try c.decode(String.self, forKey: .text)
    }
}

/// SF `lyrics/match.ts` Lyrics.
public enum Lyrics: Equatable, Hashable, Sendable {
    case synced([LyricLine])
    case plain(String)
    case instrumental
    case none

    /// `lyrics_cache.kind`.
    public var kind: String {
        switch self {
        case .synced: "synced"
        case .plain: "plain"
        case .instrumental: "instrumental"
        case .none: "none"
        }
    }
}

/// SF `lyrics/load.ts` CachedLyrics.
public struct CachedLyrics: Equatable, Sendable {
    public var lyrics: Lyrics
    public var fetchedAt: Int64
    public init(lyrics: Lyrics, fetchedAt: Int64) { self.lyrics = lyrics; self.fetchedAt = fetchedAt }
}
