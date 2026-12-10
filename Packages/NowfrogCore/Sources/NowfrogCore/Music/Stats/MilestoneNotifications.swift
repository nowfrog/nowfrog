import Foundation

// Milestone notifications (SF `core/stats/milestoneNotifications.ts`): one local notification when a check finds new
// milestones, also with the app in the background while music plays. With the app active it does not fire: the
// celebration is already on screen. Several milestones together = one notification («100 ore di musica e altri 2»).
// Needs the phone's permission and the Settings › Stats switch on. Pure logic: permission, app state and delivery come
// from outside (the app's notification centre).

/// Notification permission: `granted` (also provisional), `denied`, `undetermined` (never asked), `unavailable` (no
/// notification support: everything silent).
public enum NotificationPermission: String, Sendable, CaseIterable {
    case granted, denied, undetermined, unavailable
}

/// Text of a notification.
public struct NotificationContent: Equatable, Sendable {
    public var title: String
    public var body: String
    public init(title: String, body: String) { self.title = title; self.body = body }
}

public enum MilestoneNotifications {
    /// Saved switch: on unless `"0"` (missing = on, valid with the permission granted).
    public static func milestoneNotificationsOn(_ raw: String?) -> Bool { raw != "0" }

    /// Value shown by the switch: on only with the permission granted and the choice not off.
    public static func notificationsSwitchValue(_ permission: NotificationPermission, _ raw: String?) -> Bool {
        permission == .granted && milestoneNotificationsOn(raw)
    }

    /// The Profile card asking for the permission: only if it was never asked and has had no answer yet.
    public static func shouldOfferNotifications(_ permission: NotificationPermission, prompted: String?) -> Bool {
        permission == .undetermined && prompted != "1"
    }

    /// Text of the notification for a check's milestones: with one «Nuovo traguardo!» / «Hai ascoltato 100 ore di
    /// musica»; with more kinds the most important (like the celebration: per kind the highest step) and «e altri N»,
    /// where N counts only different kinds. nil without milestones.
    public static func milestoneNotificationContent(_ ms: [Milestone], translator: SFTranslator) -> NotificationContent? {
        let plan = Celebrations.celebrationPlan(ms)
        guard let top = plan.shown.first else { return nil }
        let others = plan.shown.count - 1 + plan.rest.count
        if others == 0 {
            return NotificationContent(title: translator.t("stats.notification.title", ["count": 1]),
                                       body: translator.t("stats.notification.\(top.kind.rawValue)", ["count": .number(Double(top.value))]))
        }
        // short milestone name («100 ore di musica»), no emoji
        let name = Milestones.milestoneName(top, translator: translator)
        return NotificationContent(title: translator.t("stats.notification.title", ["count": .number(Double(others + 1))]),
                                   body: translator.t("stats.notification.group", ["count": .number(Double(others)), "milestone": .string(name)]))
    }
}

/// Dependencies of the notifier (SF `MilestoneNotifierDeps`): the platform side lives in the app.
public struct MilestoneNotifierDeps: Sendable {
    public var settings: any StatsSettingsStore
    /// Current permission (without asking).
    public var permission: @Sendable () async -> NotificationPermission
    /// The app is active (foreground): the celebration is already on screen, no notification.
    public var isActive: @Sendable () async -> Bool
    /// Shows the local notification now.
    public var present: @Sendable (NotificationContent) async throws -> Void

    public init(settings: any StatsSettingsStore, permission: @escaping @Sendable () async -> NotificationPermission,
                isActive: @escaping @Sendable () async -> Bool, present: @escaping @Sendable (NotificationContent) async throws -> Void) {
        self.settings = settings; self.permission = permission; self.isActive = isActive; self.present = present
    }
}

/// Delivery of the milestone notifications (SF `createMilestoneNotifier`).
public struct MilestoneNotifier: Sendable {
    public let deps: MilestoneNotifierDeps
    public let translator: @Sendable () -> SFTranslator
    /// nowfrog: also with the app active (the celebration on screen does not replace it: the milestone stays in
    /// Notification Center). false = Spotifrog's behaviour.
    public let presentWhileActive: Bool

    /// `translator` is read at every notification (current language).
    public init(_ deps: MilestoneNotifierDeps, translator: @escaping @Sendable () -> SFTranslator, presentWhileActive: Bool = false) {
        self.deps = deps
        self.translator = translator
        self.presentWhileActive = presentWhileActive
    }

    /// One notification for a check's milestones, if the app is not active (unless `presentWhileActive`), the switch is
    /// on and the permission granted. true if it was sent.
    public func notify(_ ms: [Milestone]) async throws -> Bool {
        guard let content = MilestoneNotifications.milestoneNotificationContent(ms, translator: translator()) else { return false }
        if !presentWhileActive, await deps.isActive() { return false }
        let raw = try await deps.settings.setting(StatsSettingKeys.milestoneNotifications)
        if !MilestoneNotifications.milestoneNotificationsOn(raw) { return false }
        if await deps.permission() != .granted { return false }
        // the app may have become active during the reads
        if !presentWhileActive, await deps.isActive() { return false }
        try await deps.present(content)
        return true
    }
}
