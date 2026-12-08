import NowfrogCore
import SwiftUI

/// Settings sheet of the Spotifrog world (SF `settings.tsx` on `GroupedList`): group titles 13/600 uppercase, rows
/// 16/600. M2 has Recommendations and Backup (import); playback, appearance, downloads, export and statistics arrive
/// with their phases.
struct MusicSettingsSheet: View {
    let ui: MusicUI
    @State private var dislikes = 0
    @State private var confirmReset = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent { Text("\(dislikes)").monospacedDigit() } label: { row(SFText.t("settings.recommendations.dislikedCount")) }
                    Button(role: .destructive) { confirmReset = true } label: { row(SFText.t("settings.recommendations.reset")) }
                        .disabled(dislikes == 0)
                } header: { group(SFText.t("settings.recommendations.title")) }

                Section {
                    NavigationLink { ImportBackupView(music: ui.music) } label: { row(SFText.t("import.title")) }
                } header: { group(SFText.t("settings.backup.title")) }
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
                    Task {
                        try? await ui.music.library.clearDislikes()
                        ui.toast.show(SFText.t("settings.recommendations.resetDone"))
                    }
                }
            } message: { Text(SFText.t("settings.recommendations.resetConfirm.message")) }
        }
        .task(id: ui.version) { dislikes = (try? await ui.music.library.dislikeCount()) ?? 0 }
    }

    private func row(_ text: String) -> some View { Text(text).font(.system(size: 16, weight: .semibold)) }
    private func group(_ text: String) -> some View { Text(text.uppercased()).font(.system(size: 13, weight: .semibold)) }
}
