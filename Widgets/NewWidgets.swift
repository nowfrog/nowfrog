import SwiftUI
import WidgetKit
import NowfrogCore

// The newer widget kinds. Home Screen: Now (changes with the time of day), Weeks of life, Time today, Poster,
// Frog, Tap counters, Now playing, Presence ticker, Shelf and Backlog wheel. Lock Screen: Weeks of life (year or
// life ring), Time today and Next event gauges. They read Today's snapshot plus the sidecar (`WidgetSidecar`) and
// draw the widget themes (`NewShell`, `NewLook`): the theme picked in Edit Widget, else the app's default.

enum NewKind: String, CaseIterable, Sendable {
    case now, life, timeSpent, poster, frog, tapCounters, nowPlaying, ticker, shelf, wheel
    case lockLife, lockTime, lockEvent

    var kindID: String { "com.nowfrog.widgets." + rawValue }

    var displayName: String {
        switch self {
        case .now: return "Now"
        case .life, .lockLife: return "Weeks of Life"
        case .timeSpent, .lockTime: return "Time Today"
        case .poster: return "Coming Out"
        case .frog: return "Frog"
        case .tapCounters: return "Tap Counters"
        case .nowPlaying: return "Now Playing"
        case .ticker: return "Presence Ticker"
        case .shelf: return "Shelf"
        case .wheel: return "Backlog Wheel"
        case .lockEvent: return "Next Event"
        }
    }

    var summary: String {
        switch self {
        case .now: return "Changes with the day: your morning agenda, what's next, tonight's episode, and a gentle nudge at night."
        case .life: return "Your life in weeks, with this week lit up."
        case .timeSpent: return "Today's time on TV, films, games, books and more against your daily limit."
        case .poster: return "The next episode or film coming out, with a countdown."
        case .frog: return "A pixel frog that reacts to your day."
        case .tapCounters: return "Your counters with a +1 button."
        case .nowPlaying: return "What's playing in nowfrog Music, with play and pause; large adds the progress, previous, next and shuffle."
        case .ticker: return "Your followers and citations, with the trend and the change."
        case .shelf: return "The books you're reading, on a shelf, with your progress."
        case .wheel: return "Can't choose? Spin for a game or film from your backlog."
        case .lockLife: return "The year or your life as a ring."
        case .lockTime: return "Today's time against your daily limit."
        case .lockEvent: return "A ring that fills as your next event gets close."
        }
    }

    var families: [WidgetFamily] {
        switch self {
        case .now, .life, .poster, .shelf: return HomeFamilies.all
        case .timeSpent, .frog, .tapCounters, .ticker, .wheel: return [.systemSmall, .systemMedium, .systemLarge]
        case .nowPlaying: return [.systemSmall, .systemMedium, .systemLarge]
        case .lockLife, .lockTime: return [.accessoryCircular, .accessoryRectangular, .accessoryInline]
        case .lockEvent: return [.accessoryCircular, .accessoryRectangular, .accessoryInline]
        }
    }

    /// Full-bleed pictures (Poster, Now playing): their widgets turn the system margins off and pad their own text
    /// by `widgetInsets`; every other new kind keeps the margins and is laid out by `MeasuredPage`.
    var isFullBleed: Bool { self == .poster || self == .nowPlaying }

    /// The Lock Screen gauges.
    var isLock: Bool { self == .lockLife || self == .lockTime || self == .lockEvent }

    /// The cover behind the Classic and Poster backgrounds.
    func hero(_ e: NewEntry) -> WidgetItem? {
        switch self {
        case .wheel: return e.wheelPick
        case .shelf: return e.sidecar.shelf.first
        case .now: return e.moment.tv.first ?? e.moment.movie
        default: return nil
        }
    }

    @MainActor var configuration: some WidgetConfiguration {
        AppIntentConfiguration(kind: kindID, intent: StyleWidgetIntent.self, provider: NewProvider(kind: self)) { entry in
            NewHomeView(kind: self, entry: entry)
        }
        .configurationDisplayName(displayName)
        .description(summary)
        .supportedFamilies(families)
    }

    /// The Lock Screen gauges: the theme brings its type (the system tints them).
    @MainActor var lockConfiguration: some WidgetConfiguration {
        AppIntentConfiguration(kind: kindID, intent: StyleWidgetIntent.self, provider: NewLockProvider(kind: self)) { entry in
            NewLockView(kind: self, entry: entry)
        }
        .configurationDisplayName(displayName)
        .description(summary)
        .supportedFamilies(families)
    }
}

// MARK: - Widgets

struct NowWidget: Widget { var body: some WidgetConfiguration { NewKind.now.configuration } }
struct LifeWeeksWidget: Widget { var body: some WidgetConfiguration { NewKind.life.configuration } }
struct TimeTodayWidget: Widget { var body: some WidgetConfiguration { NewKind.timeSpent.configuration } }
struct ComingOutWidget: Widget { var body: some WidgetConfiguration { NewKind.poster.configuration.contentMarginsDisabled() } }
struct FrogWidget: Widget { var body: some WidgetConfiguration { NewKind.frog.configuration } }
struct TapCountersWidget: Widget { var body: some WidgetConfiguration { NewKind.tapCounters.configuration } }
struct NowPlayingWidget: Widget { var body: some WidgetConfiguration { NewKind.nowPlaying.configuration.contentMarginsDisabled() } }
struct TickerWidget: Widget { var body: some WidgetConfiguration { NewKind.ticker.configuration } }
struct ShelfWidget: Widget { var body: some WidgetConfiguration { NewKind.shelf.configuration } }
struct BacklogWheelWidget: Widget { var body: some WidgetConfiguration { NewKind.wheel.configuration } }

struct LifeLockWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: NewKind.lockLife.kindID, intent: LifeRingIntent.self, provider: LifeLockProvider()) { entry in
            NewLockView(kind: .lockLife, entry: entry)
        }
        .configurationDisplayName(NewKind.lockLife.displayName)
        .description(NewKind.lockLife.summary)
        .supportedFamilies(NewKind.lockLife.families)
    }
}

struct TimeLockWidget: Widget { var body: some WidgetConfiguration { NewKind.lockTime.lockConfiguration } }
struct EventLockWidget: Widget { var body: some WidgetConfiguration { NewKind.lockEvent.lockConfiguration } }

/// Every new kind (a bundle holds at most ten widgets per block, hence the three groups).
struct NewWidgets: WidgetBundle {
    var body: some Widget {
        NewHomeWidgetsA().body
        NewHomeWidgetsB().body
        NewLockWidgets().body
    }
}

struct NewHomeWidgetsA: WidgetBundle {
    var body: some Widget {
        NowWidget()
        LifeWeeksWidget()
        TimeTodayWidget()
        ComingOutWidget()
        FrogWidget()
    }
}

struct NewHomeWidgetsB: WidgetBundle {
    var body: some Widget {
        TapCountersWidget()
        NowPlayingWidget()
        TickerWidget()
        ShelfWidget()
        BacklogWheelWidget()
    }
}

struct NewLockWidgets: WidgetBundle {
    var body: some Widget {
        LifeLockWidget()
        TimeLockWidget()
        EventLockWidget()
    }
}
