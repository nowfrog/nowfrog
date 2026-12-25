import Foundation

/// This week against the previous eight.
public struct TimeSpentWeek: Equatable, Sendable {
    /// Monday to the end of today.
    public let minutes: Double
    /// The previous eight full weeks, per week.
    public let averageWeek: Double
    /// The same days (Monday to today's weekday) of the previous eight weeks, per week: what `change` compares with,
    /// so that a Monday is not "−90%".
    public let averageSoFar: Double

    public init(minutes: Double, averageWeek: Double, averageSoFar: Double) {
        self.minutes = minutes
        self.averageWeek = averageWeek
        self.averageSoFar = averageSoFar
    }

    /// +0.3 = 30 % more than usual by this point of the week; nil without a past to compare with.
    public var change: Double? { averageSoFar > 0 ? (minutes - averageSoFar) / averageSoFar : nil }
}

/// The squares grid tinted by time spent: minutes per cell and a 0…1 level for each.
public struct TimeSpentHeat: Equatable, Sendable {
    /// Per cell index of the grid.
    public let minutes: [Double]
    /// The minutes that make a full-colour square: the 90th percentile of the cells with any time, so one huge week
    /// does not wash out every other.
    public let reference: Double

    public init(minutes: [Double]) {
        self.minutes = minutes
        let busy = minutes.filter { $0 > 0 }.sorted()
        if busy.isEmpty {
            reference = 0
        } else {
            let rank = Int((0.9 * Double(busy.count)).rounded(.up))
            reference = busy[min(busy.count, max(1, rank)) - 1]
        }
    }

    /// 0 for no time; square-root scale up to 1.
    public func level(_ index: Int) -> Double {
        guard minutes.indices.contains(index), reference > 0, minutes[index] > 0 else { return 0 }
        return min(1, (minutes[index] / reference).squareRoot())
    }

    /// 0 for no time, else 1…`n`.
    public func bucket(_ index: Int, of n: Int) -> Int {
        let l = level(index)
        guard l > 0, n > 0 else { return 0 }
        return min(n, max(1, Int((l * Double(n) - 1e-9).rounded(.up))))
    }
}

/// Every source's time spent, indexed by day for fast sums. Built off the main actor; immutable.
/// A day counts in an interval when its midday falls inside it, the same rule for weeks, birthday rows and grid cells.
public struct TimeSpentLedger: Sendable {
    public let calendar: Calendar

    struct Series: Sendable {
        /// Midday of each day with time, ascending.
        var anchors: [Date] = []
        /// `prefix[i]` = minutes of the days before `anchors[i]`; one more element than `anchors`.
        var prefix: [Double] = [0]
        var minutes: [Double] = []
        var undated: Double = 0

        init() {}

        init(byDay: [Date: Double], undated: Double) {
            self.undated = undated
            for day in byDay.keys.sorted() {
                let m = byDay[day] ?? 0
                anchors.append(day.addingTimeInterval(12 * 3600))
                minutes.append(m)
                prefix.append((prefix.last ?? 0) + m)
            }
        }

        var dated: Double { prefix.last ?? 0 }
        var total: Double { dated + undated }

        /// First index whose anchor is not before `date`.
        func lowerBound(_ date: Date) -> Int {
            var low = 0, high = anchors.count
            while low < high {
                let mid = (low + high) / 2
                if anchors[mid] < date { low = mid + 1 } else { high = mid }
            }
            return low
        }

        func sum(from: Date, to: Date) -> Double {
            guard from < to else { return 0 }
            let a = lowerBound(from), b = lowerBound(to)
            return b > a ? prefix[b] - prefix[a] : 0
        }
    }

    private let series: [TimeSpentCategory: Series]
    private let dedicated: Series

    public init(entries: [TimeSpentEntry], calendar: Calendar) {
        self.calendar = calendar
        var byDay: [TimeSpentCategory: [Date: Double]] = [:]
        var undated: [TimeSpentCategory: Double] = [:]
        var allByDay: [Date: Double] = [:]
        var allUndated = 0.0
        for e in entries where e.minutes > 0 {
            if let day = e.day {
                let d = calendar.startOfDay(for: day)
                byDay[e.category, default: [:]][d, default: 0] += e.minutes
                if e.category.isDedicated { allByDay[d, default: 0] += e.minutes }
            } else {
                undated[e.category, default: 0] += e.minutes
                if e.category.isDedicated { allUndated += e.minutes }
            }
        }
        var s: [TimeSpentCategory: Series] = [:]
        for c in TimeSpentCategory.allCases where byDay[c] != nil || undated[c] != nil {
            s[c] = Series(byDay: byDay[c] ?? [:], undated: undated[c] ?? 0)
        }
        series = s
        dedicated = Series(byDay: allByDay, undated: allUndated)
    }

    private func series(_ filter: TimeSpentFilter) -> Series {
        switch filter {
        case .all: return dedicated
        case .category(let c): return series[c] ?? Series()
        }
    }

    public var isEmpty: Bool { series.isEmpty }

    // MARK: Totals

    /// Dated and undated.
    public func total(_ c: TimeSpentCategory) -> Double { series[c]?.total ?? 0 }

    public func total(_ filter: TimeSpentFilter) -> Double { series(filter).total }

    public func undated(_ c: TimeSpentCategory) -> Double { series[c]?.undated ?? 0 }

    /// Everything but music.
    public var dedicatedTotal: Double { dedicated.total }

    /// The dedicated time over the time lived so far.
    public func shareOfLife(clock: LifeClock, now: Date) -> Double {
        let lived = clock.elapsed(at: now)
        guard lived > 0 else { return 0 }
        return dedicatedTotal * 60 / lived
    }

    // MARK: Intervals

    /// Minutes of the days in [from, to) (dated time only).
    public func minutes(_ filter: TimeSpentFilter, from: Date, to: Date) -> Double {
        series(filter).sum(from: from, to: to)
    }

    /// One year of age (a grid row): minutes per category, only those with any.
    public func row(_ row: Int, grid: LifeGrid) -> [TimeSpentCategory: Double] {
        let from = grid.clock.birthday(turning: row), to = grid.clock.birthday(turning: row + 1)
        var out: [TimeSpentCategory: Double] = [:]
        for (c, s) in series {
            let m = s.sum(from: from, to: to)
            if m > 0 { out[c] = m }
        }
        return out
    }

    /// This week (from Monday) against the eight before it.
    public func week(_ filter: TimeSpentFilter, now: Date) -> TimeSpentWeek {
        let s = series(filter)
        let start = CalendarDays.startOfWeek(now, calendar)
        let endOfToday = CalendarDays.next(calendar.startOfDay(for: now), calendar)
        let daysSoFar = max(1, calendar.dateComponents([.day], from: start, to: endOfToday).day ?? 1)
        var full = 0.0, soFar = 0.0
        for w in 1...8 {
            guard let ws = calendar.date(byAdding: .day, value: -7 * w, to: start),
                  let we = calendar.date(byAdding: .day, value: 7, to: ws),
                  let wp = calendar.date(byAdding: .day, value: daysSoFar, to: ws) else { continue }
            full += s.sum(from: ws, to: we)
            soFar += s.sum(from: ws, to: wp)
        }
        return TimeSpentWeek(minutes: s.sum(from: start, to: endOfToday), averageWeek: full / 8, averageSoFar: soFar / 8)
    }

    // MARK: Grid

    /// Minutes per square of `grid` (lived squares only; undated time is not on the grid).
    public func heat(grid: LifeGrid, filter: TimeSpentFilter) -> TimeSpentHeat {
        var cells = [Double](repeating: 0, count: grid.cellCount)
        let s = series(filter)
        let starts = (0...grid.rows).map { grid.clock.birthday(turning: $0) }
        let last = grid.currentIndex
        for (i, anchor) in s.anchors.enumerated() {
            guard anchor >= starts[0] else { continue }
            // last row whose start is not after the anchor
            var low = 0, high = starts.count
            while low < high {
                let mid = (low + high) / 2
                if starts[mid] <= anchor { low = mid + 1 } else { high = mid }
            }
            let row = low - 1
            guard row < grid.rows else { break }
            let index = row * grid.columns + grid.column(of: anchor, rowStart: starts[row])
            guard index <= last else { break }
            cells[index] += s.minutes[i]
        }
        return TimeSpentHeat(minutes: cells)
    }
}
