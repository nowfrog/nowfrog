import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import NowfrogCore

/// "Create New Post" (Upload.tsx), for one photo or many: from the photo library or from Files, the same hashtags
/// (and like) for all of them. Each photo waits in the upload queue and goes up on its own, offline-safe.
struct ExploreUploadView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [PhotosPickerItem] = []
    @State private var items: [ExploreUploadItem] = []
    @State private var hashtags = ""
    @State private var like = false
    @State private var loading = false
    @State private var showFiles = false
    @State private var sharing = false
    @FocusState private var tagsFocused: Bool

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 4)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if items.isEmpty && !loading {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.plus").font(.system(size: 40)).foregroundStyle(ExplorePalette.action)
                            Text("Choose one photo or many").font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(items) { item in
                                Color(.tertiarySystemFill)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay { Image(uiImage: item.preview).resizable().scaledToFill() }
                                    .clipped()
                                    .overlay(alignment: .topTrailing) {
                                        Button {
                                            items.removeAll { $0.id == item.id }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .black.opacity(0.6))
                                        }
                                        .padding(3)
                                        .accessibilityLabel("Remove")
                                    }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                        if loading { ProgressView("Reading photos…") }
                    }
                    PhotosPicker(selection: $picks, maxSelectionCount: nil, selectionBehavior: .ordered, matching: .images) {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showFiles = true
                    } label: {
                        Label("Files", systemImage: "folder")
                    }
                }
                Section {
                    TextField("#nature, #beautiful...", text: $hashtags, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($tagsFocused)
                        .onChange(of: tagsFocused) { _, focused in
                            if !focused { hashtags = ExploreTags.normalize(hashtags) }
                        }
                    if !suggestions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(suggestions, id: \.self) { tag in
                                    Button("#\(tag)") { addTag(tag) }
                                        .font(.caption.weight(.semibold))
                                        .buttonStyle(.bordered)
                                        .buttonBorderShape(.capsule)
                                }
                            }
                        }
                    }
                    Toggle(isOn: $like) {
                        Label("Like", systemImage: like ? "heart.fill" : "heart")
                    }
                    .tint(ExplorePalette.like)
                } header: {
                    Text("Hashtags")
                } footer: {
                    Text("The same tags go on every photo. Liked photos show on your Profile.")
                }
            }
            .navigationTitle("Create New Post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sharing {
                        ProgressView()
                    } else {
                        Button(items.count > 1 ? "Share \(items.count) Posts" : "Share Post") { share() }
                            .bold()
                            .disabled(items.isEmpty || loading)
                    }
                }
            }
            .onChange(of: picks) { _, new in load(new) }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { loadFiles(urls) }
            }
            .interactiveDismissDisabled(sharing)
        }
    }

    /// Popular tags matching the word being typed (or the most used ones), not already in the field.
    private var suggestions: [String] {
        let have = Set(ExploreTags.parse(hashtags))
        let typing = hashtags.last.map { $0.isWhitespace || $0 == "," } == false ? (ExploreTags.parse(hashtags).last ?? "") : ""
        let all = env.exploreit.tags.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        let matching = all.filter { !have.contains($0.name) || $0.name == typing }
            .filter { typing.isEmpty || ($0.name.hasPrefix(typing) && $0.name != typing) }
        return Array(matching.prefix(12).map(\.name))
    }

    private func addTag(_ tag: String) {
        var parts = ExploreTags.parse(hashtags)
        if let last = parts.last, tag.hasPrefix(last), !(hashtags.last?.isWhitespace ?? true) { parts.removeLast() }
        if !parts.contains(tag) { parts.append(tag) }
        hashtags = parts.map { "#\($0)" }.joined(separator: " ") + " "
    }

    private func load(_ new: [PhotosPickerItem]) {
        guard !new.isEmpty else { return }
        loading = true
        Task {
            for pick in new {
                if let data = try? await pick.loadTransferable(type: Data.self) { await append(data) }
            }
            picks = []
            loading = false
        }
    }

    private func loadFiles(_ urls: [URL]) {
        loading = true
        Task {
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: url)
                if access { url.stopAccessingSecurityScopedResource() }
                if let data { await append(data) }
            }
            loading = false
        }
    }

    private func append(_ data: Data) async {
        let preview = await Task.detached(priority: .userInitiated) { ExploreUploadItem.preview(data) }.value
        items.append(ExploreUploadItem(data: data, preview: preview ?? UIImage()))
    }

    /// One tap, one batch: the button turns into a spinner, so a second tap cannot add the photos twice (B13).
    private func share() {
        guard !sharing, !items.isEmpty else { return }
        sharing = true
        let tags = ExploreTags.normalize(hashtags)
        let rating = like ? 5 : 0
        let batch = items.map(\.data)
        Task {
            _ = await env.exploreit.add(batch, hashtags: tags, rating: rating)
            sharing = false
            dismiss()
        }
    }
}

struct ExploreUploadItem: Identifiable {
    let id = UUID()
    let data: Data
    let preview: UIImage

    nonisolated static func preview(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 240]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
