import SwiftUI
import NowfrogCore

/// Paste a feed or a site address; a site is searched for its feed.
struct AddFeedSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var folder: String = ""
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("example.com or example.com/feed", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                } footer: {
                    Text("RSS, Atom and JSON Feed. A website address works too: nowfrog finds the feed it advertises.")
                }
                Section {
                    Picker("Folder", selection: $folder) {
                        Text("None").tag("")
                        ForEach(env.rss.subs.folders, id: \.self) { Text($0).tag($0) }
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Add Feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if adding {
                        ProgressView()
                    } else {
                        Button("Add", action: add)
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func add() {
        guard !adding else { return }
        adding = true
        error = nil
        let target = address
        let into = folder.isEmpty ? nil : folder
        Task {
            do {
                let feed = try await env.rss.addFeed(target, folder: into)
                env.rss.banner = "Following \(feed.title)"
                dismiss()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? AppEnvironment.describe(error)
            }
            adding = false
        }
    }
}

struct RSSSettingsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var settings = RSSSettings()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Mark as Read When Scrolled Past", isOn: $settings.markReadOnScroll)
                    Toggle("Show Unread Only in Feeds", isOn: $settings.hideReadArticles)
                    Toggle("Newest First", isOn: $settings.newestFirst)
                } header: {
                    Text("Reading")
                }
                Section {
                    Toggle("Refresh When Opening nowfrog", isOn: $settings.refreshOnOpen)
                    Stepper("Keep Read Articles \(settings.keepDays) Days", value: $settings.keepDays, in: 7...365, step: 7)
                } header: {
                    Text("Refreshing")
                } footer: {
                    Text("Starred articles are kept for ever (Documents/RSS/starred.json). When you're logged in to nowfrog, the server also fetches your feeds every few hours, so articles published while the phone is off are not missed.")
                }
                Section {
                    LabeledContent("Subscriptions", value: "Documents/RSS/feeds.opml")
                } footer: {
                    Text("Edit it in the Files app or replace it with another OPML file; nowfrog reads it at launch.")
                }
            }
            .navigationTitle("RSS Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        env.rss.saveSettings(settings)
                        dismiss()
                    }
                }
            }
            .onAppear { settings = env.rss.settings }
        }
    }
}
