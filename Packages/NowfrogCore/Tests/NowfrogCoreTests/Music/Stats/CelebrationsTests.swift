import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/celebrations.test.ts`.
final class CelebrationsTests: XCTestCase {
    private let DAY: Int64 = 86_400_000
    private let HOUR: Int64 = 3_600_000
    /// Noon UTC of 18/11/2026: far from midnight in any time zone.
    private let NOW = Date(timeIntervalSince1970: Double(utcMs(2026, 10, 18, 12)) / 1000)
    private var nowMs: Int64 { utcMs(2026, 10, 18, 12) }
    private func noonDaysAgo(_ n: Int) -> Int64 { nowMs - Int64(n) * DAY }

    private func h(_ v: Int) -> Milestone { Milestone(kind: .hours, value: v) }
    private func p(_ v: Int) -> Milestone { Milestone(kind: .plays, value: v) }
    private func s(_ v: Int) -> Milestone { Milestone(kind: .streak, value: v) }
    private func f(_ v: Int) -> Milestone { Milestone(kind: .fan, value: v) }
    private func l(_ v: Int) -> Milestone { Milestone(kind: .likes, value: v) }

    private let song = statsTrack("a", ["Calcutta"])
    /// Fixed offset (+1 h): the streak days do not depend on the machine's time zone.
    private static let offsetAt: StatsOffsetAt = { _ in 3_600_000 }

    private var lib: MusicLibrary!
    private var db: SQLiteDB!
    private var tracker: MilestoneTracker!
    /// The onReached calls: one per check with new milestones.
    private var notifications: StatsRecorder<[Milestone]>!

    override func setUp() async throws {
        lib = try await openMemoryLibrary(now: { 1 })
        db = await lib.db
        let notifications = StatsRecorder<[Milestone]>()
        self.notifications = notifications
        // every clock read moves a whole interval: the heavy count is redone at every check (the interval cases have their
        // own tracker, with the clock still)
        let tick = TestNow(0)
        tracker = MilestoneTracker(MilestoneTrackerDeps(
            queries: StatsQueries(db: db), settings: lib, library: lib, calendar: romeCalendar, offsetAt: Self.offsetAt,
            clock: { tick.value += Celebrations.heavyIntervalMs; return tick.value },
            onReached: { ms in notifications.append(ms) }))
    }

    private var reachedNow: [Milestone] { notifications.all.flatMap { $0 } }

    private func keysOf(_ key: String) async throws -> [String]? { Celebrations.parseKeyList(try await lib.setting(key)) }

    /// `n` plays of `sec` seconds each, `daysAgo` days ago (at noon UTC, one minute apart).
    private func plays(_ n: Int, _ sec: Double, _ daysAgo: Int = 0) -> [SeedPlay] {
        (0..<n).map { i in SeedPlay(song, at: noonDaysAgo(daysAgo) - Int64(i + 1) * 60_000, sec: sec) }
    }

    // MARK: keys and order

    func test_milestoneKey_e_parseMilestoneKey() {
        XCTAssertEqual(Celebrations.milestoneKey(h(100)), "hours:100")
        XCTAssertEqual(Celebrations.milestoneKey(p(1000)), "plays:1000")
        XCTAssertEqual(Celebrations.milestoneKey(s(7)), "streak:7")
        XCTAssertEqual(Celebrations.parseMilestoneKey("streak:7"), s(7))
        XCTAssertEqual(Celebrations.parseMilestoneKey("hours:100"), h(100))
        // new kinds
        XCTAssertEqual(Celebrations.parseMilestoneKey("album:1"), Milestone(kind: .album, value: 1))
        XCTAssertEqual(Celebrations.parseMilestoneKey("night:500"), Milestone(kind: .night, value: 500))
        XCTAssertEqual(Celebrations.parseMilestoneKey("likes:10"), l(10))
        XCTAssertNil(Celebrations.parseMilestoneKey("album:2"))
        // values outside the steps, unknown kinds, text
        XCTAssertNil(Celebrations.parseMilestoneKey("hours:99"))
        XCTAssertNil(Celebrations.parseMilestoneKey("minutes:10"))
        XCTAssertNil(Celebrations.parseMilestoneKey("streak:7 "))
        XCTAssertNil(Celebrations.parseMilestoneKey(""))
    }

    func test_newlyReached_solo_i_non_visti_dal_piu_importante() {
        let reached = [h(10), h(50), h(100), p(100), s(7)]
        XCTAssertEqual(Celebrations.newlyReached(reached, seen: ["hours:10", "hours:50", "plays:100"]), [h(100), s(7)])
        XCTAssertEqual(Celebrations.newlyReached(reached, seen: Set(reached.map(\.key))), [])
    }

    func test_ordine_di_importanza() {
        XCTAssertEqual(Celebrations.milestoneImportance(h(5000)), 1)
        XCTAssertEqual(Celebrations.milestoneImportance(s(365)), 1)
        XCTAssertEqual(Celebrations.milestoneImportance(Milestone(kind: .album, value: 50)), 1)
        XCTAssertGreaterThan(Celebrations.milestoneImportance(s(7)), Celebrations.milestoneImportance(h(5)))
        let all = [h(10), s(7), p(100), h(1000), p(25000), s(365), h(5000), p(500)]
        XCTAssertEqual(all.sorted(by: Celebrations.byImportance), [h(5000), s(365), p(25000), h(1000), p(500), h(10), p(100), s(7)])
        // same importance (same step, equally long scales): hours first
        XCTAssertEqual([p(100), h(10)].sorted(by: Celebrations.byImportance), [h(10), p(100)])
        let playlists1 = Milestone(kind: .playlists, value: 1)
        XCTAssertEqual([f(50), playlists1].sorted(by: Celebrations.byImportance), [playlists1, f(50)])
    }

    func test_initialSeen_tutte_le_chiavi_dei_raggiunti() {
        XCTAssertEqual(Celebrations.initialSeen([h(10), s(7)]), ["hours:10", "streak:7"])
        XCTAssertEqual(Celebrations.initialSeen([]), [])
    }

    func test_parseKeyList_assente_o_illeggibile_null() {
        XCTAssertNil(Celebrations.parseKeyList(nil))
        XCTAssertNil(Celebrations.parseKeyList("{"))
        XCTAssertNil(Celebrations.parseKeyList("{\"a\":1}"))
        XCTAssertEqual(Celebrations.parseKeyList("[\"hours:10\", 3]"), ["hours:10"])
        XCTAssertEqual(Celebrations.parseKeyList("[]"), [])
    }

    func test_milestonesOf_senza_doppioni_ne_chiavi_sconosciute_dal_piu_importante() {
        XCTAssertEqual(Celebrations.milestonesOf(["hours:10", "x", "streak:7", "hours:10", "hours:11"]), [h(10), s(7)])
        XCTAssertEqual(Celebrations.milestonesOf(["hours:5", "streak:7"]), [s(7), h(5)])
    }

    func test_celebrationPlan_per_tipo_solo_il_gradino_piu_alto() {
        XCTAssertEqual(Celebrations.celebrationPlan([h(10)]), CelebrationPlan(shown: [h(10)], rest: []))
        XCTAssertEqual(Celebrations.celebrationPlan([h(10), p(100), s(7), h(50), p(500)]),
                       CelebrationPlan(shown: [h(50), p(500), s(7)], rest: []))
        // three hours steps together: only the highest is celebrated, without «e altri 2»
        XCTAssertEqual(Celebrations.celebrationPlan([h(10), h(50), h(100)]), CelebrationPlan(shown: [h(100)], rest: []))
        XCTAssertEqual(Celebrations.celebrationPlan([]), CelebrationPlan(shown: [], rest: []))
    }

    func test_celebrationPlan_oltre_il_massimo_solo_i_tipi_in_piu_restano_negli_altri() {
        XCTAssertEqual(Celebrations.celebrationPlan([h(100), p(500), s(7), h(10)], max: 2),
                       CelebrationPlan(shown: [h(100), p(500)], rest: [s(7)]))
    }

    // MARK: tracker

    func test_prima_esecuzione_i_raggiunti_diventano_visti_senza_festa_ne_notifica() async throws {
        // 60 one-hour plays yesterday and the 6 days before in a row: 60 hours, 66 plays of Calcutta, a 7-day streak
        try await seedPlays(db, plays(60, 3600, 1) + [2, 3, 4, 5, 6, 7].flatMap { plays(1, 60, $0) })
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["hours:1", "hours:5", "hours:10", "hours:25", "hours:50", "plays:10", "plays:50", "streak:3", "streak:7", "fan:50"])
        let catalog = try await lib.setting(StatsSettingKeys.milestonesCatalog)
        XCTAssertEqual(catalog, "2")
        let pendingRaw = try await lib.setting(StatsSettingKeys.milestonesPending)
        XCTAssertNil(pendingRaw)
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [])
        await settleTasks()
        XCTAssertEqual(reachedNow, [])
    }

    func test_aggiornamento_del_catalogo_mesi_di_ascolti_zero_feste_e_zero_notifiche() async throws {
        // user of before: seen with the old steps, no catalogue version
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, Celebrations.encodeKeys(["hours:10", "hours:50", "plays:100", "streak:7"]))
        let listened = StatsRecorder<[Milestone]>()
        _ = tracker.subscribe { listened.append($0) }
        // 90 days in a row, each with 3 one-hour plays around half past midnight (local time, +1 h), from an album, by
        // 30 different artists; 12 Favorites and a playlist
        var seeded: [SeedPlay] = []
        for d in 1...90 {
            for i in 0..<3 {
                let at = noonDaysAgo(d) - 12 * HOUR + 30 * 60_000 + Int64(i) * 4 * 60_000
                seeded.append(SeedPlay(statsTrack("d\(d)-\(i)", ["Artista \(d % 30)"]), at: at, sec: 3600, contextType: "album", contextId: "alb"))
            }
        }
        try await seedPlays(db, seeded)
        for i in 0..<12 { try await lib.like(statsTrack("like\(i)", ["X"])) }
        _ = try await lib.createPlaylist("Viaggio")
        let first = try await tracker.check(now: NOW)
        XCTAssertEqual(first, [])
        await settleTasks()
        XCTAssertEqual(notifications.count, 0)
        XCTAssertEqual(listened.count, 0)
        let pendingRaw = try await lib.setting(StatsSettingKeys.milestonesPending)
        XCTAssertNil(pendingRaw)
        let catalog = try await lib.setting(StatsSettingKeys.milestonesCatalog)
        XCTAssertEqual(catalog, "2")
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen) ?? []
        // the old ones stay and every milestone reached now is seen, also the new kinds
        let expected = ["hours:10", "hours:50", "plays:100", "streak:7", "hours:250", "streak:60", "artists:25", "tracks:250",
                        "likes:10", "playlists:1", "night:100", "album:1"]
        for key in expected { XCTAssertTrue(seen.contains(key), key) }
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [])
        // from here on the new ones are celebrated: 100 days in a row
        try await seedPlays(db, (0..<10).map { SeedPlay(song, at: noonDaysAgo(91 + $0), sec: 60) })
        try await seedPlays(db, plays(1, 60, 0))
        let fresh = try await tracker.check(now: NOW)
        XCTAssertTrue(fresh.contains(s(100)))
        await waitUntil { notifications.count >= 1 }
        XCTAssertEqual(notifications.all, [fresh])
    }

    func test_aggiornamento_i_da_festeggiare_di_prima_restano_gli_altri_raggiunti_diventano_visti() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[\"hours:10\"]")
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"hours:50\"]")
        try await seedPlays(db, plays(60, 3600))
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        await settleTasks()
        XCTAssertEqual(notifications.count, 0)
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [h(50)])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen) ?? []
        XCTAssertEqual(seen.sorted(), ["fan:50", "hours:1", "hours:10", "hours:25", "hours:5", "plays:10", "plays:50"])
        // the celebration then runs as always
        let again = try await tracker.pending()
        XCTAssertEqual(Celebrations.celebrationPlan(again).shown, [h(50)])
    }

    func test_aggiornamento_un_gradino_nuovo_sopra_un_da_festeggiare_dello_stesso_tipo_resta_da_festeggiare() async throws {
        // streak:7 pending with the earlier catalogue; now 14 days in a row (14 is a new step)
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[\"hours:10\"]")
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"streak:7\"]")
        try await seedPlays(db, (0..<14).flatMap { plays(1, 60, $0) })
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        await settleTasks()
        XCTAssertEqual(notifications.count, 0)
        // if 14 were seen, it would cover 7 and the celebration would be lost
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [s(14), s(7)])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["hours:10", "plays:10", "streak:3"])
        let again = try await tracker.pending()
        XCTAssertEqual(Celebrations.celebrationPlan(again).shown, [s(14)])
    }

    func test_versione_del_catalogo_gia_salvata_nessun_aggiornamento_silenzioso() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[]")
        try await lib.setSetting(StatsSettingKeys.milestonesCatalog, "2")
        try await seedPlays(db, plays(10, 60))
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [p(10)])
    }

    func test_mi_piace_tolti_sotto_un_gradino_gia_visto_nessuna_nuova_festa_quando_si_risale() async throws {
        var fresh = try await tracker.check(now: NOW) // first run, empty library
        XCTAssertEqual(fresh, [])
        let liked = (0..<12).map { statsTrack("L\($0)", ["X"]) }
        for t in liked { try await lib.like(t) }
        // no new play: the check sees the Favorites anyway
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [l(10)])
        try await tracker.celebrated([l(10)])
        var seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["likes:10"])
        for t in liked.prefix(5) { try await lib.unlike(t.id) }
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["likes:10"])
        for t in liked.prefix(5) { try await lib.like(t) }
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [])
        await settleTasks()
        XCTAssertEqual(notifications.all, [[l(10)]])
    }

    func test_chiavi_vecchie_salvate_ancora_lette() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesCatalog, "2")
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[\"hours:2500\",\"plays:25000\"]")
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"streak:365\",\"hours:10\"]")
        // hours:10 is covered by hours:2500 (seen): it leaves the pending ones
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [s(365)])
    }

    func test_un_ascolto_che_porta_da_99_9_a_100_ore_una_volta_sola() async throws {
        try await seedPlays(db, plays(60, 5994)) // 359,640 s = 99.9 h
        var fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        var seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["hours:1", "hours:5", "hours:10", "hours:25", "hours:50", "plays:10", "plays:50", "fan:50"])

        try await seedPlays(db, [SeedPlay(song, at: nowMs - 1000, sec: 400)])
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [h(100)])
        await waitUntil { notifications.count >= 1 }
        XCTAssertEqual(reachedNow, [h(100)])
        let pendingKeys = try await keysOf(StatsSettingKeys.milestonesPending)
        XCTAssertEqual(pendingKeys, ["hours:100"])

        // second check: same fingerprint, and also re-reading everything (already pending)
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        tracker.invalidate()
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        await settleTasks()
        XCTAssertEqual(reachedNow, [h(100)])
        var pending = try await tracker.pending()
        XCTAssertEqual(pending, [h(100)])

        // celebrated: it becomes seen and does not come back
        try await tracker.celebrated([h(100)])
        pending = try await tracker.pending()
        XCTAssertEqual(pending, [])
        seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertTrue(seen?.contains("hours:100") == true)
        try await seedPlays(db, [SeedPlay(song, at: nowMs - 500, sec: 10)])
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
    }

    func test_serie_di_7_giorni() async throws {
        try await seedPlays(db, [1, 2, 3, 4, 5, 6].flatMap { plays(1, 120, $0) })
        var fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["streak:3"])
        try await seedPlays(db, plays(1, 120, 0)) // today: seventh day in a row
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [s(7)])
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [s(7)])
    }

    func test_un_ascolto_non_contato_non_fa_serie() async throws {
        try await seedPlays(db, [1, 2, 3, 4, 5, 6].flatMap { plays(1, 120, $0) })
        _ = try await tracker.check(now: NOW)
        try await seedPlays(db, [SeedPlay(song, at: nowMs - 1000, sec: 5, counted: false, skipped: true)])
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
    }

    func test_piu_traguardi_insieme_tutti_da_festeggiare_dal_piu_importante() async throws {
        try await seedPlays(db, [1, 2, 3, 4, 5, 6].flatMap { plays(1, 60, $0) })
        _ = try await tracker.check(now: NOW) // first run: only streak:3
        try await seedPlays(db, plays(100, 3600)) // today: 100 one-hour plays, seventh day in a row
        let listened = StatsRecorder<[Milestone]>()
        let unsubscribe = tracker.subscribe { listened.append($0) }
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [h(100), h(50), f(100), h(25), h(10), p(100), s(7), f(50), h(5), p(50), h(1), p(10)])
        await waitUntil { notifications.count >= 1 && listened.count >= 1 }
        await settleTasks()
        // one notification for all, and one notice for the celebration
        XCTAssertEqual(notifications.all, [fresh])
        XCTAssertEqual(listened.all, [fresh])
        unsubscribe()
        var pending = try await tracker.pending()
        XCTAssertEqual(pending, fresh)
        XCTAssertEqual(Celebrations.celebrationPlan(pending), CelebrationPlan(shown: [h(100), f(100), p(100)], rest: [s(7)]))
        // highest step celebrated, the lower ones of the same kind become seen with it
        try await tracker.celebrated([h(100)])
        pending = try await tracker.pending()
        XCTAssertEqual(pending, [f(100), p(100), s(7), f(50), p(50), p(10)])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["streak:3", "hours:100", "hours:50", "hours:25", "hours:10", "hours:5", "hours:1"])
    }

    func test_database_vuoto_alla_prima_esecuzione_visti_vuoti_il_primo_traguardo_poi_si_festeggia() async throws {
        var fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, [])
        let catalog = try await lib.setting(StatsSettingKeys.milestonesCatalog)
        XCTAssertEqual(catalog, "2")
        try await seedPlays(db, plays(1, 3600))
        fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [h(1)])
    }

    func test_visti_illeggibili_come_la_prima_esecuzione() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "{rotto")
        try await seedPlays(db, plays(10, 3600))
        let fresh = try await tracker.check(now: NOW)
        XCTAssertEqual(fresh, [])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["hours:1", "hours:5", "hours:10", "plays:10"])
    }

    func test_festa_finita_senza_visti_salvati_toglie_i_da_festeggiare() async throws {
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"hours:10\",\"streak:7\"]")
        try await tracker.celebrated([h(10)])
        let seenRaw = try await lib.setting(StatsSettingKeys.milestonesSeen)
        XCTAssertNil(seenRaw)
        let pending = try await keysOf(StatsSettingKeys.milestonesPending)
        XCTAssertEqual(pending, ["streak:7"])
    }

    func test_app_chiusa_tra_le_due_scritture_della_festa_il_traguardo_gia_visto_non_si_rifesteggia() async throws {
        let spy = SpySettings(lib)
        let tracker = MilestoneTracker(MilestoneTrackerDeps(queries: StatsQueries(db: db), settings: spy, library: lib,
                                                            calendar: romeCalendar, offsetAt: Self.offsetAt))
        try await lib.setSetting(StatsSettingKeys.milestonesSeen, "[\"hours:10\",\"hours:100\"]")
        // seen already written, pending not (the app closed there); hours:50 is covered by hours:100
        try await lib.setSetting(StatsSettingKeys.milestonesPending, "[\"hours:100\",\"hours:50\",\"streak:7\"]")
        var pending = try await tracker.pending()
        XCTAssertEqual(pending, [s(7)])
        let keys = try await keysOf(StatsSettingKeys.milestonesPending)
        XCTAssertEqual(keys, ["streak:7"])
        // nothing to clean: no write
        let before = spy.writes.count
        pending = try await tracker.pending()
        XCTAssertEqual(pending, [s(7)])
        XCTAssertEqual(spy.writes.count, before)
    }

    func test_una_notifica_che_fallisce_non_ferma_il_controllo() async throws {
        let failing = MilestoneTracker(MilestoneTrackerDeps(
            queries: StatsQueries(db: db), settings: lib, library: lib, calendar: romeCalendar, offsetAt: Self.offsetAt,
            onReached: { _ in throw FakeError("no") }))
        // a listener that throws does not count either
        _ = failing.subscribe { _ in throw FakeError("no") }
        _ = try await failing.check(now: NOW)
        try await seedPlays(db, plays(1, 3600))
        var fresh = try await failing.check(now: NOW)
        XCTAssertEqual(fresh, [h(1)])
        let throwing = MilestoneTracker(MilestoneTrackerDeps(
            queries: StatsQueries(db: db), settings: lib, library: lib, calendar: romeCalendar, offsetAt: Self.offsetAt,
            onReached: { _ in throw FakeError("no") }))
        try await seedPlays(db, plays(4, 3600))
        fresh = try await throwing.check(now: NOW)
        XCTAssertEqual(fresh, [h(5)])
    }

    func test_controlli_e_feste_in_fila_niente_scritture_sovrapposte() async throws {
        let spy = SpySettings(lib)
        let tick = TestNow(0)
        let tracker = MilestoneTracker(MilestoneTrackerDeps(
            queries: StatsQueries(db: db), settings: spy, library: lib, calendar: romeCalendar, offsetAt: Self.offsetAt,
            clock: { tick.value += Celebrations.heavyIntervalMs; return tick.value }))
        _ = try await tracker.check(now: NOW)
        try await seedPlays(db, plays(1, 36_000))
        let before = spy.writes.count
        let checking = tracker.checkTask(now: NOW)
        let celebrating = tracker.celebratedTask([h(10)])
        let fresh = try await checking.value
        try await celebrating.value
        XCTAssertEqual(fresh, [h(10), h(5), h(1)])
        let pending = try await tracker.pending()
        XCTAssertEqual(pending, [])
        let seen = try await keysOf(StatsSettingKeys.milestonesSeen)
        XCTAssertEqual(seen, ["hours:10", "hours:5", "hours:1"])
        XCTAssertEqual(Array(spy.writes.all.dropFirst(before)),
                       [StatsSettingKeys.milestonesPending, StatsSettingKeys.milestonesReachedAt, // nowfrog: their dates
                        StatsSettingKeys.milestonesSeen, StatsSettingKeys.milestonesPending])
    }

    // MARK: heavy count

    private func heavyTracker(_ clock: TestNow, _ queries: CountingQueries) -> MilestoneTracker {
        MilestoneTracker(MilestoneTrackerDeps(queries: queries, settings: lib, library: lib, calendar: romeCalendar,
                                              offsetAt: Self.offsetAt, clock: { clock.value }))
    }

    func test_conteggio_pesante_al_massimo_una_volta_ogni_5_minuti_totali_e_serie_a_ogni_controllo() async throws {
        let clock = TestNow(0)
        let queries = CountingQueries(StatsQueries(db: db))
        let heavy = heavyTracker(clock, queries)
        // first check after the start: computed
        var fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(fresh, [])
        XCTAssertEqual(queries.count("milestoneCounts"), 1)
        // a minute later, 60 one-hour plays of Calcutta: hours show at once, the fan (heavy) waits
        clock.value += 60_000
        try await seedPlays(db, plays(60, 3600))
        fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(queries.count("milestoneCounts"), 1)
        XCTAssertEqual(queries.count("totals"), 2)
        XCTAssertTrue(fresh.contains(h(50)))
        XCTAssertTrue(fresh.contains(p(50)))
        XCTAssertFalse(fresh.contains { $0.kind == .fan })
        // 5 minutes after the last count: the same check (no new plays) redoes it and finds the fan
        clock.value = Celebrations.heavyIntervalMs
        fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(fresh, [f(50)])
        XCTAssertEqual(queries.count("milestoneCounts"), 2)
        // fresh count with the same rows: without news nothing is re-read
        clock.value += 2 * Celebrations.heavyIntervalMs
        fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(fresh, [])
        XCTAssertEqual(queries.count("milestoneCounts"), 2)
        XCTAssertEqual(queries.count("totals"), 3)
    }

    func test_mi_piace_cambiati_senza_ascolti_nuovi_il_conteggio_in_memoria_vale_ancora() async throws {
        let clock = TestNow(0)
        let queries = CountingQueries(StatsQueries(db: db))
        let heavy = heavyTracker(clock, queries)
        try await seedPlays(db, plays(3, 60))
        _ = try await heavy.check(now: NOW)
        let counted = queries.count("milestoneCounts")
        clock.value += 60_000
        for i in 0..<10 { try await lib.like(statsTrack("L\(i)", ["X"])) }
        var fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(fresh, [l(10)])
        clock.value += 10 * Celebrations.heavyIntervalMs
        try await lib.like(statsTrack("L10", ["X"]))
        fresh = try await heavy.check(now: NOW)
        XCTAssertEqual(fresh, [])
        XCTAssertEqual(queries.count("milestoneCounts"), counted)
    }

    func test_invalidate_dimentica_anche_il_conteggio_in_memoria() async throws {
        let clock = TestNow(0)
        let queries = CountingQueries(StatsQueries(db: db))
        let heavy = heavyTracker(clock, queries)
        _ = try await heavy.check(now: NOW)
        let counted = queries.count("milestoneCounts")
        clock.value += 60_000
        try await seedPlays(db, plays(1, 60))
        _ = try await heavy.check(now: NOW)
        XCTAssertEqual(queries.count("milestoneCounts"), counted)
        heavy.invalidate()
        _ = try await heavy.check(now: NOW)
        XCTAssertEqual(queries.count("milestoneCounts"), counted + 1)
    }

    // MARK: colours

    private func matchesHex(_ c: String) -> Bool { c.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil }

    func test_aurora_di_9_colori_coriandoli_con_i_colori_vivi_l_accento_e_i_chiari_dell_aurora() {
        for kind in MilestoneKind.allCases {
            let c = Celebrations.celebrationColors(kind)
            XCTAssertEqual(c.aurora.count, 9)
            XCTAssertEqual(c.confetti.count, 9)
            XCTAssertEqual(Array(c.confetti.prefix(3)), Celebrations.colors[kind]! + ["#FF4D5E"])
            XCTAssertEqual(Array(c.confetti.dropFirst(3)), Array(c.aurora.prefix(6)))
            for color in c.confetti { XCTAssertTrue(matchesHex(color), color) }
        }
    }

    /// WCAG contrast of white on a colour.
    private func contrastWithWhite(_ hex: String) -> Double { 1.05 / (Palette.luminance(Palette.hexToRgb(hex)) + 0.05) }

    /// Colour in CIE Lab (D65), for the perceived distance between two colours (ΔE 1976).
    private func lab(_ hex: String) -> [Double] {
        func lin(_ v: Int) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let rgb = Palette.hexToRgb(hex)
        let (R, G, B) = (lin(rgb.r), lin(rgb.g), lin(rgb.b))
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ v: Double) -> Double { v > 0.008856 ? cbrt(v) : 7.787 * v + 16 / 116 }
        return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))]
    }

    private func deltaE(_ a: String, _ b: String) -> Double {
        let la = lab(a), lb = lab(b)
        return sqrt(zip(la, lb).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
    }

    func test_tipi_nuovi_due_colori_leggibili_con_il_bianco() {
        let fresh = MilestoneKind.allCases.filter { ![.hours, .plays, .streak].contains($0) }
        for kind in fresh {
            for color in Celebrations.colors[kind]! {
                XCTAssertGreaterThanOrEqual(contrastWithWhite(color), 3, "\(kind) \(color)")
            }
        }
    }

    func test_ogni_tipo_ha_la_sua_coppia_ben_distinta_dalle_altre() {
        let kinds = MilestoneKind.allCases
        for (i, a) in kinds.enumerated() {
            for b in kinds.dropFirst(i + 1) {
                let ca = Celebrations.colors[a]!, cb = Celebrations.colors[b]!
                XCTAssertGreaterThanOrEqual((deltaE(ca[0], cb[0]) + deltaE(ca[1], cb[1])) / 2, 25, "\(a) \(b)")
            }
        }
    }

    // MARK: texts

    func test_il_testo_grande_con_l_emoji_dopo_il_testo_l_etichetta_di_voiceover_senza() {
        XCTAssertEqual(Celebrations.celebrationTexts(f(50), more: 0, translator: italian),
                       CelebrationTexts(text: "50 ascolti del tuo artista preferito! ❤️", more: nil,
                                        label: "Nuovo traguardo: 50 ascolti del tuo artista preferito!"))
        XCTAssertEqual(Celebrations.celebrationTexts(Milestone(kind: .night, value: 10), more: 2, translator: italian),
                       CelebrationTexts(text: "10 ascolti di notte! 🦉", more: "e altri 2", label: "Nuovo traguardo: 10 ascolti di notte! e altri 2"))
        XCTAssertEqual(Celebrations.celebrationTexts(h(100), more: 1, translator: italian).label, "Nuovo traguardo: 100 ore di musica! e un altro")
    }

    func test_nessuna_emoji_nell_etichetta_per_ogni_tipo_e_gradino_in_entrambe_le_lingue() {
        for translator in [italian, english] {
            for kind in MilestoneKind.allCases {
                for value in Milestones.steps(kind) {
                    let texts = Celebrations.celebrationTexts(Milestone(kind: kind, value: value), more: 1, translator: translator)
                    XCTAssertFalse(texts.text.isEmpty)
                    XCTAssertFalse(hasPictographic(texts.label), texts.label)
                    XCTAssertNil(texts.label.range(of: "\\s{2}|\\s$", options: .regularExpression), texts.label)
                }
            }
        }
    }

    // MARK: confetti

    func test_confettiParticles_deterministiche_dal_seme_nei_limiti() {
        let a = Celebrations.confettiParticles(count: 36, colors: 6, seed: 7)
        XCTAssertEqual(a, Celebrations.confettiParticles(count: 36, colors: 6, seed: 7))
        XCTAssertNotEqual(a, Celebrations.confettiParticles(count: 36, colors: 6, seed: 8))
        XCTAssertEqual(a.count, 36)
        for c in a {
            XCTAssertGreaterThanOrEqual(c.x, 0)
            XCTAssertLessThanOrEqual(c.x, 1)
            XCTAssertLessThanOrEqual(c.delay + c.fall, 1)
            XCTAssertGreaterThan(c.fall, 0)
            XCTAssertGreaterThanOrEqual(c.color, 0)
            XCTAssertLessThan(c.color, 6)
        }
    }
}
