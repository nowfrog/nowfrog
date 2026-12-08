import XCTest
@testable import NowfrogCore

final class LifeGridTests: XCTestCase {
    let rome = RomeTime()

    func grid(_ birth: Date, _ now: Date, years: Double = 80.3, unit: LifeGrid.Unit = .weeks) -> LifeGrid {
        LifeGrid(birth: birth, now: now, calendar: rome.calendar, expectedYears: years, unit: unit)
    }

    func testWeeksGridShape() {
        let g = grid(rome.date(2000, 1, 1), rome.date(2026, 1, 15, 9))
        XCTAssertEqual(g.columns, 52)
        XCTAssertEqual(g.rows, 81)
        XCTAssertEqual(g.cellCount, 81 * 52)
        XCTAssertEqual(g.currentRow, 26)
        XCTAssertEqual(g.currentColumn, 2)
        XCTAssertEqual(g.currentIndex, 26 * 52 + 2)
        XCTAssertEqual(g.pastCount, 26 * 52 + 2)
    }

    func testCellStates() {
        let g = grid(rome.date(2000, 1, 1), rome.date(2026, 1, 15, 9))
        XCTAssertEqual(g.state(row: 0, column: 0), .past)
        XCTAssertEqual(g.state(row: 25, column: 51), .past)
        XCTAssertEqual(g.state(row: 26, column: 1), .past)
        XCTAssertEqual(g.state(row: 26, column: 2), .current)
        XCTAssertEqual(g.state(row: 26, column: 3), .future)
        XCTAssertEqual(g.state(row: 80, column: 51), .future)
        XCTAssertEqual(g.state(index: 26 * 52 + 2), .current)
    }

    func testBirthWeekIsCurrentAtBirth() {
        let birth = rome.date(2026, 6, 1, 15)
        let g = grid(birth, birth)
        XCTAssertEqual(g.currentIndex, 0)
        XCTAssertEqual(g.state(row: 0, column: 0), .current)
        XCTAssertEqual(g.pastCount, 0)
    }

    func testLastDaysOfAYearStayInColumn51() {
        // A year is 52 weeks and 1–2 days: those days belong to the last square of the row.
        let g = grid(rome.date(2000, 1, 1), rome.date(2026, 12, 31, 12))
        XCTAssertEqual(g.currentRow, 26)
        XCTAssertEqual(g.currentColumn, 51)
        let next = grid(rome.date(2000, 1, 1), rome.date(2027, 1, 1, 0, 0, 1))
        XCTAssertEqual(next.currentRow, 27)
        XCTAssertEqual(next.currentColumn, 0)
    }

    func testColumnsCountCalendarDaysAcrossDST() {
        // 23 March → 30 March 2026 is 7 calendar days even with the 23-hour day in between.
        let g = grid(rome.date(1990, 3, 23, 12), rome.date(2026, 3, 30, 12))
        XCTAssertEqual(g.currentRow, 36)
        XCTAssertEqual(g.currentColumn, 1)
    }

    func testMonthsGrid() {
        let g = grid(rome.date(1990, 5, 10, 8, 30), rome.date(2026, 12, 8, 10, 45), years: 80.3, unit: .months)
        XCTAssertEqual(g.columns, 12)
        XCTAssertEqual(g.rows, 81)
        XCTAssertEqual(g.currentRow, 36)
        XCTAssertEqual(g.currentColumn, 6)
        XCTAssertEqual(g.state(row: 36, column: 5), .past)
        XCTAssertEqual(g.state(row: 36, column: 6), .current)
        XCTAssertEqual(g.state(row: 36, column: 7), .future)
    }

    func testRowsGrowWhenOlderThanEstimate() {
        let g = grid(rome.date(1900, 1, 1), rome.date(2026, 1, 15), years: 110)
        XCTAssertEqual(g.currentRow, 126)
        XCTAssertEqual(g.rows, 127)
        XCTAssertEqual(g.state(row: 126, column: 2), .current)
    }

    func testRowForYearOfAge() {
        let g = grid(rome.date(1990, 5, 10, 8, 30), rome.date(2026, 12, 8))
        let info = g.rowInfo(36)
        XCTAssertEqual(info.age, 36)
        XCTAssertEqual(info.start, rome.date(2026, 5, 10, 8, 30))
        XCTAssertEqual(info.calendarYears, 2026...2027)
        XCTAssertEqual(g.rowInfo(0).calendarYears, 1990...1991)
    }

    func testRowForNewYearBirthStaysInOneCalendarYear() {
        let g = grid(rome.date(2000, 1, 1), rome.date(2026, 1, 15))
        XCTAssertEqual(g.rowInfo(26).calendarYears, 2026...2026)
    }
}
