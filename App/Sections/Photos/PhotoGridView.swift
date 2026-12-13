import SwiftUI
import UIKit
import NowfrogCore

/// Opens the viewer on a list of photos at a position.
struct PhotoViewerTarget: Identifiable {
    let id = UUID()
    /// Photo ids, not indices: a delete in the viewer rebuilds the model's photo list.
    let ids: [String]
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
        target = PhotoViewerTarget(ids: indices.map { photos[$0].id }, startID: photos[indices[start]].id)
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
                PhotoViewer(ids: t.ids, start: t.startID) { route in presenter.openAfterDismiss(route) }
                    .environment(env)
                    .navigationTransition(.zoom(sourceID: env.photos.viewerFocus ?? t.startID, in: ns))
            }
            .navigationDestination(item: $p.route) { r in
                PhotoRouteScreen(route: r)
            }
    }
}

/// A scrolling grid of photos: square cells 1 pt apart, edge to edge; pinch to change the columns (3, 5, 7, 9), tap to
/// open, Select mode with tap or sideways drag to select. Chronological grids start at the bottom (newest), like Photos.
struct PhotoGridView<Header: View>: View {
    @Environment(AppEnvironment.self) private var env
    let indices: [Int]
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    var anchorBottom = true
    /// A photo index to bring to the top (Months → All).
    @Binding var jump: Int?
    var onVisible: (([Int]) -> Void)?
    @ViewBuilder var header: () -> Header

    @AppStorage("photos.columns") private var storedColumns = 5
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var pinch: CGFloat = 1
    @State private var pinchAnchor: UnitPoint = .center
    @State private var visible: [Int] = []

    static var steps: [Int] { [3, 5, 7, 9] }

    init(indices: [Int], selecting: Binding<Bool>, selection: Binding<Set<String>>, anchorBottom: Bool = true,
         jump: Binding<Int?> = .constant(nil), onVisible: (([Int]) -> Void)? = nil, @ViewBuilder header: @escaping () -> Header) {
        self.indices = indices
        _selecting = selecting
        _selection = selection
        self.anchorBottom = anchorBottom
        _jump = jump
        self.onVisible = onVisible
        self.header = header
    }

    private var model: PhotosModel { env.photos }
    private var columns: Int { Self.steps.min { abs($0 - storedColumns) < abs($1 - storedColumns) } ?? 5 }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header()
                PhotoGridContent(indices: indices, columns: columns, selecting: $selecting, selection: $selection)
            }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(anchorBottom ? .bottom : .top)
        .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.2) { ids in
            visible = ids
            onVisible?(ids)
        }
        .scaleEffect(pinch, anchor: pinchAnchor)
        .clipped()
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in
                    if pinch == 1 { pinchAnchor = v.startAnchor }
                    pinch = min(1.3, max(0.78, v.magnification))
                }
                .onEnded { v in endPinch(v.magnification) }
        )
        .onChange(of: jump, initial: true) { _, j in
            guard let j else { return }
            Task { @MainActor in
                position.scrollTo(id: j, anchor: .top)
                jump = nil
            }
        }
        .onChange(of: model.viewerFocus) { _, id in
            // Keep the viewer's photo in view so the zoom back lands on its cell.
            guard let id, let i = model.byID[id], !visible.contains(i), indices.contains(i) else { return }
            position.scrollTo(id: i, anchor: .center)
        }
        .sensoryFeedback(.selection, trigger: columns)
    }

    private func endPinch(_ m: CGFloat) {
        let steps = Self.steps
        let at = steps.firstIndex(of: columns) ?? 1
        var next = columns
        if m > 1.1, at > 0 { next = steps[at - 1] }
        if m < 0.9, at < steps.count - 1 { next = steps[at + 1] }
        let anchorID: Int? = visible.isEmpty ? nil
            : visible[min(visible.count - 1, max(0, Int(Double(visible.count - 1) * pinchAnchor.y)))]
        let changed = next != columns
        let y = pinchAnchor.y
        withAnimation(.smooth(duration: 0.38)) {
            storedColumns = next
            pinch = 1
        }
        if changed, let anchorID {
            Task { @MainActor in
                withAnimation(.smooth(duration: 0.3)) { position.scrollTo(id: anchorID, anchor: UnitPoint(x: 0.5, y: y)) }
            }
        }
    }
}

extension PhotoGridView where Header == EmptyView {
    init(indices: [Int], selecting: Binding<Bool>, selection: Binding<Set<String>>, anchorBottom: Bool = true,
         jump: Binding<Int?> = .constant(nil), onVisible: (([Int]) -> Void)? = nil) {
        self.init(indices: indices, selecting: selecting, selection: selection, anchorBottom: anchorBottom, jump: jump,
                  onVisible: onVisible) { EmptyView() }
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
        let favorite = model.library.isFavorite(p.id)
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

/// A one-finger pan that only starts sideways (vertical drags keep scrolling), for drag-to-select.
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
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        onChange(recognizer.state, context.converter.localLocation)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.2
        }
    }
}

/// One thumbnail from the packs: the cached image at once, else loaded.
struct PhotoThumb: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.secondarySystemFill))
            if let img = image ?? env.photos.thumbs.cached(entry.id) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: entry.id) {
            if env.photos.thumbs.cached(entry.id) == nil {
                image = await env.photos.thumbs.image(for: entry)
            }
        }
    }
}

/// A key photo for a large card: the thumbnail at once, the original (downsampled) when `sharp` and Drive is connected.
struct PhotoKeyImage: View {
    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    var sharp = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.secondarySystemFill))
            if let img = image ?? env.photos.keyImages.object(forKey: entry.id as NSString) ?? env.photos.thumbs.cached(entry.id) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: entry.id) {
            let model = env.photos
            if let big = model.keyImages.object(forKey: entry.id as NSString) {
                image = big
                return
            }
            if model.thumbs.cached(entry.id) == nil { image = await model.thumbs.image(for: entry) }
            guard sharp, !entry.isVideo, model.originals.connected,
                  let data = try? await model.originals.data(for: entry) else { return }
            let big = await Task.detached(priority: .utility) { downsample(data, maxPixel: 1400) }.value
            if let big {
                model.keyImages.setObject(big, forKey: entry.id as NSString)
                withAnimation(.easeOut(duration: 0.25)) { image = big }
            }
        }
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
