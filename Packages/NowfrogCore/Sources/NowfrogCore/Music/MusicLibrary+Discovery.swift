import Foundation

/// The discovery's reads and caches of `SF/src/core/library/library.ts` (same SQL text): dislikes with their artist,
/// listening stats, generated playlists, mood titles and remote images. Cache writes do not bump the library version
/// (SF does not announce them either).
extension MusicLibrary {
    private static let discoveryTrackCols = "t.id, t.title, t.artists_json, t.artist_id, t.album, t.album_id, t.duration_sec, t.artwork_url"

    /// SF `recordPlay`: one listening record (the track must be saved).
    public func recordPlay(_ p: Play) async throws {
        try await db.execute("""
            INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id)
                   VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [.text(p.trackId), .int(p.startedAt), .real(p.listenedSec), .int(p.counted ? 1 : 0), .int(p.skipped ? 1 : 0),
                  Self.opt(p.contextType), Self.opt(p.contextId)])
    }

    /// "Suggest less" rows, oldest first, with the saved track's first artist lowercased.
    public func dislikes() async throws -> [Dislike] {
        let rows = try await db.query("""
            SELECT d.track_id, d.artist_key, t.artists_json FROM dislikes d LEFT JOIN tracks t ON t.id = d.track_id
                     ORDER BY d.created_at, d.rowid
            """)
        return rows.map { r in
            var d = Dislike(trackId: r["track_id"]?.string ?? "", artistKey: r["artist_key"]?.string ?? "")
            if let json = r["artists_json"]?.string, let first = Self.strings(json).first, !first.isEmpty {
                d.artistName = first.lowercased()
            }
            return d
        }
    }

    /// Artists by counted plays since `since` (ms). Grouped by artist_id, else by the first artist lowercased; the
    /// most recent play of a group gives name and id; ties go to the most recently played.
    public func topArtists(since: Int64, limit: Int) async throws -> [ArtistPlays] {
        let rows = try await db.query("""
            SELECT \(Self.discoveryTrackCols) FROM plays p JOIN tracks t ON t.id = p.track_id
                     WHERE p.counted = 1 AND p.started_at >= ? ORDER BY p.started_at DESC, p.id DESC
            """, [.int(since)])
        var order: [String] = []
        var groups: [String: ArtistPlays] = [:]
        for r in rows {
            let t = Self.rowToTrack(r)
            let key = Self.artistKey(t)
            if groups[key] != nil {
                groups[key]!.plays += 1
            } else {
                groups[key] = ArtistPlays(artistId: t.artistId, name: t.artists.first ?? "", plays: 1)
                order.append(key)
            }
        }
        // Stable sort by plays: on a tie the first seen (most recent) wins.
        // explicit types: the one-expression chain made the type checker time out on CI
        let indexed: [(index: Int, artist: ArtistPlays)] = order.enumerated().map { (index: $0.offset, artist: groups[$0.element]!) }
        let ranked = indexed.sorted { (a: (index: Int, artist: ArtistPlays), b: (index: Int, artist: ArtistPlays)) -> Bool in
            if a.artist.plays != b.artist.plays { return a.artist.plays > b.artist.plays }
            return a.index < b.index
        }
        let sorted: [ArtistPlays] = ranked.map { $0.artist }
        return Array(sorted.prefix(max(0, limit)))
    }

    /// Tracks by counted plays since `since` (ms), then most recent, then id.
    public func topTracks(since: Int64, limit: Int) async throws -> [Track] {
        try await db.query("""
            SELECT \(Self.discoveryTrackCols) FROM tracks t
                     JOIN (SELECT track_id, COUNT(*) AS n, MAX(started_at) AS last FROM plays
                           WHERE counted = 1 AND started_at >= ? GROUP BY track_id) p ON p.track_id = t.id
                     ORDER BY p.n DESC, p.last DESC, t.id LIMIT ?
            """, [.int(since), .int(Int64(limit))]).map(Self.rowToTrack)
    }

    /// Ids of the tracks with at least one counted play.
    public func heardTrackIds() async throws -> Set<String> {
        Set(try await db.query("SELECT DISTINCT track_id FROM plays WHERE counted = 1").compactMap { $0["track_id"]?.string })
    }

    // MARK: generated playlists

    public func saveGeneratedPlaylist(_ p: GeneratedPlaylist) async throws {
        let json = String(data: try JSONEncoder().encode(p.tracks), encoding: .utf8) ?? "[]"
        try await db.execute("""
            INSERT INTO generated_playlists (id, title, subtitle, period_key, tracks_json, generated_at)
                     VALUES (?, ?, ?, ?, ?, ?)
                     ON CONFLICT(id) DO UPDATE SET title = excluded.title, subtitle = excluded.subtitle,
                       period_key = excluded.period_key, tracks_json = excluded.tracks_json, generated_at = excluded.generated_at
            """, [.text(p.id), .text(p.title), .text(p.subtitle), .text(p.periodKey), .text(json), .int(p.generatedAt)])
    }

    /// SF `getGeneratedPlaylist`.
    public func generatedPlaylist(_ id: String) async throws -> GeneratedPlaylist? {
        guard let r = try await db.query(
            "SELECT id, title, subtitle, period_key, tracks_json, generated_at FROM generated_playlists WHERE id = ?", [.text(id)]
        ).first else { return nil }
        let tracks = try JSONDecoder().decode([Track].self, from: Data((r["tracks_json"]?.string ?? "[]").utf8))
        return GeneratedPlaylist(id: r["id"]?.string ?? "", title: r["title"]?.string ?? "", subtitle: r["subtitle"]?.string ?? "",
                                 periodKey: r["period_key"]?.string ?? "", tracks: tracks, generatedAt: r["generated_at"]?.int ?? 0)
    }

    public func deleteGeneratedPlaylist(_ id: String) async throws {
        try await db.execute("DELETE FROM generated_playlists WHERE id = ?", [.text(id)])
    }

    // MARK: moods and remote images

    /// YouTube's original title of a mood, for the stats.
    public func saveMoodTitle(_ params: String, _ title: String) async throws {
        try await db.execute("""
            INSERT INTO mood_titles (params, title, seen_at) VALUES (?, ?, ?)
                     ON CONFLICT(params) DO UPDATE SET title = excluded.title, seen_at = excluded.seen_at
            """, [.text(params), .text(title), .int(now())])
    }

    /// Saved outcomes of image requests for `keys` (missing = never asked).
    public func remoteImages(_ kind: RemoteImageKind, _ keys: [String]) async throws -> [String: CachedRemoteImage] {
        var out: [String: CachedRemoteImage] = [:]
        // In chunks: SQLite's variable limit.
        var i = 0
        while i < keys.count {
            let chunk = Array(keys[i..<min(i + 500, keys.count)])
            let rows = try await db.query(
                "SELECT key, url, fetched_at FROM remote_images WHERE kind = ? AND key IN (\(chunk.map { _ in "?" }.joined(separator: ", ")))",
                [.text(kind.rawValue)] + chunk.map { .text($0) })
            for r in rows {
                out[r["key"]?.string ?? ""] = CachedRemoteImage(url: r["url"]?.string, fetchedAt: r["fetched_at"]?.int ?? 0)
            }
            i += 500
        }
        return out
    }

    /// `url` nil = YouTube has no image (saved too, to retry later).
    public func saveRemoteImage(_ kind: RemoteImageKind, _ key: String, _ url: String?) async throws {
        try await db.execute("""
            INSERT INTO remote_images (kind, key, url, fetched_at) VALUES (?, ?, ?, ?)
                     ON CONFLICT(kind, key) DO UPDATE SET url = excluded.url, fetched_at = excluded.fetched_at
            """, [.text(kind.rawValue), .text(key), Self.opt(url), .int(now())])
    }
}
