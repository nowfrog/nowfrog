import Foundation
@testable import NowfrogCore

// Synthetic data for the stats performance test (test only, port of SF `core/stats/synthetic.ts`): years of plays in a
// real database, deterministic (seeded generator). Shape: tracks enter the library over time (new artists in every
// period), half of the plays go to recent tracks and half to all-time favourites (realistic charts, comebacks and loops);
// more plays in the evening.

struct SyntheticOptions: Sendable {
    /// First and last local day (inclusive), at any hour of the day.
    var from = romeDate(2023, 10, 15)
    var to = romeDate(2026, 10, 15)
    var playsPerDay = 120
    var tracks = 6000
    var artists = 1200
    /// Share of tracks without artist_id (0...1).
    var noArtistIdShare = 0.15
    /// Tracks with a v1 analysis (no rhythm): loudness and energies are enough for the stats.
    var analyses = 2500
    /// Share of plays started from a radio or a mood (0...1); half are moods.
    var contextShare = 0.3
    /// Known mood titles (mood_titles); there are also 2 moods without a title.
    var moodTitles = 20
    /// Covers with a saved palette.
    var palettes = 3000
    var seed: UInt32 = 20_261_117
}

/// Local hours weighted: few at night, many in the evening.
private let hourWeights = [2, 1, 1, 0, 0, 1, 2, 4, 6, 5, 4, 4, 5, 5, 4, 4, 5, 6, 8, 9, 9, 8, 6, 4]

func syntheticArtwork(_ i: Int) -> String { "https://example.invalid/art/\(i).jpg" }

/// INSERT in blocks of rows (fewer statements, under SQLite's parameter limit).
private func insertRows(_ db: isolated SQLiteDB, _ head: String, _ rows: [[SQLValue]], chunk: Int = 400) throws {
    var i = 0
    while i < rows.count {
        let part = rows[i..<min(rows.count, i + chunk)]
        let one = "(" + Array(repeating: "?", count: part.first!.count).joined(separator: ", ") + ")"
        let values = Array(repeating: one, count: part.count).joined(separator: ", ")
        try db.execute("\(head) VALUES \(values)", part.flatMap { $0 })
        i += chunk
    }
}

private func jsonText(_ value: Any) -> SQLValue {
    let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("[]".utf8)
    return .text(String(decoding: data, as: UTF8.self))
}

/// Fills the (already migrated) database; returns the number of plays and tracks inserted. Local time from `calendar`.
@discardableResult
func seedSynthetic(_ db: SQLiteDB, _ o: SyntheticOptions = SyntheticOptions(),
                   calendar: Calendar = romeCalendar) async throws -> (plays: Int, tracks: Int) {
    var gen = Palette.Mulberry32(a: o.seed)
    func rnd() -> Double { gen.next() }

    var tracks: [[SQLValue]] = []
    for i in 0..<o.tracks {
        // new artists over time, like the tracks (with the defaults, five tracks per artist)
        let a = i * o.artists / o.tracks
        let withId = rnd() >= o.noArtistIdShare
        // without id, sometimes the same artist written differently (same group in the charts)
        let name = withId || rnd() < 0.5 ? "Artista \(a)" : " artista \(a) "
        let artists = rnd() < 0.1 ? [name, "Ospite \((a * 7) % o.artists)"] : [name]
        let u = rnd()
        let album: String? = u < 0.05 ? nil : "Album \(i / 10)"
        let albumId: String? = album != nil && u < 0.75 ? "MPRE\(i / 10)" : nil
        let duration = 120 + Int((rnd() * 240).rounded(.down))
        tracks.append([.text("syn\(i)"), .text("Brano \(i)"), jsonText(artists), withId ? .text("UC\(a)") : .null,
                       album.map { .text($0) } ?? .null, albumId.map { .text($0) } ?? .null, .int(Int64(duration)),
                       .text(syntheticArtwork(i)), .int(0)])
    }

    let moodParams = (0..<(o.moodTitles + 2)).map { "mp\($0)" }
    var days: [Date] = []
    var d = calendar.startOfDay(for: o.from)
    while d <= o.to {
        days.append(d)
        d = calendar.date(byAdding: .day, value: 1, to: d)!
    }
    let hourTotal = Double(hourWeights.reduce(0, +))
    func hourOf() -> Int {
        var x = rnd() * hourTotal
        for h in 0..<24 {
            x -= Double(hourWeights[h])
            if x < 0 { return h }
        }
        return 23
    }

    var plays: [[SQLValue]] = []
    let startPool = max(1, o.tracks / 6)
    for (di, day) in days.enumerated() {
        // available tracks: from a sixth to the whole library, over time
        let available = min(o.tracks, startPool + (o.tracks - startPool) * di / max(1, days.count - 1))
        for _ in 0..<o.playsPerDay {
            let idx: Int
            if rnd() < 0.5 {
                let r = rnd()
                idx = available - 1 - Int((r * r * r * Double(min(available, 400))).rounded(.down))
            } else {
                let r = rnd()
                idx = Int((r * r * Double(available)).rounded(.down))
            }
            let hour = calendar.date(bySettingHour: hourOf(), minute: 0, second: 0, of: day)!
            let at = StatsTime.ms(hour) + Int64((rnd() * 3_600_000).rounded(.down))
            let u = rnd()
            // counted, skipped or provisional row (0 s)
            let sec: Double
            let counted: Int64
            let skipped: Int64
            if u < 0.84 {
                sec = 90 + rnd() * 210; counted = 1; skipped = 0
            } else if u < 0.99 {
                sec = 2 + rnd() * 25; counted = 0; skipped = 1
            } else {
                sec = 0; counted = 0; skipped = 0
            }
            let v = rnd()
            var ctxType = SQLValue.null
            var ctxId = SQLValue.null
            if v < o.contextShare / 2 {
                ctxType = .text("radio")
                ctxId = .text("mood:\(moodParams[Int((rnd() * Double(moodParams.count)).rounded(.down))])")
            } else if v < o.contextShare {
                ctxType = .text("radio")
                ctxId = .text("station:syn\(idx)")
            }
            let rounded = (sec * 10 + 0.5).rounded(.down) / 10
            plays.append([.text("syn\(idx)"), .int(at), .real(rounded), .int(counted), .int(skipped), ctxType, ctxId])
        }
    }

    var analyses: [[SQLValue]] = []
    let nAnalyses = min(o.analyses, o.tracks)
    let step = Double(o.tracks) / Double(max(1, nAnalyses))
    for n in 0..<nAnalyses {
        let i = min(o.tracks - 1, Int((Double(n) * step).rounded(.down)))
        // version 1: no `rhythm`, which a v2 requires; loudness and energies are enough for the stats
        let data: [String: Any] = [
            "version": 1, "loudnessLufs": -18 + rnd() * 12, "introEnergy": 0.02 + rnd() * 0.3, "outroEnergy": 0.02 + rnd() * 0.3,
        ]
        analyses.append([.text("syn\(i)"), .int(1), jsonText(data), .int(0)])
    }

    func hex() -> String {
        let s = String(Int((rnd() * Double(0xffffff)).rounded(.down)), radix: 16)
        return "#" + String(repeating: "0", count: max(0, 6 - s.count)) + s
    }
    var palettes: [[SQLValue]] = []
    for i in 0..<min(o.palettes, o.tracks) {
        palettes.append([.text(AuroraPalette.paletteKey(syntheticArtwork(i))), jsonText((0..<9).map { _ in hex() }), .int(0)])
    }

    let followed: [[SQLValue]] = (0..<min(100, o.artists)).map { a in
        [.text("UC\(a)"), .text("Artista \(a)"), .text("https://example.invalid/artist/\(a).jpg"), .int(0)]
    }
    let moods: [[SQLValue]] = moodParams.prefix(o.moodTitles).enumerated().map { i, p in [.text(p), .text("Mood \(i)"), .int(0)] }

    let rows = (tracks, plays, analyses, palettes, followed, moods)
    try await db.transaction { db in
        try insertRows(db, "INSERT INTO tracks (id, title, artists_json, artist_id, album, album_id, duration_sec, artwork_url, updated_at)", rows.0)
        try insertRows(db, "INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped, context_type, context_id)", rows.1)
        try insertRows(db, "INSERT INTO track_analysis (track_id, version, data, analyzed_at)", rows.2)
        try insertRows(db, "INSERT INTO artwork_palettes (url, colors, computed_at)", rows.3)
        try insertRows(db, "INSERT INTO followed_artists (artist_id, name, artwork_url, followed_at)", rows.4)
        try insertRows(db, "INSERT INTO mood_titles (params, title, seen_at)", rows.5)
    }
    return (plays.count, tracks.count)
}
