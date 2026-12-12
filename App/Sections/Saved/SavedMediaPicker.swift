import SwiftUI
import AVFoundation
import NowfrogCore

/// Choose which photos and videos of a carousel or mixed post go to Photos, ExploreIT or SmileAI: a grid of the saved
/// files, nothing selected at first, tap to toggle, Select All / Deselect All, "2 of 7 selected" in the title. For
/// SmileAI, when a video is selected, AI Photos or Shorts for the videos is chosen here too (the last choice first);
/// photos always go to AI Photos.
struct SavedMediaPicker: View {
    let itemID: String
    let target: SavedMediaTarget
    let model: SavedModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var smile: SmileFolder = SavedItemView.smileOrder().first ?? .ai

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        NavigationStack {
            Group {
                if let item = model.item(itemID) {
                    content(item)
                } else {
                    ContentUnavailableView("Item Deleted", systemImage: "bookmark.slash")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func content(_ item: SavedItem) -> some View {
        let files = SavedMediaPick.eligible(item, for: target)
        let chosen = SavedMediaPick.ordered(selected, in: files)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(target.prompt).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button(SavedMediaPick.allSelected(selected, in: files) ? "Deselect All" : "Select All") {
                        selected = SavedMediaPick.toggledAll(selected, in: files)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
                if SavedMediaPick.needsSmileChoice(chosen, for: target) {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Videos go to", selection: $smile) {
                            ForEach(SavedItemView.smileOrder(), id: \.self) { Text(SmileUploadTarget.title($0)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Text("Videos go to \(SmileUploadTarget.title(smile)); photos always go to AI Photos.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(files, id: \.path) { f in
                        let on = selected.contains(f.path)
                        SavedPickTile(url: model.fileURL(f, of: item), isVideo: f.role == .video, isSelected: on)
                            .onTapGesture { selected = SavedMediaPick.toggled(selected, f.path) }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(f.role == .video ? "Video" : "Photo")
                            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(SavedMediaPick.counter(selected: chosen.count, of: files.count))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(target.confirmTitle) { confirm(item, chosen) }
                    .fontWeight(.semibold)
                    .disabled(chosen.isEmpty)
            }
        }
    }

    private func confirm(_ item: SavedItem, _ chosen: [SavedFile]) {
        guard !chosen.isEmpty else { return }
        let target = target
        let folder: SmileFolder? = SavedMediaPick.needsSmileChoice(chosen, for: target) ? smile : (target == .smileAI ? .ai : nil)
        let model = model
        dismiss()
        Task {
            if let destination = target.shareDestination {
                await model.send(item, to: destination, smile: folder, files: chosen)
            } else {
                await model.saveToPhotos(item, files: chosen)
            }
        }
    }
}

/// A square tile of the picker: the saved photo or a frame of the video (play badge and length), a checkmark when
/// selected.
struct SavedPickTile: View {
    let url: URL
    let isVideo: Bool
    let isSelected: Bool
    @State private var image: UIImage?
    @State private var seconds: Double?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    Rectangle().fill(Color(.tertiarySystemFill))
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: isVideo ? "video" : "photo").foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.3))
                    .shadow(radius: 1)
                    .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                        if let seconds { Text(SavedMediaPick.durationText(seconds)).monospacedDigit() }
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(5)
                }
            }
            .contentShape(Rectangle())
            .task(id: url) { await load() }
    }

    private func load() async {
        let preview = await Self.preview(url, isVideo: isVideo, px: 360)
        image = preview.image
        seconds = preview.seconds
    }

    /// The tile's picture (a frame a little after the start for a video) and the video's length, off the main actor.
    nonisolated static func preview(_ url: URL, isVideo: Bool, px: Int) async -> (image: UIImage?, seconds: Double?) {
        guard isVideo else { return (await SmileMediaLoader.decode(url, px: px), nil) }
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration)
        let image = await SmileMediaLoader.poster(asset, px: px)
        return (image, duration.map(\.seconds).flatMap { $0.isFinite ? $0 : nil })
    }
}
