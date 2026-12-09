import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/wrapped.test.ts` (TZ=Europe/Rome).
final class WrappedTests: XCTestCase {
    private let MIN: Int64 = 60_000
    private let ALL_CARDS = WrappedCardKind.allCases

    private func ranked(_ id: String, _ artist: String, _ plays: Int) -> RankedTrack {
        var t = statsTrack(id, [artist])
        t.title = "Titolo \(id)"
        return RankedTrack(track: t, minutes: Double(plays * 3), plays: plays)
    }

    private func artist(_ name: String, _ minutes: Double) -> RankedArtist {
        RankedArtist(key: name.lowercased(), name: name, minutes: minutes, plays: 10)
    }

    /// A year with every data: every card.
    private func fullData() -> WrappedData {
        let tracks = (0..<50).map { ranked("t\($0)", $0 % 2 == 1 ? "Blanco" : "Calcutta", 100 - $0) }
        var skipped = statsTrack("sk", ["Ospite"])
        skipped.title = "Saltato"
        return WrappedData(
            year: 2026, since: nil, totals: StatsTotals(minutes: 12_345, plays: 3000, skips: 40, tracks: 50),
            artists: [
                WrappedArtist(artist: artist("Calcutta", 2418), share: 0.09, topTrack: tracks[0]),
                WrappedArtist(artist: artist("Blanco", 1500), share: 0.05, topTrack: tracks[1]),
                WrappedArtist(artist: artist("Cosmo", 900), share: 0.03, topTrack: tracks[5]),
                WrappedArtist(artist: artist("Dardust", 500), share: 0.02),
                WrappedArtist(artist: artist("Elisa", 300), share: 0.01),
            ],
            tracks: tracks, personality: .night, bandTrack: tracks[7],
            mood: WrappedMood(score: 0.7, level: .charged, analyzedTracks: 42),
            discovered: WrappedDiscovered(count: 3, top: artist("Cosmo", 900), topTrack: tracks[5]),
            skipped: SkippedTrack(track: skipped, skips: 4),
            topDay: WrappedTopDay(date: romeDate(2026, 6, 14), minutes: 412, track: tracks[3]))
    }

    private func year(_ d: Date) -> Int? { Wrapped.wrappedYear(d, calendar: romeCalendar) }

    // MARK: wrappedYear

    func test_wrappedYear_da_dicembre_al_15_gennaio_altrimenti_null() {
        XCTAssertNil(year(romeDate(2026, 10, 30, 23, 59)))
        XCTAssertEqual(year(romeDate(2026, 11, 1)), 2026)
        XCTAssertEqual(year(romeDate(2026, 11, 31, 23, 59)), 2026)
        XCTAssertEqual(year(romeDate(2027, 0, 1)), 2026)
        XCTAssertEqual(year(romeDate(2027, 0, 15, 23, 59)), 2026)
        XCTAssertNil(year(romeDate(2027, 0, 16)))
        XCTAssertNil(year(romeDate(2027, 5, 1)))
    }

    // MARK: wrappedCards

    func test_dati_completi_le_13_schede_nell_ordine_della_spec() {
        XCTAssertEqual(Wrapped.wrappedCards(fullData()), ALL_CARDS)
    }

    func test_quiz_saltato_con_2_brani_distinti() {
        var d = fullData()
        d.tracks = Array(d.tracks.prefix(Insights.quizMinTracks - 1))
        let cards = Wrapped.wrappedCards(d)
        XCTAssertFalse(cards.contains(.quiz))
        XCTAssertTrue(cards.contains(.track))
        XCTAssertFalse(cards.contains(.topTracks)) // needs 3 tracks
    }

    func test_quiz_brani_con_lo_stesso_id_contano_una_volta() {
        var d = fullData()
        var again = d.tracks[0]
        again.plays = 1
        d.tracks = [d.tracks[0], d.tracks[1], again]
        XCTAssertFalse(Wrapped.wrappedCards(d).contains(.quiz))
    }

    func test_umore_saltato_con_19_brani_analizzati() {
        var d = fullData()
        d.mood = WrappedMood(score: 0.5, level: .balanced, analyzedTracks: Insights.moodMinTracks - 1)
        XCTAssertEqual(Wrapped.wrappedCards(d), ALL_CARDS.filter { $0 != .mood })
        d.mood = nil
        XCTAssertEqual(Wrapped.wrappedCards(d), ALL_CARDS.filter { $0 != .mood })
    }

    func test_saltati_la_scheda_c_e_solo_con_un_brano_saltato_almeno_2_volte() {
        var d = fullData()
        d.skipped = nil
        XCTAssertEqual(Wrapped.wrappedCards(d), ALL_CARDS.filter { $0 != .skipped })
        d.skipped = SkippedTrack(track: statsTrack("x", ["X"]), skips: Insights.minSkips - 1)
        XCTAssertFalse(Wrapped.wrappedCards(d).contains(.skipped))
    }

    func test_un_solo_artista_e_un_solo_brano_niente_personalita_scoperte_e_giorno() {
        var d = fullData()
        d.artists = Array(d.artists.prefix(1))
        d.tracks = Array(d.tracks.prefix(1))
        d.personality = nil
        d.discovered = WrappedDiscovered(count: 0)
        d.topDay = nil
        XCTAssertEqual(Wrapped.wrappedCards(d), [.intro, .minutes, .artist, .track, .mood, .skipped, .final])
    }

    func test_anno_vuoto_nessuna_scheda() {
        var d = fullData()
        d.totals = .zero
        XCTAssertEqual(Wrapped.wrappedCards(d), [])
    }

    // MARK: CARD_COLORS

    func test_CARD_COLORS_due_colori_per_scheda_la_prima_come_nel_mockup() {
        XCTAssertEqual(Wrapped.cardColors[.intro], ["#FF4D5E", "#7B2FF7"])
        for kind in ALL_CARDS {
            let colors = Wrapped.cardColors[kind] ?? []
            XCTAssertEqual(colors.count, 2, kind.rawValue)
            for c in colors { XCTAssertNotNil(c.range(of: "^#[0-9A-F]{6}$", options: .regularExpression), "\(kind) \(c)") }
        }
        XCTAssertEqual(Set(Wrapped.cardColors.keys), Set(ALL_CARDS))
    }

    // MARK: quizChoices

    func test_quizChoices_i_primi_3_brani_mescolati() {
        let tracks = fullData().tracks
        var firsts = Set<String>()
        for seed in UInt32(0)..<60 {
            let choices = Wrapped.quizChoices(tracks, seed: seed)
            XCTAssertEqual(choices.count, 3)
            XCTAssertTrue(choices.map(\.id).contains(tracks[0].track.id))
            XCTAssertEqual(Set(choices.map(\.id)), Set(tracks.prefix(3).map(\.track.id)))
            XCTAssertEqual(Wrapped.quizChoices(tracks, seed: seed), choices)
            firsts.insert(choices[0].id)
        }
        // really shuffled: #1 is not always first
        XCTAssertEqual(firsts.count, 3)
    }

    func test_quizChoices_meno_di_3_brani_quelli_che_ci_sono() {
        let tracks = Array(fullData().tracks.prefix(2))
        XCTAssertEqual(Wrapped.quizChoices(tracks, seed: 7).map(\.id).sorted(), ["t0", "t1"])
        XCTAssertEqual(Wrapped.quizChoices([], seed: 7), [])
    }

    // MARK: cardTrack

    func test_cardTrack_il_brano_di_ogni_scheda() {
        let d = fullData()
        let id = { (kind: WrappedCardKind, answered: Bool) in Wrapped.cardTrack(kind, d, answered: answered)?.id }
        XCTAssertEqual(id(.intro, false), "t4")
        XCTAssertEqual(id(.minutes, false), "t3")
        XCTAssertEqual(id(.artist, false), "t0")
        XCTAssertEqual(id(.topArtists, false), "t1")
        XCTAssertNil(id(.quiz, false))
        XCTAssertEqual(id(.quiz, true), "t0")
        XCTAssertEqual(id(.track, false), "t0")
        XCTAssertEqual(id(.topTracks, false), "t2")
        XCTAssertEqual(id(.when, false), "t7")
        XCTAssertEqual(id(.mood, false), "t1")
        XCTAssertEqual(id(.discovered, false), "t5")
        XCTAssertEqual(id(.skipped, false), "sk")
        XCTAssertEqual(id(.topDay, false), "t3")
        XCTAssertEqual(id(.final, false), "t0")
    }

    func test_cardTrack_un_indice_o_un_brano_mancante_da_null() {
        var d = fullData()
        d.tracks = Array(d.tracks.prefix(1))
        d.artists = [WrappedArtist(artist: artist("Solo", 10), share: 1)]
        d.bandTrack = nil
        d.discovered = WrappedDiscovered(count: 0)
        d.skipped = nil
        d.topDay = nil
        for kind: WrappedCardKind in [.intro, .minutes, .artist, .topArtists, .topTracks, .when, .mood, .discovered, .skipped, .topDay] {
            XCTAssertNil(Wrapped.cardTrack(kind, d, answered: true), kind.rawValue)
        }
        XCTAssertEqual(Wrapped.cardTrack(.track, d, answered: false)?.id, "t0")
        XCTAssertEqual(Wrapped.cardTrack(.final, d, answered: false)?.id, "t0")
    }

    // MARK: minutesComparison

    func test_minutesComparison_soglie_e_conti() {
        let cmp = { (m: Double) in Wrapped.minutesComparison(m, translator: italian) }
        XCTAssertNil(cmp(0))
        XCTAssertNil(cmp(30))
        XCTAssertTrue(cmp(90)?.contains("2") == true)
        XCTAssertTrue(cmp(600)?.contains("3") == true)
        XCTAssertTrue(cmp(4000)?.contains("2") == true)
    }

    func test_minutesComparison_testi_in_italiano_e_in_inglese() {
        XCTAssertEqual(Wrapped.minutesComparison(45, translator: italian), "Come 1 episodio di una serie TV")
        XCTAssertEqual(Wrapped.minutesComparison(90, translator: italian), "Come 2 episodi di una serie TV")
        XCTAssertEqual(Wrapped.minutesComparison(600, translator: italian), "Come 3 viaggi in treno da Milano a Roma")
        XCTAssertEqual(Wrapped.minutesComparison(4000, translator: italian), "2 giorni interi di musica, senza pause")
        XCTAssertEqual(Wrapped.minutesComparison(1440 * 15_000, translator: italian), "15.000 giorni interi di musica, senza pause")
        XCTAssertEqual(Wrapped.minutesComparison(90, translator: english), "Like binge-watching 2 TV episodes")
        XCTAssertEqual(Wrapped.minutesComparison(600, translator: english), "Like 3 train rides from Milan to Rome")
        XCTAssertEqual(Wrapped.minutesComparison(1440, translator: english), "1 full day of music, nonstop")
    }

    // MARK: personalityName

    func test_personalityName_gli_stessi_nomi_delle_statistiche() {
        XCTAssertEqual(Wrapped.personalityName(.morning, translator: italian), "Mattiniero")
        XCTAssertEqual(Wrapped.personalityName(.afternoon, translator: italian), "Spirito della siesta")
        XCTAssertEqual(Wrapped.personalityName(.evening, translator: italian), "Cacciatore di tramonti")
        XCTAssertEqual(Wrapped.personalityName(.night, translator: italian), "Nottambulo")
        XCTAssertEqual(Wrapped.personalityName(.morning, translator: english), "Early Bird")
        XCTAssertEqual(Wrapped.personalityName(.night, translator: english), "Night Owl")
    }

    // MARK: wrappedShareText

    private func share(_ d: WrappedData, _ tr: SFTranslator = italian) -> String {
        Wrapped.wrappedShareText(d, translator: tr, calendar: romeCalendar)
    }

    func test_wrappedShareText_anno_artista_e_brano_dell_anno_primi_5_artisti_e_brani_minuti() {
        XCTAssertEqual(share(fullData()), [
            "Il mio 2026 in musica",
            "12.345 minuti di musica",
            "Artista dell'anno: Calcutta",
            "Brano dell'anno: Titolo t0 – Calcutta",
            "",
            "I miei artisti più ascoltati",
            "1. Calcutta", "2. Blanco", "3. Cosmo", "4. Dardust", "5. Elisa",
            "",
            "I miei brani più ascoltati",
            "1. Titolo t0 – Calcutta", "2. Titolo t1 – Blanco", "3. Titolo t2 – Calcutta", "4. Titolo t3 – Blanco",
            "5. Titolo t4 – Calcutta",
        ].joined(separator: "\n"))
    }

    func test_wrappedShareText_primo_anno_dal_15_novembre_in_inglese() {
        var d = fullData()
        d.since = romeDate(2026, 10, 15)
        d.artists = Array(d.artists.prefix(1))
        var first = d.tracks[0]
        first.track.artists = []
        d.tracks = [first]
        XCTAssertEqual(Array(share(d).split(separator: "\n", omittingEmptySubsequences: false).prefix(4)).map(String.init), [
            "Il mio 2026 in musica (dal 15 novembre)",
            "12.345 minuti di musica",
            "Artista dell'anno: Calcutta",
            "Brano dell'anno: Titolo t0",
        ])
        let en = share(d, english)
        XCTAssertEqual(en.split(separator: "\n").first.map(String.init), "My 2026 in music (since November 15)")
        XCTAssertTrue(en.contains("My top songs\n1. Titolo t0"))
    }

    // MARK: loadWrapped

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var q: StatsQueries!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        q = StatsQueries(db: db)
    }

    private func load(_ year: Int, _ now: Date) async throws -> WrappedData {
        try await Wrapped.loadWrapped(q, year: year, now: now, calendar: romeCalendar)
    }

    func test_loadWrapped_anno_vuoto_stato_vuoto_nessun_NaN() async throws {
        let d = try await load(2026, romeDate(2026, 11, 3, 12))
        XCTAssertEqual(d.year, 2026)
        XCTAssertNil(d.since)
        XCTAssertEqual(d.totals, .zero)
        XCTAssertEqual(d.artists, [])
        XCTAssertEqual(d.tracks, [])
        XCTAssertNil(d.personality)
        XCTAssertNil(d.mood)
        XCTAssertEqual(d.discovered, WrappedDiscovered(count: 0))
        XCTAssertNil(d.skipped)
        XCTAssertNil(d.topDay)
        XCTAssertEqual(Wrapped.wrappedCards(d), [])
        XCTAssertEqual(nonFinitePaths(d), [])
    }

    func test_loadWrapped_primo_anno_6_settimane_di_dati_dal_15_11_2026() async throws {
        let a1 = statsTrack("a1", ["Calcutta"], artistId: "UCcalcutta")
        let a2 = statsTrack("a2", ["Calcutta"])
        let b1 = statsTrack("b1", ["Blanco"])
        let c1 = statsTrack("c1", ["Cosmo"])
        let d1 = statsTrack("d1", ["Dardust"])
        let s1 = statsTrack("s1", ["Saltato"])
        var plays: [SeedPlay] = [
            // only in the first 14 days: not a discovery
            SeedPlay(d1, at: romeMs(2026, 10, 15, 10), sec: 200),
            SeedPlay(d1, at: romeMs(2026, 10, 20, 10), sec: 200),
        ]
        // every evening from 15/11 to 31/12 (47 days)
        plays += (0..<47).map { SeedPlay(a1, at: StatsTime.ms(romeCalendar.date(byAdding: .day, value: $0, to: romeDate(2026, 10, 15, 21))!), sec: 180) }
        // the day with the most minutes: 20/12
        plays += (0..<10).map { SeedPlay(a2, at: romeMs(2026, 11, 20, 22, $0 * 5), sec: 240) }
        // December discoveries
        plays += (0..<5).map { SeedPlay(b1, at: romeMs(2026, 11, 1 + $0 * 3, 8), sec: 200) }
        plays += [
            SeedPlay(c1, at: romeMs(2026, 11, 10, 15), sec: 200),
            SeedPlay(c1, at: romeMs(2026, 11, 11, 15), sec: 200),
            // skipped twice
            SeedPlay(s1, at: romeMs(2026, 11, 5, 9), sec: 20, counted: false, skipped: true),
            SeedPlay(s1, at: romeMs(2026, 11, 6, 9), sec: 20, counted: false, skipped: true),
            // the year after does not count
            SeedPlay(c1, at: romeMs(2027, 0, 2, 15), sec: 600),
        ]
        try await seedPlays(db, plays)

        let d = try await load(2026, romeDate(2027, 0, 5, 12))
        XCTAssertEqual(nonFinitePaths(d), [])
        XCTAssertEqual(d.year, 2026)
        XCTAssertEqual(d.since, romeDate(2026, 10, 15))

        let secs: [Int] = [2 * 200, 47 * 180, 10 * 240, 5 * 200, 2 * 200, 2 * 20]
        let totalSec = Double(secs.reduce(0, +))
        XCTAssertEqual(d.totals.minutes, totalSec / 60, accuracy: 1e-6)

        // charts: tracks by plays, artists by minutes
        XCTAssertEqual(d.tracks.map(\.track.id), ["a1", "a2", "b1", "c1", "d1"])
        XCTAssertEqual(d.tracks.map(\.plays), [47, 10, 5, 2, 2])
        XCTAssertEqual(d.artists.map(\.name), ["Calcutta", "Blanco", "Cosmo", "Dardust"])
        XCTAssertEqual(d.artists[0].topTrack?.track.id, "a1")
        XCTAssertEqual(d.artists[1].topTrack?.track.id, "b1")
        XCTAssertEqual(d.artists[0].share, Double(47 * 180 + 10 * 240) / totalSec, accuracy: 1e-6)

        // evening (18–23) and its track
        XCTAssertEqual(d.personality, .evening)
        XCTAssertEqual(d.bandTrack?.track.id, "a1")

        // discoveries: Blanco and Cosmo; Dardust (first 14 days) and Calcutta (from 15/11) no
        XCTAssertEqual(d.discovered.count, 2)
        XCTAssertEqual(d.discovered.top?.name, "Blanco")
        XCTAssertEqual(d.discovered.topTrack?.track.id, "b1")

        XCTAssertEqual(d.skipped?.track.id, "s1")
        XCTAssertEqual(d.skipped?.skips, 2)
        XCTAssertEqual(d.topDay?.date, romeDate(2026, 11, 20))
        XCTAssertEqual(d.topDay?.minutes ?? 0, 43, accuracy: 1e-6)
        XCTAssertEqual(d.topDay?.track?.track.id, "a2")
        XCTAssertNil(d.mood) // no analysed track

        XCTAssertEqual(Wrapped.wrappedCards(d), ALL_CARDS.filter { $0 != .mood })
        XCTAssertEqual(share(d).split(separator: "\n").first.map(String.init), "Il mio 2026 in musica (dal 15 novembre)")
    }

    func test_loadWrapped_al_massimo_5_artisti_e_50_brani() async throws {
        let plays = (0..<60).map { i in
            SeedPlay(statsTrack("x\(i)", ["Artista \(i % 7)"]), at: romeMs(2026, 2, 1 + i % 28, 12) + Int64(i) * MIN, sec: Double(100 + i))
        }
        try await seedPlays(db, plays)
        let d = try await load(2026, romeDate(2026, 11, 3))
        XCTAssertEqual(d.artists.count, 5)
        XCTAssertEqual(d.tracks.count, 50)
        XCTAssertEqual(d.since, romeDate(2026, 2, 1)) // first play inside the year
    }

    func test_loadWrapped_dati_da_prima_dell_anno_since_null() async throws {
        try await seedPlays(db, [
            SeedPlay(statsTrack("v", ["Vecchio"]), at: romeMs(2025, 5, 1, 12), sec: 200),
            SeedPlay(statsTrack("v", ["Vecchio"]), at: romeMs(2026, 5, 1, 12), sec: 200),
        ])
        let d = try await load(2026, romeDate(2026, 11, 3))
        XCTAssertNil(d.since)
        XCTAssertEqual(d.discovered.count, 0)
        XCTAssertEqual(d.tracks.map(\.plays), [1])
    }

    // MARK: wrappedYearFor

    func test_wrappedYearFor_senza_anteprima_la_finestra_con_anteprima_sempre_l_anno_in_corso() {
        let cases: [(Date, Int?, Int)] = [
            (romeDate(2026, 10, 17), nil, 2026),
            (romeDate(2026, 11, 1), 2026, 2026),
            (romeDate(2027, 0, 10), 2026, 2027),
            (romeDate(2027, 0, 16), nil, 2027),
        ]
        for (now, normal, preview) in cases {
            XCTAssertEqual(Wrapped.wrappedYearFor(now, preview: false, calendar: romeCalendar), normal, "\(now)")
            XCTAssertEqual(Wrapped.wrappedYearFor(now, preview: true, calendar: romeCalendar), preview, "\(now)")
        }
    }

    // MARK: the year in texts

    func test_l_anno_nei_testi_italiano() {
        XCTAssertEqual(Wrapped.yearText(2026, translator: italian), "2026")
        XCTAssertEqual(Wrapped.wrappedPlaylistName(2026, translator: italian), "Top 2026")
        XCTAssertEqual(share(fullData()).split(separator: "\n").first.map(String.init), "Il mio 2026 in musica")
    }

    func test_l_anno_nei_testi_inglese() {
        XCTAssertEqual(Wrapped.yearText(2026, translator: english), "2026")
        XCTAssertEqual(Wrapped.wrappedPlaylistName(2026, translator: english), "Top 2026")
        let text = share(fullData(), english)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines[0], "My 2026 in music")
        XCTAssertFalse(text.contains("2,026"))
        XCTAssertEqual(lines[1], "12,345 minutes of music")
    }

    // MARK: loadWrapped: mood

    /// `n` analysed tracks, each played once.
    private func analyzed(_ n: Int) async throws {
        var plays: [SeedPlay] = []
        for i in 0..<n {
            let tr = statsTrack("M\(i)", ["Artista \(i)"])
            try await db.execute("INSERT INTO track_analysis (track_id, version, data, analyzed_at) VALUES (?, ?, ?, 0)",
                                 [.text(tr.id), .int(Int64(StatsQueries.analysisVersion)),
                                  .text("{\"loudnessLufs\":-7,\"introEnergy\":0.5,\"outroEnergy\":0.5}")])
            plays.append(SeedPlay(tr, at: romeMs(2026, 4, 1 + i, 1 + i), sec: 200))
        }
        try await seedPlays(db, plays)
    }

    func test_loadWrapped_con_20_brani_analizzati_energia_media_e_livello() async throws {
        try await analyzed(Insights.moodMinTracks)
        let d = try await load(2026, romeDate(2026, 11, 3))
        XCTAssertEqual(d.mood?.level, .charged)
        XCTAssertEqual(d.mood?.analyzedTracks, Insights.moodMinTracks)
        XCTAssertGreaterThan(d.mood?.score ?? 0, 0.6)
        XCTAssertTrue(Wrapped.wrappedCards(d).contains(.mood))
    }

    func test_loadWrapped_con_19_brani_analizzati_niente_umore() async throws {
        try await analyzed(Insights.moodMinTracks - 1)
        let d = try await load(2026, romeDate(2026, 11, 3))
        XCTAssertNil(d.mood)
        XCTAssertFalse(Wrapped.wrappedCards(d).contains(.mood))
    }

    // MARK: «Top <year>» playlist

    private func saved(_ year: Int, _ options: WrappedPlaylistOptions = WrappedPlaylistOptions()) async throws -> Int64? {
        try await Wrapped.savedWrappedPlaylist(lib, year: year, options: options, calendar: romeCalendar)
    }

    private func create(_ d: WrappedData, _ options: WrappedPlaylistOptions = WrappedPlaylistOptions(),
                        on target: (any WrappedPlaylistLibrary)? = nil) async throws -> Int64 {
        try await Wrapped.createWrappedPlaylist(target ?? lib, d, options: options, translator: italian, calendar: romeCalendar)
    }

    private func key(_ year: Int) async throws -> String? { try await lib.setting(Wrapped.wrappedPlaylistKey(year)) }

    func test_si_crea_una_volta_sola_anche_riaprendo_il_riepilogo_con_i_primi_50_brani() async throws {
        let d = fullData()
        var none = try await saved(2026)
        XCTAssertNil(none)
        let id = try await create(d)
        let stored = try await key(2026)
        XCTAssertEqual(stored, String(id))
        XCTAssertEqual(Wrapped.wrappedPlaylistKey(2026), "wrapped.playlist.2026")
        // reopening: the button is «Apri la playlist» at once, no second playlist
        let again = try await saved(2026)
        XCTAssertEqual(again, id)
        let second = try await create(d)
        XCTAssertEqual(second, id)
        let lists = try await lib.listPlaylists()
        XCTAssertEqual(lists.map(\.name), ["Top 2026"])
        let tracks = try await lib.playlistTracks(id)
        XCTAssertEqual(tracks.map(\.id), d.tracks.prefix(Wrapped.playlistTracks).map(\.track.id))
        // another year has its own playlist
        none = try await saved(2025)
        XCTAssertNil(none)
        // also through the library itself
        let viaLibrary = try await lib.savedWrappedPlaylist(year: 2026, calendar: romeCalendar)
        XCTAssertEqual(viaLibrary, id)
    }

    func test_cancellata_dall_utente_il_pulsante_torna_crea_e_se_ne_crea_una_nuova() async throws {
        let d = fullData()
        let first = try await create(d)
        try await lib.deletePlaylist(first)
        let none = try await saved(2026)
        XCTAssertNil(none)
        let second = try await create(d)
        XCTAssertNotEqual(second, first)
        let again = try await saved(2026)
        XCTAssertEqual(again, second)
        let lists = try await lib.listPlaylists()
        XCTAssertEqual(lists.count, 1)
    }

    func test_playlist_salvata_ma_vuota_il_pulsante_torna_crea() async throws {
        let id = try await lib.createPlaylist("Top 2026")
        try await lib.setSetting(Wrapped.wrappedPlaylistKey(2026), String(id))
        let none = try await saved(2026)
        XCTAssertNil(none)
        // creating it again fills the existing one, without duplicates
        let filled = try await create(fullData())
        XCTAssertEqual(filled, id)
        let again = try await saved(2026)
        XCTAssertEqual(again, id)
        let lists = try await lib.listPlaylists()
        XCTAssertEqual(lists.count, 1)
    }

    func test_anteprima_fuori_dalla_finestra_la_playlist_si_crea_senza_salvare_la_chiave() async throws {
        let d = fullData()
        let november = WrappedPlaylistOptions(preview: true, now: romeDate(2026, 10, 20))
        XCTAssertFalse(Wrapped.remembersWrappedPlaylist(2026, options: november, calendar: romeCalendar))
        let previewId = try await create(d, november)
        var stored = try await key(2026)
        XCTAssertNil(stored)
        let previewTracks = try await lib.playlistTracks(previewId)
        XCTAssertEqual(previewTracks.count, Wrapped.playlistTracks)
        // reopening the preview the button is «Crea» (the key is not read)
        var found = try await saved(2026, november)
        XCTAssertNil(found)

        // December, real recap: creates its own playlist and remembers it
        let december = WrappedPlaylistOptions(now: romeDate(2026, 11, 2))
        found = try await saved(2026, december)
        XCTAssertNil(found)
        let realId = try await create(d, december)
        XCTAssertNotEqual(realId, previewId)
        stored = try await key(2026)
        XCTAssertEqual(stored, String(realId))
        found = try await saved(2026, december)
        XCTAssertEqual(found, realId)
        // the December preview (same year as the window) sees the same playlist
        found = try await saved(2026, WrappedPlaylistOptions(preview: true, now: romeDate(2026, 11, 20)))
        XCTAssertEqual(found, realId)
    }

    func test_anteprima_di_gennaio_sull_anno_appena_iniziato_non_legge_ne_salva_la_chiave() async throws {
        let january = WrappedPlaylistOptions(preview: true, now: romeDate(2027, 0, 10))
        XCTAssertFalse(Wrapped.remembersWrappedPlaylist(2027, options: january, calendar: romeCalendar))
        // the window year's playlist (2026) stays visible to the real recap
        XCTAssertTrue(Wrapped.remembersWrappedPlaylist(2026, options: WrappedPlaylistOptions(now: romeDate(2027, 0, 10)), calendar: romeCalendar))
        let old = try await lib.createPlaylist("vecchia")
        try await lib.setSetting(Wrapped.wrappedPlaylistKey(2027), String(old))
        let found = try await saved(2027, january)
        XCTAssertNil(found)
        var d = fullData()
        d.year = 2027
        let id = try await create(d, january)
        let stored = try await key(2027)
        XCTAssertNotEqual(stored, String(id))
    }

    func test_id_salvato_non_valido_nessuna_playlist() async throws {
        try await lib.setSetting(Wrapped.wrappedPlaylistKey(2026), "abc")
        let found = try await saved(2026)
        XCTAssertNil(found)
    }

    /// The library with `addToPlaylist` failing (SF `{ ...lib, addToPlaylist: reject }`).
    private struct FailingAdd: WrappedPlaylistLibrary {
        let lib: MusicLibrary
        func setting(_ key: String) async throws -> String? { try await lib.setting(key) }
        func setSetting(_ key: String, _ value: String) async throws { try await lib.setSetting(key, value) }
        func playlist(_ id: Int64) async throws -> PlaylistSummary? { try await lib.playlist(id) }
        func createPlaylist(_ name: String) async throws -> Int64 { try await lib.createPlaylist(name) }
        func addToPlaylist(_ id: Int64, _ tracks: [Track]) async throws { throw FakeError("disco pieno") }
    }

    func test_aggiunta_dei_brani_fallita_il_nuovo_tentativo_riempie_la_stessa_playlist() async throws {
        let d = fullData()
        do {
            _ = try await create(d, on: FailingAdd(lib: lib))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(String(describing: error), "disco pieno")
        }
        // the playlist is there but empty: the button goes back to «Crea»
        let none = try await saved(2026)
        XCTAssertNil(none)
        let id = Int64(try await key(2026) ?? "") ?? -1
        let again = try await create(d)
        XCTAssertEqual(again, id)
        let lists = try await lib.listPlaylists()
        XCTAssertEqual(lists.count, 1)
        let tracks = try await lib.playlistTracks(id)
        XCTAssertEqual(tracks.count, Wrapped.playlistTracks)
    }
}
