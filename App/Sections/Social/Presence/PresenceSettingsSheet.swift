import SwiftUI
import NowfrogCore

/// The owner's handles, kept in Documents/Presence/settings.json and sent to the nowfrog Worker.
struct PresenceSettingsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var handles: [PresencePlatform: String] = [:]
    @State private var saving = false
    /// A new Elsevier key typed here; the saved one is never shown.
    @State private var scopusKey = ""
    @State private var removeScopusKey = false
    @State private var signingInToLinkedIn = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(PresencePlatform.allCases.filter(\.isOfficialAPI)) { field($0) }
                } header: {
                    Text("Official APIs")
                } footer: {
                    Text("YouTube is read with the YouTube Data API (its key lives on the nowfrog server). Scopus is read by this phone with the server's Elsevier key, or your own key below.")
                }
                scopusKeySection
                Section {
                    ForEach(PresencePlatform.allCases.filter { !$0.isOfficialAPI }) { field($0) }
                } header: {
                    Text("Public Profiles")
                } footer: {
                    Text("Read from the public profile page once a day. These pages change or block automated visits now and then: the card then says Unavailable and keeps its history.")
                }
                linkedinSection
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
                        let typedKey = scopusKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        let remove = removeScopusKey
                        Task {
                            await env.presence.save(new)
                            if !typedKey.isEmpty {
                                await env.presence.setScopusKey(typedKey)
                            } else if remove {
                                await env.presence.setScopusKey(nil)
                            }
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(saving)
                }
            }
            .onAppear { handles = env.presence.settings.handles }
            .task { await env.presence.refreshLinkedInSignIn() }
            .sheet(isPresented: $signingInToLinkedIn) {
                WebLoginSheet(site: .linkedin) {
                    signingInToLinkedIn = false
                    Task { await env.presence.linkedinSignInFinished() }
                }
            }
        }
    }

    private var linkedinSection: some View {
        let model = env.presence
        return Section {
            if model.linkedinSignedIn {
                Label(model.linkedinPhone == .expired ? "Signed out by LinkedIn" : "Signed in",
                      systemImage: model.linkedinPhone == .expired ? "exclamationmark.triangle" : "checkmark.circle")
                if model.linkedinPhone == .expired {
                    Button("Sign In Again") { signingInToLinkedIn = true }
                }
                Button("Sign Out of LinkedIn", role: .destructive) {
                    Task { await model.signOutOfLinkedIn() }
                }
            } else {
                Button("Sign In to LinkedIn") { signingInToLinkedIn = true }
            }
        } header: {
            Text("LinkedIn on This Phone")
        } footer: {
            Text("LinkedIn blocks the nowfrog server. Signed in here, this phone reads your followers and connections when Presence opens or refreshes (at most once an hour) and sends only the numbers to the nowfrog server. The sign-in stays on this phone, outside Documents and the backup, and goes only to linkedin.com.")
        }
    }

    private var scopusKeySection: some View {
        let saved = env.presence.hasScopusKey && !removeScopusKey
        return Section {
            SecureField(saved ? "Saved · type to replace" : "Elsevier API key", text: $scopusKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
            if saved {
                Button("Remove Key", role: .destructive) {
                    scopusKey = ""
                    removeScopusKey = true
                }
            }
        } header: {
            Text("Scopus on This Phone")
        } footer: {
            Text("The Elsevier key works only from the UniMe network (or its VPN). With no key typed here, the phone takes the nowfrog server's key once and keeps it in its Keychain; a key typed here replaces it. The key goes only to api.elsevier.com. Whenever Presence opens or refreshes on the UniMe network, the phone reads your Scopus numbers and papers and sends them (not the key) to the nowfrog server.")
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
