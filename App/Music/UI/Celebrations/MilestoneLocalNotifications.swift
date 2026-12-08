import Foundation
import NowfrogCore
import UIKit
import UserNotifications

/// Milestone notifications on the phone (SF `platform/notifications.ts`): LOCAL notifications only (free Apple ID, no
/// push entitlement). When to send them, their text and the switch live in NowfrogCore (`MilestoneNotifications`);
/// here permission, delivery and removal. Every request carries the `music.milestone.` identifier prefix, so the
/// celebration removes only its own notifications (nowfrog's Life sections send theirs too). Tapping one opens the
/// app: becoming active starts the celebration (CelebrationQueue), no response handler is needed.
/// Not actor-isolated: the notifier and the system call these off the main actor.
enum MilestoneLocalNotifications {
    static let prefix = "music.milestone."

    /// The notifier's platform side: settings, permission, app state and immediate delivery.
    static func notifierDeps(settings: any StatsSettingsStore) -> MilestoneNotifierDeps {
        MilestoneNotifierDeps(settings: settings,
                              permission: { await MilestoneLocalNotifications.permission() },
                              isActive: { await MilestoneLocalNotifications.appIsActive() },
                              present: { content in try await MilestoneLocalNotifications.present(content) })
    }

    /// Current permission, without asking; provisional and ephemeral count as granted.
    static func permission() async -> NotificationPermission {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return toPermission(settings.authorizationStatus)
    }

    /// Asks for the permission (alerts and sounds, no badge) with the app in the foreground: from the Profile card or
    /// the Settings switch, never at launch. Already decided: iOS does not ask and answers at once.
    static func request() async -> NotificationPermission {
        let center = UNUserNotificationCenter.current()
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            // the answer is read back below either way
        }
        return await permission()
    }

    static func toPermission(_ status: UNAuthorizationStatus) -> NotificationPermission {
        switch status {
        case .authorized, .provisional, .ephemeral: .granted
        case .notDetermined: .undetermined
        case .denied: .denied
        @unknown default: .denied
        }
    }

    static func appIsActive() async -> Bool {
        await MainActor.run { UIApplication.shared.applicationState == .active }
    }

    /// Immediate local notification, without sound: music is playing.
    static func present(_ content: NotificationContent) async throws {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.threadIdentifier = "music.milestones"
        let request = UNNotificationRequest(identifier: prefix + UUID().uuidString, content: body, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    /// Removes the delivered milestone notifications from Notification Center: the celebration on screen replaces
    /// them. Only this prefix (other sections' notifications stay).
    static func dismissDelivered() async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let ids = delivered.map { $0.request.identifier }.filter { $0.hasPrefix(prefix) }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
}
