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
            HStack {
                Label(item.problem ?? (item.state == .partial ? SavedArchiver.mediaProblem : "Could not be saved"),
                      systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                Spacer()
                Button("Retry") { model.retry(item) }.buttonStyle(.bordered)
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

    @ViewBuilder private func media(_ item: SavedItem, _ model: SavedModel) -> some View {
        let videos = item.files(.video)
        let images = item.files(.image)
        ForEach(videos, id: \.path) { v in
            SavedVideoPlayer(url: model.fileURL(v, of: item))
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        if !images.isEmpty {
            TabView {
                ForEach(images, id: \.path) { f in
                    AsyncImage(url: model.fileURL(f, of: item)) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                }
            }
            .tabViewStyle(.page)
            .frame(height: 380)
        } else if videos.isEmpty, let thumb = item.file(.thumbnail) {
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
                if !model.media(of: item).isEmpty {
                    Button { Task { await model.saveToPhotos(item) } } label: { Label("Save to Photos", systemImage: "photo.badge.plus") }
                    if !item.files(.image).isEmpty {
                        Button { Task { await model.send(item, to: .exploreIT) } } label: { Label("Upload to ExploreIT", systemImage: "photo.on.rectangle") }
                    }
                    if item.files(.video).isEmpty {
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

/// A saved video, played from its file.
struct SavedVideoPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onDisappear { player?.pause() }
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
