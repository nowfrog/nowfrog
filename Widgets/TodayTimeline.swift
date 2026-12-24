import SwiftUI
import WidgetKit
import NowfrogCore

struct TodayEntry: TimelineEntry {
    let date: Date
    let moment: WidgetMoment
    /// False until the app has written its first snapshot (the widget then asks to open nowfrog once).
    let hasData: Bool
}

/// Entries from the snapshot the app wrote: one now, then one at every known change (events starting and ending,
/// episodes coming out, reminders becoming overdue, midnight), each with the check-offs still queued left out.
enum TodayTimeline {
    static func entries(_ sections: WidgetSections) -> Timeline<TodayEntry> {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        guard let snapshot = WidgetContainer.readSnapshot() else {
            let empty = WidgetMoment(.empty(now), at: now, calendar: cal)
            return Timeline(entries: [TodayEntry(date: now, moment: empty, hasData: false)],
                            policy: .after(now.addingTimeInterval(3600)))
        }
        let completed = WidgetContainer.completions()?.pendingIDs() ?? []
        let entries = WidgetTimeline.entryDates(snapshot, now: now, calendar: cal).map { date in
            TodayEntry(date: date, moment: WidgetMoment(snapshot, at: date, calendar: cal, completed: completed).showing(sections),
                       hasData: true)
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    static func current(_ sections: WidgetSections) -> TodayEntry {
        entries(sections).entries.first ?? sample
    }

    /// The widget gallery and placeholders: made-up titles, no pictures (titled tiles).
    static var sample: TodayEntry {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let start = cal.startOfDay(for: now)
        var s = WidgetSnapshot.empty(now)
        let evt = ItemRoute.event(UUID(), start: now).string
        s.events = [
            WidgetEvent(id: "1", title: "Coffee with Sara", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400),
                        isAllDay: false, colorHex: "#3D7BFF", link: evt),
            WidgetEvent(id: "2", title: "Gym", start: now.addingTimeInterval(4 * 3600), end: now.addingTimeInterval(5 * 3600),
                        isAllDay: false, colorHex: "#34C759", link: evt),
        ]
        let r1 = UUID(), r2 = UUID()
        s.reminders = [
            WidgetReminder(id: r1, title: "Call the dentist", due: start, hasTime: false, flagged: false,
                           link: ItemRoute.reminder(r1).string),
            WidgetReminder(id: r2, title: "Water the plants", due: now.addingTimeInterval(7200), hasTime: true, flagged: true,
                           link: ItemRoute.reminder(r2).string),
        ]
        s.tv = [WidgetItem(id: "tv", kind: .episode, title: "Severance", subtitle: "S02E04 · Woe's Hollow",
                           link: ItemRoute.tvShow("tvmaze:1").string, season: 2, episodeNumber: 4,
                           episodeName: "Woe's Hollow")]
        s.movie = WidgetItem(id: "1", kind: .movie, title: "Heat", subtitle: "1995", link: ItemRoute.movie(1, list: nil).string)
        s.books = [WidgetItem(id: "b", kind: .book, title: "Dune", subtitle: "Frank Herbert", progress: 0.42,
                              link: ItemRoute.book("b").string)]
        s.games = [WidgetItem(id: "g", kind: .game, title: "Hollow Knight", subtitle: "Switch", link: ItemRoute.game("g").string)]
        s.music = WidgetMusic(title: "Weekly Discoveries", subtitle: "30 songs", isWeekly: true,
                              items: [WidgetItem(id: "m", kind: .playlist, title: "Weekly", link: WidgetSnapshotBuilder.musicLink)],
                              link: WidgetSnapshotBuilder.musicLink)
        s.rssUnread = 12
        s.socialPending = 2
        return TodayEntry(date: now, moment: WidgetMoment(s, at: now, calendar: cal), hasData: true)
    }
}

/// Home Screen: configurable sections.
struct TodayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayTimeline.sample }

    func snapshot(for configuration: TodayWidgetIntent, in context: Context) async -> TodayEntry {
        let entry = TodayTimeline.current(configuration.sections)
        return context.isPreview && !entry.hasData ? TodayTimeline.sample : entry
    }

    func timeline(for configuration: TodayWidgetIntent, in context: Context) async -> Timeline<TodayEntry> {
        TodayTimeline.entries(configuration.sections)
    }
}

/// Lock Screen: everything on (each family shows one thing anyway).
struct LockProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayTimeline.sample }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        let entry = TodayTimeline.current(.all)
        completion(context.isPreview && !entry.hasData ? TodayTimeline.sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        completion(TodayTimeline.entries(.all))
    }
}
