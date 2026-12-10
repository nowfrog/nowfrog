import Foundation
import UserNotifications
import NowfrogCore

/// An answer to "Did your salary arrive?" from a notification.
struct IncomeNotificationAnswer: Sendable {
    enum Kind: Sendable { case yes, edit, notYet }
    let kind: Kind
    let incomeId: UUID
    let period: String
}

/// "Did your salary arrive?" local notifications with Yes / Edit amount / Not yet. Yes and Not yet run without opening
/// the app but only once the phone is unlocked (the Finance files have complete protection); Edit amount opens the app
/// on the confirmation sheet. Identifiers start with `income.` so only these are replaced. Not actor-isolated: the
/// system calls the delegate off the main actor.
enum FinanceIncomeNotifications {
    static let category = "finance.income"
    static let yesAction = "finance.income.yes"
    static let editAction = "finance.income.edit"
    static let notYetAction = "finance.income.notyet"

    /// Kept alive here (AppNotifications keeps it too).
    nonisolated(unsafe) private static var delegate: FinanceNotificationDelegate?

    /// Registers the actions and the tap handler with the app's notification delegate (AppNotifications). Called once
    /// while the app launches (before a tapped action is delivered).
    @MainActor static func install(handler: @escaping @Sendable (IncomeNotificationAnswer) async -> Void) {
        guard delegate == nil else { return }
        let d = FinanceNotificationDelegate(handler: handler)
        delegate = d
        AppNotifications.shared.setResponder(category) { center, response in
            await d.userNotificationCenter(center, didReceive: response)
        }
        Task { await registerCategory() }
    }

    /// Adds the income category to whatever categories the app already has.
    private static func registerCategory() async {
        let center = UNUserNotificationCenter.current()
        let yes = UNNotificationAction(identifier: yesAction, title: "Yes, it arrived", options: [.authenticationRequired])
        let edit = UNNotificationAction(identifier: editAction, title: "Edit amount", options: [.foreground])
        let later = UNNotificationAction(identifier: notYetAction, title: "Not yet", options: [.authenticationRequired])
        let income = UNNotificationCategory(identifier: category, actions: [yes, edit, later], intentIdentifiers: [],
                                            hiddenPreviewsBodyPlaceholder: "Finance", options: [])
        var all = await center.notificationCategories().filter { $0.identifier != category }
        all.insert(income)
        center.setNotificationCategories(all)
    }

    /// Replaces the pending income notifications with the plan, and clears delivered ones that were answered.
    /// Permission is asked the first time there is something to schedule.
    static func apply(_ plan: [IncomeNotification], open: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let prefix = IncomePlanner.notificationPrefix
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
        let delivered = await center.deliveredNotifications().map(\.request).filter { $0.identifier.hasPrefix(prefix) }
        let answered = delivered.filter { r in
            let info = r.content.userInfo
            let key = "\(info["incomeId"] as? String ?? ""):\(info["period"] as? String ?? "")"
            return !open.contains(key)
        }.map(\.identifier)
        if !answered.isEmpty { center.removeDeliveredNotifications(withIdentifiers: answered) }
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
            content.categoryIdentifier = category
            content.threadIdentifier = category
            content.userInfo = ["incomeId": item.incomeId.uuidString, "period": item.period]
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.at)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
        }
    }
}

/// Taps and actions on the income notifications, forwarded by AppNotifications (which also shows every notification
/// while the app is open). Other sections' notifications: a tap just opens the app.
final class FinanceNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    let handler: @Sendable (IncomeNotificationAnswer) async -> Void

    init(handler: @escaping @Sendable (IncomeNotificationAnswer) async -> Void) {
        self.handler = handler
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        guard content.categoryIdentifier == FinanceIncomeNotifications.category,
              let idText = content.userInfo["incomeId"] as? String, let id = UUID(uuidString: idText),
              let period = content.userInfo["period"] as? String else { return }
        let kind: IncomeNotificationAnswer.Kind
        switch response.actionIdentifier {
        case FinanceIncomeNotifications.yesAction: kind = .yes
        case FinanceIncomeNotifications.notYetAction: kind = .notYet
        case FinanceIncomeNotifications.editAction, UNNotificationDefaultActionIdentifier: kind = .edit
        default: return
        }
        await handler(IncomeNotificationAnswer(kind: kind, incomeId: id, period: period))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.categoryIdentifier == FinanceIncomeNotifications.category ? [.banner, .list, .sound] : []
    }
}
