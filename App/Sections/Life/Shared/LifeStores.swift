import Foundation
import UserNotifications
import NowfrogCore

/// The Life sections' stores, one set per process: the screens and the App Intents (Siri, Shortcuts) share them,
/// so a "+1" from Siri shows up at once in an open Counters screen.
final class LifeStores: Sendable {
    static let shared = LifeStores()

    let counters: CounterStore
    let reminders: ReminderStore
    let calendar: CalendarStore
    let subscriptions: SubscriptionStore

    private init() {
        let fm = FileManager.default
        let folders = LocalFolders(documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                                   support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        try? folders.ensureCreated()
        let calendar = Calendar.autoupdatingCurrent
        counters = CounterStore(directory: folders.url(.counters), now: { Date() }, calendar: calendar)
        reminders = ReminderStore(directory: folders.url(.reminders), now: { Date() }, calendar: calendar)
        self.calendar = CalendarStore(directory: folders.url(.calendar), now: { Date() }, calendar: calendar)
        subscriptions = SubscriptionStore(directory: folders.url(.subscriptions), now: { Date() }, calendar: calendar)
    }
}

/// Applies a section's notification plan: removes that section's pending notifications, then adds the plan.
/// Permission is asked the first time there is something to schedule.
enum LocalNotifications {
    static func apply(_ plan: [ScheduledNotification], prefix: String) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let old = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
        guard !plan.isEmpty else { return }

        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            guard granted else { return }
        case .denied:
            return
        default:
            break
        }

        let calendar = Calendar.autoupdatingCurrent
        for item in plan {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.at)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
        }
    }
}
