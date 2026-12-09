import SwiftUI
import NowfrogCore

/// Transcription and Recently Deleted preferences (Voice Memos/settings.json).
struct VoiceMemoSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var languages: [Locale] = []

    private let keepOptions: [(Int, String)] = [(1, "1 Day"), (7, "7 Days"), (30, "30 Days"), (0, "Until Erased")]

    var body: some View {
        let model = env.voiceMemos
        NavigationStack {
            Form {
                Section {
                    Toggle("Transcribe New Recordings", isOn: Binding(
                        get: { model.settings.autoTranscribe },
                        set: { on in model.update { $0.autoTranscribe = on } }))
                    Picker("Language", selection: Binding(
                        get: { model.settings.language ?? "" },
                        set: { id in model.update { $0.language = id.isEmpty ? nil : id } })) {
                        Text("iPhone Language").tag("")
                        ForEach(languages, id: \.self) { locale in
                            Text(VoiceMemoTranscriber.name(locale)).tag(locale.identifier(.bcp47))
                        }
                    }
                } header: {
                    Text("Transcription")
                } footer: {
                    Text("Transcripts are made on this iPhone and saved next to each recording as a .txt file. They are searchable in nowfrog's search.")
                }
                Section {
                    Picker("Keep Deleted", selection: Binding(
                        get: { model.settings.keepDeletedDays },
                        set: { days in model.update { $0.keepDeletedDays = days } })) {
                        ForEach(keepOptions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } footer: {
                    Text("Recently Deleted stays on this iPhone only: deleted recordings leave the backup at once.")
                }
                Section {
                    LabeledContent("Recordings", value: "\(model.snapshot.memos.count)")
                    LabeledContent("Total Length", value: VoiceMemoFormat.duration(model.snapshot.memos.reduce(0) { $0 + $1.duration }))
                } footer: {
                    Text("Files › On My iPhone › nowfrog › Voice Memos. Audio you copy there appears here too.")
                }
            }
            .navigationTitle("Voice Memos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { languages = await VoiceMemoTranscriber.languages() }
        }
    }
}
