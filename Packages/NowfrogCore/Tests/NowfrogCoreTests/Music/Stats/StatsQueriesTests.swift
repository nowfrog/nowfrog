import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/queries.test.ts` (TZ=Europe/Rome: local hours are Rome's via `romeCalendar`).
final class StatsQueriesTests: XCTestCase {
    private let MIN: Int64 = 60_000
    private let DAY: Int64 = 86_400_000
    /// November 2026 (UTC): every play of the tests falls here unless stated.
    private let R = StatsTimeRange(start: utcMs(2026, 10, 1), end: utcMs(2026, 11, 1))
    private let T0 = utcMs(2026, 10, 10, 12)
    private let rome = romeCalendar.timeZone

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var q: StatsQueries!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        q = StatsQueries(db: db)
    }

    /// SF `Date.UTC(y, m0, d, h, min)`.
    private func utc(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Int64 {
        utcMs(y, m0, d, h) + Int64(min) * 60_000
    }
    private func segs(_ r: StatsTimeRange) throws -> [OffsetSegment] { try StatsTime.offsetSegments(r, timeZone: rome) }
    private func period(_ k: StatsPeriodKind, _ d: Date) -> StatsTimeRange { StatsTime.periodAt(k, d, calendar: romeCalendar).range }
    private func seed(_ plays: [SeedPlay]) async throws { try await seedPlays(db, plays) }
    private func totals(_ m: Double, _ p: Int, _ s: Int, _ t: Int) -> StatsTotals { StatsTotals(minutes: m, plays: p, skips: s, tracks: t) }

    // MARK: totals and playBounds

    func test_minuti_su_tutte_le_righe_ascolti_e_brani_solo_contati_saltati_a_parte() async throws {
        let a = statsTrack("A", ["Artista A"])
        let b = statsTrack("B", ["Artista B"])
        try await seed([
            SeedPlay(a, at: T0, sec: 200),
            SeedPlay(a, at: T0 + MIN, sec: 10, counted: false, skipped: true),
            SeedPlay(b, at: T0 + 2 * MIN, sec: 0, counted: false), // provisional row
        ])
        let t = try await q.totals(R)
        XCTAssertEqual(t, totals(3.5, 1, 1, 1))
    }

    func test_totals_periodo_vuoto() async throws {
        let empty = try await q.totals(R)
        XCTAssertEqual(empty, totals(0, 0, 0, 0))
        try await seed([SeedPlay(statsTrack("A", ["X"]), at: T0, sec: 200)])
        let other = try await q.totals(StatsTimeRange(start: utc(2025, 0, 1), end: utc(2026, 0, 1)))
        XCTAssertEqual(other, totals(0, 0, 0, 0))
    }

    func test_il_confine_del_periodo_e_start_end_escluso() async throws {
        let a = statsTrack("A", ["X"])
        try await seed([SeedPlay(a, at: R.start, sec: 60), SeedPlay(a, at: R.end, sec: 600)])
        let t = try await q.totals(R)
        XCTAssertEqual(t, totals(1, 1, 0, 1))
    }

    func test_playBounds_su_database_vuoto_null_poi_primo_e_ultimo_ascolto() async throws {
        let none = try await q.playBounds()
        XCTAssertNil(none)
        let a = statsTrack("A", ["X"])
        try await seed([
            SeedPlay(a, at: T0 + DAY, sec: 100),
            SeedPlay(a, at: T0, sec: 100),
            SeedPlay(a, at: T0 + 2 * DAY, sec: 0, counted: false),
        ])
        let bounds = try await q.playBounds()
        XCTAssertEqual(bounds, PlayBounds(first: T0, last: T0 + 2 * DAY))
    }

    // MARK: playsStamp

    func test_playsStamp_cambia_con_un_ascolto_nuovo_con_la_fine_di_un_ascolto_e_con_un_ripristino() async throws {
        let empty = try await q.playsStamp()
        XCTAssertNil(empty.first)
        let again = try await q.playsStamp()
        XCTAssertEqual(again, empty)
        let a = statsTrack("A", ["X"])
        try await seed([SeedPlay(a, at: T0, sec: 100)])
        let one = try await q.playsStamp()
        XCTAssertEqual(one.first, T0)
        XCTAssertNotEqual(one.stamp, empty.stamp)
        let id = try await lib.startPlay(a, startedAt: T0 + DAY, context: nil)
        let started = try await q.playsStamp()
        XCTAssertNotEqual(started.stamp, one.stamp)
        try await lib.finishPlay(id, a, Play(trackId: "A", startedAt: T0 + DAY, listenedSec: 150, counted: true, skipped: false))
        let finished = try await q.playsStamp()
        XCTAssertNotEqual(finished.stamp, started.stamp)
        let finishedAgain = try await q.playsStamp()
        XCTAssertEqual(finishedAgain, finished)
        // a restore with the same row count and ids, but other plays
        try await db.execute("DELETE FROM plays")
        try await seed([SeedPlay(a, at: T0 - DAY, sec: 100), SeedPlay(a, at: T0 + DAY, sec: 150)])
        let restored = try await q.playsStamp()
        XCTAssertNotEqual(restored.stamp, finished.stamp)
    }

    // MARK: topArtists

    func test_topArtists_stesso_artista_con_e_senza_id() async throws {
        let x = statsTrack("X", ["Calcutta"], artistId: "UC1")
        let y = statsTrack("Y", ["calcutta "])
        try await seed([
            SeedPlay(x, at: T0, sec: 120),
            SeedPlay(y, at: T0 + MIN, sec: 60),
            SeedPlay(y, at: T0 + 2 * MIN, sec: 30, counted: false, skipped: true), // not counted: out of the minutes
        ])
        let top = try await q.topArtists(R, limit: 10)
        XCTAssertEqual(top.count, 1)
        XCTAssertEqual(top.first?.key, "calcutta")
        XCTAssertEqual(top.first?.name, "Calcutta")
        XCTAssertEqual(top.first?.artistId, "UC1")
        XCTAssertEqual(top.first?.minutes, 3)
        XCTAssertEqual(top.first?.plays, 2)
    }

    func test_topArtists_brano_senza_artisti() async throws {
        try await seed([
            SeedPlay(statsTrack("Z", []), at: T0, sec: 300),
            SeedPlay(statsTrack("W", ["  "]), at: T0 + MIN, sec: 60), // key '' after trim
            SeedPlay(statsTrack("A", ["Artista"]), at: T0 + 2 * MIN, sec: 60),
        ])
        let top = try await q.topArtists(R, limit: 10)
        XCTAssertEqual(top.map(\.key), ["artista"])
        let t = try await q.totals(R)
        XCTAssertEqual(t.minutes, 7)
    }

    func test_ordinamento_minuti_poi_ascolti_poi_ascolto_piu_recente_limit_rispettato() async throws {
        try await seed([
            SeedPlay(statsTrack("a1", ["A"]), at: T0, sec: 60),
            SeedPlay(statsTrack("a2", ["A"]), at: T0 + MIN, sec: 60),
            SeedPlay(statsTrack("b", ["B"]), at: T0 + 2 * MIN, sec: 120),
            SeedPlay(statsTrack("c", ["C"]), at: T0 + 3 * MIN, sec: 120),
            SeedPlay(statsTrack("d", ["D"]), at: T0 + 4 * MIN, sec: 600),
            SeedPlay(statsTrack("e", ["E"]), at: T0 + 5 * MIN, sec: 30),
        ])
        let top = try await q.topArtists(R, limit: 4)
        XCTAssertEqual(top.map(\.key), ["d", "a", "c", "b"]) // a: same minutes as b and c, more plays; c: more recent than b
        XCTAssertEqual(top.map(\.minutes), [10, 2, 2, 2])
        XCTAssertEqual(top.map(\.plays), [1, 2, 1, 1])
    }

    func test_copertina_quella_dell_artista_seguito_altrimenti_del_brano_piu_ascoltato_del_gruppo() async throws {
        try await lib.followArtist(ArtistSummary(id: "UC1", name: "Calcutta", artworkUrl: "https://img/calcutta"))
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta"], artworkUrl: "https://img/x", artistId: "UC1"), at: T0, sec: 100),
            SeedPlay(statsTrack("P", ["Pinguini"], artworkUrl: "https://img/p1"), at: T0 + MIN, sec: 50),
            SeedPlay(statsTrack("Q", ["Pinguini"], artworkUrl: "https://img/p2"), at: T0 + 2 * MIN, sec: 80),
            SeedPlay(statsTrack("R", ["Pinguini"]), at: T0 + 3 * MIN, sec: 10),
        ])
        let top = try await q.topArtists(R, limit: 10)
        XCTAssertEqual(top.map(\.key), ["pinguini", "calcutta"])
        XCTAssertEqual(top.map(\.artworkUrl), ["https://img/p2", "https://img/calcutta"])
        XCTAssertNil(top.first?.artistId)
    }

    // MARK: topAlbums

    func test_due_brani_con_lo_stesso_album_id_un_album() async throws {
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta"], album: "Evergreen", artworkUrl: "https://img/ev", albumId: "MPRE1"), at: T0, sec: 120),
            SeedPlay(statsTrack("Y", ["Calcutta"], album: "Evergreen", artworkUrl: "https://img/ev", albumId: "MPRE1"), at: T0 + MIN, sec: 60),
        ])
        let top = try await q.topAlbums(R, limit: 10)
        XCTAssertEqual(top, [RankedAlbum(key: "MPRE1", title: "Evergreen", albumId: "MPRE1", artists: ["Calcutta"],
                                         artworkUrl: "https://img/ev", minutes: 3, plays: 2)])
    }

    func test_album_senza_id_raggruppato_per_nome_e_artista_con_albumId_indefinito() async throws {
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta"], album: "Mainstream"), at: T0, sec: 60),
            SeedPlay(statsTrack("Y", ["calcutta"], album: "MAINSTREAM"), at: T0 + MIN, sec: 60),
            SeedPlay(statsTrack("Z", ["Altri"], album: "Mainstream"), at: T0 + 2 * MIN, sec: 30),
        ])
        let top = try await q.topAlbums(R, limit: 10)
        XCTAssertEqual(top.map(\.key), ["name:mainstream|calcutta", "name:mainstream|altri"])
        XCTAssertEqual(top.map(\.minutes), [2, 0.5])
        XCTAssertEqual(top.map(\.plays), [2, 1])
        XCTAssertNil(top.first?.albumId)
    }

    func test_artisti_dell_album_quelli_dell_album_salvato_altrimenti_il_primo_artista_del_brano() async throws {
        try await lib.saveAlbum(AlbumSummary(id: "MPRE1", title: "Evergreen", artists: ["Calcutta", "Coez"]))
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta", "Ospite"], album: "Evergreen", albumId: "MPRE1"), at: T0, sec: 180),
            SeedPlay(statsTrack("Y", ["Pinguini", "Feat"], album: "Ridere", albumId: "MPRE2"), at: T0 + MIN, sec: 120),
            SeedPlay(statsTrack("Z", ["  Altri ", "Feat"], album: "Senza id"), at: T0 + 2 * MIN, sec: 60),
            SeedPlay(statsTrack("W", [], album: "Nessuno", albumId: "MPRE3"), at: T0 + 3 * MIN, sec: 30),
        ])
        let top = try await q.topAlbums(R, limit: 10)
        XCTAssertEqual(top.map(\.key), ["MPRE1", "MPRE2", "name:senza id|altri", "MPRE3"])
        XCTAssertEqual(top.map(\.artists), [["Calcutta", "Coez"], ["Pinguini"], ["Altri"], []])
    }

    func test_album_null_assente() async throws {
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta"]), at: T0, sec: 600),
            SeedPlay(statsTrack("Y", ["Calcutta"], albumId: "MPRE9"), at: T0 + MIN, sec: 600),
            SeedPlay(statsTrack("Z", ["Calcutta"], album: "Evergreen"), at: T0 + 2 * MIN, sec: 60),
        ])
        let top = try await q.topAlbums(R, limit: 10)
        XCTAssertEqual(top.map(\.key), ["name:evergreen|calcutta"])
    }

    // MARK: periodSummary

    func test_periodSummary_uguale_a_totals_topArtists_topTracks_topAlbums() async throws {
        let rnd = StatsLcg(11)
        let tracks: [Track] = (0..<40).map { i in
            let first = i % 2 == 0 ? "Artista \(i % 6)" : " artista \(i % 6) "
            return statsTrack("T\(i)", i % 9 == 0 ? [] : [first, "Ospite"],
                              album: i % 5 == 0 ? nil : "Album \(i % 8)",
                              artworkUrl: i % 7 == 0 ? nil : "https://example.invalid/\(i).jpg",
                              albumId: i % 4 == 0 ? nil : "MP\(i % 8)",
                              artistId: i % 3 == 0 ? nil : "UC\(i % 6)")
        }
        let span = Double(R.end - R.start)
        var plays: [SeedPlay] = []
        for _ in 0..<300 {
            let u = rnd.next()
            let pick = rnd.next() * rnd.next()
            let track = tracks[Int((pick * Double(tracks.count)).rounded(.down))]
            let at = R.start + Int64((rnd.next() * span).rounded(.down))
            let sec = u < 0.1 ? 0 : (rnd.next() * 300).rounded(.down)
            plays.append(SeedPlay(track, at: at, sec: sec, counted: u >= 0.25, skipped: u >= 0.1 && u < 0.25))
        }
        // ties: same instant and same seconds
        plays.append(SeedPlay(tracks[1], at: T0, sec: 100))
        plays.append(SeedPlay(tracks[3], at: T0, sec: 100))
        try await seed(plays)
        let cases: [(StatsTimeRange, Int)] = [
            (R, 5),
            (R, 50),
            (StatsTimeRange(start: T0 - 3 * DAY, end: T0 + 3 * DAY), 3),
            (StatsTimeRange(start: utc(2025, 0, 1), end: utc(2025, 1, 1)), 10),
        ]
        for (r, limit) in cases {
            let summary = try await q.periodSummary(r, limit: limit)
            let expected = StatsPeriodSummary(totals: try await q.totals(r), artists: try await q.topArtists(r, limit: limit),
                                              tracks: try await q.topTracks(r, limit: limit), albums: try await q.topAlbums(r, limit: limit))
            XCTAssertEqual(summary, expected)
        }
    }

    // MARK: topTracks

    func test_ordinati_per_ascolti_piu_ascolti_ma_meno_minuti_sta_sopra_plays_esatto() async throws {
        let p = statsTrack("P", ["A"])
        let longer = statsTrack("Q", ["B"])
        try await seed([
            SeedPlay(p, at: T0, sec: 40),
            SeedPlay(p, at: T0 + MIN, sec: 40),
            SeedPlay(p, at: T0 + 2 * MIN, sec: 40),
            SeedPlay(p, at: T0 + 3 * MIN, sec: 5, counted: false, skipped: true),
            SeedPlay(longer, at: T0 + 4 * MIN, sec: 600),
        ])
        let top = try await q.topTracks(R, limit: 10)
        XCTAssertEqual(top.map(\.track.id), ["P", "Q"])
        XCTAssertEqual(top.map(\.plays), [3, 1])
        XCTAssertEqual(top.map(\.minutes), [2, 10])
        XCTAssertEqual(top.first?.track, p)
    }

    func test_a_parita_di_ascolti_vince_chi_ha_piu_minuti_poi_il_piu_recente_limit_rispettato() async throws {
        try await seed([
            SeedPlay(statsTrack("a", ["A"]), at: T0, sec: 60),
            SeedPlay(statsTrack("b", ["B"]), at: T0 + MIN, sec: 120),
            SeedPlay(statsTrack("c", ["C"]), at: T0 + 2 * MIN, sec: 60),
        ])
        let top = try await q.topTracks(R, limit: 2)
        XCTAssertEqual(top.map(\.track.id), ["b", "c"])
    }

    func test_topTracks_con_artistKey_solo_i_brani_del_gruppo() async throws {
        try await seed([
            SeedPlay(statsTrack("X", ["Calcutta"], artistId: "UC1"), at: T0, sec: 60),
            SeedPlay(statsTrack("Y", [" calcutta", "Altri"]), at: T0 + MIN, sec: 60),
            SeedPlay(statsTrack("Z", ["Altri", "Calcutta"]), at: T0 + 2 * MIN, sec: 600),
        ])
        let top = try await q.topTracks(R, limit: 5, options: TopTracksOptions(artistKey: "calcutta"))
        XCTAssertEqual(top.map(\.track.id).sorted(), ["X", "Y"])
    }

    func test_hours_23_5_attraversa_la_mezzanotte_solo_gli_ascolti_tra_le_23_e_le_5_locali() async throws {
        let at = { (d: Int, h: Int, m: Int) in romeMs(2026, 10, d, h, m) }
        try await seed([
            SeedPlay(statsTrack("late", ["A"]), at: at(10, 23, 30), sec: 60),
            SeedPlay(statsTrack("early", ["B"]), at: at(11, 4, 59), sec: 60),
            SeedPlay(statsTrack("five", ["C"]), at: at(11, 5, 0), sec: 600),
            SeedPlay(statsTrack("noon", ["D"]), at: at(11, 12, 0), sec: 600),
            SeedPlay(statsTrack("ten", ["E"]), at: at(11, 22, 59), sec: 600),
        ])
        let s = try segs(R)
        let night = try await q.topTracks(R, limit: 10, options: TopTracksOptions(hours: StatsHourWindow(from: 23, to: 5, segs: s)))
        XCTAssertEqual(night.map(\.track.id).sorted(), ["early", "late"])
        let morning = try await q.topTracks(R, limit: 10, options: TopTracksOptions(hours: StatsHourWindow(from: 5, to: 12, segs: s)))
        XCTAssertEqual(morning.map(\.track.id), ["five"])
    }

    // MARK: buckets

    func test_buckets_ascolto_alle_00_30_del_giorno_del_cambio() async throws {
        let at = utc(2026, 2, 28, 23, 30) // 00:30 of Sunday 29/3 in Rome, still standard time
        try await seed([SeedPlay(statsTrack("A", ["X"]), at: at, sec: 600)])
        let week = period(.week, romeDate(2026, 2, 29, 12))
        let b = try await q.buckets(week, segs: try segs(week))
        XCTAssertEqual(b.byHour.count, 24)
        XCTAssertEqual(b.byWeekday.count, 7)
        XCTAssertEqual(b.byHour[0], 10)
        XCTAssertEqual(b.byWeekday[6], 10)
        XCTAssertEqual(b.byDay, [utc(2026, 2, 29) / DAY: 10])
    }

    func test_buckets_con_TZ_Asia_Kolkata_le_18_45_UTC_sono_le_00_15_locali() async throws {
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        let at = utc(2026, 0, 1, 18, 45)
        try await seed([SeedPlay(statsTrack("A", ["X"]), at: at, sec: 120)])
        let r = StatsTimeRange(start: utc(2026, 0, 1), end: utc(2026, 0, 3))
        let b = try await q.buckets(r, segs: try StatsTime.offsetSegments(r, timeZone: kolkata))
        XCTAssertEqual(b.byHour[0], 2)
        XCTAssertEqual(b.byHour.reduce(0, +), 2)
        XCTAssertEqual(b.byWeekday[4], 2) // Friday 2/1/2026
        XCTAssertEqual(b.byDay, [utc(2026, 0, 2) / DAY: 2])
    }

    func test_minuti_di_tutte_le_righe_distribuiti_per_ora_giorno_e_giorno_della_settimana() async throws {
        let at = { (d: Int, h: Int) in romeMs(2026, 10, d, h, 10) }
        try await seed([
            SeedPlay(statsTrack("A", ["X"]), at: at(16, 8), sec: 60), // Monday
            SeedPlay(statsTrack("A", ["X"]), at: at(16, 8), sec: 30, counted: false, skipped: true),
            SeedPlay(statsTrack("B", ["Y"]), at: at(18, 21), sec: 120), // Wednesday
        ])
        let b = try await q.buckets(R, segs: try segs(R))
        XCTAssertEqual(b.byHour[8], 1.5)
        XCTAssertEqual(b.byHour[21], 2)
        XCTAssertEqual(b.byWeekday, [1.5, 0, 2, 0, 0, 0, 0])
        XCTAssertEqual(b.byDay[utc(2026, 10, 16) / DAY], 1.5)
        XCTAssertEqual(b.byDay[utc(2026, 10, 18) / DAY], 2)
    }

    func test_started_at_frazionario_da_un_backup_ore_giorni_e_giorni_della_settimana_interi() async throws {
        let at = Double(romeMs(2026, 10, 16, 8, 10)) + 0.5 // Monday 8:10
        let track = statsTrack("A", ["X"])
        try await db.transaction { db in try MusicLibrary.upsertTrack(db, track, 1) }
        try await db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('A', ?, 60, 1, 0)", [.real(at)])
        let ty = try await db.query("SELECT typeof(started_at) AS ty FROM plays")
        XCTAssertEqual(ty.first?["ty"]?.string, "real")
        let b = try await q.buckets(R, segs: try segs(R))
        XCTAssertEqual(b.byHour[8], 1)
        XCTAssertEqual(b.byHour.reduce(0, +), 1)
        XCTAssertEqual(b.byWeekday, [1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(b.byDay, [utc(2026, 10, 16) / DAY: 1])
    }

    func test_tratti_piu_larghi_del_periodo_contano_solo_gli_ascolti_del_periodo() async throws {
        let a = statsTrack("A", ["X"])
        try await seed([SeedPlay(a, at: romeMs(2026, 10, 16, 9), sec: 60), SeedPlay(a, at: romeMs(2026, 10, 17, 9), sec: 120)])
        let day = StatsTimeRange(start: romeMs(2026, 10, 17), end: romeMs(2026, 10, 18))
        let b = try await q.buckets(day, segs: try segs(R))
        XCTAssertEqual(b.byDay, [utc(2026, 10, 17) / DAY: 2])
        XCTAssertEqual(b.byHour[9], 2)
    }

    func test_buckets_uguale_al_calcolo_diretto_su_dati_casuali_anche_nelle_settimane_del_cambio_d_ora() async throws {
        let rnd = StatsLcg(7)
        let from = romeMs(2026, 2, 20)
        let to = romeMs(2026, 10, 5)
        let plays: [SeedPlay] = (0..<400).map { i in
            let at = Int64((Double(from) + rnd.next() * Double(to - from)).rounded(.down))
            let sec = (rnd.next() * 300).rounded(.down)
            return SeedPlay(statsTrack("T\(i % 7)", ["X"]), at: at, sec: sec)
        }
        try await seed(plays)
        let ranges = [
            period(.week, romeDate(2026, 2, 29, 12)),
            period(.week, romeDate(2026, 9, 25, 12)),
            period(.month, romeDate(2026, 4, 1)),
            period(.year, romeDate(2026, 4, 1)),
        ]
        let round = { (x: Double) in (x * 1e6).rounded() / 1e6 }
        for r in ranges {
            let b = try await q.buckets(r, segs: try segs(r))
            var byDay: [Int64: Double] = [:]
            var byHour = [Double](repeating: 0, count: 24)
            var byWeekday = [Double](repeating: 0, count: 7)
            for p in plays where p.at >= r.start && p.at < r.end {
                let c = romeCalendar.dateComponents([.year, .month, .day, .hour, .weekday], from: DiscoveryPeriods.date(p.at))
                let k = utcMs(c.year!, c.month! - 1, c.day!) / DAY
                byDay[k, default: 0] += p.sec / 60
                byHour[c.hour!] += p.sec / 60
                byWeekday[(c.weekday! - 1 + 6) % 7] += p.sec / 60
            }
            XCTAssertEqual(b.byHour.map(round), byHour.map(round))
            XCTAssertEqual(b.byWeekday.map(round), byWeekday.map(round))
            XCTAssertEqual(b.byDay.mapValues(round), byDay.mapValues(round))
        }
    }

    func test_periodo_vuoto_o_senza_tratti_tutto_a_zero() async throws {
        let b = try await q.buckets(R, segs: [])
        XCTAssertEqual(b.byHour, [Double](repeating: 0, count: 24))
        XCTAssertEqual(b.byWeekday, [Double](repeating: 0, count: 7))
        XCTAssertEqual(b.byDay.count, 0)
    }

    // MARK: segmentsCte

    func test_segmentsCte_una_riga_di_VALUES_per_tratto_scarto_intero() {
        let cte = StatsQueries.segmentsCte([
            OffsetSegment(start: 0, end: 10, offsetMs: 3_600_000),
            OffsetSegment(start: 10, end: 20, offsetMs: 7_200_000),
        ])
        XCTAssertEqual(cte.sql, "seg(a, b, o) AS (VALUES (CAST(? AS INTEGER), CAST(? AS INTEGER), CAST(? AS INTEGER)), (CAST(? AS INTEGER), CAST(? AS INTEGER), CAST(? AS INTEGER)))")
        XCTAssertEqual(cte.params, [0, 10, 3_600_000, 10, 20, 7_200_000])
    }

    func test_segmentsCte_con_un_intervallo_tratti_ritagliati_quelli_fuori_tolti() {
        let s = [
            OffsetSegment(start: 0, end: 10, offsetMs: 1),
            OffsetSegment(start: 10, end: 20, offsetMs: 2),
            OffsetSegment(start: 20, end: 30, offsetMs: 3),
        ]
        XCTAssertEqual(StatsQueries.segmentsCte(s, within: StatsTimeRange(start: 12, end: 20)).params, [12, 20, 2])
        XCTAssertEqual(StatsQueries.segmentsCte(s, within: StatsTimeRange(start: 5, end: 25)).params, [5, 10, 1, 10, 20, 2, 20, 25, 3])
        XCTAssertEqual(StatsQueries.segmentsCte(s, within: StatsTimeRange(start: 40, end: 50)).params, [])
    }

    func test_segmentsCte_nessun_tratto_una_tabella_vuota_valida() async throws {
        let cte = StatsQueries.segmentsCte([])
        XCTAssertEqual(cte.params, [])
        let rows = try await db.query("WITH \(cte.sql) SELECT * FROM seg")
        XCTAssertEqual(rows.count, 0)
    }

    // MARK: discovery

    private var warmupEnd: Int64 { utc(2026, 10, 15) }
    private func nov(_ d: Int) -> Int64 { utc(2026, 10, d, 12) }

    private func seedDiscovery() async throws {
        try await seed([
            // B: first play in the period but before the end of the warm-up
            SeedPlay(statsTrack("b", ["B"]), at: nov(5), sec: 600),
            SeedPlay(statsTrack("b", ["B"]), at: nov(20), sec: 1200),
            // C: already played before the period (October)
            SeedPlay(statsTrack("c", ["C"]), at: utc(2026, 9, 5), sec: 60),
            SeedPlay(statsTrack("c", ["C"]), at: nov(21), sec: 600),
            // D: a non-counted row before the warm-up is not a first play
            SeedPlay(statsTrack("d", ["D"]), at: nov(2), sec: 5, counted: false, skipped: true),
            // A: new, 15 counted minutes (plus a non-counted row, out of the counted minutes)
            SeedPlay(statsTrack("a1", ["A"]), at: nov(22), sec: 600),
            SeedPlay(statsTrack("a2", ["a "]), at: nov(23), sec: 300),
            SeedPlay(statsTrack("a2", ["a "]), at: nov(23) + MIN, sec: 300, counted: false, skipped: true),
            // track without artists: counts in the period minutes; a play before the warm-up (NULL key) removes no one
            SeedPlay(statsTrack("z", []), at: nov(24), sec: 300),
            SeedPlay(statsTrack("z0", []), at: nov(3), sec: 0),
        ])
    }

    func test_discovery_periodo_di_avvio() async throws {
        try await seedDiscovery()
        let d = try await q.discovery(R, warmupEnd: warmupEnd)
        XCTAssertEqual(d.artists.map(\.key), ["a"])
        XCTAssertEqual(d.artists.map(\.minutes), [15])
        XCTAssertEqual(d.artists.map(\.plays), [2])
        XCTAssertEqual(d.minutesShare, 0.25)
        let empty = try await q.discovery(StatsTimeRange(start: utc(2025, 0, 1), end: utc(2025, 1, 1)), warmupEnd: warmupEnd)
        XCTAssertEqual(empty, StatsDiscovery(artists: [], minutesShare: 0))
    }

    func test_discovery_righe_non_contate_prima_dell_avvio_non_fanno_un_primo_ascolto() async throws {
        try await seedDiscovery()
        try await seed([SeedPlay(statsTrack("d", ["D"]), at: nov(25), sec: 60)])
        let d = try await q.discovery(R, warmupEnd: warmupEnd)
        XCTAssertEqual(d.artists.map(\.key), ["a", "d"])
        XCTAssertEqual(d.minutesShare, 16.0 / 61.0, accuracy: 1e-10)
    }

    func test_firstPlays_primo_ascolto_contato_di_sempre_per_chiave() async throws {
        try await seedDiscovery()
        let fp = try await q.firstPlays(["a", "b", "c", "d", "nessuno"])
        XCTAssertEqual(fp, ["a": nov(22), "b": nov(5), "c": utc(2026, 9, 5)])
        let none = try await q.firstPlays([])
        XCTAssertEqual(none.count, 0)
    }

    func test_comebacks_100_giorni_gapDays_100_60_giorni_nessun_risultato() async throws {
        let d0 = utc(2026, 7, 1, 12)
        let a = statsTrack("a", ["A"], artistId: "UC_A")
        let b = statsTrack("b", ["B"])
        try await seed([
            SeedPlay(a, at: d0, sec: 100),
            SeedPlay(a, at: d0 + 50 * DAY, sec: 5, counted: false, skipped: true), // not counted: does not break the gap
            SeedPlay(a, at: d0 + 100 * DAY, sec: 100),
            SeedPlay(a, at: d0 + 101 * DAY, sec: 100),
            SeedPlay(b, at: d0 + 40 * DAY, sec: 100),
            SeedPlay(b, at: d0 + 100 * DAY, sec: 100),
        ])
        let r = StatsTimeRange(start: d0 + 95 * DAY, end: d0 + 120 * DAY)
        let got = try await q.comebacks(r, minGapMs: 90 * DAY)
        XCTAssertEqual(got, [Comeback(key: "a", name: "A", artistId: "UC_A", gapDays: 100, at: d0 + 100 * DAY)])
        // the comeback before the period does not count
        let later = try await q.comebacks(StatsTimeRange(start: d0 + 101 * DAY, end: d0 + 120 * DAY), minGapMs: 90 * DAY)
        XCTAssertEqual(later, [])
    }

    func test_comebacks_uguale_al_calcolo_diretto_su_dati_casuali() async throws {
        let rnd = StatsLcg(7)
        let d0 = utc(2025, 0, 1)
        let tracks: [Track] = (0..<12).map { i in
            statsTrack("t\(i)", ["Artista \(i % 4)"], artistId: i % 3 == 0 ? "UC\(i % 4)" : nil)
        }
        var plays: [SeedPlay] = []
        for _ in 0..<160 {
            let track = tracks[Int((rnd.next() * Double(tracks.count)).rounded(.down))]
            let days = Int64((rnd.next() * 700).rounded(.down))
            let within = Int64((rnd.next() * Double(DAY)).rounded(.down))
            let counted = rnd.next() < 0.85
            plays.append(SeedPlay(track, at: d0 + days * DAY + within, sec: 100, counted: counted))
        }
        try await seed(plays)
        let gap = 40 * DAY
        var found = 0
        let ranges = [
            StatsTimeRange(start: d0, end: d0 + 700 * DAY),
            StatsTimeRange(start: d0 + 300 * DAY, end: d0 + 500 * DAY),
            StatsTimeRange(start: d0 + 650 * DAY, end: d0 + 680 * DAY),
        ]
        for r in ranges {
            // direct computation: per key, counted plays in order up to the end of the period
            var byKey: [String: [Int64]] = [:]
            for p in plays where p.counted && p.at < r.end {
                byKey[p.track.artists[0].lowercased(), default: []].append(p.at)
            }
            var expected: [(key: String, gap: Int64, at: Int64)] = []
            for (k, list) in byKey {
                let ats = list.sorted()
                var best: (gap: Int64, at: Int64)?
                for i in 1..<max(1, ats.count) {
                    let g = ats[i] - ats[i - 1]
                    if ats[i] < r.start || g < gap { continue }
                    if best == nil || g > best!.gap || (g == best!.gap && ats[i] > best!.at) { best = (g, ats[i]) }
                }
                if let best { expected.append((k, best.gap, best.at)) }
            }
            expected.sort { a, b in
                if a.gap != b.gap { return a.gap > b.gap }
                if a.at != b.at { return a.at > b.at }
                return a.key < b.key
            }
            let got = try await q.comebacks(r, minGapMs: gap)
            XCTAssertEqual(got.map(\.key), expected.map(\.key))
            XCTAssertEqual(got.map(\.gapDays), expected.map { Int($0.gap / DAY) })
            XCTAssertEqual(got.map(\.at), expected.map(\.at))
            found += got.count
            for c in got { XCTAssertEqual(c.artistId, "UC\(c.key.suffix(1))") }
        }
        XCTAssertGreaterThan(found, 0)
    }

    func test_loops_5_ascolti_contati_entro_3_giorni_presente_5_ascolti_in_4_giorni_assente() async throws {
        let t = statsTrack("T", ["X"])
        let u = statsTrack("U", ["Y"])
        let step = Int64((0.7 * Double(DAY)).rounded())
        var plays = (0..<5).map { SeedPlay(t, at: T0 + Int64($0) * step, sec: 100) }
        plays.append(SeedPlay(t, at: T0 + step + MIN, sec: 5, counted: false, skipped: true))
        plays += (0..<5).map { SeedPlay(u, at: T0 + Int64($0) * DAY, sec: 100) }
        plays.append(SeedPlay(u, at: T0 + 2 * DAY + MIN, sec: 5, counted: false, skipped: true))
        try await seed(plays)
        let loops = try await q.loops(R, minPlays: 5, windowMs: 3 * DAY)
        XCTAssertEqual(loops.map(\.track.id), ["T"])
        XCTAssertEqual(loops.map(\.plays), [5])
        XCTAssertEqual(loops.map(\.at), [T0 + 4 * step])
        XCTAssertEqual(loops.first?.track, t)
    }

    func test_mostSkipped_esclude_un_brano_saltato_1_volta_e_ordina_per_numero_di_salti() async throws {
        let s1 = statsTrack("S1", ["X"])
        let s2 = statsTrack("S2", ["Y"])
        let s3 = statsTrack("S3", ["Z"])
        let skip = { (t: Track, at: Int64) in SeedPlay(t, at: at, sec: 5, counted: false, skipped: true) }
        try await seed([
            skip(s2, T0), skip(s2, T0 + MIN),
            skip(s1, T0 + 2 * MIN), skip(s1, T0 + 3 * MIN), skip(s1, T0 + 4 * MIN),
            skip(s3, T0 + 5 * MIN),
            SeedPlay(s3, at: T0 + 6 * MIN, sec: 200),
        ])
        let top = try await q.mostSkipped(R, limit: 5, minSkips: 2)
        XCTAssertEqual(top.map(\.track.id), ["S1", "S2"])
        XCTAssertEqual(top.map(\.skips), [3, 2])
        XCTAssertEqual(top.first?.track, s1)
        let one = try await q.mostSkipped(R, limit: 1, minSkips: 2)
        XCTAssertEqual(one.count, 1)
    }

    func test_activeDays_giorni_locali_con_almeno_un_ascolto_contato_in_ordine() async throws {
        let at = { (d: Int, h: Int) in romeMs(2026, 10, d, h, 30) }
        try await seed([
            SeedPlay(statsTrack("A", ["X"]), at: at(16, 23), sec: 60),
            SeedPlay(statsTrack("A", ["X"]), at: at(16, 0), sec: 60),
            SeedPlay(statsTrack("B", ["Y"]), at: at(18, 12), sec: 5, counted: false, skipped: true),
            SeedPlay(statsTrack("B", ["Y"]), at: at(12, 9), sec: 60),
        ])
        let days = try await q.activeDays(try segs(R))
        XCTAssertEqual(days, [utc(2026, 10, 12) / DAY, utc(2026, 10, 16) / DAY])
        let none = try await q.activeDays([])
        XCTAssertEqual(none, [])
    }

    // MARK: mood and colours

    private func analysis(_ trackId: String, _ version: Int, _ data: String) async throws {
        try await db.execute("INSERT INTO track_analysis (track_id, version, data, analyzed_at) VALUES (?, ?, ?, 1)",
                             [.text(trackId), .int(Int64(version)), .text(data)])
    }

    private func data(_ loudness: Double, _ intro: Double, _ outro: Double, version: Int = StatsQueries.analysisVersion) -> String {
        "{\"version\":\(version),\"loudnessLufs\":\(loudness),\"peak\":0.9,\"startSec\":0,\"endSec\":200,"
            + "\"introEnergy\":\(intro),\"outroEnergy\":\(outro),\"outroShape\":\"cut\"}"
    }

    func test_energy_analisi_v1_e_v2_non_versioni_future_analyzedTracks_conta_i_brani_distinti() async throws {
        let v = StatsQueries.analysisVersion
        let at = { (h: Int, m: Int) in romeMs(2026, 10, 16, h, m) } // Monday
        try await analysis("A", v, data(-10, 0.2, 0.4))
        // a v1 analysis (phase 5) stays valid for the mood until it is redone in v2
        try await analysis("D", 1, data(-20, 0.1, 0.1, version: 1))
        try await analysis("B", v + 1, data(-5, 0.9, 0.9))
        try await analysis("E", v, "non json")
        try await seed([
            SeedPlay(statsTrack("A", ["X"]), at: at(8, 0), sec: 200),
            SeedPlay(statsTrack("A", ["X"]), at: at(8, 30), sec: 200),
            SeedPlay(statsTrack("A", ["X"]), at: at(9, 0), sec: 5, counted: false, skipped: true),
            SeedPlay(statsTrack("D", ["X"]), at: at(8, 40), sec: 200),
            SeedPlay(statsTrack("B", ["X"]), at: at(8, 50), sec: 200),
            SeedPlay(statsTrack("C", ["X"]), at: at(8, 55), sec: 200),
            SeedPlay(statsTrack("E", ["X"]), at: at(8, 56), sec: 200),
        ])
        let e = try await q.energy(R, segs: try segs(R))
        XCTAssertEqual(e.analyzedTracks, 2)
        XCTAssertEqual(e.byHour.count, 24)
        XCTAssertEqual(e.byWeekday.count, 7)
        XCTAssertEqual(e.byHour[8].plays, 3)
        XCTAssertEqual(e.byHour[8].loudness, -40.0 / 3, accuracy: 1e-10)
        XCTAssertEqual(e.byHour[8].rms, 0.7 / 3, accuracy: 1e-10)
        XCTAssertEqual(e.byHour[9], EnergyBucket(plays: 0, loudness: 0, rms: 0))
        XCTAssertEqual(e.byWeekday[0], e.byHour[8])
        XCTAssertEqual(e.byWeekday[1].plays, 0)
        XCTAssertEqual(e.overall, e.byHour[8])
    }

    func test_energy_periodo_senza_ascolti_analizzati_overall_null_secchi_a_zero() async throws {
        try await seed([SeedPlay(statsTrack("C", ["X"]), at: T0, sec: 200)])
        let e = try await q.energy(R, segs: try segs(R))
        XCTAssertEqual(e.analyzedTracks, 0)
        XCTAssertNil(e.overall)
        XCTAssertTrue(e.byHour.allSatisfy { $0.plays == 0 && $0.loudness == 0 && $0.rms == 0 })
        let noSegs = try await q.energy(R, segs: [])
        XCTAssertNil(noSegs.overall)
    }

    func test_moodListening_righe_senza_contesto_o_senza_titolo() async throws {
        try await lib.saveMoodTitle("abc", "Chill")
        let t = statsTrack("A", ["X"])
        try await seed([
            SeedPlay(t, at: T0, sec: 120, contextType: "radio", contextId: "mood:abc"),
            SeedPlay(t, at: T0 + MIN, sec: 60, counted: false, skipped: true, contextType: "radio", contextId: "mood:abc"),
            SeedPlay(t, at: T0 + 2 * MIN, sec: 600, contextType: "radio", contextId: "mood:zzz"),
            SeedPlay(t, at: T0 + 3 * MIN, sec: 600),
            SeedPlay(t, at: T0 + 4 * MIN, sec: 600, contextType: "playlist", contextId: "mood:abc"),
        ])
        let moods = try await q.moodListening(R)
        XCTAssertEqual(moods, [MoodListening(params: "abc", title: "Chill", minutes: 3)])
    }

    func test_moodListening_ordinate_per_minuti() async throws {
        try await lib.saveMoodTitle("abc", "Chill")
        try await lib.saveMoodTitle("def", "Focus")
        let t = statsTrack("A", ["X"])
        try await seed([
            SeedPlay(t, at: T0, sec: 120, contextType: "radio", contextId: "mood:abc"),
            SeedPlay(t, at: T0 + MIN, sec: 600, contextType: "radio", contextId: "mood:def"),
        ])
        let moods = try await q.moodListening(R)
        XCTAssertEqual(moods.map(\.params), ["def", "abc"])
        XCTAssertEqual(moods.map(\.minutes), [10, 2])
    }

    func test_palettes_una_riga_corrotta_si_salta() async throws {
        let nine = { (c: String) in [String](repeating: c, count: 9) }
        let big = { (id: String) in "https://lh3.googleusercontent.com/\(id)=w544-h544" }
        let key = { (id: String) in AuroraPalette.paletteKey(big(id)) }
        try await lib.savePalette(key("a"), nine("#112233"))
        try await db.execute("INSERT INTO artwork_palettes (url, colors, computed_at) VALUES (?, ?, 1)", [.text(key("b")), .text("non json")])
        try await lib.savePalette(key("c"), ["#112233"]) // a single colour
        try await lib.savePalette(key("d"), Array(nine("#aabbcc").dropFirst()) + ["rosso"])
        try await lib.savePalette(key("e"), nine("#445566"))
        let got = try await q.palettes([big("e"), big("a"), big("b"), big("c"), big("d"), big("manca")])
        XCTAssertEqual(got, [nine("#445566"), nine("#112233")])
        let none = try await q.palettes([])
        XCTAssertEqual(none, [])
    }

    // MARK: extra (no SF case in queries.test.ts): the remaining SQL runs and counts as documented

    func test_milestoneCounts_artisti_notte_fan_esploratore_e_album_di_fila() async throws {
        let at = { (m0: Int, d: Int, h: Int) in romeMs(2026, m0, d, h) }
        var plays: [SeedPlay] = []
        // first counted play ever: 1 January; warm-up ends 31 January → explorer counts from March
        plays.append(SeedPlay(statsTrack("x", ["X"]), at: at(0, 1, 12), sec: 100))
        plays.append(SeedPlay(statsTrack("x", ["X"]), at: at(0, 2, 2), sec: 100)) // night
        plays.append(SeedPlay(statsTrack("x", ["X"]), at: at(0, 3, 4), sec: 100)) // night
        plays.append(SeedPlay(statsTrack("y", ["Y"]), at: at(0, 3, 5), sec: 100)) // 5:00 is not night
        // March: three new artists; April: one
        for (i, name) in ["M1", "M2", "M3"].enumerated() {
            plays.append(SeedPlay(statsTrack("m\(i)", [name]), at: at(2, 10 + i, 12), sec: 100))
        }
        plays.append(SeedPlay(statsTrack("n", ["N1"]), at: at(3, 10, 12), sec: 100))
        // an album played 8 times in a row, then 7 times (not enough), from the same album context
        for i in 0..<8 {
            plays.append(SeedPlay(statsTrack("al\(i)", ["Y"]), at: at(4, 1, 12) + Int64(i) * MIN, sec: 100,
                                  contextType: "album", contextId: "MPRE1"))
        }
        for i in 0..<7 {
            plays.append(SeedPlay(statsTrack("bl\(i)", ["Y"]), at: at(4, 2, 12) + Int64(i) * MIN, sec: 100,
                                  contextType: "album", contextId: "MPRE2"))
        }
        try await seed(plays)
        let all = StatsTime.allTime(at(0, 1, 12), now: romeDate(2026, 10, 17), calendar: romeCalendar)
        let counts = try await q.milestoneCounts(try segs(all.range))
        XCTAssertEqual(counts, MilestoneCounts(artists: 6, night: 2, fan: 16, explorer: 3, album: 1))
    }

    func test_historyPage_salta_le_righe_provvisorie_e_pagina_per_id() async throws {
        let a = statsTrack("A", ["X", "Y"], album: "Disco")
        let b = statsTrack("B", ["Z"])
        try await seed([
            SeedPlay(a, at: T0, sec: 100, contextType: "album", contextId: "MP1"),
            SeedPlay(b, at: T0 + MIN, sec: 0, counted: false), // provisional: out
            SeedPlay(b, at: T0 + 2 * MIN, sec: 5, counted: false, skipped: true),
        ])
        let page = try await q.historyPage(afterId: 0, limit: 10)
        XCTAssertEqual(page, [
            HistoryRow(id: 1, startedAt: T0, title: "Brano A", artists: ["X", "Y"], album: "Disco", listenedSec: 100,
                       counted: true, skipped: false, contextType: "album"),
            HistoryRow(id: 3, startedAt: T0 + 2 * MIN, title: "Brano B", artists: ["Z"], album: nil, listenedSec: 5,
                       counted: false, skipped: true, contextType: nil),
        ])
        let next = try await q.historyPage(afterId: 1, limit: 1)
        XCTAssertEqual(next.map(\.id), [3])
    }
}
