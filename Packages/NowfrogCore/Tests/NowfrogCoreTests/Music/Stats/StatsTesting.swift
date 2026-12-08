import Foundation
@testable import NowfrogCore

// Port of SF `src/core/stats/testing.ts`: test tracks and plays inserted into a real database.

/// Test track with the given artists (also `[]`) and optional fields.
func statsTrack(_ id: String, _ artists: [String], album: String? = nil, durationSec: Int = 200, artworkUrl: String? = nil,
                albumId: String? = nil, artistId: String? = nil) -> Track {
    Track(id: id, title: "Brano \(id)", artists: artists, album: album, durationSec: durationSec, artworkUrl: artworkUrl,
          albumId: albumId, artistId: artistId)
}

/// A play to insert: `at` in ms, `sec` seconds listened. Counted and not skipped by default.
struct SeedPlay: Sendable {
    var track: Track
    var at: Int64
    var sec: Double
    var counted = true
    var skipped = false
    var contextType: String?
    var contextId: String?
    init(_ track: Track, at: Int64, sec: Double, counted: Bool = true, skipped: Bool = false, contextType: String? = nil,
         contextId: String? = nil) {
        self.track = track; self.at = at; self.sec = sec; self.counted = counted; self.skipped = skipped
        self.contextType = contextType; self.contextId = contextId
    }
}

/// Saves the tracks (once per id) and inserts the plays (SF `recordPlay`), all in one transaction.
func seedPlays(_ db: SQLiteDB, _ plays: [SeedPlay]) async throws {
    try await db.transaction { db in
        var saved = Set<String>()
        for p in plays {
            if !saved.contains(p.track.id) {
                try MusicLibrary.upsertTrack(db, p.track, 1)
                saved.insert(p.track.id)
            }
            let ctxType = MusicLibrary.opt(p.contextType)
            let ctxId = MusicLibrary.opt(p.contextId)
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
                           [.text(p.track.id), .int(p.at), .real(p.sec), .int(p.counted ? 1 : 0), .int(p.skipped ? 1 : 0), ctxType, ctxId])
        }
    }
}

/// The SF tests' LCG (`seed = (seed * 1103515245 + 12345) % 2147483648`), in doubles like JS.
final class StatsLcg {
    private var seed: Double
    init(_ seed: Double) { self.seed = seed }
    func next() -> Double {
        seed = (seed * 1103515245 + 12345).truncatingRemainder(dividingBy: 2147483648)
        return seed / 2147483648
    }
}
