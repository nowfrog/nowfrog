import Foundation
import XCTest
@testable import NowfrogCore

/// nowfrog: when each milestone was reached (Milestones history screen).
final class MilestoneHistoryTests: XCTestCase {
    private func h(_ v: Int) -> Milestone { Milestone(kind: .hours, value: v) }
    private func p(_ v: Int) -> Milestone { Milestone(kind: .plays, value: v) }
    private func s(_ v: Int) -> Milestone { Milestone(kind: .streak, value: v) }

    func test_pagina_dei_traguardi_non_scura() {
        XCTAssertFalse(MusicRoute.milestones.isDarkChrome)
    }

    func test_parse_e_encode() {
        XCTAssertEqual(MilestoneHistory.parse(nil), [:])
        XCTAssertEqual(MilestoneHistory.parse("garbage"), [:])
        XCTAssertEqual(MilestoneHistory.parse(#"{"hours:10":5,"bogus:3":7,"plays:100":0}"#), ["hours:10": 5, "plays:100": 0])
        let dates: [String: Int64] = ["hours:10": 1_700_000_000_000, "streak:7": 0]
        XCTAssertEqual(MilestoneHistory.parse(MilestoneHistory.encode(dates)), dates)
    }

    func test_merge_i_nuovi_con_la_data_di_adesso_gli_altri_raggiunti_senza_data_e_le_date_non_cambiano() {
        let old: [String: Int64] = ["hours:1": 100]
        let merged = MilestoneHistory.merge(old, reached: [h(1), h(5), p(10)], fresh: [h(5)], nowMs: 900)
        XCTAssertEqual(merged, ["hours:1": 100, "hours:5": 900, "plays:10": MilestoneHistory.unknownDate])
        // a later check never moves a date
        XCTAssertEqual(MilestoneHistory.merge(merged, reached: [h(1), h(5), p(10)], fresh: [h(5)], nowMs: 2000), merged)
    }

    func test_entries_dal_piu_recente_poi_senza_data_dal_piu_importante() {
        let dates: [String: Int64] = ["hours:1": 100, "hours:5": 900, "plays:10": 0, "streak:3": 0]
        let entries = MilestoneHistory.entries(dates, kept: [s(7)])
        XCTAssertEqual(entries.map(\.milestone), [h(5), h(1), s(7), s(3), p(10)])
        XCTAssertEqual(entries.map(\.reachedAt), [900, 100, nil, nil, nil])
    }

    func test_tracker_salva_quando_e_stato_raggiunto() async throws {
        let lib = try await openMemoryLibrary(now: { 1 })
        let db = await lib.db
        let song = statsTrack("a", ["Calcutta"])
        let nowMs = utcMs(2026, 10, 18, 12)
        let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let tracker = MilestoneTracker(MilestoneTrackerDeps(queries: StatsQueries(db: db), settings: lib, library: lib,
                                                            calendar: romeCalendar, offsetAt: { _ in 3_600_000 }))
        // 2 one-hour plays: hours:1 already reached at the first run (date unknown)
        try await seedPlays(db, (0..<2).map { SeedPlay(song, at: nowMs - Int64($0 + 1) * 4_000_000, sec: 3600) })
        _ = try await tracker.check(now: now)
        var dates = MilestoneHistory.parse(try await lib.setting(StatsSettingKeys.milestonesReachedAt))
        XCTAssertEqual(dates, ["hours:1": MilestoneHistory.unknownDate])
        // 3 more hours: hours:5 reached now
        try await seedPlays(db, (0..<3).map { SeedPlay(song, at: nowMs - 1000 - Int64($0), sec: 3600) })
        let fresh = try await tracker.check(now: now)
        XCTAssertEqual(fresh, [h(5)])
        dates = MilestoneHistory.parse(try await lib.setting(StatsSettingKeys.milestonesReachedAt))
        XCTAssertEqual(dates, ["hours:1": MilestoneHistory.unknownDate, "hours:5": nowMs])
        let entries = try await MilestoneHistory.load(lib)
        XCTAssertEqual(entries.first, MilestoneHistoryEntry(milestone: h(5), reachedAt: nowMs))
        XCTAssertEqual(entries.map(\.milestone), [h(5), h(1)])
    }
}
