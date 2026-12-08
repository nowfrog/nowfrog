import SwiftUI
import NowfrogCore

/// The owner's handles, kept in Documents/Presence/settings.json and sent to the nowfrog Worker.
struct PresenceSettingsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var handles: [PresencePlatform: String] = [:]
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(PresencePlatform.allCases.filter(\.isOfficialAPI)) { field($0) }
                } header: {
                    Text("Official APIs")
                } footer: {
                    Text("Read with the YouTube Data API and the Elsevier Scopus API. Their keys live on the nowfrog server.")
                }
                Section {
                    ForEach(PresencePlatform.allCases.filter { !$0.isOfficialAPI }) { field($0) }
                } header: {
                    Text("Public Profiles")
                } footer: {
                    Text("Read from the public profile page once a day. These pages change or block automated visits now and then: the card then says Unavailable and keeps its history.")
                }
            }
            .navigationTitle("Profiles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        let new = PresenceSettings(handles: handles)
                        Task {
                            await env.presence.save(new)
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(saving)
                }
            }
            .onAppear { handles = env.presence.settings.handles }
        }
    }

    private func field(_ p: PresencePlatform) -> some View {
        let binding = Binding<String>(
            get: { handles[p] ?? "" },
            set: { handles[p] = $0 }
        )
        return LabeledContent {
            TextField(p.handlePrompt, text: binding)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } label: {
            Label(p.name, systemImage: p.symbol)
        }
    }
}
