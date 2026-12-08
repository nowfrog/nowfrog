import NowfrogCore
import SwiftUI

/// Settings sheet of the Spotifrog world (SF `settings.tsx` on `GroupedList`): group titles 13/600 uppercase, rows
/// 16/600. Appearance, Downloads, Recommendations, Backup, Export and Statistics (milestones, Wrapped preview), in
/// Spotifrog's order; the sheet has its own toast host (it covers the world's). Playback (transitions) belongs to the
/// AutoMix phase and slots in before Appearance.
struct MusicSettingsSheet: View {
    let ui: MusicUI
    @State private var dislikes = 0
    @State private var confirmReset = false
    @State private var ops = SettingsOperations()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                PlaybackGroup(playback: ui.playback)
                AppearanceGroup(appearance: ui.appearance)
                DownloadsGroup(ui: ui)
                Section {
                    LabeledContent { Text("\(dislikes)").monospacedDigit() } label: { row(SFText.t("settings.recommendations.dislikedCount")) }
                    SettingsActionRow(label: SFText.t("settings.recommendations.reset"), destructive: true, busy: ops.busy == .dislikes,
                                      disabled: ops.busy != nil || dislikes == 0) { confirmReset = true }
                } header: { group(SFText.t("settings.recommendations.title")) }

                BackupGroup(ui: ui, ops: ops)
                ExportGroup(ui: ui, ops: ops)

                StatsSettingsGroup(ui: ui)
            }
            .navigationTitle(SFText.t("nav.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(SFText.t("common.close"))
                }
            }
            .alert(SFText.t("settings.recommendations.resetConfirm.title"), isPresented: $confirmReset) {
                Button(SFText.t("common.cancel"), role: .cancel) {}
                Button(SFText.t("settings.recommendations.resetAction"), role: .destructive) {
                    ops.run(.dislikes, toast: ui.toast) {
                        try await ui.music.library.clearDislikes()
                        ui.toast.show(SFText.t("settings.recommendations.resetDone"), symbol: "hand.thumbsup")
                    }
                }
            } message: { Text(SFText.t("settings.recommendations.resetConfirm.message")) }
        }
        .toastHost(ui.toast)
        .task(id: ui.version) { dislikes = (try? await ui.music.library.dislikeCount()) ?? 0 }
    }

    private func row(_ text: String) -> some View { Text(text).font(.sf(16, weight: .semibold)) }
    private func group(_ text: String) -> some View { Text(text.uppercased()).font(.sf(13, weight: .semibold)) }
}

/// Appearance (SF AppearanceGroup): the five effect switches and the intensity slider, Subtle ↔ Spectacular; the
/// slider follows the finger while dragging, the store saves 400 ms after the last change.
private struct AppearanceGroup: View {
    let appearance: MusicAppearance
    @State private var dragValue: Double?
    @Environment(\.colorScheme) private var scheme

    private static let rows: [(Appearance.Flag, String)] = [
        (.aurora, "settings.appearance.aurora"), (.glass, "settings.appearance.glass"), (.coverPulse, "settings.appearance.coverPulse"),
        (.waves, "settings.appearance.waves"), (.fullCover, "settings.appearance.fullCover"),
    ]

    var body: some View {
        let shown = dragValue ?? appearance.appearance.intensity
        Section {
            ForEach(Self.rows, id: \.0) { flag, key in
                Toggle(isOn: Binding(get: { appearance.appearance[flag] }, set: { appearance.set(flag, $0) })) {
                    Text(SFText.t(key)).font(.sf(16, weight: .semibold)).lineLimit(2)
                }
                .tint(SFTheme.accent(scheme))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(SFText.t("settings.appearance.intensity")).font(.sf(16, weight: .semibold))
                HStack {
                    Text(SFText.t("settings.appearance.sober"))
                    Spacer()
                    Text(SFText.t("settings.appearance.spectacular"))
                }
                .font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme))
                .accessibilityHidden(true)
                Slider(value: Binding(get: { shown }, set: { v in
                    if dragValue != nil { dragValue = v }
                    appearance.setIntensity(v)
                }), in: 0...1) { editing in dragValue = editing ? shown : nil }
                .tint(SFTheme.accent(scheme))
                .accessibilityLabel(SFText.t("settings.appearance.intensityLabel"))
                .accessibilityValue(Self.spoken(shown))
            }
            .padding(.vertical, 4)
        } header: {
            Text(SFText.t("settings.appearance.title").uppercased()).font(.sf(13, weight: .semibold))
        } footer: {
            Text(SFText.t("settings.appearance.footer")).font(.sf(13)).lineSpacing(2)
        }
    }

    static func spoken(_ v: Double) -> String {
        if v <= 0.15 { return SFText.t("settings.appearance.sober") }
        if v >= 0.85 { return SFText.t("settings.appearance.spectacular") }
        return SFText.t("settings.appearance.spokenPercent", ["percent": .string(String(Int((v * 100).rounded())))])
    }
}

/// Downloads (SF settings.tsx): space used by downloaded songs, free space on the phone, the queue pause for space,
/// Remove All Downloads (confirmed). Re-read when downloads are added or removed.
private struct DownloadsGroup: View {
    let ui: MusicUI
    @State private var used: Int64?
    @State private var count = 0
    @State private var free: Double?
    @State private var confirm = false
    @State private var busy = false
    @Environment(\.colorScheme) private var scheme

    private var store: DownloadsStore { ui.downloads }

    var body: some View {
        Section {
            LabeledContent {
                Text(used.map { StorageLabels.format(Double($0), SFText.translator) } ?? "…").monospacedDigit()
            } label: { label(SFText.t("settings.downloads.downloaded")) }
            if let free, free.isFinite {
                LabeledContent { Text(StorageLabels.format(free, SFText.translator)).monospacedDigit() } label: {
                    label(SFText.t("settings.downloads.free"))
                }
            }
            if store.pause.reason == .space {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        label(SFText.t("settings.downloads.paused"))
                        Text(pauseText).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme))
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            Button(role: .destructive) { confirm = true } label: {
                HStack {
                    label(SFText.t("settings.downloads.removeAll"))
                    if busy { Spacer(); ProgressView() }
                }
            }
            .disabled(busy || used == nil || count == 0)
        } header: {
            Text(SFText.t("settings.downloads.title").uppercased()).font(.sf(13, weight: .semibold))
        }
        .alert(SFText.t("settings.downloads.removeConfirm.title"), isPresented: $confirm) {
            Button(SFText.t("common.cancel"), role: .cancel) {}
            Button(SFText.t("common.remove"), role: .destructive) {
                busy = true
                Task {
                    if await store.removeAll() { ui.toast.show(SFText.t("settings.downloads.removed"), symbol: "trash") }
                    busy = false
                }
            }
        } message: { Text(SFText.t("settings.downloads.removeConfirm.message")) }
        .task(id: store.listVersion) { await refresh() }
    }

    private var pauseText: String {
        if let missing = store.pause.missingBytes, missing > 0 {
            return SFText.t("settings.downloads.noSpaceNeed", ["size": .string(StorageLabels.format(Double(missing), SFText.translator))])
        }
        return SFText.t("settings.downloads.noSpace")
    }

    private func refresh() async {
        used = try? await ui.music.library.downloadedBytes()
        count = (try? await ui.music.library.downloads().count) ?? 0
        free = ui.music.tracksFolder.availableBytes()
    }

    private func label(_ text: String) -> some View { Text(text).font(.sf(16, weight: .semibold)) }
}

/// Stats (SF StatsGroup): the «Milestone Notifications» switch (once the permission was read; on only with the
/// permission granted, see `MilestoneNotificationsModel`) and «Wrapped preview» (tries the year in review outside the
/// December – 15 January window: always opens the current year).
private struct StatsSettingsGroup: View {
    let ui: MusicUI
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let model = ui.milestoneNotifications
        let label = SFText.t("settings.stats.milestoneNotifications")
        let footer = model.showSwitch
            ? SFText.t("settings.stats.notificationsFooter") + " " + SFText.t("settings.stats.footer")
            : SFText.t("settings.stats.footer")
        Section {
            if model.showSwitch {
                Toggle(isOn: Binding(get: { model.on }, set: { on in Task { await model.setOn(on) } })) {
                    Text(label).font(.sf(16, weight: .semibold)).lineLimit(2)
                }
                .tint(SFTheme.accent(scheme))
                .accessibilityLabel(label)
            }
            Button(action: openWrappedPreview) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18))
                        .foregroundStyle(SFTheme.accent(scheme))
                    Text(SFText.t("settings.stats.wrappedPreview"))
                        .font(.sf(16, weight: .semibold))
                        .foregroundStyle(SFTheme.text(scheme))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text(SFText.t("settings.stats.title").uppercased()).font(.sf(13, weight: .semibold))
        } footer: {
            Text(footer).font(.sf(13)).lineSpacing(2)
        }
        .alert(SFText.t("settings.stats.notificationsDenied"), isPresented: Binding(get: { model.showDenied },
                                                                                  set: { model.showDenied = $0 })) {
            Button(SFText.t("common.cancel"), role: .cancel) {}
            Button(SFText.t("settings.stats.openSettings")) { model.openSettings() }
                .keyboardShortcut(.defaultAction)
        } message: {
            // the iOS Settings page is nowfrog's, not Spotifrog's
            Text(SFText.t("settings.stats.notificationsDeniedMessage").replacingOccurrences(of: "Spotifrog", with: "nowfrog"))
        }
        .task { await model.refresh() }
    }

    /// The year in review full screen over the world: Settings closes first (SF pushes `/wrapped?preview=1`).
    private func openWrappedPreview() {
        // presented once the sheet is gone (a cover requested while the sheet is closing is dropped)
        ui.wrappedAfterSettings = WrappedLaunch(preview: true)
        ui.showSettings = false
    }
}
