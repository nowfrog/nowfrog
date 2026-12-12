import SwiftUI
import AVKit
import ImageIO
import NowfrogCore

/// Full screen: swipe between photos, pinch or double-tap to zoom, Info, favorite and the actions. The thumbnail shows
/// at once; the original replaces it when Google Drive is connected.
struct PhotoViewer: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let indices: [Int]
    @State private var current: Int?
    @State private var showInfo = false
    @State private var chrome = true
    @State private var pickingAlbum = false

    init(indices: [Int], start: Int) {
        self.indices = indices
        _current = State(initialValue: start)
    }

    private var model: PhotosModel { env.photos }
    private var entry: PhotoEntry? {
        guard let c = current, indices.indices.contains(c) else { return nil }
        return model.photos[indices[c]]
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(indices.indices, id: \.self) { pos in
                    PhotoPage(entry: model.photos[indices[pos]], chrome: $chrome)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(pos)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .overlay(alignment: .top) { if chrome { topBar } }
        .overlay(alignment: .bottom) { if chrome { bottomBar } }
        .statusBarHidden(!chrome)
        .sheet(isPresented: $showInfo) {
            if let entry { PhotoInfoView(entry: entry).environment(env).presentationDetents([.medium, .large]) }
        }
        .sheet(isPresented: $pickingAlbum) {
            if let entry { PhotoAlbumPicker(ids: [entry.id]).environment(env) }
        }
        .overlay(alignment: .bottom) { PhotoToast() }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)) }
            Spacer()
            if let e = entry {
                VStack(spacing: 1) {
                    Text(model.library.meta[e.id]?.title ?? e.takenDate()?.formatted(date: .long, time: .omitted) ?? "Undated")
                        .font(.subheadline.weight(.semibold))
                    if let t = e.takenDate() {
                        Text(t.formatted(date: .omitted, time: .shortened) + (e.place.map { " · " + $0 } ?? ""))
                            .font(.caption)
                    }
                }
                .lineLimit(1)
            }
            Spacer()
            Button { showInfo = true } label: { Image(systemName: "info.circle").font(.title3) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 54)
        .padding(.bottom, 10)
        .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var bottomBar: some View {
        HStack(spacing: 34) {
            if let e = entry {
                Button { Task { await model.toggleFavorite(e.id) } } label: {
                    Image(systemName: model.library.isFavorite(e.id) ? "heart.fill" : "heart")
                }
                Button { pickingAlbum = true } label: { Image(systemName: "rectangle.stack.badge.plus") }
                PhotoActionsMenu(ids: [e.id]) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .padding(.horizontal, 26)
        .background(.ultraThinMaterial.opacity(0.8), in: Capsule())
        .padding(.bottom, 36)
    }
}

/// One page: zoomable image (thumbnail, then the original), or a video that plays from the downloaded original.
private struct PhotoPage: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    @Binding var chrome: Bool
    @State private var image: UIImage?
    @State private var full = false
    @State private var player: AVPlayer?
    @State private var loadingVideo = false
    @State private var note: String?

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .onAppear { player.play() }
                    .onDisappear { player.pause() }
            } else {
                ZoomableImage(image: image ?? env.photos.thumbs.cached(entry.id)) { chrome.toggle() }
                if entry.isVideo {
                    Button { Task { await playVideo() } } label: {
                        if loadingVideo {
                            ProgressView().tint(.white).controlSize(.large)
                        } else {
                            Image(systemName: "play.circle.fill").font(.system(size: 64)).foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    .disabled(loadingVideo)
                }
            }
            if let note {
                VStack {
                    Spacer()
                    Text(note).font(.footnote).foregroundStyle(.white).padding(8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(.bottom, 110)
                }
            }
        }
        .task(id: entry.id) { await load() }
    }

    private func load() async {
        if image == nil { image = await env.photos.thumbs.image(for: entry) }
        guard !entry.isVideo, !full, env.photos.originals.connected else { return }
        do {
            let data = try await env.photos.originals.data(for: entry)
            let big = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: 3000) }.value
            if let big {
                image = big
                full = true
            }
        } catch {
            note = error.localizedDescription
        }
    }

    private func playVideo() async {
        guard env.photos.originals.connected else {
            note = GoogleDriveError.notConnected.errorDescription
            return
        }
        loadingVideo = true
        defer { loadingVideo = false }
        do {
            let url = try await env.photos.originals.file(for: entry)
            player = AVPlayer(url: url)
        } catch {
            note = error.localizedDescription
        }
    }
}

/// Decodes at most `maxPixel` on the long side, honouring the EXIF orientation.
func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return UIImage(cgImage: cg)
}

/// A UIScrollView around an image: pinch to zoom, double-tap to zoom in/out, single tap to hide the controls.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?
    var onTap: () -> Void = {}

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 6
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .black
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.frame = sv.bounds
        iv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sv.addSubview(iv)
        context.coordinator.imageView = iv
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        sv.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        sv.addGestureRecognizer(single)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func singleTap() { onTap() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            if sv.zoomScale > 1 {
                sv.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: imageView)
                let size = CGSize(width: sv.bounds.width / 2.5, height: sv.bounds.height / 2.5)
                sv.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

/// Title, caption and everything the index knows about a photo.
struct PhotoInfoView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let entry: PhotoEntry
    @State private var title = ""
    @State private var caption = ""

    private var model: PhotosModel { env.photos }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                    TextField("Add a caption", text: $caption, axis: .vertical)
                        .lineLimit(1...6)
                }
                Section {
                    if let d = entry.takenDate() {
                        LabeledContent("Date", value: d.formatted(date: .complete, time: .shortened))
                    } else {
                        LabeledContent("Date", value: "Undated")
                    }
                    if let place = entry.place { LabeledContent("Place", value: place) }
                    if let g = entry.gps, g.count == 2 {
                        Link(destination: URL(string: "https://maps.apple.com/?ll=\(g[0]),\(g[1])")!) {
                            Label(String(format: "%.5f, %.5f", g[0], g[1]), systemImage: "map")
                        }
                    }
                    let people = model.library.names(for: entry)
                    if !people.isEmpty { LabeledContent("People", value: people.joined(separator: ", ")) }
                    let albums = model.library.albums(containing: entry.id).map(\.name)
                    if !albums.isEmpty { LabeledContent("Albums", value: albums.joined(separator: ", ")) }
                    LabeledContent("File", value: entry.fileName)
                    if let w = entry.w, let h = entry.h { LabeledContent("Size", value: "\(w) × \(h)") }
                }
                if let text = entry.text, !text.isEmpty {
                    Section("Text in the photo") { Text(text).font(.callout).textSelection(.enabled) }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            title = model.library.meta[entry.id]?.title ?? ""
            caption = model.library.meta[entry.id]?.caption ?? ""
        }
        .onDisappear { save() }
    }

    private func save() {
        let m = model.library.meta[entry.id]
        guard title != (m?.title ?? "") || caption != (m?.caption ?? "") else { return }
        let t = title, c = caption, id = entry.id
        Task { await model.setMeta(id, title: t, caption: c) }
    }
}
