import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NowfrogCore

/// SmileAI (cloud part only): the AI gallery with its filters, tagging, viewer and uploads, and the Shorts feed.
struct SmileAIView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var loggedIn = true
    @State private var showShorts = false
    @State private var showSettings = false
    @State private var pickerTarget: SmileFolder = .ai
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        @Bindable var model = env.smileai
        SmileGalleryView(loggedIn: loggedIn, onLogIn: { showSettings = true })
            .background(SmilePalette.background.ignoresSafeArea())
            .navigationTitle("SmileAI")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaBar(edge: .top, spacing: 0) { header }
            .safeAreaInset(edge: .bottom, spacing: 0) { SmileUploadBar() }
            .toolbar { toolbar }
            .fullScreenCover(isPresented: $showShorts) {
                SmileShortsView()
            }
            .sheet(isPresented: $showSettings) {
                SmileSettingsView()
            }
            .photosPicker(isPresented: $showPhotos, selection: $picked, maxSelectionCount: 50,
                          matching: pickerTarget == .tiky ? PHPickerFilter.videos : PHPickerFilter.any(of: [.images, .videos]))
            .fileImporter(isPresented: $showFiles, allowedContentTypes: pickerTarget == .tiky ? [UTType.movie] : [UTType.image, UTType.movie],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { importFiles(urls) }
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                importPhotos(items)
            }
            .alert("SmileAI", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .overlay(alignment: .bottom) { SmileToast() }
            .onChange(of: "\(model.columns)|\(model.autoplayNext)") { env.smileai.savePrefs() }
            .task {
                env.smileai.start()
                loggedIn = await env.isLoggedIn(.smileai)
                await env.smileai.refreshAccountStorage()
            }
            .onChange(of: showSettings) { _, open in
                if !open { Task { loggedIn = await env.isLoggedIn(.smileai) } }
            }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("SMILE AI")
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(SmilePalette.wordmark)
                Spacer()
                Button {
                    showShorts = true
                } label: {
                    Label("Shorts", systemImage: "play.fill").font(.subheadline.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(SmilePalette.purple)
                .disabled(env.smileai.shorts.isEmpty)
                Menu {
                    uploadMenu(.ai)
                } label: {
                    Label("Upload", systemImage: "plus").font(.subheadline.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(SmilePalette.red)
            }
            if let s = env.smileai.shownStorage { SmileStorageBar(storage: s, account: env.smileai.account) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(SmilePalette.background)
    }

    @ViewBuilder func uploadMenu(_ folder: SmileFolder) -> some View {
        Button {
            pick(folder)
        } label: {
            Label(folder == .tiky ? "Videos from Photos" : "From Photos", systemImage: "photo.on.rectangle")
        }
        Button {
            pickerTarget = folder
            showFiles = true
        } label: {
            Label("From Files", systemImage: "folder")
        }
        if folder == .ai {
            Divider()
            Button {
                pick(.tiky)
            } label: {
                Label("Videos to Shorts", systemImage: "play.rectangle.on.rectangle")
            }
        }
    }

    private func pick(_ folder: SmileFolder) {
        pickerTarget = folder
        showPhotos = true
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = Bindable(env.smileai)
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Columns", selection: model.columns) {
                    Text("2 columns").tag(2)
                    Text("3 columns").tag(3)
                    Text("4 columns").tag(4)
                }
                Divider()
                Button {
                    Task { await env.sync(.smileai) }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                Button {
                    showSettings = true
                } label: {
                    Label("SmileAI Settings", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Options")
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        let folder = pickerTarget
        Task { await env.smileai.importPicked(items, to: folder) }
    }

    private func importFiles(_ urls: [URL]) {
        let folder = pickerTarget
        Task {
            var files: [SmilePickedFile] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let copy = try? SmileUploadPrep.copyToTemp(url) { files.append(copy) }
            }
            await env.smileai.upload(files, to: folder)
        }
    }
}

/// The storage bar. With the whole Cloudflare account: SmileAI in colour, the other apps in grey, the rest free,
/// said in words underneath. Without it (the Worker didn't answer): the web's `used MB / max GB`. Red above 90 %.
struct SmileStorageBar: View {
    let storage: SmileStorage
    var account: CloudStorage?

    var body: some View {
        if let account {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geo in
                    let w = geo.size.width, total = Double(max(1, account.maxBytes))
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.12))
                        // Other apps, under SmileAI: the grey shows past the colour.
                        Capsule().fill(Color.primary.opacity(0.35))
                            .frame(width: max(4, w * min(1, Double(account.usedBytes) / total)))
                        Capsule().fill(storage.nearlyFull ? SmilePalette.red : SmilePalette.purple)
                            .frame(width: max(4, w * min(1, Double(account.smileBytes) / total)))
                    }
                }
                .frame(height: 6)
                Text(account.summary)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cloud storage: \(account.summary)")
        } else {
            HStack(spacing: 10) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.12))
                        Capsule()
                            .fill(storage.nearlyFull ? SmilePalette.red : Color.primary.opacity(0.7))
                            .frame(width: max(4, geo.size.width * storage.fraction))
                    }
                }
                .frame(height: 5)
                Text(SmileFormat.storage(storage))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Storage \(SmileFormat.storage(storage))")
        }
    }
}

/// Uploads waiting or running.
struct SmileUploadBar: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let waiting = env.smileai.uploadsWaiting
        let preparing = env.smileai.preparing
        if !waiting.isEmpty || preparing > 0 {
            let fractions = env.smileai.progress.fractions
            let running = fractions.values.first
            HStack(spacing: 10) {
                if let running {
                    ProgressView(value: running).frame(width: 60).tint(SmilePalette.red)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(label(waiting: waiting.count, preparing: preparing, running: running))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if running == nil && preparing == 0 {
                    Button("Send") { Task { await env.sync(.smileai) } }
                        .font(.footnote.weight(.bold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: Capsule())
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private func label(waiting: Int, preparing: Int, running: Double?) -> String {
        if preparing > 0 { return "Preparing \(preparing) file\(preparing == 1 ? "" : "s")…" }
        if let running { return "Uploading · \(waiting) left · \(Int(running * 100)) %" }
        return "\(waiting) upload\(waiting == 1 ? "" : "s") waiting"
    }
}

struct SmileToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let text = env.smileai.toast {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, 70)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2.5))
                    withAnimation { env.smileai.toast = nil }
                }
        }
    }
}

/// A file handed to the share sheet.
struct SmileSharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct SmileShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
