import Foundation

/// The "life in squares" grid: one row per year of age, 52 week squares (or 12 month squares) per row.
/// Each row starts on a birthday; the extra day or two of a year belong to the row's last square.
public struct LifeGrid: Equatable, Sendable {
    public enum Unit: String, CaseIterable, Sendable {
        case weeks, months
        public var columns: Int { self == .weeks ? 52 : 12 }
    }

    public enum CellState: Sendable { case past, current, future }

    public struct RowInfo: Equatable, Sendable {
        public let age: Int
        /// The birthday that opens the row.
        public let start: Date
        /// Calendar years the row spans (one or two).
        public let calendarYears: ClosedRange<Int>
    }

    public let unit: Unit
    public let rows: Int
    public let currentRow: Int
    public let currentColumn: Int
    public let clock: LifeClock

    public var columns: Int { unit.columns }
    public var cellCount: Int { rows * columns }
    public var currentIndex: Int { currentRow * columns + currentColumn }
    public var pastCount: Int { currentIndex }

    public init(clock: LifeClock, now: Date, unit: Unit) {
        self.clock = clock
        self.unit = unit
        let cal = clock.calendar
        let row = clock.age(at: now).years
        let start = clock.birthday(turning: row)
        let column: Int
        if now <= start {
            column = 0
        } else {
            switch unit {
            case .weeks: column = (cal.dateComponents([.day], from: start, to: now).day ?? 0) / 7
            case .months: column = cal.dateComponents([.month], from: start, to: now).month ?? 0
            }
        }
        currentRow = row
        currentColumn = min(unit.columns - 1, max(0, column))
        rows = max(Int((clock.expectedYears - 1e-9).rounded(.up)), row + 1)
    }

    public init(birth: Date, now: Date, calendar: Calendar, expectedYears: Double, unit: Unit) {
        self.init(clock: LifeClock(birth: birth, calendar: calendar, expectedYears: expectedYears), now: now, unit: unit)
    }

    public func state(index: Int) -> CellState {
        index < currentIndex ? .past : index == currentIndex ? .current : .future
    }

    public func state(row: Int, column: Int) -> CellState { state(index: row * columns + column) }

    public func rowInfo(_ row: Int) -> RowInfo {
        let start = clock.birthday(turning: row)
        let end = clock.birthday(turning: row + 1).addingTimeInterval(-1)
        let cal = clock.calendar
        let from = cal.component(.year, from: start)
        return RowInfo(age: row, start: start, calendarYears: from...max(from, cal.component(.year, from: end)))
    }
}
