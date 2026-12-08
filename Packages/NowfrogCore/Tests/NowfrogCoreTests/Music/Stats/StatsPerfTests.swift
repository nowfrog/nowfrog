import Foundation
import XCTest
@testable import NowfrogCore

/// The seeded database, shared by the perf tests (SF `beforeAll`): seeded once, on first use.
private struct PerfFixture: Sendable {
    let db: SQLiteDB
    let q: StatsQueries
    let all: StatsPeriod
    let plays: Int
}

private let perfNow = romeDate(2026, 10, 15, 21)

private let perfFixture = Task<PerfFixture, Error> {
    let lib = try await openMemoryLibrary(now: { 1 })
    let db = await lib.db
    let n = try await seedSynthetic(db)
    let q = StatsQueries(db: db)
    let first = (try await q.playBounds())?.first
    return PerfFixture(db: db, q: q, all: StatsTime.allTime(first, now: perfNow, calendar: romeCalendar), plays: n.plays)
}

/// Port of SF `src/core/stats/perf.test.ts`: performance on three years of synthetic plays (15/11/2023 to 15/11/2026, 120
/// a day). Opt-in: skipped unless `STATS_PERF=on`. Budgets as SF's (Node), times the slack: `STATS_PERF_SLACK`, default
/// 1.5 (SF's inside the full suite). Each measurement is the best of 3 wall-clock runs after one warm-up run.
final class StatsPerfTests: XCTestCase {
    private let slack = Double(ProcessInfo.processInfo.environment["STATS_PERF_SLACK"] ?? "") ?? 1.5
    private var budget: [String: Double] {
        ["coreAll": 400, "coreYear": 250, "insightsAll": 900, "insightsYear": 600, "preview": 100, "memo": 30, "wrapped": 400,
         "milestones": 250].mapValues { $0 * slack }
    }

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STATS_PERF"] == "on", "set STATS_PERF=on to run the stats perf test")
    }

    private func fixture() async throws -> PerfFixture {
        let f = try await perfFixture.value
        XCTAssertGreaterThan(f.plays, 130_000)
        return f
    }

    /// Best of `runs` wall-clock times (ms), after a warm-up run.
    private func best(_ name: String, runs: Int = 3, _ fn: () async throws -> Void) async throws -> Double {
        try await fn()
        var min = Double.infinity
        for _ in 0..<runs {
            let t = Date()
            try await fn()
            min = Swift.min(min, Date().timeIntervalSince(t) * 1000)
        }
        print("[stats perf] slack \(slack): \(name) \(Int(min.rounded())) ms (budget \(Int(budget[name] ?? 0)))")
        return min
    }

    private func core(_ q: StatsQueries, _ p: StatsPeriod) async throws -> StatsCore {
        try await StatsPage.loadStatsCore(q, p, now: perfNow, translator: italian, calendar: romeCalendar)
    }

    private func insights(_ q: StatsQueries, _ c: StatsCore) async throws -> StatsInsights {
        try await StatsPage.loadStatsInsights(q, c, now: perfNow, translator: italian, calendar: romeCalendar)
    }

    func test_1_prima_parte_sempre_e_anno() async throws {
        let f = try await fixture()
        let year = StatsTime.periodAt(.year, perfNow, calendar: romeCalendar)
        let coreAll = try await best("coreAll") { _ = try await core(f.q, f.all) }
        let coreYear = try await best("coreYear") { _ = try await core(f.q, year) }
        let c = try await core(f.q, f.all)
        XCTAssertEqual(c.top.artists.count, 50)
        XCTAssertEqual(c.top.tracks.count, 50)
        XCTAssertEqual(c.top.albums.count, 50)
        XCTAssertEqual(c.bars.map(\.label), ["2023", "2024", "2025", "2026"])
        XCTAssertLessThan(coreAll, budget["coreAll"]!)
        XCTAssertLessThan(coreYear, budget["coreYear"]!)
    }

    func test_2_seconda_parte_sempre_e_anno() async throws {
        let f = try await fixture()
        let year = StatsTime.periodAt(.year, perfNow, calendar: romeCalendar)
        let cAll = try await core(f.q, f.all)
        let cYear = try await core(f.q, year)
        let all = try await best("insightsAll") { _ = try await insights(f.q, cAll) }
        let yearMs = try await best("insightsYear") { _ = try await insights(f.q, cYear) }
        let i = try await insights(f.q, cYear)
        XCTAssertNotNil(i.mood)
        XCTAssertGreaterThan(i.discovery?.count ?? 0, 0)
        XCTAssertGreaterThan(i.labels.count, 0)
        XCTAssertGreaterThan(i.moods.count, 0)
        XCTAssertLessThan(all, budget["insightsAll"]!)
        XCTAssertLessThan(yearMs, budget["insightsYear"]!)
    }

    func test_3_anteprima_del_profilo_e_pagina_gia_calcolata() async throws {
        let f = try await fixture()
        let preview = try await best("preview") {
            _ = try await StatsPage.loadProfilePreview(f.q, now: perfNow, translator: italian, calendar: romeCalendar)
        }
        let loader = StatsLoader(f.q, calendar: romeCalendar)
        _ = try await loader.insights(try await loader.core(f.all, now: perfNow, translator: italian), now: perfNow, translator: italian)
        let memo = try await best("memo") {
            _ = try await loader.insights(try await loader.core(f.all, now: perfNow, translator: italian), now: perfNow, translator: italian)
        }
        XCTAssertLessThan(preview, budget["preview"]!)
        XCTAssertLessThan(memo, budget["memo"]!)
    }

    func test_4_riepilogo_di_un_anno_intero() async throws {
        let f = try await fixture()
        let jan = romeDate(2026, 0, 5, 12)
        let wrapped = try await best("wrapped") { _ = try await Wrapped.loadWrapped(f.q, year: 2025, now: jan, calendar: romeCalendar) }
        let d = try await Wrapped.loadWrapped(f.q, year: 2025, now: jan, calendar: romeCalendar)
        XCTAssertEqual(d.tracks.count, 50)
        XCTAssertEqual(d.artists.count, 5)
        XCTAssertEqual(Wrapped.wrappedCards(d).count, 13)
        XCTAssertLessThan(wrapped, budget["wrapped"]!)
    }

    /// Last of the series (name order): changes the data (a third of the plays without context goes to an album, in
    /// one-hour groups).
    func test_5_valori_di_tutti_i_traguardi() async throws {
        let f = try await fixture()
        try await f.db.execute("""
            UPDATE plays SET context_type = 'album', context_id = 'alb' || (started_at / 3600000)
            WHERE context_type IS NULL AND (started_at / 3600000) % 3 = 0
            """)
        let counts = CollectionCounts(likes: 300, playlists: 12)
        let ms = try await best("milestones") {
            _ = try await Milestones.loadMilestoneStats(f.q, library: counts, now: perfNow, calendar: romeCalendar)
        }
        let s = try await Milestones.loadMilestoneStats(f.q, library: counts, now: perfNow, calendar: romeCalendar)
        XCTAssertGreaterThan(s.plays, 100_000)
        XCTAssertGreaterThan(s.artists, 0)
        XCTAssertGreaterThan(s.fan, 0)
        XCTAssertGreaterThan(s.explorer, 0)
        XCTAssertGreaterThan(s.album, 0)
        XCTAssertLessThan(ms, budget["milestones"]!)
    }
}

/// The synthetic generator on a small scale, in the normal suite (the perf test is opt-in).
final class StatsSyntheticTests: XCTestCase {
    private func small() -> SyntheticOptions {
        var o = SyntheticOptions()
        o.from = romeDate(2026, 9, 1)
        o.to = romeDate(2026, 9, 31)
        o.playsPerDay = 10
        o.tracks = 60
        o.artists = 12
        o.analyses = 25
        o.palettes = 30
        return o
    }

    private func seeded() async throws -> (SQLiteDB, (plays: Int, tracks: Int)) {
        let lib = try await openMemoryLibrary(now: { 1 })
        let db = await lib.db
        return (db, try await seedSynthetic(db, small()))
    }

    func test_seedSynthetic_riempie_il_database_in_modo_deterministico() async throws {
        let (db, n) = try await seeded()
        XCTAssertEqual(n.plays, 31 * 10)
        XCTAssertEqual(n.tracks, 60)
        let (db2, _) = try await seeded()
        let sql = "SELECT track_id, started_at, listened_sec, counted, skipped, context_type, context_id FROM plays ORDER BY id"
        let a = try await db.query(sql)
        let b = try await db2.query(sql)
        XCTAssertEqual(a, b)
        let q = StatsQueries(db: db)
        let octoberStart = StatsTime.ms(romeDate(2026, 9, 1))
        let novemberStart = StatsTime.ms(romeDate(2026, 10, 1))
        let bounds = try await q.playBounds()
        let first = try XCTUnwrap(bounds?.first)
        XCTAssertGreaterThanOrEqual(first, octoberStart)
        XCTAssertLessThan(try XCTUnwrap(bounds?.last), novemberStart)
        let analyses = try await db.query("SELECT COUNT(*) AS n FROM track_analysis")
        XCTAssertEqual(analyses.first?["n"], .int(25))
        let moods = try await db.query("SELECT COUNT(*) AS n FROM mood_titles")
        XCTAssertEqual(moods.first?["n"], .int(20))
    }
}
