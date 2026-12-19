import Foundation
import XCTest
@testable import NowfrogCore

/// Logged play sessions: past-dated ones (appended out of date order), removing and changing them, and the figures,
/// lists and activity sync that follow.
final class GameSessionsTests: XCTestCase {
    private struct Rig {
        let store: GamesStore
        let adapter: HalfFrogAdapter
        let transport: MockTransport
        let log: ActivityLog
        let now: Date
    }

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }

    private func rig(activity: @escaping @Sendable (HTTPRequest) -> HTTPResponse? = { _ in nil }) async throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let now = at(2026, 12, 19, 18)
        let store = GamesStore(mirrors: MirrorStore(store: state), queue: queue, activityDirectory: dir.appendingPathComponent("Games"),
                               filesDirectory: dir.appendingPathComponent("files"), now: { now }, calendar: cal)
        let transport = MockTransport { req in
            if req.url.path.hasPrefix("/api/activity"), let r = activity(req) { return r }
            return HalfFrogAdapterTests.route(req)
        }
        let session = TestSession(api: HalfFrogAdapterTests.longToken, asset: HalfFrogAdapterTests.longToken)
        let adapter = HalfFrogAdapter(store: store, queue: queue, session: session, transport: transport, now: { now })
        _ = try await store.create(GameRecord.new(id: "g", title: "Hades", nowMs: 0, today: ""))
        _ = try await store.create(GameRecord.new(id: "h", title: "Celeste", nowMs: 0, today: ""))
        return Rig(store: store, adapter: adapter, transport: transport,
                   log: ActivityLog(directory: dir.appendingPathComponent("Games")), now: now)
    }

    private func sessions(_ store: GamesStore, _ id: String = "g") async -> [ActivityEvent] {
        await store.activity(for: id).filter { $0.kind == .played }
    }

    private static let ok: @Sendable (HTTPRequest) -> HTTPResponse? = { _ in MockTransport.json(200, #"{"success":true}"#) }

    private func sync(_ r: Rig) async throws {
        try await r.adapter.sendActivity(try await r.adapter.client())
    }

    private func activityRequests(_ r: Rig) -> [HTTPRequest] {
        r.transport.requests.filter { $0.url.path.hasPrefix("/api/activity") }
    }

    private func body(_ r: HTTPRequest) -> String { String(decoding: r.body ?? Data(), as: UTF8.self) }

    // MARK: Past days

    func testAPastSessionTakesItsPlaceByDate() async throws {
        let r = try await rig()
        try await r.store.logSession(gameId: "g", minutes: 30, at: at(2026, 12, 19, 10))
        try await r.store.logSession(gameId: "g", minutes: 40, at: at(2026, 12, 17, 21))
        try await r.store.logSession(gameId: "g", minutes: 120, at: at(2026, 12, 18, 21)) // logged last, played in between
        let listed = await sessions(r.store)
        XCTAssertEqual(listed.map { wall($0.at) }, ["2026-12-19 10:00", "2026-12-18 21:00", "2026-12-17 21:00"])
        let events = await r.store.allActivity()
        let p = GameStats.play(events, now: r.now, calendar: cal)
        XCTAssertEqual(p.totalMinutes, 190)
        XCTAssertEqual(p.todayMinutes, 30)
        XCTAssertEqual(p.currentStreak, 3, "the past day closes the gap")
        XCTAssertEqual(p.longestStreak, 3)
        XCTAssertEqual(GameStats.play(events.sorted { $0.at < $1.at }, now: r.now, calendar: cal), p, "log order does not matter")
    }

    func testTodaysWeekSeesASessionLoggedForThreeDaysAgo() async throws {
        let r = try await rig()
        try await r.store.logSession(gameId: "g", minutes: 120, at: at(2026, 12, 16, 12))
        try await r.store.logSession(gameId: "g", minutes: 120, at: at(2020, 5, 1, 12))
        let week = TodayActivity.recent(try r.log.read().events, now: r.now, calendar: cal, days: 7).filter { $0.kind == .played }
        XCTAssertEqual(week.map { wall($0.at) }, ["2026-12-16 12:00"])
    }

    func testThePlayRevisionMovesWithEveryChange() async throws {
        let r = try await rig()
        let before = await r.store.snapshot().activityRevision
        try await r.store.logSession(gameId: "g", minutes: 30, at: r.now)
        let logged = await r.store.snapshot().activityRevision
        XCTAssertGreaterThan(logged, before)
        let id = await sessions(r.store)[0].id
        _ = try await r.store.removeSession(id)
        let removed = await r.store.snapshot().activityRevision
        XCTAssertGreaterThan(removed, logged)
    }

    func testTheSameSessionIdIsLoggedOnce() async throws {
        let r = try await rig()
        let id = UUID()
        let first = try await r.store.logSession(gameId: "g", minutes: 30, at: r.now, id: id)
        let again = try await r.store.logSession(gameId: "g", minutes: 30, at: r.now, id: id)
        XCTAssertTrue(first)
        XCTAssertFalse(again)
        _ = try await r.store.removeSession(id)
        let afterRemoval = try await r.store.logSession(gameId: "g", minutes: 30, at: r.now, id: id)
        XCTAssertFalse(afterRemoval, "a replay never brings a removed session back")
        let left = await sessions(r.store)
        XCTAssertTrue(left.isEmpty)
    }

    // MARK: Removing and changing

    func testRemovingOneOfTwoIdenticalSessionsLeavesTheOther() async throws {
        let r = try await rig()
        try await r.store.logSession(gameId: "g", minutes: 60, at: at(2026, 12, 18, 12))
        try await r.store.logSession(gameId: "g", minutes: 60, at: at(2026, 12, 18, 12))
        try await r.store.logSession(gameId: "h", minutes: 15, at: at(2026, 12, 18, 12))
        let two = await sessions(r.store)
        XCTAssertEqual(two.count, 2)
        let removed = try await r.store.removeSession(two[0].id)
        XCTAssertTrue(removed)
        let left = await sessions(r.store)
        XCTAssertEqual(left.map(\.id), [two[1].id])
        let p = GameStats.play(await r.store.allActivity(), now: r.now, calendar: cal)
        XCTAssertEqual(p.totalMinutes, 75)
        XCTAssertEqual(p.sessions, 2)
        XCTAssertEqual(p.perGame.map(\.minutes), [60, 15])
        let again = try await r.store.removeSession(two[0].id)
        XCTAssertFalse(again, "already removed: nothing more is written")
        let lines = try r.log.readAll().events
        XCTAssertEqual(lines.filter { $0.kind == .removed }.count, 1)
        XCTAssertEqual(lines.filter { $0.kind == .played }.count, 3, "the log itself is never rewritten")
    }

    func testOnlyALoggedSessionCanBeRemoved() async throws {
        let r = try await rig()
        let created = try unwrapped(await r.store.allActivity().first { $0.kind == .created })
        for id in [created.id, UUID()] {
            do {
                _ = try await r.store.removeSession(id)
                XCTFail("removed \(id)")
            } catch {}
        }
        XCTAssertTrue(try r.log.readAll().events.allSatisfy { $0.kind != .removed })
    }

    func testChangingASessionKeepsOneSession() async throws {
        let r = try await rig()
        try await r.store.logSession(gameId: "g", minutes: 60, at: at(2026, 12, 18, 12))
        let old = await sessions(r.store)[0]
        try await r.store.replaceSession(old.id, minutes: 90, at: at(2026, 12, 15, 20))
        let now = await sessions(r.store)
        XCTAssertEqual(now.map(\.value), [90])
        XCTAssertEqual(now.map { wall($0.at) }, ["2026-12-15 20:00"])
        XCTAssertNotEqual(now[0].id, old.id)
        for bad in [0, 1441] {
            do {
                try await r.store.replaceSession(now[0].id, minutes: bad, at: r.now)
                XCTFail("\(bad) minutes")
            } catch {}
        }
        do {
            try await r.store.replaceSession(old.id, minutes: 5, at: r.now)
            XCTFail("a removed session cannot be changed")
        } catch {}
        let still = await sessions(r.store)
        XCTAssertEqual(still, now)
    }

    func testEveryReaderOfTheLogSkipsRemovedSessions() async throws {
        let r = try await rig()
        try await r.store.logSession(gameId: "g", minutes: 60, at: r.now)
        let id = await sessions(r.store)[0].id
        _ = try await r.store.removeSession(id)
        let read = try r.log.read().events
        XCTAssertFalse(read.contains { $0.kind == .played || $0.kind == .removed })
        XCTAssertEqual(TodayActivity.recent(read, now: r.now, calendar: cal, days: 7).filter { $0.kind != .created }.count, 0)
        XCTAssertEqual(ActivityStamp.counted(read).count, 2, "the two games added")
        // A restored backup is the same file: the removal comes back with it.
        let restored = ActivityLog(directory: try makeTempDir(self))
        try FileManager.default.createDirectory(at: restored.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: r.log.url, to: restored.url)
        XCTAssertEqual(try restored.read().events, read)
    }

    func testABuildWithoutRemovalsStillReadsEveryLine() throws {
        // The event as older builds declare it: no `removes`.
        struct Older: Decodable {
            let id: UUID
            let section: AppSection
            let kind: ActivityKind
            let itemId: String
            let title: String
            let at: Date
            let value: Decimal?
            let origin: ActivityOrigin?
        }
        let dir = try makeTempDir(self)
        let log = ActivityLog(directory: dir)
        try log.append(ActivityEvent(section: .games, kind: .removed, itemId: "g", title: "Hades", at: at(2026, 12, 19), value: nil, removes: UUID()))
        let line = try Data(contentsOf: log.url).split(separator: 0x0A)[0]
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(Older.self, from: Data(line)).kind.rawValue, "removed")
        // and a line without the key reads as before
        let plain = ActivityEvent(section: .games, kind: .played, itemId: "g", title: "Hades", at: at(2026, 12, 19), value: 5)
        try log.append(plain)
        XCTAssertFalse(String(decoding: try Data(contentsOf: log.url).split(separator: 0x0A)[1], as: UTF8.self).contains("removes"))
        XCTAssertEqual(try log.read().events, [plain])
    }

    // MARK: Activity sync

    func testSyncSendsAPastSessionOnceAndNothingTwice() async throws {
        let r = try await rig(activity: Self.ok)
        try await r.store.logSession(gameId: "g", minutes: 30, at: at(2026, 12, 19, 10))
        try await sync(r)
        XCTAssertEqual(activityRequests(r).count, 1)
        try await r.store.logSession(gameId: "g", minutes: 120, at: at(2019, 3, 2, 21)) // older than everything sent
        try await sync(r)
        try await sync(r)
        let posts = activityRequests(r)
        XCTAssertEqual(posts.count, 2)
        let second = body(posts[1])
        XCTAssertTrue(second.contains(#""value":120"#), second)
        XCTAssertTrue(second.contains("\(Int64(at(2019, 3, 2, 21).timeIntervalSince1970 * 1000))"), second)
        XCTAssertFalse(second.contains(#""value":30"#), second)
        XCTAssertFalse(second.contains(#""kind":"created""#), second)
    }

    func testSyncDeletesARemovedSessionOnTheServer() async throws {
        let r = try await rig(activity: Self.ok)
        try await r.store.logSession(gameId: "g", minutes: 30, at: at(2026, 12, 19, 10))
        try await sync(r)
        let id = await sessions(r.store)[0].id
        _ = try await r.store.removeSession(id)
        try await r.store.logSession(gameId: "g", minutes: 45, at: at(2026, 12, 18, 10))
        try await sync(r)
        try await sync(r)
        let all = activityRequests(r)
        XCTAssertEqual(all.map(\.method), ["POST", "DELETE", "POST"])
        XCTAssertEqual(all[1].url.path, "/api/activity/\(id.uuidString.lowercased())")
        XCTAssertTrue(body(all[2]).contains(#""value":45"#))
        XCTAssertFalse(all.contains { body($0).contains("removed") }, "the server has its own tombstones")
    }

    func testSyncStopsAtAFailedRemovalAndGoesOnLater() async throws {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var on = true
            var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
        }
        let failing = Flag()
        let r = try await rig { req in
            req.method == "DELETE" && failing.value ? MockTransport.json(500, "{}") : MockTransport.json(200, #"{"success":true}"#)
        }
        try await r.store.logSession(gameId: "g", minutes: 30, at: at(2026, 12, 19, 10))
        let id = await sessions(r.store)[0].id
        _ = try await r.store.removeSession(id)
        try await r.store.logSession(gameId: "g", minutes: 45, at: at(2026, 12, 18, 10))
        try await sync(r)
        XCTAssertEqual(activityRequests(r).filter { $0.method == "POST" }.count, 1)
        failing.value = false
        try await sync(r)
        let posts = activityRequests(r).filter { $0.method == "POST" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertFalse(body(posts[1]).contains(#""value":30"#), "what was sent is not sent again")
        XCTAssertTrue(body(posts[1]).contains(#""value":45"#))
    }

    // MARK: The sessions list

    func testMonthsHoldEverySessionAndAddUpToTheTotal() async throws {
        let r = try await rig()
        for i in 0..<75 {
            try await r.store.logSession(gameId: "g", minutes: 10 + i, at: r.now.addingTimeInterval(Double(-i) * 86_400 * 3))
        }
        try await r.store.logSession(gameId: "h", minutes: 500, at: r.now)
        let events = await r.store.activity(for: "g")
        let months = GameStats.sessionMonths(events, calendar: cal)
        let p = GameStats.play(events, now: r.now, calendar: cal)
        XCTAssertEqual(months.flatMap(\.sessions).count, 75)
        XCTAssertEqual(months.flatMap(\.sessions), events.filter { $0.kind == .played })
        XCTAssertEqual(months.map(\.minutes).reduce(0, +), p.totalMinutes)
        XCTAssertEqual(months.map(\.month), months.map(\.month).sorted(by: >))
        XCTAssertEqual(Set(months.map(\.id)).count, months.count)
        XCTAssertEqual(months.first?.sessions.first?.at, r.now)
        XCTAssertTrue(GameStats.sessionMonths([], calendar: cal).isEmpty)
    }

    /// The same lines and figures the Worker's games_play_time is tested with.
    func testSharedFixtureMatchesTheWorker() throws {
        struct Fixture: Decodable {
            struct Expected: Decodable {
                struct Game: Decodable { let id: String; let minutes: Int }
                let totalMinutes, sessions, todayMinutes, weekMinutes, monthMinutes, yearMinutes, currentStreak, longestStreak: Int
                let perGame: [Game]
                let newestFirst: [UUID]
            }
            let now: Date
            let lines: [JSONValue]
            let expected: Expected
        }
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let f = try JSONFileStore.makeDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("worker/test/fixtures/games-activity.json")))
        let log = ActivityLog(directory: try makeTempDir(self))
        try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        let text = try f.lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) + "\n" }.joined()
        try Data(text.utf8).write(to: log.url)
        let events = try log.read().events
        let p = GameStats.play(events, now: f.now, calendar: cal)
        let x = f.expected
        XCTAssertEqual([p.totalMinutes, p.sessions, p.todayMinutes, p.weekMinutes, p.monthMinutes, p.yearMinutes, p.currentStreak, p.longestStreak],
                       [x.totalMinutes, x.sessions, x.todayMinutes, x.weekMinutes, x.monthMinutes, x.yearMinutes, x.currentStreak, x.longestStreak])
        XCTAssertEqual(p.perGame.map(\.itemId), x.perGame.map(\.id))
        XCTAssertEqual(p.perGame.map(\.minutes), x.perGame.map(\.minutes))
        XCTAssertEqual(GameStats.newestFirst(events).filter { $0.kind == .played }.map(\.id), x.newestFirst)
    }
}
