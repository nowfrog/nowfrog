import Foundation

extension ActivityKind {
    /// A book entered the library.
    public static let bookAdded = ActivityKind(rawValue: "added")
    /// Reading began (status → reading).
    public static let bookStarted = ActivityKind(rawValue: "started")
    /// Reading ended (status → read).
    public static let bookFinished = ActivityKind(rawValue: "finished")
    /// Reading stopped for good (status → abandoned).
    public static let bookAbandoned = ActivityKind(rawValue: "abandoned")
}

/// Activity events of the Books section (`Documents/Books/activity.jsonl`, mirrored to the bridge).
/// Progress is `.read` with the pages read since the last update as value.
public enum BookActivity {
    public static func events(old: Book?, new: Book, at: Date) -> [ActivityEvent] {
        func make(_ kind: ActivityKind, _ value: Decimal? = nil) -> ActivityEvent {
            ActivityEvent(section: .books, kind: kind, itemId: new.id, title: new.title, at: at, value: value)
        }
        guard let old else { return [make(.bookAdded)] }
        var out: [ActivityEvent] = []
        let changed = old.status != new.status
        if changed, new.status == .reading { out.append(make(.bookStarted)) }
        let delta = new.lastReadingPage - old.lastReadingPage
        if delta > 0, old.status == .reading || new.status == .reading {
            out.append(make(.read, Decimal(delta)))
        }
        if changed, new.status == .read { out.append(make(.bookFinished)) }
        if changed, new.status == .abandoned { out.append(make(.bookAbandoned)) }
        return out
    }

    /// Status change with its dates: start stamps `startedAt` once, finishing stamps `finishedAt` and the last page.
    public static func withStatus(_ book: Book, _ status: ReadingStatus, at: Date) -> Book {
        var b = book
        let was = b.status
        b.status = status
        switch status {
        case .reading:
            if b.startedAt == nil { b.startedAt = at }
            if was == .read {
                // A re-read starts from the first page.
                b.finishedAt = nil
                b.lastReadingPage = 0
            }
        case .read:
            if b.startedAt == nil, was == .reading { b.startedAt = at }
            if was != .read || b.finishedAt == nil { b.finishedAt = at }
            if b.pageCount > 0 { b.lastReadingPage = b.pageCount }
        case .notStarted, .abandoned:
            break
        }
        return b
    }

    /// Page reached: clamps to the page count, starts the book, finishes it on the last page.
    public static func withProgress(_ book: Book, page: Int, at: Date) -> Book {
        var b = book
        let p = b.pageCount > 0 ? min(max(0, page), b.pageCount) : max(0, page)
        if b.status != .reading { b = withStatus(b, .reading, at: at) }
        b.lastReadingPage = p
        if b.pageCount > 0, p >= b.pageCount { b = withStatus(b, .read, at: at) }
        return b
    }

    /// History that exists before nowfrog (`_added`, `startedAt`, `finishedAt`), with ids derived from the book so
    /// that importing twice never duplicates. Starts and finishes keep their own dates and count; "added" is marked
    /// `.import` (a library imported at once has every `_added` on the import day) and is never counted.
    public static func backfill(books: [Book], existing: [ActivityEvent]) -> [ActivityEvent] {
        let known = Set(existing.filter { $0.section == .books }.map { "\($0.kind.rawValue)|\($0.itemId)" })
        var out: [ActivityEvent] = []
        for b in books {
            let dates: [(ActivityKind, Date?)] = [(.bookAdded, b.added), (.bookStarted, b.startedAt), (.bookFinished, b.finishedAt)]
            for (kind, date) in dates {
                guard let date, !known.contains("\(kind.rawValue)|\(b.id)") else { continue }
                out.append(ActivityEvent(id: stableId("\(kind.rawValue)|\(b.id)"), section: .books, kind: kind,
                                         itemId: b.id, title: b.title, at: date, value: nil,
                                         origin: kind == .bookAdded ? .import : nil))
            }
        }
        return out
    }

    /// Events from the server that the log does not have yet: same id, or the same start/finish/add of the same
    /// book within two minutes (recorded once by the phone and once by the server).
    public static func newServerEvents(_ incoming: [ActivityEvent], existing: [ActivityEvent]) -> [ActivityEvent] {
        var ids = Set(existing.map(\.id))
        var all = existing
        var out: [ActivityEvent] = []
        let once: Set<ActivityKind> = [.bookAdded, .bookStarted, .bookFinished, .bookAbandoned]
        for e in incoming {
            guard !ids.contains(e.id) else { continue }
            if once.contains(e.kind), all.contains(where: {
                $0.kind == e.kind && $0.itemId == e.itemId && abs($0.at.timeIntervalSince(e.at)) <= 120
            }) { continue }
            ids.insert(e.id)
            all.append(e)
            out.append(e)
        }
        return out
    }

    /// A UUID made from a string (SHA-256, version 5 layout), stable across installs.
    static func stableId(_ s: String) -> UUID {
        var bytes = Array(SHA256.digest(Data("nowfrog.books.\(s)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// The Books Stats page: what the web app never had (books per year and month, pages per day, streaks).
public struct ReadingStats: Equatable, Sendable {
    public struct Month: Equatable, Sendable {
        public let start: Date
        public let count: Int
    }

    public struct Day: Equatable, Sendable {
        public let start: Date
        public let pages: Int
    }

    public struct Count: Equatable, Sendable {
        public let name: String
        public let count: Int
    }

    public var finishedByYear: [Int: Int]
    /// The last 12 months, oldest first, the current month last.
    public var monthly: [Month]
    /// The last 30 days, oldest first, today last.
    public var pagesByDay: [Day]
    public var undatedFinished: Int
    public var finishedThisYear: Int
    public var pagesToday: Int
    public var pagesLast30Days: Int
    /// Days in a row with reading activity, ending today or yesterday.
    public var currentStreak: Int
    public var longestStreak: Int
    public var averageRating: Double?
    public var topAuthors: [Count]
    public var topGenres: [Count]
    /// Pages of the books marked read.
    public var pagesRead: Int
}

public enum BookStats {
    public static func compute(books: [Book], events: [ActivityEvent], now: Date, calendar: Calendar) -> ReadingStats {
        let bookEvents = events.filter { $0.section == .books }

        // Finished books: the book's date, else its latest finish event.
        var lastFinish: [String: Date] = [:]
        for e in bookEvents where e.kind == .bookFinished {
            if (lastFinish[e.itemId] ?? .distantPast) < e.at { lastFinish[e.itemId] = e.at }
        }
        var byYear: [Int: Int] = [:]
        var finishDates: [Date] = []
        var undated = 0
        for b in books where b.status == .read {
            if let d = b.finishedAt ?? lastFinish[b.id] {
                byYear[calendar.component(.year, from: d), default: 0] += 1
                finishDates.append(d)
            } else {
                undated += 1
            }
        }
        let thisYear = calendar.component(.year, from: now)

        let currentMonth = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        var monthly: [ReadingStats.Month] = []
        for back in (0..<12).reversed() {
            guard let start = calendar.date(byAdding: .month, value: -back, to: currentMonth),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            monthly.append(.init(start: start, count: finishDates.filter { $0 >= start && $0 < end }.count))
        }

        // Pages per day from progress events.
        var pagesOnDay: [Date: Int] = [:]
        var activeDays = Set<Date>()
        for e in bookEvents {
            let day = calendar.startOfDay(for: e.at)
            if e.kind == .read {
                pagesOnDay[day, default: 0] += NSDecimalNumber(decimal: e.value ?? 0).intValue
                activeDays.insert(day)
            } else if e.kind == .bookStarted || e.kind == .bookFinished {
                activeDays.insert(day)
            }
        }
        let today = calendar.startOfDay(for: now)
        var days: [ReadingStats.Day] = []
        var day = today
        for _ in 0..<30 {
            days.append(.init(start: day, pages: pagesOnDay[day] ?? 0))
            day = CalendarDays.previous(day, calendar)
        }
        days.reverse()

        // Streaks.
        var current = 0
        var cursor = activeDays.contains(today) ? today : CalendarDays.previous(today, calendar)
        while activeDays.contains(cursor) {
            current += 1
            cursor = CalendarDays.previous(cursor, calendar)
        }
        var longest = 0
        var run = 0
        var previous: Date?
        for d in activeDays.sorted() {
            if let p = previous, CalendarDays.next(p, calendar) == d { run += 1 } else { run = 1 }
            longest = max(longest, run)
            previous = d
        }

        let rated = books.map(\.rating).filter { $0 > 0 }
        var authors: [String: Int] = [:]
        var genres: [String: Int] = [:]
        for b in books {
            for a in Set(b.authors) { authors[a, default: 0] += 1 }
            let g = b.genre.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for name in Set(g) { genres[name, default: 0] += 1 }
        }

        return ReadingStats(
            finishedByYear: byYear,
            monthly: monthly,
            pagesByDay: days,
            undatedFinished: undated,
            finishedThisYear: byYear[thisYear] ?? 0,
            pagesToday: pagesOnDay[today] ?? 0,
            pagesLast30Days: days.reduce(0) { $0 + $1.pages },
            currentStreak: current,
            longestStreak: longest,
            averageRating: rated.isEmpty ? nil : Double(rated.reduce(0, +)) / Double(rated.count),
            topAuthors: top(authors),
            topGenres: top(genres),
            pagesRead: books.filter { $0.status == .read }.reduce(0) { $0 + $1.pageCount })
    }

    static func top(_ counts: [String: Int], limit: Int = 5) -> [ReadingStats.Count] {
        counts.map { ReadingStats.Count(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : BookQuery.compare($0.name, $1.name) == .orderedAscending }
            .prefix(limit).map { $0 }
    }
}
