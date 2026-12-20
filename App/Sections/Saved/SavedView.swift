import SwiftUI
import PhotosUI
import NowfrogCore

/// Library › Saved: a read-later archive kept on the phone (pages, videos, posts, files), searchable, with tags,
/// unread and favourite marks, filters by type and the space it uses.
struct SavedView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var query = SavedQuery()
    @State private var showInfo = false
    @State private var adding = false
    @State private var newLink = ""
    @State private var pickingMedia = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var pickingFiles = false

    var body: some View {
        let model = env.saved
        let shown = query.apply(model.items) { model.fullText($0) }
        List {
            PageSearchSection(grouped: true)
            if !model.awaitingApproval.isEmpty {
                Section("From Claude") {
                    ForEach(model.awaitingApproval, id: \.id) { item in SavedApprovalRow(item: item) }
                }
            }
            if let importing = model.importing {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Importing \(importing.done + 1) of \(importing.total)…", systemImage: "square.and.arrow.down")
                            .font(.subheadline)
                        ProgressView(value: Double(importing.done), total: Double(max(importing.total, 1)))
                    }
                }
            }
            Section {
                filters(model)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            // In the list, under the filters: over it, the text covered them and the search field.
            if model.loaded && model.items.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("Nothing Saved Yet", systemImage: "bookmark")
                    } description: {
                        Text("Share a page, a video, a post or a file to nowfrog, or tap + to add a link, photos, videos or files. Everything is kept on this iPhone for offline reading.")
                    }
                }
                .listRowBackground(Color.clear)
            } else if model.loaded && shown.isEmpty {
                Section { ContentUnavailableView.search(text: query.text) }
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(shown.filter { $0.state != .awaitingApproval }, id: \.id) { item in
                    ItemLink(route: .saved(item.id)) { SavedRow(item: item, progress: model.progress[item.id]) }
                        .swipeActions(edge: .leading) {
                            Button {
                                Task { await model.setRead(item, !item.isRead) }
                            } label: {
                                Label(item.isRead ? "Unread" : "Read", systemImage: item.isRead ? "circle.fill" : "checkmark.circle")
                            }
                            .tint(.blue)
                            Button {
                                Task { await model.setFavorite(item, !item.isFavorite) }
                            } label: {
                                Label(item.isFavorite ? "Unfavourite" : "Favourite", systemImage: item.isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await model.delete(item) }
                            } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            } footer: {
                Text("\(model.items.count) item\(model.items.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: Int64(model.bytesUsed), countStyle: .file)) on this iPhone")
            }
        }
        // nothing saved: the empty state stays put instead of bouncing with an empty list behind it
        .scrollBounceBehavior(model.items.isEmpty ? .basedOnSize : .automatic)
        .navigationTitle("Saved")
        .contentSearchable(text: $query.text, prompt: "Titles, text, tags")
        .refreshable { await model.drainInbox() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showInfo = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Saved Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { newLink = UIPasteboard.general.url?.absoluteString ?? ""; adding = true } label: {
                        Label("Link", systemImage: "link")
                    }
                    Button { pickingMedia = true } label: { Label("Photo or Video", systemImage: "photo.on.rectangle") }
                    Button { pickingFiles = true } label: { Label("File", systemImage: "doc") }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add to Saved")
                .disabled(model.importing != nil)
            }
        }
        .alert("Save a Link", isPresented: $adding) {
            TextField("https://", text: $newLink)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        }
        // the originals (HEIC, ProRes…) as they are in Photos: no re-encoding
        .photosPicker(isPresented: $pickingMedia, selection: $picked, maxSelectionCount: nil, selectionBehavior: .ordered,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await model.importPicked(items) }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await model.importDocuments(urls) }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showInfo) { SavedInfoSheet(model: model) }
        .alert("Saved", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) { SavedToast(text: model.toast) { model.toast = nil } }
    }

    @ViewBuilder private func filters(_ model: SavedModel) -> some View {
        Picker("Show", selection: $query.show) {
            ForEach(SavedQuery.Show.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All Types", selected: query.group == nil) { query.group = nil }
                ForEach(SavedGroup.allCases, id: \.self) { g in
                    chip(g.title, selected: query.group == g) { query.group = query.group == g ? nil : g }
                }
                ForEach(SavedQuery.tags(in: model.items), id: \.self) { tag in
                    chip("#" + tag, selected: query.tag == tag) { query.tag = query.tag == tag ? nil : tag }
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func save() {
        let text = newLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            env.saved.errorMessage = "That is not a web address."
            return
        }
        Task {
            do { try await env.saved.add(url, title: nil, tags: [], origin: .app) } catch { env.saved.errorMessage = error.localizedDescription }
        }
    }
}

/// "Claude wants to save example.com" with Save and Ignore: nothing is fetched before Save.
struct SavedApprovalRow: View {
    let item: SavedItem
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                if let url = item.url {
                    Text("Claude wants to save **\(item.link?.host ?? url)**")
                } else {
                    // a file Claude sent: already on the phone, kept only after Save
                    Text("Claude wants to save the file **\(item.files.first?.path ?? item.title)**")
                }
            } icon: {
                Image(systemName: "sparkles")
            }
            if let url = item.url {
                Text(url).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else if item.bytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
            }
            if item.url == nil || item.title != SavedArchiver.placeholderTitle(item.link ?? URL(string: "about:blank")!) {
                Text(item.title).font(.subheadline)
            }
            HStack {
                Button("Save") { Task { await env.saved.approve(item) } }
                    .buttonStyle(.borderedProminent)
                Button("Ignore", role: .destructive) { Task { await env.saved.ignore(item) } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SavedRow: View {
    let item: SavedItem
    let progress: Double?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if !item.isRead { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
                    Text(item.title).font(.headline.weight(item.isRead ? .regular : .semibold)).lineLimit(2)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                status
            }
            Spacer(minLength: 0)
            if item.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts = [item.kind.title]
        if let site = item.site ?? item.author { parts.append(site) }
        if item.bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)) }
        if !item.tags.isEmpty { parts.append(item.tags.map { "#" + $0 }.joined(separator: " ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .downloading, .queued:
            if let progress {
                ProgressView(value: progress).frame(maxWidth: 140)
            } else {
                Label(item.state == .queued ? (item.problem ?? "Waiting") : "Downloading…", systemImage: "arrow.down.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .partial:
            Label(item.problem ?? SavedArchiver.mediaProblem, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).lineLimit(2)
        case .failed:
            Label(item.problem ?? "Could not be saved", systemImage: "xmark.octagon")
                .font(.caption).foregroundStyle(.red).lineLimit(2)
        case .ready, .awaitingApproval:
            EmptyView()
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let file = item.file(.thumbnail) ?? item.files(.image).first {
            AsyncImage(url: env.saved.fileURL(file, of: item)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                placeholder
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            Image(systemName: item.kind.symbol).font(.title2).foregroundStyle(.secondary)
        }
    }
}

/// About Saved and its settings: storage, the sites signed in to (Instagram), how each kind of link is kept.
struct SavedInfoSheet: View {
    let model: SavedModel
    @Environment(\.dismiss) private var dismiss
    @State private var signingIn: SavedLoginSite?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Saved keeps a copy of pages, YouTube videos, Instagram, TikTok, X and Reddit posts and files on this iPhone, so they stay readable offline.")
                    Text("For personal use only. What you save belongs to its authors and creators: keep it for yourself, don't republish it.")
                        .fontWeight(.semibold)
                }
                Section("Storage") {
                    LabeledContent("Items", value: "\(model.items.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: Int64(model.bytesUsed), countStyle: .file))
                    Text("Everything is in Files › nowfrog › Saved, one folder per item, and in the full backup.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(SavedLoginSite.allCases, id: \.self) { site in
                        if model.signedIn.contains(site) {
                            LabeledContent(site.title) { Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                            Button("Sign Out of \(site.title)", role: .destructive) { Task { await model.signOut(site) } }
                        } else {
                            Button { signingIn = site } label: { Label("Sign in to \(site.title)", systemImage: "person.crop.circle.badge.plus") }
                        }
                    }
                } header: {
                    Text("Sign-ins")
                } footer: {
                    Text("Optional. Instagram shows stories, and many reels and posts, only to signed-in people. The login stays on this iPhone in its own web storage: never in the backup, never sent to nowfrog's server, only used to ask Instagram for the posts you save.")
                }
                Section("How it works") {
                    Text("Web pages: a clean reader copy with its images, and a full snapshot of the page.")
                    Text("YouTube: the video up to 1080p, with its thumbnail and captions when there are any.")
                    Text("Instagram, TikTok, X, Reddit: the public photos and videos (every item of a carousel), caption and author. When a site refuses, the link, caption and preview stay, with Retry; the item's Info shows why.")
                    Text("Photos, videos and files (shared to nowfrog or added with +) are kept as they are: the original file, name and quality.")
                    Text("Videos a page plays only as a stream (blob:) cannot be downloaded.")
                    Text("Links and files Claude sends wait for your OK before anything is downloaded or kept.")
                }
                .font(.footnote)
            }
            .navigationTitle("Saved Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await model.refreshSignIns() }
            .sheet(item: $signingIn) { site in
                SavedLoginSheet(site: site) {
                    signingIn = nil
                    Task { await model.refreshSignIns() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A short message at the bottom, cleared after a few seconds.
struct SavedToast: View {
    let text: String?
    let clear: () -> Void

    var body: some View {
        if let text {
            Text(text)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(3))
                    clear()
                }
        }
    }
}
