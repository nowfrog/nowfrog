import XCTest
@testable import NowfrogCore

final class RecurrenceTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    /// Follows the rule `count` times from `start` and renders each occurrence.
    private func chain(_ start: Date, _ freq: RepeatFrequency, hasTime: Bool = true, anchored: Bool = true,
                       end: Date? = nil, count: Int, cal: Calendar? = nil) -> [String] {
        let cal = cal ?? rome
        let rule = RepeatRule(frequency: freq, end: end, anchor: anchored ? start : nil)
        var due = DueDate(date: start, hasTime: hasTime)
        var out: [String] = []
        for _ in 0..<count {
            guard let next = Recurrence.nextOccurrence(after: due, rule: rule, calendar: cal) else {
                out.append("end")
                break
            }
            XCTAssertEqual(next.hasTime, hasTime)
            out.append(wall(next.date, cal))
            due = next
        }
        return out
    }

    func testDailyKeepsTheWallClockAcrossDST() {
        XCTAssertEqual(chain(at(2026, 3, 27, 9), .daily, count: 4),
                       ["2026-03-28 09:00", "2026-03-29 09:00", "2026-03-30 09:00", "2026-03-31 09:00"])
        XCTAssertEqual(chain(at(2026, 10, 24, 9), .daily, count: 2), ["2026-10-25 09:00", "2026-10-26 09:00"])
        let ny = calendar("America/New_York")
        XCTAssertEqual(chain(at(2026, 3, 7, 7, 15, ny), .daily, count: 2, cal: ny), ["2026-03-08 07:15", "2026-03-09 07:15"])
    }

    func testATimeSkippedByDSTMovesForwardThatDayOnly() {
        // 02:30 does not exist in Rome on 29 March 2026.
        let got = chain(at(2026, 3, 28, 2, 30), .daily, count: 2)
        XCTAssertEqual(got[0], "2026-03-29 03:30")
        XCTAssertEqual(got[1], "2026-03-30 02:30", "the anchor keeps the original time")
    }

    func testAllDayDueDatesStayAtTheStartOfTheDay() {
        let start = rome.startOfDay(for: at(2026, 3, 28))
        XCTAssertEqual(chain(start, .daily, hasTime: false, count: 2), ["2026-03-29 00:00", "2026-03-30 00:00"])
    }

    func testWeeklyOnASetOfWeekdays() {
        // 1 = Sunday … 7 = Saturday; Monday 7 December 2026.
        XCTAssertEqual(chain(at(2026, 12, 7, 8), .weekly(weekdays: [2, 4, 6]), count: 4),
                       ["2026-12-09 08:00", "2026-12-11 08:00", "2026-12-14 08:00", "2026-12-16 08:00"])
        // Starting on a day outside the set goes to the next day in it.
        XCTAssertEqual(chain(at(2026, 12, 8, 8), .weekly(weekdays: [2]), count: 1), ["2026-12-14 08:00"])
        // Sunday only, across the year end.
        XCTAssertEqual(chain(at(2026, 12, 27, 18), .weekly(weekdays: [1]), count: 2), ["2027-01-03 18:00", "2027-01-10 18:00"])
    }

    func testWeeklyWithoutWeekdaysRepeatsTheAnchorsWeekday() {
        XCTAssertEqual(chain(at(2026, 12, 8, 8), .weekly(weekdays: []), count: 2), ["2026-12-15 08:00", "2026-12-22 08:00"])
        XCTAssertEqual(chain(at(2026, 12, 8, 8), .weekly(weekdays: [0, 9]), count: 1), ["2026-12-15 08:00"])
    }

    func testMonthlyOnADayClampsToShortMonths() {
        XCTAssertEqual(chain(at(2026, 1, 31, 9), .monthly(day: 31), count: 4),
                       ["2026-02-28 09:00", "2026-03-31 09:00", "2026-04-30 09:00", "2026-05-31 09:00"])
        XCTAssertEqual(chain(at(2028, 1, 31, 9), .monthly(day: 31), count: 1), ["2028-02-29 09:00"])
        XCTAssertEqual(chain(at(2026, 12, 31, 9), .monthly(day: 31), count: 1), ["2027-01-31 09:00"])
    }

    func testMonthlyCanFallLaterInTheSameMonth() {
        XCTAssertEqual(chain(at(2026, 1, 10, 9), .monthly(day: 15), count: 2), ["2026-01-15 09:00", "2026-02-15 09:00"])
        XCTAssertEqual(chain(at(2026, 1, 20, 9), .monthly(day: 15), count: 1), ["2026-02-15 09:00"])
        // Out-of-range days are clamped to 1…31.
        XCTAssertEqual(chain(at(2026, 1, 20, 9), .monthly(day: 40), count: 1), ["2026-01-31 09:00"])
        XCTAssertEqual(chain(at(2026, 1, 20, 9), .monthly(day: 0), count: 1), ["2026-02-01 09:00"])
    }

    func testYearlyFromFebruary29() {
        XCTAssertEqual(chain(at(2028, 2, 29, 10), .yearly, count: 4),
                       ["2029-02-28 10:00", "2030-02-28 10:00", "2031-02-28 10:00", "2032-02-29 10:00"])
        // Without an anchor the 28th is all we know.
        XCTAssertEqual(chain(at(2029, 2, 28, 10), .yearly, anchored: false, count: 1), ["2030-02-28 10:00"])
    }

    func testEveryNMonthsKeepsTheAnchorDay() {
        XCTAssertEqual(chain(at(2026, 1, 31, 9), .everyN(unit: .month, n: 1), count: 4),
                       ["2026-02-28 09:00", "2026-03-31 09:00", "2026-04-30 09:00", "2026-05-31 09:00"])
        XCTAssertEqual(chain(at(2026, 11, 30, 9), .everyN(unit: .month, n: 3), count: 3),
                       ["2027-02-28 09:00", "2027-05-30 09:00", "2027-08-30 09:00"])
    }

    func testEveryNDaysWeeksAndYears() {
        XCTAssertEqual(chain(at(2026, 12, 30, 9), .everyN(unit: .day, n: 3), count: 2), ["2027-01-02 09:00", "2027-01-05 09:00"])
        XCTAssertEqual(chain(at(2026, 3, 22, 9), .everyN(unit: .week, n: 2), count: 2), ["2026-04-05 09:00", "2026-04-19 09:00"])
        XCTAssertEqual(chain(at(2028, 2, 29, 9), .everyN(unit: .year, n: 2), count: 2), ["2030-02-28 09:00", "2032-02-29 09:00"])
    }

    func testNonPositiveIntervalsActLikeOne() {
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .day, n: 0), count: 1), ["2026-12-09 09:00"])
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .month, n: -4), count: 1), ["2027-01-08 09:00"])
    }

    func testAbsurdIntervalsEndInsteadOfTrapping() {
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .week, n: .max), count: 1), ["end"])
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .month, n: .max), count: 1), ["end"])
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .year, n: .max), count: 1), ["end"])
        XCTAssertEqual(chain(at(2026, 12, 8, 9), .everyN(unit: .day, n: .max), count: 1), ["end"])
    }

    func testTheEndDateIsInclusiveOfItsDay() {
        let end = at(2026, 12, 10, 0, 0)
        XCTAssertEqual(chain(at(2026, 12, 8, 21), .daily, end: end, count: 4), ["2026-12-09 21:00", "2026-12-10 21:00", "end"])
        XCTAssertEqual(chain(at(2026, 12, 10, 9), .daily, end: end, count: 1), ["end"])
    }

    func testDueBeforeTheAnchorStillMovesForward() {
        let rule = RepeatRule(frequency: .everyN(unit: .month, n: 1), end: nil, anchor: at(2027, 5, 15, 9))
        let next = Recurrence.nextOccurrence(after: DueDate(date: at(2026, 12, 20, 9), hasTime: true), rule: rule, calendar: rome)
        XCTAssertEqual(wall(next?.date, rome), "2027-01-15 09:00")
    }

    func testRepeatRulesAreReadableJSON() throws {
        let rule = RepeatRule(frequency: .weekly(weekdays: [2, 4]), end: nil, anchor: nil)
        let text = String(decoding: try JSONFileStore.makeEncoder().encode(rule), as: UTF8.self)
        XCTAssertTrue(text.contains("\"weekly\""), text)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(RepeatRule.self, from: Data(text.utf8)), rule)
        let every = RepeatRule(frequency: .everyN(unit: .month, n: 2), end: at(2027, 1, 1), anchor: at(2026, 1, 31))
        let data = try JSONFileStore.makeEncoder().encode(every)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(RepeatRule.self, from: data), every)
    }
}
