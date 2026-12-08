import XCTest
@testable import NowfrogCore

final class ReminderStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> ReminderStore {
        ReminderStore(directory: dir, now: clock.closure, calendar: cal)
    }

    func testListsAndRemindersLiveInOneFilePerList() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let groceries = try await store.createList(name: "Groceries", colorHex: "#34C759", symbol: "cart")
        let work = try await store.createList(name: "Work", colorHex: "#FF9F0A", symbol: "briefcase")
        let milk = try await store.add(title: "Milk", to: groceries.id)
        let bread = try await store.add(title: " Bread ", to: groceries.id, due: DueDate(date: at(2026, 12, 10, 9), hasTime: true), flagged: true)
        XCTAssertEqual(bread.title, "Bread")
        XCTAssertEqual(bread.order, milk.order + 1)
        XCTAssertEqual(bread.createdAt, at(2026, 12, 9, 10))

        let file = try JSONFileStore.makeDecoder().decode(ReminderListFile.self,
            from: Data(contentsOf: dir.appendingPathComponent("\(groceries.id.uuidString).json")))
        XCTAssertEqual(file.list, groceries)
        XCTAssertEqual(file.reminders.map(\.title), ["Milk", "Bread"])
        let index = try JSONFileStore.makeDecoder().decode(ReminderListsIndex.self,
            from: Data(contentsOf: dir.appendingPathComponent("lists.json")))
        XCTAssertEqual(index.order, [groceries.id, work.id])

        let text = try String(contentsOf: dir.appendingPathComponent("\(groceries.id.uuidString).json"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"hasTime\" : true"), text)

        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report, LoadReport(loaded: 2, skipped: []))
        let snap = await again.snapshot()
        XCTAssertEqual(snap.lists.map(\.name), ["Groceries", "Work"])
        XCTAssertEqual(snap.reminders.map(\.title).sorted(), ["Bread", "Milk"])
    }

    func testAddingToAMissingListFailsAndEmptyTitlesAreRejected() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        do { _ = try await store.add(title: "x", to: UUID()); XCTFail() } catch LifeStoreError.notFound {}
        let l = try await store.createList(name: "L", colorHex: "#000000", symbol: "list.bullet")
        do { _ = try await store.add(title: " ", to: l.id); XCTFail() } catch LifeStoreError.invalid {}
        do { _ = try await store.createList(name: "", colorHex: "#000000", symbol: "x"); XCTFail() } catch LifeStoreError.invalid {}
    }

    func testDefaultListIsCreatedOnce() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        let a = try await store.defaultListID()
        let b = try await store.defaultListID()
        XCTAssertEqual(a, b)
        let lists = await store.snapshot().lists
        XCTAssertEqual(lists.map(\.name), ["Reminders"])
    }

    func testCompletingARepeatingReminderCreatesTheNextOne() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let l = try await store.createList(name: "Home", colorHex: "#000000", symbol: "house")
        var bins = try await store.add(title: "Bins", to: l.id, due: DueDate(date: at(2026, 1, 31, 20), hasTime: true))
        bins.recurrence = RepeatRule(frequency: .everyN(unit: .month, n: 1))
        bins.subtasks = [Subtask(title: "Paper", done: true)]
        try await store.update(bins)
        let saved = await store.reminder(bins.id)
        XCTAssertEqual(saved?.recurrence?.anchor, at(2026, 1, 31, 20), "the anchor is set when the rule is set")

        let next = try await store.setCompleted(bins.id, true)
        XCTAssertEqual(next.map { wall($0.due?.date, cal) }, "2026-02-28 20:00")
        XCTAssertEqual(next?.subtasks.map(\.done), [false])
        XCTAssertNil(next?.completedAt)
        XCTAssertNotEqual(next?.id, bins.id)
        let done = await store.reminder(bins.id)
        XCTAssertEqual(done?.completedAt, at(2026, 12, 9, 10))
        XCTAssertNil(done?.recurrence, "the completed copy no longer repeats")

        // And the one after keeps the 31st.
        let third = try await store.setCompleted(next!.id, true)
        XCTAssertEqual(wall(third?.due?.date, cal), "2026-03-31 20:00")

        let log = try ActivityLog(directory: dir).read()
        XCTAssertEqual(log.events.map(\.kind), [.completed, .completed])
        XCTAssertEqual(log.events.first?.title, "Bins")
        XCTAssertEqual(log.events.first?.section, .reminders)
    }

    func testUncompletingAndNonRepeating() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9, 10)))
        let l = try await store.createList(name: "Home", colorHex: "#000000", symbol: "house")
        let r = try await store.add(title: "Call mum", to: l.id)
        let none = try await store.setCompleted(r.id, true)
        XCTAssertNil(none)
        _ = try await store.setCompleted(r.id, false)
        let back = await store.reminder(r.id)
        XCTAssertNil(back?.completedAt)
        let count = await store.snapshot().reminders.count
        XCTAssertEqual(count, 1)
    }

    func testChangingTheDueDateMovesTheAnchorAndClearingItDropsTheRule() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9, 10)))
        let l = try await store.createList(name: "Home", colorHex: "#000000", symbol: "house")
        var r = try await store.add(title: "Rent", to: l.id, due: DueDate(date: at(2026, 12, 1, 9), hasTime: true))
        r.recurrence = RepeatRule(frequency: .monthly(day: 1))
        try await store.update(r)
        r = await store.reminder(r.id)!
        r.due = DueDate(date: at(2026, 12, 2, 9), hasTime: true)
        try await store.update(r)
        r = await store.reminder(r.id)!
        XCTAssertEqual(r.recurrence?.anchor, at(2026, 12, 2, 9))
        r.due = nil
        try await store.update(r)
        r = await store.reminder(r.id)!
        XCTAssertNil(r.recurrence)
    }

    func testMovingAReminderToAnotherListRewritesBothFiles() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let a = try await store.createList(name: "A", colorHex: "#000000", symbol: "a.circle")
        let b = try await store.createList(name: "B", colorHex: "#000000", symbol: "b.circle")
        _ = try await store.add(title: "stay", to: b.id)
        var r = try await store.add(title: "move me", to: a.id)
        r.listId = b.id
        try await store.update(r)
        let fa = try JSONFileStore.makeDecoder().decode(ReminderListFile.self, from: Data(contentsOf: dir.appendingPathComponent("\(a.id.uuidString).json")))
        let fb = try JSONFileStore.makeDecoder().decode(ReminderListFile.self, from: Data(contentsOf: dir.appendingPathComponent("\(b.id.uuidString).json")))
        XCTAssertEqual(fa.reminders, [])
        XCTAssertEqual(fb.reminders.map(\.title), ["stay", "move me"])
        XCTAssertEqual(fb.reminders.last?.order, 1, "goes to the end of its new list")
    }

    func testDeleteReorderAndDeleteList() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let a = try await store.createList(name: "A", colorHex: "#000000", symbol: "a.circle")
        let b = try await store.createList(name: "B", colorHex: "#000000", symbol: "b.circle")
        let r1 = try await store.add(title: "1", to: a.id)
        let r2 = try await store.add(title: "2", to: a.id)
        let r3 = try await store.add(title: "3", to: a.id)
        try await store.reorder(in: a.id, ids: [r3.id, r1.id, r2.id])
        var titles = await ReminderQueries.inList(a.id, store.snapshot().reminders).map(\.title)
        XCTAssertEqual(titles, ["3", "1", "2"])
        try await store.delete(r1.id)
        titles = await ReminderQueries.inList(a.id, store.snapshot().reminders).map(\.title)
        XCTAssertEqual(titles, ["3", "2"])

        try await store.moveLists([b.id, a.id])
        let again = makeStore(dir, TestClock(Date()))
        var names = await again.snapshot().lists.map(\.name)
        XCTAssertEqual(names, ["B", "A"])

        try await again.deleteList(a.id)
        XCTAssertTrue(fileExists(dir.appendingPathComponent(".trash/\(a.id.uuidString).json")))
        names = await again.snapshot().lists.map(\.name)
        XCTAssertEqual(names, ["B"])
        let remaining = await again.snapshot().reminders
        XCTAssertEqual(remaining, [])
    }

    func testEditingAList() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        var l = try await store.createList(name: "A", colorHex: "#000000", symbol: "a.circle")
        l.name = "Errands"
        l.colorHex = "#FF453A"
        l.symbol = "bag"
        try await store.updateList(l)
        let got = await store.snapshot().lists.first
        XCTAssertEqual(got?.name, "Errands")
        XCTAssertEqual(got?.colorHex, "#FF453A")
        XCTAssertEqual(got?.symbol, "bag")
    }

    func testUnreadableFilesAreSkippedAndKept() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(Date()))
        let a = try await store.createList(name: "A", colorHex: "#000000", symbol: "a.circle")
        try Data("[1,2".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data("{oops".utf8).write(to: dir.appendingPathComponent("lists.json"))

        let again = makeStore(dir, TestClock(Date()))
        let report = await again.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped.map(\.name).sorted(), ["broken.json", "lists.json"])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("broken.json")))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("lists.json.corrupt-") }, "\(names)")
        let lists = await again.snapshot().lists
        XCTAssertEqual(lists.map(\.id), [a.id])
    }

    func testHandWrittenListFileTakesItsListId() async throws {
        let dir = try makeTempDir(self)
        let json = #"""
        { "list": { "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "name": "Mine" },
          "reminders": [ { "id": "7F9619FF-8B86-D011-B42D-00C04FC964FF", "title": "Hand made" } ] }
        """#
        try Data(json.utf8).write(to: dir.appendingPathComponent("mine.json"))
        let store = makeStore(dir, TestClock(Date()))
        let snap = await store.snapshot()
        XCTAssertEqual(snap.lists.first?.name, "Mine")
        XCTAssertEqual(snap.reminders.first?.listId, snap.lists.first?.id)
        XCTAssertEqual(snap.reminders.first?.priority, ReminderPriority.none)
    }

    func testChangesStream() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        var it = await store.changes().makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.lists.count, 0)
        _ = try await store.createList(name: "A", colorHex: "#000000", symbol: "a.circle")
        let second = await it.next()
        XCTAssertEqual(second?.lists.count, 1)
    }
}
