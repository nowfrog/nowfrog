import SwiftUI
import NowfrogCore

/// Settings › Photos: Google Drive (originals), caches, the archive's state.
struct PhotosSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var packsSize = 0
    @State private var dataSize = 0
    @State private var originalsSize = 0

    private var model: PhotosModel { env.photos }

    var body: some View {
        @Bindable var originals = model.originals
        NavigationStack {
            Form {
                Section {
                    if originals.config == nil {
                        Label("Google Drive is not set up in this build.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    } else if originals.connected {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        if !originals.canDelete {
                            Button {
                                Task { await originals.connect(forDeleting: true) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Reconnect Google Drive to delete and edit photos")
                                    Text("Allows moving the photos you delete to the Google Drive trash and saving your edits in the library's .nowfrog folder.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(originals.connecting)
                        }
                        if model.editsWaiting > 0 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(model.editsWaiting) edit\(model.editsWaiting == 1 ? "" : "s") waiting for Google Drive")
                                if let why = model.editSyncProblem {
                                    Text(why).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Button("Save Edits to Google Drive Now") { model.syncEdits() }
                        }
                        Button("Find the Library Folder Again") { Task { await originals.relocateLibrary() } }
                        Button("Disconnect Google Drive", role: .destructive) { Task { await originals.disconnect() } }
                    } else {
                        Button {
                            Task { await originals.connect() }
                        } label: {
                            if originals.connecting { ProgressView() } else { Text("Connect Google Drive") }
                        }
                        .disabled(originals.connecting)
                    }
                    if let e = originals.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                } header: {
                    Text("Originals")
                } footer: {
                    Text("Full-size photos and videos open from Google Drive. Deleting a photo moves its original to the Google Drive trash; Collections › Recently Deleted brings it back for 30 days. Edits never change the original from this iPhone: they are saved in the library's .nowfrog folder and the PC applies date, place and rotation on its next run (Revert restores the original). The library folder is found by its “.nowfrog-photos” file, so renaming it is fine. Without Drive the grid and search still work on thumbnails.")
                }

                Section {
                    LabeledContent("Thumbnails", value: bytes(packsSize))
                    LabeledContent("Index and search data", value: bytes(dataSize))
                    LabeledContent("Originals", value: bytes(originalsSize))
                    Toggle("Keep Entire Library on This iPhone", isOn: $originals.keepAll)
                    if !originals.keepAll {
                        Picker("Keep originals up to", selection: $originals.capMB) {
                            ForEach(Self.caps, id: \.self) { Text(bytes($0 * 1_000_000)).tag($0) }
                        }
                    }
                    if originals.connected {
                        LabeledContent("Download", value: prefetchStatus)
                    }
                    Button("Clear Originals") {
                        Task {
                            await originals.clearCache()
                            await sizes()
                        }
                    }
                    Button("Clear Thumbnails and Index") {
                        Task {
                            await model.thumbs.clear()
                            await model.data.clear()
                            await sizes()
                            await model.refresh()
                        }
                    }
                } header: {
                    Text("Storage on this iPhone")
                } footer: {
                    Text(originals.keepAll
                         ? "Every photo’s original is downloaded to this iPhone in the background on Wi‑Fi and kept, so all of them open instantly, even offline. Videos still download when you play them. Downloading pauses below 2 GB of free space."
                         : "Originals download to this iPhone in the background on Wi‑Fi, newest first and the ones you are looking at first, until they fill this space; photos you open are kept too. Nothing is ever deleted to make room for a background download.")
                }

                Section {
                    LabeledContent("Photos and videos", value: "\(model.photos.count)")
                    LabeledContent("People", value: "\(model.people.count)")
                    LabeledContent("Albums", value: "\(model.library.albums.count)")
                    LabeledContent("Search by concept", value: model.index?.hasConceptSearch == true ? "On" : "Waiting for the PC")
                    Button("Reload") { Task { await model.refresh(); await sizes() } }
                } header: {
                    Text("Archive")
                } footer: {
                    Text("Photos never appear in Spotlight, Siri, Today or the app's search. Claude sees them only if Photos is on in Settings › Claude.")
                }
            }
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                while !Task.isCancelled {
                    await sizes()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private func sizes() async {
        packsSize = await model.thumbs.diskSize()
        dataSize = await model.data.size()
        originalsSize = await model.originals.cacheSize()
    }

    static let caps = [250, 500, 1000, 2000, 5000, 10_000, 20_000]

    private var prefetchStatus: String {
        switch model.originals.prefetch.status {
        case .notConnected: return "Off"
        case .starting: return "Starting…"
        case .waitingForWiFi: return "Waiting for Wi‑Fi"
        case .lowPower: return "Paused in Low Power Mode"
        case .paused: return "Paused"
        case .downloading(let left): return "\(left.formatted()) to go"
        case .full: return "Space full"
        case .done: return "All on this iPhone"
        }
    }

    private func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}
