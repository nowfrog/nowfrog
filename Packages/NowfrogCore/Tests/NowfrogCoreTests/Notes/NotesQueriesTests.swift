import XCTest
@testable import NowfrogCore

final class NotesQueriesTests: XCTestCase {
    let cal = calendar()

    private func note(_ title: String, folder: String? = nil, modified: Date, created: Date? = nil, pinned: Bool = false,
                      locked: Bool = false, deleted: Date? = nil) -> Note {
        Note(id: UUID(), title: title, preview: "", folder: folder, createdAt: created ?? modified, modifiedAt: modified,
             pinned: pinned, locked: locked, deletedAt: deleted, fileBase: title, attachmentCount: 0, hasChecklist: false)
    }

    func testScopesAndCounts() {
        let now = at(2026, 12, 10, 12)
        let a = note("A", modified: now)
        let b = note("B", folder: "Work", modified: now)
        let c = note("C", folder: "Work", modified: now)
        let d = note("D", modified: now, deleted: now)
        let snap = NotesSnapshot(notes: [a, b, c], deleted: [d], folders: ["Home", "Work"], texts: [:])
        XCTAssertEqual(NotesQueries.notes(in: .all, snap).map(\.title), ["A", "B", "C"])
        XCTAssertEqual(NotesQueries.notes(in: .unfiled, snap).map(\.title), ["A"])
        XCTAssertEqual(NotesQueries.notes(in: .folder("Work"), snap).map(\.title), ["B", "C"])
        XCTAssertEqual(NotesQueries.notes(in: .deleted, snap).map(\.title), ["D"])
        let counts = NotesQueries.counts(snap)
        XCTAssertEqual(counts.all, 3)
        XCTAssertEqual(counts.unfiled, 1)
        XCTAssertEqual(counts.folders, ["Home": 0, "Work": 2])
        XCTAssertEqual(counts.deleted, 1)
    }

    func testGroupsPinnedFirstThenByDate() {
        let now = at(2026, 12, 10, 12)
        let notes = [
            note("today", modified: at(2026, 12, 10, 9)),
            note("yesterday", modified: at(2026, 12, 9, 20)),
            note("week", modified: at(2026, 12, 5, 9)),
            note("month", modified: at(2026, 11, 20, 9)),
            note("november", modified: at(2026, 11, 2, 9)),
            note("old", modified: at(2025, 11, 2, 9)),
            note("pin", modified: at(2025, 1, 1, 9), pinned: true),
        ]
        let groups = NotesQueries.groups(notes, sort: .modified, groupByDate: true, now: now, calendar: cal)
        XCTAssertEqual(groups.map(\.title), ["Pinned", "Today", "Yesterday", "Previous 7 Days", "Previous 30 Days", "November", "November 2025"])
        XCTAssertEqual(groups.map { $0.notes.map(\.title) }, [["pin"], ["today"], ["yesterday"], ["week"], ["month"], ["november"], ["old"]])

        let flat = NotesQueries.groups(notes, sort: .title, groupByDate: true, now: now, calendar: cal)
        XCTAssertEqual(flat.map(\.title), ["Pinned", "Notes"])
        XCTAssertEqual(flat[1].notes.map(\.title), ["month", "november", "old", "today", "week", "yesterday"])

        let ungrouped = NotesQueries.groups(notes.filter { !$0.pinned }, sort: .modified, groupByDate: false, now: now, calendar: cal)
        XCTAssertEqual(ungrouped.map(\.title), ["Notes"])
        XCTAssertEqual(ungrouped[0].notes.first?.title, "today")
    }

    func testSortByCreated() {
        let x = note("x", modified: at(2026, 12, 10), created: at(2026, 1, 1))
        let y = note("y", modified: at(2026, 12, 1), created: at(2026, 6, 1))
        XCTAssertEqual(NotesQueries.sorted([x, y], by: .created).map(\.title), ["y", "x"])
        XCTAssertEqual(NotesQueries.sorted([x, y], by: .modified).map(\.title), ["x", "y"])
    }

    func testSearchMatchesTitlesAndBodiesButOnlyTitlesOfLockedNotes() {
        let now = at(2026, 12, 10)
        let a = note("Caffè list", modified: now)
        let b = note("Other", modified: now)
        let s = note("Private plan", modified: now, locked: true)
        let texts = [a.id: "Caffè list\nbeans", b.id: "Other\nmore beans and milk"]
        XCTAssertEqual(NotesQueries.search([a, b, s], texts: texts, query: "caffe").map(\.title), ["Caffè list"])
        XCTAssertEqual(NotesQueries.search([a, b, s], texts: texts, query: "beans milk").map(\.title), ["Other"])
        XCTAssertEqual(NotesQueries.search([a, b, s], texts: texts, query: "private").map(\.title), ["Private plan"])
        XCTAssertEqual(NotesQueries.search([a, b, s], texts: texts, query: "  ").count, 3)
    }

    func testTodayRowsHideLockedContent() {
        let now = at(2026, 12, 10)
        var a = note("Recent", modified: now)
        a.preview = "line two"
        let s = note("Secret", modified: now.addingTimeInterval(10), locked: true)
        let p = note("Pinned one", modified: at(2026, 1, 1), pinned: true)
        let snap = NotesSnapshot(notes: [s, a, p], deleted: [], folders: [], texts: [:])
        let rows = NotesToday.rows(snap, limit: 3)
        XCTAssertEqual(rows.map(\.title), ["Pinned one", "Locked note", "Recent"])
        XCTAssertEqual(rows[1].preview, "")
        XCTAssertEqual(rows[2].preview, "line two")
        XCTAssertEqual(rows[1].route, .note(s.id))
        XCTAssertEqual(NotesToday.rows(snap, limit: 1).count, 1)
    }
}
