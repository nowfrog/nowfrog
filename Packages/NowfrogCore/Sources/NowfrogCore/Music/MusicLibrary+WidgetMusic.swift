import Foundation

/// The reads behind the music widgets' shelf (`WidgetMusicShelfBuilder`): plays per context, the albums' names and
/// covers, Liked Songs' newest cover. Read-only.
extension MusicLibrary {
    /// Plays per context from `sinceMs` on (each context once: its latest start and how many plays), newest first.
    /// Only the contexts a widget can start again: Liked Songs, playlists, albums and mixes.
    public func widgetContextPlays(sinceMs: Int64, limit: Int = 200) async throws -> [WidgetMusicShelfBuilder.ContextPlay] {
        let types = [ContextType.liked, .playlist, .album, .mix].map { SQLValue.text($0.rawValue) }
        let rows = try await db.query("""
            SELECT context_type, context_id, MAX(started_at) AS last, COUNT(*) AS n
            FROM plays INDEXED BY plays_started_at
            WHERE started_at >= ? AND context_type IN (?, ?, ?, ?)
            GROUP BY context_type, context_id ORDER BY last DESC LIMIT ?
            """, [.int(sinceMs)] + types + [.int(Int64(limit))])
        return rows.compactMap { r in
            guard let type = r["context_type"]?.string else { return nil }
            return WidgetMusicShelfBuilder.ContextPlay(type: type, id: r["context_id"]?.string, last: r["last"]?.int ?? 0,
                                                       plays: Int(r["n"]?.int ?? 0))
        }
    }

    /// Name, artist and cover of each album: the saved album's, else from a track of it the library knows.
    public func widgetAlbums(_ ids: [String]) async throws -> [String: WidgetMusicShelfBuilder.AlbumInfo] {
        var out: [String: WidgetMusicShelfBuilder.AlbumInfo] = [:]
        for id in Set(ids) {
            if let r = try await db.query("SELECT title, artists_json, artwork_url FROM saved_albums WHERE album_id = ?",
                                          [.text(id)]).first, let title = r["title"]?.string, !title.isEmpty {
                out[id] = .init(title: title, artist: Self.strings(r["artists_json"]?.string).joined(separator: ", "),
                                artwork: r["artwork_url"]?.string)
                continue
            }
            if let r = try await db.query("""
                SELECT album, artists_json, artwork_url FROM tracks
                WHERE album_id = ? AND album IS NOT NULL AND album != '' ORDER BY artwork_url IS NULL LIMIT 1
                """, [.text(id)]).first, let title = r["album"]?.string {
                out[id] = .init(title: title, artist: Self.strings(r["artists_json"]?.string).first ?? "",
                                artwork: r["artwork_url"]?.string)
            }
        }
        return out
    }

    /// The cover of the newest liked track that has one.
    public func widgetLikedArtwork() async throws -> String? {
        try await db.query("""
            SELECT t.artwork_url FROM liked_tracks l JOIN tracks t ON t.id = l.track_id
            WHERE t.artwork_url IS NOT NULL AND t.artwork_url != '' ORDER BY l.liked_at DESC, l.rowid DESC LIMIT 1
            """).first?["artwork_url"]?.string
    }
}
