import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/profileExtras.test.ts` (TZ=Europe/Rome).
final class ProfileExtrasTests: XCTestCase {
    private let DAY: Int64 = 86_400_000
    /// Wednesday 18/11/2026, 21:00.
    private let NOW = romeDate(2026, 10, 18, 21)
    private func at(_ daysAgo: Int, _ hour: Int, _ min: Int = 0) -> Int64 {
        StatsTime.ms(romeCalendar.date(byAdding: .day, value: -daysAgo, to: romeDate(2026, 10, 18, hour, min))!)
    }

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var q: StatsQueries!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        q = StatsQueries(db: db)
    }

    private func extras() async throws -> ProfileExtras {
        try await ProfileExtrasLoader.loadProfileExtras(q, library: lib, now: NOW, calendar: romeCalendar)
    }
    private func m(_ kind: MilestoneKind, _ v: Int) -> Milestone { Milestone(kind: kind, value: v) }
    private func medal(_ x: ProfileExtras, _ kind: MilestoneKind) -> BoardMedal? { x.medals.first { $0.kind == kind } }
    private func nextOf(_ x: ProfileExtras, _ kind: MilestoneKind) -> NextMilestone? { medal(x, kind)?.next }
    private func topOf(_ x: ProfileExtras, _ kind: MilestoneKind) -> Milestone? { medal(x, kind)?.top }
    private func next(_ kind: MilestoneKind, _ v: Int, _ missing: Int) -> NextMilestone { NextMilestone(milestone: m(kind, v), missing: missing) }

    // MARK: loadProfileExtras

    func test_DB_vuoto() async throws {
        let x = try await extras()
        XCTAssertNil(x.since)
        XCTAssertNil(x.personality)
        XCTAssertEqual(x.streak, 0)
        XCTAssertNil(x.loop)
        XCTAssertEqual(x.artists, [])
        XCTAssertEqual(x.ringColors.count, 9)
        // one medal per kind, all to reach (the first step), in catalogue order
        XCTAssertEqual(x.medals, MilestoneKind.allCases.map { kind in
            let first = Milestones.steps(kind)[0]
            return BoardMedal(kind: kind, top: nil, next: next(kind, first, first), progress: 0)
        })
    }

    func test_loop_solo_negli_ultimi_7_giorni() async throws {
        let a = statsTrack("A", ["X"])
        let b = statsTrack("B", ["Y"])
        try await seedPlays(db, (0..<6).map { SeedPlay(a, at: at(10, 10 + $0), sec: 180) }
            + [SeedPlay(b, at: at(1, 10), sec: 180), SeedPlay(b, at: at(1, 12), sec: 180)])
        let x = try await extras()
        XCTAssertEqual(x.loop?.track.id, "B")
        XCTAssertEqual(x.loop?.plays, 2)
    }

    func test_serie_e_personalita() async throws {
        let a = statsTrack("A", ["X"])
        try await seedPlays(db, [0, 1, 2].map { SeedPlay(a, at: at($0, 23, 30), sec: 180) })
        let x = try await extras()
        XCTAssertEqual(x.streak, 3)
        XCTAssertEqual(x.personality, .night)
    }

    func test_artisti_del_mese() async throws {
        let plays = ["A", "B", "C", "D"].enumerated().map { i, n in
            SeedPlay(statsTrack(n, ["Artista \(n)"]), at: at(1, 9 + i), sec: Double((40 - i * 10) * 60))
        }
        try await seedPlays(db, plays)
        let x = try await extras()
        XCTAssertEqual(x.artists.map(\.name), ["Artista A", "Artista B", "Artista C"])
    }

    func test_since() async throws {
        let first = romeMs(2026, 10, 15, 8, 30)
        try await seedPlays(db, [SeedPlay(statsTrack("A", ["X"]), at: first, sec: 180), SeedPlay(statsTrack("A", ["X"]), at: first + DAY, sec: 180)])
        let x = try await extras()
        XCTAssertEqual(x.since, first)
    }

    func test_missing_ore_per_eccesso() async throws {
        let a = statsTrack("A", ["X"])
        try await seedPlays(db, (0..<19).map { SeedPlay(a, at: at(20, 6) + Int64($0) * 3_600_000, sec: 1800) })
        let x = try await extras()
        XCTAssertEqual(nextOf(x, .hours), next(.hours, 10, 1))
        XCTAssertEqual(topOf(x, .hours), m(.hours, 5))
        XCTAssertEqual(medal(x, .hours)?.progress ?? -1, 0.95, accuracy: 0.005)
    }

    func test_missing_della_serie_dalla_serie_attuale_non_dalla_migliore() async throws {
        let a = statsTrack("A", ["X"])
        // best run of 5 days, ended 10 days ago; today and yesterday without plays: current 0
        try await seedPlays(db, [10, 11, 12, 13, 14].map { SeedPlay(a, at: at($0, 10), sec: 180) })
        let x = try await extras()
        XCTAssertEqual(x.streak, 0)
        XCTAssertEqual(nextOf(x, .streak), next(.streak, 7, 7))
        XCTAssertEqual(topOf(x, .streak), m(.streak, 3))
        XCTAssertEqual(medal(x, .streak)?.progress, 0)
    }

    func test_missing_della_serie_migliore_12_e_attuale_3_traguardo_14_ne_mancano_11() async throws {
        let a = statsTrack("A", ["X"])
        let days = [0, 1, 2] + (0..<12).map { 10 + $0 }
        try await seedPlays(db, days.map { SeedPlay(a, at: at($0, 10), sec: 180) })
        let x = try await extras()
        XCTAssertEqual(x.streak, 3)
        XCTAssertEqual(topOf(x, .streak), m(.streak, 7))
        XCTAssertEqual(nextOf(x, .streak), next(.streak, 14, 11))
        XCTAssertEqual(medal(x, .streak)?.progress ?? -1, 3.0 / 14, accuracy: 0.005)
    }

    func test_missing_degli_ascolti_3_ascolti_ne_mancano_7() async throws {
        let a = statsTrack("A", ["X"])
        try await seedPlays(db, [0, 1, 2].map { SeedPlay(a, at: at(20, 10 + $0), sec: 180) })
        let x = try await extras()
        XCTAssertEqual(nextOf(x, .plays), next(.plays, 10, 7))
    }

    func test_tipi_nuovi_mi_piace_playlist_notte_fan_album_e_quanto_manca() async throws {
        let tracks = (0..<9).map { statsTrack("T\($0)", ["Calcutta"]) }
        for t in tracks.prefix(7) { try await lib.like(t) }
        _ = try await lib.createPlaylist("Viaggio")
        // 9 plays at night (01:00) in a row from the same album
        try await seedPlays(db, tracks.enumerated().map { i, t in
            SeedPlay(t, at: at(3, 1, i * 4), sec: 200, contextType: "album", contextId: "alb")
        })
        let x = try await extras()
        XCTAssertEqual(topOf(x, .playlists), m(.playlists, 1))
        XCTAssertEqual(topOf(x, .album), m(.album, 1))
        XCTAssertEqual(nextOf(x, .likes), next(.likes, 10, 3))
        XCTAssertEqual(nextOf(x, .playlists), next(.playlists, 5, 4))
        XCTAssertEqual(nextOf(x, .night), next(.night, 10, 1))
        XCTAssertEqual(nextOf(x, .fan), next(.fan, 50, 41))
        XCTAssertEqual(nextOf(x, .artists), next(.artists, 10, 9))
        // first play 3 days ago: the month is warm-up, no new artist counts yet
        XCTAssertEqual(nextOf(x, .explorer), next(.explorer, 5, 5))
        XCTAssertEqual(nextOf(x, .album), next(.album, 10, 9))
        XCTAssertEqual(nextOf(x, .tracks), next(.tracks, 25, 16))
    }

    private func seventyTwoHours() async throws {
        let a = statsTrack("A", ["X"])
        // 120 plays of 36 minutes = 72 hours
        try await seedPlays(db, (0..<120).map { SeedPlay(a, at: at(20, 0) + Int64($0) * 20 * 60_000, sec: 2160) })
    }

    func test_traguardi_raggiunti_di_ore_e_ascolti_e_il_prossimo_con_quanto_manca() async throws {
        try await seventyTwoHours()
        let x = try await extras()
        // one medal per kind: the highest step
        XCTAssertEqual(topOf(x, .hours), m(.hours, 50))
        XCTAssertEqual(topOf(x, .plays), m(.plays, 100))
        XCTAssertEqual(topOf(x, .fan), m(.fan, 100))
        XCTAssertEqual(x.medals.count, MilestoneKind.allCases.count)
        XCTAssertEqual(nextOf(x, .hours), next(.hours, 100, 28))
        XCTAssertEqual(nextOf(x, .plays), next(.plays, 250, 130))
        // reached first, from the most important; then the others in catalogue order
        XCTAssertEqual(x.medals.map(\.kind), [.hours, .fan, .plays, .night, .streak, .artists, .tracks, .likes, .playlists, .explorer, .album])
    }

    private func likesDownTo8() async throws {
        let liked = (0..<12).map { statsTrack("L\($0)", ["X"]) }
        for t in liked { try await lib.like(t) }
        // the tracker has seen likes:10
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[\"likes:10\"]")
        for t in liked.prefix(4) { try await lib.unlike(t.id) }
    }

    func test_mi_piace_che_scendono_da_12_a_8_la_medaglia_resta_raggiunta() async throws {
        try await likesDownTo8()
        let x = try await extras()
        XCTAssertEqual(medal(x, .likes), BoardMedal(kind: .likes, top: m(.likes, 10), next: next(.likes, 50, 42), progress: 8.0 / 50))
        // reached ones come first
        XCTAssertEqual(x.medals.first?.kind, .likes)
    }

    func test_anche_i_da_festeggiare_contano_come_raggiunti_le_chiavi_sconosciute_o_illeggibili_no() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"playlists:5\",\"boh:1\"]")
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "{rotto")
        _ = try await lib.createPlaylist("Una")
        let x = try await extras()
        XCTAssertEqual(medal(x, .playlists), BoardMedal(kind: .playlists, top: m(.playlists, 5), next: next(.playlists, 10, 9), progress: 0.1))
        XCTAssertEqual(x.medals.filter { $0.top != nil }.map(\.kind), [.playlists])
    }

    // MARK: loadMilestoneBoard

    func test_le_stesse_medaglie_del_profilo() async throws {
        let board0 = try await ProfileExtrasLoader.loadMilestoneBoard(q, library: lib, now: NOW, calendar: romeCalendar)
        let extras0 = try await extras()
        XCTAssertEqual(board0, extras0.medals)
        try await seventyTwoHours()
        try await likesDownTo8()
        let board = try await ProfileExtrasLoader.loadMilestoneBoard(q, library: lib, now: NOW, calendar: romeCalendar)
        let extras1 = try await extras()
        XCTAssertEqual(board, extras1.medals)
        XCTAssertEqual(board.first { $0.kind == .likes }?.top, m(.likes, 10))
        XCTAssertEqual(board.first { $0.kind == .hours }?.top, m(.hours, 50))
    }

    // MARK: milestoneBoard

    func test_tutti_i_gradini_raggiunti_nessun_prossimo_avanzamento_pieno() {
        let stats = MilestoneStats(playlists: 30)
        let board = ProfileExtrasLoader.milestoneBoard(reached: stats, have: stats, kept: [])
        XCTAssertEqual(board[0], BoardMedal(kind: .playlists, top: m(.playlists, 25), next: nil, progress: 1))
    }

    func test_un_gradino_gia_visto_sopra_il_valore_di_adesso() {
        let stats = MilestoneStats(likes: 40)
        let board = ProfileExtrasLoader.milestoneBoard(reached: stats, have: stats, kept: [m(.likes, 50), m(.likes, 10)])
        XCTAssertEqual(board[0], BoardMedal(kind: .likes, top: m(.likes, 50), next: next(.likes, 100, 60), progress: 0.4))
    }

    func test_ordine_raggiunte_dalla_piu_importante_poi_le_altre_nel_catalogo() {
        let stats = MilestoneStats(hours: 12, streak: 30, album: 1)
        XCTAssertEqual(ProfileExtrasLoader.milestoneBoard(reached: stats, have: stats, kept: []).map(\.kind),
                       [.streak, .album, .hours, .plays, .artists, .tracks, .likes, .playlists, .night, .fan, .explorer])
    }

    // MARK: texts

    private func missing(_ kind: MilestoneKind, _ n: Int, _ tr: SFTranslator = italian) -> String {
        ProfileExtrasLoader.milestoneMissingText(next(kind, 100, n), translator: tr)
    }

    func test_milestoneMissingText_italiano() {
        XCTAssertEqual(missing(.hours, 1), "ne manca 1 ora")
        XCTAssertEqual(missing(.hours, 12), "ne mancano 12 ore")
        XCTAssertEqual(missing(.plays, 1), "ne manca 1 ascolto")
        XCTAssertEqual(missing(.plays, 12), "ne mancano 12 ascolti")
        XCTAssertEqual(missing(.streak, 1), "ne manca 1 giorno")
        XCTAssertEqual(missing(.streak, 12), "ne mancano 12 giorni")
        XCTAssertEqual(missing(.artists, 1), "ne manca 1 artista")
        XCTAssertEqual(missing(.artists, 12), "ne mancano 12 artisti")
        XCTAssertEqual(missing(.tracks, 1), "ne manca 1 brano")
        XCTAssertEqual(missing(.tracks, 12), "ne mancano 12 brani")
        XCTAssertEqual(missing(.likes, 1), "ne manca 1 Mi piace")
        XCTAssertEqual(missing(.likes, 12), "ne mancano 12 Mi piace")
        XCTAssertEqual(missing(.playlists, 1), "ne manca 1 playlist")
        XCTAssertEqual(missing(.playlists, 12), "ne mancano 12 playlist")
        XCTAssertEqual(missing(.night, 1), "ne manca 1 ascolto di notte")
        XCTAssertEqual(missing(.night, 12), "ne mancano 12 ascolti di notte")
        XCTAssertEqual(missing(.fan, 1), "ne manca 1 ascolto")
        XCTAssertEqual(missing(.fan, 12), "ne mancano 12 ascolti")
        XCTAssertEqual(missing(.explorer, 1), "ne manca 1 artista nuovo")
        XCTAssertEqual(missing(.explorer, 12), "ne mancano 12 artisti nuovi")
        XCTAssertEqual(missing(.album, 1), "ne manca 1 album")
        XCTAssertEqual(missing(.album, 12), "ne mancano 12 album")
    }

    func test_milestoneMissingText_inglese() {
        XCTAssertEqual(missing(.hours, 1, english), "1 hour to go")
        XCTAssertEqual(missing(.hours, 12, english), "12 hours to go")
        XCTAssertEqual(missing(.plays, 1, english), "1 play to go")
        XCTAssertEqual(missing(.plays, 12, english), "12 plays to go")
        XCTAssertEqual(missing(.streak, 1, english), "1 day to go")
        XCTAssertEqual(missing(.streak, 12, english), "12 days to go")
        XCTAssertEqual(missing(.artists, 1, english), "1 artist to go")
        XCTAssertEqual(missing(.artists, 12, english), "12 artists to go")
        XCTAssertEqual(missing(.tracks, 1, english), "1 song to go")
        XCTAssertEqual(missing(.tracks, 12, english), "12 songs to go")
        XCTAssertEqual(missing(.likes, 1, english), "1 Favorite to go")
        XCTAssertEqual(missing(.likes, 12, english), "12 Favorites to go")
        XCTAssertEqual(missing(.playlists, 1, english), "1 playlist to go")
        XCTAssertEqual(missing(.playlists, 12, english), "12 playlists to go")
        XCTAssertEqual(missing(.night, 1, english), "1 late-night play to go")
        XCTAssertEqual(missing(.night, 12, english), "12 late-night plays to go")
        XCTAssertEqual(missing(.fan, 1, english), "1 play to go")
        XCTAssertEqual(missing(.fan, 12, english), "12 plays to go")
        XCTAssertEqual(missing(.explorer, 1, english), "1 new artist to go")
        XCTAssertEqual(missing(.explorer, 12, english), "12 new artists to go")
        XCTAssertEqual(missing(.album, 1, english), "1 album to go")
        XCTAssertEqual(missing(.album, 12, english), "12 albums to go")
    }

    private func line(_ p: StatsBand?, _ s: Int, _ tr: SFTranslator = italian) -> String? {
        ProfileExtrasLoader.profileMoodLine(personality: p, streak: s, translator: tr)
    }
    private func label(_ p: StatsBand?, _ s: Int, _ tr: SFTranslator = italian) -> String? {
        ProfileExtrasLoader.profileMoodLabel(personality: p, streak: s, translator: tr)
    }

    func test_profileMoodLine_personalita_con_emoji_e_serie_da_2_giorni() {
        XCTAssertEqual(line(.night, 5), "Nottambulo 🦉 · 5 giorni di fila 🐾")
        XCTAssertEqual(line(.morning, 2), "Mattiniero 🐦 · 2 giorni di fila 🐾")
    }

    func test_profileMoodLine_una_serie_di_un_giorno_non_si_mostra() {
        XCTAssertEqual(line(.evening, 1), "Cacciatore di tramonti 🦊")
        XCTAssertEqual(line(nil, 3), "3 giorni di fila 🐾")
        XCTAssertNil(line(nil, 1))
        XCTAssertNil(line(nil, 0))
    }

    func test_profileMoodLine_inglese() {
        XCTAssertEqual(line(.night, 5, english), "Night Owl 🦉 · 5 days in a row 🐾")
        XCTAssertEqual(line(.afternoon, 0, english), "Siesta Spirit 🦥")
    }

    private func since(_ ms: Int64?, _ tr: SFTranslator = italian) -> String? {
        ProfileExtrasLoader.profileSinceLine(ms, translator: tr, calendar: romeCalendar)
    }

    func test_profileSinceLine_data_lunga_con_l_anno() {
        XCTAssertEqual(since(romeMs(2026, 10, 15, 10)), "Su Spotifrog dal 15 novembre 2026")
        XCTAssertNil(since(nil))
    }

    func test_profileSinceLine_in_italiano_dall_8_e_dall_11() {
        XCTAssertEqual(since(romeMs(2026, 7, 8, 10)), "Su Spotifrog dall'8 agosto 2026")
        XCTAssertEqual(since(romeMs(2026, 10, 11, 10)), "Su Spotifrog dall'11 novembre 2026")
        XCTAssertEqual(since(romeMs(2026, 10, 1, 10)), "Su Spotifrog dal 1 novembre 2026")
    }

    func test_profileSinceLine_inglese() {
        XCTAssertEqual(since(romeMs(2026, 10, 15, 10), english), "On Spotifrog since November 15, 2026")
        XCTAssertEqual(since(romeMs(2026, 10, 8, 10), english), "On Spotifrog since November 8, 2026")
    }

    func test_profileMoodLabel_stessa_riga_senza_emoji() {
        XCTAssertEqual(label(.night, 5), "Nottambulo · 5 giorni di fila")
        XCTAssertEqual(label(.afternoon, 0), "Spirito della siesta")
        XCTAssertNil(label(nil, 0))
    }

    func test_profileMoodLabel_inglese() {
        XCTAssertEqual(label(.afternoon, 3, english), "Siesta Spirit · 3 days in a row")
    }
}
