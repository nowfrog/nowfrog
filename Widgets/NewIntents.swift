import AppIntents
import Foundation
import WidgetKit
import NowfrogCore

// The new widgets' buttons and settings. Each write goes where the app picks it up and applies it through its own
// stores (a tap file in the App Group, as the reminder check-offs do): a widget never writes the sections' files.
// Play/Pause (`ToggleMusicPlaybackIntent`, App/Widgets) is an audio playback intent and runs in the app itself.

/// "+1" on a counter: queued in `Widgets/CounterTaps/` with the time of the tap; the app adds it with
/// `CounterStore.add(_:to:at:)` at once if it is running, else when it next opens. The widget counts queued taps in.
struct WidgetCounterPlusIntent: AppIntent {
    static var title: LocalizedStringResource { "Add One to Counter" }
    static var description: IntentDescription { IntentDescription("Adds one to a counter shown in a nowfrog widget.") }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Counter")
    var counterID: String

    init() {}

    init(id: UUID) {
        counterID = id.uuidString
    }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: counterID), let queue = WidgetContainer.counterTaps() else { return .result() }
        try queue.enqueue(id)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(WidgetCounterTapQueue.darwinNotification as CFString),
                                             nil, nil, true)
        WidgetCenter.shared.reloadTimelines(ofKind: NewKind.tapCounters.kindID)
        return .result()
    }
}

/// The wheel's seed: the widget's own state, not user data.
struct WheelState: Codable, Equatable, Sendable {
    var seed: UInt64
    /// "yyyy-MM-dd" of the re-roll: a new day starts from the day's own seed again.
    var day: String

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The seed to use at `date`: today's re-roll if there is one, else the day's own.
    static func seed(at date: Date, calendar: Calendar) -> UInt64 {
        seed(at: date, calendar: calendar, saved: saved())
    }

    /// The file as the widget last wrote it (read once per timeline, not once per entry).
    static func saved() -> WheelState? {
        guard let url = WidgetContainer.wheelURL(), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WheelState.self, from: data)
    }

    static func seed(at date: Date, calendar: Calendar, saved: WheelState?) -> UInt64 {
        if let s = saved, s.day == dayKey(date, calendar: calendar) { return s.seed }
        return BacklogWheel.dailySeed(date, calendar: calendar)
    }
}

/// "Spin": picks another game or film from the backlog and the watchlist.
struct SpinWheelIntent: AppIntent {
    static var title: LocalizedStringResource { "Spin the Backlog Wheel" }
    static var description: IntentDescription { IntentDescription("Picks another game or film from your backlog.") }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let count = WidgetStore.sidecar().value?.backlog.count ?? 0
        let next = BacklogWheel.reroll(WheelState.seed(at: now, calendar: cal), count: count)
        if let url = WidgetContainer.wheelURL() {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let state = WheelState(seed: next, day: WheelState.dayKey(now, calendar: cal))
            try JSONEncoder().encode(state).write(to: url, options: WidgetFileProtection.data)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: NewKind.wheel.kindID)
        return .result()
    }
}

/// What the Lock Screen ring of "Weeks of life" shows.
enum LifeRingOption: String, AppEnum, Sendable {
    case year, life

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Ring" }

    static var caseDisplayRepresentations: [LifeRingOption: DisplayRepresentation] {
        [.year: "This year", .life: "Life"]
    }
}

struct LifeRingIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Weeks of Life" }
    static var description: IntentDescription { IntentDescription("Choose the theme and whether the ring shows the year or your life.") }

    @Parameter(title: "Theme", default: .appDefault)
    var style: WidgetStyleOption

    @Parameter(title: "Ring", default: .year)
    var ring: LifeRingOption

    init() {}
}
