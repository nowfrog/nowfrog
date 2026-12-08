import Foundation
import XCTest
@testable import NowfrogCore

/// No NaN or Infinity anywhere in the value (SF `finiteEverywhere`): the paths of the non-finite numbers.
func nonFinitePaths(_ value: Any, _ path: String = "$") -> [String] {
    if let d = value as? Double { return d.isFinite ? [] : [path] }
    if let d = value as? Date { return d.timeIntervalSince1970.isFinite ? [] : [path] }
    let mirror = Mirror(reflecting: value)
    return mirror.children.enumerated().flatMap { i, child in nonFinitePaths(child.value, "\(path).\(child.label ?? String(i))") }
}

/// Port of SF `src/core/stats/page.test.ts` (TZ=Europe/Rome).
final class StatsPageTests: XCTestCase {
    private let MIN: Int64 = 60_000
    private let DAY: Int64 = 86_400_000
    /// Wednesday 18/11/2026, 21:00.
    private let NOW = romeDate(2026, 10, 18, 21)
    private let rome = romeCalendar.timeZone
    private func day(_ d: Date) -> Int64 {
        let ms = StatsTime.ms(d)
        return StatsTime.localDay(ms, offsetMs: StatsTime.localOffsetMs(ms, timeZone: rome))
    }
    private func periodAt(_ k: StatsPeriodKind, _ d: Date) -> StatsPeriod { StatsTime.periodAt(k, d, calendar: romeCalendar) }
    private func allTime(_ first: Int64?, _ now: Date) -> StatsPeriod { StatsTime.allTime(first, now: now, calendar: romeCalendar) }
    private func shift(_ p: StatsPeriod, _ d: Int) throws -> StatsPeriod { try StatsTime.shiftPeriod(p, d, calendar: romeCalendar) }

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var q: StatsQueries!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        q = StatsQueries(db: db)
    }

    private func loadPage(_ p: StatsPeriod, _ now: Date, _ tr: SFTranslator = italian, _ queries: (any StatsQuerying)? = nil) async throws -> StatsFullPage {
        try await StatsPage.loadStatsPage(queries ?? q, p, now: now, translator: tr, calendar: romeCalendar)
    }

    private func bars(_ p: StatsPeriod, _ byDay: [Int64: Double], _ tr: SFTranslator = italian) -> [StatsBar] {
        StatsPage.barsFor(p, byDay: byDay, now: NOW, translator: tr, calendar: romeCalendar)
    }

    // MARK: barsFor

    func test_mese_una_barra_per_giorno_etichetta_il_numero_del_giorno() {
        let p = periodAt(.month, NOW)
        let b = bars(p, [day(romeDate(2026, 10, 1)): 12, day(romeDate(2026, 10, 30)): 3.5])
        XCTAssertEqual(b.count, 30)
        XCTAssertEqual(b.prefix(3).map(\.label), ["1", "2", "3"])
        XCTAssertEqual(b[0].minutes, 12)
        XCTAssertEqual(b[29].label, "30")
        XCTAssertEqual(b[29].minutes, 3.5)
        XCTAssertTrue(b[1..<29].allSatisfy { $0.minutes == 0 })
        XCTAssertEqual(Set(b.map(\.key)).count, 30)
    }

    func test_settimana_7_barre_dal_lunedi() {
        let p = periodAt(.week, NOW)
        let b = bars(p, [day(romeDate(2026, 10, 18)): 40])
        XCTAssertEqual(b.map(\.label), ["L", "M", "M", "G", "V", "S", "D"])
        XCTAssertEqual(b.map(\.minutes), [0, 0, 40, 0, 0, 0, 0])
        XCTAssertEqual(bars(p, [:], english).map(\.label), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func test_settimana_del_cambio_d_ora_7_barre_il_giorno_di_23_ore_conta() {
        let p = periodAt(.week, romeDate(2026, 2, 29, 12))
        let b = bars(p, [day(romeDate(2026, 2, 29)): 5])
        XCTAssertEqual(b.count, 7)
        XCTAssertEqual(b[6].minutes, 5)
    }

    func test_anno_12_barre_con_l_iniziale_del_mese_minuti_sommati_per_mese() {
        let p = periodAt(.year, NOW)
        let b = bars(p, [
            day(romeDate(2026, 0, 1)): 10, day(romeDate(2026, 0, 31)): 5, day(romeDate(2026, 10, 18)): 7,
            day(romeDate(2025, 11, 31)): 99, // outside the year
        ])
        XCTAssertEqual(b.count, 12)
        XCTAssertEqual(b.map(\.label), ["G", "F", "M", "A", "M", "G", "L", "A", "S", "O", "N", "D"])
        XCTAssertEqual(b[0].minutes, 15)
        XCTAssertEqual(b[10].minutes, 7)
        XCTAssertEqual(b.reduce(0) { $0 + $1.minutes }, 22)
    }

    func test_sempre_una_barra_per_anno_dal_primo_ascolto() {
        let p = allTime(romeMs(2025, 5, 10, 18), NOW)
        let b = bars(p, [day(romeDate(2025, 5, 10)): 30, day(romeDate(2025, 11, 31)): 1, day(romeDate(2026, 0, 1)): 2])
        XCTAssertEqual(b.map(\.label), ["2025", "2026"])
        XCTAssertEqual(b.map(\.minutes), [31, 2])
    }

    // MARK: loadStatsPage

    private let A = statsTrack("A", ["Calcutta"], artworkUrl: "https://example.invalid/a.jpg", artistId: "UC1")
    private let B = statsTrack("B", ["Elisa"], artworkUrl: "https://example.invalid/b.jpg")
    private let C = statsTrack("C", ["Calcutta"])

    func test_loadStatsPage_database_vuoto_settimana_e_sempre() async throws {
        for p in [periodAt(.week, NOW), allTime(nil, NOW)] {
            let page = try await loadPage(p, NOW)
            XCTAssertEqual(page.core.totals, .zero)
            XCTAssertNil(page.core.delta)
            XCTAssertEqual(page.core.top, .empty)
            XCTAssertNil(page.insights.mood)
            XCTAssertEqual(page.insights.moods, [])
            XCTAssertEqual(page.insights.labels, [])
            XCTAssertEqual(page.insights.skipped, [])
            XCTAssertNil(page.core.since)
            XCTAssertNil(page.core.firstPlay)
            XCTAssertEqual(page.core.colors.count, 9)
            XCTAssertEqual(page.core.clock.count, 24)
            XCTAssertNil(page.core.personality)
            XCTAssertEqual(page.core.weekdays.count, 7)
            XCTAssertEqual(page.insights.streak, StatsStreak(current: 0, best: 0))
            XCTAssertEqual(page.insights.rings, StatsRings(plays: 0, minutes: 0, tracks: 0))
            // without plays the current period falls in the warm-up days: «La Scoperta parte dopo due settimane»
            XCTAssertEqual(page.insights.discovery, p.kind == .all ? nil : StatsDiscoveryCard(count: 0, share: 0, artists: [], warmup: true))
            XCTAssertGreaterThan(page.core.bars.count, 0)
            XCTAssertEqual(nonFinitePaths(page), [])
        }
    }

    func test_settimana_in_corso_delta_dei_minuti_sullo_stesso_tratto_della_settimana_prima() async throws {
        let p = periodAt(.week, NOW)
        let prev = try shift(p, -1)
        try await seedPlays(db, [
            SeedPlay(A, at: p.start + DAY + 3_600_000, sec: 600),
            SeedPlay(B, at: p.start + 2 * DAY + 3_600_000, sec: 300),
            SeedPlay(A, at: prev.start + DAY, sec: 400),
            SeedPlay(A, at: prev.start + 6 * DAY, sec: 999), // after the elapsed stretch: outside the comparison
        ])
        let page = try await loadPage(p, NOW)
        let cmp = try XCTUnwrap(StatsTime.comparisonRange(p, now: NOW, calendar: romeCalendar))
        let cur = try await q.totals(p.range)
        let before = try await q.totals(cmp)
        XCTAssertEqual(page.core.delta, StatsTime.deltaPercent(cur.minutes, before.minutes))
        XCTAssertEqual(page.core.delta, 125)
        XCTAssertEqual(page.core.label, "Questa settimana")
        XCTAssertEqual(page.core.top.artists.map(\.name), ["Calcutta", "Elisa"])
        XCTAssertEqual(page.core.top.tracks.map(\.track.id), ["A", "B"])
        XCTAssertEqual(page.core.bars.map(\.minutes), [0, 10, 5, 0, 0, 0, 0])
        XCTAssertEqual(page.core.clock.reduce(0, +), 15)
        // plays at 01:00: personality from the band with the most minutes
        XCTAssertEqual(page.core.personality, .night)
        XCTAssertEqual(page.core.weekdays, [0, 10, 5, 0, 0, 0, 0])
        XCTAssertEqual(nonFinitePaths(page), [])
    }

    func test_sempre_periodo_ricalcolato_dal_primo_ascolto_niente_confronto_ne_scoperta() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 15, 10), sec: 300), SeedPlay(C, at: romeMs(2026, 10, 18, 9), sec: 300)])
        // an old All Time period (built without plays) is corrected
        let page = try await loadPage(allTime(nil, romeDate(2026, 10, 1)), NOW)
        XCTAssertEqual(page.core.period, allTime(romeMs(2026, 10, 15, 10), NOW))
        XCTAssertNil(page.core.delta)
        XCTAssertNil(page.insights.discovery)
        XCTAssertEqual(page.core.since, romeDate(2026, 10, 15))
        XCTAssertEqual(page.core.top.artists.count, 1)
        XCTAssertEqual(page.core.top.artists.first?.name, "Calcutta")
        XCTAssertEqual(page.core.top.artists.first?.minutes, 10)
        XCTAssertEqual(page.core.top.artists.first?.plays, 2)
        XCTAssertEqual(page.core.bars.map(\.label), ["2026"])
    }

    func test_scoperta_nei_primi_14_giorni_periodo_dentro_l_avvio_warmup_dopo_no() async throws {
        // first play on 15/11: the warm-up ends on 29/11 at midnight
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 15, 10), sec: 300), SeedPlay(B, at: romeMs(2026, 10, 17, 10), sec: 300)])
        let week = try await loadPage(periodAt(.week, NOW), NOW)
        XCTAssertEqual(week.insights.discovery, StatsDiscoveryCard(count: 0, share: 0, artists: [], warmup: true))
        // the month ends after the warm-up: normal Discovery
        let month = try await loadPage(periodAt(.month, NOW), NOW)
        XCTAssertEqual(month.insights.discovery?.warmup, false)
        // the week after (23-30/11) ends beyond the warm-up
        let later = romeDate(2026, 10, 25, 12)
        let next = try await loadPage(periodAt(.week, later), later)
        XCTAssertEqual(next.insights.discovery?.warmup, false)
        // the week of the first play stays in the warm-up also looked at later
        let first = try await loadPage(periodAt(.week, NOW), later)
        XCTAssertEqual(first.insights.discovery?.warmup, true)
    }

    func test_serie_anelli_e_traguardi_non_dipendono_dal_periodo() async throws {
        try await seedPlays(db, (0..<8).map { SeedPlay(A, at: romeMs(2026, 10, 11 + $0, 12), sec: 900) })
        let week = try await loadPage(periodAt(.week, NOW), NOW)
        let old = try await loadPage(periodAt(.year, romeDate(2025, 5, 1)), NOW)
        for p in [week, old] {
            XCTAssertEqual(p.insights.streak, StatsStreak(current: 8, best: 8))
            XCTAssertEqual(p.insights.rings, StatsRings(plays: 1, minutes: 0.5, tracks: 0.1))
        }
        XCTAssertEqual(old.core.totals.plays, 0)
    }

    private let palette = ["#112233", "#223344", "#334455", "#445566", "#556677", "#667788", "#778899", "#8899aa", "#99aabb"]

    private func insertPalette(_ url: String) async throws {
        try await db.execute("INSERT INTO artwork_palettes (url, colors, computed_at) VALUES (?, ?, 0)",
                             [.text(AuroraPalette.paletteKey(url)), .text(Celebrations.encodeKeys(palette))])
    }

    func test_scoperta_etichette_saltati_mood_e_colori_dalle_palette_dei_brani_piu_ascoltati() async throws {
        try await lib.saveMoodTitle("p1", "Chill")
        try await insertPalette(A.artworkUrl!)
        let p = periodAt(.month, NOW)
        let t0 = romeMs(2026, 10, 2, 12)
        var plays = [SeedPlay(B, at: romeMs(2026, 5, 1, 12), sec: 200)]
        // A five times in three days (loop), B skipped twice, plays from a mood
        for i in 0..<5 { plays.append(SeedPlay(A, at: t0 + Int64(i) * 3_600_000, sec: 200, contextType: "radio", contextId: "mood:p1")) }
        plays.append(SeedPlay(B, at: t0 + DAY, sec: 5, counted: false, skipped: true))
        plays.append(SeedPlay(B, at: t0 + 2 * DAY, sec: 5, counted: false, skipped: true))
        try await seedPlays(db, plays)

        let page = try await loadPage(p, NOW)
        let discovery = try XCTUnwrap(page.insights.discovery)
        XCTAssertEqual(discovery.count, 1)
        XCTAssertEqual(discovery.share, 1)
        XCTAssertEqual(discovery.artists.map(\.name), ["Calcutta"])
        XCTAssertFalse(discovery.warmup)
        XCTAssertEqual(page.insights.labels.count, 2)
        if case .newFlame(let a) = page.insights.labels[0] { XCTAssertEqual(a.name, "Calcutta") } else { XCTFail("newFlame") }
        if case .inLoop(let t, let n) = page.insights.labels[1] {
            XCTAssertEqual(t.id, "A")
            XCTAssertEqual(n, 5)
        } else { XCTFail("inLoop") }
        XCTAssertEqual(page.insights.skipped.map(\.track.id), ["B"])
        XCTAssertEqual(page.insights.skipped.map(\.skips), [2])
        XCTAssertEqual(page.insights.moods, [MoodListening(params: "p1", title: "Chill", minutes: 1000.0 / 60)])
        XCTAssertNil(page.insights.mood) // no analysed track
        XCTAssertEqual(page.core.colors.count, 9)
        let april = try await self.loadPage(periodAt(.month, romeDate(2026, 3, 1)), NOW)
        XCTAssertNotEqual(page.core.colors, april.core.colors)
    }

    func test_umore_con_almeno_20_brani_analizzati_curve_frase_e_livello() async throws {
        var plays: [SeedPlay] = []
        for i in 0..<Insights.moodMinTracks {
            let tr = statsTrack("M\(i)", ["Artista \(i)"])
            let loud = i % 2 == 0 // calm morning, energetic evening
            let data = "{\"loudnessLufs\":\(loud ? -7 : -19),\"introEnergy\":\(loud ? 0.5 : 0.02),\"outroEnergy\":\(loud ? 0.5 : 0.02)}"
            try await db.execute("INSERT INTO track_analysis (track_id, version, data, analyzed_at) VALUES (?, ?, ?, 0)",
                                 [.text(tr.id), .int(Int64(StatsQueries.analysisVersion)), .text(data)])
            plays.append(SeedPlay(tr, at: romeMs(2026, 10, 3 + i % 5, loud ? 20 : 8), sec: 200))
        }
        try await seedPlays(db, plays)
        let page = try await loadPage(periodAt(.month, NOW), NOW)
        let mood = try XCTUnwrap(page.insights.mood)
        XCTAssertEqual(mood.day.count, 24)
        XCTAssertEqual(mood.week.count, 7)
        XCTAssertLessThan(try XCTUnwrap(mood.day[8]), 0.4)
        XCTAssertGreaterThan(try XCTUnwrap(mood.day[20]), 0.6)
        XCTAssertNil(mood.day[3])
        XCTAssertEqual(mood.phrase, "Mattine tranquille, serate cariche")
        XCTAssertTrue(MoodLevel.allCases.contains(mood.level))
    }

    func test_due_tempi_loadStatsCore_piu_loadStatsInsights_uguale_loadStatsPage() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 16, 10), sec: 300), SeedPlay(B, at: romeMs(2026, 10, 17, 22), sec: 120)])
        let p = periodAt(.week, NOW)
        let core = try await StatsPage.loadStatsCore(q, p, now: NOW, translator: italian, calendar: romeCalendar)
        let insights = try await StatsPage.loadStatsInsights(q, core, now: NOW, translator: italian, calendar: romeCalendar)
        let whole = try await loadPage(p, NOW)
        XCTAssertEqual(StatsFullPage(core: core, insights: insights), whole)
    }

    // MARK: StatsLoader (memo)

    private func loader(_ queries: CountingQueries, offsetAt: StatsOffsetAt? = nil) -> StatsLoader {
        StatsLoader(queries, calendar: romeCalendar, offsetAt: offsetAt)
    }

    func test_riaprire_senza_ascolti_nuovi_non_rifa_le_query_un_ascolto_nuovo_o_finito_si() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 16, 10), sec: 300)])
        let cq = CountingQueries(q)
        let loader = loader(cq)
        let p = periodAt(.month, NOW)
        let first = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(first, now: NOW, translator: italian)
        let afterFirst = cq.heavy
        XCTAssertGreaterThan(afterFirst, 0)

        let again = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(again, now: NOW, translator: italian)
        XCTAssertEqual(cq.heavy, afterFirst)
        XCTAssertEqual(again.totals, first.totals)

        // a play that starts (provisional row) and then ends (same row updated)
        let id = try await lib.startPlay(B, startedAt: romeMs(2026, 10, 18, 20), context: nil)
        let started = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertGreaterThan(cq.heavy, afterFirst)
        XCTAssertEqual(started.totals.plays, 1)
        let n = cq.heavy
        try await lib.finishPlay(id, B, Play(trackId: B.id, startedAt: romeMs(2026, 10, 18, 20), listenedSec: 180, counted: true, skipped: false))
        let finished = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertGreaterThan(cq.heavy, n)
        XCTAssertEqual(finished.totals.plays, 2)
    }

    func test_i_testi_seguono_la_lingua_anche_dalla_memo_invalidate_rifa_le_query() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 16, 10), sec: 300)])
        let cq = CountingQueries(q)
        let loader = loader(cq)
        let p = periodAt(.week, NOW)
        let it = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertEqual(it.label, "Questa settimana")
        let n = cq.heavy
        let en = try await loader.core(p, now: NOW, translator: english)
        XCTAssertEqual(cq.heavy, n)
        XCTAssertEqual(en.label, "This Week")
        XCTAssertEqual(en.bars[0].label, "M")
        loader.invalidate()
        _ = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertGreaterThan(cq.heavy, n)
    }

    func test_palettesChanged_si_rileggono_solo_le_palette() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 16, 10), sec: 300)])
        let cq = CountingQueries(q)
        let loader = loader(cq)
        let p = periodAt(.month, NOW)
        let before = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(before, now: NOW, translator: italian)
        let summaries = cq.count("periodSummary")
        let buckets = cq.count("buckets")
        let palettes = cq.count("palettes")
        let insights = cq.heavy

        // palette of A's cover computed later: the fallback colours are replaced
        try await insertPalette(A.artworkUrl!)
        loader.palettesChanged()
        let after = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertNotEqual(after.colors, before.colors)
        let fresh = try await StatsPage.loadStatsCore(q, p, now: NOW, translator: italian, calendar: romeCalendar)
        XCTAssertEqual(after.colors, fresh.colors)
        XCTAssertEqual(cq.count("palettes"), palettes + 1)
        XCTAssertEqual(cq.count("periodSummary"), summaries)
        XCTAssertEqual(cq.count("buckets"), buckets)
        _ = try await loader.insights(after, now: NOW, translator: italian)
        XCTAssertEqual(cq.heavy, insights + 1)

        // then everything from the memo again, palettes included
        _ = try await loader.core(p, now: NOW, translator: italian)
        XCTAssertEqual(cq.count("palettes"), palettes + 1)
    }

    func test_il_confronto_del_periodo_in_corso_segue_l_ora_anche_dalla_memo() async throws {
        let p = periodAt(.week, NOW)
        let prev = try shift(p, -1)
        try await seedPlays(db, [
            SeedPlay(A, at: p.start + 3_600_000, sec: 600),
            SeedPlay(A, at: prev.start + 3_600_000, sec: 600),
            SeedPlay(A, at: prev.start + 18 * 3_600_000, sec: 600),
        ])
        let cq = CountingQueries(q)
        let loader = loader(cq)
        // same day (Monday), before and after 18:00 of the week before
        let early = try await loader.core(p, now: StatsTime.date(p.start + 12 * 3_600_000), translator: italian)
        XCTAssertEqual(early.delta, 0)
        let n = cq.heavy
        let late = try await loader.core(p, now: StatsTime.date(p.start + 23 * 3_600_000), translator: italian)
        XCTAssertEqual(late.delta, -50)
        XCTAssertEqual(cq.heavy, n)
    }

    func test_anno_in_corso_pochi_minuti_dopo_la_pagina_arriva_dalla_memo_confronto_compreso() async throws {
        let p = periodAt(.year, NOW)
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 2, 1, 10), sec: 600), SeedPlay(A, at: romeMs(2025, 2, 1, 10), sec: 300)])
        let cq = CountingQueries(q)
        let loader = loader(cq)
        let first = try await loader.core(p, now: romeDate(2026, 10, 18, 21, 5), translator: italian)
        let n = cq.allButStamp
        let later = try await loader.core(p, now: romeDate(2026, 10, 18, 21, 17), translator: italian)
        XCTAssertEqual(cq.allButStamp, n)
        XCTAssertEqual(later.delta, first.delta)
        XCTAssertEqual(later.delta, 100)
        // the hour after the comparison is re-read once, then from the memo again
        _ = try await loader.core(p, now: romeDate(2026, 10, 18, 22, 1), translator: italian)
        let m = cq.count("totals")
        _ = try await loader.core(p, now: romeDate(2026, 10, 18, 22, 30), translator: italian)
        XCTAssertEqual(cq.count("totals"), m)
    }

    func test_un_cambio_di_fuso_rifa_le_query() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 16, 10), sec: 300)])
        let cq = CountingQueries(q)
        let offset = TestNow(3_600_000)
        let loader = loader(cq, offsetAt: { _ in offset.value })
        let p = periodAt(.month, NOW)
        var core = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(core, now: NOW, translator: italian)
        let n = cq.heavy
        core = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(core, now: NOW, translator: italian)
        XCTAssertEqual(cq.heavy, n)
        offset.value = 2 * 3_600_000 // same local day, other time zone
        core = try await loader.core(p, now: NOW, translator: italian)
        _ = try await loader.insights(core, now: NOW, translator: italian)
        XCTAssertGreaterThan(cq.heavy, n)
    }

    func test_un_giorno_nuovo_ricalcola_serie_e_anelli() async throws {
        try await seedPlays(db, [SeedPlay(A, at: romeMs(2026, 10, 18, 10), sec: 1800)])
        let loader = StatsLoader(q, calendar: romeCalendar)
        let p = periodAt(.month, NOW)
        let todayCore = try await loader.core(p, now: NOW, translator: italian)
        let today = try await loader.insights(todayCore, now: NOW, translator: italian)
        XCTAssertEqual(today.rings.minutes, 1)
        let tomorrow = romeDate(2026, 10, 19, 9)
        let nextCore = try await loader.core(p, now: tomorrow, translator: italian)
        let next = try await loader.insights(nextCore, now: tomorrow, translator: italian)
        XCTAssertEqual(next.rings.minutes, 0)
        XCTAssertEqual(next.streak, StatsStreak(current: 1, best: 1))
    }

    // MARK: loadProfilePreview

    func test_minuti_del_mese_artista_principale_e_barre_degli_ultimi_7_giorni() async throws {
        try await seedPlays(db, [
            SeedPlay(A, at: romeMs(2026, 10, 18, 10), sec: 600),
            SeedPlay(B, at: romeMs(2026, 10, 12, 10), sec: 300),
            SeedPlay(B, at: romeMs(2026, 10, 11, 10), sec: 60), // outside the last 7 days
            SeedPlay(C, at: romeMs(2026, 9, 30, 10), sec: 6000), // month before
        ])
        let preview = try await StatsPage.loadProfilePreview(q, now: NOW, translator: italian, calendar: romeCalendar)
        XCTAssertEqual(preview.minutes, 16)
        XCTAssertEqual(preview.topArtist?.name, "Calcutta")
        XCTAssertEqual(preview.topArtist?.minutes, 10)
        XCTAssertEqual(preview.bars.map(\.label), ["G", "V", "S", "D", "L", "M", "M"])
        XCTAssertEqual(preview.bars.map(\.minutes), [5, 0, 0, 0, 0, 0, 10])
    }

    func test_database_vuoto_zero_minuti_nessun_artista_7_barre_a_zero() async throws {
        let preview = try await StatsPage.loadProfilePreview(q, now: NOW, translator: italian, calendar: romeCalendar)
        XCTAssertEqual(preview.minutes, 0)
        XCTAssertNil(preview.topArtist)
        XCTAssertEqual(preview.bars.map(\.minutes), [0, 0, 0, 0, 0, 0, 0])
    }
}
