import SwiftUI
import WidgetKit
import NowfrogCore

/// One moment of a new widget: Today's moment plus the sidecar, the counter taps still queued and the wheel's seed.
struct NewEntry: TimelineEntry {
    let date: Date
    let moment: WidgetMoment
    let sidecar: WidgetSidecar
    /// False until the app has written its first snapshot.
    let hasData: Bool
    /// The theme it draws: the widget's own choice, else the app's default (`WidgetThemeRegistry.resolve`).
    var theme: WidgetThemeID = WidgetThemes.defaultTheme
    /// Queued +1 taps of today, per counter.
    var taps: [UUID: Int] = [:]
    var wheelSeed: UInt64 = 0
    var ring: LifeRingOption = .year

    /// The frog's day at this entry.
    var frogDay: FrogDay {
        let cal = Calendar.autoupdatingCurrent
        let spent = sidecar.timeSpent
        return FrogDay(remindersDone: sidecar.remindersDone(at: date, calendar: cal), remindersOpen: moment.dueCount,
                       overdue: moment.overdueCount, tvMinutes: spent?.tvMinutes(at: date, calendar: cal) ?? 0,
                       totalMinutes: spent?.minutes(at: date, calendar: cal) ?? 0, limitMinutes: spent?.limitMinutes,
                       newEpisodes: NewEntry.newEpisodes(moment, calendar: cal),
                       eventsLeft: moment.agenda.filter { !$0.isAllDay }.count)
    }

    var gauge: TimeGauge {
        let cal = Calendar.autoupdatingCurrent
        return TimeGauge(usedMinutes: sidecar.timeSpent?.minutes(at: date, calendar: cal) ?? 0,
                         limitMinutes: sidecar.timeSpent?.limitMinutes)
    }

    /// Episodes out today (released, not still to air).
    static func newEpisodes(_ m: WidgetMoment, calendar: Calendar) -> Int {
        m.tv.filter { i in
            guard let r = i.released else { return false }
            return r <= m.date && calendar.isDate(r, inSameDayAs: m.date)
        }.count
    }

    /// The next releases still ahead at this entry.
    var releases: [WidgetRelease] {
        let cal = Calendar.autoupdatingCurrent
        let today = cal.startOfDay(for: date)
        return sidecar.releases.filter { $0.hasTime ? $0.date > date : $0.date >= today }
    }

    /// The backlog item the wheel lands on.
    var wheelPick: WidgetItem? {
        BacklogWheel.pick(count: sidecar.backlog.count, seed: wheelSeed).map { sidecar.backlog[$0] }
    }

    /// A counter's count with the queued taps.
    func today(_ c: WidgetCounter) -> Int { c.today + (taps[c.id] ?? 0) }
}

enum NewTimeline {
    /// Entries from the snapshot's own change points plus the kind's (period starts, the next week, releases…).
    static func entries(_ kind: NewKind, style: WidgetStyleOption, ring: LifeRingOption = .year) -> Timeline<NewEntry> {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let theme = WidgetThemeRegistry.resolve(style)
        let loadedSidecar = WidgetStore.sidecar()
        let sidecar = loadedSidecar.value ?? WidgetSidecar(generatedAt: now)
        let loaded = WidgetStore.snapshot()
        guard let snapshot = loaded.value else {
            // Now Playing needs only the sidecar (and without one still offers Liked Songs): never the "Open" page
            let entry = NewEntry(date: now, moment: WidgetMoment(.empty(now), at: now, calendar: cal), sidecar: sidecar,
                                 hasData: kind == .nowPlaying, theme: theme, ring: ring)
            return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(WidgetFallback.retryEmptyAfter)))
        }
        let completed = WidgetContainer.completions()?.pendingIDs() ?? []
        // the queued +1 taps read once (not once per entry), then counted per day
        let taps = WidgetContainer.counterTaps()?.pending().map(\.tap) ?? []
        func tapDeltas(on date: Date) -> [UUID: Int] {
            var out: [UUID: Int] = [:]
            for t in taps where cal.isDate(t.at, inSameDayAs: date) { out[t.counter, default: 0] += t.delta }
            return out
        }
        // the kind's own moments: the next two days (the snapshot's midnights and changes go on for its week)
        let horizon = WidgetTimeline.nextMidnight(after: WidgetTimeline.nextMidnight(after: now, calendar: cal), calendar: cal)
        var extra = extraDates(kind, sidecar: sidecar, snapshot: snapshot, now: now, horizon: horizon, calendar: cal)
        // a theme that follows the time of day (Aurora) on the Home Screen: an entry every hour too
        if !kind.isLock, WidgetThemes.info(theme).traits.changesByHour {
            extra += WidgetAurora.hourlyDates([], now: now, calendar: cal).filter { $0 > now }
        }
        let wheel = WheelState.saved()
        let plan = WidgetTimeline.plan(snapshot, now: now, calendar: cal, limit: maxEntries, extra: extra)
        let entries = plan.dates.map { date in
            NewEntry(date: date, moment: WidgetMoment(snapshot, at: date, calendar: cal, completed: completed), sidecar: sidecar,
                     hasData: true, theme: theme, taps: tapDeltas(on: date),
                     wheelSeed: WheelState.seed(at: date, calendar: cal, saved: wheel), ring: ring)
        }
        WidgetStore.noteMemory("\(kind.rawValue) timeline")
        let origin: WidgetDataOrigin = loaded.origin == .live && loadedSidecar.origin != .cache ? .live : .cache
        let names = snapshot.imageNames.union(sidecar.imageNames)
        let locked = !WidgetPictureCheck.check(names, kind: kind.rawValue).locked.isEmpty
        return Timeline(entries: entries, policy: TodayTimeline.policy(plan, origin: origin, now: now, picturesLocked: locked))
    }

    static let maxEntries = 72

    static func extraDates(_ kind: NewKind, sidecar: WidgetSidecar, snapshot: WidgetSnapshot, now: Date, horizon: Date,
                           calendar: Calendar) -> [Date] {
        switch kind {
        case .now, .frog:
            return NowPeriod.boundaries(after: now, until: horizon, calendar: calendar)
        case .poster:
            // and each midnight: the day's film from the cinemas changes
            let midnight = WidgetTimeline.nextMidnight(after: now, calendar: calendar)
            return (sidecar.releases.map(\.date) + [midnight, horizon]).filter { $0 > now && $0 <= horizon }
        case .life, .lockLife:
            guard let life = sidecar.life else { return [] }
            let next = life.weekStart.addingTimeInterval(Double(life.weekIndex(at: now) - life.weekIndex + 1) * LifeClock.secondsPerWeek)
            return next <= horizon ? [next] : []
        case .ticker:
            // the tape moves on every 15 minutes for two hours
            return (1...8).map { now.addingTimeInterval(Double($0) * 900) }
        case .lockEvent:
            // the ring fills in the two hours before the next event, every 10 minutes
            guard let next = snapshot.events.first(where: { !$0.isAllDay && $0.start > now }) else { return [] }
            let from = max(now, next.start.addingTimeInterval(-7200))
            return stride(from: from.timeIntervalSince1970, to: next.start.timeIntervalSince1970, by: 600)
                .map { Date(timeIntervalSince1970: $0) } + [next.start]
        default:
            return []
        }
    }

    static func current(_ kind: NewKind, style: WidgetStyleOption, ring: LifeRingOption = .year) -> NewEntry {
        var entry = entries(kind, style: style, ring: ring).entries.first ?? sample(ring: ring)
        entry.theme = WidgetThemeRegistry.resolve(style)
        return entry
    }

    static func preview(_ kind: NewKind, style: WidgetStyleOption, isPreview: Bool, ring: LifeRingOption = .year) -> NewEntry {
        var entry = current(kind, style: style, ring: ring)
        if isPreview && !entry.hasData { entry = sample(ring: ring) }
        entry.theme = WidgetThemeRegistry.resolve(style)
        return entry
    }

    /// Made-up content for the gallery: no pictures (titled tiles).
    static func sample(theme: WidgetThemeID = WidgetThemes.defaultTheme, ring: LifeRingOption = .year) -> NewEntry {
        let base = TodayTimeline.sample
        let now = base.date
        let cal = Calendar.autoupdatingCurrent
        var s = WidgetSidecar(generatedAt: now)
        s.life = WidgetLife(weekIndex: 1912, weekStart: now.addingTimeInterval(-2 * 86_400), totalWeeks: 4174,
                            expectedEnd: now.addingTimeInterval(2262 * LifeClock.secondsPerWeek),
                            span: 4174 * LifeClock.secondsPerWeek)
        s.timeSpent = WidgetTimeSpent(day: cal.startOfDay(for: now), minutes: 154, tvMinutes: 95, limitMinutes: 240,
                                      top: [.init(category: "tv", title: "TV Shows", minutes: 95),
                                            .init(category: "games", title: "Games", minutes: 40),
                                            .init(category: "books", title: "Books", minutes: 19)])
        s.remindersDone = 2
        s.releases = [WidgetRelease(id: "r", kind: .episode, title: "Severance", subtitle: "S02E05 · Trojan's Horse",
                                    date: now.addingTimeInterval(26 * 3600), hasTime: true,
                                    link: ItemRoute.tvShow("tvmaze:1").string)]
        s.nowPlaying = WidgetNowPlaying(title: "Teardrop", artist: "Massive Attack", isPlaying: true,
                                        link: WidgetSnapshotBuilder.musicLink)
        s.backlog = [WidgetItem(id: "g", kind: .game, title: "Hades II", subtitle: "Switch", link: ItemRoute.game("g").string),
                     WidgetItem(id: "1", kind: .movie, title: "Paris, Texas", subtitle: "1984", link: ItemRoute.movie(1, list: nil).string)]
        s.ticker = [
            WidgetTickerRow(id: "youtube", platform: "YouTube", label: "Subscribers", value: 1240, delta: 32,
                            spark: [0, 0.2, 0.15, 0.4, 0.55, 0.7, 1], link: ItemRoute.presence("youtube").string),
            WidgetTickerRow(id: "instagram", platform: "Instagram", label: "Followers", value: 860, delta: -4,
                            spark: [0.8, 1, 0.7, 0.6, 0.5, 0.4, 0], link: ItemRoute.presence("instagram").string),
            WidgetTickerRow(id: "scholar", platform: "Google Scholar", label: "Citations", value: 312, delta: 9,
                            spark: [0, 0.1, 0.3, 0.3, 0.6, 0.9, 1], link: ItemRoute.presence("scholar").string),
        ]
        s.shelf = [WidgetItem(id: "b", kind: .book, title: "Dune", subtitle: "Frank Herbert", progress: 0.42, link: ItemRoute.book("b").string),
                   WidgetItem(id: "c", kind: .book, title: "Piranesi", subtitle: "Susanna Clarke", progress: 0.8, link: ItemRoute.book("c").string),
                   WidgetItem(id: "d", kind: .book, title: "The Overstory", subtitle: "Richard Powers", progress: 0.1,
                              link: ItemRoute.book("d").string)]
        return NewEntry(date: now, moment: base.moment, sidecar: s, hasData: true, theme: theme,
                        wheelSeed: BacklogWheel.dailySeed(now, calendar: cal), ring: ring)
    }
}

/// Every new Home Screen kind: the configured theme (or the app's default).
struct NewProvider: AppIntentTimelineProvider {
    let kind: NewKind

    func placeholder(in context: Context) -> NewEntry { NewTimeline.sample() }

    func snapshot(for configuration: StyleWidgetIntent, in context: Context) async -> NewEntry {
        NewTimeline.preview(kind, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: StyleWidgetIntent, in context: Context) async -> Timeline<NewEntry> {
        NewTimeline.entries(kind, style: configuration.style)
    }
}

/// The Lock Screen gauges: the system tints them; the configured theme (or the app's default) brings its type.
struct NewLockProvider: AppIntentTimelineProvider {
    let kind: NewKind

    func placeholder(in context: Context) -> NewEntry { NewTimeline.sample() }

    func snapshot(for configuration: StyleWidgetIntent, in context: Context) async -> NewEntry {
        NewTimeline.preview(kind, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: StyleWidgetIntent, in context: Context) async -> Timeline<NewEntry> {
        NewTimeline.entries(kind, style: configuration.style)
    }
}

/// "Weeks of life" on the Lock Screen: the ring shows the year or the life.
struct LifeLockProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NewEntry { NewTimeline.sample() }

    func snapshot(for configuration: LifeRingIntent, in context: Context) async -> NewEntry {
        NewTimeline.preview(.lockLife, style: configuration.style, isPreview: context.isPreview, ring: configuration.ring)
    }

    func timeline(for configuration: LifeRingIntent, in context: Context) async -> Timeline<NewEntry> {
        NewTimeline.entries(.lockLife, style: configuration.style, ring: configuration.ring)
    }
}
