import XCTest
@testable import NowfrogCore

/// Gregorian calendar in Europe/Rome and a date builder in that zone (wall-clock time).
struct RomeTime {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }()

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }
}

final class LifeClockTests: XCTestCase {
    let rome = RomeTime()
    let week: TimeInterval = 7 * 24 * 3600

    func clock(_ birth: Date, years: Double = 80) -> LifeClock {
        LifeClock(birth: birth, calendar: rome.calendar, expectedYears: years)
    }

    func testExactAge() {
        let c = clock(rome.date(1990, 5, 10, 8, 30))
        let age = c.age(at: rome.date(2026, 12, 8, 10, 45, 30))
        XCTAssertEqual(age, LifeClock.Age(years: 36, months: 6, days: 28, hours: 2, minutes: 15, seconds: 30))
    }

    func testAgeAcrossSpringForwardIsCalendarCorrect() {
        // 29 March 2026: clocks go from 02:00 to 03:00 in Rome, so the day lasts 23 hours.
        let c = clock(rome.date(2026, 3, 28, 12))
        let now = rome.date(2026, 3, 29, 12)
        XCTAssertEqual(c.age(at: now), LifeClock.Age(years: 0, months: 0, days: 1, hours: 0, minutes: 0, seconds: 0))
        XCTAssertEqual(c.totalDays(at: now), 1)
        XCTAssertEqual(c.totalHours(at: now), 23)
        XCTAssertEqual(c.totalSeconds(at: now), 23 * 3600)
    }

    func testAgeAcrossFallBackIsCalendarCorrect() {
        // 25 October 2026: clocks go from 03:00 back to 02:00, the day lasts 25 hours.
        let c = clock(rome.date(2026, 10, 24, 12))
        let now = rome.date(2026, 10, 25, 12)
        XCTAssertEqual(c.age(at: now), LifeClock.Age(years: 0, months: 0, days: 1, hours: 0, minutes: 0, seconds: 0))
        XCTAssertEqual(c.totalHours(at: now), 25)
    }

    func testBeforeBirthIsZero() {
        let birth = rome.date(2026, 5, 1)
        let c = clock(birth)
        let before = birth.addingTimeInterval(-3600)
        XCTAssertEqual(c.age(at: before), LifeClock.Age(years: 0, months: 0, days: 0, hours: 0, minutes: 0, seconds: 0))
        XCTAssertEqual(c.totalSeconds(at: before), 0)
        XCTAssertEqual(c.weeksLived(at: before), 0)
        XCTAssertEqual(c.fractionLived(at: before), 0)
    }

    func testWeeksAreSevenTimesTwentyFourHoursFromBirth() {
        let birth = rome.date(2026, 1, 1)
        let c = clock(birth)
        XCTAssertEqual(c.weeksLived(at: birth), 0)
        XCTAssertEqual(c.currentWeekIndex(at: birth), 0)
        XCTAssertEqual(c.weeksLived(at: birth.addingTimeInterval(week - 1)), 0)
        XCTAssertEqual(c.weeksLived(at: birth.addingTimeInterval(week)), 1)
        XCTAssertEqual(c.currentWeekIndex(at: birth.addingTimeInterval(10 * week + 5)), 10)
    }

    func testWeekAcrossDSTIsElapsedTimeNotWallClock() {
        // Same wall-clock time one calendar week later is only 167 hours after the spring-forward night.
        let c = clock(rome.date(2026, 3, 23, 12))
        XCTAssertEqual(c.weeksLived(at: rome.date(2026, 3, 30, 12)), 0)
        XCTAssertEqual(c.weeksLived(at: rome.date(2026, 3, 30, 13)), 1)
    }

    func testExpectedTotalsAndFraction() {
        let birth = rome.date(1990, 1, 1)
        let c = clock(birth, years: 80)
        XCTAssertEqual(c.expectedTotalWeeks, 4174) // 80 × 365.2425 / 7 = 4174.2
        XCTAssertEqual(c.expectedTotalMonths, 960)
        let half = birth.addingTimeInterval(40 * LifeClock.secondsPerYear)
        XCTAssertEqual(c.fractionLived(at: half), 0.5, accuracy: 1e-12)
        XCTAssertEqual(c.remaining(at: half), 40 * LifeClock.secondsPerYear, accuracy: 1e-6)
        XCTAssertEqual(c.expectedEnd, birth.addingTimeInterval(80 * LifeClock.secondsPerYear))
        let after = birth.addingTimeInterval(81 * LifeClock.secondsPerYear)
        XCTAssertEqual(c.fractionLived(at: after), 1)
        XCTAssertEqual(c.remaining(at: after), 0)
        XCTAssertEqual(c.weeksLeft(at: after), 0)
    }

    func testWeeksLeft() {
        let birth = rome.date(1990, 1, 1)
        let c = clock(birth, years: 80)
        let now = birth.addingTimeInterval(2103 * week + 3600)
        XCTAssertEqual(c.weeksLived(at: now), 2103)
        XCTAssertEqual(c.weeksLeft(at: now), 4174 - 2103)
    }

    func testNextBirthday() {
        let c = clock(rome.date(1990, 5, 10, 8, 30))
        let b = c.nextBirthday(at: rome.date(2026, 12, 8, 10))
        XCTAssertEqual(b, LifeClock.Birthday(date: rome.date(2027, 5, 10, 8, 30), age: 37, daysUntil: 153))
    }

    func testBirthdayTodayCountsAsZeroDays() {
        let c = clock(rome.date(1990, 5, 10, 8, 30))
        let b = c.nextBirthday(at: rome.date(2026, 5, 10, 20))
        XCTAssertEqual(b, LifeClock.Birthday(date: rome.date(2026, 5, 10, 8, 30), age: 36, daysUntil: 0))
        let tomorrow = c.nextBirthday(at: rome.date(2026, 5, 11, 0, 0, 1))
        XCTAssertEqual(tomorrow.age, 37)
        XCTAssertEqual(tomorrow.daysUntil, 364)
    }

    func testLeapDayBirthday() {
        let c = clock(rome.date(2000, 2, 29, 12))
        let b = c.nextBirthday(at: rome.date(2026, 2, 1, 9))
        XCTAssertEqual(b, LifeClock.Birthday(date: rome.date(2026, 2, 28, 12), age: 26, daysUntil: 27))
        let leap = c.nextBirthday(at: rome.date(2028, 1, 1))
        XCTAssertEqual(leap.date, rome.date(2028, 2, 29, 12))
        XCTAssertEqual(leap.age, 28)
    }

    func testBirthdayAcrossDSTDaysCountsCalendarDays() {
        // From 28 March to 1 April 2026 there are 4 calendar days even though one of them is 23 hours long.
        let c = clock(rome.date(1990, 4, 1, 23, 30))
        let b = c.nextBirthday(at: rome.date(2026, 3, 28, 23, 45))
        XCTAssertEqual(b.daysUntil, 4)
    }

    func testYearsAndDaysForTheLiveCounter() {
        let c = clock(rome.date(1990, 5, 10, 8, 30))
        XCTAssertEqual(c.yearsAndDays(at: rome.date(2026, 12, 8, 10, 45, 30)),
                       LifeClock.Age(years: 36, months: 0, days: 212, hours: 2, minutes: 15, seconds: 30))
        // The day after the spring-forward night: 23 elapsed hours still count as one day.
        let d = clock(rome.date(2026, 3, 28, 12))
        XCTAssertEqual(d.yearsAndDays(at: rome.date(2026, 3, 29, 12, 0, 5)),
                       LifeClock.Age(years: 0, months: 0, days: 1, hours: 0, minutes: 0, seconds: 5))
        XCTAssertEqual(d.yearsAndDays(at: rome.date(2026, 3, 1)), .zero)
    }

    func testMonthsLived() {
        let c = clock(rome.date(1990, 5, 10, 8, 30))
        XCTAssertEqual(c.monthsLived(at: rome.date(2026, 12, 8, 10, 45, 30)), 36 * 12 + 6)
    }
}
