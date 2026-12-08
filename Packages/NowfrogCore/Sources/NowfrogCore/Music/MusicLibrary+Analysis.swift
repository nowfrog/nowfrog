import Foundation

extension MusicLibrary {
    /// Cached AutoMix analysis of a track (SF Library.getAnalysis). An unknown formula version counts as missing (redone);
    /// v1 and v2 stay valid for Crossfade, leveling and statistics (redone in v3 only when the structure is needed, and
    /// saveAnalysis replaces them). The row's version and the data's must match: an inconsistent row counts as missing.
    public func analysis(_ trackId: String) async throws -> TrackAnalysis? {
        guard let row = try await db.query("SELECT version, data FROM track_analysis WHERE track_id = ?", [.text(trackId)]).first,
              let version = row["version"]?.int, AutoMixAnalysis.isKnownAnalysisVersion(Int(version)),
              let data = row["data"]?.string?.data(using: .utf8),
              let a = AutoMixAnalysis.parse(data), a.version == Int(version) else { return nil }
        return a
    }

    /// Saves (or replaces) the analysis of a track (SF Library.saveAnalysis).
    public func saveAnalysis(_ trackId: String, _ a: TrackAnalysis) async throws {
        try await db.execute("""
            INSERT INTO track_analysis (track_id, version, data, analyzed_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET version = excluded.version, data = excluded.data, analyzed_at = excluded.analyzed_at
            """, [.text(trackId), .int(Int64(a.version)), .text(AutoMixAnalysis.encode(a)), .int(now())])
    }
}
