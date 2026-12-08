import XCTest
@testable import NowfrogCore

final class CounterStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> CounterStore {
        CounterStore(directory: dir, now: clock.closure, calendar: cal)
    }

    func testCreateWritesAReadableFileAndReloads() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let c = try await store.create(name: "  Coffee ", symbol: "cup.and.saucer", colorHex: "#8E5CF0", dailyGoal: 2)
        XCTAssertEqual(c.name, "Coffee")
        let url = dir.appendingPathComponent("\(c.id.uuidString).json")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\n  \"colorHex\" : \"#8E5CF0\""), text)
        XCTAssertTrue(text.contains("\"createdAt\" : \"2026-12-09T09:00:00Z\""), text)

        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report, LoadReport(loaded: 1, skipped: []))
        let all = await again.all()
        XCTAssertEqual(all, [c])
    }

    func testEmptyNameIsRejected() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        do {
            _ = try await store.create(name: "  ", symbol: "star", colorHex: "#000000", dailyGoal: nil)
            XCTFail("expected an error")
        } catch LifeStoreError.invalid {}
    }

    func testAddRecordsEventsAndActivity() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let c = try await store.create(name: "Coffee", symbol: "cup.and.saucer", colorHex: "#8E5CF0", dailyGoal: nil)
        try await store.add(1, to: c.id)
        clock.now = at(2026, 12, 9, 11)
        let after = try await store.add(5, to: c.id)
        XCTAssertEqual(after.events, [CounterEvent(at: at(2026, 12, 9, 10), delta: 1), CounterEvent(at: at(2026, 12, 9, 11), delta: 5)])
        do {
            _ = try await store.add(0, to: c.id)
            XCTFail("zero is not a change")
        } catch LifeStoreError.invalid {}

        let log = try ActivityLog(directory: dir).read()
        XCTAssertEqual(log.events.map(\.kind), [.counted, .counted])
        XCTAssertEqual(log.events.map(\.value), [1, 5])
        XCTAssertEqual(log.events.map(\.itemId), [c.id.uuidString, c.id.uuidString])
        XCTAssertEqual(log.events.map(\.title), ["Coffee", "Coffee"])
        XCTAssertEqual(log.events.map(\.section), [.counters, .counters])

        let reloaded = makeStore(dir, clock)
        let one = await reloaded.counter(c.id)
        XCTAssertEqual(one?.events.count, 2)
    }

    func testUndoRemovesOnlyTodaysLastEvent() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 8, 22))
        let store = makeStore(dir, clock)
        let c = try await store.create(name: "Water", symbol: "drop", colorHex: "#3D7BFF", dailyGoal: nil)
        try await store.add(1, to: c.id)
        clock.now = at(2026, 12, 9, 8)
        var undone = try await store.undoLast(c.id)
        XCTAssertFalse(undone, "yesterday's tap is history")
        try await store.add(3, to: c.id)
        try await store.add(1, to: c.id)
        undone = try await store.undoLast(c.id)
        XCTAssertTrue(undone)
        let now = await store.counter(c.id)
        XCTAssertEqual(now?.events.map(\.delta), [1, 3])
        let log = try ActivityLog(directory: dir).read()
        XCTAssertEqual(log.events.last?.value, -1)
    }

    func testEditArchiveAndDeleteToTrash() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let c = try await store.create(name: "Pushups", symbol: "figure.strengthtraining.traditional", colorHex: "#34C759", dailyGoal: nil)
        try await store.edit(c.id, name: "Push-ups", symbol: "flame", colorHex: "#FF453A", dailyGoal: 50)
        try await store.setArchived(c.id, true)
        var got = await store.counter(c.id)
        XCTAssertEqual(got?.name, "Push-ups")
        XCTAssertEqual(got?.symbol, "flame")
        XCTAssertEqual(got?.colorHex, "#FF453A")
        XCTAssertEqual(got?.dailyGoal, 50)
        XCTAssertEqual(got?.archived, true)

        try await store.delete(c.id)
        got = await store.counter(c.id)
        XCTAssertNil(got)
        XCTAssertFalse(fileExists(dir.appendingPathComponent("\(c.id.uuidString).json")))
        XCTAssertTrue(fileExists(dir.appendingPathComponent(".trash/\(c.id.uuidString).json")))

        let reloaded = makeStore(dir, TestClock(Date()))
        let all = await reloaded.all()
        XCTAssertEqual(all, [])
        do {
            try await store.delete(c.id)
            XCTFail("already gone")
        } catch LifeStoreError.notFound {}
    }

    func testTrashNeverOverwrites() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let c = try await store.create(name: "A", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        let trash = dir.appendingPathComponent(".trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data("older".utf8).write(to: trash.appendingPathComponent("\(c.id.uuidString).json"))
        try await store.delete(c.id)
        let names = try FileManager.default.contentsOfDirectory(atPath: trash.path)
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(try String(contentsOf: trash.appendingPathComponent("\(c.id.uuidString).json"), encoding: .utf8), "older")
    }

    func testCorruptAndForeignFilesAreSkippedReportedAndKept() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let c = try await store.create(name: "Good", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        try Data("{ broken".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data("notes".utf8).write(to: dir.appendingPathComponent("readme.txt"))
        // A duplicate of an existing id is skipped too.
        try FileManager.default.copyItem(at: dir.appendingPathComponent("\(c.id.uuidString).json"),
                                         to: dir.appendingPathComponent("copy.json"))

        let again = makeStore(dir, TestClock(Date()))
        let report = await again.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped.map(\.name).sorted(), ["broken.json", "copy.json"])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("broken.json")))
        let all = await again.all()
        XCTAssertEqual(all.map(\.name), ["Good"])
    }

    func testHandWrittenMinimalFileLoadsWithDefaults() async throws {
        let dir = try makeTempDir(self)
        let json = #"{ "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "name": "Hand made", "events": [ { "at": "2026-12-09T08:00:00Z", "delta": 2 } ] }"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("mine.json"))
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let c = await store.all().first
        XCTAssertEqual(c?.name, "Hand made")
        XCTAssertEqual(c?.archived, false)
        XCTAssertNil(c?.dailyGoal)
        XCTAssertEqual(c?.events.first?.delta, 2)
        XCTAssertEqual(c?.createdAt, ISO8601DateFormatter().date(from: "2026-12-09T08:00:00Z"), "defaults to the first event")
        // Saving keeps the file it came from.
        try await store.add(1, to: c!.id)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(names, ["mine.json"])
    }

    func testChangesStreamSendsSnapshots() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let stream = await store.changes()
        var it = stream.makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.count, 0)
        let c = try await store.create(name: "A", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        let second = await it.next()
        XCTAssertEqual(second?.map(\.id), [c.id])
        try await store.add(1, to: c.id)
        let third = await it.next()
        XCTAssertEqual(third?.first?.events.count, 1)
    }

    func testCountersAreOrderedByCreationThenName() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        _ = try await store.create(name: "B", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        _ = try await store.create(name: "A", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        clock.now = at(2026, 12, 9, 9)
        _ = try await store.create(name: "Z", symbol: "star", colorHex: "#000000", dailyGoal: nil)
        let names = await store.all().map(\.name)
        XCTAssertEqual(names, ["Z", "A", "B"])
    }
}
