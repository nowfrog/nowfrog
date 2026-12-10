import SwiftUI
import PhotosUI
import UIKit
import NowfrogCore

enum ShopRoute: Hashable {
    case item(Int)
    case container(Int)
}

enum ShopTab: String, CaseIterable, Identifiable {
    case search = "Search"
    case room = "Room"
    case trash = "Trash"
    case stats = "Stats"
    var id: String { rawValue }
}

/// A rounded-square thumbnail from FrogShop (cached), or a placeholder.
struct ShopPhotoView: View {
    let photo: ShopPhoto?
    var cornerRadius: CGFloat = 12
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        // Takes exactly the size it is given (a ZStack would grow to the filled photo and spill out of its frame).
        // A photo already in memory is drawn in the first frame, not after `.task` runs (no blank flash).
        let shown = image ?? photo.flatMap { env.shop.photos.cached($0) }
        MediaFrame(cornerRadius: cornerRadius) {
            Color(.tertiarySystemFill)
            if let shown {
                Image(uiImage: shown).resizable().scaledToFill()
            } else {
                Image(systemName: "shippingbox").font(.title3).foregroundStyle(.tertiary)
            }
        }
        .task(id: photo) {
            guard let photo else { image = nil; return }
            if let hit = env.shop.photos.cached(photo) { image = hit; return }
            image = nil
            image = await env.shop.photos.image(for: photo)
        }
        .accessibilityHidden(true)
    }
}

/// A list row: thumbnail, title, where it is, and a chip when it's in the trash.
struct ShopItemRow: View {
    let item: ShopItem
    let catalog: ShopCatalog

    var body: some View {
        HStack(spacing: 12) {
            ShopPhotoView(photo: catalog.cover(of: item.id))
                .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    Text(catalog.whereLine(item)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if item.isSold {
                        ShopChip(text: "sold", tint: .green)
                    } else if item.isTrashed {
                        ShopChip(text: "in the trash", tint: .secondary)
                    }
                    if item.id < 0 { ShopChip(text: "not sent", tint: .orange) }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct ShopChip: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: .capsule)
    }
}

struct ShopPill: View {
    let text: String
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(tint)
            .background(tint.opacity(0.13), in: .capsule)
    }
}

extension ShopItemStatus {
    var tint: Color {
        switch self {
        case .forSale: return .blue
        case .sold: return .green
        case .notListed: return .gray
        case .missing: return .orange
        case .other: return .gray
        }
    }
}

enum ShopFormat {
    static func day(_ iso: String?) -> String {
        guard let d = ShopDate.parse(iso) else { return "—" }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    static func money(_ value: Decimal?, _ currency: String? = "EUR") -> String {
        guard let value else { return "No price" }
        return value.money(currency ?? "EUR")
    }
}

/// Camera capture (the web page used `capture=environment`).
struct ShopCameraPicker: UIViewControllerRepresentable {
    let onImage: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ShopCameraPicker
        init(_ parent: ShopCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.95) {
                parent.onImage(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

/// "Take photo" and "Choose photos" side by side; hands back the raw image data.
struct ShopPhotoButtons: View {
    let hasPhotos: Bool
    let onImages: ([Data]) -> Void
    @State private var selection: [PhotosPickerItem] = []
    @State private var showCamera = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                showCamera = true
            } label: {
                Label(hasPhotos ? "Take Another" : "Take Photo", systemImage: "camera.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    // Inside a list row the icon picked up the tint and vanished on the orange fill.
                    .foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            PhotosPicker(selection: $selection, maxSelectionCount: 12, matching: .images) {
                Label("Choose", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        .fullScreenCover(isPresented: $showCamera) {
            ShopCameraPicker { onImages([$0]) }.ignoresSafeArea()
        }
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            selection = []
            Task {
                var out: [Data] = []
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self) { out.append(data) }
                }
                if !out.isEmpty { onImages(out) }
            }
        }
    }
}

/// Containers for pickers: "23 · Lego (12)".
struct ShopContainerPicker: View {
    let title: String
    let catalog: ShopCatalog
    @Binding var selection: Int?

    var body: some View {
        Picker(title, selection: $selection) {
            Text("No container").tag(Int?.none)
            ForEach(catalog.containers) { c in
                Text("\(c.label) (\(catalog.count(in: c.id)))").tag(Int?.some(c.id))
            }
        }
    }
}
