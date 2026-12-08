import Foundation

/// Reads for Settings › Export (SF `stats/queries.ts` historyPage).
extension MusicLibrary {
    /// One page of the listening history by id, oldest first; provisional rows (0 s, not counted) are left out.
    public func exportHistoryPage(afterId: Int64, limit: Int) async throws -> [ListenExportRow] {
        try await db.query("""
            SELECT p.id, p.started_at, t.title, t.artists_json, t.album, p.listened_sec, p.counted, p.skipped, p.context_type
            FROM plays p JOIN tracks t ON t.id = p.track_id
            WHERE p.id > ? AND (p.counted = 1 OR p.listened_sec > 0)
            ORDER BY p.id LIMIT ?
            """, [.int(afterId), .int(Int64(limit))]).map { r in
            let album = r["album"]?.string
            let context = r["context_type"]?.string
            return ListenExportRow(id: r["id"]?.int ?? 0, startedAt: r["started_at"]?.int ?? 0, title: r["title"]?.string ?? "",
                                   artists: Self.strings(r["artists_json"]?.string),
                                   album: album?.isEmpty == false ? album : nil, listenedSec: r["listened_sec"]?.double ?? 0,
                                   counted: r["counted"]?.int == 1, skipped: r["skipped"]?.int == 1,
                                   contextType: context?.isEmpty == false ? context : nil)
        }
    }
}
