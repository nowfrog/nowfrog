import Foundation

/// Time lived and time (probably) left, from a birth instant. Pure: every value is computed for a given `now`.
/// Calendar quantities (age, days, birthdays) follow `calendar` and are DST-safe; weeks are 7 × 24 h of elapsed time.
public struct LifeClock: Equatable, Sendable {
    /// Mean Gregorian year.
    public static let secondsPerYear: TimeInterval = 365.2425 * 86_400
    public static let secondsPerWeek: TimeInterval = 7 * 86_400

    public let birth: Date
    public let calendar: Calendar
    public let expectedYears: Double

    public init(birth: Date, calendar: Calendar, expectedYears: Double) {
        self.birth = birth
        self.calendar = calendar
        self.expectedYears = expectedYears
    }

    public struct Age: Equatable, Sendable {
        public var years, months, days, hours, minutes, seconds: Int

        public init(years: Int, months: Int, days: Int, hours: Int, minutes: Int, seconds: Int) {
            self.years = years
            self.months = months
            self.days = days
            self.hours = hours
            self.minutes = minutes
            self.seconds = seconds
        }

        public static let zero = Age(years: 0, months: 0, days: 0, hours: 0, minutes: 0, seconds: 0)
    }

    public struct Birthday: Equatable, Sendable {
        /// The birthday at the time of birth (28 February in non-leap years for 29 February births).
        public let date: Date
        /// The age turned on that day.
        public let age: Int
        /// Calendar days from today; 0 when the birthday is today.
        public let daysUntil: Int

        public init(date: Date, age: Int, daysUntil: Int) {
            self.date = date
            self.age = age
            self.daysUntil = daysUntil
        }
    }

    // MARK: Lived

    /// Exact age: complete years, then months, days, hours, minutes and seconds (calendar arithmetic).
    public func age(at now: Date) -> Age {
        guard now > birth else { return .zero }
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: birth, to: now)
        return Age(years: c.year ?? 0, months: c.month ?? 0, days: c.day ?? 0,
                   hours: c.hour ?? 0, minutes: c.minute ?? 0, seconds: c.second ?? 0)
    }

    /// Complete years, then calendar days since the last birthday and the time of day since then (`months` is 0):
    /// the live counter's "36 years · 212 days · 02:15:30".
    public func yearsAndDays(at now: Date) -> Age {
        guard now > birth else { return .zero }
        let years = age(at: now).years
        let start = birthday(turning: years)
        guard now > start else { return Age(years: years, months: 0, days: 0, hours: 0, minutes: 0, seconds: 0) }
        let c = calendar.dateComponents([.day, .hour, .minute, .second], from: start, to: now)
        return Age(years: years, months: 0, days: c.day ?? 0, hours: c.hour ?? 0, minutes: c.minute ?? 0, seconds: c.second ?? 0)
    }

    /// Complete calendar months since birth.
    public func monthsLived(at now: Date) -> Int {
        let a = age(at: now)
        return a.years * 12 + a.months
    }

    public func elapsed(at now: Date) -> TimeInterval { max(0, now.timeIntervalSince(birth)) }

    public func totalSeconds(at now: Date) -> Int { Int(elapsed(at: now).rounded(.down)) }

    public func totalHours(at now: Date) -> Int { totalSeconds(at: now) / 3600 }

    /// Calendar days since birth.
    public func totalDays(at now: Date) -> Int {
        guard now > birth else { return 0 }
        return max(0, calendar.dateComponents([.day], from: birth, to: now).day ?? 0)
    }

    /// Complete weeks of 7 × 24 h since the birth instant.
    public func weeksLived(at now: Date) -> Int { Int((elapsed(at: now) / Self.secondsPerWeek).rounded(.down)) }

    /// Index of the week being lived, the birth week being 0.
    public func currentWeekIndex(at now: Date) -> Int { weeksLived(at: now) }

    /// Age as a fractional number of mean years.
    public func years(at now: Date) -> Double { elapsed(at: now) / Self.secondsPerYear }

    // MARK: Expected

    public var expectedTotalWeeks: Int { Int((expectedYears * Self.secondsPerYear / Self.secondsPerWeek).rounded()) }
    public var expectedTotalMonths: Int { Int((expectedYears * 12).rounded()) }
    public var expectedEnd: Date { birth.addingTimeInterval(expectedYears * Self.secondsPerYear) }

    public func fractionLived(at now: Date) -> Double {
        let total = expectedYears * Self.secondsPerYear
        guard total > 0 else { return 1 }
        return min(1, max(0, elapsed(at: now) / total))
    }

    public func remaining(at now: Date) -> TimeInterval { max(0, expectedEnd.timeIntervalSince(now)) }

    public func weeksLeft(at now: Date) -> Int { max(0, expectedTotalWeeks - weeksLived(at: now)) }

    // MARK: Birthdays

    /// The day `age` years after birth, at the birth time of day.
    public func birthday(turning age: Int) -> Date {
        var c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: birth)
        let year = (c.year ?? 0) + age
        c.year = year
        if c.month == 2, c.day == 29, !isLeap(year) { c.day = 28 }
        return calendar.date(from: c) ?? birth.addingTimeInterval(Double(age) * Self.secondsPerYear)
    }

    /// Today's birthday if it is today, otherwise the next one.
    public func nextBirthday(at now: Date) -> Birthday {
        let today = calendar.startOfDay(for: now)
        let birthYear = calendar.component(.year, from: birth)
        let nowYear = calendar.component(.year, from: now)
        var age = max(1, nowYear - birthYear - 1)
        while true {
            let date = birthday(turning: age)
            let day = calendar.startOfDay(for: date)
            if day >= today {
                let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
                return Birthday(date: date, age: age, daysUntil: days)
            }
            age += 1
        }
    }

    private func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }
}
