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
        let row = clock.age(at: now).years
        currentRow = row
        currentColumn = Self.column(of: now, rowStart: clock.birthday(turning: row), unit: unit, calendar: clock.calendar)
        rows = max(Int((clock.expectedYears - 1e-9).rounded(.up)), row + 1)
    }

    /// The square of `date` in its row (the row starting on the birthday `rowStart`).
    static func column(of date: Date, rowStart start: Date, unit: Unit, calendar cal: Calendar) -> Int {
        guard date > start else { return 0 }
        let column: Int
        switch unit {
        case .weeks: column = (cal.dateComponents([.day], from: start, to: date).day ?? 0) / 7
        case .months: column = cal.dateComponents([.month], from: start, to: date).month ?? 0
        }
        return min(unit.columns - 1, max(0, column))
    }

    func column(of date: Date, rowStart: Date) -> Int {
        Self.column(of: date, rowStart: rowStart, unit: unit, calendar: clock.calendar)
    }

    /// The square `date` falls in; nil before birth or past the last row.
    public func index(of date: Date) -> Int? {
        guard date >= clock.birth else { return nil }
        let row = clock.age(at: date).years
        guard row < rows else { return nil }
        return row * columns + column(of: date, rowStart: clock.birthday(turning: row))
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
