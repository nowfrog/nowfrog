import SwiftUI
import WidgetKit
import NowfrogCore

struct TodayEntry: TimelineEntry {
    let date: Date
    let moment: WidgetMoment
    /// False until the app has written its first snapshot (the widget then asks to open nowfrog once).
    let hasData: Bool
    /// The theme it draws: the widget's own choice, else the app's default (`WidgetThemeRegistry.resolve`).
    var theme: WidgetThemeID = WidgetThemes.defaultTheme
}

/// Entries from the snapshot the app wrote (or the widget's copy of the last good one, `WidgetStore`): one now, then
/// one at every midnight of the week it covers and at every known change (events starting and ending, episodes
/// coming out, reminders becoming overdue), each with the check-offs still queued left out. A theme that follows the
/// time of day (Aurora) also gets an entry every hour.
enum TodayTimeline {
    /// WidgetKit keeps timelines short; the week's midnights always fit.
    static let maxEntries = 60

    static func entries(_ sections: WidgetSections, style: WidgetStyleOption = .appDefault) -> Timeline<TodayEntry> {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let theme = WidgetThemeRegistry.resolve(style)
        let hourly = WidgetThemes.info(theme).traits.changesByHour
        let loaded = WidgetStore.snapshot()
        guard let snapshot = loaded.value else {
            // nothing readable at all: the neutral "Open nowfrog" page, asked for again soon (never cached)
            let empty = WidgetMoment(.empty(now), at: now, calendar: cal)
            return Timeline(entries: [TodayEntry(date: now, moment: empty, hasData: false, theme: theme)],
                            policy: .after(now.addingTimeInterval(WidgetFallback.retryEmptyAfter)))
        }
        let completed = WidgetContainer.completions()?.pendingIDs() ?? []
        let hours = hourly ? WidgetAurora.hourlyDates([], now: now, calendar: cal).filter { $0 > now } : []
        let plan = WidgetTimeline.plan(snapshot, now: now, calendar: cal, limit: maxEntries, extra: hours)
        let entries = plan.dates.map { date in
            TodayEntry(date: date, moment: WidgetMoment(snapshot, at: date, calendar: cal, completed: completed).showing(sections),
                       hasData: true, theme: theme)
        }
        WidgetStore.noteMemory("today timeline")
        let locked = !WidgetPictureCheck.check(snapshot.imageNames, kind: "today").locked.isEmpty
        return Timeline(entries: entries, policy: policy(plan, origin: loaded.origin, now: now, picturesLocked: locked))
    }

    /// `.atEnd` when every change is in and the data is the app's own; else asked for again: at the first change
    /// left out, soon after a fallback (to pick up the app's file once readable), or every few hours past the week.
    /// Pictures there but unreadable (the phone locked before its first unlock): asked for again soon too.
    static func policy(_ plan: WidgetTimeline.Plan, origin: WidgetDataOrigin, now: Date,
                       picturesLocked: Bool = false) -> TimelineReloadPolicy {
        var at: Date?
        if let r = plan.reloadAt { at = r }
        if origin != .live { at = min(at ?? .distantFuture, now.addingTimeInterval(WidgetFallback.retryAfter)) }
        if picturesLocked { at = min(at ?? .distantFuture, now.addingTimeInterval(WidgetPictureCheck.retryAfter)) }
        if plan.beyondCoverage || plan.dates.count <= 1 {
            at = min(at ?? .distantFuture, now.addingTimeInterval(WidgetFallback.retryBeyondCoverageAfter))
        }
        return at.map { .after($0) } ?? .atEnd
    }

    static func current(_ sections: WidgetSections, style: WidgetStyleOption = .appDefault) -> TodayEntry {
        var entry = entries(sections, style: style).entries.first ?? sample
        entry.theme = WidgetThemeRegistry.resolve(style)
        return entry
    }

    /// The gallery's preview (made-up content) when the app has not written a snapshot yet.
    static func preview(_ sections: WidgetSections, style: WidgetStyleOption, isPreview: Bool) -> TodayEntry {
        var entry = current(sections, style: style)
        if isPreview && !entry.hasData { entry = sample }
        entry.theme = WidgetThemeRegistry.resolve(style)
        return entry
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
        s.events.append(WidgetEvent(id: "3", title: "Dentist", start: start.addingTimeInterval(86400 + 9 * 3600),
                                    end: start.addingTimeInterval(86400 + 10 * 3600), isAllDay: false, colorHex: "#FF2BD6",
                                    link: evt))
        s.counters = [
            WidgetCounter(id: UUID(), name: "Coffee", symbol: "cup.and.saucer", colorHex: "#C8844E", today: 2, goal: 3,
                          link: ItemRoute.counter(UUID()).string),
            WidgetCounter(id: UUID(), name: "Water", symbol: "drop", colorHex: "#3D7BFF", today: 5, goal: 8,
                          link: ItemRoute.counter(UUID()).string),
            WidgetCounter(id: UUID(), name: "Push-ups", symbol: "figure.strengthtraining.traditional", colorHex: "#34C759",
                          today: 40, goal: nil, link: ItemRoute.counter(UUID()).string),
        ]
        s.rssHeadlines = [WidgetHeadline(id: "a", title: "A quiet week in tech", feed: "Daily", link: ItemRoute.rssArticle("a").string)]
        s.socialQueued = 3
        s.socialNext = now.addingTimeInterval(3 * 3600)
        s.shop = WidgetShop(listed: 2, sold: 1)
        s.notes = [WidgetNote(id: UUID(), title: "Gift ideas", link: ItemRoute.note(UUID()).string)]
        s.activity = WidgetActivity(today: 6, yesterday: 14, top: [.init(section: "books", today: 3)])
        return TodayEntry(date: now, moment: WidgetMoment(s, at: now, calendar: cal), hasData: true)
    }
}

/// Home Screen: configurable sections.
struct TodayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayTimeline.sample }

    func snapshot(for configuration: TodayWidgetIntent, in context: Context) async -> TodayEntry {
        TodayTimeline.preview(configuration.sections, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: TodayWidgetIntent, in context: Context) async -> Timeline<TodayEntry> {
        TodayTimeline.entries(configuration.sections, style: configuration.style)
    }
}

/// Every other Home Screen kind: the whole snapshot, the configured style.
struct StyledProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayTimeline.sample }

    func snapshot(for configuration: StyleWidgetIntent, in context: Context) async -> TodayEntry {
        TodayTimeline.preview(.all, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: StyleWidgetIntent, in context: Context) async -> Timeline<TodayEntry> {
        TodayTimeline.entries(.all, style: configuration.style)
    }
}

/// Lock Screen: everything on (each family shows one thing anyway), the configured theme's type.
struct LockProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayTimeline.sample }

    func snapshot(for configuration: StyleWidgetIntent, in context: Context) async -> TodayEntry {
        TodayTimeline.preview(.all, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: StyleWidgetIntent, in context: Context) async -> Timeline<TodayEntry> {
        TodayTimeline.entries(.all, style: configuration.style)
    }
}
