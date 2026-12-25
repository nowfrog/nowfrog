import Foundation

/// One `plays` row of the Spotifrog library: when it started (ms) and the seconds actually heard.
public struct MusicListen: Equatable, Sendable {
    public var startedAtMs: Int64
    public var seconds: Double

    public init(startedAtMs: Int64, seconds: Double) {
        self.startedAtMs = startedAtMs
        self.seconds = seconds
    }
}

extension MusicLibrary {
    /// Every play with something heard, oldest first (for the Life Clock's time spent).
    public func listening() async throws -> [MusicListen] {
        try await db.query("SELECT started_at, listened_sec FROM plays WHERE listened_sec > 0 ORDER BY started_at, id")
            .map { MusicListen(startedAtMs: $0["started_at"]?.int ?? 0, seconds: $0["listened_sec"]?.double ?? 0) }
    }
}

/// Turns what each section already stores into time spent. Pure; days are starts of day in `calendar`.
public enum TimeSpentSources {
    /// Reading speed for the book estimate.
    public static let bookMinutesPerPage = 1.5

    /// Every watched episode at its show's runtime (`TVStats.minutesWatched`: shows the document does not describe
    /// are left out, 40 minutes when the show has no runtime), on its real watch date when there is one.
    public static func tv(_ doc: TVDocument, calendar: Calendar) -> [TimeSpentEntry] {
        var byDay: [Date: Double] = [:]
        var undated = 0.0
        for (key, marks) in doc.watched where !marks.isEmpty {
            guard let show = doc.shows[key] else { continue }
            let runtime = Double(show.runtimeMinutes ?? TVStats.defaultRuntime)
            for mark in marks.values {
                if let at = mark.date {
                    byDay[calendar.startOfDay(for: at), default: 0] += runtime
                } else {
                    undated += runtime
                }
            }
        }
        return entries(.tv, byDay: byDay, undated: undated)
    }

    /// Every entry of every "seen" list (`MovieCatalog.watchEvents()`): a film watched twice counts twice. The day is
    /// the list's `added_date` (approximate for imported years); films without a runtime are left out.
    public static func movies(_ events: [Movie], calendar: Calendar) -> [TimeSpentEntry] {
        events.compactMap { m in
            guard let runtime = m.runtime, runtime > 0 else { return nil }
            let day = m.addedDate.flatMap { TVDates.startOfDay(String($0.prefix(10)), calendar) }
            return TimeSpentEntry(category: .movies, day: day, minutes: Double(runtime))
        }
    }

    /// The logged play sessions (as the Play Time screen reads them).
    public static func games(_ events: [ActivityEvent], calendar: Calendar) -> [TimeSpentEntry] {
        events.compactMap { e in
            guard e.section == .games, e.kind == .played else { return nil }
            let minutes = GameStats.minutes(e)
            guard minutes > 0 else { return nil }
            return TimeSpentEntry(category: .games, day: calendar.startOfDay(for: e.at), minutes: Double(minutes))
        }
    }

    /// An estimate: the pages of every finished book (`BookStats.pagesRead`) at `bookMinutesPerPage`, on the day it
    /// was finished.
    public static func books(_ books: [Book], calendar: Calendar) -> [TimeSpentEntry] {
        books.compactMap { b in
            guard b.status == .read, b.pageCount > 0 else { return nil }
            return TimeSpentEntry(category: .books, day: b.finishedAt.map { calendar.startOfDay(for: $0) },
                                  minutes: Double(b.pageCount) * bookMinutesPerPage)
        }
    }

    /// Seconds heard, summed per day.
    public static func music(_ listens: [MusicListen], calendar: Calendar) -> [TimeSpentEntry] {
        var byDay: [Date: Double] = [:]
        for l in listens where l.seconds > 0 {
            byDay[calendar.startOfDay(for: Date(timeIntervalSince1970: Double(l.startedAtMs) / 1000)), default: 0] += l.seconds / 60
        }
        return entries(.music, byDay: byDay, undated: 0)
    }

    /// The daily totals measured in the app (videos, RSS reader).
    public static func tracked(_ t: TrackedTime, calendar: Calendar) -> [TimeSpentEntry] {
        var out: [TimeSpentEntry] = []
        for (key, categories) in t.days {
            guard let day = TVDates.startOfDay(key, calendar) else { continue }
            for (raw, seconds) in categories {
                guard let c = TimeSpentCategory(rawValue: raw), seconds > 0 else { continue }
                out.append(TimeSpentEntry(category: c, day: day, minutes: seconds / 60))
            }
        }
        return out
    }

    private static func entries(_ c: TimeSpentCategory, byDay: [Date: Double], undated: Double) -> [TimeSpentEntry] {
        var out = byDay.keys.sorted().map { TimeSpentEntry(category: c, day: $0, minutes: byDay[$0] ?? 0) }
        if undated > 0 { out.append(TimeSpentEntry(category: c, day: nil, minutes: undated)) }
        return out
    }
}
