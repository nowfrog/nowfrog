import Foundation

/// One counted thing for the Activity heatmap: an `activity.jsonl` event, or a batch of them that share a moment
/// (Music's plays, which live in the music library rather than in a log).
public struct ActivityStamp: Hashable, Sendable {
    public let section: AppSection
    public let kind: ActivityKind?
    public let title: String?
    public let at: Date
    public let count: Int

    public init(section: AppSection, kind: ActivityKind?, title: String?, at: Date, count: Int = 1) {
        self.section = section
        self.kind = kind
        self.title = title
        self.at = at
        self.count = count
    }

    public init(_ e: ActivityEvent) {
        self.init(section: e.section, kind: e.kind, title: e.title.isEmpty ? nil : e.title, at: e.at)
    }

    /// Many moments of one kind (Music's plays) as one stamp per local day, at that day's noon, oldest first:
    /// a small time-zone change later still finds each batch on its day.
    public static func daily(_ times: [Date], section: AppSection, kind: ActivityKind?, calendar: Calendar) -> [ActivityStamp] {
        var counts: [Date: Int] = [:]
        for t in times { counts[calendar.startOfDay(for: t), default: 0] += 1 }
        return counts.keys.sorted().map { day in
            // Wall-clock noon, not start + 12 h (which is 13:00 on a 23-hour day).
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            return ActivityStamp(section: section, kind: kind, title: nil, at: noon, count: counts[day] ?? 0)
        }
    }
}

/// A GitHub-style contribution grid: one square per local day over the last year, one column per week (starting on
/// the calendar's first weekday), coloured by how many actions were recorded that day. One recorded action = 1.
/// The Diary (Journal, ExploreIT, SmileAI) is never counted.
public struct ActivityHeatmap: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        /// Start of the local day.
        public let date: Date
        public let count: Int
        /// 0 (nothing) … 4 (the busiest days).
        public let level: Int
        public var id: Date { date }
    }

    public struct MonthLabel: Equatable, Sendable {
        /// The week column the label sits over.
        public let column: Int
        /// The first day of the month.
        public let month: Date
    }

    /// Columns of seven days, oldest first; nil for the days after today in the last column.
    public let weeks: [[Day?]]
    public let months: [MonthLabel]
    public let total: Int
    public let activeDays: Int
    public let max: Int
    public let busiest: Day?
    public let firstDay: Date

    /// Log scale against the busiest day: an import burst does not wash every ordinary day out.
    public func level(_ count: Int) -> Int {
        Self.level(count, max: max)
    }

    static func level(_ count: Int, max: Int) -> Int {
        guard count > 0, max > 0 else { return 0 }
        if count >= max { return 4 }
        let ratio = log(1 + Double(count)) / log(1 + Double(max))
        return Swift.min(4, Swift.max(1, Int((ratio * 4).rounded(.up))))
    }

    /// Weekday numbers (1 = Sunday … 7 = Saturday) in row order, for the row labels.
    public static func weekdayOrder(_ calendar: Calendar) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    /// Counts per local day (start of day), the Diary left out.
    public static func counts(_ stamps: [ActivityStamp], calendar: Calendar) -> [Date: Int] {
        var out: [Date: Int] = [:]
        for s in stamps where TodayPrivacy.isAllowed(s.section) && s.count > 0 {
            out[calendar.startOfDay(for: s.at), default: 0] += s.count
        }
        return out
    }

    public static func make(_ stamps: [ActivityStamp], now: Date, calendar: Calendar, weeks: Int = 53) -> ActivityHeatmap {
        let today = calendar.startOfDay(for: now)
        let back = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        let thisWeek = shift(today, by: -back, calendar)
        let first = shift(thisWeek, by: -7 * (weeks - 1), calendar)
        let byDay = counts(stamps, calendar: calendar)

        // Days of the grid, then the level scale from what is inside it.
        var dates: [[Date?]] = []
        for w in 0..<weeks {
            dates.append((0..<7).map { r in
                let d = shift(first, by: w * 7 + r, calendar)
                return d > today ? nil : d
            })
        }
        let inGrid = dates.joined().compactMap { $0 }.map { byDay[$0] ?? 0 }
        let maxCount = inGrid.max() ?? 0
        let columns = dates.map { column in
            column.map { d in d.map { Day(date: $0, count: byDay[$0] ?? 0, level: level(byDay[$0] ?? 0, max: maxCount)) } }
        }
        let all = columns.joined().compactMap { $0 }
        let busiest = all.filter { $0.count > 0 }.max { a, b in a.count != b.count ? a.count < b.count : a.date > b.date }

        return ActivityHeatmap(weeks: columns, months: monthLabels(dates, calendar: calendar),
                               total: inGrid.reduce(0, +), activeDays: inGrid.filter { $0 > 0 }.count,
                               max: maxCount, busiest: busiest, firstDay: first)
    }

    /// A label over each column whose first day is in a new month; the first column's only when the next label is
    /// not right after it (they would overlap).
    static func monthLabels(_ dates: [[Date?]], calendar: Calendar) -> [MonthLabel] {
        var labels: [MonthLabel] = []
        var previous: Int?
        for (c, column) in dates.enumerated() {
            guard let top = column.first ?? nil else { continue }
            let month = calendar.component(.month, from: top)
            if month != previous {
                let start = calendar.dateInterval(of: .month, for: top)?.start ?? top
                labels.append(MonthLabel(column: c, month: calendar.startOfDay(for: start)))
            }
            previous = month
        }
        if labels.count > 1, labels[0].column == 0, labels[1].column < 3 { labels.removeFirst() }
        return labels
    }

    /// `days` calendar days later (or earlier), at the start of that day: 23 and 25 hour days included.
    static func shift(_ day: Date, by days: Int, _ calendar: Calendar) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .day, value: days, to: day) ?? day)
    }

    // MARK: A day's breakdown

    public struct SectionCount: Equatable, Sendable, Identifiable {
        public struct KindCount: Equatable, Sendable {
            public let kind: ActivityKind?
            public let count: Int
        }

        public let section: AppSection
        public let count: Int
        /// Most frequent first.
        public let kinds: [KindCount]
        /// Distinct item names, in the order they happened (at most eight).
        public let titles: [String]
        public var id: String { section.rawValue }
    }

    /// What was recorded on the day containing `day`, per section, busiest first (the Diary left out).
    public static func breakdown(_ stamps: [ActivityStamp], day: Date, calendar: Calendar) -> [SectionCount] {
        let key = calendar.startOfDay(for: day)
        let todays = stamps
            .filter { TodayPrivacy.isAllowed($0.section) && $0.count > 0 && calendar.startOfDay(for: $0.at) == key }
            .sorted { $0.at < $1.at }
        let order = Dictionary(uniqueKeysWithValues: AppSection.allCases.enumerated().map { ($1, $0) })
        return Dictionary(grouping: todays, by: \.section)
            .map { section, list -> SectionCount in
                var kinds: [ActivityKind?: Int] = [:]
                var kindOrder: [ActivityKind?] = []
                var titles: [String] = []
                for s in list {
                    if kinds[s.kind] == nil { kindOrder.append(s.kind) }
                    kinds[s.kind, default: 0] += s.count
                    if let t = s.title, !titles.contains(t), titles.count < 8 { titles.append(t) }
                }
                let sortedKinds = kindOrder.enumerated()
                    .sorted { a, b in kinds[a.element]! != kinds[b.element]! ? kinds[a.element]! > kinds[b.element]! : a.offset < b.offset }
                    .map { SectionCount.KindCount(kind: $0.element, count: kinds[$0.element]!) }
                return SectionCount(section: section, count: list.reduce(0) { $0 + $1.count }, kinds: sortedKinds, titles: titles)
            }
            .sorted { a, b in a.count != b.count ? a.count > b.count : order[a.section, default: 0] < order[b.section, default: 0] }
    }
}
