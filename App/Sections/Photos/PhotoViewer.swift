import SwiftUI
import AVKit
import ImageIO
import NowfrogCore

/// Full screen, always black: swipe between photos (or scrub the thumbnail strip), pinch or double-tap to zoom, tap to
/// hide the controls, swipe up for Info, pull down (or pinch in) to zoom back into the grid cell (the system zoom
/// transition). The thumbnail shows at once; the original replaces it when Google Drive is connected.
struct PhotoViewer: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// Positions in the model's photos; a delete drops its photo here (the model rebuilds only once the viewer closes).
    @State private var indices: [Int]
    /// A collection opened from Info (a person, a place, a tag): the host closes the viewer and pushes it.
    let onRoute: (PhotosRoute) -> Void
    /// Closes the viewer when a UIKit grid presented it (else the SwiftUI dismiss).
    var close: (() -> Void)?
    @State private var current: Int?
    @State private var showInfo = false
    @State private var chrome = true
    @State private var pickingAlbum = false
    @State private var titling = false
    @State private var titleText = ""
    @State private var favoriteTap = 0
    @State private var deleting: [String]?

    init(indices: [Int], start: Int, onRoute: @escaping (PhotosRoute) -> Void, close: (() -> Void)? = nil) {
        _indices = State(initialValue: indices)
        self.onRoute = onRoute
        self.close = close
        _current = State(initialValue: start)
    }

    private var model: PhotosModel { env.photos }
    private var entry: PhotoEntry? {
        guard let c = current, indices.indices.contains(c) else { return nil }
        return model.photos[indices[c]]
    }

    /// After a delete: the next photo (the previous one at the end); the viewer closes when none is left.
    private func removed(_ gone: [String]) {
        let drop = Set(gone)
        let c = current ?? 0
        let before = indices.prefix(c).filter { !drop.contains(model.photos[$0].id) }.count
        indices.removeAll { drop.contains(model.photos[$0].id) }
        guard !indices.isEmpty else {
            if let close { close() } else { dismiss() }
            return
        }
        current = min(before, indices.count - 1)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            pager.ignoresSafeArea()
            if chrome {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    if indices.count > 1 {
                        PhotoViewerStrip(indices: indices, current: $current)
                            .padding(.bottom, 10)
                    }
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
        .task(id: current) { await preloadNeighbours() }
        .onAppear { model.viewerAppeared() }
        .onDisappear { Task { await model.viewerDisappeared() } }
        .photoDeleteFlow($deleting) { removed($0) }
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
    }

    /// Once the viewer rests on a photo: the neighbours' thumbnails (±3) and originals (±1, Drive connected) are
    /// fetched and decoded off the main thread, so a swipe lands on a sharp photo.
    private func preloadNeighbours() async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let c = current else { return }
        let near = (-3...3).map { c + $0 }.filter { indices.indices.contains($0) && $0 != c }.map { model.photos[indices[$0]] }
        model.thumbs.prefetch(near, maxPixel: nil)
        guard model.originals.connected else { return }
        for d in [1, -1] where indices.indices.contains(c + d) {
            let e = model.photos[indices[c + d]]
            guard !e.isVideo, PhotoViewerImages.cache.object(forKey: e.id as NSString) == nil,
                  let data = try? await model.originals.data(for: e), !Task.isCancelled else { continue }
            if let big = await Task.detached(priority: .utility, operation: { downsample(data, maxPixel: 3000) }).value {
                PhotoViewerImages.cache.setObject(big, forKey: e.id as NSString)
            }
        }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(indices.indices, id: \.self) { pos in
                    PhotoPage(entry: model.photos[indices[pos]], chrome: $chrome)
                        .id(model.photos[indices[pos]].id)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(pos)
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
                if let close { close() } else { dismiss() }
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
                        let fav = model.isFavorite(e.id)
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

/// The thumbnail scrubber above the toolbar, like Photos: small cropped thumbnails, the current one wider at its own
/// aspect and centered. Scrolling it scrubs the viewer live (light haptic per photo), a tap jumps, and when the main
/// photo is swiped it follows. Thumbnails come from the packs (the same images as the grid), never the originals.
private struct PhotoViewerStrip: View {
    @Environment(AppEnvironment.self) private var env
    let indices: [Int]
    @Binding var current: Int?
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var phase: ScrollPhase = .idle
    @State private var width: CGFloat = 0
    @State private var tick = 0

    static let height: CGFloat = 44
    static let cell: CGFloat = 30
    static let spacing: CGFloat = 2
    static let gap: CGFloat = 4
    static var step: CGFloat { cell + spacing }

    private var model: PhotosModel { env.photos }
    /// The user is moving the strip (programmatic animations do not scrub).
    private var scrubbing: Bool { phase == .tracking || phase == .interacting || phase == .decelerating }
    private var selected: Int { min(max(current ?? 0, 0), max(indices.count - 1, 0)) }

    private func currentWidth(_ entry: PhotoEntry) -> CGFloat {
        min(max(Self.height * CGFloat(entry.aspect), Self.cell * 0.8), Self.height * 2)
    }

    var body: some View {
        // Every slot is `cell` wide in the layout (so offset ↔ index is a plain division); the current photo is drawn
        // wider and its neighbours are moved aside, which never shifts the content under the finger.
        let margin = max(0, width / 2 - Self.cell / 2)
        let sel = selected
        let ext = max(0, (currentWidth(model.photos[indices[sel]]) - Self.cell) / 2) + Self.gap
        ScrollView(.horizontal) {
            LazyHStack(spacing: Self.spacing) {
                Color.clear.frame(width: max(0, margin - Self.spacing), height: Self.height)
                ForEach(indices.indices, id: \.self) { pos in
                    thumb(pos, isCurrent: pos == sel)
                        .frame(width: Self.cell, height: Self.height)
                        .offset(x: pos < sel ? -ext : pos > sel ? ext : 0)
                        .zIndex(pos == sel ? 1 : 0)
                        .id(pos)
                }
                Color.clear.frame(width: max(0, margin - Self.spacing), height: Self.height)
            }
            .scrollTargetLayout()
            .animation(.snappy(duration: 0.22), value: sel)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .scrollTargetBehavior(StripSnap(step: Self.step, count: indices.count))
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            let first = width == 0
            width = w
            if first { Task { @MainActor in position.scrollTo(id: selected, anchor: .center) } }
        }
        .onScrollPhaseChange { _, p in phase = p }
        .onScrollGeometryChange(for: Int.self) { g in
            Int((g.contentOffset.x / Self.step).rounded())
        } action: { _, i in
            guard scrubbing, width > 0, !indices.isEmpty else { return }
            let i = min(max(i, 0), indices.count - 1)
            if i != current {
                current = i
                tick += 1
            }
        }
        .onChange(of: current) { _, c in
            guard !scrubbing, let c, width > 0 else { return }
            withAnimation(.smooth(duration: 0.3)) { position.scrollTo(id: c, anchor: .center) }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: tick)
    }

    @ViewBuilder
    private func thumb(_ pos: Int, isCurrent: Bool) -> some View {
        let p = model.photos[indices[pos]]
        PhotoThumb(entry: p)
            .frame(width: isCurrent ? currentWidth(p) : Self.cell, height: Self.height)
            .clipShape(.rect(cornerRadius: 3))
            .overlay(alignment: .bottomLeading) {
                if p.isVideo {
                    Image(systemName: "video.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1.5)
                        .padding(3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard pos != current else { return }
                current = pos
            }
            .accessibilityLabel(p.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? p.fileName)
            .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
    }
}

/// Snaps the strip so that a thumbnail rests at the center (slot `i` is centered at offset `i × step`).
private struct StripSnap: ScrollTargetBehavior {
    let step: CGFloat
    let count: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let i = min(max((target.rect.minX / step).rounded(), 0), CGFloat(max(count - 1, 0)))
        target.rect.origin.x = i * step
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
                        .padding(.bottom, 165)
                }
            }
        }
        .task(id: entry.id) { await load() }
    }

    private func load() async {
        if let big = PhotoViewerImages.cache.object(forKey: entry.id as NSString) {
            image = big
            full = true
            return
        }
        if image == nil { image = await env.photos.thumbs.image(for: entry) }
        guard !entry.isVideo, !full, env.photos.originals.connected else { return }
        // Pages flown past while scrubbing the strip never start a download.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let data = try await env.photos.originals.data(for: entry)
            let big = await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: 3000) }.value
            if let big {
                PhotoViewerImages.cache.setObject(big, forKey: entry.id as NSString)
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

/// Decoded originals of the photos around the viewer's (a few: each is up to 3000 px).
@MainActor
enum PhotoViewerImages {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 6
        return c
    }()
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

