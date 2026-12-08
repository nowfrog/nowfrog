import XCTest
@testable import NowfrogCore

final class MusicSchemaTests: XCTestCase {
    func migrated() async throws -> SQLiteDB {
        let db = try SQLiteDB(path: ":memory:")
        try await MusicSchema.migrate(db)
        return db
    }

    func names(_ db: SQLiteDB, _ type: String) async throws -> Set<String> {
        Set(try await db.query("SELECT name FROM sqlite_master WHERE type = ? AND name NOT LIKE 'sqlite_%'", [.text(type)])
            .compactMap { $0["name"]?.string })
    }

    func testCreatesAllTables() async throws {
        let tables = try await names(try await migrated(), "table")
        XCTAssertEqual(tables, ["tracks", "liked_tracks", "playlists", "playlist_tracks", "followed_artists", "saved_albums",
                                "plays", "app_state", "dislikes", "generated_playlists", "lyrics_cache", "downloads",
                                "collection_downloads", "collection_download_tracks", "artwork_palettes", "track_analysis",
                                "mood_titles", "remote_images"])
    }

    func testIndexNames() async throws {
        let idx = try await names(try await migrated(), "index")
        for name in ["plays_time_cover", "plays_track_cover", "plays_started_at", "plays_track_id", "playlist_tracks_track_id",
                     "downloads_status", "collection_download_tracks_track_id"] {
            XCTAssertTrue(idx.contains(name), name)
        }
    }

    func testUserVersion11AndIdempotent() async throws {
        let db = try await migrated()
        try await MusicSchema.migrate(db)
        let v = try await db.userVersion()
        XCTAssertEqual(v, 11)
    }

    func testLaterColumnsExist() async throws {
        let db = try await migrated()
        _ = try await db.query("SELECT cover_path FROM playlists")
        _ = try await db.query("SELECT excluded FROM collection_download_tracks")
    }
}
