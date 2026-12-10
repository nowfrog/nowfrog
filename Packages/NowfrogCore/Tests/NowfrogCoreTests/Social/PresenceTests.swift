import Foundation
import XCTest
@testable import NowfrogCore

final class PresenceTests: XCTestCase {
    private func snap(_ date: String, hour: Int = 5, _ readings: [PresenceReading]) -> PresenceSnapshot {
        PresenceSnapshot(date: date, takenAt: PresenceDay.date(date)!.addingTimeInterval(Double(hour) * 3600), readings: readings)
    }

    private func yt(_ subs: Double, views: Double = 100) -> PresenceReading {
        PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": subs, "views": views])
    }

    // MARK: Decoding what the Worker sends

    func testDecodesWorkerSnapshotsWithFractionalSecondsAndUnknownPlatforms() throws {
        let json = """
        [{"date":"2026-12-08","takenAt":"2026-12-08T05:00:00.123Z","readings":[
          {"platform":"youtube","status":"ok","metrics":{"subscribers":1234,"views":98765}},
          {"platform":"scholar","status":"unavailable","metrics":{},"error":"Blocked by Google (captcha)"},
          {"platform":"mastodon","status":"ok","metrics":{"followers":3}},
          {"platform":"linkedin","status":"skipped","metrics":{}}]}]
        """
        let snaps = try JSONFileStore.makeDecoder().decode([PresenceSnapshot].self, from: Data(json.utf8))
        XCTAssertEqual(snaps.count, 1)
        let s = snaps[0]
        XCTAssertEqual(s.date, "2026-12-08")
        XCTAssertEqual(s.takenAt.timeIntervalSince1970, PresenceDay.date("2026-12-08")!.timeIntervalSince1970 + 5 * 3600 + 0.123, accuracy: 0.001)
        XCTAssertEqual(s.readings.map(\.platform), [.youtube, .scholar, .linkedin])
        XCTAssertEqual(s.reading(.youtube)?.metrics["subscribers"], 1234)
        XCTAssertEqual(s.reading(.scholar)?.status, .unavailable)
        XCTAssertEqual(s.reading(.scholar)?.error, "Blocked by Google (captcha)")
        // Round trip through the local file format.
        let again = try JSONFileStore.makeDecoder().decode([PresenceSnapshot].self, from: JSONFileStore.makeEncoder().encode(snaps))
        XCTAssertEqual(again.map(\.date), ["2026-12-08"])
        XCTAssertEqual(again[0].readings, s.readings)
    }

    func testPlatformsDescribeTheirMetricsHeadlineFirst() {
        XCTAssertEqual(PresencePlatform.youtube.metrics.first?.key, "subscribers")
        XCTAssertEqual(PresencePlatform.scholar.metrics.first?.key, "citations")
        XCTAssertEqual(PresencePlatform.scopus.metric("hIndex")?.label, "h-index")
        XCTAssertEqual(PresencePlatform.instagram.profileURL(handle: "@me")?.absoluteString, "https://www.instagram.com/me/")
        XCTAssertEqual(PresencePlatform.youtube.profileURL(handle: "UCabcdefghijklmnopqrstuv")?.absoluteString,
                       "https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv")
        XCTAssertEqual(PresencePlatform.youtube.profileURL(handle: "me")?.absoluteString, "https://www.youtube.com/@me")
        XCTAssertEqual(PresencePlatform.allCases.count, 6)
    }

    // MARK: Trends

    func testSeriesUsesOnlyGoodReadingsOldestFirst() {
        let snaps = [
            snap("2026-12-03", [yt(12)]),
            snap("2026-12-01", [yt(10)]),
            snap("2026-12-02", [PresenceReading(platform: .youtube, status: .unavailable, metrics: [:], error: "x")]),
        ]
        let s = PresenceTrends.series(snaps, .youtube, "subscribers")
        XCTAssertEqual(s.map(\.day), ["2026-12-01", "2026-12-03"])
        XCTAssertEqual(s.map(\.value), [10, 12])
    }

    func testDeltasOverDayWeekMonth() {
        var snaps: [PresenceSnapshot] = []
        // 40 days, +2 subscribers a day.
        for i in 0..<40 {
            let day = PresenceDay.string(PresenceDay.date("2026-11-01")!.addingTimeInterval(Double(i) * 86400))
            snaps.append(snap(day, [yt(Double(100 + 2 * i))]))
        }
        let s = PresenceTrends.series(snaps, .youtube, "subscribers")
        XCTAssertEqual(PresenceTrends.delta(s, .day), 2)
        XCTAssertEqual(PresenceTrends.delta(s, .week), 14)
        XCTAssertEqual(PresenceTrends.delta(s, .month), 60)
    }

    func testDeltaToleratesAMissingDayButNotAStaleOne() {
        let s = PresenceTrends.series([snap("2026-12-01", [yt(10)]), snap("2026-12-08", [yt(20)])], .youtube, "subscribers")
        XCTAssertNil(PresenceTrends.delta(s, .day), "a week-old point is not yesterday")
        XCTAssertEqual(PresenceTrends.delta(s, .week), 10)
        XCTAssertNil(PresenceTrends.delta(s, .month), "not enough history")
        let gap = PresenceTrends.series([snap("2026-12-06", [yt(10)]), snap("2026-12-08", [yt(13)])], .youtube, "subscribers")
        XCTAssertEqual(PresenceTrends.delta(gap, .day), nil)
        XCTAssertEqual(PresenceTrends.delta(gap, .week), nil)
        let skipped = PresenceTrends.series([snap("2026-12-01", [yt(10)]), snap("2026-12-06", [yt(15)]), snap("2026-12-09", [yt(19)])],
                                            .youtube, "subscribers")
        XCTAssertEqual(PresenceTrends.delta(skipped, .week), 9, "uses the closest point at or before a week ago, within tolerance")
    }

    func testLatestReadingPerPlatform() {
        let snaps = [
            snap("2026-12-01", [yt(10)]),
            snap("2026-12-02", [PresenceReading(platform: .youtube, status: .unavailable, metrics: [:], error: "quota")]),
        ]
        XCTAssertEqual(PresenceTrends.latestGood(snaps, .youtube)?.day, "2026-12-01")
        XCTAssertEqual(PresenceTrends.latest(snaps, .youtube)?.reading.status, .unavailable)
        XCTAssertNil(PresenceTrends.latest(snaps, .tiktok))
    }

    // MARK: What a card says before and after the first good reading

    private func failed(_ p: PresencePlatform, _ why: String) -> PresenceReading {
        PresenceReading(platform: p, status: .unavailable, metrics: [:], error: why)
    }

    private func skipped(_ p: PresencePlatform) -> PresenceReading {
        PresenceReading(platform: p, status: .skipped, metrics: [:])
    }

    func testCardStateBeforeTheFirstSnapshot() {
        XCTAssertEqual(PresenceTrends.state([], .youtube, handle: nil), .hidden)
        XCTAssertEqual(PresenceTrends.state([], .youtube, handle: "@me"), .waiting)
        // The day's run happened before the profile was set: it skipped the platform.
        let before = [snap("2026-12-09", [skipped(.youtube), skipped(.instagram)])]
        XCTAssertEqual(PresenceTrends.state(before, .youtube, handle: "@me"), .waiting)
        XCTAssertEqual(PresenceTrends.state(before, .instagram, handle: nil), .hidden)
    }

    func testCardStateGivesTheReasonUntilNumbersArrive() {
        let snaps = [snap("2026-12-09", [failed(.youtube, "YOUTUBE_API_KEY is not set on the Worker")])]
        XCTAssertEqual(PresenceTrends.state(snaps, .youtube, handle: "@me"),
                       .unavailable(day: "2026-12-09", reason: "YOUTUBE_API_KEY is not set on the Worker"))
        let noReason = [snap("2026-12-09", [PresenceReading(platform: .youtube, status: .unavailable, metrics: [:])])]
        XCTAssertEqual(PresenceTrends.state(noReason, .youtube, handle: "@me"), .unavailable(day: "2026-12-09", reason: "No reason given"))
    }

    func testCardStateKeepsTheNumbersAndFlagsALaterFailure() {
        let good = [snap("2026-12-08", [yt(10)])]
        XCTAssertEqual(PresenceTrends.state(good, .youtube, handle: "@me"), .measured(day: "2026-12-08", problem: nil))
        let then = good + [snap("2026-12-09", [failed(.youtube, "HTTP 429")])]
        XCTAssertEqual(PresenceTrends.state(then, .youtube, handle: "@me"), .measured(day: "2026-12-08", problem: "HTTP 429"))
        XCTAssertEqual(PresenceTrends.state(then, .youtube, handle: nil), .measured(day: "2026-12-08", problem: "HTTP 429"),
                       "history stays visible after the profile is removed")
    }

    func testUnmeasuredProfilesAreTheOnesNoSnapshotTriedYet() {
        let snaps = [snap("2026-12-09", [skipped(.youtube), failed(.instagram, "HTTP 429"), skipped(.tiktok)])]
        let handles: [PresencePlatform: String] = [.youtube: "@me", .instagram: "me", .scholar: "abc"]
        XCTAssertEqual(PresenceTrends.unmeasured(snaps, handles: handles), [.youtube, .scholar])
        XCTAssertEqual(PresenceTrends.unmeasured([], handles: [:]), [])
    }

    func testNextDailyRunIsFiveUTC() {
        let morning = ISODate.parse("2026-12-09T04:59:00Z")!
        XCTAssertEqual(ISODate.string(PresenceDay.nextRun(after: morning)), "2026-12-09T05:00:00.000Z")
        let later = ISODate.parse("2026-12-09T05:00:00Z")!
        XCTAssertEqual(ISODate.string(PresenceDay.nextRun(after: later)), "2026-12-10T05:00:00.000Z")
    }

    func testRangeFilter() {
        let s = PresenceTrends.series([snap("2026-09-01", [yt(1)]), snap("2026-11-20", [yt(2)]), snap("2026-12-08", [yt(3)])],
                                      .youtube, "subscribers")
        XCTAssertEqual(PresenceTrends.clip(s, .month).map(\.day), ["2026-11-20", "2026-12-08"])
        XCTAssertEqual(PresenceTrends.clip(s, .all).count, 3)
    }

    // MARK: Store

    func testAutomaticMeasurementsAreMarkedSyncAndNeverCount() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        // a first sync's history, then the Worker's daily cron and a reading the phone posted in the background
        try await store.merge([snap("2026-12-01", [yt(10)]), snap("2026-12-02", [yt(11)])])
        try await store.merge([snap("2026-12-03", [yt(12)])])
        let log = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(log.map(\.origin), [.sync, .sync, .sync])
        XCTAssertTrue(ActivityCounting.countable(log).isEmpty)
    }

    func testTakeSnapshotNowIsOneCountedActionEvenOnAnAlreadyMeasuredDay() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        // the cron already measured the day
        try await store.merge([snap("2026-12-08", [yt(10)])])
        let transport = MockTransport { req in
            if req.method == "POST" && req.url.path == "/presence/snapshot" {
                return MockTransport.json(200, #"{"date":"2026-12-08","takenAt":"2026-12-08T10:00:00.000Z","readings":[{"platform":"youtube","status":"ok","metrics":{"subscribers":11}},{"platform":"tiktok","status":"ok","metrics":{"followers":7}},{"platform":"scholar","status":"unavailable","metrics":{}}]}"#)
            }
            return MockTransport.json(404, "{}")
        }
        _ = try await store.takeSnapshotNow(client(transport))
        let log = try ActivityLog(directory: dir).read().events
        let counted = ActivityCounting.countable(log)
        XCTAssertEqual(counted.count, 1)
        XCTAssertEqual(counted.first?.kind, .snapshotTaken)
        XCTAssertEqual(counted.first?.section, .presence)
        XCTAssertEqual(counted.first?.value, 2, "profiles read")
        XCTAssertEqual(counted.first?.title, "Took a snapshot · 2 profiles")

        // the app measuring new profiles by itself is no user action
        _ = try await store.takeSnapshotNow(client(transport), byUser: false)
        let after = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(ActivityCounting.countable(after).count, 1)
    }

    func testOldLogsAutomaticMeasurementsWithoutOriginDoNotCount() {
        // lines written before automatic measurements were marked: every Presence measurement is automatic
        let old = ActivityEvent(section: .presence, kind: .measured, itemId: "youtube", title: "YouTube · 10 subscribers",
                                at: Date(), value: 10)
        XCTAssertNil(old.origin)
        XCTAssertTrue(ActivityCounting.countable([old]).isEmpty)
    }

    func testStoreMergesSnapshotsAndLogsOnlyNewDays() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let first = try await store.merge([snap("2026-12-01", [yt(10)]), snap("2026-12-02", [yt(11)])])
        XCTAssertEqual(first, 2)
        // The same day again, taken later: replaces it, no new activity.
        let second = try await store.merge([snap("2026-12-02", hour: 9, [yt(12)])])
        XCTAssertEqual(second, 0)
        let older = try await store.merge([snap("2026-12-02", hour: 1, [yt(1)])])
        XCTAssertEqual(older, 0)
        let all = await store.snapshots()
        XCTAssertEqual(all.map(\.date), ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(all[1].reading(.youtube)?.metrics["subscribers"], 12)

        let log = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(log.count, 2)
        XCTAssertEqual(log.map(\.origin), [.sync, .sync])
        XCTAssertEqual(log.map(\.section), [.presence, .presence])
        XCTAssertEqual(log.map(\.kind), [.measured, .measured])
        XCTAssertEqual(log.map(\.itemId), ["youtube", "youtube"])
        XCTAssertEqual(log.map(\.value), [10, 11])
        XCTAssertEqual(log[0].title, "YouTube · 10 subscribers")

        // Survives a reload from the file.
        let reopened = PresenceStore(directory: dir)
        let count = await reopened.snapshots().count
        XCTAssertEqual(count, 2)
        XCTAssertTrue(fileExists(dir.appendingPathComponent("snapshots.json")))
    }

    func testSettingsAreAFileInDocuments() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        try await store.saveSettings(PresenceSettings(handles: [.youtube: " @me ", .tiktok: ""]))
        let handles = await store.settings().handles
        XCTAssertEqual(handles, [.youtube: "@me"])
        let text = try String(contentsOf: dir.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"youtube\""), text)
    }

    // MARK: Sync with the Worker

    private func client(_ transport: MockTransport) -> PresenceClient {
        PresenceClient(api: APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: transport))
    }

    func testSyncPushesLocalHandlesAndPullsSnapshotsSinceTheLastDay() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        try await store.saveSettings(PresenceSettings(handles: [.youtube: "@me"]))
        _ = try await store.merge([snap("2026-12-01", [yt(10)])])
        let transport = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/presence/config"): return MockTransport.json(200, #"{"scholar":"old"}"#)
            case ("PUT", "/presence/config"): return MockTransport.json(200, String(decoding: req.body ?? Data(), as: UTF8.self))
            case ("GET", "/presence/snapshots"):
                return MockTransport.json(200, #"[{"date":"2026-12-01","takenAt":"2026-12-01T05:00:00.000Z","readings":[]},{"date":"2026-12-02","takenAt":"2026-12-02T05:00:00.000Z","readings":[{"platform":"youtube","status":"ok","metrics":{"subscribers":11}}]}]"#)
            default: return MockTransport.json(404, "{}")
            }
        }
        let report = try await store.sync(client(transport))
        XCTAssertEqual(report.newSnapshots, 1)
        let put = transport.requests.first { $0.method == "PUT" }
        XCTAssertEqual(put.flatMap { $0.body }.map { String(decoding: $0, as: UTF8.self) }, #"{"youtube":"@me"}"#)
        let get = transport.requests.first { $0.url.path == "/presence/snapshots" }
        XCTAssertEqual(get?.url.query, "since=2026-12-01")
        let dates = await store.snapshots().map(\.date)
        XCTAssertEqual(dates, ["2026-12-01", "2026-12-02"])
    }

    func testSyncAdoptsTheWorkerHandlesWhenThisPhoneHasNone() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/presence/config"): return MockTransport.json(200, #"{"scholar":"abc","youtube":"@me"}"#)
            case ("GET", "/presence/snapshots"): return MockTransport.json(200, "[]")
            default: return MockTransport.json(500, "{}")
            }
        }
        _ = try await store.sync(client(transport))
        XCTAssertFalse(transport.requests.contains { $0.method == "PUT" }, "an empty phone never wipes the Worker's handles")
        let handles = await store.settings().handles
        XCTAssertEqual(handles, [.scholar: "abc", .youtube: "@me"])
        XCTAssertNil(transport.requests.first { $0.url.path == "/presence/snapshots" }?.url.query, "first sync pulls everything")
    }

    func testSaveAndPushSaysWhetherTheProfilesChanged() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            MockTransport.json(200, String(decoding: req.body ?? Data(), as: UTF8.self))
        }
        let first = try await store.saveAndPush(PresenceSettings(handles: [.youtube: "@me"]), client: client(transport))
        XCTAssertTrue(first)
        XCTAssertEqual(transport.requests.last.flatMap { $0.body }.map { String(decoding: $0, as: UTF8.self) }, #"{"youtube":"@me"}"#)
        let same = try await store.saveAndPush(PresenceSettings(handles: [.youtube: " @me "]), client: client(transport))
        XCTAssertFalse(same, "trimmed to the same profiles")
        let offline = try await store.saveAndPush(PresenceSettings(handles: [.youtube: "@me", .instagram: "me"]), client: nil)
        XCTAssertTrue(offline)
    }

    func testTakeSnapshotNowStoresWhatTheWorkerReturns() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            if req.method == "POST" && req.url.path == "/presence/snapshot" {
                return MockTransport.json(200, #"{"date":"2026-12-08","takenAt":"2026-12-08T10:00:00.000Z","readings":[{"platform":"tiktok","status":"ok","metrics":{"followers":7}}]}"#)
            }
            return MockTransport.json(404, "{}")
        }
        let snap = try await store.takeSnapshotNow(client(transport))
        XCTAssertEqual(snap.date, "2026-12-08")
        let count = await store.snapshots().count
        XCTAssertEqual(count, 1)
    }
}
