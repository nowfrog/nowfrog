import SwiftUI
import NowfrogCore

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var usage: [FolderRow] = []
    @State private var restoreMessage: String?
    @State private var confirmRestore = false

    var body: some View {
        NavigationStack {
            List {
                Section("Connections") {
                    ForEach(ServiceCatalog.all, id: \.id) { descriptor in
                        NavigationLink {
                            ConnectionDetailView(service: descriptor.id)
                        } label: {
                            ConnectionRow(descriptor: descriptor, status: env.statuses[descriptor.id] ?? ConnectionStatus(),
                                          progress: descriptor.id == .nowfrog ? env.backupProgress?.compactLine : nil)
                        }
                    }
                }

                Section("Assistants") {
                    NavigationLink {
                        ClaudeSettingsView()
                    } label: {
                        Label("Claude", systemImage: "sparkles")
                    }
                }

                Section("Profile") {
                    NavigationLink {
                        ProfileSettingsView()
                    } label: {
                        Label("Profile", systemImage: "person.crop.circle")
                    }
                }

                Section("Appearance") {
                    NavigationLink {
                        TabBarSettingsView()
                    } label: {
                        Label("Tab Bar", systemImage: "dock.rectangle")
                    }
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        Label("Accent Colour", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        AppIconPicker()
                    } label: {
                        Label("App Icon", systemImage: "app.badge")
                    }
                    NavigationLink {
                        WidgetThemeSettingsView()
                    } label: {
                        Label("Widgets", systemImage: "square.grid.2x2")
                    }
                }

                Section("Music") {
                    NavigationLink {
                        MusicImportEntry()
                    } label: {
                        Label("Import Spotifrog backup", systemImage: "square.and.arrow.down")
                    }
                }

                Section {
                    Button {
                        Task { await env.backupNow() }
                    } label: {
                        HStack {
                            Label("Back up now", systemImage: "icloud.and.arrow.up")
                            Spacer()
                            if env.isBackingUp { ProgressView() }
                        }
                    }
                    .disabled(env.isBackingUp)
                    BackupProgressLine()
                    LabeledContent("Last backup", value: env.lastBackupAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                    if env.restoreSuggested {
                        Text("Your backup has files that are not on this iPhone. Restore them first: until then, nothing is deleted from the backup.")
                            .foregroundStyle(.orange)
                    }
                    if let report = env.lastBackupReport, !report.failed.isEmpty {
                        Text("\(report.failed.count) file\(report.failed.count == 1 ? "" : "s") not backed up yet; retried next time.")
                            .foregroundStyle(.orange)
                    }
                    Button {
                        confirmRestore = true
                    } label: {
                        Label("Restore from backup", systemImage: "arrow.down.doc")
                    }
                    ForEach(usage) { row in
                        LabeledContent(row.name, value: FolderUsage.format(row.bytes))
                    }
                } header: {
                    Text("Data")
                } footer: {
                    Text("Your files are in Files › On My iPhone › nowfrog, in plain folders you can open and export. Backups go to your nowfrog server every 6 hours.")
                }

                Section("Diagnostics") {
                    NavigationLink {
                        WidgetDiagnosticsView()
                    } label: {
                        Label("Widgets", systemImage: "stethoscope")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: NowfrogCore.versionLabel(Bundle.main.infoDictionary))
                    NavigationLink("Atlas Map Data") { AtlasSourcesView() }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await loadUsage() }
            .confirmationDialog("Restore missing files from the backup? Files already on this iPhone are kept as they are.",
                                isPresented: $confirmRestore, titleVisibility: .visible) {
                Button("Restore") { Task { await restore() } }
            }
            .alert("Restore", isPresented: Binding(get: { restoreMessage != nil }, set: { if !$0 { restoreMessage = nil } })) {
                Button("OK") { restoreMessage = nil }
            } message: {
                Text(restoreMessage ?? "")
            }
        }
    }

    private func loadUsage() async {
        let folders = env.folders
        usage = await Task.detached {
            UserFolder.allCases.map { FolderRow(name: $0.rawValue, bytes: FolderUsage.bytes(in: folders.url($0))) }
        }.value
    }

    private func restore() async {
        do {
            let n = try await env.restoreFromBackup()
            restoreMessage = n == 0 ? "Nothing to restore: every file is already here." : "Restored \(n) file\(n == 1 ? "" : "s")."
            await loadUsage()
        } catch {
            restoreMessage = AppEnvironment.describe(error)
        }
    }
}

struct FolderRow: Identifiable, Sendable {
    let name: String
    let bytes: Int
    var id: String { name }
}

struct ConnectionRow: View {
    let descriptor: ServiceDescriptor
    let status: ConnectionStatus
    /// The running backup's one line, shown instead of the status (nowfrog only).
    var progress: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            StatusDot(health: status.health)
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.name)
                Text(progress ?? status.summary(now: .now))
                    .font(.subheadline)
                    .foregroundStyle(progress == nil && status.health == .bad ? .red : .secondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
    }
}

/// Settings › Music › Import: opens the music engine if needed, then the import screen.
private struct MusicImportEntry: View {
    @Environment(AppEnvironment.self) private var env
    @State private var music: MusicService?

    var body: some View {
        Group {
            if let music { ImportBackupView(music: music) }
            else if let e = env.musicError { Text(e).foregroundStyle(.red) }
            else { ProgressView() }
        }
        .task { music = await env.ensureMusic() }
    }
}
