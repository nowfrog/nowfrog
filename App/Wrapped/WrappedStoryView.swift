import SwiftUI
import NowfrogCore

/// The stories of one saved Wrapped: progress bars on top, tap right/left for the next/previous page, hold to pause,
/// each page over its painting. The timing is Spotifrog's story machine (`Stories`, 6 s a page); the music its
/// Wrapped previews (the year's most played tracks that are downloaded, silent otherwise).
@MainActor @Observable
final class WrappedStorySession {
    let snapshot: WrappedSnapshot
    let theme: any WrappedTheme
    private(set) var story = Stories.initialStory()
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
    var index: Int { min(story.index, max(0, pages.count - 1)) }
    var page: WrappedPage { pages.isEmpty ? .opening : pages[index] }
    var progress: Double { Stories.progressOf(story, .intro) }
    var isPaused: Bool { story.paused || suspended }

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
        updateTicking()
    }

    private func updateTicking() {
        if !ticking {
            tickTask?.cancel()
            tickTask = nil
            return
        }
        guard tickTask == nil else { return }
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

/// Full screen, always dark.
struct WrappedStoryView: View {
    @State private var session: WrappedStorySession
    let onClose: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(snapshot: WrappedSnapshot, music: MusicService?, onClose: @escaping () -> Void) {
        _session = State(initialValue: WrappedStorySession(snapshot: snapshot, music: music))
        self.onClose = onClose
    }

    var body: some View {
        let style = WrappedStyle(theme: session.theme)
        ZStack {
            style.background.ignoresSafeArea()
            WrappedPageBackdrop(page: session.page, theme: session.theme)
                .id(session.index)
                .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                .ignoresSafeArea()
            WrappedTouchLayer(session: session)
            VStack(spacing: 0) {
                StoryBars(count: session.pages.count, index: session.index, progress: session.progress)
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
                WrappedPageContent(session: session, style: style)
                    .id("content-\(session.index)")
                    .transition(.opacity.animation(.easeInOut(duration: 0.3)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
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
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .modifier(WrappedStoryMusic(session: session))
        .onAppear {
            session.setScene(phase)
            session.setScreenReader(voiceOver)
            session.start()
        }
        .onDisappear { session.stop() }
        .onChange(of: phase) { _, new in session.setScene(new) }
        .onChange(of: voiceOver) { _, on in session.setScreenReader(on) }
    }

    private func close() {
        session.stop()
        onClose()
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

/// The painting with its readability gradients.
private struct WrappedPageBackdrop: View {
    let page: WrappedPage
    let theme: any WrappedTheme

    var body: some View {
        ZStack {
            WrappedPaintingView(painting: theme.painting(for: page))
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.42), .init(color: .black.opacity(0.78), location: 0.78),
                                   .init(color: .black.opacity(0.9), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// Taps (left third back, elsewhere forward) and holds (pause). For VoiceOver an adjustable element.
private struct WrappedTouchLayer: View {
    let session: WrappedStorySession
    @State private var pressing = false
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($touching) { _, state, _ in state = true }
                        .onChanged { value in
                            guard !pressing else { return }
                            pressing = true
                            session.pressBegan(left: value.startLocation.x < geo.size.width / 3)
                        }
                        .onEnded { _ in
                            pressing = false
                            session.pressEnded()
                        }
                )
                .onChange(of: touching) { _, now in
                    guard !now, pressing else { return }
                    pressing = false
                    session.pressEnded()
                }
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
}
