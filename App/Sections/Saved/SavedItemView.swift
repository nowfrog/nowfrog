import SwiftUI
import AVKit
import PDFKit
import NowfrogCore

/// One saved item: the reader copy or the page snapshot, the video, the photos of a post, or the file; its actions
/// (Photos, ExploreIT, SmileAI, Buffer queue, Watchlist, Share, Open Original, tags, Retry, Delete) in the menu.
struct SavedItemView: View {
    let itemID: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .reader
    @State private var safari: SafariTarget?
    @State private var editingTags = false
    @State private var tagText = ""
    @State private var confirmDelete = false
    @State private var showInfo = false
    @State private var signingIn: SavedLoginSite?
    /// The photos and videos picker of a carousel or mixed post, for Photos, ExploreIT or SmileAI.
    @State private var picking: SavedMediaTarget?

    enum Mode: String, CaseIterable {
        case reader = "Reader"
        case snapshot = "Full Page"
    }

    var body: some View {
        let model = env.saved
        if let item = model.item(itemID) {
            content(item, model)
                .navigationTitle(item.kind.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar(item, model) }
                .sheet(item: $safari) { SafariView(url: $0.url).ignoresSafeArea() }
                .alert("Tags", isPresented: $editingTags) {
                    TextField("travel, recipes", text: $tagText)
                        .textInputAutocapitalization(.never)
                    Button("Save") { Task { await model.setTags(item, tagText) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Separated by commas.")
                }
                .confirmationDialog("Delete “\(item.title)” and its files?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        Task {
                            await model.delete(item)
                            dismiss()
                        }
                    }
                }
                .overlay(alignment: .bottom) { SavedToast(text: model.toast) { model.toast = nil } }
                .sheet(isPresented: $showInfo) { SavedItemInfoSheet(itemID: item.id, model: model) }
                .sheet(item: $picking) { SavedMediaPicker(itemID: item.id, target: $0, model: model) }
                .sheet(item: $signingIn) { site in
                    SavedLoginSheet(site: site) {
                        signingIn = nil
                        Task {
                            await model.refreshSignIns()
                            if model.signedIn.contains(site) { model.retry(item) }
                        }
                    }
                }
                .task(id: item.id) {
                    if !item.isRead && item.state == .ready { await model.setRead(item, true) }
                }
        } else {
            ContentUnavailableView("Item Deleted", systemImage: "bookmark.slash")
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ item: SavedItem, _ model: SavedModel) -> some View {
        let folder = model.store.folder(for: item.id)
        let page = mode == .snapshot ? (item.file(.snapshot) ?? item.file(.reader)) : (item.file(.reader) ?? item.file(.snapshot))
        if item.state == .awaitingApproval {
            List { SavedApprovalRow(item: item) }
        } else if let page {
            VStack(spacing: 0) {
                banner(item, model)
                if item.file(.reader) != nil && item.file(.snapshot) != nil {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                SavedWebView(file: folder.appendingPathComponent(page.path), folder: folder) { url in safari = SafariTarget(url: url) }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    banner(item, model)
                    header(item)
                    media(item, model)
                    if let doc = item.file(.document) { document(doc, item, model) }
                    if let caption = item.excerpt, !caption.isEmpty {
                        Text(caption).font(.body).textSelection(.enabled)
                    }
                    let captions = item.files(.caption)
                    if !captions.isEmpty {
                        Text("Captions saved: " + captions.compactMap { $0.lang }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
        }
    }

    @ViewBuilder private func banner(_ item: SavedItem, _ model: SavedModel) -> some View {
        switch item.state {
        case .partial, .failed:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(item.problem ?? (item.state == .partial ? SavedArchiver.mediaProblem : "Could not be saved"),
                          systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    Spacer()
                    Button("Details") { showInfo = true }.buttonStyle(.borderless)
                    Button("Retry") { model.retry(item) }.buttonStyle(.bordered)
                }
                if item.problem?.contains(SavedArchiver.instagramSignInHint) == true {
                    Button { signingIn = .instagram } label: {
                        Label("Sign in to Instagram", systemImage: "person.crop.circle.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        case .downloading, .queued:
            HStack(spacing: 10) {
                if let p = model.progress[item.id] { ProgressView(value: p) } else { ProgressView() }
                Text(item.state == .queued ? (item.problem ?? "Waiting to download") : "Downloading…").font(.subheadline)
            }
            .padding(12)
        case .ready, .awaitingApproval:
            EmptyView()
        }
    }

    private func header(_ item: SavedItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).font(.title2.bold())
            let meta = [item.author, item.site, item.publishedAt.map { $0.formatted(date: .abbreviated, time: .omitted) }]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
            if !item.tags.isEmpty {
                Text(item.tags.map { "#" + $0 }.joined(separator: " ")).font(.caption).foregroundStyle(.tint)
            }
        }
    }

    /// The item's photos and videos in their order (a carousel stays a carousel, photos and videos mixed): one is
    /// shown as it is, several as a swipeable gallery.
    @ViewBuilder private func media(_ item: SavedItem, _ model: SavedModel) -> some View {
        let gallery = model.media(of: item)
        let wide = item.kind == .youtube || item.kind == .video
        if gallery.count > 1 {
            TabView {
                ForEach(gallery, id: \.path) { f in
                    SavedMediaPage(url: model.fileURL(f, of: item), isVideo: f.role == .video, tracksTime: item.kind != .youtube)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .frame(height: 480)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text("\(gallery.count) items: swipe to see them all")
                .font(.caption).foregroundStyle(.secondary)
        } else if let only = gallery.first {
            if only.role == .video {
                SavedVideoPlayer(url: model.fileURL(only, of: item), tracksTime: item.kind != .youtube)
                    .modifier(SavedMediaFrame(wide: wide))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                AsyncImage(url: model.fileURL(only, of: item)) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        } else if let thumb = item.file(.thumbnail) {
            AsyncImage(url: model.fileURL(thumb, of: item)) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder private func document(_ file: SavedFile, _ item: SavedItem, _ model: SavedModel) -> some View {
        let url = model.fileURL(file, of: item)
        if file.mime == "application/pdf" || url.pathExtension.lowercased() == "pdf" {
            SavedPDFView(url: url).frame(height: 560).clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            ShareLink(item: url) { Label("Open “\(file.path)” in…", systemImage: "square.and.arrow.up") }
        }
    }

    // MARK: Actions

    @ToolbarContentBuilder private func toolbar(_ item: SavedItem, _ model: SavedModel) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await model.setFavorite(item, !item.isFavorite) }
            } label: {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
            }
            .accessibilityLabel(item.isFavorite ? "Unfavourite" : "Favourite")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { Task { await model.setRead(item, !item.isRead) } } label: {
                    Label(item.isRead ? "Mark as Unread" : "Mark as Read", systemImage: item.isRead ? "circle" : "checkmark.circle")
                }
                Button { tagText = item.tags.joined(separator: ", "); editingTags = true } label: { Label("Tags…", systemImage: "tag") }
                Divider()
                // Several photos or videos (a carousel, a mixed post) open the picker first; one goes directly.
                let mediaCount = model.media(of: item).count
                if mediaCount > 0 {
                    if mediaCount > 1 {
                        Button { picking = .photos } label: { Label("Save to Photos…", systemImage: "photo.badge.plus") }
                    } else {
                        Button { Task { await model.saveToPhotos(item) } } label: { Label("Save to Photos", systemImage: "photo.badge.plus") }
                    }
                    if SavedMediaPick.needsPicker(item, for: .exploreIT) {
                        Button { picking = .exploreIT } label: { Label("Upload to ExploreIT…", systemImage: "photo.on.rectangle") }
                    } else if !item.files(.image).isEmpty {
                        Button { Task { await model.send(item, to: .exploreIT) } } label: { Label("Upload to ExploreIT", systemImage: "photo.on.rectangle") }
                    }
                    if SavedMediaPick.needsPicker(item, for: .smileAI) {
                        // AI Photos or Shorts for the videos is chosen in the picker.
                        Button { picking = .smileAI } label: { Label("Upload to SmileAI…", systemImage: "face.smiling") }
                    } else if item.files(.video).isEmpty {
                        Button { Task { await model.send(item, to: .smileAI, smile: .ai) } } label: { Label("Upload to SmileAI", systemImage: "face.smiling") }
                    } else {
                        // Videos choose AI Photos or Shorts (the last choice first); photos always go to AI Photos.
                        Menu {
                            ForEach(Self.smileOrder(), id: \.self) { f in
                                Button { Task { await model.send(item, to: .smileAI, smile: f) } } label: { Text(SmileUploadTarget.title(f)) }
                            }
                        } label: {
                            Label("Upload to SmileAI", systemImage: "face.smiling")
                        }
                    }
                }
                if item.link != nil {
                    Button { Task { await model.send(item, to: .socialQueue) } } label: { Label("Add to Buffer Queue", systemImage: "paperplane") }
                }
                if model.canAddToWatchlist(item) {
                    Button { Task { await model.addToWatchlist(item) } } label: { Label("Add to Watchlist", systemImage: "film") }
                }
                Divider()
                if let link = item.link {
                    ShareLink(item: link) { Label("Share Link", systemImage: "square.and.arrow.up") }
                    Button { safari = SafariTarget(url: link) } label: { Label("Open Original", systemImage: "safari") }
                }
                if let main = (item.files(.video) + item.files(.document) + item.files(.image)).first {
                    ShareLink(item: model.fileURL(main, of: item)) { Label("Share File", systemImage: "doc") }
                }
                if item.state.canRetry || item.state == .ready, item.link != nil {
                    Button { model.retry(item) } label: { Label(item.state == .ready ? "Download Again" : "Retry", systemImage: "arrow.clockwise") }
                }
                Button { showInfo = true } label: { Label("Info & Diagnostics", systemImage: "info.circle") }
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    /// AI Photos and Shorts, the one the last video went to first.
    static func smileOrder() -> [SmileFolder] {
        let last = SmileUploadTarget.remembered(in: ShareContainer.defaults()) ?? .ai
        return [last] + SmileFolder.allCases.filter { $0 != last }
    }
}

/// One page of the gallery: a photo fitted to the page, or a video player.
struct SavedMediaPage: View {
    let url: URL
    let isVideo: Bool
    var tracksTime = true

    var body: some View {
        if isVideo {
            SavedVideoPlayer(url: url, tracksTime: tracksTime)
        } else {
            AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
        }
    }
}

/// 16:9 for YouTube and video files; a tall frame for social videos (reels, TikToks are vertical).
struct SavedMediaFrame: ViewModifier {
    let wide: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if wide {
            content.aspectRatio(16 / 9, contentMode: .fit)
        } else {
            content.frame(height: 520)
        }
    }
}

/// What the last download did, step by step, and "Copy Diagnostics" (no cookies, tokens or signed addresses) to paste
/// in a chat.
struct SavedItemInfoSheet: View {
    let itemID: String
    let model: SavedModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let item = model.item(itemID) {
                    Section("Status") {
                        LabeledContent("State", value: item.state.rawValue)
                        if let p = item.problem { Text(p).font(.subheadline) }
                        LabeledContent("Attempts", value: "\(item.attempts)")
                        LabeledContent("Files", value: "\(item.files.count) · \(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))")
                        if let link = item.link { Text(SavedDiagnostics.address(link)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    Section {
                        if item.diagnostics.isEmpty {
                            Text("No steps recorded yet: they are kept from the next download on.").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(Array(item.diagnostics.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    } header: {
                        Text("Last Download")
                    } footer: {
                        Text("Copy Diagnostics puts these lines on the clipboard, without cookies, tokens or signed addresses.")
                    }
                    Section {
                        Button { model.copyDiagnostics(item) } label: { Label("Copy Diagnostics", systemImage: "doc.on.doc") }
                        if item.state.canRetry || item.state == .ready, item.link != nil {
                            Button { model.retry(item); dismiss() } label: { Label("Download Again", systemImage: "arrow.clockwise") }
                        }
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .overlay(alignment: .bottom) { SavedToast(text: model.toast) { model.toast = nil } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A saved video, played from its file. The time it plays counts as time spent on videos (Life Clock).
struct SavedVideoPlayer: View {
    let url: URL
    /// Off for YouTube items (their time comes from the watch history).
    var tracksTime = true
    @State private var player: AVPlayer?
    @State private var playing = false

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onDisappear { player?.pause() }
            .task(id: player.map(ObjectIdentifier.init)) {
                // the player's own controls start and stop it: read it once a second
                guard let player else { return }
                while !Task.isCancelled {
                    let now = player.timeControlStatus == .playing
                    if now != playing { playing = now }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            // YouTube comes from the Google Takeout watch history (Time Spent › YouTube & Shorts): only the other
            // videos (reels, TikToks, files) are measured here, so nothing is counted twice
            .tracksTimeSpent(.videos, while: playing && tracksTime)
    }
}

struct SavedPDFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}
