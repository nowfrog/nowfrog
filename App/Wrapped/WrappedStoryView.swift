import SwiftUI
import UIKit
import NowfrogCore

/// The stories of one saved Wrapped: progress bars on top, tap right/left for the next/previous page, hold to pause,
/// swipe between pages (the cube), pull down to close, each page over its painting. The timing is Spotifrog's story
/// machine (`Stories`, 6 s a page); the music its Wrapped previews (the year's most played tracks that are
/// downloaded, silent otherwise).
///
/// Observed in pieces so the 100 ms tick redraws only the progress bars: `index` and `paused` change rarely, the
/// elapsed time (`elapsedMs`, `elapsedAt`, `running`) is read by the bars alone, which draw it continuously.
@MainActor @Observable
final class WrappedStorySession {
    let snapshot: WrappedSnapshot
    let theme: any WrappedTheme
    @ObservationIgnored private var story = Stories.initialStory()
    private(set) var index = 0
    private(set) var storyPaused = false
    /// The page's elapsed time at `elapsedAt`; while `running` the bars carry it on with the clock.
    private(set) var elapsedMs = 0.0
    private(set) var elapsedAt = Date()
    private(set) var running = false
    /// Paused by the background or an interruption: the first tap only resumes.
    private(set) var suspended = false
    private(set) var closing = false
    /// The queue was held (or the hold timed out): music may start.
    private(set) var begun = false

    private let music: MusicService?
    private let tracks: [Track]
    @ObservationIgnored private var madePreviews: WrappedPreviews?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var press: (at: ContinuousClock.Instant, left: Bool)?
    @ObservationIgnored private var appActive = true
    @ObservationIgnored private var screenReader = false
    @ObservationIgnored private var started = false

    static let tick: Duration = .milliseconds(100)
    static let maxTickMs = 250.0
    /// Pages in a row on the same track.
    static let pagesPerTrack = 3

    init(snapshot: WrappedSnapshot, music: MusicService?) {
        self.snapshot = snapshot
        theme = WrappedThemes.theme(for: snapshot)
        self.music = music
        tracks = WrappedModel.playable(snapshot.data.music?.soundtrack ?? [], music: music)
    }

    var pages: [WrappedPage] { snapshot.pages }
    /// The story machine counts cards; every page is a plain timed card.
    private var cards: [WrappedCardKind] { Array(repeating: .intro, count: pages.count) }
    var page: WrappedPage { page(at: index) }
    func page(at i: Int) -> WrappedPage { pages.indices.contains(i) ? pages[i] : .opening }
    var isPaused: Bool { storyPaused || suspended }

    /// The current page's progress at `date`, 0...1, continuous between ticks.
    func progress(at date: Date) -> Double {
        let ahead = running ? min(Self.maxTickMs, max(0, date.timeIntervalSince(elapsedAt) * 1000)) : 0
        return min(1, max(0, (elapsedMs + ahead) / Stories.cardMs))
    }

    /// The music under the page: the music page plays the top track, the others go through the soundtrack.
    var musicTrack: Track? {
        guard !tracks.isEmpty else { return nil }
        if page == .music { return tracks[0] }
        return tracks[(index / Self.pagesPerTrack) % tracks.count]
    }

    var musicActive: Bool { begun && !closing && !suspended }

    /// Only built with something to play: a silent Wrapped never pauses what was playing.
    var previews: WrappedPreviews? {
        guard let music, !tracks.isEmpty else { return nil }
        if let p = madePreviews { return p }
        let p = WrappedPreviews(music: music)
        madePreviews = p
        return p
    }

    private var ticking: Bool {
        !closing && appActive && !suspended && !story.paused && !screenReader && !pages.isEmpty
            && !Stories.isFinished(story, cards: cards)
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        if let previews {
            previews.onInterruption = { [weak self] began in
                if began { self?.suspend() }
            }
            Task { [weak self] in
                await previews.begin()
                self?.begun = true
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.begun = true
            }
        }
        updateTicking()
    }

    func stop() {
        closing = true
        updateTicking()
        if let p = madePreviews { Task { await p.end() } }
    }

    func setScene(_ phase: ScenePhase) {
        appActive = phase == .active
        if phase == .background {
            if let p = madePreviews { Task { await p.stop() } }
            suspend()
        }
        updateTicking()
    }

    func setScreenReader(_ on: Bool) {
        screenReader = on
        updateTicking()
    }

    private func suspend() {
        suspended = true
        dispatch(.pause)
    }

    // MARK: Story

    private func dispatch(_ action: StoryAction) {
        story = Stories.storyReducer(story, action, cards: cards)
        let i = min(story.index, max(0, pages.count - 1))
        if i != index { index = i }
        if story.paused != storyPaused { storyPaused = story.paused }
        elapsedMs = story.elapsedMs
        elapsedAt = Date()
        updateTicking()
    }

    private func updateTicking() {
        if !ticking {
            tickTask?.cancel()
            tickTask = nil
            if running { running = false }
            return
        }
        guard tickTask == nil else { return }
        elapsedAt = Date()
        running = true
        tickTask = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard !Task.isCancelled, let self else { return }
                let now = ContinuousClock.now
                let dt = min(Self.maxTickMs, Self.milliseconds(now - last))
                last = now
                self.dispatch(.tick(dt: dt))
            }
        }
    }

    private static func milliseconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }

    func pressBegan(left: Bool) {
        press = (ContinuousClock.now, left)
        if !suspended { dispatch(.press) }
    }

    func pressEnded() {
        guard let p = press else { return }
        press = nil
        if suspended {
            suspended = false
            dispatch(.resume)
            return
        }
        dispatch(.release(heldMs: Self.milliseconds(ContinuousClock.now - p.at), side: p.left ? .left : .right))
    }

    /// A swipe (between pages, or a pull down) that began as a press ended: `turn` the page it landed on, or nil to
    /// carry on where it was.
    func swipeEnded(turn: StorySide?) {
        press = nil
        suspended = false
        if let turn {
            dispatch(.release(heldMs: 0, side: turn))
        } else {
            dispatch(.resume)
        }
    }

    /// VoiceOver: one page at a time, announced.
    func step(_ side: StorySide) {
        suspended = false
        dispatch(.release(heldMs: 0, side: side))
        AccessibilityNotification.Announcement(storyText).post()
    }

    var storyText: String {
        guard !pages.isEmpty else { return "" }
        let line = snapshot.line(page)
        return "Page \(index + 1) of \(pages.count). \(line?.headline ?? page.title). \(line?.detail ?? "")"
    }

    /// Pauses (sharing sheet open).
    func hold(_ on: Bool) {
        dispatch(on ? .pause : .resume)
    }
}

/// Full screen, always dark, Instagram-like. The theme's dark background is drawn from the very first frame and stays
/// put; the pages are content swapped over it. The current page and its neighbours are always drawn (the neighbours
/// hidden, their paintings decoded ahead by `WrappedPaintingCache`), so a tap shows the next page at once, with no
/// view torn down and nothing decoding. A horizontal swipe turns the pages as a cube that follows the finger and
/// snaps; a pull down shrinks the story away to close it (the app shows behind). Reduce Motion: crossfades instead.
struct WrappedStoryView: View {
    @State private var session: WrappedStorySession
    let onClose: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The page drag, in points (negative towards the next page), already stretched at the ends.
    @State private var dragX: CGFloat = 0
    /// The pull down, in points.
    @State private var dragY: CGFloat = 0
    /// Closing by a pull: the story shrinks and fades away before the cover goes.
    @State private var leaving = false

    /// The bars and the title row above the words.
    static let chromeHeight: CGFloat = 59

    init(snapshot: WrappedSnapshot, music: MusicService?, onClose: @escaping () -> Void) {
        _session = State(initialValue: WrappedStorySession(snapshot: snapshot, music: music))
        self.onClose = onClose
    }

    var body: some View {
        let style = WrappedStyle(theme: session.theme)
        GeometryReader { geo in
            let size = geo.size
            let pull = CGFloat(WrappedStoryMotion.dismissProgress(dy: Double(dragY), height: Double(size.height)))
            let backdrop: CGFloat = leaving ? 0 : 1 - pull * 0.85
            let radius: CGFloat = reduceMotion ? 0 : min(44, pull * 160)
            let shrink: CGFloat = leaving ? 0.6 : 1 - pull * 0.3
            // the zoom transition brings the story in: nothing here starts hidden (that was the flash on opening)
            let scale: CGFloat = reduceMotion ? 1 : shrink
            let lift: CGFloat = reduceMotion ? 0 : (leaving ? size.height * 0.35 : dragY * 0.75)
            let fadeOut: CGFloat = reduceMotion ? 1 - pull : 1
            let visible: CGFloat = leaving ? 0 : fadeOut
            ZStack {
                // the persistent background (the app shows through as the story is pulled away)
                style.background
                    .opacity(backdrop)
                    .ignoresSafeArea()
                story(style, size: size)
                    .mask {
                        // at rest a mask far bigger than the screen (the painting bleeds under the bars); pulled, the
                        // whole screen with rounding corners
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .ignoresSafeArea()
                            .padding(radius > 0 || leaving ? 0 : -400)
                    }
                    .scaleEffect(scale)
                    .offset(y: lift)
                    .opacity(visible)
            }
        }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .presentationBackground(.clear)
        // the zoom transition's own drag (shrinking the card under the finger, snapping back on release) never starts
        .background(WrappedZoomGestureBlocker())
        .modifier(WrappedStoryMusic(session: session))
        .onAppear {
            session.setScene(phase)
            session.setScreenReader(voiceOver)
            session.start()
            WrappedPaintingCache.shared.preload(session.paintingAssets(around: session.index))
        }
        .onDisappear { session.stop() }
        .onChange(of: phase) { _, new in session.setScene(new) }
        .onChange(of: voiceOver) { _, on in session.setScreenReader(on) }
        .onChange(of: session.index) { _, i in
            // the neighbours of the new page decode while it plays
            WrappedPaintingCache.shared.preload(session.paintingAssets(around: i))
        }
    }

    /// The pages, the touch layer under them and the chrome on top.
    private func story(_ style: WrappedStyle, size: CGSize) -> some View {
        let index = session.index
        let faces = WrappedStoryMotion.preload(index: index, count: session.pages.count).sorted()
        return ZStack {
            WrappedTouchLayer(session: session, size: size, dragX: $dragX, dragY: $dragY, onClose: closeByPull)
            ForEach(faces, id: \.self) { i in
                let position = Double(i - index) + (size.width > 0 ? Double(dragX) / Double(size.width) : 0)
                WrappedStoryFace(session: session, page: session.page(at: i), style: style, active: i == index)
                    .modifier(WrappedCubeTurn(position: position, width: size.width, reduceMotion: reduceMotion))
                    .allowsHitTesting(i == index && dragX == 0)
                    .accessibilityHidden(i != index)
            }
            chrome(style)
            if session.suspended {
                Label("Tap to continue", systemImage: "play.fill")
                    .font(style.font(16, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .glassEffect(.regular, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func chrome(_ style: WrappedStyle) -> some View {
        VStack(spacing: 0) {
            WrappedStoryBars(session: session)
                .frame(height: 3)
                .padding(.top, 8)
            HStack {
                Text("nowfrog Wrapped \(String(session.snapshot.year))")
                    .font(style.font(13, .semibold))
                    .tracking(1.4)
                    .textCase(.uppercase)
                    .foregroundStyle(style.ink.opacity(0.85))
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .allowsHitTesting(false)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .glassEffect(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("Close")
            }
            .padding(.top, 12)
            Spacer(minLength: 0)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 20)
    }

    private func close() {
        session.stop()
        onClose()
    }

    /// Pulled down far enough: the story carries on shrinking away, then the cover goes without its own slide.
    private func closeByPull() {
        session.stop()
        withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.24)) {
            leaving = true
        } completion: {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { onClose() }
        }
    }
}

/// One page: its painting with the readability gradients, and its words under the chrome.
private struct WrappedStoryFace: View {
    let session: WrappedStorySession
    let page: WrappedPage
    let style: WrappedStyle
    let active: Bool

    var body: some View {
        ZStack {
            style.background
                .ignoresSafeArea()
                .allowsHitTesting(false)
            WrappedPageBackdrop(page: page, theme: session.theme, active: active)
                .ignoresSafeArea()
            WrappedFitHeight {
                WrappedPageContent(session: session, page: page, style: style, active: active)
            }
                .padding(.top, WrappedStoryView.chromeHeight)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
    }
}

/// A page's words and extras at their natural height, sitting on the bottom of the space under the bars; when they are
/// taller than that (the photos mosaic, the summary card with photos, a small screen, large text) the whole page
/// shrinks evenly until it fits, instead of running under the bars and off the bottom.
private struct WrappedFitHeight<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var natural: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let room = geo.size.height
            let scale: CGFloat = natural > room && natural > 0 && room > 0 ? max(0.6, room / natural) : 1
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                .scaleEffect(scale, anchor: .bottom)
                .frame(width: geo.size.width, height: room, alignment: .bottom)
        }
    }
}

/// A page in the cube: `position` screen widths from the screen, turned around the edge it shares with its
/// neighbour and darkened as it turns away; a page away it is not drawn. Reduce Motion: a crossfade in place.
private struct WrappedCubeTurn: ViewModifier {
    let position: Double
    let width: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if reduceMotion {
            content
                .opacity(WrappedStoryMotion.fade(position: position))
        } else {
            let face = WrappedStoryMotion.cube(position: position)
            content
                .overlay {
                    Color.black.opacity(face.shade)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .rotation3DEffect(.degrees(face.angle), axis: (x: 0, y: 1, z: 0),
                                  anchor: face.anchorLeading ? .leading : .trailing, perspective: 1)
                .offset(x: CGFloat(face.offset) * width)
                .opacity(face.visible ? 1 : 0)
        }
    }
}

/// The page bars: done pages full, the current one filling continuously (drawn every frame while the story runs,
/// from the session's elapsed time, so it never steps or flickers), the rest empty.
private struct WrappedStoryBars: View {
    let session: WrappedStorySession

    var body: some View {
        let count = session.pages.count
        let index = session.index
        TimelineView(.animation(minimumInterval: nil, paused: !session.running)) { context in
            let progress = session.progress(at: context.date)
            HStack(spacing: 4) {
                ForEach(0..<max(count, 0), id: \.self) { i in
                    bar(i < index ? 1 : (i == index ? progress : 0))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bar(_ fill: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 1.5, style: .circular)
        return shape.fill(Color.white.opacity(0.3))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.white)
                    .scaleEffect(x: min(1, max(0, fill)), y: 1, anchor: .leading)
            }
            .clipShape(shape)
            .frame(height: 3)
    }
}

/// The previews follow the page's track (only when there is something to play).
private struct WrappedStoryMusic: ViewModifier {
    let session: WrappedStorySession

    func body(content: Content) -> some View {
        if let previews = session.previews {
            content.wrappedMusic(previews, track: session.musicTrack, active: session.musicActive)
        } else {
            content
        }
    }
}

/// The painting with its readability gradients; it drifts (Ken Burns) only while its page is on screen.
private struct WrappedPageBackdrop: View {
    let page: WrappedPage
    let theme: any WrappedTheme
    let active: Bool

    var body: some View {
        ZStack {
            WrappedPaintingView(painting: theme.painting(for: page), moving: active, preparedOnly: true)
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.42), .init(color: .black.opacity(0.78), location: 0.78),
                                   .init(color: .black.opacity(0.9), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// Every touch on the story (`WrappedStoryMotion` reads it): a tap (left third back, elsewhere forward), a hold
/// (pause), a horizontal swipe (the cube, committed or snapped back on release) or a pull down (close). The story
/// pauses while a finger is down. For VoiceOver an adjustable element.
private struct WrappedTouchLayer: View {
    let session: WrappedStorySession
    let size: CGSize
    @Binding var dragX: CGFloat
    @Binding var dragY: CGFloat
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pressing = false
    /// What the touch became once it moved past the slop, and the translation at that moment (the drag starts there,
    /// so the page does not jump by the slop).
    @State private var axis: WrappedStoryMotion.Axis?
    @State private var origin: CGSize = .zero
    /// A turn or a snap back is animating: new touches wait for it.
    @State private var settling = false
    @GestureState private var touching = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                // measured on the screen, not on this layer: a pull down moves and shrinks the whole story (this layer
                // too), and local translations would then shrink under the finger and make the pull judder
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged(changed)
                    .onEnded(ended)
            )
            .onChange(of: touching) { _, now in
                // the system took the touch (a notification pulled down, a call): back as it was
                guard !now, pressing else { return }
                cancel()
            }
            .ignoresSafeArea()
            .accessibilityElement()
            .accessibilityLabel("Wrapped \(String(session.snapshot.year))")
            .accessibilityValue(session.storyText)
            .accessibilityHint("Swipe up or down to change page")
            .accessibilityAdjustableAction { direction in
                session.step(direction == .increment ? .right : .left)
            }
    }

    private var count: Int { session.pages.count }

    private func changed(_ value: DragGesture.Value) {
        guard !settling else { return }
        if !pressing {
            pressing = true
            session.pressBegan(left: WrappedStoryMotion.tapSide(x: Double(value.startLocation.x), width: Double(size.width)) == .left)
        }
        let t = value.translation
        if axis == nil, let a = WrappedStoryMotion.axis(dx: t.width, dy: t.height) {
            axis = a
            origin = t
        }
        switch axis {
        case .horizontal:
            dragX = CGFloat(WrappedStoryMotion.pageOffset(dx: Double(t.width - origin.width), index: session.index, count: count))
        case .down:
            dragY = max(0, t.height - origin.height)
        default:
            break
        }
    }

    private func ended(_ value: DragGesture.Value) {
        guard pressing else { return }
        pressing = false
        let a = axis
        axis = nil
        switch a {
        case nil:
            // a tap or a hold: the story machine tells them apart
            session.pressEnded()
        case .horizontal:
            let dx = value.translation.width - origin.width
            let predicted = value.predictedEndTranslation.width - origin.width
            if let side = WrappedStoryMotion.pageDecision(dx: Double(dx), predictedDx: Double(predicted), width: Double(size.width),
                                                          index: session.index, count: count) {
                turn(side)
            } else {
                snapBack()
                session.swipeEnded(turn: nil)
            }
        case .down:
            let dy = value.translation.height - origin.height
            let predicted = value.predictedEndTranslation.height - origin.height
            if WrappedStoryMotion.shouldDismiss(dy: Double(dy), predictedDy: Double(predicted), height: Double(size.height)) {
                onClose()
            } else {
                snapBack()
                session.swipeEnded(turn: nil)
            }
        case .up:
            session.swipeEnded(turn: nil)
        }
    }

    private func cancel() {
        pressing = false
        axis = nil
        snapBack()
        session.swipeEnded(turn: nil)
    }

    /// Finishes the turn with the finger's momentum, then moves the story on: the page that came in is already where
    /// the current one goes, so the swap shows nothing.
    private func turn(_ side: StorySide) {
        settling = true
        let target: CGFloat = side == .right ? -size.width : size.width
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.32, bounce: 0)) {
            dragX = target
        } completion: {
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                session.swipeEnded(turn: side)
                dragX = 0
            }
            settling = false
        }
    }

    private func snapBack() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.12)) {
            dragX = 0
            dragY = 0
        }
    }
}

/// The story opens with the zoom transition, and that transition brings its own dismiss gestures: a swipe (in any
/// direction since iOS 26) and a pinch, which shrink the whole story under the finger. `interactiveDismissDisabled`
/// only stops them from closing it, so a page drag started the system's shrink (cancelling the cube) and the release
/// snapped the story back to full screen. The story has its own pull down to close; these gestures are switched off on
/// the presented story and the views holding it, so a drag only ever turns the cube.
private struct WrappedZoomGestureBlocker: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Blocker { Blocker() }
    func updateUIViewController(_ blocker: Blocker, context: Context) { blocker.block() }

    final class Blocker: UIViewController {
        /// UIKit's zoom dismiss recognizers (private classes; the names are all there is to go by).
        private static let zoomGestures: Set<String> = [
            "_UISwipeDownGestureRecognizer", "_UIContentSwipeDismissGestureRecognizer",
            "_UITransformGestureRecognizer", "_UIParallaxTransitionPanGestureRecognizer",
        ]

        override func loadView() {
            let v = UIView(frame: .zero)
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            view = v
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            block()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            block()
            // the transition may add its gestures once it has finished
            Task { @MainActor [weak self] in
                for delay in [150, 600] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    self?.block()
                }
            }
        }

        func block() {
            var views: [UIView] = []
            var controller: UIViewController? = self
            var top: UIViewController = self
            while let c = controller {
                if c.isViewLoaded { views.append(c.view) }
                top = c
                controller = c.parent
            }
            if top.presentingViewController != nil, let presentation = top.presentationController {
                if let v = presentation.presentedView { views.append(v) }
                if let v = presentation.containerView { views.append(v) }
            }
            var up = view.superview
            while let v = up, !(v is UIWindow) {
                views.append(v)
                up = v.superview
            }
            for v in views {
                for g in v.gestureRecognizers ?? [] where g.isEnabled && Self.isZoomGesture(g) {
                    g.isEnabled = false
                }
            }
        }

        private static func isZoomGesture(_ g: UIGestureRecognizer) -> Bool {
            let name = String(describing: type(of: g))
            return zoomGestures.contains(name) || name.hasSuffix("SwipeDismissGestureRecognizer")
        }
    }
}
