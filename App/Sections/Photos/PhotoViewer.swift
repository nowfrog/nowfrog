import SwiftUI
import UIKit
import AVKit
import ImageIO
import os
import NowfrogCore

/// Full screen, always black: swipe between photos (or scrub the thumbnail strip), pinch or double-tap to zoom, tap to
/// hide the controls, swipe up for Info, pull down (or pinch in) to zoom back into the grid cell (`PhotoViewerController`
/// from a UIKit grid, the system zoom transition from SwiftUI). The thumbnail shows at once; the original replaces it
/// when Google Drive is connected (from the disk cache, or downloaded right away for the photo that was tapped).
struct PhotoViewer: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    /// The system's appearance (read here, outside the viewer's own forced-dark environment): Info follows it.
    @Environment(\.colorScheme) private var systemScheme
    /// The photos paged through, by id, and the one on screen. Ids, not positions in the model's photos: those move
    /// whenever the model rebuilds them (a manifest applied while the viewer is open), and a position kept across
    /// that names another photo (after a delete the viewer landed two photos away).
    @State private var list: PhotoViewerList
    /// Bumped when `list.ids` changes (the positions are looked up again).
    @State private var listVersion = 0
    @State private var resolver = PhotoViewerResolver()
    /// A collection opened from Info (a person, a place, a tag): the host closes the viewer and pushes it.
    let onRoute: (PhotosRoute) -> Void
    /// Closes the viewer when a UIKit grid presented it (else the SwiftUI dismiss).
    var close: (() -> Void)?
    /// What the UIKit zoom transition asks (presented from a UIKit grid): is the photo zoomed in, its aspect.
    var context: PhotoViewerContext?
    @State private var showInfo = false
    @State private var chrome = true
    @State private var pickingAlbum = false
    @State private var titling = false
    @State private var titleText = ""
    @State private var favoriteTap = 0
    @State private var deleting: [String]?
    @State private var editing: PhotoViewerEditRequest?
    @State private var trimming: PhotoTrimSession?
    @State private var openingEditor = false
    @State private var adjustingDate: PhotoEntry?
    @State private var adjustingLocation: PhotoEntry?
    @State private var confirmRevert = false

    init(photos: [PhotoEntry], indices: [Int], start: Int, onRoute: @escaping (PhotosRoute) -> Void, close: (() -> Void)? = nil,
         context: PhotoViewerContext? = nil) {
        // Positions in `photos` (the model's, as the presenter saw them), turned into ids once.
        _list = State(initialValue: PhotoViewerList(indices: indices, current: start) {
            photos.indices.contains($0) ? photos[$0].id : ""
        })
        self.onRoute = onRoute
        self.close = close
        self.context = context
    }

    private var model: PhotosModel { env.photos }

    /// The list against the model's photos as they are now, and each page's position in them.
    private var shown: (list: PhotoViewerList, indices: [Int]) {
        resolver.resolve(list, version: listVersion, generation: model.photosGeneration, byID: model.byID)
    }

    private var current: Int { shown.list.current }
    private var indices: [Int] { shown.indices }

    private var page: Binding<Int> {
        Binding { current } set: { p in
            let s = shown.list
            if s.ids.count != list.ids.count { listVersion += 1 }
            list = PhotoViewerList(ids: s.ids, current: p)
        }
    }

    private var entry: PhotoEntry? {
        let s = shown
        guard s.indices.indices.contains(s.list.current), model.photos.indices.contains(s.indices[s.list.current]) else { return nil }
        return model.photos[s.indices[s.list.current]]
    }

    private func closeViewer() {
        if let close { close() } else { dismiss() }
    }

    /// After a delete: the photo that took its place (the previous one at the end), as in Photos; the viewer closes
    /// when none is left.
    private func removed(_ gone: [String]) {
        guard let next = shown.list.removing(Set(gone)) else {
            model.viewerFocus = nil
            return closeViewer()
        }
        list = next
        listVersion += 1
    }

    /// The model rebuilt its photos: photos no longer listed (deleted elsewhere) leave the viewer.
    private func photosRebuilt() {
        let s = shown.list
        guard !s.ids.isEmpty else {
            model.viewerFocus = nil
            return closeViewer()
        }
        if s.ids.count != list.ids.count {
            list = s
            listVersion += 1
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // UIKit pager: page i sits at i × width (no lazy-stack estimation over thousands of pages), so opening is
            // one cell and the system's pull-down / pinch-in dismissal works from the first frame.
            PhotoPager(env: env, indices: indices, current: page, context: context,
                       onTap: { chrome.toggle() }, onSwipeUp: { showInfo = true }, onPinchClose: close)
                .ignoresSafeArea()
            if chrome {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    if indices.count > 1 {
                        PhotoViewerStrip(photos: model.photos, indices: indices, thumbs: model.thumbs, current: page)
                            .frame(height: PhotoStripView.height)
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
        // By id, not position: after a delete the position stays the same while the photo changes, and the zoom back
        // must land on the cell of the photo now on screen (it flew to the deleted photo's cell before).
        .onChange(of: entry?.id, initial: true) { _, id in
            model.viewerFocus = id
            context?.aspect = CGFloat(entry?.aspect ?? 1)
            context?.thumbnail = id.flatMap { model.thumbs.cachedAny($0) }
        }
        .onChange(of: model.photosGeneration) { _, _ in photosRebuilt() }
        .task(id: entry?.id) { await preloadNeighbours() }
        .onAppear { model.viewerAppeared() }
        .onDisappear { Task { await model.viewerDisappeared() } }
        .photoDeleteFlow($deleting) { removed($0) }
        .fullScreenCover(item: $editing) { s in
            PhotoEditorView(title: s.title, source: s.source, recipe: s.recipe, rotate: s.rotate, baseRotate: s.base, isEdited: s.isEdited,
                            onDone: { recipe, rotate in
                                editing = nil
                                Task { await model.saveLook(s.id, recipe: recipe, rotate: rotate) }
                            },
                            onRevert: {
                                editing = nil
                                Task { await model.revertEdit(s.id) }
                            },
                            onCancel: { editing = nil })
        }
        .fullScreenCover(item: $trimming) { s in
            PhotoVideoTrimView(url: s.url, trim: s.trim,
                               onDone: { trim in
                                   trimming = nil
                                   Task { await model.saveTrim(s.id, trim) }
                               },
                               onCancel: { trimming = nil })
        }
        .sheet(item: $adjustingDate) { e in
            PhotoAdjustDateSheet(entry: e) { date in Task { await model.setDate(e.id, date) } }
        }
        .sheet(item: $adjustingLocation) { e in
            PhotoAdjustLocationSheet(entry: e) { loc in Task { await model.setLocation(e.id, loc) } }
                .environment(env)
        }
        .confirmationDialog("Revert to Original", isPresented: $confirmRevert, titleVisibility: .hidden) {
            Button("Revert to Original", role: .destructive) {
                if let id = entry?.id { Task { await model.revertEdit(id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All edits made to this photo will be removed. This can't be undone.")
        }
        .sheet(isPresented: $showInfo) {
            if let entry {
                PhotoInfoView(entry: model.shownEntry(entry), canAdjust: true) { route in
                    showInfo = false
                    onRoute(route)
                }
                .id(entry.id)
                .environment(env)
                // The viewer forces Dark on everything inside it, and a sheet inherits that environment while its
                // glass follows the system: in Light Mode, Info drew white text and dark cards on light grey glass.
                // Info takes the system's appearance and its own nearly opaque background.
                .environment(\.colorScheme, systemScheme)
                .presentationBackground { PhotoInfoStyle.background.environment(\.colorScheme, systemScheme) }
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

    /// Once the viewer rests on a photo: the neighbours' thumbnails (±3) and originals (±2, nearest first, Drive
    /// connected) are fetched and decoded off the main thread, so a swipe lands on a sharp photo.
    private func preloadNeighbours() async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let c = current, indices = self.indices
        let near = (-3...3).map { c + $0 }.filter { indices.indices.contains($0) && $0 != c }.map { model.photos[indices[$0]] }
        model.thumbs.prefetch(near, maxPixel: nil)
        guard model.originals.connected else { return }
        for d in [1, -1, 2, -2] where indices.indices.contains(c + d) {
            let e = model.photos[indices[c + d]]
            guard !Task.isCancelled else { return }
            guard !e.isVideo, PhotoViewerImages.image(e.id) == nil,
                  let big = try? await model.viewerImage(for: e, maxPixel: PhotoViewerImages.maxPixel, priority: .utility)
            else { continue }
            PhotoViewerImages.store(big, e.id)
        }
    }

    private var title: (String, String?) {
        guard let e = entry.map(model.shownEntry) else { return ("", nil) }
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
                closeViewer()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .viewerGlass(.circle, interactive: true)
            .accessibilityLabel("Back")
            Spacer(minLength: 0)
            let t = title
            VStack(spacing: 1) {
                Text(t.0).font(.subheadline.weight(.semibold))
                if let s = t.1 { Text(s).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.88)) }
            }
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .viewerGlass(.capsule)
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
                    .viewerGlass(.circle, interactive: true)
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
                        Button {
                            startEditing(e)
                        } label: {
                            if openingEditor {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "slider.horizontal.3")
                                    .symbolVariant(model.isEdited(e.id) ? .fill : .none)
                            }
                        }
                        .disabled(openingEditor)
                        .accessibilityLabel(e.isVideo ? "Trim" : "Edit")
                    }
                    .padding(.horizontal, 24)
                    .frame(height: 48)
                    .viewerGlass(.capsule, interactive: true)
                    Spacer(minLength: 0)
                    Menu {
                        moreMenu(e)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 48, height: 48)
                    }
                    .viewerGlass(.circle, interactive: true)
                    .accessibilityLabel("More")
                }
            }
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    /// Opens the editor on the original as it is on Drive (a video: its trim bar).
    private func startEditing(_ e: PhotoEntry) {
        guard model.originals.connected else {
            model.toast = model.originals.config == nil ? "Google Drive is not set up in this build, so photos can't be edited."
                : "Connect Google Drive in Settings › Photos to edit photos"
            return
        }
        if e.isVideo, VideoFormat.support(fileName: e.fileName) == .unsupportedContainer {
            model.toast = PhotoPage.cantPlayMessage
            return
        }
        openingEditor = true
        Task {
            defer { openingEditor = false }
            do {
                if e.isVideo {
                    let url = try await model.originals.file(for: e)
                    trimming = PhotoTrimSession(id: e.id, url: url, trim: model.edits[e.id]?.videoTrim)
                } else {
                    guard let source = try await model.editSource(for: e) else { throw GoogleDriveError.notFound(e.path) }
                    let edit = model.edits[e.id]
                    let shown = model.shownEntry(e)
                    let title = shown.takenDate()?.formatted(.dateTime.day().month(.wide).year()) ?? "Edit"
                    editing = PhotoViewerEditRequest(id: e.id, title: title, source: source,
                                               recipe: edit.map { $0.isRestore ? PhotoEditRecipe() : $0.recipe } ?? PhotoEditRecipe(),
                                               rotate: edit?.rotate ?? model.baseRotation(e.id), base: model.baseRotation(e.id),
                                               isEdited: model.isEdited(e.id))
                }
            } catch {
                model.toast = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func moreMenu(_ e: PhotoEntry) -> some View {
        Section {
            Button("Adjust Date & Time", systemImage: "calendar.badge.clock") { adjustingDate = model.shownEntry(e) }
            Button("Adjust Location", systemImage: "mappin.and.ellipse") { adjustingLocation = model.shownEntry(e) }
            if !e.isVideo {
                Button("Rotate Left", systemImage: "rotate.left") { Task { await model.rotate(e.id, by: -90) } }
            }
            if model.isEdited(e.id) {
                Button("Revert to Original", systemImage: "arrow.uturn.backward.circle") { confirmRevert = true }
            }
        }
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

extension View {
    /// The viewer's glass controls (title pill, Back, the toolbar). Liquid Glass takes the colour of what is behind it,
    /// so over a bright photo it turned light grey and the white date and symbols on it nearly vanished. A dark scrim
    /// between the glass and the content keeps white text at 4.5:1 or more over a white photo (about 5:1) and reads as
    /// ordinary dark glass over a dark one; the glass's edge and interaction stay.
    func viewerGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        self
            .background(Color.black.opacity(0.5), in: shape)
            .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

/// The viewer's list against the model's photos, looked up again only when the list's ids or the photos changed
/// (a body evaluation per swipe must not walk thousands of ids).
@MainActor
final class PhotoViewerResolver {
    private var version = -1
    private var generation = -1
    /// Listed ids the photos no longer have (deleted elsewhere): they leave the list as after a delete.
    private var missing: Set<String> = []
    private var indices: [Int] = []

    func resolve(_ list: PhotoViewerList, version: Int, generation: Int, byID: [String: Int]) -> (list: PhotoViewerList, indices: [Int]) {
        if version != self.version || generation != self.generation {
            self.version = version
            self.generation = generation
            missing = Set(list.ids.filter { byID[$0] == nil })
            indices = list.resolved(in: byID).indices
        }
        return (list.removing(missing) ?? PhotoViewerList(ids: [], current: 0), indices)
    }
}

/// What the UIKit zoom transition asks the open viewer: may the pull-down begin (not while the photo is zoomed in),
/// and the aspect of the photo on screen (the transition morphs the cell into that rectangle, not the whole screen).
@MainActor
final class PhotoViewerContext {
    var aspect: CGFloat = 1
    /// The photo on screen's thumbnail, for the zoom back when its page has no image yet.
    var thumbnail: UIImage?
    weak var pager: PhotoPagerView?

    var canDismiss: Bool { !(pager?.isZoomedIn ?? false) }

    /// The photo's aspect-fit rectangle in `bounds`.
    func photoRect(in bounds: CGRect) -> CGRect { Self.fit(aspect: aspect, in: bounds) }

    /// An aspect-fit rectangle of `aspect` (width / height) centred in `bounds`.
    static func fit(aspect: CGFloat, in bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, aspect > 0 else { return bounds }
        let a = min(max(aspect, 0.05), 20)
        var w = bounds.width, h = w / a
        if h > bounds.height {
            h = bounds.height
            w = h * a
        }
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
}

// MARK: - Pager

/// The viewer's pages: a horizontally paging UICollectionView (page i at i × (width + gap), a black gap between photos
/// as in Photos). Each page is the SwiftUI `PhotoPage` in a hosting configuration; only the pages on screen exist.
private struct PhotoPager: UIViewRepresentable {
    let env: AppEnvironment
    let indices: [Int]
    @Binding var current: Int
    let context: PhotoViewerContext?
    let onTap: () -> Void
    let onSwipeUp: () -> Void
    let onPinchClose: (() -> Void)?

    func makeUIView(context ctx: Context) -> PhotoPagerView {
        let v = PhotoPagerView()
        context?.pager = v
        return v
    }

    func updateUIView(_ v: PhotoPagerView, context ctx: Context) {
        let binding = $current
        v.onPage = { binding.wrappedValue = $0 }
        v.onTap = onTap
        v.onSwipeUp = onSwipeUp
        v.onPinchClose = onPinchClose
        v.update(env: env, indices: indices, current: current)
    }
}

final class PhotoPagerView: UIView, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    static let gap: CGFloat = 20

    var onPage: ((Int) -> Void)?
    var onTap: (() -> Void)?
    var onSwipeUp: (() -> Void)?
    var onPinchClose: (() -> Void)?

    private let layout: PagerLayout
    private let collection: UICollectionView
    private var env: AppEnvironment?
    private var indices: [Int] = []
    private var current = 0
    /// The page the viewer opened on (its original loads at once; pages reached by the strip wait a moment).
    private var opened: Int?
    private var swipe: UIPanGestureRecognizer!

    init() {
        let l = PagerLayout()
        layout = l
        collection = UICollectionView(frame: .zero, collectionViewLayout: l)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        collection.backgroundColor = .black
        collection.isPagingEnabled = true
        collection.showsHorizontalScrollIndicator = false
        collection.showsVerticalScrollIndicator = false
        collection.contentInsetAdjustmentBehavior = .never
        collection.alwaysBounceVertical = false
        collection.alwaysBounceHorizontal = true
        collection.isPrefetchingEnabled = false
        collection.scrollsToTop = false
        collection.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "page")
        collection.dataSource = self
        collection.delegate = self
        addSubview(collection)

        // Swipe up for Info: recognised alongside everything (never in the way of the pull-down dismissal).
        swipe = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        addGestureRecognizer(swipe)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var pageWidth: CGFloat { max(1, bounds.width + Self.gap) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let f = CGRect(x: 0, y: 0, width: bounds.width + Self.gap, height: bounds.height)
        guard collection.frame != f else { return }
        collection.frame = f
        layout.invalidateLayout()
        collection.layoutIfNeeded()
        collection.contentOffset = CGPoint(x: CGFloat(current) * f.width, y: 0)
    }

    func update(env: AppEnvironment, indices: [Int], current: Int) {
        self.env = env
        let c = min(max(current, 0), max(indices.count - 1, 0))
        if indices != self.indices {
            self.indices = indices
            self.current = c
            if opened == nil { opened = c }
            collection.reloadData()
            collection.layoutIfNeeded()
            collection.contentOffset = CGPoint(x: CGFloat(c) * pageWidth, y: 0)
            return
        }
        // A jump from the strip (or a delete): straight to the page; never while the finger moves the pager.
        guard c != self.current, !collection.isTracking, !collection.isDragging, !collection.isDecelerating else { return }
        self.current = c
        collection.setContentOffset(CGPoint(x: CGFloat(c) * pageWidth, y: 0), animated: false)
    }

    /// The page on screen is zoomed in (its own scroll view), so a vertical drag pans the photo instead of dismissing.
    var isZoomedIn: Bool {
        guard let cell = collection.cellForItem(at: IndexPath(item: current, section: 0)) else { return false }
        return Self.zoomView(in: cell.contentView).map { $0.zoomScale > $0.minimumZoomScale + 0.01 } ?? false
    }

    /// The image the page on screen shows (the original once it arrived, else its thumbnail).
    var currentImage: UIImage? {
        guard let cell = collection.cellForItem(at: IndexPath(item: current, section: 0)),
              let zoom = Self.zoomView(in: cell.contentView) else { return nil }
        return zoom.subviews.lazy.compactMap { ($0 as? UIImageView)?.image }.first
    }

    /// Stops a horizontal drag of the pages and settles on the current page (the pull-down took the gesture).
    func stopPaging() {
        let pan = collection.panGestureRecognizer
        pan.isEnabled = false
        pan.isEnabled = true
        collection.setContentOffset(CGPoint(x: CGFloat(current) * pageWidth, y: 0), animated: false)
    }

    private static func zoomView(in v: UIView) -> UIScrollView? {
        if let sv = v as? UIScrollView, sv.maximumZoomScale > 1.01 { return sv }
        for sub in v.subviews { if let found = zoomView(in: sub) { return found } }
        return nil
    }

    // MARK: Data source

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { indices.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: indexPath)
        guard let env, indices.indices.contains(indexPath.item), env.photos.photos.indices.contains(indices[indexPath.item]) else {
            return cell
        }
        let entry = env.photos.photos[indices[indexPath.item]]
        let tap: () -> Void = { [weak self] in self?.onTap?() }
        let pinchClose: () -> Void = { [weak self] in self?.onPinchClose?() }
        // The tapped photo and pages reached by swiping load their original at once; pages flown past while
        // scrubbing the strip wait a moment first.
        let immediate = indexPath.item == opened || collection.isTracking || collection.isDragging || collection.isDecelerating
        cell.contentConfiguration = UIHostingConfiguration {
            PhotoPage(entry: entry, immediate: immediate, onTap: tap, onPinchClose: pinchClose)
                .id(entry.id)
                .environment(env)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, PhotoPagerView.gap)
                .ignoresSafeArea()
        }
        .margins(.all, 0)
        .background(Color.black)
        return cell
    }

    /// A page leaving the screen forgets its zoom, as in Photos.
    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let z = Self.zoomView(in: cell.contentView), z.zoomScale != z.minimumZoomScale {
            z.setZoomScale(z.minimumZoomScale, animated: false)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating, !indices.isEmpty else { return }
        let p = min(max(Int((scrollView.contentOffset.x / pageWidth).rounded()), 0), indices.count - 1)
        guard p != current else { return }
        current = p
        onPage?(p)
    }

    // MARK: Swipe up

    @objc private func swiped(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended else { return }
        let t = g.translation(in: self)
        if t.y < -60, abs(t.x) < 70 { onSwipeUp?() }
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === swipe, let pan = g as? UIPanGestureRecognizer else { return super.gestureRecognizerShouldBegin(g) }
        let v = pan.velocity(in: self)
        return v.y < 0 && abs(v.y) > abs(v.x) * 1.3 && !isZoomedIn
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === swipe
    }
}

/// Full-size pages side by side, computed arithmetically.
private final class PagerLayout: UICollectionViewLayout {
    private var count = 0
    private var size: CGSize = .zero

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        size = cv.bounds.size
        count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: CGFloat(count) * size.width, height: size.height)
    }

    private func attributes(_ i: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
        a.frame = CGRect(x: CGFloat(i) * size.width, y: 0, width: size.width, height: size.height)
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0, size.width > 0 else { return [] }
        let first = max(0, Int(floor(rect.minX / size.width)))
        let last = min(count - 1, Int(floor(max(rect.maxX - 0.5, 0) / size.width)))
        guard first <= last else { return [] }
        return (first...last).map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != size
    }
}

// MARK: - Strip

/// The thumbnail scrubber above the toolbar, like Photos: small cropped thumbnails, the current one wider at its own
/// aspect and centered. Scrolling it scrubs the viewer live (light haptic per photo), a tap jumps, and when the main
/// photo is swiped it follows. Thumbnails come from the packs (the grid's small decodes), never the originals.
private struct PhotoViewerStrip: UIViewRepresentable {
    let photos: [PhotoEntry]
    let indices: [Int]
    let thumbs: PhotoThumbnails
    @Binding var current: Int

    func makeUIView(context: Context) -> PhotoStripView { PhotoStripView() }

    func updateUIView(_ v: PhotoStripView, context: Context) {
        let binding = $current
        v.onScrub = { binding.wrappedValue = $0 }
        v.update(photos: photos, indices: indices, thumbs: thumbs, current: current)
    }
}

final class PhotoStripView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    static let height: CGFloat = 44
    static let cell: CGFloat = 30
    static let spacing: CGFloat = 2
    static let gap: CGFloat = 4
    static var step: CGFloat { cell + spacing }

    var onScrub: ((Int) -> Void)?

    private let layout: StripLayout
    private let collection: UICollectionView
    private var photos: [PhotoEntry] = []
    private var indices: [Int] = []
    private var thumbs: PhotoThumbnails?
    private var selected = 0
    private var laidOutWidth: CGFloat = 0
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init() {
        let l = StripLayout()
        layout = l
        collection = UICollectionView(frame: .zero, collectionViewLayout: l)
        super.init(frame: .zero)
        backgroundColor = .clear
        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.contentInsetAdjustmentBehavior = .never
        collection.alwaysBounceHorizontal = true
        collection.scrollsToTop = false
        collection.decelerationRate = .normal
        collection.register(StripCell.self, forCellWithReuseIdentifier: "thumb")
        collection.dataSource = self
        collection.delegate = self
        addSubview(collection)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var userScrolling: Bool { collection.isTracking || collection.isDragging || collection.isDecelerating }

    private func offset(for i: Int) -> CGFloat { CGFloat(i) * Self.step - collection.contentInset.left }

    override func layoutSubviews() {
        super.layoutSubviews()
        collection.frame = bounds
        guard bounds.width != laidOutWidth, bounds.width > 0 else { return }
        laidOutWidth = bounds.width
        let side = max(0, bounds.width / 2 - Self.cell / 2)
        collection.contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        layout.invalidateLayout()
        collection.layoutIfNeeded()
        collection.contentOffset = CGPoint(x: offset(for: selected), y: 0)
    }

    func update(photos: [PhotoEntry], indices: [Int], thumbs: PhotoThumbnails, current: Int) {
        self.photos = photos
        self.thumbs = thumbs
        let c = min(max(current, 0), max(indices.count - 1, 0))
        if indices != self.indices {
            self.indices = indices
            selected = c
            setLayoutSelection(c, animated: false)
            collection.reloadData()
            collection.layoutIfNeeded()
            if laidOutWidth > 0 { collection.contentOffset = CGPoint(x: offset(for: c), y: 0) }
            return
        }
        // The main photo was swiped: follow it (the strip's own scrubbing set `current` itself).
        guard c != selected, !userScrolling else { return }
        selected = c
        setLayoutSelection(c, animated: true)
        if laidOutWidth > 0 { collection.setContentOffset(CGPoint(x: offset(for: c), y: 0), animated: true) }
    }

    private func setLayoutSelection(_ i: Int, animated: Bool) {
        let width: CGFloat = indices.indices.contains(i) && photos.indices.contains(indices[i])
            ? min(max(Self.height * CGFloat(photos[indices[i]].aspect), Self.cell * 0.8), Self.height * 2) : Self.cell
        let apply = { [layout, collection] in
            layout.selected = i
            layout.selectedWidth = width
            layout.invalidateLayout()
            collection.layoutIfNeeded()
        }
        if animated {
            UIView.animate(springDuration: 0.22, bounce: 0, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction]) { apply() }
        } else {
            apply()
        }
    }

    // MARK: Data source

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { indices.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "thumb", for: indexPath)
        if let cell = cell as? StripCell, let thumbs, indices.indices.contains(indexPath.item),
           photos.indices.contains(indices[indexPath.item]) {
            cell.configure(photos[indices[indexPath.item]], thumbs: thumbs)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let i = indexPath.item
        guard i != selected else { return }
        selected = i
        setLayoutSelection(i, animated: true)
        collection.setContentOffset(CGPoint(x: offset(for: i), y: 0), animated: true)
        onScrub?(i)
    }

    // MARK: Scrubbing

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { haptic.prepare() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard userScrolling, !indices.isEmpty else { return }
        let i = min(max(Int(((scrollView.contentOffset.x + scrollView.contentInset.left) / Self.step).rounded()), 0),
                    indices.count - 1)
        guard i != selected else { return }
        selected = i
        setLayoutSelection(i, animated: true)
        haptic.impactOccurred(intensity: 0.6)
        onScrub?(i)
    }

    /// Comes to rest centered on a thumbnail.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard !indices.isEmpty else { return }
        let left = scrollView.contentInset.left
        let i = min(max(((targetContentOffset.pointee.x + left) / Self.step).rounded(), 0), CGFloat(indices.count - 1))
        targetContentOffset.pointee.x = i * Self.step - left
    }
}

/// Every slot `cell` wide (offset ↔ index is a plain division); the selected one is drawn wider at its aspect and its
/// neighbours move aside, so the content never shifts under the finger.
private final class StripLayout: UICollectionViewLayout {
    var selected = 0
    var selectedWidth: CGFloat = PhotoStripView.cell
    private var count = 0

    override func prepare() {
        super.prepare()
        count = collectionView.map { $0.numberOfSections > 0 ? $0.numberOfItems(inSection: 0) : 0 } ?? 0
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: max(0, CGFloat(count) * PhotoStripView.step - PhotoStripView.spacing), height: PhotoStripView.height)
    }

    private var extra: CGFloat { max(0, (selectedWidth - PhotoStripView.cell) / 2) + PhotoStripView.gap }

    private func attributes(_ i: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
        let x = CGFloat(i) * PhotoStripView.step
        if i == selected {
            a.frame = CGRect(x: x + PhotoStripView.cell / 2 - selectedWidth / 2, y: 0, width: selectedWidth, height: PhotoStripView.height)
            a.zIndex = 1
        } else {
            a.frame = CGRect(x: x + (i < selected ? -extra : extra), y: 0, width: PhotoStripView.cell, height: PhotoStripView.height)
        }
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0 else { return [] }
        let pad = extra + selectedWidth
        let first = max(0, Int(floor((rect.minX - pad) / PhotoStripView.step)))
        let last = min(count - 1, Int(ceil((rect.maxX + pad) / PhotoStripView.step)))
        guard first <= last else { return [] }
        return (first...last).map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}

private final class StripCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let video = UIImageView()
    private var id: String?
    private var entry: PhotoEntry?
    private var task: Task<Void, Never>?

    private static let videoGlyph = UIImage(systemName: "video.fill",
                                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 7, weight: .bold))

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        contentView.layer.cornerRadius = 3
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        video.image = Self.videoGlyph
        video.tintColor = .white
        video.layer.shadowColor = UIColor.black.cgColor
        video.layer.shadowOpacity = 0.6
        video.layer.shadowRadius = 1.5
        video.layer.shadowOffset = .zero
        contentView.addSubview(imageView)
        contentView.addSubview(video)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var accessibilityLabel: String? {
        get { entry.map { $0.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? $0.fileName } }
        set {}
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
        id = nil
        imageView.image = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds
        video.sizeToFit()
        video.frame.origin = CGPoint(x: 3, y: contentView.bounds.maxY - 3 - video.bounds.height)
    }

    func configure(_ entry: PhotoEntry, thumbs: PhotoThumbnails) {
        video.isHidden = !entry.isVideo
        self.entry = entry
        guard entry.id != id || imageView.image == nil else { return }
        id = entry.id
        task?.cancel()
        if let img = thumbs.cachedAny(entry.id) {
            imageView.image = img
            return
        }
        imageView.image = nil
        let small = PhotoThumbnails.buckets[0]
        task = Task { [weak self] in
            let img = await thumbs.image(for: entry, maxPixel: small, priority: .utility)
            guard let self, !Task.isCancelled, self.id == entry.id else { return }
            self.imageView.image = img
        }
    }
}

/// One page: zoomable image (thumbnail, then the original), or a video: played from the phone when it is there, else
/// streamed from Drive while it downloads (`PhotoVideoStream`). A video the iPhone can't decode says so and offers
/// Google Drive, which plays it.
private struct PhotoPage: View {
    static let cantPlayMessage = "This video format can't be played on iPhone."
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "photos-video")
    /// The viewer's bars over the page: the title row, and the strip with the toolbar.
    private static let controlInsets = UIEdgeInsets(top: 52, left: 0, bottom: PhotoStripView.height + 68, right: 0)

    @Environment(AppEnvironment.self) private var env
    let entry: PhotoEntry
    /// Load the original without the short wait for pages flown past while scrubbing.
    let immediate: Bool
    let onTap: () -> Void
    let onPinchClose: () -> Void
    @State private var image: UIImage?
    @State private var full = false
    @State private var player: AVPlayer?
    @State private var loadingVideo = false
    @State private var note: String?
    /// The stream the player reads from (the asset holds it weakly).
    @State private var stream: PhotoVideoStream?
    /// Watches the playing item for a failure after it started.
    @State private var watcher: Task<Void, Never>?
    /// Getting the video ready (cancelled when the page goes away).
    @State private var starting: Task<Void, Never>?
    /// The format can't be played here: the message and Open in Google Drive replace the play button.
    @State private var cantPlay = false
    /// AVFoundation's error code, shown small under the message (to tell causes apart).
    @State private var cantPlayCode: String?

    var body: some View {
        ZStack {
            if let player {
                PhotoVideoPlayer(player: player, controlInsets: Self.controlInsets)
                    .onAppear { player.play() }
                    .onDisappear { player.pause() }
            } else {
                // First frame: the decoded original if it is cached, else the grid's thumbnail (upscaled) at once.
                ZoomableImage(image: image ?? PhotoViewerImages.image(entry.id)
                    ?? env.photos.thumbs.cachedAny(entry.id), onTap: onTap, onPinchClose: onPinchClose)
                if entry.isVideo && cantPlay {
                    cantPlayPanel
                } else if entry.isVideo {
                    Button { starting = Task { await playVideo() } } label: {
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
        .task(id: entry.id + "|" + (env.photos.edits[entry.id]?.updated ?? "")) { await load() }
        .onDisappear {
            starting?.cancel()
            starting = nil
            stopVideo()
        }
    }

    private var cantPlayPanel: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.slash.fill").font(.system(size: 40))
            Text(Self.cantPlayMessage).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            if let cantPlayCode {
                Text(cantPlayCode).font(.caption2).foregroundStyle(.white.opacity(0.6))
            }
            if env.photos.originals.connected {
                Button {
                    Task { await openInDrive() }
                } label: {
                    Label("Open in Google Drive", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .tint(.white.opacity(0.25))
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
        .padding(32)
    }

    private func openInDrive() async {
        do {
            let url = try await env.photos.originals.driveWebURL(for: entry)
            await UIApplication.shared.open(url)
        } catch {
            note = error.localizedDescription
        }
    }

    private func load() async {
        if let big = PhotoViewerImages.image(entry.id) {
            image = big
            full = true
            return
        }
        let originals = env.photos.originals
        guard !entry.isVideo, originals.connected else { return await showThumbnail() }
        // The original starts right away (from the disk cache, or the download) while the sharp thumbnail decodes;
        // pages flown past while scrubbing the strip wait a moment and never start a download.
        if !immediate {
            await showThumbnail()
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let entry = self.entry
        let model = env.photos
        async let original = model.viewerImage(for: entry, maxPixel: PhotoViewerImages.maxPixel)
        if immediate { await showThumbnail() }
        do {
            if let big = try await original, !Task.isCancelled {
                PhotoViewerImages.store(big, entry.id)
                image = big
                full = true
            }
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { note = error.localizedDescription }
        }
    }

    /// The pack thumbnail at full size (sharper than the grid cell's decode shown on the first frame).
    private func showThumbnail() async {
        guard image == nil else { return }
        var best = env.photos.thumbs.cached(entry.id)
        if best == nil { best = await env.photos.thumbs.image(for: entry) }
        if image == nil, !full { image = best }
    }

    private func playVideo() async {
        note = nil
        // Containers AVFoundation can't open (AVI, MKV, WMV, …): no download, Drive plays them.
        if VideoFormat.support(fileName: entry.fileName) == .unsupportedContainer {
            cantPlay = true
            return
        }
        let originals = env.photos.originals
        guard originals.connected else {
            note = GoogleDriveError.notConnected.errorDescription
            return
        }
        loadingVideo = true
        defer { loadingVideo = false }
        do {
            // On the phone: played from the file. Else streamed: playback starts after the first few megabytes.
            let item: AVPlayerItem
            if let u = await originals.cachedVideoURL(entry) {
                item = AVPlayerItem(url: u)
            } else {
                let s = try await originals.videoStream(for: entry)
                stopVideo()
                stream = s
                originals.videoStreaming(true)
                item = AVPlayerItem(asset: s.makeAsset())
            }
            let p = AVPlayer(playerItem: item)
            // Polled: no AVFoundation callback crosses actors.
            while item.status == .unknown && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, item.status == .readyToPlay else {
                if !Task.isCancelled { failed(item) }
                return
            }
            // A trimmed video plays only its range (the file itself is never cut).
            if let trim = env.photos.edits[entry.id]?.videoTrim {
                item.forwardPlaybackEndTime = CMTime(seconds: trim.end, preferredTimescale: 600)
                item.reversePlaybackEndTime = CMTime(seconds: trim.start, preferredTimescale: 600)
                await p.seek(to: CMTime(seconds: trim.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player = p
            watcher?.cancel()
            watcher = Task {
                while !Task.isCancelled {
                    if let current = player?.currentItem, current.status == .failed {
                        failed(current)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        } catch {
            stopVideo()
            note = error.localizedDescription
        }
    }

    /// The player gave up: Drive's error when a range could not be fetched (play again to retry), else the format.
    private func failed(_ item: AVPlayerItem) {
        let driveError = stream?.lastDriveError
        let underlying = (item.error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
        let network = (item.error as NSError?)?.domain == NSURLErrorDomain || underlying?.domain == NSURLErrorDomain
        stopVideo()
        let e = item.error as NSError?
        Self.log.error("video \(entry.id, privacy: .public) failed: \(e?.domain ?? "-", privacy: .public) \(e?.code ?? 0) / \(underlying?.domain ?? "-", privacy: .public) \(underlying?.code ?? 0)")
        if let driveError {
            note = driveError.localizedDescription
        } else if network {
            note = item.error?.localizedDescription ?? "The video could not be loaded."
        } else {
            cantPlay = true
            cantPlayCode = e.map { "Error \($0.code)" + (underlying.map { " (\($0.code))" } ?? "") }
        }
    }

    /// Stops playback and the stream (what was fetched stays on the phone for next time).
    private func stopVideo() {
        watcher?.cancel()
        watcher = nil
        player?.pause()
        player = nil
        if let stream {
            stream.stop()
            self.stream = nil
            env.photos.originals.videoStreaming(false)
        }
    }
}

/// Decoded originals of the photos around the viewer's (the photo and its ±2 neighbours: each is up to 3000 px).
@MainActor
enum PhotoViewerImages {
    /// The long side an original is decoded at (sharp when zoomed in, and a fraction of a 12–48 MP original's memory).
    static let maxPixel: CGFloat = 3000

    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 6
        c.totalCostLimit = 200 * 1024 * 1024
        return c
    }()

    /// The edit stamp of each edited photo (`PhotosModel.updateEditLooks`): part of the cache key, so an edit never
    /// shows an older look.
    static var stamps: [String: String] = [:]

    static func key(_ id: String) -> NSString {
        stamps[id].map { (id + "~" + $0) as NSString } ?? id as NSString
    }

    static func image(_ id: String) -> UIImage? { cache.object(forKey: key(id)) }

    static func store(_ img: UIImage, _ id: String) {
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(img, forKey: key(id), cost: cost)
    }

    static func forget(_ id: String) {
        cache.removeObject(forKey: key(id))
        cache.removeObject(forKey: id as NSString)
    }
}

/// Decodes at most `maxPixel` on the long side, honouring the EXIF orientation.
func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return downsample(src, maxPixel: maxPixel)
}

/// The same, reading the file directly (ImageIO reads what it needs; the file is never loaded whole into memory).
func downsample(url: URL, maxPixel: CGFloat) -> UIImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    return downsample(src, maxPixel: maxPixel)
}

private func downsample(_ src: CGImageSource, maxPixel: CGFloat) -> UIImage? {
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
    /// A pinch that closes the photo (pinched in well below its fitted size).
    var onPinchClose: (() -> Void)?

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
        context.coordinator.onPinchClose = onPinchClose
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var onTap: () -> Void
        var onPinchClose: (() -> Void)?
        private var pinchStart: CGFloat = 1
        private var pinchLowest: CGFloat = 1

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        // Pinch in from the fitted size (the scroll view rubber-bands below its minimum): close, as in Photos.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            pinchStart = scrollView.zoomScale
            pinchLowest = scrollView.zoomScale
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            if scrollView.isZooming { pinchLowest = min(pinchLowest, scrollView.zoomScale) }
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            let fitted = scrollView.minimumZoomScale
            if pinchStart <= fitted + 0.01, pinchLowest < fitted * 0.75 { onPinchClose?() }
            pinchLowest = scrollView.zoomScale
        }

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


/// The photo the editor opens on.
struct PhotoViewerEditRequest: Identifiable {
    let id: String
    let title: String
    let source: UIImage
    let recipe: PhotoEditRecipe
    let rotate: Int
    let base: Int
    let isEdited: Bool
}

/// The video the trim bar opens on.
struct PhotoTrimSession: Identifiable {
    let id: String
    let url: URL
    let trim: PhotoVideoTrim?
}
