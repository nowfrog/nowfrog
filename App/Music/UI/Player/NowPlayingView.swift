import NowfrogCore
import SwiftUI
import UIKit

extension View {
    /// Now Playing above this host's TabView (SF transparent modal `player`), with its own presentation state.
    /// `enterWorld` runs before a page opens from the player (the root host opens the Music world first).
    func nowPlayingOverlay(_ ui: MusicUI?, _ presentation: PlayerPresentation, enterWorld: (() -> Void)? = nil) -> some View {
        overlay {
            if let ui, presentation.isOpen {
                NowPlayingHost(ui: ui, presentation: presentation, enterWorld: enterWorld)
            }
        }
        .environment(\.playerPresentation, presentation)
    }
}

/// The sheet (fading with `presence`, offset by `dragY`, rounded while dragged) and the flying cover, in window
/// coordinates. The reader ignores the safe area, so its size is the window; the insets come from UIKit.
/// The drag moves the whole page by one offset (backdrop, full cover and controls together). Nothing inside the page
/// may ignore the safe area: under an offset such a view stretches back to the screen edge while its edge is in the
/// status bar band, and no longer moves with the page.
struct NowPlayingHost: View {
    let ui: MusicUI
    let presentation: PlayerPresentation
    var enterWorld: (() -> Void)?
    @State private var addBatch: TrackBatch?
    @State private var showQueue = false
    @Environment(\.musicTransitions) private var transitions
    @Environment(\.musicEffects) private var effects

    var body: some View {
        let p = presentation
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                NowPlayingSheet(ui: ui, presentation: p, insets: p.insets, window: g.size,
                                focused: !showQueue && addBatch == nil, openPage: openPage, addToPlaylist: { addBatch = TrackBatch(tracks: $0) }, showQueue: { showQueue = true })
                    .clipShape(RoundedRectangle(cornerRadius: p.sheetRadius, style: .continuous))
                    .offset(y: p.dragY)
                    .opacity(p.presence)
                // mounted for the whole flight passage: entrance and close animate `flight` from wherever it is
                if p.passage == .flight, let mini = p.mini, let track = ui.music.state.queue.current {
                    FlyingCover(url: track.artworkUrl, base: CoverFlight.coverSide(WindowSize(width: g.size.width, height: g.size.height)),
                                mini: mini, cover: p.cover, flight: p.flight, dragY: p.dragY)
                        .opacity(p.flying ? p.flyerOpacity : 0)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear { p.didMount(fullCover: effects.fullCover) }
        .onChange(of: transitions, initial: true) { _, t in p.transitions = t }
        .onChange(of: effects.fullCover) { _, on in p.fullCover = on }
        .sheet(item: $addBatch) { batch in AddToPlaylistSheet(ui: ui, tracks: batch.tracks) }
        .sheet(isPresented: $showQueue) { QueueSheet(ui: ui) }
        .toastHost(ui.toast)
    }

    /// Artist and album links open their pages after the animated close (SF useOpenMediaPage).
    private func openPage(_ action: @escaping () -> Void) {
        presentation.close {
            enterWorld?()
            action()
        }
    }
}

/// The cover travelling between the mini player and Now Playing (SF CoverFlight): one image at the big cover's side,
/// moved and scaled by a transform (no relayout, no image change mid-flight), radius lerped, shadow growing as it
/// lands. `flight` and `dragY` are animated here, so a new animation starts from the value on screen.
struct FlyingCover: View, Animatable {
    let url: String?
    let base: Double
    let mini: MiniArtwork
    let cover: FlightRect?
    var flight: Double
    var dragY: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(flight, dragY) }
        set { flight = newValue.first; dragY = newValue.second }
    }

    var body: some View {
        let r = CoverFlight.flyerRect(mini: mini.rect, cover: cover, dragY: dragY, t: flight)
        let tr = CoverFlight.coverTransform(baseSide: base, visual: r)
        let landed = min(1, max(0, flight))
        let radius = CoverFlight.baseRadius(CoverFlight.lerp(mini.radius, Double(SFTheme.bigArtRadius), landed), tr.scale)
        SFArtwork(url: url, size: CGFloat(base), radius: CGFloat(radius))
            .scaleEffect(tr.scale)
            .shadow(color: .black.opacity(0.35 * landed), radius: 28, y: 18)
            .offset(x: tr.translateX, y: tr.translateY)
            .frame(width: base, height: base, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Now Playing content (SF `player.tsx` NowPlaying, dossier §2.4 items 1–11), always dark.
struct NowPlayingSheet: View {
    let ui: MusicUI
    let presentation: PlayerPresentation
    let insets: EdgeInsets
    let window: CGSize
    /// No sheet above Now Playing (SF useIsFocused): Cover Pulse and Sound Waves read the spectrum only then.
    let focused: Bool
    let openPage: (@escaping () -> Void) -> Void
    let addToPlaylist: ([Track]) -> Void
    let showQueue: () -> Void
    @Environment(\.musicEffects) private var effects
    @State private var swipeX: Double = 0
    @State private var swipeOpacity: Double = 1
    @State private var titleTop: Double = .nan
    /// Areas (window coordinates) where a touch never starts the dismiss pan: volume and scrubber.
    @State private var guardBands: [String: CGRect] = [:]
    /// Layout box of the big cover at rest (window coordinates).
    @State private var coverBox: CGRect = .zero
    /// Lyrics mode (SF lyricsOpen): small cover with the titles on top, the lyrics in the free space.
    @State private var lyricsOpen = false
    @Namespace private var coverSpace
    @Environment(\.musicTransitions) private var transitions

    private var music: MusicService { ui.music }
    private static let margin: CGFloat = 28
    /// SF coverSideFor: round(min(width − 56, height × 0.4)).
    private var side: CGFloat { CGFloat(CoverFlight.coverSide(WindowSize(width: window.width, height: window.height))) }
    /// Not dragged down nor closing: frames measured now are the resting layout. While the page follows the finger
    /// nothing is re-measured, so nothing inside it (the full cover above all) moves or resizes against the page.
    private var atRest: Bool { presentation.dragY == 0 && !presentation.closing }

    var body: some View {
        let state = music.state
        ZStack(alignment: .top) {
            SFTheme.nowPlayingBackground
            if let track = state.queue.current {
                // with the lyrics open the cover is small: the aurora comes back behind them (SF fullBackdrop)
                if effects.fullCover && !lyricsOpen {
                    FullCoverBackdrop(url: track.artworkUrl, size: window, titleTop: titleTop, swipeX: swipeX, swipeOpacity: swipeOpacity,
                                      topInset: insets.top)
                } else {
                    PlayerBackdrop(track: track, colors: ui.aurora.colors)
                }
                content(track, state)
                    .padding(.top, insets.top)
                    .padding(.bottom, max(insets.bottom, 16))
                    .padding(.horizontal, Self.margin)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(SFTheme.playerSecondary)
                    Text(SFText.t("player.empty.title")).font(.headline).foregroundStyle(.white)
                    Text(SFText.t("player.empty.message")).foregroundStyle(SFTheme.playerSecondary)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(width: window.width, height: window.height)
        .coordinateSpace(.named("sheet"))
        .gesture(DismissPan(bands: Array(guardBands.values),
                            changed: { presentation.dragChanged($0) },
                            ended: { presentation.dragEnded($0, velocity: $1) }))
        .onChange(of: state.queue.current?.id, initial: true) { _, _ in ui.aurora.show(music.state.queue.current) }
        .accessibilityAction(.escape) { presentation.close() }
    }

    @ViewBuilder
    private func content(_ track: Track, _ state: PlayerState) -> some View {
        // radio and autoplay: tighter vertical gaps (SF `generated` compact values)
        let compact = state.queue.isGeneratedPlayback
        VStack(spacing: 0) {
            Button { presentation.close() } label: {
                Capsule().fill(Color.white.opacity(0.35)).frame(width: 38, height: 5)
                    .padding(.vertical, 6).padding(.horizontal, 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SFText.t("player.close"))
            if lyricsOpen {
                lyricsHeader(track).padding(.top, 10)
                LyricsView(ui: ui, track: track).id(track.id).padding(.top, 20).frame(maxHeight: .infinity)
            } else {
                // without a source an empty line stays: the cover does not jump when it changes
                Text(PlayerProgress.nowPlayingSource(state.queue, SFText.translator)?.uppercased() ?? " ")
                    .font(.sf(12, weight: .semibold)).tracking(0.3).foregroundStyle(SFTheme.playerSecondary)
                    .lineLimit(1).multilineTextAlignment(.center)
                    .padding(.top, 4).padding(.bottom, compact ? 8 : 16)
                artworkBox(track, big: CoverFlight.coverIsBig(state.status))
                titleRow(track)
                    .padding(.top, compact ? 16 : 24)
                    .onGeometryChange(for: Double.self) { $0.frame(in: .named("sheet")).minY } action: { top in
                        // the full cover's size follows the title at rest only: never re-laid out mid drag or close
                        if titleTop.isNaN || atRest { titleTop = top }
                    }
            }
            Scrubber(music: music).id(track.id)
                // Sound Waves: between the two times, over space that is already there (nothing moves; paused they fade)
                .overlay(alignment: .bottom) {
                    if effects.waves {
                        WavesView(count: 24, active: BeatEffects.wavesActive(waves: effects.waves, playing: state.status == .playing, focused: focused),
                                  color: Color.white.opacity(0.45), height: 12, barWidth: 2, gap: 2, rainbow: state.mixing, hub: music.spectrum)
                            .padding(.bottom, 1)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if atRest { guardBands["scrubber"] = $0 } }
                .padding(.top, compact ? 10 : 14)
            transport(state).padding(.top, compact ? 8 : 14)
            if state.status == .error, let message = state.errorMessage { errorRow(message).padding(.top, 10) }
            // with the lyrics open the volume leaves its place to them (mockup Lyrics.dc.html)
            // radio and autoplay: "Radio · Familiar … Unfamiliar" on dark glass (SF RadioFamiliarityCard); a touch
            // starting here never starts the drag to close
            if compact && !lyricsOpen {
                FamiliaritySlider(value: ui.discovery.familiarity, onChange: { ui.discovery.setFamiliarity($0) },
                                  leading: SFText.t("common.radio"))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 8)
                    .transition(.opacity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if atRest { guardBands["familiarity"] = $0 } }
                    .onDisappear { guardBands["familiarity"] = nil }
            }
            if lyricsOpen {
                Color.clear.frame(height: 8)
            } else {
                volumeRow.padding(.top, compact ? 10 : 18)
                Spacer(minLength: 12)
            }
            bottomRow
        }
    }

    // MARK: artwork

    private func artworkBox(_ track: Track, big: Bool) -> some View {
        GeometryReader { g in
            let s = max(0, min(side, g.size.width, g.size.height))
            CoverSwipeView(x: $swipeX, opacity: $swipeOpacity, width: window.width, blocked: { presentation.dragY > 0 },
                           onSkip: { dir in dir > 0 ? music.next() : music.previous() }) {
                ScalingArtwork(url: track.artworkUrl, side: s, playing: big, morph: (coverSpace, !lyricsOpen), pulse: coverPulse)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                        // resting frame only: not while dragged down or swiped sideways
                        if presentation.dragY == 0, swipeX == 0 { coverBox = rect }
                    }
                    .opacity(effects.fullCover || presentation.flying ? 0 : 1)
            }
            .frame(width: g.size.width, height: g.size.height)
            // the flight lands on the square actually drawn: centred in the box, 0.8 when paused (SF squareAt)
            .onChange(of: CoverReport(box: coverBox, side: Double(s), big: big), initial: true) { _, r in
                guard r.box.width > 0 else { return }
                let sq = CoverFlight.restingCover(box: FlightRect(x: r.box.minX, y: r.box.minY, width: r.box.width, height: r.box.height),
                                                  side: r.side, big: r.big)
                presentation.coverLaidOut(CGRect(x: sq.x, y: sq.y, width: sq.width, height: sq.height))
            }
        }
        .frame(minHeight: 120, maxHeight: side)
        .layoutPriority(1)
    }

    /// Cover Pulse of the big cover (SF ScalingArtwork `pulse`): off with the full cover, the lyrics open or a sheet above.
    private var coverPulse: PulsingCover {
        let playing = music.state.status == .playing
        let colors = ui.aurora.colors
        return PulsingCover(active: !effects.fullCover && BeatEffects.coverPulseActive(coverPulse: effects.coverPulse, playing: playing,
                                                                                    focused: focused, lyricsOpen: lyricsOpen),
                            intensity: effects.intensity,
                            color: colors.count > 4 ? Color(hexString: colors[4]) : .clear,
                            radius: SFTheme.bigArtRadius, flying: presentation.flying, hub: music.spectrum)
    }

    // MARK: lyrics mode

    /// 380 ms ease-out cubic (SF lyrics morph); fade transitions: a plain cross-fade.
    private var lyricsAnimation: Animation {
        transitions == .full ? .timingCurve(0.215, 0.61, 0.355, 1, duration: 0.38) : .easeInOut(duration: 0.2)
    }

    private func toggleLyrics() { withAnimation(lyricsAnimation) { lyricsOpen.toggle() } }

    /// Small cover 52/10 (tap closes the lyrics), title 16/700, artist 14 at 72 %, the like and ⋯ actions.
    private func lyricsHeader(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button(action: toggleLyrics) {
                SFArtwork(url: track.artworkUrl, size: 52, radius: 10)
                    .matchedGeometryEffect(id: "np-cover", in: coverSpace, isSource: lyricsOpen)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 8)
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.5))
            .accessibilityLabel(SFText.t("player.closeLyrics"))
            // the close flight lands on the small cover
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                if presentation.dragY == 0 { presentation.coverLaidOut(rect) }
            }
            .opacity(presentation.flying ? 0 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(.sf(16, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    guard track.artistId != nil else { return }
                    openPage { ui.goToArtist(track) }
                } label: {
                    Text(track.artists.joined(separator: ", ")).font(.sf(14)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
                .buttonStyle(PressOpacityStyle(pressed: 0.5))
                .disabled(track.artistId == nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
            trackActions(track)
        }
        .padding(.trailing, -10)
        .frame(minHeight: 52)
        .zIndex(1)
    }

    // MARK: title row

    private func titleRow(_ track: Track) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.sf(22, weight: .semibold)).tracking(-0.3).foregroundStyle(.white).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    guard track.artistId != nil else { return }
                    openPage { ui.goToArtist(track) }
                } label: {
                    Text(track.artists.joined(separator: ", ")).font(.sf(22)).tracking(-0.3)
                        .foregroundStyle(SFTheme.playerSecondary).lineLimit(1)
                }
                .buttonStyle(PressOpacityStyle(pressed: 0.5))
                .disabled(track.artistId == nil)
                .accessibilityHint(track.artistId != nil ? SFText.t("player.openArtistHint") : "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trackActions(track)
        }
    }

    /// Like and ⋯ in one glass capsule (title row and lyrics header).
    private func trackActions(_ track: Track) -> some View {
        let liked = ui.isLiked(track)
        return HStack(spacing: 0) {
                Button { ui.toggleLike(track) } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 22))
                        .foregroundStyle(liked ? SFTheme.darkAccent : .white).frame(width: 44, height: 44)
                }
                .accessibilityLabel(SFText.t(liked ? "common.unlike" : "common.like"))
                Menu {
                    TrackMenuItems(track: track, ui: ui, openPage: openPage, addToPlaylist: { addToPlaylist([track]) })
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 22)).foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .accessibilityLabel(SFText.t("common.moreActions"))
            }
            .buttonStyle(.plain)
            .musicGlass(in: Capsule())
    }

    // MARK: transport

    private func transport(_ state: PlayerState) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            mode("shuffle", on: state.queue.shuffle, label: SFText.t("common.shuffle")) {
                Task { await music.player.setShuffle(!state.queue.shuffle) }
            }
            Spacer(minLength: 0)
            big("backward.fill", 32, width: 72, height: 64, SFText.t("player.previous")) { music.previous() }
            Spacer(minLength: 0)
            Button { music.togglePlayPause() } label: {
                Group {
                    if state.status == .loading { ProgressView().tint(.white) } else {
                        Image(systemName: state.status == .playing ? "pause.fill" : "play.fill").font(.system(size: 44)).foregroundStyle(.white)
                    }
                }
                .frame(width: 84, height: 72)
                .contentShape(Rectangle())
            }
            .buttonStyle(TransportPressStyle())
            .accessibilityLabel(SFText.t(state.status == .playing ? "player.pause" : "common.play"))
            Spacer(minLength: 0)
            big("forward.fill", 32, width: 72, height: 64, SFText.t("player.next")) { music.next() }
            Spacer(minLength: 0)
            mode(state.queue.repeatMode == .one ? "repeat.1" : "repeat", on: state.queue.repeatMode != .off,
                 label: SFText.t(state.queue.repeatMode == .one ? "queue.repeatOne" : "queue.repeat")) {
                Task { await music.player.cycleRepeat() }
            }
            Spacer(minLength: 0)
        }
    }

    private func big(_ symbol: String, _ size: CGFloat, width: CGFloat, height: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(.white).frame(width: width, height: height).contentShape(Rectangle())
        }
        .buttonStyle(TransportPressStyle())
        .accessibilityLabel(label)
    }

    private func mode(_ symbol: String, on: Bool, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                .foregroundStyle(on ? SFTheme.darkAccent : Color.white.opacity(0.7)).frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(TransportPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: error, volume, bottom row

    private func errorRow(_ message: String) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 15))
                Text(message).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            Button { music.retry() } label: {
                Text(SFText.t("common.retry")).font(.sf(15, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .musicGlass(tint: SFTheme.darkAccent, in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 13)).foregroundStyle(SFTheme.playerTertiary)
            SystemVolumeSlider(label: SFText.t("player.volume")).frame(height: 34)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 15)).foregroundStyle(SFTheme.playerTertiary)
        }
        .frame(height: 34)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if atRest { guardBands["volume"] = $0 } }
    }

    private var bottomRow: some View {
        HStack(spacing: 0) {
            // three places as in Apple Music: Lyrics, AirPlay, Queue; on: filled symbol on a light circle
            Button(action: toggleLyrics) {
                Image(systemName: lyricsOpen ? "quote.bubble.fill" : "quote.bubble").font(.system(size: 20))
                    .foregroundStyle(lyricsOpen ? Color.white : Color.white.opacity(0.7))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(lyricsOpen ? 0.22 : 0)))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.5))
            .accessibilityLabel(SFText.t("player.lyrics"))
            .accessibilityAddTraits(lyricsOpen ? .isSelected : [])
            .frame(maxWidth: .infinity).frame(height: 44)
            AirPlayButton(tint: UIColor.white.withAlphaComponent(0.7), activeTint: UIColor(SFTheme.darkAccent))
                .frame(width: 32, height: 32)
                .frame(maxWidth: .infinity).frame(height: 44)
            Button(action: showQueue) {
                Image(systemName: "list.bullet").font(.system(size: 22)).foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.5))
            .accessibilityLabel(SFText.t("player.queue"))
            .frame(maxWidth: .infinity).frame(height: 44)
        }
    }
}

private struct CoverReport: Equatable {
    var box: CGRect
    var side: Double
    var big: Bool
}

/// Swipe down to close (SF pan: activeOffsetY 12, failOffsetX ±20), as a UIKit pan so a touch that starts on a
/// guard band (volume, scrubber) is never received: the slider under it keeps its touches (SF GestureStateManager
/// fail on touch-down). Only a mostly vertical downward pan begins; a cancelled pan springs the sheet back.
struct DismissPan: UIGestureRecognizerRepresentable {
    var bands: [CGRect]
    let changed: (Double) -> Void
    let ended: (Double, Double) -> Void

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var bands: [CGRect] = []
        /// Translation when the pan was recognised: the page follows the finger from there.
        var origin: Double = 0

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let p = touch.location(in: nil)
            return !bands.contains { $0.insetBy(dx: -6, dy: -6).contains(p) }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let t = pan.translation(in: nil)
            return t.y > 0 && abs(t.x) < 20 && abs(t.y) > abs(t.x)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        context.coordinator.bands = bands
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.bands = bands
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dy = recognizer.translation(in: nil).y
        let c = context.coordinator
        switch recognizer.state {
        case .began:
            // UIKit recognises the pan only after the finger has moved several points: starting from that
            // translation made the whole page (and the full cover with it) jump down to catch up on a slow drag
            c.origin = dy
            changed(0)
        case .changed: changed(max(0, dy - c.origin))
        case .ended: ended(max(0, dy - c.origin), recognizer.velocity(in: nil).y)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}

/// Big transport buttons pressed: scale 0.9 (springs) and opacity 0.6.
struct TransportPressStyle: ButtonStyle {
    @Environment(\.musicTransitions) private var transitions
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? Press.pressedScale(transitions, 0.9) : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(configuration.isPressed ? .spring(duration: 0.16, bounce: 0) : .spring(duration: 0.32, bounce: 0.2), value: configuration.isPressed)
    }
}

/// Big cover: 1 while playing, 0.8 paused ({damping 17, stiffness 160, mass 1}; no movement in fade mode); radius
/// 14 with a black 0.35 shadow (radius 28, y 18) on an opaque underlay.
struct ScalingArtwork: View {
    let url: String?
    let side: CGFloat
    let playing: Bool
    /// Shared with the small lyrics cover: (namespace, this one is the source).
    var morph: (Namespace.ID, Bool)?
    /// Cover Pulse on an inner layer: the pause scale stays outside and the two compose.
    var pulse: PulsingCover?
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        SFArtwork(url: url, size: side, radius: SFTheme.bigArtRadius)
            .modifier(OptionalMatchedGeometry(id: "np-cover", morph: morph))
            .background(RoundedRectangle(cornerRadius: SFTheme.bigArtRadius, style: .continuous).fill(SFTheme.nowPlayingBackground)
                .shadow(color: .black.opacity(0.35), radius: 28, y: 18))
            .modifier(OptionalPulse(pulse: pulse))
            .scaleEffect(playing ? 1 : 0.8)
            .animation(transitions == .full ? .interpolatingSpring(mass: 1, stiffness: 160, damping: 17) : nil, value: playing)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Swiping the big cover changes track (SF SwipeableCover, core CoverSwipe): pan sideways (activeOffsetX ±12,
/// failOffsetY ±12); past 25 % of the width or a 600 pt/s flick the cover leaves (160 ms ease-in quad), the track
/// changes and the new cover enters from the other side ({damping 24, stiffness 240}); fade mode: opacity only, 200 ms.
struct CoverSwipeView<Content: View>: View {
    @Binding var x: Double
    @Binding var opacity: Double
    let width: Double
    /// True while Now Playing is being dragged down: the cover then never starts a sideways swipe.
    var blocked: () -> Bool = { false }
    let onSkip: (Int) -> Void
    @ViewBuilder let content: () -> Content
    @State private var horizontal: Bool?
    @Environment(\.musicTransitions) private var transitions

    private static var easeInQuad: Animation { .timingCurve(0.55, 0.085, 0.68, 0.53, duration: 0.16) }

    var body: some View {
        content()
            .offset(x: x)
            .opacity(opacity)
            .contentShape(Rectangle())
            // window coordinates: the cover moves with the page while it is dragged down, so in its own coordinates
            // a vertical drag would look horizontal (the finger stays still against it) and slide the cover sideways
            .gesture(DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { v in
                    if horizontal == nil { horizontal = !blocked() && abs(v.translation.width) > abs(v.translation.height) }
                    guard horizontal == true else { return }
                    x = transitions == .full ? v.translation.width : 0
                }
                .onEnded { v in
                    defer { horizontal = nil }
                    guard horizontal == true else { return }
                    let dir = CoverSwipe.direction(translationX: v.translation.width, velocityX: v.velocity.width, width: width)
                    skip(dir)
                })
    }

    private func skip(_ dir: Int) {
        guard dir != 0 else {
            withAnimation(.interpolatingSpring(mass: 1, stiffness: 240, damping: 24)) { x = 0 }
            return
        }
        if transitions == .fade {
            x = 0
            onSkip(dir)
            opacity = 0
            withAnimation(.easeInOut(duration: 0.2)) { opacity = 1 }
            return
        }
        withAnimation(Self.easeInQuad, completionCriteria: .removed) { x = dir > 0 ? -width : width } completion: {
            onSkip(dir)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { x = dir > 0 ? width : -width }
            withAnimation(.interpolatingSpring(mass: 1, stiffness: 240, damping: 24)) { x = 0 }
        }
    }
}

/// matchedGeometryEffect only when a namespace is given.
private struct OptionalMatchedGeometry: ViewModifier {
    let id: String
    let morph: (Namespace.ID, Bool)?
    func body(content: Content) -> some View {
        if let morph { content.matchedGeometryEffect(id: id, in: morph.0, isSource: morph.1) } else { content }
    }
}

/// Applies Cover Pulse when given.
private struct OptionalPulse: ViewModifier {
    let pulse: PulsingCover?
    func body(content: Content) -> some View {
        if let pulse { content.modifier(pulse) } else { content }
    }
}
