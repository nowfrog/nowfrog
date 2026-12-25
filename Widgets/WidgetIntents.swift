import AppIntents
import Foundation
import WidgetKit
import NowfrogCore

/// The look of a Home Screen widget (every kind has it). Cyberpunk is the default.
enum WidgetStyleOption: String, AppEnum, Sendable {
    case cyberpunk, classic, minimal, poster

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Style" }

    static var caseDisplayRepresentations: [WidgetStyleOption: DisplayRepresentation] {
        [.cyberpunk: "Cyberpunk", .classic: "Classic", .minimal: "Minimal", .poster: "Poster"]
    }
}

/// The Home Screen widget's settings (long-press › Edit Widget): its style and which parts of Today it shows.
struct TodayWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Today" }
    static var description: IntentDescription { IntentDescription("Choose the style and which parts of Today the widget shows.") }

    @Parameter(title: "Style", default: .cyberpunk)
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

/// The settings of every other Home Screen widget (Reminders, Agenda, Watch…): only the style.
struct StyleWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Style" }
    static var description: IntentDescription { IntentDescription("Choose the widget's style.") }

    @Parameter(title: "Style", default: .cyberpunk)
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
