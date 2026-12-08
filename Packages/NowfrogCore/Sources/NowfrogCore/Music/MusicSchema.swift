import Foundation

/// Spotifrog's database schema, ported verbatim from `SF/src/core/library/schema.ts` (11 migrations).
/// Index names are referenced by the stats SQL with INDEXED BY: never rename them.
public enum MusicSchema {
    public static let playsTimeCover = "plays_time_cover"
    public static let playsTrackCover = "plays_track_cover"
    public static let playsStartedAt = "plays_started_at"

    /// Index + 1 = PRAGMA user_version.
    public static let migrations: [String] = [
        """
        CREATE TABLE tracks (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          artists_json TEXT NOT NULL,
          artist_id TEXT,
          album TEXT,
          album_id TEXT,
          duration_sec INTEGER NOT NULL,
          artwork_url TEXT,
          updated_at INTEGER NOT NULL
        );
        CREATE TABLE liked_tracks (
          track_id TEXT PRIMARY KEY REFERENCES tracks(id),
          liked_at INTEGER NOT NULL
        );
        CREATE TABLE playlists (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        );
        CREATE TABLE playlist_tracks (
          playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
          position INTEGER NOT NULL,
          track_id TEXT NOT NULL REFERENCES tracks(id),
          added_at INTEGER NOT NULL,
          PRIMARY KEY (playlist_id, position)
        );
        CREATE TABLE followed_artists (
          artist_id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          artwork_url TEXT,
          followed_at INTEGER NOT NULL
        );
        CREATE TABLE saved_albums (
          album_id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          artists_json TEXT NOT NULL,
          artist_id TEXT,
          year TEXT,
          artwork_url TEXT,
          saved_at INTEGER NOT NULL
        );
        CREATE TABLE plays (
          id INTEGER PRIMARY KEY,
          track_id TEXT NOT NULL REFERENCES tracks(id),
          started_at INTEGER NOT NULL,
          listened_sec REAL NOT NULL,
          counted INTEGER NOT NULL,
          skipped INTEGER NOT NULL,
          context_type TEXT,
          context_id TEXT
        );
        CREATE INDEX plays_started_at ON plays(started_at);
        CREATE TABLE app_state (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        );
        """,
        """
        ALTER TABLE playlists ADD COLUMN cover_path TEXT;
        """,
        """
        CREATE INDEX plays_track_id ON plays(track_id);
        CREATE INDEX playlist_tracks_track_id ON playlist_tracks(track_id);
        CREATE TABLE dislikes (track_id TEXT PRIMARY KEY REFERENCES tracks(id), artist_key TEXT NOT NULL, created_at INTEGER NOT NULL);
        CREATE TABLE generated_playlists (id TEXT PRIMARY KEY, title TEXT NOT NULL, subtitle TEXT NOT NULL, period_key TEXT NOT NULL, tracks_json TEXT NOT NULL, generated_at INTEGER NOT NULL);
        """,
        """
        CREATE TABLE lyrics_cache (track_id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload TEXT, fetched_at INTEGER NOT NULL);
        """,
        """
        CREATE TABLE downloads (track_id TEXT PRIMARY KEY REFERENCES tracks(id), file_name TEXT, bytes INTEGER, status TEXT NOT NULL, added_at INTEGER NOT NULL, finished_at INTEGER, single INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX downloads_status ON downloads(status);
        CREATE TABLE collection_downloads (kind TEXT, id TEXT, added_at INTEGER, PRIMARY KEY(kind, id));
        CREATE TABLE collection_download_tracks (
          kind TEXT NOT NULL,
          id TEXT NOT NULL,
          position INTEGER NOT NULL,
          track_id TEXT NOT NULL REFERENCES tracks(id),
          PRIMARY KEY (kind, id, track_id),
          FOREIGN KEY (kind, id) REFERENCES collection_downloads(kind, id) ON DELETE CASCADE
        );
        CREATE INDEX collection_download_tracks_track_id ON collection_download_tracks(track_id);
        """,
        """
        ALTER TABLE collection_download_tracks ADD COLUMN excluded INTEGER NOT NULL DEFAULT 0;
        """,
        """
        CREATE TABLE artwork_palettes (url TEXT PRIMARY KEY, colors TEXT NOT NULL, computed_at INTEGER NOT NULL);
        """,
        """
        CREATE TABLE track_analysis (track_id TEXT PRIMARY KEY, version INTEGER NOT NULL, data TEXT NOT NULL, analyzed_at INTEGER NOT NULL);
        """,
        """
        CREATE TABLE mood_titles (params TEXT PRIMARY KEY, title TEXT NOT NULL, seen_at INTEGER NOT NULL);
        CREATE INDEX plays_time_cover ON plays(started_at, counted, skipped, listened_sec, track_id);
        """,
        """
        CREATE INDEX plays_track_cover ON plays(counted, track_id, started_at, listened_sec);
        """,
        """
        CREATE TABLE remote_images (kind TEXT NOT NULL, key TEXT NOT NULL, url TEXT, fetched_at INTEGER NOT NULL, PRIMARY KEY (kind, key));
        """,
    ]

    public static var version: Int { migrations.count }

    /// Applies the missing migrations, each in its own transaction together with the user_version bump.
    public static func migrate(_ db: SQLiteDB) async throws {
        let current = try await db.userVersion()
        guard current < migrations.count else { return }
        for i in current..<migrations.count {
            let script = migrations[i]
            try await db.transaction { db in
                try db.executeScript(script)
                try db.setUserVersion(i + 1)
            }
        }
    }
}
