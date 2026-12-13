import SwiftUI
import AVKit
import ImageIO
import NowfrogCore

/// Full screen, always black: swipe between photos, pinch or double-tap to zoom, tap to hide the controls, swipe up for
/// Info, pull down (or pinch in) to zoom back into the grid cell (the system zoom transition). The thumbnail shows at
/// once; the original replaces it when Google Drive is connected.
struct PhotoViewer: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// The photos to swipe through (ids: a delete drops one and shows the next).
    @State private var ids: [String]
    /// A collection opened from Info (a person, a place, a tag): the host closes the viewer and pushes it.
    let onRoute: (PhotosRoute) -> Void
    @State private var current: String?
    @State private var showInfo = false
    @State private var chrome = true
    @State private var pickingAlbum = false
    @State private var titling = false
    @State private var titleText = ""
    @State private var favoriteTap = 0
    @State private var deleting: [String]?

    init(ids: [String], start: String, onRoute: @escaping (PhotosRoute) -> Void) {
        _ids = State(initialValue: ids)
        self.onRoute = onRoute
        _current = State(initialValue: start)
    }

    private var model: PhotosModel { env.photos }
    private var entry: PhotoEntry? { current.flatMap(model.photo) }

    /// After a delete: the next photo (the previous one at the end); the viewer closes when none is left.
    private func removed(_ gone: [String]) {
        let drop = Set(gone)
        guard let c = current, drop.contains(c), let pos = ids.firstIndex(of: c) else {
            ids.removeAll { drop.contains($0) }
            return
        }
        let next = ids[pos...].dropFirst().first { !drop.contains($0) } ?? ids[..<pos].last { !drop.contains($0) }
        ids.removeAll { drop.contains($0) }
        guard let next else { return dismiss() }
        current = next
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            pager.ignoresSafeArea()
            if chrome {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: chrome)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    if v.translation.height < -70, abs(v.translation.width) < 60 { showInfo = true }
                }
        )
        .onChange(of: current, initial: true) { _, _ in model.viewerFocus = entry?.id }
        .sheet(isPresented: $showInfo) {
            if let entry {
                PhotoInfoView(entry: entry) { route in
                    showInfo = false
                    onRoute(route)
                }
                .id(entry.id)
                .environment(env)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
        .sheet(isPresented: $pickingAlbum) {
            if let entry { PhotoAlbumPicker(ids: [entry.id]).environment(env) }
        }
        .alert("Title", isPresented: $titling) {
            TextField("Title", text: $titleText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let e = entry else { return }
                let t = titleText, caption = model.library.meta[e.id]?.caption
                Task { await model.setMeta(e.id, title: t, caption: caption) }
            }
        }
        .overlay(alignment: .bottom) { PhotoToast() }
        .sensoryFeedback(.impact(weight: .light), trigger: favoriteTap)
        .photoDeleteFlow($deleting) { removed($0) }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(ids, id: \.self) { id in
                    Group {
                        if let e = model.photo(id) { PhotoPage(entry: e, chrome: $chrome) } else { Color.black }
                    }
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
    }

    private var title: (String, String?) {
        guard let e = entry else { return ("", nil) }
        let date = e.takenDate()
        let day = date?.formatted(.dateTime.day().month(.wide).year()) ?? "No Date"
        let time = date?.formatted(date: .omitted, time: .shortened)
        let line2 = [time, e.city].compactMap { $0 }.joined(separator: "  ")
        if let t = model.library.meta[e.id]?.title, !t.isEmpty {
            return (t, day)
        }
        return (day, line2.isEmpty ? nil : line2)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Back")
            Spacer(minLength: 0)
            let t = title
            VStack(spacing: 1) {
                Text(t.0).font(.subheadline.weight(.semibold))
                if let s = t.1 { Text(s).font(.caption2).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .capsule)
            Spacer(minLength: 0)
            Color.clear.frame(width: 44, height: 44)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 16) {
            HStack(spacing: 16) {
                if let e = entry {
                    Button {
                        model.run(.share, ids: [e.id])
                    } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 48, height: 48)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Share")
                    Spacer(minLength: 0)
                    HStack(spacing: 30) {
                        let fav = model.library.isFavorite(e.id)
                        Button {
                            favoriteTap += 1
                            Task { await model.toggleFavorite(e.id) }
                        } label: {
                            Image(systemName: fav ? "heart.fill" : "heart")
                                .contentTransition(.symbolEffect(.replace))
                                .symbolEffect(.bounce, value: favoriteTap)
                        }
                        .accessibilityLabel(fav ? "Unfavorite" : "Favorite")
                        Button {
                            showInfo = true
                        } label: {
                            Image(systemName: showInfo ? "info.circle.fill" : "info.circle")
                        }
                        .accessibilityLabel("Info")
                    }
                    .padding(.horizontal, 24)
                    .frame(height: 48)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    Spacer(minLength: 0)
                    Menu {
                        moreMenu(e)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 48, height: 48)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("More")
                }
            }
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func moreMenu(_ e: PhotoEntry) -> some View {
        Button("Add to Album", systemImage: "rectangle.stack.badge.plus") { pickingAlbum = true }
        Button("Set Title…", systemImage: "character.cursor.ibeam") {
            titleText = model.library.meta[e.id]?.title ?? ""
            titling = true
        }
        Section("Send To") {
            ForEach([PhotoAction.exploreit, .smileai, .social]) { a in
                Button(a.title, systemImage: a.symbol) { model.run(a, ids: [e.id]) }
            }
        }
        Section("Create") {
            ForEach([PhotoAction.note, .journal, .shop]) { a in
                Button(a.title, systemImage: a.symbol) { model.run(a, ids: [e.id]) }
            }
        }
        Section {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = [e.id] }
        }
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
        sv.alwaysBounceVertical = false
        sv.alwaysBounceHorizontal = false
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

