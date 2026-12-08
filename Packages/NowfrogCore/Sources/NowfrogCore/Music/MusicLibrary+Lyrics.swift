import Foundation

/// Lyrics cache (SF library.ts getCachedLyrics / saveLyrics): payload JSON as SF writes it.
extension MusicLibrary {
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }

    static func encodeLyrics(_ l: Lyrics) -> String? {
        switch l {
        case .synced(let lines): (try? encoder().encode(lines)).flatMap { String(data: $0, encoding: .utf8) }
        case .plain(let text): (try? encoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) }
        case .instrumental, .none: nil
        }
    }

    /// Rebuilds a cache row; nil when the kind or the payload is not valid (the lyrics are fetched again).
    static func decodeLyrics(kind: String, payload: String?) -> Lyrics? {
        if kind == "instrumental" { return .instrumental }
        if kind == "none" { return Lyrics.none }
        guard let payload else { return nil }
        let data = Data(payload.utf8)
        switch kind {
        case "synced": return (try? JSONDecoder().decode([LyricLine].self, from: data)).map { .synced($0) }
        case "plain": return (try? JSONDecoder().decode(String.self, from: data)).map { .plain($0) }
        default: return nil
        }
    }

    public func cachedLyrics(_ trackId: String) async throws -> CachedLyrics? {
        guard let r = try await db.query("SELECT kind, payload, fetched_at FROM lyrics_cache WHERE track_id = ?", [.text(trackId)]).first,
              let lyrics = Self.decodeLyrics(kind: r["kind"]?.string ?? "", payload: r["payload"]?.string) else { return nil }
        return CachedLyrics(lyrics: lyrics, fetchedAt: r["fetched_at"]?.int ?? 0)
    }

    public func saveLyrics(_ trackId: String, _ lyrics: Lyrics) async throws {
        try await db.execute("""
            INSERT INTO lyrics_cache (track_id, kind, payload, fetched_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET kind = excluded.kind, payload = excluded.payload, fetched_at = excluded.fetched_at
            """, [.text(trackId), .text(lyrics.kind), Self.opt(Self.encodeLyrics(lyrics)), .int(now())])
    }
}
