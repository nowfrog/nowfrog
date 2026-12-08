import SwiftUI
import NowfrogCore

/// ExploreIT settings (Settings.tsx): account, Explore sort order, uploads, downloaded images.
/// Dark mode follows the system, like the web's first run.
struct ExploreSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var loggedIn = false
    @State private var showLogin = false
    @State private var syncing = false
    @State private var downloaded: Int64 = 0
    @State private var message: String?

    var body: some View {
        @Bindable var model = env.exploreit
        NavigationStack {
            Form {
                accountSection
                Section {
                    Picker("Explore Sort Order", selection: $model.sort) {
                        Label("Random", systemImage: "shuffle").tag(ExploreSort.random)
                        Label("Newest first", systemImage: "arrow.down").tag(ExploreSort.newest)
                        Label("Oldest first", systemImage: "arrow.up").tag(ExploreSort.oldest)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Explore Sort Order")
                } footer: {
                    Text("Random gives a new order each time nowfrog starts and keeps it while it runs. Every order covers the whole library.")
                }
                Section {
                    LabeledContent("Waiting to upload", value: "\(env.exploreit.uploadsWaiting)")
                    Button {
                        syncing = true
                        Task {
                            await env.exploreit.importInbox()
                            await env.exploreit.syncNow()
                            syncing = false
                        }
                    } label: {
                        HStack {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            if syncing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(syncing)
                } header: {
                    Text("Uploads")
                } footer: {
                    Text("Photos wait on this iPhone until they are uploaded, one by one, and resume after a lost connection. Shortcuts: use “Add Photos to ExploreIT” (it also works from the share sheet in a shortcut).")
                }
                Section {
                    LabeledContent("Downloaded images", value: ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file))
                    Button(role: .destructive) {
                        env.exploreit.images.clearDownloads()
                        downloaded = env.exploreit.images.downloadedBytes()
                        message = "Downloaded images removed. They come back when shown."
                    } label: {
                        Label("Clear Downloaded Images", systemImage: "trash")
                    }
                } footer: {
                    Text("Photos waiting to upload are never cleared.")
                }
            }
            .navigationTitle("ExploreIT Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                loggedIn = await env.isLoggedIn(.exploreit)
                downloaded = env.exploreit.images.downloadedBytes()
            }
            .sheet(isPresented: $showLogin, onDismiss: { Task { loggedIn = await env.isLoggedIn(.exploreit) } }) {
                LoginSheet(service: .exploreit)
            }
            .alert("ExploreIT", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    @ViewBuilder private var accountSection: some View {
        let status = env.statuses[.exploreit] ?? ConnectionStatus()
        Section {
            if loggedIn {
                LabeledContent("ExploreIT") {
                    HStack(spacing: 6) {
                        StatusDot(health: status.health)
                        Text(Self.describe(status.state))
                    }
                }
                if let last = status.lastSync {
                    LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if case .loginExpired = status.state {
                    Button("Log In Again") { showLogin = true }
                }
                Button("Log Out", role: .destructive) {
                    Task {
                        await env.logOut(.exploreit)
                        loggedIn = false
                    }
                }
            } else {
                Button("Log In") { showLogin = true }
            }
        } header: {
            Text("Account")
        } footer: {
            Text("Logging out keeps the photos on this iPhone and any uploads waiting; they go up after the next login.")
        }
    }

    static func describe(_ state: ConnectionState) -> String {
        switch state {
        case .neverSynced: return "Not synced yet"
        case .synced: return "Up to date"
        case .pending(let n): return "\(n) waiting"
        case .loginExpired: return "Login expired"
        case .offline: return "Offline"
        case .error(let e): return e
        }
    }
}
