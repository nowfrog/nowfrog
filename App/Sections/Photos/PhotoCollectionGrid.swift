import SwiftUI
import UIKit
import os
import NowfrogCore

// The Library's All grid and every collection grid (album, person, place, category, camera, search results) run on
// UIKit: a UICollectionView with an arithmetic square-grid layout, reused cells, prefetching and off-main decoding is
// what keeps ~10k photos scrolling at 120 Hz. It also gives the Photos-style pinch (cells scale under the fingers
// without relayout, then the new column count is committed once and every cell animates to its new frame), drag to
// select with edge auto-scroll, and the system zoom transition into the viewer.

/// Runs UIKit callbacks whose closure types are not main-actor annotated (they are always called on the main thread).
private struct MainBox<T>: @unchecked Sendable { let value: T }
private func onMain<T>(_ body: @MainActor () -> T) -> T {
    MainActor.assumeIsolated { MainBox(value: body()) }.value
}

// MARK: - SwiftUI bridge

struct PhotoCollectionGrid: UIViewControllerRepresentable {
    let env: AppEnvironment
    let presenter: PhotoPresenter?
    let indices: [Int]
    let columns: Int
    let setColumns: (Int) -> Void
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    let anchorBottom: Bool
    @Binding var jump: Int?
    /// Changes when the grid must scroll to its newest photos (bottom-anchored grids) or its top, animated.
    let scrollToken: Int
    let onVisible: (([Int]) -> Void)?
    /// Scrolls with the photos above the first row; never scaled by a pinch.
    let header: AnyView?
    /// The bars' insets: the grid runs edge to edge behind them and its first/last rows scroll clear of them.
    let insets: EdgeInsets
    /// Read here so SwiftUI updates the grid when favorites change.
    let favorites: Set<String>
    /// The Library's grid: pinching out past the widest step hands over to Months (the container animates it).
    var zoomOut: ((PhotoGridHandoff) -> Void)? = nil
    /// The Library's grid: VoiceOver's way to Collections, the page beside it.
    var showCollections: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> PhotoGridController {
        let c = PhotoGridController(columns: columns, anchorBottom: anchorBottom)
        c.update(self)
        return c
    }

    func updateUIViewController(_ controller: PhotoGridController, context: Context) {
        controller.update(self)
    }
}

/// Where a pinch out of the widest grid was: the cell under the fingers and the pinch point, so the next level can
/// open with the same content under the same point.
struct PhotoGridHandoff {
    /// The position (in the grid's list) under the fingers.
    let position: Int
    /// The pinch point in the unscaled layout's content coordinates.
    let contentY: CGFloat
    /// The pinch point in the grid view's coordinates.
    let point: CGPoint
}

// MARK: - Layout

/// Square cells `spacing` apart, edge to edge, computed arithmetically (O(visible) per query, no per-item cache).
/// While pinching, `pinchScale` scales every cell about `pinchCenter` (content coordinates) without changing columns.
final class PhotoGridLayout: UICollectionViewLayout {
    static let steps = PhotoZoom.columnSteps
    static let spacing: CGFloat = 1

    struct Anchor {
        let item: Int
        let fraction: CGFloat
        let screenY: CGFloat
    }

    let columns: Int
    var pinchScale: CGFloat = 1
    var pinchCenter: CGPoint = .zero
    /// After a column change: the item (and the point inside it) to keep at `screenY` from the top of the bounds.
    var anchor: Anchor?
    /// After a column change while the header shows: the content offset to keep (the header stays exactly where it is,
    /// only the columns change).
    var keepOffset: CGFloat?
    private var count = 0
    private var width: CGFloat = 0

    init(columns: Int) {
        self.columns = max(1, columns)
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var side: CGFloat { max(1, (width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns)) }
    private var step: CGFloat { side + Self.spacing }
    private var rows: Int { (count + columns - 1) / columns }

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        width = cv.bounds.width
        count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: rows == 0 ? 0 : CGFloat(rows) * side + CGFloat(rows - 1) * Self.spacing)
    }

    func frame(_ item: Int) -> CGRect {
        let r = item / columns, c = item % columns
        return CGRect(x: CGFloat(c) * step, y: CGFloat(r) * step, width: side, height: side)
    }

    /// The item under a point of the unscaled layout, or nil outside the cells.
    func item(at p: CGPoint) -> Int? {
        guard count > 0, p.y >= 0, width > 0 else { return nil }
        let k = Int(p.y / step) * columns + min(columns - 1, max(0, Int(p.x / step)))
        return k < count ? k : nil
    }

    /// The item nearest to a point (clamped to the first/last item).
    func nearestItem(at p: CGPoint) -> Int {
        guard count > 0, width > 0 else { return 0 }
        let row = min(max(0, Int(p.y / step)), rows - 1)
        return min(count - 1, row * columns + min(columns - 1, max(0, Int(p.x / step))))
    }

    private func attributes(_ item: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: 0))
        let f = frame(item)
        if pinchScale == 1 {
            a.frame = f
        } else {
            let c = pinchCenter, s = pinchScale
            a.size = f.size
            a.center = CGPoint(x: c.x + (f.midX - c.x) * s, y: c.y + (f.midY - c.y) * s)
            a.transform = CGAffineTransform(scaleX: s, y: s)
        }
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0, width > 0 else { return [] }
        var r = rect
        if pinchScale != 1 {
            let c = pinchCenter, s = pinchScale
            r = CGRect(x: c.x + (rect.minX - c.x) / s, y: c.y + (rect.minY - c.y) / s,
                       width: rect.width / s, height: rect.height / s)
        }
        let first = max(0, Int(floor(r.minY / step)))
        let last = min(rows - 1, Int(floor(r.maxY / step)))
        guard first <= last else { return [] }
        var out: [UICollectionViewLayoutAttributes] = []
        out.reserveCapacity((last - first + 1) * columns)
        for row in first...last {
            for col in 0..<columns {
                let k = row * columns + col
                if k >= count { break }
                out.append(attributes(k))
            }
        }
        return out
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != width
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        guard let cv = collectionView else { return proposed }
        let inset = cv.adjustedContentInset
        let maxY = max(-inset.top, collectionViewContentSize.height - cv.bounds.height + inset.bottom)
        if let k = keepOffset { return CGPoint(x: proposed.x, y: min(max(k, -inset.top), maxY)) }
        guard let a = anchor, a.item < count else { return proposed }
        let f = frame(a.item)
        let y = f.minY + a.fraction * f.height - a.screenY
        return CGPoint(x: proposed.x, y: min(max(y, -inset.top), maxY))
    }
}

// MARK: - Cell

final class PhotoGridCell: UICollectionViewCell {
    static let reuseID = "PhotoGridCell"
    private let imageView = UIImageView()
    private let dim = UIView()
    private let heart = UIImageView()
    private let video = UIImageView()
    private let check = UIImageView()
    private var entry: PhotoEntry?
    private var pixel: CGFloat = 0
    /// The edit stamp the image was decoded for ("" = unedited).
    private var stamp = ""
    private var columns = 0
    private var task: Task<Void, Never>?

    /// SF Symbol images by name and size: building one per configured cell costs more than the rest of the cell.
    private static var symbols: [String: UIImage] = [:]

    private static func symbol(_ name: String, _ size: CGFloat, weight: UIImage.SymbolWeight = .semibold,
                               palette: [UIColor]? = nil, key: String = "") -> UIImage? {
        let k = "\(name)|\(size)|\(weight.rawValue)|\(key)"
        if let img = symbols[k] { return img }
        var cfg = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        if let palette { cfg = cfg.applying(UIImage.SymbolConfiguration(paletteColors: palette)) }
        let img = UIImage(systemName: name, withConfiguration: cfg)
        symbols[k] = img
        return img
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemFill
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        dim.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        dim.isHidden = true
        for v in [heart, video, check] {
            v.tintColor = .white
            v.isHidden = true
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOpacity = 0.45
            v.layer.shadowRadius = 2
            v.layer.shadowOffset = .zero
        }
        for v in [imageView, dim, heart, video, check] { contentView.addSubview(v) }
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
        entry = nil
        pixel = 0
        imageView.image = nil
    }

    /// No self-sizing: the layout's square is the size.
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        attributes
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        imageView.frame = b
        dim.frame = b
        let pad: CGFloat = 4
        for v in [heart, video, check] { v.sizeToFit() }
        heart.frame.origin = CGPoint(x: pad, y: b.maxY - pad - heart.bounds.height)
        video.frame.origin = CGPoint(x: b.maxX - pad - video.bounds.width, y: b.maxY - pad - video.bounds.height)
        check.frame.origin = CGPoint(x: b.maxX - pad - check.bounds.width, y: b.maxY - pad - check.bounds.height)
    }

    override var accessibilityLabel: String? {
        get { entry.map { $0.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? $0.fileName } }
        set {}
    }

    func configure(entry: PhotoEntry, columns: Int, favorite: Bool, selecting: Bool, selected: Bool, pixel: CGFloat,
                   thumbs: PhotoThumbnails) {
        let newStamp = thumbs.stamp(entry.id)
        let same = self.entry?.id == entry.id && stamp == newStamp
        stamp = newStamp
        self.entry = entry
        let wasHidden = (heart.isHidden, video.isHidden, check.isHidden)
        heart.isHidden = !(favorite && columns <= 7)
        if !heart.isHidden { heart.image = Self.symbol("heart.fill", columns <= 3 ? 13 : 10) }
        video.isHidden = selecting || !entry.isVideo || columns > 7
        if !video.isHidden { video.image = Self.symbol("video.fill", columns <= 3 ? 12 : 9) }
        check.isHidden = !selecting
        if selecting {
            let colors: [UIColor] = [.white, selected ? tintColor : UIColor.black.withAlphaComponent(0.15)]
            check.image = Self.symbol(selected ? "checkmark.circle.fill" : "circle", columns <= 5 ? 20 : 15, weight: .regular,
                                      palette: colors, key: selected ? "on" : "off")
        }
        dim.isHidden = !(selecting && selected)
        accessibilityTraits = selecting && selected ? [.button, .selected] : .button
        if wasHidden != (heart.isHidden, video.isHidden, check.isHidden) || !same || columns != self.columns {
            self.columns = columns
            setNeedsLayout()
        }

        // The image: the cached size at once; else whatever size is cached (never blank) while the right one decodes.
        // Only an image kept in memory counts as current: while an edited thumbnail is being rendered the original
        // stands in without being kept, so when the edited one is written (same stamp) the cell still loads it.
        if same, self.pixel >= pixel, imageView.image != nil, thumbs.cached(entry.id, maxPixel: self.pixel) != nil { return }
        self.pixel = pixel
        if let img = thumbs.cached(entry.id, maxPixel: pixel) {
            task?.cancel()
            imageView.image = img
            return
        }
        // A smaller decode (the far prefetch keeps one) stands in, upscaled, until the sharp one lands.
        if !same || imageView.image == nil { imageView.image = thumbs.cachedAny(entry.id) }
        task?.cancel()
        let id = entry.id
        task = Task { [weak self] in
            let img = await thumbs.image(for: entry, maxPixel: pixel, priority: .userInitiated)
            guard let self, !Task.isCancelled, self.entry?.id == id, let img else { return }
            self.imageView.image = img
        }
    }
}

// MARK: - Controller

final class PhotoGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
    private var config: PhotoCollectionGrid?
    private var layout: PhotoGridLayout
    private var collectionView: UICollectionView!
    private let anchorBottom: Bool
    private var indices: [Int] = []
    /// The photos `indices` pointed into at the last reload: a manifest applied since moves positions, so the photo
    /// kept in place across a reload is found by its id in this snapshot (free: arrays are copy-on-write).
    private var indexedPhotos: [PhotoEntry] = []
    private var positions: [Int: Int]?
    private var selecting = false
    private var selection: Set<String> = []
    private var favorites: Set<String> = []
    private var insets = UIEdgeInsets.zero
    private var headerHost: UIHostingController<AnyView>?
    private var headerHeight: CGFloat = 0
    private var headerWidth: CGFloat = 0
    private var headerDirty = false
    private var didInitialScroll = false
    /// The edge the grid holds to while its geometry settles (view size, bars, header height, data): a bottom-anchored
    /// grid opens at its newest photos and stays there through every later layout pass until the user scrolls away;
    /// scrolled back to an edge, it holds that edge again. `.none`: the offset is only clamped into range.
    private enum Hold { case top, bottom, none }
    private var hold: Hold
    private var lastBounds: CGSize = .zero
    private var pendingJump: Int?
    private var lastVisible = (first: -1, last: -1)
    private var scrollToken: Int?
    /// The far prefetch: where it last ran and the scroll direction then (+1 down, -1 up).
    private var lastWarm = (first: -1, dir: 0)
    private var lastOffsetY: CGFloat = 0
    private var openSignpost: OSSignpostIntervalState?
    private let topEdge = UIView()
    /// "4,900 Photos, 312 Videos" under the last row, as in Photos.
    private let footer = UILabel()
    private static let footerHeight: CGFloat = 44
    private let bottomEdge = UIView()

    // Drag to select.
    private var dragPan: UIPanGestureRecognizer!
    private var drag: (start: Int, adding: Bool, base: Set<String>)?
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// Edge zone height (inside the bars' insets) and the auto-scroll speed at its outer edge (pt/s).
    private static let edgeZone: CGFloat = 90
    private static let edgeSpeed: CGFloat = 1500

    // Pinch.
    private var pinch: UIPinchGestureRecognizer!
    private var pinching = false
    private var transitioning = false
    private var pinchStart: CGPoint = .zero
    /// The pinch started with the header (map, person) on screen: it must not move, so the offset is kept.
    private var pinchKeepsOffset = false
    private var pinchSignpost: OSSignpostIntervalState?

    init(columns: Int, anchorBottom: Bool) {
        layout = PhotoGridLayout(columns: columns)
        self.anchorBottom = anchorBottom
        hold = anchorBottom ? .bottom : .top
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var model: PhotosModel? { config?.env.photos }
    private var pixelBucket: CGFloat { PhotoThumbnails.bucket(layout.side * traitCollection.displayScale) }

    override func viewDidLoad() {
        super.viewDidLoad()
        openSignpost = photoSignposter.beginInterval("grid.open")
        view.backgroundColor = .clear
        let cv = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cv.backgroundColor = .clear
        cv.contentInsetAdjustmentBehavior = .never
        cv.alwaysBounceVertical = true
        cv.showsHorizontalScrollIndicator = false
        cv.register(PhotoGridCell.self, forCellWithReuseIdentifier: PhotoGridCell.reuseID)
        footer.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold))
        footer.adjustsFontForContentSizeCategory = true
        footer.textColor = .secondaryLabel
        footer.textAlignment = .center
        cv.addSubview(footer)
        // An edit changed: the visible cells pick up the edited thumbnail (the data itself is unchanged).
        editsObserver = NotificationCenter.default.addObserver(forName: .photoEditsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconfigureVisible() }
        }
        cv.dataSource = self
        cv.delegate = self
        cv.prefetchDataSource = self
        cv.isPrefetchingEnabled = true
        cv.topEdgeEffect.style = .soft
        cv.bottomEdgeEffect.style = .soft
        view.addSubview(cv)
        collectionView = cv

        // Where the bars float: the scroll edge effect (soft blur/fade) is drawn under these regions.
        for (v, edge) in [(topEdge, UIRectEdge.top), (bottomEdge, UIRectEdge.bottom)] {
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            let i = UIScrollEdgeElementContainerInteraction()
            i.scrollView = cv
            i.edge = edge
            v.addInteraction(i)
            view.addSubview(v)
        }

        dragPan = UIPanGestureRecognizer(target: self, action: #selector(dragChanged(_:)))
        dragPan.maximumNumberOfTouches = 1
        dragPan.delegate = self
        dragPan.isEnabled = false
        cv.addGestureRecognizer(dragPan)
        cv.panGestureRecognizer.require(toFail: dragPan)

        pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchChanged(_:)))
        pinch.delegate = self
        cv.addGestureRecognizer(pinch)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutHeader()
        layoutEdges()
        layoutFooter()
        let size = view.bounds.size
        if !didInitialScroll, size.height > 0, size.width > 0, !indices.isEmpty {
            collectionView.layoutIfNeeded()
            didInitialScroll = true
            lastBounds = size
            settle()
            if let s = openSignpost { photoSignposter.endInterval("grid.open", s) }
            openSignpost = nil
            DispatchQueue.main.async { [weak self] in self?.warmAround(force: true) }
        } else if didInitialScroll, size != lastBounds {
            // The push's first layout pass can size the view before its final frame: re-apply the held edge.
            lastBounds = size
            collectionView.layoutIfNeeded()
            settle()
        }
        processPendingJump()
    }

    /// The header's SwiftUI content changed its size (a name, a photo, the map's place loaded): measure it again.
    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        guard let host = headerHost, container === host else { return }
        headerDirty = true
        layoutHeader()
    }

    // MARK: Updates from SwiftUI

    func update(_ c: PhotoCollectionGrid) {
        config = c
        loadViewIfNeeded()
        if let h = c.header {
            if let host = headerHost {
                host.rootView = h
            } else {
                let host = UIHostingController(rootView: h)
                host.view.backgroundColor = .clear
                host.safeAreaRegions = []
                // Reports size changes of the SwiftUI content (`preferredContentSizeDidChange`), which never reach
                // `update` on their own.
                host.sizingOptions = [.preferredContentSize]
                addChild(host)
                collectionView.addSubview(host.view)
                host.didMove(toParent: self)
                host.view.layer.zPosition = 10
                headerHost = host
            }
            headerDirty = true
            layoutHeader()
        } else if let host = headerHost {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            headerHost = nil
            setHeaderHeight(0)
        }

        let newInsets = UIEdgeInsets(top: c.insets.top, left: 0, bottom: c.insets.bottom, right: 0)
        if newInsets != insets {
            insets = newInsets
            applyInsets()
        }

        // Photos deleted from an open viewer leave the grid at once (the model rebuilds only once the viewer closes),
        // so the zoom back lands in the right cell and nothing shifts under it afterwards.
        let hidden = c.env.photos.unappliedDeletes
        let shown: [Int]
        if hidden.isEmpty {
            shown = c.indices
        } else {
            let photos = c.env.photos.photos
            shown = c.indices.filter { !photos.indices.contains($0) || !hidden.contains(photos[$0].id) }
        }
        if shown != indices { reload(shown) }

        if c.columns != layout.columns, !transitioning, !pinching { applyColumns(c.columns) }

        let changed = c.selecting != selecting || c.selection != selection || c.favorites != favorites
        selecting = c.selecting
        selection = c.selection
        favorites = c.favorites
        dragPan.isEnabled = selecting
        if changed { refreshVisible() }

        if let j = c.jump {
            pendingJump = j
            let binding = c.$jump
            DispatchQueue.main.async { binding.wrappedValue = nil }
            processPendingJump()
        }

        if scrollToken == nil {
            scrollToken = c.scrollToken
        } else if c.scrollToken != scrollToken {
            scrollToken = c.scrollToken
            scrollToNewest()
        }
    }

    /// Library tapped again: glide to the newest photos (the bottom; the top of a top-anchored grid).
    func scrollToNewest() {
        guard didInitialScroll, !pinching, !transitioning, let cv = collectionView else { return }
        let y = anchorBottom ? maxOffset : -cv.contentInset.top
        hold = anchorBottom ? .bottom : .top
        guard abs(cv.contentOffset.y - y) > 0.5 else { return }
        cv.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    /// A new column count without animation (from SwiftUI, or while the grid is hidden behind another level).
    private func applyColumns(_ columns: Int) {
        let cv = collectionView!
        // The row at the top of the grid stays at the top.
        let top = layout.nearestItem(at: CGPoint(x: 1, y: max(0, cv.contentOffset.y + cv.contentInset.top)))
        let l = PhotoGridLayout(columns: columns)
        layout = l
        cv.setCollectionViewLayout(l, animated: false)
        cv.layoutIfNeeded()
        if didInitialScroll {
            if hold == .none, !indices.isEmpty { setOffset(layout.frame(top).minY - cv.contentInset.top) } else { settle() }
        }
        layoutFooter()
        refreshVisible()
    }

    private func layoutHeader() {
        guard let host = headerHost, view.bounds.width > 0 else { return }
        let w = view.bounds.width
        if headerDirty || w != headerWidth {
            headerDirty = false
            headerWidth = w
            let h = ceil(host.sizeThatFits(in: CGSize(width: w, height: .greatestFiniteMagnitude)).height)
            setHeaderHeight(h)
        }
        host.view.frame = CGRect(x: 0, y: -headerHeight, width: w, height: headerHeight)
    }

    private func setHeaderHeight(_ h: CGFloat) {
        guard h != headerHeight else { return }
        headerHeight = h
        applyInsets()
    }

    /// Air between the last row of photos and the bar below it.
    static let bottomGap: CGFloat = 12

    private func applyInsets() {
        guard let cv = collectionView else { return }
        if didInitialScroll, hold == .none { hold = edgeNow() }
        let below = footer.text == nil ? Self.bottomGap : Self.footerHeight
        cv.contentInset = UIEdgeInsets(top: insets.top + headerHeight, left: 0,
                                       bottom: insets.bottom + below, right: 0)
        cv.verticalScrollIndicatorInsets = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        layoutEdges()
        guard didInitialScroll else { return }
        settle()
    }

    /// The edge the offset is at now (the anchored one when both: content shorter than the screen), else `.none`.
    private func edgeNow() -> Hold {
        guard let cv = collectionView else { return .none }
        let atTop = cv.contentOffset.y <= -cv.contentInset.top + 1
        let atBottom = cv.contentOffset.y >= maxOffset - 2
        if atBottom && (anchorBottom || !atTop) { return .bottom }
        if atTop { return .top }
        return .none
    }

    /// After any change of geometry: back to the held edge, else the offset clamped into the scrollable range (an
    /// offset left out of range showed the grid too low under the header until the next pinch re-clamped it).
    private func settle() {
        guard didInitialScroll, let cv = collectionView, !pinching, !transitioning else { return }
        switch hold {
        case .bottom: scrollToBottom()
        case .top: setOffset(-cv.contentInset.top)
        case .none:
            if !cv.isTracking && !cv.isDecelerating { setOffset(cv.contentOffset.y) }
        }
    }

    private func layoutFooter() {
        guard let cv = collectionView else { return }
        footer.isHidden = footer.text == nil || pinching || transitioning
        footer.frame = CGRect(x: 0, y: layout.collectionViewContentSize.height, width: cv.bounds.width, height: Self.footerHeight)
    }

    private func setFooter(_ new: [Int]) {
        let all = indexedPhotos
        let videos = new.count { all.indices.contains($0) && all[$0].isVideo }
        let text = new.isEmpty ? nil : PhotoCount.text(photos: new.count - videos, videos: videos)
        guard text != footer.text else { return }
        let had = footer.text != nil
        footer.text = text
        footer.accessibilityLabel = text
        if had != (text != nil) { applyInsets() }
        layoutFooter()
    }

    private func layoutEdges() {
        let b = view.bounds
        topEdge.frame = CGRect(x: 0, y: 0, width: b.width, height: insets.top)
        bottomEdge.frame = CGRect(x: 0, y: b.height - insets.bottom, width: b.width, height: insets.bottom)
    }

    private func reload(_ new: [Int]) {
        let cv = collectionView!
        var keep: (id: String, y: CGFloat)?
        if didInitialScroll, hold == .none { hold = edgeNow() }
        if didInitialScroll, !indices.isEmpty {
            let item = layout.nearestItem(at: CGPoint(x: 1, y: max(0, cv.contentOffset.y + cv.contentInset.top)))
            if indexedPhotos.indices.contains(indices[item]) {
                keep = (indexedPhotos[indices[item]].id, layout.frame(item).minY - cv.contentOffset.y)
            }
        }
        indices = new
        indexedPhotos = model?.photos ?? []
        positions = nil
        lastVisible = (-1, -1)
        cv.reloadData()
        layout.invalidateLayout()
        cv.layoutIfNeeded()
        setFooter(new)
        guard didInitialScroll else { return }
        if hold == .none, let keep, let photo = model?.byID[keep.id], let pos = position(of: photo) {
            setOffset(layout.frame(pos).minY - keep.y)
        } else {
            if hold == .none { hold = anchorBottom ? .bottom : .top }
            settle()
        }
        reportVisible()
    }

    private func refreshVisible() {
        guard let cv = collectionView else { return }
        for ip in cv.indexPathsForVisibleItems {
            if let cell = cv.cellForItem(at: ip) as? PhotoGridCell { configure(cell, ip.item) }
        }
    }

    private func position(of photo: Int) -> Int? {
        if positions == nil {
            positions = Dictionary(indices.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        }
        return positions?[photo]
    }

    private func processPendingJump() {
        guard let j = pendingJump, didInitialScroll else { return }
        pendingJump = nil
        if let pos = position(of: j) {
            setOffset(layout.frame(pos).minY - collectionView.contentInset.top)
            hold = edgeNow()
        }
    }

    // MARK: Offsets

    private var maxOffset: CGFloat {
        let cv = collectionView!
        return max(-cv.contentInset.top, layout.collectionViewContentSize.height - cv.bounds.height + cv.contentInset.bottom)
    }

    private func setOffset(_ y: CGFloat) {
        let cv = collectionView!
        cv.contentOffset = CGPoint(x: 0, y: min(max(y, -cv.contentInset.top), maxOffset))
    }

    private func scrollToBottom() { setOffset(maxOffset) }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { indices.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoGridCell.reuseID, for: indexPath)
        if let cell = cell as? PhotoGridCell { configure(cell, indexPath.item) }
        return cell
    }

    nonisolated(unsafe) private var editsObserver: NSObjectProtocol?

    deinit {
        if let editsObserver { NotificationCenter.default.removeObserver(editsObserver) }
    }

    private func reconfigureVisible() {
        guard let cv = collectionView else { return }
        for ip in cv.indexPathsForVisibleItems {
            if let cell = cv.cellForItem(at: ip) as? PhotoGridCell { configure(cell, ip.item) }
        }
    }

    private func configure(_ cell: PhotoGridCell, _ item: Int) {
        guard let model, indices.indices.contains(item), model.photos.indices.contains(indices[item]) else { return }
        let state = photoSignposter.beginInterval("grid.cell")
        let p = model.photos[indices[item]]
        cell.configure(entry: p, columns: layout.columns, favorite: favorites.contains(p.id), selecting: selecting,
                       selected: selection.contains(p.id), pixel: pixelBucket, thumbs: model.thumbs)
        // VoiceOver cannot pinch or swipe pages: the Library's grid offers Months and Collections as actions.
        var actions: [UIAccessibilityCustomAction] = []
        if UIAccessibility.isVoiceOverRunning {
            if config?.zoomOut != nil {
                actions.append(UIAccessibilityCustomAction(name: "Show Months") { [weak self] _ in
                    MainActor.assumeIsolated { self?.accessibilityZoomOut(item) ?? false }
                })
            }
            if config?.showCollections != nil {
                actions.append(UIAccessibilityCustomAction(name: PhotosPage.library.switchTitle) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.config?.showCollections?()
                        return self != nil
                    }
                })
            }
        }
        if !actions.isEmpty || cell.accessibilityCustomActions != nil {
            cell.accessibilityCustomActions = actions.isEmpty ? nil : actions
        }
        photoSignposter.endInterval("grid.cell", state)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let model else { return }
        let entries = indexPaths.compactMap { ip -> PhotoEntry? in
            guard indices.indices.contains(ip.item), model.photos.indices.contains(indices[ip.item]) else { return nil }
            return model.photos[indices[ip.item]]
        }
        model.thumbs.prefetch(entries, maxPixel: pixelBucket)
    }

    // MARK: Taps, context menu, viewer

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let model, indices.indices.contains(indexPath.item) else { return }
        if selecting {
            let id = model.photos[indices[indexPath.item]].id
            var s = selection
            if s.contains(id) { s.remove(id) } else { s.insert(id) }
            commitSelection(s)
        } else {
            openViewer(at: indexPath.item)
        }
    }

    private func commitSelection(_ s: Set<String>) {
        guard s != selection else { return }
        selection = s
        config?.$selection.wrappedValue = s
        refreshVisible()
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let ip = indexPaths.first, let model, indices.indices.contains(ip.item), !pinching else { return nil }
        let p = model.photos[indices[ip.item]]
        let favorite = favorites.contains(p.id)
        let thumbs = model.thumbs
        return UIContextMenuConfiguration(identifier: nil) { onMain {
            let vc = UIViewController()
            let iv = UIImageView(image: thumbs.cachedAny(p.id))
            iv.contentMode = .scaleAspectFill
            iv.clipsToBounds = true
            iv.backgroundColor = .secondarySystemFill
            vc.view = iv
            let aspect = max(0.3, min(3, CGFloat(p.aspect)))
            vc.preferredContentSize = CGSize(width: 320, height: 320 / aspect)
            Task { @MainActor in
                if let img = await thumbs.image(for: p) { iv.image = img }
            }
            return vc
        } } actionProvider: { [weak self] _ in onMain {
            UIMenu(children: [
                UIAction(title: favorite ? "Unfavorite" : "Favorite", image: UIImage(systemName: favorite ? "heart.slash" : "heart")) { _ in
                    onMain { _ = Task { await model.toggleFavorite(p.id) } }
                },
                UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    onMain { _ = Task { try? await model.perform(.share, ids: [p.id]) } }
                },
                UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { _ in
                    onMain {
                        guard let self else { return }
                        self.config?.$selecting.wrappedValue = true
                        var s = self.selection
                        s.insert(p.id)
                        self.commitSelection(s)
                    }
                },
            ])
        } }
    }

    private func openViewer(at item: Int) {
        guard let c = config, let model, presentedViewController == nil else { return }
        let signpost = photoSignposter.beginInterval("viewer.open")
        let list = indices
        let photo = model.photos[list[item]]
        model.viewerFocus = photo.id
        // The original starts loading now (disk cache or Drive); the viewer's page joins that load.
        model.originals.warmUp(photo)
        // The page shows the cell's own decode at once (upscaled) while the larger thumbnail and the original load.
        let context = PhotoViewerContext()
        context.aspect = CGFloat(photo.aspect)
        context.thumbnail = model.thumbs.cachedAny(photo.id)
        // Presented without a UIKit transition: the zoom from the cell and the pull-down back into it are the
        // controller's own, so the pull-down works from the first frame (see PhotoViewerController).
        let host = PhotoViewerController(context: context, startImage: model.thumbs.cachedAny(photo.id)) { [weak self] in
            self?.zoomSource()
        }
        host.openSignpost = signpost
        let viewer = PhotoViewer(photos: model.photos, indices: list, start: item, onRoute: { [weak host] route in
            let presenter = c.presenter
            host?.close { presenter?.route = route }
        }, close: { [weak host] in
            host?.close()
        }, context: context)
        host.setRoot(AnyView(viewer.environment(c.env)))
        host.onDismissed = { [weak model] in model?.viewerFocus = nil }
        present(host, animated: false)
    }

    /// The cell of the viewer's photo, scrolled into view first so the zoom lands on it.
    private func zoomSource() -> UIView? {
        guard let model, let id = model.viewerFocus, let photo = model.byID[id], let pos = position(of: photo) else { return nil }
        let cv = collectionView!
        let ip = IndexPath(item: pos, section: 0)
        let f = layout.frame(pos)
        let visible = CGRect(x: 0, y: cv.contentOffset.y + cv.contentInset.top, width: cv.bounds.width,
                             height: cv.bounds.height - cv.contentInset.top - cv.contentInset.bottom)
        if !visible.contains(CGPoint(x: f.midX, y: f.midY)) {
            setOffset(f.midY - cv.contentInset.top - visible.height / 2)
            hold = edgeNow()
            cv.layoutIfNeeded()
        }
        return cv.cellForItem(at: ip)
    }

    // MARK: Scrolling

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportVisible()
        warmAround(force: false)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { hold = .none }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { hold = edgeNow() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { hold = edgeNow() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { hold = edgeNow() }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { hold = edgeNow() }

    /// Keeps the thumbnails ahead decoded: the next screen at the cells' own size, two more screens ahead (and one
    /// behind) at the small size, which a cell shows at once, upscaled, while its sharp one decodes. Runs again every
    /// few rows or when the direction changes; a newer run cancels the older one.
    private func warmAround(force: Bool) {
        // Hidden behind Months or Years (the Library's container): nothing to warm, no originals to focus.
        guard let model, let cv = collectionView, !indices.isEmpty, layout.pinchScale == 1, !transitioning,
              !view.isHidden else { return }
        let y = cv.contentOffset.y
        let dir = y > lastOffsetY + 0.5 ? 1 : (y < lastOffsetY - 0.5 ? -1 : (lastWarm.dir == 0 ? (anchorBottom ? -1 : 1) : lastWarm.dir))
        lastOffsetY = y
        let cols = layout.columns
        let first = layout.nearestItem(at: CGPoint(x: 0, y: max(0, y + cv.contentInset.top)))
        guard force || dir != lastWarm.dir || abs(first - lastWarm.first) >= cols * 3 else { return }
        lastWarm = (first, dir)
        let rowsPerScreen = Int(ceil(max(1, cv.bounds.height) / (layout.side + PhotoGridLayout.spacing))) + 1
        let screen = rowsPerScreen * cols
        let count = indices.count
        let last = min(count - 1, first + screen - 1)
        func range(_ a: Int, _ b: Int) -> [Int] {
            let lo = max(0, min(a, b)), hi = min(count - 1, max(a, b))
            return lo <= hi ? Array(lo...hi) : []
        }
        let sharp: [Int], soft: [Int]
        if dir >= 0 {
            sharp = range(last + 1, last + screen)
            soft = range(last + screen + 1, last + 3 * screen) + range(first - 1, first - screen).reversed()
        } else {
            sharp = range(first - 1, first - screen).reversed()
            soft = range(first - screen - 1, first - 3 * screen).reversed() + range(last + 1, last + screen)
        }
        let photos = model.photos
        func entries(_ list: [Int]) -> [PhotoEntry] {
            list.compactMap { k in photos.indices.contains(indices[k]) ? photos[indices[k]] : nil }
        }
        model.thumbs.warm(sharp: entries(sharp), sharpPixel: pixelBucket, soft: entries(soft),
                          softPixel: PhotoThumbnails.buckets[0])
        model.originals.focus(entries(range(first, last) + sharp))
    }

    private func reportVisible() {
        guard let onVisible = config?.onVisible, !indices.isEmpty, layout.pinchScale == 1, let cv = collectionView else { return }
        let top = cv.contentOffset.y + cv.contentInset.top
        let bottom = cv.contentOffset.y + cv.bounds.height - cv.contentInset.bottom
        let first = layout.nearestItem(at: CGPoint(x: 0, y: max(0, top)))
        let last = layout.nearestItem(at: CGPoint(x: cv.bounds.width - 1, y: max(0, bottom)))
        guard first <= last, first != lastVisible.first || last != lastVisible.last else { return }
        lastVisible = (first, last)
        onVisible(Array(indices[first...last]))
    }

    // MARK: Zoom levels (the Library's container)

    private func accessibilityZoomOut(_ item: Int) -> Bool {
        guard let zoomOut = config?.zoomOut, let cv = collectionView, item < indices.count else { return false }
        let f = layout.frame(item)
        zoomOut(PhotoGridHandoff(position: item, contentY: f.midY, point: CGPoint(x: f.midX, y: f.midY - cv.contentOffset.y)))
        return true
    }

    /// The photo at a position of the list.
    func photo(at position: Int) -> Int? { indices.indices.contains(position) ? indices[position] : nil }

    /// The rows holding these photos (content coordinates), or nil when none is in the grid.
    func block(of photos: [Int]) -> (minY: CGFloat, height: CGFloat)? {
        var lo = Int.max, hi = Int.min
        for p in photos {
            guard let pos = position(of: p) else { continue }
            lo = min(lo, pos)
            hi = max(hi, pos)
        }
        guard lo <= hi else { return nil }
        let b = PhotoZoom.gridBlock(first: lo, last: hi, columns: layout.columns, side: Double(layout.side),
                                    spacing: Double(PhotoGridLayout.spacing))
        return (CGFloat(b.minY), CGFloat(b.height))
    }

    /// Scrolls so the point at `fraction` of a block sits at `screenY` (from the top of the view), clamped.
    func anchor(blockMinY: CGFloat, height: CGFloat, fraction: CGFloat, screenY: CGFloat) {
        guard let cv = collectionView else { return }
        cv.layoutIfNeeded()
        let y = PhotoZoom.anchoredOffset(blockMinY: Double(blockMinY), blockHeight: Double(height), fraction: Double(fraction),
                                         screenY: Double(screenY), minOffset: Double(-cv.contentInset.top),
                                         maxOffset: Double(maxOffset))
        setOffset(CGFloat(y))
        hold = edgeNow()
        cv.layoutIfNeeded()
        lastVisible = (-1, -1)
        reportVisible()
        warmAround(force: true)
    }

    /// Shows a column count at once (the grid is hidden behind another level); the stored count follows.
    func showColumns(_ columns: Int) {
        guard columns != layout.columns else { return }
        applyColumns(columns)
        config?.setColumns(columns)
    }

    /// Cells back to their size after a pinch handed over to another level (the grid is hidden by then).
    func resetPinch() {
        guard layout.pinchScale != 1 else { return }
        layout.pinchScale = 1
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
        refreshVisible()
    }

    // MARK: Gestures

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === dragPan {
            guard selecting, let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.2
        }
        if g === pinch { return !transitioning && !indices.isEmpty }
        return true
    }

    // Drag to select (sideways start), auto-scrolling near the top and bottom edges.

    @objc private func dragChanged(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            if g.state == .began { startAutoScroll() }
            extendDrag(to: g.location(in: collectionView))
        default:
            stopAutoScroll()
            drag = nil
        }
    }

    private func extendDrag(to p: CGPoint) {
        guard let model, let k = layout.item(at: p) else { return }
        if drag == nil {
            let id = model.photos[indices[k]].id
            drag = (k, !selection.contains(id), selection)
        }
        guard let d = drag else { return }
        var s = d.base
        for j in min(d.start, k)...max(d.start, k) {
            let id = model.photos[indices[j]].id
            if d.adding { s.insert(id) } else { s.remove(id) }
        }
        commitSelection(s)
    }

    private func startAutoScroll() {
        hold = .none
        guard link == nil else { return }
        lastTick = 0
        let l = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopAutoScroll() {
        if link != nil { hold = edgeNow() }
        link?.invalidate()
        link = nil
    }

    @objc private func autoScrollTick(_ l: CADisplayLink) {
        guard dragPan.state == .began || dragPan.state == .changed else {
            stopAutoScroll()
            return
        }
        let dt = lastTick == 0 ? l.duration : min(l.timestamp - lastTick, 0.05)
        lastTick = l.timestamp
        let cv = collectionView!
        let y = dragPan.location(in: cv).y - cv.contentOffset.y
        let top = cv.contentInset.top, bottom = cv.bounds.height - cv.contentInset.bottom
        let zone = min(Self.edgeZone, max(0, bottom - top) / 4)
        guard zone > 0 else { return }
        var v: CGFloat = 0
        if y < top + zone { v = -Self.edgeSpeed * min(1, (top + zone - y) / zone) }
        if y > bottom - zone { v = Self.edgeSpeed * min(1, (y - (bottom - zone)) / zone) }
        guard v != 0 else { return }
        let old = cv.contentOffset.y
        setOffset(old + v * CGFloat(dt))
        if abs(cv.contentOffset.y - old) > 0.01 { extendDrag(to: dragPan.location(in: cv)) }
    }

    // Pinch: scale under the fingers (rubber band past the next step), then commit one column change, animated.

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        let cv = collectionView!
        switch g.state {
        case .began:
            guard !transitioning, !indices.isEmpty else { return }
            pinching = true
            footer.isHidden = true
            pinchSignpost = photoSignposter.beginInterval("grid.pinch")
            pinchStart = g.location(in: cv)
            cv.isScrollEnabled = false
            // Header on screen (the grid's top edge is below the bar): the cells grow from the grid's top edge and the
            // offset stays, so the header never moves; else they scale about the fingers.
            pinchKeepsOffset = headerHeight > 0 && cv.contentOffset.y + insets.top < -0.5
            layout.pinchCenter = pinchKeepsOffset ? CGPoint(x: pinchStart.x, y: 0) : pinchStart
            layout.pinchScale = 1
        case .changed:
            guard pinching else { return }
            layout.pinchScale = rubberBand(g.scale)
            layout.invalidateLayout()
        default:
            guard pinching else { return }
            pinching = false
            cv.isScrollEnabled = true
            finishPinch(g.state == .ended ? g.scale : 1)
            layoutFooter()
            if let s = pinchSignpost { photoSignposter.endInterval("grid.pinch", s) }
            pinchSignpost = nil
        }
    }

    /// The Library's grid continues past its widest step into Months; a collection's grid stops there.
    private var zoomsPastLast: Bool { config?.zoomOut != nil }

    private func rubberBand(_ m: CGFloat) -> CGFloat {
        let b = PhotoZoom.liveBounds(of: .all(columns: layout.columns), steps: PhotoGridLayout.steps, cards: zoomsPastLast)
        return CGFloat(PhotoZoom.rubberBand(Double(m), lower: b.lower, upper: b.upper))
    }

    private func finishPinch(_ m: CGFloat) {
        let cv = collectionView!
        let cols = layout.columns
        let target = PhotoZoom.released(at: .all(columns: cols), scale: Double(m), steps: PhotoGridLayout.steps,
                                        cards: zoomsPastLast)
        let next: Int
        switch target {
        case .all(let n)?:
            next = n
        case .some:
            // Past the widest step: Months takes over from the cells as they are (still scaled under the fingers).
            let item = layout.nearestItem(at: pinchStart)
            let point = CGPoint(x: pinchStart.x, y: pinchStart.y - cv.contentOffset.y)
            config?.zoomOut?(PhotoGridHandoff(position: item, contentY: pinchStart.y, point: point))
            return
        case nil:
            let l = layout
            UIView.animate(springDuration: 0.35, bounce: 0) {
                l.pinchScale = 1
                l.invalidateLayout()
                cv.layoutIfNeeded()
            }
            return
        }
        let new = PhotoGridLayout(columns: next)
        if pinchKeepsOffset {
            // The header stays exactly in place: same offset, only the columns change.
            new.keepOffset = cv.contentOffset.y
        } else {
            // The photo under the fingers keeps its screen position: same point inside it, same y on screen.
            let item = layout.nearestItem(at: pinchStart)
            let f = layout.frame(item)
            let fraction = min(1, max(0, (pinchStart.y - f.minY) / f.height))
            new.anchor = PhotoGridLayout.Anchor(item: item, fraction: fraction, screenY: pinchStart.y - cv.contentOffset.y)
        }
        transitioning = true
        layout = new
        cv.setCollectionViewLayout(new, animated: true) { [weak self] _ in
            new.anchor = nil
            new.keepOffset = nil
            guard let self else { return }
            self.transitioning = false
            self.layoutFooter()
            self.hold = self.edgeNow()
            self.refreshVisible()
            self.lastVisible = (-1, -1)
            self.reportVisible()
            self.warmAround(force: true)
        }
        config?.setColumns(next)
    }
}
