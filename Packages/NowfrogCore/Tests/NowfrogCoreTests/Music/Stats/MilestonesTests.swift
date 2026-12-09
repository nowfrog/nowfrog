import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/milestones.test.ts` (TZ=Europe/Rome).
final class MilestonesTests: XCTestCase {
    private let MIN: Int64 = 60_000
    /// Wednesday 18/11/2026, 21:00 in Rome.
    private let NOW = romeDate(2026, 10, 18, 21)
    /// Rome instant of day `day` of November 2026 (or of month `month`, 0 = January).
    private func local(_ day: Int, _ hour: Int, _ min: Int = 0, _ month: Int = 10) -> Int64 { romeMs(2026, month, day, hour, min) }

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var q: StatsQueries!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        q = StatsQueries(db: db)
    }

    private func load() async throws -> MilestoneStats {
        let counts = try await lib.collectionCounts()
        return try await Milestones.loadMilestoneStats(q, library: counts, now: NOW, calendar: romeCalendar)
    }

    private func m(_ kind: MilestoneKind, _ value: Int) -> Milestone { Milestone(kind: kind, value: value) }

    // MARK: catalogue

    func test_i_gradini_della_spec_nell_ordine_dei_tipi() {
        XCTAssertEqual(MilestoneKind.allCases.map(\.rawValue),
                       ["hours", "plays", "streak", "artists", "tracks", "likes", "playlists", "night", "fan", "explorer", "album"])
        XCTAssertEqual(Milestones.catalog, [
            .hours: [1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000],
            .plays: [10, 50, 100, 250, 500, 1000, 2500, 5000, 10000, 25000, 50000],
            .streak: [3, 7, 14, 30, 60, 100, 200, 365],
            .artists: [10, 25, 50, 100, 250, 500, 1000],
            .tracks: [25, 100, 250, 500, 1000, 2500, 5000],
            .likes: [10, 50, 100, 250, 500, 1000],
            .playlists: [1, 5, 10, 25],
            .night: [10, 50, 100, 500],
            .fan: [50, 100, 250, 500, 1000],
            .explorer: [5, 10, 25],
            .album: [1, 10, 50],
        ])
        XCTAssertEqual(Milestones.catalogVersion, 2)
    }

    func test_i_gradini_di_oggi_ci_sono_ancora_tutti() {
        let old: [MilestoneKind: [Int]] = [
            .hours: [10, 50, 100, 250, 500, 1000, 2500],
            .plays: [100, 500, 1000, 2500, 5000, 10000, 25000],
            .streak: [7, 30, 100, 365],
        ]
        for (kind, steps) in old { for step in steps { XCTAssertTrue(Milestones.steps(kind).contains(step), "\(kind) \(step)") } }
    }

    // MARK: milestonesFrom

    func test_niente_nessun_traguardo_il_primo_gradino_di_ogni_tipo_come_prossimo() {
        let r = Milestones.milestonesFrom(.zero)
        XCTAssertEqual(r.reached, [])
        XCTAssertEqual(r.next, MilestoneKind.allCases.map { m($0, Milestones.steps($0)[0]) })
    }

    func test_raggiunti_fino_al_valore_compreso_e_il_primo_non_raggiunto_di_ogni_tipo() {
        let r = Milestones.milestonesFrom(MilestoneStats(hours: 12.5, likes: 50, playlists: 25, album: 1))
        XCTAssertEqual(r.reached, [m(.hours, 1), m(.hours, 5), m(.hours, 10), m(.likes, 10), m(.likes, 50), m(.playlists, 1),
                                   m(.playlists, 5), m(.playlists, 10), m(.playlists, 25), m(.album, 1)])
        XCTAssertTrue(r.next.contains(m(.hours, 25)))
        XCTAssertTrue(r.next.contains(m(.likes, 100)))
        XCTAssertTrue(r.next.contains(m(.album, 10)))
        // every playlist step reached: no next
        XCTAssertFalse(r.next.contains { $0.kind == .playlists })
        XCTAssertEqual(r.next.count, 10)
    }

    func test_solo_i_tipi_chiesti() {
        let r = Milestones.milestonesFrom(MilestoneStats(hours: 0, plays: 10, streak: 3), kinds: [.hours, .plays, .streak])
        XCTAssertEqual(r.reached, [m(.plays, 10), m(.streak, 3)])
        XCTAssertEqual(r.next, [m(.hours, 1), m(.plays, 50), m(.streak, 7)])
    }

    func test_milestoneStatsFrom_ore_dai_minuti_serie_migliore_conteggi_della_libreria() {
        let s = Milestones.milestoneStatsFrom(StatsTotals(minutes: 90, plays: 42, skips: 3, tracks: 7), bestStreak: 9,
                                              counts: MilestoneCounts(artists: 4, night: 2, fan: 30, explorer: 3, album: 1),
                                              library: CollectionCounts(likes: 11, playlists: 2))
        XCTAssertEqual(s, MilestoneStats(hours: 1.5, plays: 42, streak: 9, artists: 4, tracks: 7, likes: 11, playlists: 2, night: 2,
                                         fan: 30, explorer: 3, album: 1))
    }

    // MARK: texts

    func test_nome_e_etichetta_della_medaglia_per_ogni_tipo_con_i_plurali_it() {
        let name = { (k: MilestoneKind, v: Int) in Milestones.milestoneName(self.m(k, v), translator: italian) }
        let medal = { (k: MilestoneKind, v: Int) in Milestones.milestoneMedalText(self.m(k, v), translator: italian) }
        XCTAssertEqual(name(.hours, 1), "1 ora di musica")
        XCTAssertEqual(name(.hours, 100), "100 ore di musica")
        XCTAssertEqual(name(.plays, 10000), "10.000 ascolti")
        XCTAssertEqual(name(.streak, 3), "3 giorni di fila")
        XCTAssertEqual(name(.artists, 10), "10 artisti diversi")
        XCTAssertEqual(name(.tracks, 25), "25 brani diversi")
        XCTAssertEqual(name(.likes, 10), "10 brani tra i Mi piace")
        XCTAssertEqual(name(.playlists, 1), "1 playlist creata")
        XCTAssertEqual(name(.playlists, 5), "5 playlist create")
        XCTAssertEqual(name(.night, 10), "10 ascolti di notte")
        XCTAssertEqual(name(.fan, 50), "50 ascolti del tuo artista preferito")
        XCTAssertEqual(name(.explorer, 5), "5 artisti nuovi in un mese")
        XCTAssertEqual(name(.album, 1), "1 album ascoltato tutto di fila")
        XCTAssertEqual(name(.album, 10), "10 album ascoltati tutti di fila")

        XCTAssertEqual(medal(.hours, 1), "1 ora")
        // in Italian thousands are grouped from 10.000 up
        XCTAssertEqual(medal(.plays, 1000), "1000 ascolti")
        XCTAssertEqual(medal(.plays, 10000), "10.000 ascolti")
        XCTAssertEqual(medal(.streak, 7), "7 giorni di fila")
        XCTAssertEqual(medal(.night, 10), "10 di notte 🦉")
        XCTAssertEqual(medal(.fan, 1), "1 ascolto del tuo artista ❤️")
        XCTAssertEqual(medal(.fan, 50), "50 ascolti del tuo artista ❤️")
        XCTAssertEqual(medal(.explorer, 5), "5 artisti nuovi 🧭")
        XCTAssertEqual(medal(.album, 1), "1 album di fila 🎧")
    }

    func test_nome_e_etichetta_della_medaglia_per_ogni_tipo_con_i_plurali_en() {
        let name = { (k: MilestoneKind, v: Int) in Milestones.milestoneName(self.m(k, v), translator: english) }
        let medal = { (k: MilestoneKind, v: Int) in Milestones.milestoneMedalText(self.m(k, v), translator: english) }
        XCTAssertEqual(name(.hours, 1), "1 hour of music")
        XCTAssertEqual(name(.artists, 10), "10 different artists")
        XCTAssertEqual(name(.tracks, 25), "25 different songs")
        XCTAssertEqual(name(.likes, 10), "10 Favorite songs")
        XCTAssertEqual(name(.playlists, 1), "1 playlist created")
        XCTAssertEqual(name(.night, 10), "10 late-night plays")
        XCTAssertEqual(name(.fan, 50), "50 plays of your top artist")
        XCTAssertEqual(name(.explorer, 5), "5 new artists in a month")
        XCTAssertEqual(name(.album, 1), "1 album played straight through")
        XCTAssertEqual(name(.album, 10), "10 albums played straight through")
        XCTAssertEqual(medal(.likes, 10), "10 Favorites")
        XCTAssertEqual(medal(.playlists, 1), "1 playlist")
        XCTAssertEqual(medal(.fan, 1), "1 play of your top artist ❤️")
        XCTAssertEqual(medal(.fan, 50), "50 plays of your top artist ❤️")
        XCTAssertEqual(medal(.night, 10), "10 at night 🦉")
    }

    func test_ogni_tipo_ha_nome_ed_etichetta_in_entrambe_le_lingue_il_nome_senza_emoji() {
        let special: Set<MilestoneKind> = [.night, .fan, .explorer, .album]
        for translator in [italian, english] {
            for kind in MilestoneKind.allCases {
                for value in [1, Milestones.steps(kind)[1]] {
                    let name = Milestones.milestoneName(m(kind, value), translator: translator)
                    let medal = Milestones.milestoneMedalText(m(kind, value), translator: translator)
                    XCTAssertTrue(name.first?.isNumber == true, name)
                    XCTAssertFalse(hasPictographic(name), name)
                    XCTAssertTrue(medal.first?.isNumber == true, medal)
                    // the four special kinds with their emoji, after the text
                    if special.contains(kind) {
                        XCTAssertNotNil(medal.range(of: "[^\\s] \\p{Extended_Pictographic}\\x{FE0F}?$", options: .regularExpression), medal)
                    } else {
                        XCTAssertFalse(hasPictographic(medal), medal)
                    }
                }
            }
        }
    }

    // MARK: loadMilestoneStats

    func test_database_vuoto_tutto_a_zero() async throws {
        let s = try await load()
        XCTAssertEqual(s, .zero)
    }

    func test_conteggi_della_libreria_mi_piace_e_playlist_di_adesso() async throws {
        let a = statsTrack("A", ["X"])
        let b = statsTrack("B", ["Y"])
        try await lib.like(a)
        try await lib.like(b)
        _ = try await lib.createPlaylist("Uno")
        _ = try await lib.createPlaylist("Due")
        _ = try await lib.createPlaylist("Tre")
        var counts = try await lib.collectionCounts()
        XCTAssertEqual(counts, CollectionCounts(likes: 2, playlists: 3))
        try await lib.unlike("A")
        counts = try await lib.collectionCounts()
        XCTAssertEqual(counts, CollectionCounts(likes: 1, playlists: 3))
        let s = try await load()
        XCTAssertEqual(s.likes, 1)
        XCTAssertEqual(s.playlists, 3)
    }

    func test_ore_ascolti_brani_diversi_e_serie_migliore() async throws {
        let a = statsTrack("A", ["X"])
        let b = statsTrack("B", ["X"])
        try await seedPlays(db, [
            SeedPlay(a, at: local(10, 10), sec: 1800),
            SeedPlay(b, at: local(11, 10), sec: 1800),
            SeedPlay(a, at: local(12, 10), sec: 1800),
            // not counted: counts in the hours, not in the plays
            SeedPlay(b, at: local(14, 10), sec: 1800, counted: false),
        ])
        let s = try await load()
        XCTAssertEqual(s.hours, 2)
        XCTAssertEqual(s.plays, 3)
        XCTAssertEqual(s.tracks, 2)
        XCTAssertEqual(s.streak, 3)
    }

    func test_artisti_diversi_primo_artista_del_brano_solo_con_ascolti_contati() async throws {
        try await seedPlays(db, [
            SeedPlay(statsTrack("A", ["Calcutta", "Ospite"]), at: local(10, 10), sec: 200),
            // same key: case and surrounding spaces do not count
            SeedPlay(statsTrack("B", [" calcutta "]), at: local(10, 11), sec: 200),
            SeedPlay(statsTrack("C", ["Ospite"]), at: local(10, 12), sec: 200),
            SeedPlay(statsTrack("D", ["Mai contato"]), at: local(10, 13), sec: 5, counted: false, skipped: true),
            SeedPlay(statsTrack("E", []), at: local(10, 14), sec: 200),
        ])
        let s = try await load()
        XCTAssertEqual(s.artists, 2)
    }

    func test_notte_ascolti_contati_tra_mezzanotte_e_le_5_in_ora_locale() async throws {
        let a = statsTrack("A", ["X"])
        try await seedPlays(db, [
            SeedPlay(a, at: local(10, 23, 59), sec: 200),
            SeedPlay(a, at: local(11, 0, 30), sec: 200),
            SeedPlay(a, at: local(11, 4, 59), sec: 200),
            SeedPlay(a, at: local(11, 5, 0), sec: 200),
            // not counted: does not count
            SeedPlay(a, at: local(12, 1, 0), sec: 5, counted: false),
            // summer time (July, UTC+2): 00:30 local is 22:30 UTC of the day before
            SeedPlay(a, at: local(15, 0, 30, 6), sec: 200),
            SeedPlay(a, at: local(15, 23, 30, 6), sec: 200),
        ])
        let s = try await load()
        XCTAssertEqual(s.night, 3)
    }

    func test_fan_ascolti_contati_dell_artista_piu_ascoltato() async throws {
        var plays: [SeedPlay] = []
        plays += (0..<5).map { SeedPlay(statsTrack("A", ["Calcutta"]), at: local(10, 10, $0), sec: 200) }
        plays += (0..<2).map { SeedPlay(statsTrack("A2", ["calcutta"]), at: local(11, 10, $0), sec: 200) }
        plays += (0..<6).map { SeedPlay(statsTrack("B", ["Altro"]), at: local(12, 10, $0), sec: 200) }
        plays.append(SeedPlay(statsTrack("A", ["Calcutta"]), at: local(13, 10), sec: 5, counted: false))
        try await seedPlays(db, plays)
        let s = try await load()
        XCTAssertEqual(s.fan, 7)
    }

    private func t(_ id: String, _ artist: String) -> Track { statsTrack(id, [artist]) }

    func test_esploratore_artisti_nuovi_nel_mese_locale_migliore() async throws {
        try await seedPlays(db, [
            // first play ever in January: January and February are the warm-up
            SeedPlay(t("Z", "Z"), at: local(10, 10, 0, 0), sec: 200),
            // October: A and B new (2)
            SeedPlay(t("A", "A"), at: local(5, 10, 0, 9), sec: 200),
            SeedPlay(t("B", "B"), at: local(6, 10, 0, 9), sec: 200),
            // 1 November at 00:30 in Rome (31 October in UTC): it is November
            SeedPlay(t("C", "C"), at: local(1, 0, 30), sec: 200),
            // November: C, D, E new (3); A already heard
            SeedPlay(t("A", "A"), at: local(3, 10), sec: 200),
            SeedPlay(t("D", "D"), at: local(4, 10), sec: 200),
            SeedPlay(t("E", "E"), at: local(5, 10), sec: 200),
            // F with a not counted play in October: new in November (4)
            SeedPlay(t("F", "F"), at: local(7, 10, 0, 9), sec: 5, counted: false),
            SeedPlay(t("F", "F"), at: local(6, 10), sec: 200),
        ])
        let s = try await load()
        XCTAssertEqual(s.explorer, 4)
    }

    private func artists(_ prefix: String, _ n: Int, _ day: Int, _ month: Int) -> [SeedPlay] {
        (0..<n).map { SeedPlay(t("\(prefix)\($0)", "\(prefix)\($0)"), at: local(day, 10, $0, month), sec: 200) }
    }

    func test_esploratore_senza_riscaldamento_non_contano_il_mese_del_primo_ascolto_ne_quelli_entro_30_giorni() async throws {
        // first play on 3 October: October (7 new) and November (starts after 29 days, 3 new) do not count
        try await seedPlays(db, artists("o", 7, 3, 9))
        try await seedPlays(db, artists("n", 3, 2, 10))
        let s = try await load()
        XCTAssertEqual(s.explorer, 0)
    }

    func test_esploratore_il_primo_mese_che_inizia_oltre_i_30_giorni_dal_primo_ascolto_conta() async throws {
        // first play on 30 September: September and October (starts the day after) no, November (after 32 days) yes
        try await seedPlays(db, artists("s", 2, 30, 8) + artists("o", 9, 12, 9) + artists("n", 3, 2, 10))
        let s = try await load()
        XCTAssertEqual(s.explorer, 3)
    }

    func test_esploratore_con_meno_di_30_giorni_di_storia_non_conta_nessun_mese() async throws {
        try await seedPlays(db, (0..<6).map { SeedPlay(t("x\($0)", "x\($0)"), at: local(1 + $0, 10), sec: 200) })
        let s = try await load()
        XCTAssertEqual(s.explorer, 0)
    }

    func test_album_di_fila_8_ascolti_puliti_dello_stesso_album_valgono_1_anche_se_sono_di_piu() async throws {
        let plays = (0..<12).map { i in
            SeedPlay(statsTrack("T\(i)", ["X"]), at: local(10, 10) + Int64(i) * 4 * MIN, sec: 200, contextType: "album", contextId: "MPREb_1")
        }
        try await seedPlays(db, plays)
        let s = try await load()
        XCTAssertEqual(s.album, 1)
    }

    func test_album_di_fila_un_salto_nel_mezzo_spezza_la_serie() async throws {
        let start = local(10, 10)
        let plays = (0..<8).map { (i: Int) -> SeedPlay in
            let at: Int64 = start + Int64(i) * 4 * MIN
            let skipped = i == 4
            let sec: Double = skipped ? 20 : 200
            return SeedPlay(statsTrack("T\(i)", ["X"]), at: at, sec: sec, skipped: skipped, contextType: "album", contextId: "MPREb_1")
        }
        try await seedPlays(db, plays)
        let s = try await load()
        XCTAssertEqual(s.album, 0)
    }

    func test_album_di_fila_un_ascolto_di_un_altro_contesto_o_non_contato_spezza_due_serie_pulite_valgono_2() async throws {
        let run = { (album: String, from: Int64, n: Int) -> [SeedPlay] in
            (0..<n).map { i in
                SeedPlay(statsTrack("\(album)-\(i)", ["X"]), at: from + Int64(i) * 4 * self.MIN, sec: 200, contextType: "album", contextId: album)
            }
        }
        var plays: [SeedPlay] = []
        // 4 + a track from a playlist + 4: nothing
        plays += run("A", local(10, 10), 4)
        plays.append(SeedPlay(statsTrack("P", ["Y"]), at: local(10, 10, 17), sec: 200, contextType: "playlist", contextId: "1"))
        plays += run("A", local(10, 10, 20), 4)
        // 4 + a not counted play + 4: nothing
        plays += run("B", local(11, 10), 4)
        plays.append(SeedPlay(statsTrack("B-x", ["X"]), at: local(11, 10, 17), sec: 3, counted: false, contextType: "album", contextId: "B"))
        plays += run("B", local(11, 10, 20), 4)
        // 4 from album C and 4 from album D, in a row: nothing
        plays += run("C", local(12, 10), 4)
        plays += run("D", local(12, 10, 20), 4)
        // two clean runs of 8, split by a playlist track: 2
        plays += run("E", local(13, 10), 8)
        plays.append(SeedPlay(statsTrack("P", ["Y"]), at: local(14, 9), sec: 200, contextType: "playlist", contextId: "1"))
        plays += run("E", local(14, 10), 8)
        // 7 are not enough
        plays += run("F", local(15, 10), 7)
        try await seedPlays(db, plays)
        let s = try await load()
        XCTAssertEqual(s.album, 2)
    }
}
