import SwiftUI
import NowfrogCore

struct ConnectionDetailView: View {
    let service: ServiceID
    @Environment(AppEnvironment.self) private var env
    @State private var loggedIn = false
    @State private var showLogin = false
    @State private var testResult: String?
    @State private var testing = false
    @State private var syncing = false
    @State private var serverText = ""
    @State private var addressError: String?

    private var status: ConnectionStatus { env.statuses[service] ?? ConnectionStatus() }
    private var descriptor: ServiceDescriptor { ServiceCatalog.descriptor(service) }

    var body: some View {
        List {
            Section("Status") {
                HStack {
                    StatusDot(health: status.health)
                    Text(status.summary(now: .now))
                }
                if service == .nowfrog { BackupProgressLine() }
                LabeledContent("Last sync", value: status.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                if let error = status.lastError {
                    LabeledContent("Last error", value: error)
                }
            }

            if service == .nowfrog { BackupProgressSection() }

            Section {
                TextField("https://…", text: $serverText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        let text = serverText.trimmingCharacters(in: .whitespaces)
                        Task {
                            do {
                                try await env.setEndpoint(text.isEmpty ? nil : URL(string: text), for: service)
                                serverText = env.endpoints.url(service)?.absoluteString ?? ""
                                loggedIn = await env.isLoggedIn(service)
                                addressError = nil
                            } catch {
                                addressError = AppEnvironment.describe(error)
                            }
                        }
                    }
                if let addressError {
                    Text(addressError).foregroundStyle(.red)
                }
            } header: {
                Text("Server")
            } footer: {
                Text(descriptor.platform == .cloudflare ? "Cloudflare Worker address." : "Address of the app on your website.")
            }

            Section("Account") {
                if loggedIn {
                    Button("Log out", role: .destructive) {
                        Task {
                            await env.logOut(service)
                            loggedIn = false
                        }
                    }
                } else {
                    Button("Log in") { showLogin = true }
                }
            }

            Section {
                Button {
                    Task {
                        testing = true
                        testResult = await env.testConnection(service)
                        testing = false
                    }
                } label: {
                    HStack {
                        Text("Test connection")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                Button {
                    Task {
                        syncing = true
                        await env.sync(service)
                        syncing = false
                    }
                } label: {
                    HStack {
                        Text(service == .nowfrog ? "Back up now" : "Sync now")
                        Spacer()
                        if syncing || (service == .nowfrog && env.isBackingUp) { ProgressView() }
                    }
                }
                .disabled(service == .nowfrog && env.isBackingUp)
                if let testResult {
                    Text(testResult).foregroundStyle(.secondary)
                }
            }

            if service == .nowfrog && loggedIn { StorageUsageSection() }

            let failed = env.failedChanges.filter { $0.change.service == service }
            if !failed.isEmpty {
                Section {
                    ForEach(failed, id: \.change.id) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.change.kind).font(.headline)
                            Text(item.reason).font(.subheadline).foregroundStyle(.secondary)
                            HStack {
                                Button("Retry") { Task { await env.retry(item) } }
                                Spacer()
                                Button("Discard", role: .destructive) { Task { await env.discard(item) } }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("Changes the server refused")
                } footer: {
                    Text("Other changes kept syncing. Retry after fixing the cause, or discard.")
                }
            }
        }
        .navigationTitle(descriptor.name)
        .task {
            loggedIn = await env.isLoggedIn(service)
            serverText = env.endpoints.url(service)?.absoluteString ?? ""
        }
        .sheet(isPresented: $showLogin, onDismiss: {
            Task { loggedIn = await env.isLoggedIn(service) }
        }) {
            LoginSheet(service: service)
        }
    }
}
