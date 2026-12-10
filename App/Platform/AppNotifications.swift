import Foundation
import UserNotifications

/// The app's single notification-centre delegate, installed while the app launches. Every local notification (Music
/// milestones, Finance, the Life sections' reminders) is also shown while the app is open: banner, Notification Center
/// list and sound. Taps and actions go to the sections that registered a handler (Finance's income actions).
/// Not actor-isolated: the system calls the delegate off the main actor.
final class AppNotifications: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = AppNotifications()

    typealias Responder = @Sendable (UNUserNotificationCenter, UNNotificationResponse) async -> Void

    private let lock = NSLock()
    private var responders: [String: Responder] = [:]

    /// Becomes the notification centre's delegate (it holds it weakly: `shared` keeps it alive). Call at launch, before
    /// a tapped notification is delivered.
    static func install() {
        UNUserNotificationCenter.current().delegate = shared
    }

    /// A section that answers taps and actions (`didReceive`), under its own name (a second one replaces it);
    /// presentation is decided here for every notification.
    func setResponder(_ name: String, _ responder: @escaping Responder) {
        lock.lock()
        defer { lock.unlock() }
        responders[name] = responder
    }

    private var current: [Responder] {
        lock.lock()
        defer { lock.unlock() }
        return Array(responders.values)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        for responder in current {
            await responder(center, response)
        }
    }
}
