import SwiftUI
import UIKit
import NowfrogCore

// The Library zooms like Photos: pinching out walks All 3 → 5 → 7 → 9 columns → Months → Years, one level per pinch,
// and pinching in walks back. Column steps are the grid's own animated relayout (PhotoCollectionGrid); a change of
// level crossfades the two levels while both keep scaling about the pinch point, and the new level opens with the
// same content under the fingers (the month of the photo under them, the year of that month, and back). All three
// levels are UIKit and stay alive, so a change of level never rebuilds or re-scrolls a page.

// MARK: - SwiftUI

/// The Library page: All, Months and Years, switched by pinching (and by tapping a year or a month).
struct PhotoLibraryZoomView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(PhotoPresenter.self) private var presenter: PhotoPresenter?
    @Binding var level: PhotosView.Zoom
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    /// The bars' insets: the pages run edge to edge behind them (their pager has no safe area to read).
    let insets: EdgeInsets
    /// VoiceOver: the swipe to the page beside, as an action.
    let showCollections: () -> Void
    var onVisible: ([Int]) -> Void

    @AppStorage("photos.columns") private var storedColumns = 5

    private var columns: Int { PhotoZoom.snap(columns: storedColumns, steps: PhotoGridLayout.steps) }

    var body: some View {
        let model = env.photos
        let favorites = model.favoriteIDs
        let grid = PhotoCollectionGrid(env: env, presenter: presenter, indices: model.libraryOrder, columns: columns,
                                       setColumns: { storedColumns = $0 }, selecting: $selecting,
                                       selection: $selection, anchorBottom: true, jump: .constant(nil),
                                       scrollToken: 0, onVisible: onVisible, header: nil,
                                       insets: insets, favorites: favorites, showCollections: showCollections)
        PhotoLibraryCanvas(grid: grid, level: level, setLevel: { level = $0 }, years: model.yearCards)
            .sensoryFeedback(.selection, trigger: columns)
            .sensoryFeedback(.selection, trigger: level)
            .sensoryFeedback(.selection, trigger: selection.count)
    }
}

struct PhotoLibraryCanvas: UIViewControllerRepresentable {
    let grid: PhotoCollectionGrid
    let level: PhotosView.Zoom
    let setLevel: (PhotosView.Zoom) -> Void
    let years: [PhotoYearCard]

    func makeUIViewController(context: Context) -> PhotoLibraryController {
        let c = PhotoLibraryController(level: level, grid: grid)
        c.update(self)
        return c
    }

    func updateUIViewController(_ controller: PhotoLibraryController, context: Context) {
        controller.update(self)
    }
}

// MARK: - Container

final class PhotoLibraryController: UIViewController {
    private let grid: PhotoGridController
    private let months = PhotoCardsController(mode: .months)
    private let yearsPage = PhotoCardsController(mode: .years)
    private var level: PhotosView.Zoom
    private var config: PhotoLibraryCanvas?
    private var animating = false
    /// The horizontal scroll view the Library and Collections are pages of.
    private weak var pager: UIScrollView?

    init(level: PhotosView.Zoom, grid config: PhotoCollectionGrid) {
        self.level = level
        grid = PhotoGridController(columns: config.columns, anchorBottom: true)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var model: PhotosModel? { config?.grid.env.photos }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        for child in [grid, months, yearsPage] as [UIViewController] {
            addChild(child)
            child.view.frame = view.bounds
            child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(child.view)
            child.didMove(toParent: self)
        }
        months.onTap = { [weak self] row, point in self?.tapped(row, at: point, from: .months) }
        yearsPage.onTap = { [weak self] row, point in self?.tapped(row, at: point, from: .years) }
        months.onZoom = { [weak self] out, point, contentY in self?.cardsZoomed(.months, out: out, point: point, contentY: contentY) }
        yearsPage.onZoom = { [weak self] out, point, contentY in self?.cardsZoomed(.years, out: out, point: point, contentY: contentY) }
        showOnly(level)
    }

    func update(_ c: PhotoLibraryCanvas) {
        config = c
        loadViewIfNeeded()
        var g = c.grid
        // No dated photos (the No Date filter): no Months to zoom out to, the grid stops at its widest step.
        g.zoomOut = c.years.isEmpty ? nil : { [weak self] h in self?.gridZoomedOut(h) }
        grid.update(g)
        let insets = UIEdgeInsets(top: c.grid.insets.top, left: 0, bottom: c.grid.insets.bottom, right: 0)
        months.onShowCollections = c.grid.showCollections
        yearsPage.onShowCollections = c.grid.showCollections
        months.update(years: c.years, env: c.grid.env, insets: insets)
        yearsPage.update(years: c.years, env: c.grid.env, insets: insets)
        if c.level != level, !animating {
            level = c.level
            showOnly(level)
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        tunePager()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // In case SwiftUI had not put the page inside its scroll view yet when it appeared.
        if pager == nil { tunePager() }
    }

    /// SwiftUI's paging scroll view around this page, as far as SwiftUI has no say in it:
    /// - one finger only, so two fingers are always the pinch (All, Months, Years) and never turn the page;
    /// - a tap on the status bar is for the page, not for it;
    /// - iOS 26's swipe back from anywhere in the content waits for it, so swiping back from Collections goes to the
    ///   Library and never leaves Photos. The swipe from the screen's edge is a separate gesture and still goes back.
    private func tunePager() {
        var v = view.superview
        while let s = v, !(s is UIScrollView) { v = s.superview }
        guard let scroll = v as? UIScrollView, scroll !== pager else { return }
        pager = scroll
        scroll.panGestureRecognizer.maximumNumberOfTouches = 1
        scroll.scrollsToTop = false
        navigationController?.interactiveContentPopGestureRecognizer?.require(toFail: scroll.panGestureRecognizer)
    }

    private func controller(for z: PhotosView.Zoom) -> UIViewController {
        switch z {
        case .all: return grid
        case .months: return months
        case .years: return yearsPage
        }
    }

    private func showOnly(_ z: PhotosView.Zoom) {
        let pages: [(PhotosView.Zoom, UIViewController)] = [(.all, grid), (.months, months), (.years, yearsPage)]
        for (zz, c) in pages {
            c.view.isHidden = zz != z
            c.view.alpha = 1
            c.view.transform = .identity
            (c as? PhotoCardsController)?.active = zz == z
        }
        grid.resetPinch()
    }

    // MARK: Handoffs

    /// The grid was pinched out past 9 columns: Months, with the month of the photo under the fingers there.
    private func gridZoomedOut(_ h: PhotoGridHandoff) {
        guard let model, !animating, !model.monthCards.isEmpty else {
            grid.resetPinch()
            return
        }
        let card = month(forPosition: h.position, model: model)
        var fraction: CGFloat = 0.5
        if let b = grid.block(of: card.indices) {
            fraction = CGFloat(PhotoZoom.fraction(at: Double(h.contentY), blockMinY: Double(b.minY), blockHeight: Double(b.height)))
        }
        transition(to: .months, at: h.point, zoomingIn: false) {
            self.months.anchor(month: card.id, fraction: fraction, screenY: h.point.y)
        }
    }

    /// The month of the photo at a grid position; an undated photo (no card) takes the nearest end of the months.
    private func month(forPosition position: Int, model: PhotosModel) -> PhotoMonthCard {
        let cards = model.monthCards
        if let photo = grid.photo(at: position), model.photos.indices.contains(photo),
           let y = model.photos[photo].year, let m = model.photos[photo].month,
           let card = cards.first(where: { $0.year == y && $0.month == m }) {
            return card
        }
        return position >= model.libraryOrder.count / 2 ? cards[cards.count - 1] : cards[0]
    }

    /// A pinch on Months or Years passed the threshold.
    private func cardsZoomed(_ from: PhotosView.Zoom, out: Bool, point: CGPoint, contentY: CGFloat) {
        let page = from == .months ? months : yearsPage
        guard !animating else { return page.springBack() }
        switch (from, out) {
        case (.months, true):
            // Months → Years: the year of the month under the fingers, at the same place inside its year.
            guard let hit = page.hit(contentY: contentY) else { return page.springBack() }
            let year = hit.year
            let f = page.yearBlock(year).map {
                CGFloat(PhotoZoom.fraction(at: Double(contentY), blockMinY: Double($0.minY), blockHeight: Double($0.height)))
            } ?? 0.5
            transition(to: .years, at: point, zoomingIn: false) {
                self.yearsPage.anchor(year: year, fraction: f, screenY: point.y)
            }
        case (.years, false):
            // Years → Months: the year's titles and months where its card was.
            guard let hit = page.hit(contentY: contentY) else { return page.springBack() }
            transition(to: .months, at: point, zoomingIn: true) {
                self.months.anchorYear(hit.year, fraction: hit.fraction, screenY: point.y)
            }
        case (.months, false):
            // Months → All at the widest grid: the month's photos where its card was.
            guard let hit = page.hit(contentY: contentY), let card = hit.month ?? page.firstMonth(of: hit.year) else {
                return page.springBack()
            }
            let fraction = hit.month == nil ? 0 : hit.fraction
            let widest = PhotoGridLayout.steps.last ?? 9
            transition(to: .all, at: point, zoomingIn: true) {
                self.grid.showColumns(widest)
                if let b = self.grid.block(of: card.indices) {
                    self.grid.anchor(blockMinY: b.minY, height: b.height, fraction: fraction, screenY: point.y)
                }
            }
        default:
            page.springBack()
        }
    }

    /// A year opens its months (from the year's title); a month opens All at its first photo.
    private func tapped(_ row: PhotoCardsController.Row, at point: CGPoint, from: PhotosView.Zoom) {
        guard !animating else { return }
        let top = config?.grid.insets.top ?? 0
        switch row {
        case .year(let y):
            transition(to: .months, at: point, zoomingIn: true) {
                self.months.anchorYear(y.year, fraction: 0, screenY: top, wholeBlock: false)
            }
        case .month(let m):
            transition(to: .all, at: point, zoomingIn: true) {
                if let b = self.grid.block(of: m.indices) {
                    self.grid.anchor(blockMinY: b.minY, height: b.height, fraction: 0, screenY: top)
                }
            }
        case .header(let year):
            if from == .months, let m = months.firstMonth(of: year) { tapped(.month(m), at: point, from: from) }
        }
    }

    // MARK: Transition

    /// Crossfades to another level while both scale about `point`: zooming in, the old level grows away and the new
    /// one grows into place; zooming out, both shrink. The old level starts from wherever the pinch left it.
    private func transition(to new: PhotosView.Zoom, at point: CGPoint, zoomingIn: Bool, position: () -> Void) {
        let from = controller(for: level)
        let to = controller(for: new)
        guard from !== to else { return }
        animating = true
        level = new
        config?.setLevel(new)

        to.view.transform = .identity
        to.view.alpha = 0
        to.view.isHidden = false
        (to as? PhotoCardsController)?.active = true
        to.view.layoutIfNeeded()
        position()
        to.view.layoutIfNeeded()
        view.bringSubviewToFront(to.view)

        let reduce = UIAccessibility.isReduceMotionEnabled
        let bounds = view.bounds
        let k: CGFloat = zoomingIn ? 1.25 : 0.8
        let current = from.view.transform.a
        if !reduce { to.view.transform = Self.scale(about: point, 1 / k, in: bounds) }
        view.isUserInteractionEnabled = false
        // The two pages never show at half strength together (two card lists at different sizes read as cards
        // sliding over each other): the old page is mostly gone before the new one comes up.
        UIView.animate(withDuration: reduce ? 0.2 : 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            from.view.alpha = 0
        }
        UIView.animate(withDuration: reduce ? 0.2 : 0.26, delay: reduce ? 0 : 0.1, options: [.curveEaseOut]) {
            to.view.alpha = 1
        }
        UIView.animate(springDuration: 0.42, bounce: 0, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction]) {
            to.view.transform = .identity
            if !reduce { from.view.transform = Self.scale(about: point, current * k, in: bounds) }
        } completion: { [weak self] _ in
            guard let self else { return }
            if let page = from as? PhotoCardsController, from !== self.controller(for: self.level) { page.active = false }
            self.view.isUserInteractionEnabled = true
            self.animating = false
            // Every page back to identity and full alpha, only the current one shown (and the grid's cells unscaled).
            self.showOnly(self.level)
        }
    }

    /// A transform that scales a view about a point of its bounds (the point stays where it is).
    static func scale(about p: CGPoint, _ s: CGFloat, in bounds: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: (p.x - bounds.midX) * (1 - s), y: (p.y - bounds.midY) * (1 - s)).scaledBy(x: s, y: s)
    }
}

// MARK: - Months and Years

/// Months (a year title, then a card per month) or Years (a card per year), oldest at the top and opening at the
/// newest, like the grid. Cards are the SwiftUI `PhotoKeyCard` in reused cells; the stack is arithmetic
/// (`PhotoCardStack`), so any month or year has a known frame before it is ever drawn.
final class PhotoCardsController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UIGestureRecognizerDelegate {
    enum Mode { case months, years }

    enum Row: Hashable {
        case header(Int)
        case month(PhotoMonthCard)
        case year(PhotoYearCard)

        var year: Int {
            switch self {
            case .header(let y): return y
            case .month(let m): return m.year
            case .year(let y): return y.year
            }
        }
    }

    /// A row under a point: the row, its year, its month (Months cards), and where the point falls inside it.
    struct Hit {
        let row: Int
        let year: Int
        let month: PhotoMonthCard?
        let fraction: CGFloat
    }

    let mode: Mode
    /// Only the level on screen has cells: a hidden Years page would otherwise fetch its key photos' originals. Its
    /// frames are arithmetic, so a hidden page can still be positioned before it shows.
    var active = false {
        didSet {
            guard active != oldValue, isViewLoaded else { return }
            collectionView.reloadData()
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
        }
    }
    var onTap: ((Row, CGPoint) -> Void)?
    /// A pinch passed the threshold: out (true) or in, the pinch point (view coordinates) and its content y.
    var onZoom: ((Bool, CGPoint, CGFloat) -> Void)?

    /// VoiceOver's way to the page beside (the swipe between Library and Collections).
    var onShowCollections: (() -> Void)?

    private var env: AppEnvironment?
    private var years: [PhotoYearCard] = []
    private var rows: [Row] = []
    private var layout = PhotoCardsLayout()
    private var collectionView: UICollectionView!
    private var insets = UIEdgeInsets.zero
    private var holdBottom = true
    private var lastBounds: CGSize = .zero
    private let topEdge = UIView()
    private let bottomEdge = UIView()
    private var pinch: UIPinchGestureRecognizer!
    private var pinchStart: CGPoint = .zero

    static let header: CGFloat = 50
    static let monthHeight: CGFloat = 190
    static let yearHeight: CGFloat = 250

    init(mode: Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let cv = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cv.backgroundColor = .clear
        cv.contentInsetAdjustmentBehavior = .never
        cv.alwaysBounceVertical = true
        cv.register(PhotoCardCell.self, forCellWithReuseIdentifier: PhotoCardCell.reuseID)
        cv.dataSource = self
        cv.delegate = self
        cv.topEdgeEffect.style = .soft
        cv.bottomEdgeEffect.style = .soft
        view.addSubview(cv)
        collectionView = cv
        for (v, edge) in [(topEdge, UIRectEdge.top), (bottomEdge, UIRectEdge.bottom)] {
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            let i = UIScrollEdgeElementContainerInteraction()
            i.scrollView = cv
            i.edge = edge
            v.addInteraction(i)
            view.addSubview(v)
        }
        pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchChanged(_:)))
        pinch.delegate = self
        cv.addGestureRecognizer(pinch)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutEdges()
        let b = view.bounds
        if b.size != lastBounds, b.width > 0, b.height > 0 {
            lastBounds = b.size
            collectionView.layoutIfNeeded()
            settle()
        }
    }

    private func layoutEdges() {
        let b = view.bounds
        topEdge.frame = CGRect(x: 0, y: 0, width: b.width, height: insets.top)
        bottomEdge.frame = CGRect(x: 0, y: b.height - insets.bottom, width: b.width, height: insets.bottom)
    }

    func update(years new: [PhotoYearCard], env: AppEnvironment, insets newInsets: UIEdgeInsets) {
        self.env = env
        loadViewIfNeeded()
        if newInsets != insets {
            insets = newInsets
            collectionView.contentInset = insets
            collectionView.contentInset.bottom += PhotoGridController.bottomGap
            collectionView.verticalScrollIndicatorInsets = insets
            layoutEdges()
            settle()
        }
        guard new != years else { return }
        // Keep the row at the top of the screen where it is (or the bottom, when holding it).
        var keep: (row: Row, y: CGFloat)?
        if !holdBottom, let r = layout.stack.row(at: Double(collectionView.contentOffset.y + insets.top)), rows.indices.contains(r) {
            keep = (rows[r], CGFloat(layout.stack.minY(r)) - collectionView.contentOffset.y)
        }
        years = new
        rows = Self.rows(new, mode)
        layout.stack = Self.stack(rows, mode)
        collectionView.reloadData()
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
        if let keep, let r = index(matching: keep.row) {
            setOffset(CGFloat(layout.stack.minY(r)) - keep.y)
        } else {
            settle()
        }
    }

    private static func rows(_ years: [PhotoYearCard], _ mode: Mode) -> [Row] {
        switch mode {
        case .years: return years.map { .year($0) }
        case .months: return years.flatMap { y in [Row.header(y.year)] + y.months.map { .month($0) } }
        }
    }

    private static func stack(_ rows: [Row], _ mode: Mode) -> PhotoCardStack {
        let heights = rows.map { r -> Double in
            switch r {
            case .header: return Double(header)
            case .month: return Double(monthHeight)
            case .year: return Double(yearHeight)
            }
        }
        return mode == .years ? PhotoCardStack(heights: heights, spacing: 14, top: 12, bottom: 12)
            : PhotoCardStack(heights: heights, spacing: 12, top: 0, bottom: 12)
    }

    private func index(matching row: Row) -> Int? {
        switch row {
        case .header(let y): return rows.firstIndex { if case .header(let yy) = $0 { return yy == y }; return false }
        case .month(let m): return rows.firstIndex { if case .month(let mm) = $0 { return mm.id == m.id }; return false }
        case .year(let y): return rows.firstIndex { if case .year(let yy) = $0 { return yy.year == y.year }; return false }
        }
    }

    // MARK: Offsets

    private var maxOffset: CGFloat {
        let cv = collectionView!
        return max(-insets.top, CGFloat(layout.stack.contentHeight) - cv.bounds.height + insets.bottom + PhotoGridController.bottomGap)
    }

    private func setOffset(_ y: CGFloat) {
        collectionView.contentOffset = CGPoint(x: 0, y: min(max(y, -insets.top), maxOffset))
    }

    private func settle() {
        guard let cv = collectionView, cv.bounds.height > 0, !cv.isTracking, !cv.isDecelerating else { return }
        setOffset(holdBottom ? maxOffset : cv.contentOffset.y)
    }

    private func updateHold() {
        holdBottom = collectionView.contentOffset.y >= maxOffset - 2
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { holdBottom = false }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { updateHold() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { updateHold() }

    // MARK: Anchors

    /// The row under a content y and where it falls inside that row.
    func hit(contentY: CGFloat) -> Hit? {
        guard let r = layout.stack.row(at: Double(contentY)), rows.indices.contains(r) else { return nil }
        let f = PhotoZoom.fraction(at: Double(contentY), blockMinY: layout.stack.minY(r), blockHeight: layout.stack.heights[r])
        var month: PhotoMonthCard?
        if case .month(let m) = rows[r] { month = m }
        return Hit(row: r, year: rows[r].year, month: month, fraction: CGFloat(f))
    }

    /// A year's block: Years, its card; Months, from its title to its last month.
    func yearBlock(_ year: Int) -> (minY: CGFloat, height: CGFloat)? {
        guard let first = rows.firstIndex(where: { $0.year == year }),
              let last = rows.lastIndex(where: { $0.year == year }) else { return nil }
        let a = layout.stack.minY(first), b = layout.stack.maxY(last)
        return (CGFloat(a), CGFloat(b - a))
    }

    func firstMonth(of year: Int) -> PhotoMonthCard? {
        years.first { $0.year == year }?.months.first
    }

    private func anchor(_ block: (minY: CGFloat, height: CGFloat), fraction: CGFloat, screenY: CGFloat) {
        collectionView.layoutIfNeeded()
        let y = PhotoZoom.anchoredOffset(blockMinY: Double(block.minY), blockHeight: Double(block.height),
                                         fraction: Double(fraction), screenY: Double(screenY),
                                         minOffset: Double(-insets.top), maxOffset: Double(maxOffset))
        setOffset(CGFloat(y))
        updateHold()
        collectionView.layoutIfNeeded()
    }

    /// Months: a month's card with the point at `fraction` of it at `screenY`.
    func anchor(month id: String, fraction: CGFloat, screenY: CGFloat) {
        guard let r = rows.firstIndex(where: { if case .month(let m) = $0 { return m.id == id }; return false }) else { return }
        anchor((CGFloat(layout.stack.minY(r)), CGFloat(layout.stack.heights[r])), fraction: fraction, screenY: screenY)
    }

    /// Years: a year's card with the point at `fraction` of it at `screenY`.
    func anchor(year: Int, fraction: CGFloat, screenY: CGFloat) {
        guard let b = yearBlock(year) else { return }
        anchor(b, fraction: fraction, screenY: screenY)
    }

    /// Months: a year's whole block (title to last month) with the point at `fraction` of it at `screenY`; or just its
    /// title row at `screenY` (`wholeBlock` false).
    func anchorYear(_ year: Int, fraction: CGFloat, screenY: CGFloat, wholeBlock: Bool = true) {
        guard let b = yearBlock(year) else { return }
        anchor(wholeBlock ? b : (b.minY, 0), fraction: fraction, screenY: screenY)
    }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        active ? rows.count : 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoCardCell.reuseID, for: indexPath)
        guard let cell = cell as? PhotoCardCell, let env, rows.indices.contains(indexPath.item) else { return cell }
        let photos = env.photos.photos
        switch rows[indexPath.item] {
        case .header(let y):
            cell.contentConfiguration = UIHostingConfiguration {
                Text(String(y))
                    .font(.title.weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .ignoresSafeArea()
            }.margins(.all, 0)
            cell.pressable = false
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = String(y)
            cell.accessibilityTraits = [.header, .button]
            cell.accessibilityCustomActions = [showYears(item: indexPath.item)] + showCollections()
        case .month(let m):
            guard photos.indices.contains(m.key) else { cell.contentConfiguration = nil; break }
            let entry = photos[m.key]
            cell.contentConfiguration = UIHostingConfiguration {
                PhotoKeyCard(entry: entry, title: m.monthName, subtitle: m.places.joined(separator: ", "),
                             height: nil, sharp: false, titleFont: .title2.weight(.bold), count: m.count)
                    .environment(env)
                    .ignoresSafeArea()
            }.margins(.all, 0)
            cell.pressable = true
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = "\(m.title), \(m.count) items"
            cell.accessibilityTraits = .button
            cell.accessibilityCustomActions = [showYears(item: indexPath.item)] + showCollections()
        case .year(let y):
            guard photos.indices.contains(y.key) else { cell.contentConfiguration = nil; break }
            let entry = photos[y.key]
            cell.contentConfiguration = UIHostingConfiguration {
                PhotoKeyCard(entry: entry, title: String(y.year), subtitle: y.places.joined(separator: ", "),
                             height: nil, sharp: true, titleFont: .system(.largeTitle, weight: .bold))
                    .environment(env)
                    .ignoresSafeArea()
            }.margins(.all, 0)
            cell.pressable = true
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = "\(y.year), \(y.count) items"
            cell.accessibilityTraits = .button
            cell.accessibilityCustomActions = showCollections()
        }
        return cell
    }

    /// VoiceOver cannot pinch: Months cards offer Years as an action (a tap goes in, to All).
    private func showYears(item: Int) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: "Show Years") { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let onZoom = self.onZoom, item < self.layout.stack.count else { return false }
                let y = CGFloat(self.layout.stack.minY(item) + self.layout.stack.heights[item] / 2)
                onZoom(true, CGPoint(x: self.view.bounds.midX, y: y - self.collectionView.contentOffset.y), y)
                return true
            }
        }
    }

    private func showCollections() -> [UIAccessibilityCustomAction] {
        guard onShowCollections != nil else { return [] }
        return [UIAccessibilityCustomAction(name: PhotosPage.library.switchTitle) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onShowCollections?()
                return self != nil
            }
        }]
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard rows.indices.contains(indexPath.item), let cell = collectionView.cellForItem(at: indexPath) else { return }
        onTap?(rows[indexPath.item], collectionView.convert(cell.center, to: view))
    }

    // MARK: Pinch

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { active && !rows.isEmpty }

    private var zoomLevel: PhotoZoomLevel { mode == .months ? .months : .years }

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        let cv = collectionView!
        switch g.state {
        case .began:
            // Stop a fling first: the page scales about this point, and content still gliding under the fingers
            // would slide the cards against the pinch.
            cv.setContentOffset(cv.contentOffset, animated: false)
            pinchStart = g.location(in: view)
            cv.isScrollEnabled = false
        case .changed:
            let b = PhotoZoom.liveBounds(of: zoomLevel)
            let s = CGFloat(PhotoZoom.rubberBand(Double(g.scale), lower: b.lower, upper: b.upper))
            view.transform = PhotoLibraryController.scale(about: pinchStart, s, in: view.bounds)
        default:
            cv.isScrollEnabled = true
            let target = g.state == .ended ? PhotoZoom.released(at: zoomLevel, scale: Double(g.scale)) : nil
            if target != nil, let onZoom {
                onZoom(g.scale < 1, pinchStart, pinchStart.y + cv.contentOffset.y)
            } else {
                springBack()
            }
        }
    }

    func springBack() {
        UIView.animate(springDuration: 0.35, bounce: 0) { self.view.transform = .identity }
    }
}

/// Square-free vertical layout of the cards: full width less 14 pt each side, frames from the stack.
final class PhotoCardsLayout: UICollectionViewLayout {
    var stack = PhotoCardStack(heights: [], spacing: 12, top: 0, bottom: 12)
    static let side: CGFloat = 14
    private var width: CGFloat = 0
    /// Cells exist only while the page is active; the content size is the stack's either way.
    private var count = 0

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        width = cv.bounds.width
        count = cv.numberOfSections > 0 ? min(stack.count, cv.numberOfItems(inSection: 0)) : 0
    }

    override var collectionViewContentSize: CGSize { CGSize(width: width, height: CGFloat(stack.contentHeight)) }

    private func attributes(_ i: Int) -> UICollectionViewLayoutAttributes {
        let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
        a.frame = CGRect(x: Self.side, y: CGFloat(stack.minY(i)), width: max(1, width - 2 * Self.side),
                         height: CGFloat(stack.heights[i]))
        return a
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard width > 0, count > 0, let r = stack.rows(from: Double(rect.minY), to: Double(rect.maxY)) else { return [] }
        return r.filter { $0 < count }.map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { newBounds.width != width }
}

/// A card or a year title; cards sink a little while pressed. Nothing draws outside the cell's frame: a card can
/// never cover its neighbours, whatever its hosted content does.
final class PhotoCardCell: UICollectionViewCell {
    static let reuseID = "PhotoCardCell"
    var pressable = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        contentView.clipsToBounds = true
        // The cards go under the bars (edge to edge): no safe area or layout margins may push their content around.
        insetsLayoutMarginsFromSafeArea = false
        contentView.insetsLayoutMarginsFromSafeArea = false
        preservesSuperviewLayoutMargins = false
        contentView.preservesSuperviewLayoutMargins = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet {
            guard pressable, isHighlighted != oldValue else { return }
            let down = isHighlighted
            UIView.animate(springDuration: 0.25, bounce: 0) {
                self.contentView.transform = down ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAllAnimations()
        contentView.transform = .identity
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        // A reused cell never keeps a pressed scale from its previous row.
        if !isHighlighted { contentView.transform = .identity }
    }

    /// No self-sizing: the stack's height is the size.
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        attributes
    }
}
