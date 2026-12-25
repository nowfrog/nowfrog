import AppIntents
import Foundation
import WidgetKit
import NowfrogCore

/// The theme of a widget (every kind has it), chosen in Edit Widget. "App default" (the default) follows the theme
/// picked in nowfrog › Settings › Widgets (Liquid Glass until one is picked). Raw values are stored in placed widgets'
/// configurations: never rename one (the 1.0.0 widgets saved `cyberpunk`, `classic`, `minimal`, `poster`).
enum WidgetStyleOption: String, AppEnum, Sendable {
    case appDefault
    case liquidGlass, cyberpunk, notebook, terminal, swiss, pixel, aurora, impressionist, eink
    case classic, minimal, poster

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Theme" }

    static var caseDisplayRepresentations: [WidgetStyleOption: DisplayRepresentation] {
        [.appDefault: "App default",
         .liquidGlass: "Liquid Glass", .cyberpunk: "Cyberpunk", .notebook: "Notebook", .terminal: "Terminal",
         .swiss: "Swiss", .pixel: "Pixel", .aurora: "Aurora", .impressionist: "Impressionist", .eink: "E-ink",
         .classic: "Classic", .minimal: "Minimal", .poster: "Poster"]
    }

    /// The theme it names; nil for "App default".
    var themeID: WidgetThemeID? {
        switch self {
        case .appDefault: return nil
        case .liquidGlass: return .liquidGlass
        case .cyberpunk: return .cyberpunk
        case .notebook: return .notebook
        case .terminal: return .terminal
        case .swiss: return .swiss
        case .pixel: return .pixel
        case .aurora: return .aurora
        case .impressionist: return .impressionist
        case .eink: return .eink
        case .classic: return .classic
        case .minimal: return .minimal
        case .poster: return .poster
        }
    }
}

/// The Home Screen widget's settings (long-press › Edit Widget): its style and which parts of Today it shows.
struct TodayWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Today" }
    static var description: IntentDescription { IntentDescription("Choose the theme and which parts of Today the widget shows.") }

    @Parameter(title: "Theme", default: .appDefault)
    var style: WidgetStyleOption

    @Parameter(title: "Agenda", default: true)
    var agenda: Bool

    @Parameter(title: "Reminders", default: true)
    var reminders: Bool

    @Parameter(title: "Watch (TV and film)", default: true)
    var watch: Bool

    @Parameter(title: "Read", default: true)
    var read: Bool

    @Parameter(title: "Play", default: true)
    var play: Bool

    @Parameter(title: "Listen", default: true)
    var listen: Bool

    @Parameter(title: "RSS, renewals and Social", default: true)
    var footer: Bool

    init() {}

    var sections: WidgetSections {
        WidgetSections(agenda: agenda, reminders: reminders, watch: watch, read: read, play: play, listen: listen,
                       footer: footer)
    }
}

/// The settings of every other widget (Reminders, Agenda, Watch…, the Lock Screen's Up Next): only the theme.
struct StyleWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Theme" }
    static var description: IntentDescription { IntentDescription("Choose the widget's theme, or follow the app's default.") }

    @Parameter(title: "Theme", default: .appDefault)
    var style: WidgetStyleOption

    init() {}
}

/// The check circle next to a reminder. Reminders live in the app's own files, which an extension cannot reach,
/// so this queues the check-off in the App Group (one file each, `WidgetCompletionQueue`) and pings the app if it
/// is running; the widget hides the reminder at once, and the app completes it in Reminders (repeating ones move to
/// their next date) as soon as it runs.
struct CompleteReminderIntent: AppIntent {
    static var title: LocalizedStringResource { "Complete Reminder" }
    static var description: IntentDescription { IntentDescription("Checks off a reminder shown in a nowfrog widget.") }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Reminder")
    var reminderID: String

    init() {}

    init(id: UUID) {
        reminderID = id.uuidString
    }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: reminderID), let queue = WidgetContainer.completions() else { return .result() }
        try queue.enqueue(id)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(WidgetCompletionQueue.darwinNotification as CFString),
                                             nil, nil, true)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
