import Foundation

/// Spotifrog's library on SQLite (`SF/src/core/library/library.ts`): tracks, snapshot export and atomic restore.
public actor MusicLibrary {
    public let db: SQLiteDB
    let now: @Sendable () -> Int64
    /// Library version, bumped after every committed write (Spotifrog's libraryEvents).
    private var version = 0
    private var observers: [UUID: AsyncStream<Int>.Continuation] = [:]

    init(db: SQLiteDB, now: @escaping @Sendable () -> Int64) { self.db = db; self.now = now }

    /// Current version first, then one value per committed write.
    public func changes() -> AsyncStream<Int> {
        let (stream, cont) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observers[id] = cont
        cont.yield(version)
        cont.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    func bump() {
        version += 1
        for c in observers.values { c.yield(version) }
    }

    public static func open(path: String, now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) async throws -> MusicLibrary {
        let db = try SQLiteDB(path: path)
        try await MusicSchema.migrate(db)
        return MusicLibrary(db: db, now: now)
    }

    // MARK: tracks

    static func json(_ a: [String]) -> String {
        String(data: (try? JSONEncoder().encode(a)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    static func strings(_ s: String?) -> [String] {
        guard let s, let a = try? JSONDecoder().decode([String].self, from: Data(s.utf8)) else { return [] }
        return a
    }

    static func opt(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }

    /// Same merge rules as Spotifrog's saveTrack: known fields are not erased by a poorer copy.
    public func saveTrack(_ t: Track) async throws {
        let ts = now()
        try await db.transaction { db in try Self.upsertTrack(db, t, ts) }
        bump()
    }

    static func upsertTrack(_ db: isolated SQLiteDB, _ t: Track, _ ts: Int64) throws {
        try db.execute("""
            INSERT INTO tracks (id, title, artists_json, artist_id, album, album_id, duration_sec, artwork_url, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, artists_json = excluded.artists_json,
              artist_id = COALESCE(excluded.artist_id, tracks.artist_id),
              album = COALESCE(excluded.album, tracks.album),
              album_id = COALESCE(excluded.album_id, tracks.album_id),
              duration_sec = CASE WHEN excluded.duration_sec > 0 THEN excluded.duration_sec ELSE tracks.duration_sec END,
              artwork_url = COALESCE(excluded.artwork_url, tracks.artwork_url),
              updated_at = excluded.updated_at
            """, [.text(t.id), .text(t.title), .text(json(t.artists)), opt(t.artistId), opt(t.album),
                  opt(t.albumId), .int(Int64(t.durationSec)), opt(t.artworkUrl), .int(ts)])
    }

    static func rowToTrack(_ r: SQLRow) -> Track {
        Track(id: r["id"]?.string ?? "", title: r["title"]?.string ?? "", artists: strings(r["artists_json"]?.string),
              album: r["album"]?.string, durationSec: Int(r["duration_sec"]?.int ?? 0), artworkUrl: r["artwork_url"]?.string,
              albumId: r["album_id"]?.string, artistId: r["artist_id"]?.string)
    }

    public func track(_ id: String) async throws -> Track? {
        try await db.query("SELECT * FROM tracks WHERE id = ?", [.text(id)]).first.map(Self.rowToTrack)
    }

    // MARK: settings

    public func setting(_ key: String) async throws -> String? {
        try await db.query("SELECT value FROM app_state WHERE key = ?", [.text(key)]).first?["value"]?.string
    }

    public func setSetting(_ key: String, _ value: String) async throws {
        try await setSetting(key, value, notify: true)
    }

    /// `notify: false` for device keys the backup writes about itself (no library change, no new backup).
    public func setSetting(_ key: String, _ value: String, notify: Bool) async throws {
        try await db.execute("INSERT INTO app_state (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
                             [.text(key), .text(value), .int(now())])
        if notify { bump() }
    }

    // MARK: plays

    /// Audio started: saves the track and a provisional row (0 s, not counted, not skipped) so it shows in Recent.
    public func startPlay(_ t: Track, startedAt: Int64, context: PlayContext?) async throws -> Int64 {
        try await saveTrack(t)
        let ctxType = Self.opt(context?.type.rawValue), ctxId = Self.opt(context?.id)
        return try await db.transaction { db in
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id) VALUES (?, ?, 0, 0, 0, ?, ?)",
                           [.text(t.id), .int(startedAt), ctxType, ctxId])
            return db.lastInsertRowID
        }
    }

    /// Brings a startPlay row to its final values; inserts the record if the row is gone (e.g. a restore happened).
    public func finishPlay(_ playId: Int64?, _ t: Track, _ p: Play) async throws {
        try await saveTrack(t)
        let ctxType = Self.opt(p.contextType), ctxId = Self.opt(p.contextId)
        try await db.transaction { db in
            if let playId {
                try db.execute("UPDATE plays SET listened_sec = ?, counted = ?, skipped = ? WHERE id = ? AND track_id = ? AND started_at = ?",
                               [.real(p.listenedSec), .int(p.counted ? 1 : 0), .int(p.skipped ? 1 : 0), .int(playId), .text(p.trackId), .int(p.startedAt)])
                if db.changes > 0 { return }
            }
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
                           [.text(p.trackId), .int(p.startedAt), .real(p.listenedSec), .int(p.counted ? 1 : 0), .int(p.skipped ? 1 : 0), ctxType, ctxId])
        }
    }

    /// Most recently played tracks, newest first.
    public func recentTracks(limit: Int) async throws -> [Track] {
        try await db.query("SELECT t.* FROM tracks t JOIN (SELECT track_id, MAX(started_at) AS last FROM plays GROUP BY track_id) p ON p.track_id = t.id ORDER BY p.last DESC LIMIT ?",
                           [.int(Int64(limit))]).map(Self.rowToTrack)
    }

    /// Start times (ms) of the counted plays from `sinceMs` on, oldest first: one play = one action on the Activity map.
    public func countedPlayTimes(sinceMs: Int64) async throws -> [Int64] {
        try await db.query("SELECT started_at FROM plays WHERE counted = 1 AND started_at >= ? ORDER BY started_at",
                           [.int(sinceMs)]).compactMap { $0["started_at"]?.int }
    }

    // MARK: downloads (minimal, more in M5)

    public func markDownloaded(_ trackId: String, fileName: String) async throws {
        let t = now()
        try await db.execute("INSERT OR REPLACE INTO downloads (track_id, file_name, status, added_at, finished_at, single) VALUES (?, ?, 'done', ?, ?, 1)",
                             [.text(trackId), .text(fileName), .int(t), .int(t)])
        bump()
    }

    // MARK: snapshot

    public func snapshot(settingKeys: [String] = SpotifrogBackup.settingKeys) async throws -> LibrarySnapshot {
        try await db.transaction { db in try Self.read(db, settingKeys) }
    }

    private static func read(_ db: isolated SQLiteDB, _ keys: [String]) throws -> LibrarySnapshot {
        var s = LibrarySnapshot()
        s.tracks = try db.query("SELECT * FROM tracks ORDER BY rowid").map { StoredTrack(track: rowToTrack($0), updatedAt: $0["updated_at"]?.int ?? 0) }
        s.liked = try db.query("SELECT track_id, liked_at FROM liked_tracks ORDER BY rowid").map {
            LikedEntry(trackId: $0["track_id"]?.string ?? "", likedAt: $0["liked_at"]?.int ?? 0)
        }
        var entries: [Int64: [PlaylistEntry]] = [:]
        for r in try db.query("SELECT playlist_id, track_id, added_at FROM playlist_tracks ORDER BY playlist_id, position") {
            entries[r["playlist_id"]?.int ?? 0, default: []].append(PlaylistEntry(trackId: r["track_id"]?.string ?? "", addedAt: r["added_at"]?.int ?? 0))
        }
        s.playlists = try db.query("SELECT id, name, created_at, updated_at, cover_path FROM playlists ORDER BY id").map {
            let id = $0["id"]?.int ?? 0
            return PlaylistSnapshot(id: id, name: $0["name"]?.string ?? "", createdAt: $0["created_at"]?.int ?? 0,
                                    updatedAt: $0["updated_at"]?.int ?? 0, tracks: entries[id] ?? [], coverPath: $0["cover_path"]?.string)
        }
        s.followedArtists = try db.query("SELECT artist_id, name, artwork_url, followed_at FROM followed_artists ORDER BY rowid").map {
            ArtistEntry(id: $0["artist_id"]?.string ?? "", name: $0["name"]?.string ?? "", followedAt: $0["followed_at"]?.int ?? 0,
                        artworkUrl: $0["artwork_url"]?.string)
        }
        s.savedAlbums = try db.query("SELECT * FROM saved_albums ORDER BY rowid").map {
            AlbumEntry(id: $0["album_id"]?.string ?? "", title: $0["title"]?.string ?? "", artists: strings($0["artists_json"]?.string),
                       savedAt: $0["saved_at"]?.int ?? 0, artistId: $0["artist_id"]?.string, year: $0["year"]?.string,
                       artworkUrl: $0["artwork_url"]?.string)
        }
        s.plays = try db.query("SELECT * FROM plays ORDER BY id").map {
            Play(trackId: $0["track_id"]?.string ?? "", startedAt: $0["started_at"]?.int ?? 0, listenedSec: $0["listened_sec"]?.double ?? 0,
                 counted: ($0["counted"]?.int ?? 0) != 0, skipped: ($0["skipped"]?.int ?? 0) != 0,
                 contextType: $0["context_type"]?.string, contextId: $0["context_id"]?.string)
        }
        s.dislikes = try db.query("SELECT track_id, artist_key, created_at FROM dislikes ORDER BY rowid").map {
            DislikeEntry(trackId: $0["track_id"]?.string ?? "", artistKey: $0["artist_key"]?.string ?? "", createdAt: $0["created_at"]?.int ?? 0)
        }
        for r in try db.query("SELECT key, value FROM app_state ORDER BY key") {
            if let k = r["key"]?.string, SpotifrogBackup.keyMatches(keys, k), let v = r["value"]?.string { s.settings[k] = v }
        }
        return s
    }

    // MARK: restore

    /// Replaces the user's data in one transaction (all or nothing). Returns the tracks whose download row was removed.
    public func replace(with s: LibrarySnapshot, settingKeys: [String] = SpotifrogBackup.settingKeys,
                        coverExists: @escaping @Sendable (String) -> Bool = { _ in true }) async throws -> [String] {
        let ts = now()
        let removed = try await db.transaction { db in try Self.write(db, s, settingKeys, coverExists, ts) }
        bump()
        return removed
    }

    private static func write(_ db: isolated SQLiteDB, _ s: LibrarySnapshot, _ keys: [String],
                              _ coverExists: (String) -> Bool, _ ts: Int64) throws -> [String] {
        let keep = Set(s.tracks.map(\.track.id))
        for table in ["playlist_tracks", "playlists", "liked_tracks", "plays", "dislikes", "followed_artists", "saved_albums"] {
            try db.execute("DELETE FROM \(table)")
        }
        for r in try db.query("SELECT key FROM app_state") {
            if let k = r["key"]?.string, SpotifrogBackup.keyMatches(keys, k) { try db.execute("DELETE FROM app_state WHERE key = ?", [.text(k)]) }
        }
        let removed = try db.query("SELECT track_id FROM downloads ORDER BY added_at, rowid").compactMap { $0["track_id"]?.string }.filter { !keep.contains($0) }
        for id in removed { try db.execute("DELETE FROM downloads WHERE track_id = ?", [.text(id)]) }
        for r in try db.query("SELECT DISTINCT track_id FROM collection_download_tracks") {
            if let id = r["track_id"]?.string, !keep.contains(id) { try db.execute("DELETE FROM collection_download_tracks WHERE track_id = ?", [.text(id)]) }
        }
        for r in try db.query("SELECT id FROM tracks") {
            if let id = r["id"]?.string, !keep.contains(id) { try db.execute("DELETE FROM tracks WHERE id = ?", [.text(id)]) }
        }
        for st in s.tracks {
            let t = st.track
            try db.execute("""
                INSERT INTO tracks (id, title, artists_json, artist_id, album, album_id, duration_sec, artwork_url, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, artists_json = excluded.artists_json,
                  artist_id = excluded.artist_id, album = excluded.album, album_id = excluded.album_id,
                  duration_sec = excluded.duration_sec, artwork_url = excluded.artwork_url, updated_at = excluded.updated_at
                """, [.text(t.id), .text(t.title), .text(json(t.artists)), opt(t.artistId), opt(t.album), opt(t.albumId),
                      .int(Int64(t.durationSec)), opt(t.artworkUrl), .int(st.updatedAt)])
        }
        for l in s.liked { try db.execute("INSERT INTO liked_tracks (track_id, liked_at) VALUES (?, ?)", [.text(l.trackId), .int(l.likedAt)]) }
        for p in s.playlists {
            let cover = p.coverPath.flatMap { SpotifrogBackup.isCoverPath($0) && coverExists($0) ? $0 : nil }
            try db.execute("INSERT INTO playlists (id, name, created_at, updated_at, cover_path) VALUES (?, ?, ?, ?, ?)",
                           [.int(p.id), .text(p.name), .int(p.createdAt), .int(p.updatedAt), opt(cover)])
            for (i, e) in p.tracks.enumerated() {
                try db.execute("INSERT INTO playlist_tracks (playlist_id, position, track_id, added_at) VALUES (?, ?, ?, ?)",
                               [.int(p.id), .int(Int64(i)), .text(e.trackId), .int(e.addedAt)])
            }
        }
        for a in s.followedArtists {
            try db.execute("INSERT INTO followed_artists (artist_id, name, artwork_url, followed_at) VALUES (?, ?, ?, ?)",
                           [.text(a.id), .text(a.name), opt(a.artworkUrl), .int(a.followedAt)])
        }
        for a in s.savedAlbums {
            try db.execute("INSERT INTO saved_albums (album_id, title, artists_json, artist_id, year, artwork_url, saved_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                           [.text(a.id), .text(a.title), .text(json(a.artists)), opt(a.artistId), opt(a.year), opt(a.artworkUrl), .int(a.savedAt)])
        }
        for p in s.plays {
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
                           [.text(p.trackId), .int(p.startedAt), .real(p.listenedSec), .int(p.counted ? 1 : 0), .int(p.skipped ? 1 : 0),
                            opt(p.contextType), opt(p.contextId)])
        }
        for d in s.dislikes {
            try db.execute("INSERT INTO dislikes (track_id, artist_key, created_at) VALUES (?, ?, ?)", [.text(d.trackId), .text(d.artistKey), .int(d.createdAt)])
        }
        for (k, v) in s.settings where SpotifrogBackup.keyMatches(keys, k) {
            if k == "profile.photo" && !(SpotifrogBackup.isProfilePhotoPath(v) && coverExists(v)) { continue }
            try db.execute("INSERT INTO app_state (key, value, updated_at) VALUES (?, ?, ?)", [.text(k), .text(v), .int(ts)])
        }
        return removed
    }
}
