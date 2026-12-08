import SwiftUI
import NowfrogCore

/// Add an item: what it is, which container, the listing link if it's already published, photos.
/// Works offline: the item gets a local number and is sent (with its photos, in order) when the network is back.
struct ShopAddView: View {
    let onCreated: (Int) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var containerId: Int?
    @State private var link = ""
    @State private var photos: [Data] = []
    @State private var preview: [UIImage] = []
    @State private var error: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section("What it is") {
                    TextField("Name", text: $title)
                        .submitLabel(.next)
                }
                Section {
                    ShopContainerPicker(title: "Container", catalog: env.shop.catalog, selection: $containerId)
                }
                Section {
                    TextField("https://www.vinted.it/items/…", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Listing link (if it's already published)")
                } footer: {
                    if let problem = linkProblem {
                        Text(problem).foregroundStyle(.red)
                    } else {
                        Text("Vinted, Wallapop or eBay.")
                    }
                }
                Section("Photos") {
                    if !preview.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(preview.enumerated()), id: \.offset) { index, image in
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipShape(.rect(cornerRadius: 10))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                photos.remove(at: index)
                                                preview.remove(at: index)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .buttonStyle(.plain)
                                            .padding(3)
                                            .accessibilityLabel("Remove Photo")
                                        }
                                }
                            }
                        }
                    }
                    ShopPhotoButtons(hasPhotos: !photos.isEmpty) { images in
                        Task { await addImages(images) }
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Add", action: add).disabled(!canAdd)
                    }
                }
            }
        }
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedLink: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var linkProblem: String? {
        guard !trimmedLink.isEmpty else { return nil }
        do {
            _ = try ShopLinkParser.parse(trimmedLink)
            return nil
        } catch {
            return ShopModel.describe(error)
        }
    }

    private var canAdd: Bool { !trimmedTitle.isEmpty && linkProblem == nil && !working }

    /// Reduced on the device to 400 px JPEG, like the web page, before anything is kept.
    private func addImages(_ images: [Data]) async {
        for data in images {
            guard let jpeg = await ShopImages.thumbnailJPEG(from: data), let image = UIImage(data: jpeg) else {
                error = "That photo can't be read."
                continue
            }
            photos.append(jpeg)
            preview.append(image)
        }
    }

    private func add() {
        guard canAdd else { return }
        working = true
        error = nil
        let title = trimmedTitle
        let link = trimmedLink.isEmpty ? nil : trimmedLink
        let container = containerId
        let photos = self.photos
        Task {
            do {
                let id = try await env.shop.create(title: title, containerId: container, link: link, photos: photos)
                dismiss()
                onCreated(id)
            } catch {
                self.error = ShopModel.describe(error)
            }
            working = false
        }
    }
}
