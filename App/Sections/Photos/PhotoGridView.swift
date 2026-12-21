import SwiftUI
import UIKit
import NowfrogCore

/// Opens the viewer on a list of photos at a position.
struct PhotoViewerTarget: Identifiable {
    let id = UUID()
    let indices: [Int]
    let start: Int
    let startID: String
}

/// What a screen hosting grids shares with its cells: the zoom namespace, the open viewer and a route to push after
/// the viewer closes (a tag tapped in Info).
@MainActor @Observable
final class PhotoPresenter {
    var target: PhotoViewerTarget?
    var route: PhotosRoute?
    var namespace: Namespace.ID?

    func open(_ indices: [Int], at start: Int, photos: [PhotoEntry]) {
        guard indices.indices.contains(start) else { return }
        target = PhotoViewerTarget(indices: indices, start: start, startID: photos[indices[start]].id)
    }

    /// Closes the viewer, then pushes `route` once the zoom back has finished.
    func openAfterDismiss(_ r: PhotosRoute) {
        target = nil
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            route = r
        }
    }
}

extension View {
    /// Hosts the full-screen viewer (zoom transition from the grid cell) and the routes opened from it.
    func photoViewerHost() -> some View { modifier(PhotoViewerHost()) }

    @ViewBuilder
    func photoZoomSource(_ id: String, _ ns: Namespace.ID?) -> some View {
        if let ns { matchedTransitionSource(id: id, in: ns) } else { self }
    }
}

private struct PhotoViewerHost: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @State private var presenter = PhotoPresenter()
    @Namespace private var ns

    func body(content: Content) -> some View {
        @Bindable var p = presenter
        content
            .environment(presenter)
            .onAppear { presenter.namespace = ns }
            .fullScreenCover(item: $p.target, onDismiss: { env.photos.viewerFocus = nil }) { t in
                PhotoViewer(photos: env.photos.photos, indices: t.indices, start: t.start) { route in presenter.openAfterDismiss(route) }
                    .environment(env)
                    .navigationTransition(.zoom(sourceID: env.photos.viewerFocus ?? t.startID, in: ns))
            }
            .navigationDestination(item: $p.route) { r in
                PhotoRouteScreen(route: r)
            }
    }
}

/// A scrolling grid of photos: square cells 1 pt apart, edge to edge behind the bars; pinch to change the columns
/// (3, 5, 7, 9), tap to open, Select mode with tap or sideways drag to select (auto-scrolling at the top and bottom
/// edges). Chronological grids start at the bottom (newest), like Photos. Backed by a UICollectionView
/// (`PhotoCollectionGrid`); the header scrolls with the photos and is never scaled by a pinch.
struct PhotoGridView<Header: View>: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(PhotoPresenter.self) private var presenter: PhotoPresenter?
    let indices: [Int]
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    var anchorBottom = true
    /// A photo index to bring to the top (Months → All).
    @Binding var jump: Int?
    /// Changes when the grid must scroll to its newest photos (the bottom; the top when not bottom-anchored), animated.
    var scrollToEnd = 0
    var onVisible: (([Int]) -> Void)?
    @ViewBuilder var header: () -> Header

    @AppStorage("photos.columns") private var storedColumns = 5

    static var steps: [Int] { PhotoGridLayout.steps }

    init(indices: [Int], selecting: Binding<Bool>, selection: Binding<Set<String>>, anchorBottom: Bool = true,
         jump: Binding<Int?> = .constant(nil), scrollToEnd: Int = 0, onVisible: (([Int]) -> Void)? = nil,
         @ViewBuilder header: @escaping () -> Header) {
        self.indices = indices
        _selecting = selecting
        _selection = selection
        self.anchorBottom = anchorBottom
        _jump = jump
        self.scrollToEnd = scrollToEnd
        self.onVisible = onVisible
        self.header = header
    }

    private var columns: Int { Self.steps.min { abs($0 - storedColumns) < abs($1 - storedColumns) } ?? 5 }

    var body: some View {
        let favorites = env.photos.favoriteIDs
        let top: AnyView? = Header.self == EmptyView.self ? nil : AnyView(header().environment(env))
        GeometryReader { proxy in
            PhotoCollectionGrid(env: env, presenter: presenter, indices: indices, columns: columns,
                                setColumns: { storedColumns = $0 }, selecting: $selecting, selection: $selection,
                                anchorBottom: anchorBottom, jump: $jump, scrollToken: scrollToEnd, onVisible: onVisible, header: top,
                                insets: proxy.safeAreaInsets, favorites: favorites)
                .ignoresSafeArea()
        }
        .sensoryFeedback(.selection, trigger: columns)
        .sensoryFeedback(.selection, trigger: selection.count)
    }
}

extension PhotoGridView where Header == EmptyView {
    init(indices: [Int], selecting: Binding<Bool>, selection: Binding<Set<String>>, anchorBottom: Bool = true,
         jump: Binding<Int?> = .constant(nil), scrollToEnd: Int = 0, onVisible: (([Int]) -> Void)? = nil) {
        self.init(indices: indices, selecting: selecting, selection: selection, anchorBottom: anchorBottom, jump: jump,
                  scrollToEnd: scrollToEnd, onVisible: onVisible) { EmptyView() }
    }
}

/// The cells of a grid, to place inside any scroll view (the grid above, the Search page).
struct PhotoGridContent: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(PhotoPresenter.self) private var presenter: PhotoPresenter?
    let indices: [Int]
    let columns: Int
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    /// The list the viewer pages through (defaults to `indices`).
    var viewerList: [Int]?
    @State private var width: CGFloat = 0
    @State private var drag: DragSelect?

    private struct DragSelect {
        var start: Int
        var adding: Bool
        var base: Set<String>
    }

    static let spacing: CGFloat = 1
    private var model: PhotosModel { env.photos }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns), spacing: Self.spacing) {
            ForEach(indices, id: \.self) { i in
                cell(i)
            }
        }
        .scrollTargetLayout()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .gesture(SelectDragRecognizer(enabled: selecting) { state, point in dragChanged(state, point) })
        .sensoryFeedback(.selection, trigger: selection.count)
    }

    @ViewBuilder
    private func cell(_ i: Int) -> some View {
        let p = model.photos[i]
        let selected = selection.contains(p.id)
        let favorite = model.isFavorite(p.id)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { PhotoThumb(entry: p) }
            .clipped()
            .overlay {
                if selecting && selected { Color.white.opacity(0.22) }
            }
            .overlay(alignment: .bottomLeading) {
                if favorite && columns <= 7 {
                    Image(systemName: "heart.fill")
                        .font(.system(size: columns <= 3 ? 13 : 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected ? Color.accentColor : Color.black.opacity(0.15))
                        .font(.system(size: columns <= 5 ? 20 : 15))
                        .shadow(color: .black.opacity(0.35), radius: 2)
                        .padding(4)
                } else if p.isVideo && columns <= 7 {
                    Image(systemName: "video.fill")
                        .font(.system(size: columns <= 3 ? 12 : 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .photoZoomSource(p.id, presenter?.namespace)
            .onTapGesture {
                if selecting {
                    if selected { selection.remove(p.id) } else { selection.insert(p.id) }
                } else {
                    let list = viewerList ?? indices
                    presenter?.open(list, at: list.firstIndex(of: i) ?? 0, photos: model.photos)
                }
            }
            .contextMenu {
                Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
                    Task { await model.toggleFavorite(p.id) }
                }
                Button("Share", systemImage: "square.and.arrow.up") {
                    Task { try? await model.perform(.share, ids: [p.id]) }
                }
                Button("Select", systemImage: "checkmark.circle") {
                    selecting = true
                    selection.insert(p.id)
                }
            } preview: {
                PhotoThumb(entry: p)
                    .aspectRatio(p.aspect, contentMode: .fit)
                    .frame(width: 320)
                    .environment(env)
            }
            .accessibilityLabel(p.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? p.fileName)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    // MARK: Drag to select

    /// The position in `indices` of the cell under a point of the grid.
    private func position(at p: CGPoint) -> Int? {
        guard width > 0, p.y >= 0 else { return nil }
        let s = Self.spacing
        let side = (width - CGFloat(columns - 1) * s) / CGFloat(columns)
        let col = min(columns - 1, max(0, Int(p.x / (side + s))))
        let row = Int(p.y / (side + s))
        let k = row * columns + col
        return k < indices.count ? k : nil
    }

    private func dragChanged(_ state: UIGestureRecognizer.State, _ point: CGPoint) {
        switch state {
        case .began, .changed:
            guard let k = position(at: point) else { return }
            if drag == nil {
                let id = model.photos[indices[k]].id
                drag = DragSelect(start: k, adding: !selection.contains(id), base: selection)
            }
            guard let d = drag else { return }
            var s = d.base
            for j in min(d.start, k)...max(d.start, k) {
                let id = model.photos[indices[j]].id
                if d.adding { s.insert(id) } else { s.remove(id) }
            }
            if s != selection { selection = s }
        default:
            drag = nil
        }
    }
}

/// A one-finger pan that only starts sideways (vertical drags keep scrolling), for drag-to-select. Held near the top or
/// bottom of the enclosing scroll view it scrolls the grid continuously, faster the deeper the finger is in the edge
/// zone, and keeps reporting the point under the finger so the selection grows with the scroll.
struct SelectDragRecognizer: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var onChange: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        g.isEnabled = enabled
        return g
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
        context.coordinator.onChange = onChange
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.handle(recognizer, local: context.converter.localLocation)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChange: (UIGestureRecognizer.State, CGPoint) -> Void = { _, _ in }
        private weak var pan: UIPanGestureRecognizer?
        private weak var scrollView: UIScrollView?
        private var link: CADisplayLink?
        private var lastTick: CFTimeInterval = 0
        /// The grid point and the scroll offset of the last real touch event: while the finger rests in an edge zone
        /// the point under it moves by exactly as much as the content scrolled.
        private var lastLocal: CGPoint = .zero
        private var lastOffset: CGFloat = 0

        /// Height of the edge zones (inside the scroll view's insets) and the speed at their outer edge, in pt/s.
        static let zone: CGFloat = 90
        static let maxSpeed: CGFloat = 1500

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.2
        }

        func handle(_ g: UIPanGestureRecognizer, local: CGPoint) {
            switch g.state {
            case .began, .changed:
                if g.state == .began || scrollView == nil { start(g) }
                lastLocal = local
                lastOffset = scrollView?.contentOffset.y ?? 0
                onChange(g.state, local)
            default:
                stop()
                onChange(g.state, local)
            }
        }

        private func start(_ g: UIPanGestureRecognizer) {
            pan = g
            scrollView = Self.verticalScrollView(for: g)
            guard scrollView != nil, link == nil else { return }
            lastTick = 0
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }

        private func stop() {
            link?.invalidate()
            link = nil
            pan = nil
            scrollView = nil
        }

        @objc private func tick(_ l: CADisplayLink) {
            guard let sv = scrollView, let g = pan else {
                stop()
                return
            }
            let dt = lastTick == 0 ? l.duration : min(l.timestamp - lastTick, 0.05)
            lastTick = l.timestamp
            let v = speed(g, sv)
            guard v != 0 else { return }
            let inset = sv.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, sv.contentSize.height - sv.bounds.height + inset.bottom)
            let y = min(max(sv.contentOffset.y + v * CGFloat(dt), minY), maxY)
            guard abs(y - sv.contentOffset.y) > 0.01 else { return }
            sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: y)
            onChange(.changed, CGPoint(x: lastLocal.x, y: lastLocal.y + (y - lastOffset)))
        }

        /// Negative near the top, positive near the bottom, proportional to the depth into the zone (full speed at
        /// its outer edge and beyond, e.g. over a toolbar); 0 elsewhere.
        private func speed(_ g: UIGestureRecognizer, _ sv: UIScrollView) -> CGFloat {
            let y = g.location(in: sv).y - sv.bounds.minY
            let top = sv.adjustedContentInset.top
            let bottom = sv.bounds.height - sv.adjustedContentInset.bottom
            let zone = min(Self.zone, max(0, bottom - top) / 4)
            guard zone > 0 else { return 0 }
            if y < top + zone { return -Self.maxSpeed * min(1, (top + zone - y) / zone) }
            if y > bottom - zone { return Self.maxSpeed * min(1, (y - (bottom - zone)) / zone) }
            return 0
        }

        /// The scroll view the grid scrolls in: the one under the finger, else an ancestor of the recognizer's view.
        private static func verticalScrollView(for g: UIGestureRecognizer) -> UIScrollView? {
            func up(_ start: UIView?) -> UIScrollView? {
                var v = start
                while let cur = v {
                    if let sv = cur as? UIScrollView, !(sv is UITextView),
                       sv.contentSize.height > sv.bounds.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom + 1 {
                        return sv
                    }
                    v = cur.superview
                }
                return nil
            }
            if let w = g.view?.window, let found = up(w.hitTest(g.location(in: w), with: nil)) { return found }
            return up(g.view)
        }
    }
}

/// One thumbnail from the packs: the cached image at once (any decoded size), else loaded. It fills exactly the frame
/// it is given, cropped to it (a wide or tall photo never spills out), and reloads when an edit changes the photo's
/// look: the previous image stays up until the edited one is there.
struct PhotoThumb: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    @State private var loaded: (id: String, stamp: String, image: UIImage)?
    @State private var looks = 0

    var body: some View {
        let thumbs = env.photos.thumbs
        Rectangle()
            .fill(Color(.secondarySystemFill))
            .overlay {
                if let img = image(thumbs) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: "\(entry.id)#\(looks)") {
                let stamp = thumbs.stamp(entry.id)
                let img: UIImage? = if let c = thumbs.cached(entry.id) { c } else { await thumbs.image(for: entry) }
                if let img, !Task.isCancelled { loaded = (entry.id, stamp, img) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .photoEditsChanged)) { n in
                if (n.object as? [String])?.contains(entry.id) ?? true { looks += 1 }
            }
    }

    /// The loaded image when it shows the photo's current look; else any decoded size of the current look; else the
    /// previous look of this photo (stays up while the edited thumbnail is rendered).
    private func image(_ thumbs: PhotoThumbnails) -> UIImage? {
        guard let loaded, loaded.id == entry.id else { return thumbs.cachedAny(entry.id) }
        if loaded.stamp == thumbs.stamp(entry.id) { return loaded.image }
        return thumbs.cachedAny(entry.id) ?? loaded.image
    }
}

/// A key photo for a large card: whatever is already decoded at once (the downsampled original in memory, then any
/// thumbnail decode), then the sharp version. Years cards (`sharp`) show the original downsampled to 1400 px, kept on
/// disk (`Caches/nowfrog-photos/keys`, a small JPEG) so the next launch shows it without Drive; Months use the
/// thumbnail. All decoding and file access run off the main thread.
struct PhotoKeyImage: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    var sharp = false
    @State private var image: UIImage?
    @State private var looks = 0

    var body: some View {
        let _ = looks
        Group {
            // An edited photo: the sharp key image is the unedited original, so the edited thumbnail stands in.
            if !env.photos.thumbs.stamp(entry.id).isEmpty {
                PhotoThumb(entry: entry)
            } else {
                key
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .photoEditsChanged)) { n in
            if (n.object as? [String])?.contains(entry.id) ?? true { looks += 1 }
        }
    }

    private var key: some View {
        Rectangle()
            .fill(Color(.secondarySystemFill))
            .overlay {
                if let img = image ?? env.photos.keyImages.object(forKey: entry.id as NSString) ?? env.photos.thumbs.cachedAny(entry.id) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: entry.id) {
                let model = env.photos
                if let big = model.keyImages.object(forKey: entry.id as NSString) {
                    image = big
                    return
                }
                if sharp, !entry.isVideo, let disk = await PhotoKeyDisk.load(entry.id) {
                    model.keyImages.setObject(disk, forKey: entry.id as NSString)
                    image = disk
                    return
                }
                if model.thumbs.cached(entry.id) == nil, let t = await model.thumbs.image(for: entry), image == nil { image = t }
                guard sharp, !entry.isVideo, model.originals.connected,
                      let data = try? await model.originals.data(for: entry), !Task.isCancelled else { return }
                let id = entry.id
                let big = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let img = downsample(data, maxPixel: 1400) else { return nil }
                    PhotoKeyDisk.save(img, id)
                    return img
                }.value
                if let big {
                    model.keyImages.setObject(big, forKey: entry.id as NSString)
                    withAnimation(.easeOut(duration: 0.25)) { image = big }
                }
            }
    }
}

/// Downsampled key photos on disk (Years cards), so they never need Drive again.
enum PhotoKeyDisk {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("nowfrog-photos/keys", isDirectory: true)

    private static func url(_ id: String) -> URL {
        let safe = id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? String($0) : "_" }.joined()
        return directory.appendingPathComponent(safe + ".jpg")
    }

    /// The cached key photo, decoded off the main thread (nil when absent).
    static func load(_ id: String) async -> UIImage? {
        let u = url(id)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let d = try? Data(contentsOf: u) else { return nil }
            return downsample(d, maxPixel: 1400)
        }.value
    }

    static func remove(_ id: String) { try? FileManager.default.removeItem(at: url(id)) }

    /// Writes a JPEG of `img` (call off the main thread).
    static func save(_ img: UIImage, _ id: String) {
        guard let d = img.jpegData(compressionQuality: 0.82) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? d.write(to: url(id), options: .atomic)
    }
}

/// A face cut out of a photo's thumbnail (people).
struct PhotoFaceThumb: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    let box: CGRect?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(Color(.secondarySystemFill))
            if let img = image {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "person.fill").font(.title).foregroundStyle(.secondary)
            }
        }
        .clipShape(Circle())
        .task(id: entry.id) {
            guard let full = await env.photos.thumbs.image(for: entry) else { return }
            image = Self.crop(full, box)
        }
    }

    /// The face box (fractions) widened by 60 % and squared, clamped to the image.
    static func crop(_ img: UIImage, _ box: CGRect?) -> UIImage {
        guard let box, let cg = img.cgImage else { return img }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let side = max(box.width * w, box.height * h) * 1.6
        let cx = (box.midX) * w, cy = (box.midY) * h
        var r = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
        r = r.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !r.isNull, let out = cg.cropping(to: r.integral) else { return img }
        return UIImage(cgImage: out)
    }
}

/// "4,900 Photos, 312 Videos", "1 Photo", "3 Videos": the count under a grid, as in Photos.
enum PhotoCount {
    static func text(photos: Int, videos: Int) -> String {
        func n(_ c: Int, _ one: String) -> String { "\(c.formatted()) \(one)\(c == 1 ? "" : "s")" }
        switch (photos, videos) {
        case (_, 0): return n(photos, "Photo")
        case (0, _): return n(videos, "Video")
        default: return n(photos, "Photo") + ", " + n(videos, "Video")
        }
    }
}
