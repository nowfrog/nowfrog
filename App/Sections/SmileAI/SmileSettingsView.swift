import SwiftUI
import NowfrogCore

/// SmileAI settings: account, storage and counts, activity stats, uploads waiting, Shorts options, downloads.
struct SmileSettingsView: View {
    /// "today at 18:20" style, from the Worker's ISO time.
    static func measured(_ iso: String) -> String? {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return nil }
        return d.formatted(.relative(presentation: .named))
    }

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var loggedIn = false
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var stats = SmileActivityStats()

    var body: some View {
        @Bindable var model = env.smileai
        NavigationStack {
            Form {
                accountSection
                if let s = model.shownStorage {
                    Section {
                        SmileStorageBar(storage: s, account: model.account)
                        LabeledContent("Remaining", value: ByteCountFormatter.string(fromByteCount: s.remainingBytes, countStyle: .binary))
                        if let a = model.account {
                            ForEach(a.buckets, id: \.name) { b in
                                LabeledContent(b.label, value: ByteCountFormatter.string(fromByteCount: b.bytes, countStyle: .binary))
                            }
                        }
                    } header: {
                        Text("Cloud Storage")
                    } footer: {
                        if let a = model.account {
                            Text("All of Cloudflare R2, shared by every app: the free 10 GB are for the whole account. "
                                 + "Cloudflare updates these figures with a delay"
                                 + (a.measuredAt.flatMap(SmileSettingsView.measured).map { " (last reading \($0))." } ?? "."))
                        }
                    }
                }
                Section("Library") {
                    let c = model.counts
                    LabeledContent("Photos", value: "\(c.photos)")
                    LabeledContent("Videos", value: "\(c.videos)")
                    LabeledContent("Shorts", value: "\(c.shorts)")
                    LabeledContent("Favourites", value: "\(c.favorites)")
                    LabeledContent("To tag", value: "\(c.untagged)")
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: c.bytes, countStyle: .binary))
                }
                Section {
                    LabeledContent("Uploaded, last 30 days", value: "\(stats.uploads30)")
                    LabeledContent("Shorts watched, last 30 days", value: "\(stats.watched30)")
                    LabeledContent("Watching time, last 30 days", value: Duration.seconds(stats.seconds30).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    LabeledContent("Tagged, all time", value: "\(stats.tagged)")
                } header: {
                    Text("Activity")
                } footer: {
                    Text("Recorded on this iPhone from today (Files › nowfrog › SmileAI › activity.jsonl).")
                }
                if !model.uploadsWaiting.isEmpty {
                    Section {
                        ForEach(model.uploadsWaiting) { m in
                            HStack {
                                SmileThumbView(media: m, px: 120).frame(width: 40, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading) {
                                    Text(m.name).lineLimit(1)
                                    Text("\(m.folder.label) · \(ByteCountFormatter.string(fromByteCount: m.size, countStyle: .file))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Cancel", role: .destructive) { env.smileai.delete(m.key) }
                            }
                        }
                    } header: {
                        Text("Waiting to Upload")
                    } footer: {
                        Text("They go up at the next sync. Refused ones (storage full…) are listed in Settings › Connections, where they can be retried.")
                    }
                }
                Section("Shorts") {
                    Toggle("Autoplay Next", isOn: $model.autoplayNext)
                        .onChange(of: model.autoplayNext) { env.smileai.savePrefs() }
                }
                Section {
                    Button(role: .destructive) {
                        env.smileai.loader.clearDownloads()
                        message = "Downloaded files and thumbnails removed. They come back when shown."
                    } label: {
                        Label("Clear Downloads", systemImage: "trash")
                    }
                } footer: {
                    Text("Uploads waiting on this iPhone are never cleared. Shortcuts: use “Upload to SmileAI” to send photos and videos from any share sheet or automation.")
                }
            }
            .navigationTitle("SmileAI Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                loggedIn = await env.isLoggedIn(.smileai)
                stats = SmileActivityStats(await env.smileai.store.allActivity(), now: Date())
                await env.smileai.refreshAccountStorage()
            }
            .alert("SmileAI", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    @ViewBuilder private var accountSection: some View {
        Section {
            if loggedIn {
                LabeledContent("Status", value: env.smileai.lastPullAt.map { "Synced \($0.formatted(.relative(presentation: .named)))" } ?? "Logged in")
                Button {
                    Task {
                        busy = true
                        await env.sync(.smileai)
                        busy = false
                    }
                } label: {
                    HStack {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy)
                Button("Log Out", role: .destructive) {
                    Task {
                        await env.logOut(.smileai)
                        loggedIn = false
                    }
                }
            } else {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(logIn)
                Button {
                    logIn()
                } label: {
                    HStack {
                        Text("Log In")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(password.isEmpty || busy)
            }
        } header: {
            Text("SmileAI Cloud")
        } footer: {
            Text(loggedIn ? "The token is kept in the Keychain. Logging out keeps the gallery cached and the uploads waiting."
                          : "The password is sent once; only the login token is kept, in the Keychain. Server address: Settings › Connections › SmileAI.")
        }
    }

    private func logIn() {
        guard !password.isEmpty, !busy else { return }
        busy = true
        Task {
            do {
                try await env.logIn(.smileai, password: password)
                password = ""
                loggedIn = true
            } catch {
                message = AppEnvironment.describe(error)
            }
            busy = false
        }
    }
}

/// Small statistics from the activity log.
struct SmileActivityStats {
    var uploads30 = 0
    var watched30 = 0
    var seconds30 = 0
    var tagged = 0

    init() {}

    init(_ events: [ActivityEvent], now: Date) {
        let since = now.addingTimeInterval(-30 * 86_400)
        for e in events {
            if e.kind == .edited { tagged += 1 }
            guard e.at >= since else { continue }
            if e.kind == .created { uploads30 += 1 }
            if e.kind == .watched {
                watched30 += 1
                seconds30 += NSDecimalNumber(decimal: e.value ?? 0).intValue
            }
        }
    }
}
