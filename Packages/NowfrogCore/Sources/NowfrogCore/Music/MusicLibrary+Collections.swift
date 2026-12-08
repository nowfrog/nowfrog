import Foundation

/// Likes, playlists, follows, saved albums and dislikes: `SF/src/core/library/library.ts` (same SQL and order).
extension MusicLibrary {
    private static let trackCols = "t.id, t.title, t.artists_json, t.artist_id, t.album, t.album_id, t.duration_sec, t.artwork_url"
    private static let playlistSelect = """
        SELECT p.id, p.name, p.cover_path,
          (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id) AS track_count
          FROM playlists p
        """

    // MARK: likes

    public func like(_ t: Track) async throws {
        let ts = now()
        try await db.transaction { db in
            try Self.upsertTrack(db, t, ts)
            try db.execute("INSERT OR IGNORE INTO liked_tracks (track_id, liked_at) VALUES (?, ?)", [.text(t.id), .int(ts)])
        }
        bump()
    }

    public func unlike(_ id: String) async throws {
        try await db.execute("DELETE FROM liked_tracks WHERE track_id = ?", [.text(id)])
        bump()
    }

    public func isLiked(_ id: String) async throws -> Bool {
        try await !db.query("SELECT 1 AS x FROM liked_tracks WHERE track_id = ?", [.text(id)]).isEmpty
    }

    public func likedIds() async throws -> [String] {
        try await db.query("SELECT track_id FROM liked_tracks").compactMap { $0["track_id"]?.string }
    }

    public func likedTracks() async throws -> [Track] {
        try await db.query("SELECT \(Self.trackCols) FROM liked_tracks l JOIN tracks t ON t.id = l.track_id ORDER BY l.liked_at DESC, l.rowid DESC")
            .map(Self.rowToTrack)
    }

    /// Tracks the user owns (liked, in a playlist or downloaded), once each, by title.
    public func librarySongs() async throws -> [Track] {
        try await db.query("""
            SELECT \(Self.trackCols) FROM tracks t
            WHERE t.id IN (SELECT track_id FROM liked_tracks UNION SELECT track_id FROM playlist_tracks
                           UNION SELECT track_id FROM downloads)
            ORDER BY t.title COLLATE NOCASE, t.id
            """).map(Self.rowToTrack)
    }

    // MARK: playlists

    /// The name as saved (trimmed), nil when blank: the prompts check it before closing (SF `promptPlaylistName`).
    public nonisolated static func normalizedPlaylistName(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : n
    }

    private static func cleanName(_ name: String) throws -> String {
        guard let n = normalizedPlaylistName(name) else { throw LibraryError.emptyName }
        return n
    }

    public func createPlaylist(_ name: String) async throws -> Int64 {
        let n = try Self.cleanName(name), ts = now()
        let id = try await db.transaction { db in
            try db.execute("INSERT INTO playlists (name, created_at, updated_at) VALUES (?, ?, ?)", [.text(n), .int(ts), .int(ts)])
            return db.lastInsertRowID
        }
        bump()
        return id
    }

    public func renamePlaylist(_ id: Int64, _ name: String) async throws {
        let n = try Self.cleanName(name)
        try await db.execute("UPDATE playlists SET name = ?, updated_at = ? WHERE id = ?", [.text(n), .int(now()), .int(id)])
        bump()
    }

    public func deletePlaylist(_ id: Int64) async throws {
        try await db.execute("DELETE FROM playlists WHERE id = ?", [.int(id)])
        bump()
    }

    public func listPlaylists() async throws -> [PlaylistSummary] {
        let rows = try await db.query("\(Self.playlistSelect) ORDER BY p.updated_at DESC, p.id DESC")
        var out: [PlaylistSummary] = []
        for r in rows { out.append(try await summary(r)) }
        return out
    }

    public func playlist(_ id: Int64) async throws -> PlaylistSummary? {
        guard let r = try await db.query("\(Self.playlistSelect) WHERE p.id = ?", [.int(id)]).first else { return nil }
        return try await summary(r)
    }

    private func summary(_ r: SQLRow) async throws -> PlaylistSummary {
        let id = r["id"]?.int ?? 0
        let arts = try await db.query("""
            SELECT t.artwork_url FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id
            WHERE pt.playlist_id = ? AND t.artwork_url IS NOT NULL
            GROUP BY t.artwork_url ORDER BY MIN(pt.position) LIMIT 4
            """, [.int(id)]).compactMap { $0["artwork_url"]?.string }
        return PlaylistSummary(id: id, name: r["name"]?.string ?? "", trackCount: Int(r["track_count"]?.int ?? 0),
                               artworkUrls: arts, coverPath: r["cover_path"]?.string)
    }

    public func setPlaylistCover(_ id: Int64, _ path: String?) async throws {
        try await db.execute("UPDATE playlists SET cover_path = ?, updated_at = ? WHERE id = ?", [Self.opt(path), .int(now()), .int(id)])
        bump()
    }

    public func playlistTracks(_ id: Int64) async throws -> [Track] {
        try await db.query("""
            SELECT \(Self.trackCols) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id
            WHERE pt.playlist_id = ? ORDER BY pt.position
            """, [.int(id)]).map(Self.rowToTrack)
    }

    /// Appends after the last position in one transaction; duplicates allowed, one shared added_at.
    public func addToPlaylist(_ id: Int64, _ tracks: [Track]) async throws {
        let ts = now()
        try await db.transaction { db in
            var pos = try db.query("SELECT COALESCE(MAX(position) + 1, 0) AS next FROM playlist_tracks WHERE playlist_id = ?", [.int(id)])
                .first?["next"]?.int ?? 0
            for t in tracks {
                try Self.upsertTrack(db, t, ts)
                try db.execute("INSERT INTO playlist_tracks (playlist_id, position, track_id, added_at) VALUES (?, ?, ?, ?)",
                               [.int(id), .int(pos), .text(t.id), .int(ts)])
                pos += 1
            }
            try db.execute("UPDATE playlists SET updated_at = ? WHERE id = ?", [.int(ts), .int(id)])
        }
        bump()
    }

    public func removeFromPlaylist(_ id: Int64, position: Int) async throws {
        let ts = now()
        try await db.transaction { db in
            var rows = try Self.playlistRows(db, id)
            guard position >= 0, position < rows.count else { return }
            rows.remove(at: position)
            try Self.rewrite(db, id, rows, ts)
        }
        bump()
    }

    public func movePlaylistTrack(_ id: Int64, from: Int, to: Int) async throws {
        let ts = now()
        try await db.transaction { db in
            var rows = try Self.playlistRows(db, id)
            guard from >= 0, from < rows.count, to >= 0, to < rows.count, from != to else { return }
            let moved = rows.remove(at: from)
            rows.insert(moved, at: to)
            try Self.rewrite(db, id, rows, ts)
        }
        bump()
    }

    private struct PlaylistRow: Sendable { let trackId: String; let addedAt: Int64 }

    private static func playlistRows(_ db: isolated SQLiteDB, _ id: Int64) throws -> [PlaylistRow] {
        try db.query("SELECT track_id, added_at FROM playlist_tracks WHERE playlist_id = ? ORDER BY position", [.int(id)])
            .map { PlaylistRow(trackId: $0["track_id"]?.string ?? "", addedAt: $0["added_at"]?.int ?? 0) }
    }

    private static func rewrite(_ db: isolated SQLiteDB, _ id: Int64, _ rows: [PlaylistRow], _ ts: Int64) throws {
        try db.execute("DELETE FROM playlist_tracks WHERE playlist_id = ?", [.int(id)])
        for (i, r) in rows.enumerated() {
            try db.execute("INSERT INTO playlist_tracks (playlist_id, position, track_id, added_at) VALUES (?, ?, ?, ?)",
                           [.int(id), .int(Int64(i)), .text(r.trackId), .int(r.addedAt)])
        }
        try db.execute("UPDATE playlists SET updated_at = ? WHERE id = ?", [.int(ts), .int(id)])
    }

    // MARK: artists and albums

    public func followArtist(_ a: ArtistSummary) async throws {
        try await db.execute("""
            INSERT INTO followed_artists (artist_id, name, artwork_url, followed_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(artist_id) DO UPDATE SET name = excluded.name, artwork_url = excluded.artwork_url
            """, [.text(a.id), .text(a.name), Self.opt(a.artworkUrl), .int(now())])
        bump()
    }

    public func unfollowArtist(_ id: String) async throws {
        try await db.execute("DELETE FROM followed_artists WHERE artist_id = ?", [.text(id)])
        bump()
    }

    public func isFollowing(_ id: String) async throws -> Bool {
        try await !db.query("SELECT 1 AS x FROM followed_artists WHERE artist_id = ?", [.text(id)]).isEmpty
    }

    public func followedArtists() async throws -> [ArtistSummary] {
        try await db.query("SELECT artist_id, name, artwork_url FROM followed_artists ORDER BY followed_at DESC, rowid DESC").map {
            ArtistSummary(id: $0["artist_id"]?.string ?? "", name: $0["name"]?.string ?? "", artworkUrl: $0["artwork_url"]?.string)
        }
    }

    public func saveAlbum(_ a: AlbumSummary) async throws {
        try await db.execute("""
            INSERT INTO saved_albums (album_id, title, artists_json, artist_id, year, artwork_url, saved_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(album_id) DO UPDATE SET title = excluded.title, artists_json = excluded.artists_json,
              artist_id = excluded.artist_id, year = excluded.year, artwork_url = excluded.artwork_url
            """, [.text(a.id), .text(a.title), .text(Self.json(a.artists)), Self.opt(a.artistId), Self.opt(a.year),
                  Self.opt(a.artworkUrl), .int(now())])
        bump()
    }

    public func unsaveAlbum(_ id: String) async throws {
        try await db.execute("DELETE FROM saved_albums WHERE album_id = ?", [.text(id)])
        bump()
    }

    public func isAlbumSaved(_ id: String) async throws -> Bool {
        try await !db.query("SELECT 1 AS x FROM saved_albums WHERE album_id = ?", [.text(id)]).isEmpty
    }

    public func savedAlbums() async throws -> [AlbumSummary] {
        try await db.query("SELECT album_id, title, artists_json, artist_id, year, artwork_url FROM saved_albums ORDER BY saved_at DESC, rowid DESC").map {
            AlbumSummary(id: $0["album_id"]?.string ?? "", title: $0["title"]?.string ?? "", artists: Self.strings($0["artists_json"]?.string),
                         artistId: $0["artist_id"]?.string, year: $0["year"]?.string, artworkUrl: $0["artwork_url"]?.string)
        }
    }

    public func collectionCounts() async throws -> CollectionCounts {
        let r = try await db.query("SELECT (SELECT COUNT(*) FROM liked_tracks) AS likes, (SELECT COUNT(*) FROM playlists) AS playlists").first
        return CollectionCounts(likes: Int(r?["likes"]?.int ?? 0), playlists: Int(r?["playlists"]?.int ?? 0))
    }

    // MARK: dislikes ("Suggest less")

    static func artistKey(_ t: Track) -> String { t.artistId ?? (t.artists.first ?? "").lowercased() }

    public func dislike(_ t: Track) async throws {
        let ts = now()
        try await db.transaction { db in
            try Self.upsertTrack(db, t, ts)
            try db.execute("""
                INSERT INTO dislikes (track_id, artist_key, created_at) VALUES (?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET artist_key = excluded.artist_key
                """, [.text(t.id), .text(Self.artistKey(t)), .int(ts)])
        }
        bump()
    }

    public func undislike(_ trackId: String) async throws {
        try await db.execute("DELETE FROM dislikes WHERE track_id = ?", [.text(trackId)])
        bump()
    }

    public func isDisliked(_ trackId: String) async throws -> Bool {
        try await !db.query("SELECT 1 AS x FROM dislikes WHERE track_id = ?", [.text(trackId)]).isEmpty
    }

    public func dislikeCount() async throws -> Int {
        Int(try await db.query("SELECT COUNT(*) AS n FROM dislikes").first?["n"]?.int ?? 0)
    }

    public func clearDislikes() async throws {
        try await db.execute("DELETE FROM dislikes")
        bump()
    }
}
