import Foundation
@testable import NowfrogCore

/// A Gregorian calendar in a fixed zone, so tests never depend on the machine's settings.
func calendar(_ zone: String = "Europe/Rome") -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    c.locale = Locale(identifier: "en_US_POSIX")
    return c
}

/// A wall-clock time in the calendar's zone.
func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ cal: Calendar = calendar()) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

/// "2026-03-29 02:30" style rendering in the calendar's zone, for readable assertions.
func wall(_ date: Date?, _ cal: Calendar = calendar()) -> String {
    guard let date else { return "nil" }
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(format: "%04d-%02d-%02d %02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
}

/// A clock the test can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { _now = now }
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
    var closure: @Sendable () -> Date { { [self] in self.now } }
}
