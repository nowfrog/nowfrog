import XCTest
@testable import NowfrogCore

final class BookChangeTests: XCTestCase {
    private typealias F = BookFixtures
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func lib() -> BookLibrary {
        BookLibrary(books: [F.book("a", "A"), F.book("b", "B")],
                    lists: [BookList(id: "l1", name: "One", bookIds: ["a", "b"], created: 1),
                            BookList(id: "l2", name: "Two", bookIds: ["b"], created: 2)])
    }

    func testPayloadRoundTrip() throws {
        let changes: [BookChange] = [
            .createBook(F.book("n", "New")),
            .patchBook(id: "a", fields: ["title": .string("X"), "edition": .null]),
            .deleteBook(id: "a"),
            .uploadCover(bookId: "a", file: "a.jpg"),
            .deleteCover(bookId: "a"),
            .createList(id: "l3", name: "Three"),
            .renameList(id: "l1", name: "Uno"),
            .deleteList(id: "l2"),
            .reorderLists(ids: ["l2", "l1"]),
            .addToList(listId: "l1", bookIds: ["c"]),
            .removeFromList(listId: "l1", bookIds: ["a"]),
            .reorderList(listId: "l1", bookIds: ["b", "a"]),
            .clearLibrary,
            .addEvents([ActivityEvent(section: .books, kind: .bookStarted, itemId: "a", title: "A", at: now, value: nil)]),
        ]
        for c in changes {
            let pending = try c.pendingChange(at: now)
            XCTAssertEqual(pending.service, .bookfrog)
            XCTAssertEqual(pending.kind, c.kind)
            XCTAssertEqual(try BookChange(pending), c)
        }
    }

    func testCreateAppendsOrMerges() {
        var l = lib()
        BookChange.createBook(F.book("n", "New")).apply(to: &l, now: now)
        XCTAssertEqual(l.books.map(\.id), ["a", "b", "n"])
        XCTAssertEqual(l.books[2].added, now)
        var again = F.book("a", "A2")
        again["location"] = .string("Desk")
        BookChange.createBook(again).apply(to: &l, now: now)
        XCTAssertEqual(l.books.count, 3)
        XCTAssertEqual(l.books[0].title, "A2")
        XCTAssertEqual(l.books[0].text("location"), "Desk")
    }

    func testPatchDeleteAndCover() {
        var l = lib()
        l.books[0].cover = "cover_a.jpg"
        BookChange.patchBook(id: "a", fields: ["title": .string("Z")]).apply(to: &l, now: now)
        XCTAssertEqual(l.books[0].title, "Z")
        BookChange.patchBook(id: "missing", fields: ["title": .string("Z")]).apply(to: &l, now: now)
        XCTAssertEqual(l.books.count, 2)
        BookChange.deleteCover(bookId: "a").apply(to: &l, now: now)
        XCTAssertEqual(l.books[0].cover, "")
        BookChange.deleteBook(id: "b").apply(to: &l, now: now)
        XCTAssertEqual(l.books.map(\.id), ["a"])
        XCTAssertEqual(l.lists.map(\.bookIds), [["a"], []])
    }

    func testListOperations() {
        var l = lib()
        BookChange.createList(id: "l3", name: "Three").apply(to: &l, now: now)
        BookChange.createList(id: "l3", name: "Dup").apply(to: &l, now: now)
        XCTAssertEqual(l.lists.map(\.name), ["One", "Two", "Three"])
        XCTAssertEqual(l.lists[2].created, 1_800_000_000_000)
        BookChange.renameList(id: "l1", name: "Uno").apply(to: &l, now: now)
        BookChange.reorderLists(ids: ["l3", "l1"]).apply(to: &l, now: now)
        XCTAssertEqual(l.lists.map(\.id), ["l3", "l1", "l2"])
        XCTAssertEqual(l.lists[1].name, "Uno")
        BookChange.addToList(listId: "l3", bookIds: ["b", "a", "b"]).apply(to: &l, now: now)
        XCTAssertEqual(l.lists[0].bookIds, ["b", "a"])
        BookChange.reorderList(listId: "l3", bookIds: ["a"]).apply(to: &l, now: now)
        XCTAssertEqual(l.lists[0].bookIds, ["a", "b"])
        BookChange.removeFromList(listId: "l3", bookIds: ["a"]).apply(to: &l, now: now)
        XCTAssertEqual(l.lists[0].bookIds, ["b"])
        BookChange.deleteList(id: "l3").apply(to: &l, now: now)
        XCTAssertEqual(l.lists.map(\.id), ["l1", "l2"])
        BookChange.clearLibrary.apply(to: &l, now: now)
        XCTAssertEqual(l.books, [])
        XCTAssertEqual(l.lists.map(\.bookIds), [[], []])
    }
}

final class BookActivityTests: XCTestCase {
    private typealias F = BookFixtures
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testEventsForNewBookStatusAndProgress() {
        let new = F.book("a", "A", pages: 300)
        XCTAssertEqual(BookActivity.events(old: nil, new: new, at: now).map(\.kind), [.bookAdded])

        var reading = new
        reading.status = .reading
        reading.lastReadingPage = 40
        let e = BookActivity.events(old: new, new: reading, at: now)
        XCTAssertEqual(e.map(\.kind), [.bookStarted, .read])
        XCTAssertEqual(e[1].value, 40)
        XCTAssertEqual(e[1].section, .books)
        XCTAssertEqual(e[1].itemId, "a")
        XCTAssertEqual(e[1].title, "A")

        var back = reading
        back.lastReadingPage = 10
        XCTAssertEqual(BookActivity.events(old: reading, new: back, at: now), [])

        var done = reading
        done.status = .read
        XCTAssertEqual(BookActivity.events(old: reading, new: done, at: now).map(\.kind), [.bookFinished])

        var quit = reading
        quit.status = .abandoned
        XCTAssertEqual(BookActivity.events(old: reading, new: quit, at: now).map(\.kind), [.bookAbandoned])
    }

    func testStatusTransitionsStampDates() {
        var b = F.book("a", "A", pages: 300)
        b = BookActivity.withStatus(b, .reading, at: now)
        XCTAssertEqual(b.startedAt, now)
        XCTAssertNil(b.finishedAt)
        let later = now.addingTimeInterval(86_400)
        b = BookActivity.withStatus(b, .read, at: later)
        XCTAssertEqual(b.startedAt, now)
        XCTAssertEqual(b.finishedAt, later)
        XCTAssertEqual(b.lastReadingPage, 300)
        // Starting again (a re-read) keeps the first start and clears the finish.
        b = BookActivity.withStatus(b, .reading, at: later.addingTimeInterval(10))
        XCTAssertEqual(b.startedAt, now)
        XCTAssertNil(b.finishedAt)
        XCTAssertEqual(b.lastReadingPage, 0)
    }

    func testProgressClampsAndMovesStatus() {
        var b = F.book("a", "A", pages: 100)
        b = BookActivity.withProgress(b, page: 30, at: now)
        XCTAssertEqual(b.status, .reading)
        XCTAssertEqual(b.startedAt, now)
        b = BookActivity.withProgress(b, page: 500, at: now)
        XCTAssertEqual(b.lastReadingPage, 100)
        XCTAssertEqual(b.status, .read)
        XCTAssertEqual(b.progress, 1)
        var unknown = F.book("u", "U")
        unknown = BookActivity.withProgress(unknown, page: 500, at: now)
        XCTAssertEqual(unknown.lastReadingPage, 500)
        XCTAssertEqual(unknown.status, .reading)
        XCTAssertNil(unknown.progress)
    }

    func testBackfillUsesDeterministicIdsAndSkipsKnown() {
        var a = F.book("a", "A", added: 1_700_000_000_000)
        a.finishedAt = now
        let b = F.book("b", "B")
        let first = BookActivity.backfill(books: [a, b], existing: [])
        XCTAssertEqual(first.map(\.kind), [.bookAdded, .bookFinished])
        XCTAssertEqual(first[0].at, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(BookActivity.backfill(books: [a, b], existing: first), [])
        XCTAssertEqual(BookActivity.backfill(books: [a], existing: []).map(\.id), first.map(\.id))
    }

    func testMergeServerEventsSkipsDuplicates() {
        let mine = ActivityEvent(section: .books, kind: .bookStarted, itemId: "a", title: "A", at: now, value: nil)
        let echo = mine
        let web = ActivityEvent(section: .books, kind: .bookStarted, itemId: "a", title: "A", at: now.addingTimeInterval(30), value: nil)
        let other = ActivityEvent(section: .books, kind: .bookFinished, itemId: "a", title: "A", at: now.addingTimeInterval(3600), value: nil)
        XCTAssertEqual(BookActivity.newServerEvents([echo, web, other], existing: [mine]), [other])
    }
}

final class BookStatsTests: XCTestCase {
    private typealias F = BookFixtures

    func testReadingStats() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15
        func day(_ d: Int) -> Date { now.addingTimeInterval(Double(-d) * 86_400) }

        var a = F.book("a", "A", authors: ["Eco"], status: .read, pages: 300, rating: 4)
        a.finishedAt = day(1)
        a.genre = "Fiction, Classics"
        var b = F.book("b", "B", authors: ["Eco"], status: .read, pages: 200, rating: 2)
        b.finishedAt = day(400)
        b.genre = "Fiction"
        let c = F.book("c", "C", authors: ["Calvino"], status: .read, pages: 100)
        let d = F.book("d", "D", authors: ["Calvino"], status: .reading, pages: 100)

        let events = [
            ActivityEvent(section: .books, kind: .read, itemId: "d", title: "D", at: day(0), value: 20),
            ActivityEvent(section: .books, kind: .read, itemId: "d", title: "D", at: day(0), value: 5),
            ActivityEvent(section: .books, kind: .read, itemId: "a", title: "A", at: day(1), value: 50),
            ActivityEvent(section: .books, kind: .read, itemId: "a", title: "A", at: day(3), value: 10),
            ActivityEvent(section: .counters, kind: .read, itemId: "x", title: "X", at: day(2), value: 99),
        ]
        let s = BookStats.compute(books: [a, b, c, d], events: events, now: now, calendar: cal)
        XCTAssertEqual(s.finishedByYear[2027], 1)
        XCTAssertEqual(s.finishedByYear[2025], 1)
        XCTAssertEqual(s.undatedFinished, 1)
        XCTAssertEqual(s.finishedThisYear, 1)
        XCTAssertEqual(s.pagesToday, 25)
        XCTAssertEqual(s.pagesLast30Days, 85)
        XCTAssertEqual(s.currentStreak, 2)
        XCTAssertEqual(s.longestStreak, 2)
        XCTAssertEqual(s.pagesByDay.count, 30)
        XCTAssertEqual(s.pagesByDay.last?.pages, 25)
        XCTAssertEqual(s.monthly.count, 12)
        XCTAssertEqual(s.monthly.last?.count, 1)
        XCTAssertEqual(s.monthly[s.monthly.count - 2].count, 0)
        XCTAssertEqual(s.averageRating ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(s.topAuthors.first?.name, "Calvino")
        XCTAssertEqual(s.topAuthors.first?.count, 2)
        XCTAssertEqual(s.topGenres.first?.name, "Fiction")
        XCTAssertEqual(s.topGenres.first?.count, 2)
        XCTAssertEqual(s.pagesRead, 600)
    }
}
