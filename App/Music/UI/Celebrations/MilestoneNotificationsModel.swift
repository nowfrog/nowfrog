import Foundation
import NowfrogCore
import Observation
import UIKit

/// Milestone notifications for the screens (SF `state/milestoneNotifications.ts`): the Profile card asking for the
/// permission (the first time, in the foreground, never at launch) and the Settings › Stats switch. Permission and
/// settings are read again by the screens (`refresh`) and every time the app becomes active (the permission can change
/// in iOS Settings). Delivery is in `MilestoneLocalNotifications`.
@MainActor
@Observable
final class MilestoneNotificationsModel {
    /// SF `SETTING_NOTIFICATIONS_PROMPTED`: answer to the Profile card (not in the backup, like SF).
    nonisolated static let promptedKey = "stats.notificationsPrompted"

    /// true after the first read.
    private(set) var loaded = false
    private(set) var permission: NotificationPermission = .unavailable
    /// Saved switch (`stats.milestoneNotifications`): `"0"` off, missing on.
    private(set) var setting: String?
    /// Answer to the Profile card (`stats.notificationsPrompted`).
    private(set) var prompted: String?
    /// The permission is denied and the switch was turned on: the alert pointing to iOS Settings.
    var showDenied = false

    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let toast: ToastCenter
    @ObservationIgnored private var active: NSObjectProtocol?

    /// Notifications can be used (the permission was read).
    var available: Bool { permission != .unavailable }
    /// Show the Profile card asking for the permission.
    var offer: Bool { loaded && MilestoneNotifications.shouldOfferNotifications(permission, prompted: prompted) }
    /// Value of the Settings switch: on only with the permission granted and the choice not off.
    var on: Bool { MilestoneNotifications.notificationsSwitchValue(permission, setting) }
    /// The Settings switch is shown (SF `loaded && available`).
    var showSwitch: Bool { loaded && available }

    init(library: MusicLibrary, toast: ToastCenter) {
        self.library = library
        self.toast = toast
        active = Self.observeActive { [weak self] in
            let model = self
            Task { await model?.refresh() }
        }
    }

    /// Reads permission and settings again.
    func refresh() async {
        let library = self.library
        let permission = await MilestoneLocalNotifications.permission()
        do {
            let setting = try await library.setting(StatsSettingKeys.milestoneNotifications)
            let prompted = try await library.setting(Self.promptedKey)
            self.permission = permission
            self.setting = setting
            self.prompted = prompted
            loaded = true
        } catch {
            // the next screen opening or return to the foreground reads again
        }
    }

    /// Answer to the Profile card: «Turn On» asks for the permission (in the foreground), «Not Now» closes it. The card
    /// disappears at once and never comes back.
    func answer(allow: Bool) async {
        prompted = "1"
        await save(Self.promptedKey, "1")
        guard allow else { return }
        let permission = await MilestoneLocalNotifications.request()
        self.permission = permission
        // «Turn On» also turns the switch on (e.g. off in a restored backup)
        if permission == .granted && setting == "0" {
            setting = "1"
            await save(StatsSettingKeys.milestoneNotifications, "1")
        }
    }

    /// The «Milestone Notifications» switch. Off: `"0"` is saved. On: a permission never asked is asked now (in the
    /// foreground); a denied one shows an alert pointing to iOS Settings and the switch stays off.
    func setOn(_ on: Bool) async {
        guard on else {
            setting = "0"
            await save(StatsSettingKeys.milestoneNotifications, "0")
            return
        }
        var current = permission
        if current == .undetermined {
            current = await MilestoneLocalNotifications.request()
            // the permission was asked: the Profile card is no longer needed
            permission = current
            prompted = "1"
            await save(Self.promptedKey, "1")
        }
        if current == .denied {
            showDenied = true
            return
        }
        guard current == .granted else { return }
        setting = "1"
        await save(StatsSettingKeys.milestoneNotifications, "1")
    }

    /// Opens nowfrog's page in iOS Settings (the denied alert).
    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// Saves a setting; an error shows a toast and reads the saved state again.
    private func save(_ key: String, _ value: String) async {
        let library = self.library
        do {
            try await library.setSetting(key, value)
        } catch {
            toast.show(SFText.t("settings.stats.notificationsFailed"), symbol: "exclamationmark.triangle")
            await refresh()
        }
    }

    nonisolated private static func observeActive(_ run: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { run() }
        }
    }
}
